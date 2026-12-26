#!/usr/bin/env python3
"""Memory window host regression tests (Phase 3: no hardware, no build).

Checks the independent switch that lets a payload enlarge XNU's physical memory window above the
7.75 GiB default, without ever faking hw.memsize:

  1. profile: device.memory.window (default 0x1F0000000, tiers 12gb / 16gb, hard limit 0x480000000,
     alignment 0x02000000, 40 bootstrap pages) and its consistency rules;
  2. loader (patched upstream/kernel/arch/arm64/boot/src): MAX_MEM_SIZE stays the default,
     MAX_MEM_SIZE_LIMIT is present, payload.c parses the memsize entry (aligned, clamped) and
     window.c takes min(largest free block, memsize cap);
  3. kernel (patched upstream/kernel/kernel/patches/0002-platform-arm64.patch): BOOTSTRAP_TABLE_SIZE
     is 40 pages of 4K; 2 L1 + 2 L2 pages per GiB covers the 18 GiB hard limit (38 <= 40) and the
     default 7.75 GiB still fits 20 pages (18 <= 20);
  4. a Python mirror of the loader's arithmetic on synthetic firmware memory maps: off keeps the
     reported 7935 MB, 12gb/16gb tiers cap at 11/15 GiB, a smaller free block still governs, and an
     oversize or unaligned request is clamped / aligned down;
  5. a static KVA budget estimate from XNU source constants (zone VA 16 GiB, compressor <= 4 GiB,
     io 1 GiB; shared data range takes 2/7 of what is left): the 11 GiB and 15 GiB windows keep the
     shared data range above 4 GiB / 3 GiB, so zone VA stays at 16 GiB (no 12 GiB change).

What this file is not: it does not execute the EFI loader (that needs a build; kernel-macos.yml's
xnuloader job compiles it, and test-boot-interface.py pins the source contracts). The KVA numbers
are arithmetic from constants, not a measurement on the phone: PENDING_DEVICE_TEST via vm_stat and
the kernel's boot log after the window is enlarged on the device.

Usage: python3 scripts/test-memory-window.py --repo . [--upstream-kernel DIR]
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

MIB = 1 << 20
GIB = 1 << 30
PANIC_LOG_RESERVE = 1 * MIB
# XNU 12377 arm64, 4K pages, !ARM_LARGE_MEMORY (osfmk/mach/arm/vm_param.h, pmap.h, arm_vm_init.c):
VM_MAX_KERNEL_ADDRESS = 0xFFFFFFFBFFFFFFFF
KERNEL_VIRT_BASE = 0xFFFFFFF004000000
KVA_ESTIMATE_OVERHEAD = GIB // 2   # kernel image, boot args, PTOV tables, physmap slide (estimate)
KVA_CLAIMS = {
    "zone_map_va": 16 * GIB,       # ZONE_MAP_VA_SIZE (kernel-0109, kept at 16 GiB by decision)
    "kmem_io": 1 * GIB,            # kmem_add_extra_claims: kmem_io = 1 GiB
    "compressor": 4 * GIB + 64 * MIB,  # kernel-0109 caps compressor_pool_size at 4 GiB (~1.02x VA)
}
SHARED_SHARE = 2.0 / 7.0           # 3 pointer ranges + 1 data range split private/shared (conservative)
SHARED_FLOOR = {"12gb": 4 * GIB, "16gb": 3 * GIB}


class Gates:
    def __init__(self):
        self.passed = 0
        self.failed = 0
        self.failures = []

    def check(self, cond, label, detail=""):
        if cond:
            self.passed += 1
            print("  ok   %s" % label)
        else:
            self.failed += 1
            self.failures.append(label)
            print("  FAIL %s%s" % (label, " (%s)" % detail if detail else ""))
        return bool(cond)


def c_hex(text, name):
    m = re.search(r"(?m)^#define\s+%s\s+(0x[0-9A-Fa-f]+)ULL" % re.escape(name), text)
    return int(m.group(1), 16) if m else None


def loader_constants(boot_dir):
    conv = (boot_dir / "src/conventions.h").read_text(encoding="utf-8")
    return {
        "MAX_MEM_SIZE": c_hex(conv, "MAX_MEM_SIZE"),
        "MAX_MEM_SIZE_LIMIT": c_hex(conv, "MAX_MEM_SIZE_LIMIT"),
        "BASE_ALIGN": c_hex(conv, "BASE_ALIGN"),
        "conventions": conv,
    }


def bootstrap_pages(kernel_dir):
    kp = kernel_dir / "kernel/patches/0002-platform-arm64.patch"
    if not kp.is_file():
        return None, ""
    text = kp.read_text(encoding="utf-8", errors="replace")
    m = re.search(r"(?m)^\+#define BOOTSTRAP_TABLE_SIZE \(ARM_PGBYTES \* (\d+)\)", text)
    return (int(m.group(1)) if m else None), text


def hunk_mismatches(text):
    """Every @@ -a,b +c,d @@ hunk of a unified diff must have exactly the line counts its header says.
    kernel-0144 edits the text of upstream's 0002 patch; a line added inside one of its hunks without
    updating @@ would let haotian's patches apply while XNU's own patch then fails to apply."""
    lines = text.splitlines()
    bad = []
    i = 0
    while i < len(lines):
        m = re.match(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", lines[i])
        if not m:
            i += 1
            continue
        old_need = int(m.group(2) if m.group(2) is not None else 1)
        new_need = int(m.group(4) if m.group(4) is not None else 1)
        at = i + 1
        i += 1
        old = new = 0
        while i < len(lines):
            s = lines[i]
            if s.startswith("@@ ") or s.startswith("diff --git "):
                break
            if s.startswith("-"):
                old += 1
            elif s.startswith("+"):
                new += 1
            elif s.startswith(" "):
                old += 1
                new += 1
            elif s.startswith("\\"):
                pass
            else:
                break
            i += 1
        if old != old_need or new != new_need:
            bad.append("line %d: header says -%d/+%d, body has -%d/+%d" % (at, old_need, new_need, old, new))
    return bad


def pages_needed(window_bytes):
    return 2 + 2 * ((window_bytes + GIB - 1) // GIB)


# --- the loader's arithmetic, mirrored -------------------------------------------------------------

def parse_memsize(text, align, limit):
    """payload.c: memsize text -> aligned down to BASE_ALIGN, clamped to MAX_MEM_SIZE_LIMIT (0 = absent)."""
    if not text:
        return 0
    s = text.strip()
    v = int(s, 16) if s.lower().startswith("0x") else int(s, 16)
    v &= ~(align - 1)
    if v > limit:
        v = limit
    return v


def choose_window(free_block, max_mem, align=0x02000000):
    """window.c: min(largest free block rounded down to BASE_ALIGN, max_mem)."""
    free_block &= ~(align - 1)
    return min(free_block, max_mem)


def boot_mem_size(window):
    """run.c: boot_args.memSize = win_size - PANIC_LOG_RESERVE."""
    return window - PANIC_LOG_RESERVE


def kva_shared_estimate(window):
    available = VM_MAX_KERNEL_ADDRESS - KERNEL_VIRT_BASE
    free = available - KVA_ESTIMATE_OVERHEAD - window - sum(KVA_CLAIMS.values())
    return int(free * SHARED_SHARE), int(free)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", default=str(pathlib.Path(__file__).resolve().parent.parent))
    ap.add_argument("--upstream-kernel", default=None,
                    help="patched upstream kernel checkout (default: <repo>/upstream/kernel)")
    args = ap.parse_args(argv)
    root = pathlib.Path(args.repo).resolve()
    up = pathlib.Path(args.upstream_kernel).resolve() if args.upstream_kernel else root / "upstream/kernel"
    boot_dir = up / "arch/arm64/boot"

    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    import product_profile as pp

    g = Gates()
    print("== 1. profile: memory window tiers ==")
    doc = pp.load_profile(pp.PROFILE)
    w = pp.memory_window(doc)
    probs = pp.mem_window_problems(doc)
    g.check(not probs, "device.memory.window is consistent", "; ".join(probs))
    g.check(w["default"] == 0x1F0000000, "default window 0x1F0000000 (7.75 GiB) is the switch-off cap")
    g.check(w["tiers"] == {"12gb": 0x2C0000000, "16gb": 0x3C0000000},
            "tiers: 12gb -> 0x2C0000000 (11 GiB), 16gb -> 0x3C0000000 (15 GiB)", repr(w["tiers"]))
    g.check(w["hard_limit"] == 0x480000000, "hard limit 0x480000000 (18 GiB)")
    g.check(w["align"] == 0x02000000, "alignment 0x02000000 (32 MiB)")
    g.check(w["pages"] == 40, "bootstrap table budget 40 pages")
    g.check(pp.resolve_mem_window(doc, "off") is None and pp.resolve_mem_window(doc, "default") is None,
            "off/default resolves to no memsize entry (payload unchanged)")
    for name, want in (("12gb", 0x2C0000000), ("16gb", 0x3C0000000)):
        g.check(pp.resolve_mem_window(doc, name) == want, "resolve %s -> %#x" % (name, want))
        g.check(pages_needed(want) <= w["pages"],
                "%s window %#x needs %d of 40 bootstrap pages" % (name, want, pages_needed(want)))

    print("== 2. loader source (patched upstream kernel) ==")
    if not (boot_dir / "src/conventions.h").is_file():
        g.check(False, "upstream kernel tree present at %s (run scripts/apply-patches.sh first)" % boot_dir)
    else:
        c = loader_constants(boot_dir)
        g.check(c["MAX_MEM_SIZE"] == w["default"], "conventions.h MAX_MEM_SIZE == profile default 0x1F0000000",
                repr(c["MAX_MEM_SIZE"]))
        g.check(c["MAX_MEM_SIZE_LIMIT"] == w["hard_limit"], "conventions.h MAX_MEM_SIZE_LIMIT == 0x480000000",
                repr(c["MAX_MEM_SIZE_LIMIT"]))
        g.check(c["BASE_ALIGN"] == w["align"], "conventions.h BASE_ALIGN == 0x02000000", repr(c["BASE_ALIGN"]))
        pay = (boot_dir / "src/payload.c").read_text(encoding="utf-8", errors="replace")
        win = (boot_dir / "src/window.c").read_text(encoding="utf-8", errors="replace")
        g.check('str_eq(name, "memsize")' in pay, "payload.c reads the memsize entry")
        g.check("parse_number(text, 16) & ~(BASE_ALIGN - 1)" in pay, "payload.c aligns memsize down to BASE_ALIGN")
        g.check("if (pi->max_mem > MAX_MEM_SIZE_LIMIT)" in pay, "payload.c clamps memsize to MAX_MEM_SIZE_LIMIT")
        g.check("uint64_t max_mem = pi->max_mem != 0 ? pi->max_mem : MAX_MEM_SIZE;" in win,
                "window.c uses MAX_MEM_SIZE when no memsize entry is present")
        g.check("if (best_size > max_mem)" in win and "best_size = max_mem;" in win,
                "window.c caps the window (and a forced physbase) at the memsize ceiling")

    print("== 3. kernel bootstrap budget ==")
    pages, ktxt = bootstrap_pages(up)
    g.check(pages is not None, "0002-platform-arm64.patch defines BOOTSTRAP_TABLE_SIZE (ARM_PGBYTES * N)")
    if pages:
        g.check(pages == w["pages"] == 40, "BOOTSTRAP_TABLE_SIZE is 40 pages of 4K", "pages=%d" % pages)
        g.check("ARM_PGBYTES * 20" not in ktxt, "old 20-page (8 GiB) bootstrap table is gone")
        g.check(pages_needed(w["hard_limit"]) <= pages,
                "18 GiB hard limit needs %d pages <= %d" % (pages_needed(w["hard_limit"]), pages))
        g.check(pages_needed(w["tiers"]["16gb"]) <= pages, "15 GiB tier needs 32 pages <= 40")
        g.check(pages_needed(w["default"]) <= 20,
                "7.75 GiB default still fits the old 20-page budget (18 <= 20)")
        mism = hunk_mismatches(ktxt)
        g.check(not mism,
                "every hunk of 0002-platform-arm64.patch matches its @@ line counts (XNU's own patch still applies)",
                "; ".join(mism[:3]))

    if not (boot_dir / "src/conventions.h").is_file():
        print("memory window: %d/%d checks passed, %d failed" % (g.passed, g.passed + g.failed, g.failed))
        return 1

    print("== 4. window policy on synthetic firmware maps ==")
    align, limit = c["BASE_ALIGN"], c["MAX_MEM_SIZE_LIMIT"]
    default_cap = c["MAX_MEM_SIZE"]
    # a 16 GB phone whose largest 32 MiB-aligned free block is 15.5 GiB, with the switch off
    win_off = choose_window(0x3E0000000, default_cap, align)
    g.check(win_off == 0x1F0000000 and boot_mem_size(win_off) >> 20 == 7935,
            "off: 16 GiB free block still gives the 7935 MB window (0x1F0000000 - 1 MiB)")
    # a 12 GB phone: 12 GiB minus 512 MiB reserved -> largest free block 11.5 GiB
    cap12 = parse_memsize("0x2C0000000", align, limit)
    win12 = choose_window(0x2E0000000, cap12 if cap12 else default_cap, align)
    g.check(win12 == 0x2C0000000 and boot_mem_size(win12) >> 20 == 11263,
            "12gb tier: 11.5 GiB free block -> 11 GiB window (memSize 11263 MB)")
    # a 16 GB phone: largest free block 15.5 GiB
    cap16 = parse_memsize("0x3C0000000", align, limit)
    win16 = choose_window(0x3E0000000, cap16 if cap16 else default_cap, align)
    g.check(win16 == 0x3C0000000 and boot_mem_size(win16) >> 20 == 15359,
            "16gb tier: 15.5 GiB free block -> 15 GiB window (memSize 15359 MB)")
    # the free block always governs when it is smaller than the tier cap
    g.check(choose_window(0x2E0000000, cap16, align) == 0x2E0000000,
            "16gb tier on a 12 GB phone: free block 11.5 GiB is kept, not the 15 GiB cap")
    # clamp / align rules of payload.c
    g.check(parse_memsize("0x600000000", align, limit) == 0x480000000,
            "memsize above the hard limit clamps to 18 GiB")
    g.check(parse_memsize("0x2C0000001", align, limit) == 0x2C0000000,
            "unaligned memsize is rounded down to 32 MiB")
    g.check(parse_memsize("", align, limit) == 0 and choose_window(0x3E0000000, default_cap, align) == default_cap,
            "no memsize entry leaves the default window untouched")

    print("== 5. static KVA budget estimate (zone VA 16 GiB kept, no 5/8 split) ==")
    for name, tier in sorted(w["tiers"].items()):
        shared, free = kva_shared_estimate(tier)
        g.check(shared >= SHARED_FLOOR[name],
                "%s window %d GiB: free KVA %.2f GiB -> shared data ~%.2f GiB (>= %.1f GiB floor)"
                % (name, tier >> 30, free / GIB, shared / GIB, SHARED_FLOOR[name] / GIB))
    shared0, _ = kva_shared_estimate(w["default"])
    g.check(shared0 > kva_shared_estimate(w["tiers"]["16gb"])[0],
            "larger window shrinks the shared data range VA (%.2f GiB -> %.2f GiB), documented not preset"
            % (shared0 / GIB, kva_shared_estimate(w["tiers"]["16gb"])[0] / GIB))

    total = g.passed + g.failed
    print("\nmemory window: %d/%d checks passed, %d failed" % (g.passed, total, g.failed))
    return 1 if g.failed else 0


if __name__ == "__main__":
    sys.exit(main())
