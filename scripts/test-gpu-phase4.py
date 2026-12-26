#!/usr/bin/env python3
"""GPU / Metal Phase 4 host regression tests (no hardware, no build).

Phase 4 items checked here:

  A. 256-IB dynamic submit (boot-arg gpu_ib256, default off): limit 128 -> 256, arrays allocated
     for nr_cmds, backend chunking (<= ADRENO8_HWCTX_MAX_IBS IBs per FIFO slot) and ring room math;
  B. GPU address-space reclaim + NO_RANGE diagnostic (boot-arg gpu_reclaim, default on): one trim /
     reap pass, one bounded wait (GPU_RECLAIM_WAIT_MS) on a pending fence, one final scan, then a
     rate-limited NO_RANGE line with the space state;
  C. AIR shader-cache key hardening (patches/annibale/0003): GPU chip id, driver bundle UUID
     (compiler/shader ABI), driver feature bits, plus the existing function-constant / descriptor
     inputs; Mesa ir3 cache keeps its build-UUID namespace, renderer (chip) and 0777/0666 permissions
     (checked by build-annibale-metal.sh); upstream ramfs keeps its mmap msync;
  D. BO pool evaluation: current kept-pool defaults stay (GPU_KEPT_BYTES 256 MiB, 512 slots, 60 s,
     gpu_keep=1); no spare pool / Turnip / metal2vulkan code is introduced.

Usage: python3 scripts/test-gpu-phase4.py --repo . [--upstream-kernel upstream/kernel]
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

MIB = 1 << 20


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


def read(path: pathlib.Path):
    return path.read_text(encoding="utf-8", errors="replace") if path.is_file() else ""


def c_int(text, name):
    m = re.search(r"(?m)^#define\s+%s\s+(\d+)u?" % re.escape(name), text)
    return int(m.group(1)) if m else None


# --- policy models mirroring the kernel arithmetic ----------------------------------------------

def submit_cmd_limit(ib256):
    return 256 if ib256 else 128


def ib_chunks(count, max_ibs):
    return [min(max_ibs, count - off) for off in range(0, count, max_ibs)]


def ring_words_needed(count):
    return 64 + 4 * count


def reclaim_model(initial_ok, after_trim_ok, after_wait_ok, pending, enabled=True, max_wait_ms=50):
    """Mirror of HakiosGPUUserClient::reclaimAddress: returns (ok, waits, waited_ms, passes)."""
    if initial_ok:
        return True, 0, 0, 0
    if not enabled:
        return False, 0, 0, 0
    passes = 1
    if after_trim_ok:
        return True, 0, 0, passes
    if pending == 0:
        return False, 0, 0, passes
    passes = 2
    return bool(after_wait_ok), 1, max_wait_ms, passes


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", default=str(pathlib.Path(__file__).resolve().parent.parent))
    ap.add_argument("--upstream-kernel", default=None,
                    help="patched upstream kernel checkout (default: <repo>/upstream/kernel)")
    args = ap.parse_args(argv)
    root = pathlib.Path(args.repo).resolve()
    up = pathlib.Path(args.upstream_kernel).resolve() if args.upstream_kernel else root / "upstream/kernel"
    g = Gates()

    p146 = root / "patches/kernel-0152-gpu-address-reclaim-retry-and-no-range.patch"
    p147 = root / "patches/kernel-0153-gpu-ib256-dynamic-submit.patch"
    p3 = root / "patches/annibale/0003-air-cache-key-chip-abi-features.patch"
    build = read(root / "scripts/build-annibale-metal.sh")

    print("== 1. patch contracts ==")
    t146, t147, t3 = read(p146), read(p147), read(p3)
    g.check(p146.is_file() and "GPU_RECLAIM_WAIT_MS" in t146 and '"gpu_reclaim", 1' in t146,
            "kernel-0152: reclaim retry switch gpu_reclaim default on, GPU_RECLAIM_WAIT_MS present")
    g.check(all(s in t146 for s in ("reclaimAddress", "gGPUClients", "dropKept", "hakios_gpu_space", "NO_RANGE")),
            "kernel-0152: trims every client's kept buffers, reaps, waits one fence, logs NO_RANGE state")
    g.check(p147.is_file() and '"gpu_ib256", 0' in t147 and "GPU_SUBMIT_CMDS_MAX     256" in t147,
            "kernel-0153: 256-IB switch gpu_ib256 default off, limit 256")
    g.check(all(s in t147 for s in ("IONew(uint64_t, request->nr_cmds)", "IONew(uint32_t, request->nr_cmds)",
                                    "IODelete(addresses, uint64_t", "IODelete(words, uint32_t")),
            "kernel-0153: addresses/words allocated for nr_cmds and freed on every exit")
    g.check(p3.is_file() and all(s in t3 for s in ("annibale-air-v3-chip-abi-features", "RW_AIR_CACHE_DRIVER_FEATURES",
                                                    "annibaleChipId", "rw_air_bundle_uuid", "LC_UUID")),
            "0003: AIR cache key adds chip id, bundle UUID, feature bits and bumps the tag")
    added = "\n".join(l[1:] for l in (t146 + "\n" + t147 + "\n" + t3).splitlines()
                      if l.startswith("+") and not l.startswith("+++")).lower()
    g.check(not any(s in added for s in ("turnip", "metal2vulkan", "m2v")),
            "no Turnip / metal2vulkan code in the lines the Phase 4 patches add")
    changed = [l[1:].strip() for l in t3.splitlines() if l.startswith("-") and not l.startswith("---")]
    g.check(len(changed) == 1 and "annibale-air-v2" in changed[0],
            "0003 replaces only the AIR cache version tag (function constants / descriptor inputs stay hashed)")

    print("== 2. patched tree contracts ==")
    bg = read(up / "drivers/iokit/BoardGPU.cpp")
    ag = read(up / "drivers/board/adreno_gen8.c")
    ramfs = read(up / "fs/ramfs/ramfs.c")
    if not bg:
        g.check(False, "patched BoardGPU.cpp present at upstream/kernel (run scripts/apply-patches.sh first)")
    else:
        g.check("HakiosGPUUserClient::reclaimAddress(uint64_t size)" in bg and "NO_RANGE: no address range" in bg,
                "BoardGPU.cpp: reclaimAddress() and rate-limited NO_RANGE line applied")
        g.check('TUNABLE(uint32_t, gGPUReclaim, "gpu_reclaim", 1)' in bg,
                "BoardGPU.cpp: gpu_reclaim default 1 (boot-arg 0 restores old refusal)")
        g.check("uint32_t cmdLimit = gGPUIB256 != 0 ? GPU_SUBMIT_CMDS_MAX : GPU_SUBMIT_CMDS;" in bg
                and 'TUNABLE(uint32_t, gGPUIB256, "gpu_ib256", 0)' in bg,
                "BoardGPU.cpp: gpu_ib256=0 keeps the 128-command limit; =1 raises it to 256")
        g.check("#define GPU_KEPT                512" in bg and "#define GPU_KEPT_BYTES          (256ull << 20)" in bg
                and "#define GPU_KEPT_SECONDS        60" in bg and '"gpu_keep", 1' in bg,
                "BO pool unchanged: kept 256 MiB / 512 slots / 60 s, gpu_keep=1 (D-24)")
        g.check("gpu_spare" not in bg and "gSpares" not in bg,
                "BO spare pool not enabled in Phase 4 (evaluated, deferred)")
        g.check("hakios_gpu_address(size)" in bg, "allocator still one first-fit address space (no Turnip path)")

    max_ibs = c_int(ag, "ADRENO8_HWCTX_MAX_IBS")
    ring_words = c_int(ag, "ADRENO8_RING_WORDS")
    g.check(max_ibs is not None and ring_words is not None,
            "adreno_gen8.c: ADRENO8_HWCTX_MAX_IBS (%s) and ADRENO8_RING_WORDS (%s)" % (max_ibs, ring_words))
    chunk_loop = "for (uint32_t off = 0; off < count; off += ADRENO8_HWCTX_MAX_IBS)"
    g.check(chunk_loop in ag, "adreno_gen8.c: hwsched path splits >ADRENO8_HWCTX_MAX_IBS IBs into FIFO chunks")
    g.check(all(s in ramfs for s in ("rn_mapped_write", "ramfs_sync_mapping", "UBC_PUSHDIRTY | UBC_SYNC")),
            "ramfs.c: mmap'd dirty pages are msynced (UBC_PUSHDIRTY | UBC_SYNC) before read/sync")
    g.check(all(s in build for s in ("-Dshader-cache=enabled", "fchmod(fd, 0666)", "chmod(path, 0777)",
                                     "get_darwin_macho_uuid", "renderer = fd_dev_name(compiler->dev_id)",
                                     "annibale-air-v3-chip-abi-features", "0003-*")),
            "build-annibale-metal.sh: shader-cache enabled, Mesa 0015 permissions/UUID/renderer verified, 0003 applied")

    print("== 3. 256-IB policy model ==")
    g.check(submit_cmd_limit(False) == 128 and submit_cmd_limit(True) == 256,
            "cmd limit: off=128 (unchanged), on=256")
    if max_ibs:
        for n in (1, 63, 64, 65, 128, 200, 256):
            chunks = ib_chunks(n, max_ibs)
            g.check(sum(chunks) == n and all(1 <= c <= max_ibs for c in chunks),
                    "n=%3d IBs -> %d chunk(s) of <= %d" % (n, len(chunks), max_ibs))
        g.check(ib_chunks(256, max_ibs) == [64, 64, 64, 64], "256 IBs split into 4 FIFO chunks of 64")
    if ring_words:
        g.check(ring_words_needed(256) <= ring_words,
                "ring room for 256 IBs: %d words <= ADRENO8_RING_WORDS %d" % (ring_words_needed(256), ring_words))

    print("== 4. reclaim policy model ==")
    g.check(reclaim_model(True, False, False, 0) == (True, 0, 0, 0), "address found at once: no trim, no wait")
    g.check(reclaim_model(False, True, False, 0) == (True, 0, 0, 1), "found after trim/reap (kept buffers): 1 pass, no wait")
    g.check(reclaim_model(False, False, True, 123) == (True, 1, 50, 2), "found on final scan after one 50 ms wait")
    g.check(reclaim_model(False, False, False, 123) == (False, 1, 50, 2), "refused after one wait (never waits twice)")
    g.check(reclaim_model(False, False, True, 0) == (False, 0, 0, 1), "nothing given back to wait for: refuse after trim pass")
    g.check(reclaim_model(False, True, True, 7, enabled=False) == (False, 0, 0, 0), "gpu_reclaim=0: old refusal, no trim/wait")

    print("== 5. BO pool evaluation ==")
    g.check("#define GPU_KEPT_BYTES          (256ull << 20)" in bg,
            "kept pool ceiling 256 MiB per client stays (kernel-0109 / D-24)")
    g.check(bg.count("hakios_gpu_trim_all") >= 2,
            "memory-pressure trim path present (gemNew retry + trim tick)")
    g.check("size > GPU_KEPT_BYTES / 4" in bg,
            "kept-pool single-buffer ceiling cap/4 = 64 MiB unchanged")

    total = g.passed + g.failed
    print("\ngpu phase 4: %d/%d checks passed, %d failed" % (g.passed, total, g.failed))
    return 1 if g.failed else 0


if __name__ == "__main__":
    sys.exit(main())
