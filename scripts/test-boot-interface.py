#!/usr/bin/env python3
"""Boot-chain interface contract tests: OpenDuet UEFI -> XNULoader -> XNU 12377 arm64e -> Darwin.

Runs on any host (Linux / macOS / Windows) without hardware and without building anything:

    python3 scripts/test-boot-interface.py --repo .
    python3 scripts/test-boot-interface.py --repo . --artifacts out-artifacts --strict
    python3 scripts/test-boot-interface.py --repo . --uefi-upstream upstream/uefi

What is checked:
  1. provenance and licences (upstream.lock pins, module manifests, patch series, provided UEFI snapshot);
  2. haotian / SM8750 board adaptation (never K90/annibale values, never K90 payload base);
  3. XNULoader build flags, XNUP payload layout, PE32+ relocation compatibility;
  4. EFI entry contract and every UEFI Boot/Runtime service XNULoader calls is implemented by the UEFI;
  5. memory map, framebuffer/GOP, device tree, kernel Mach-O and boot_args contracts on both sides;
  6. ExitBootServices: XNULoader deliberately keeps UEFI resident (never calls it) - asserted;
  7. built artifacts (when --artifacts DIR is given): OpenDuet.bin / OpenDuet.fd / loader.efi /
     mach.development.bcm2837 / launchd / root.img / haotian-unified.xnup / boot-payload manifest.

Exit status 0 only when every selected check passes.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import struct
import subprocess
import sys
import tempfile

XNUP_MAGIC = 0x50554E58
PAYLOAD_BASE_HAOTIAN = 0xB9000000
PAYLOAD_MAX_HAOTIAN = 0x04000000
KERNEL_VIRT_BASE = 0xFFFFFFF004000000
KERNEL_LINK_OFFSET = 0x03000000
MACHO_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C


class Gates:
    def __init__(self) -> None:
        self.passed = 0
        self.failed = 0
        self.failures: list[str] = []

    def check(self, cond: bool, label: str, detail: str = "") -> bool:
        if cond:
            self.passed += 1
            print(f"  ok   {label}")
        else:
            self.failed += 1
            self.failures.append(label)
            print(f"  FAIL {label}" + (f" ({detail})" if detail else ""))
        return bool(cond)

    def ok(self, label: str, detail: str = "") -> None:
        self.check(True, label, detail)

    def fail(self, label: str, detail: str = "") -> None:
        self.check(False, label, detail)

    def contains(self, path: pathlib.Path, lit: str, label: str) -> bool:
        if not path.is_file():
            return self.check(False, label, f"missing {path.name}")
        return self.check(lit in path.read_text(encoding="utf-8", errors="replace"), label,
                          f"{lit!r} not in {path.name}")

    def rex(self, path: pathlib.Path, pattern: str, label: str, flags: int = 0) -> bool:
        if not path.is_file():
            return self.check(False, label, f"missing {path.name}")
        return self.check(re.search(pattern, path.read_text(encoding="utf-8", errors="replace"), flags) is not None,
                          label, f"pattern {pattern!r} not in {path.name}")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: pathlib.Path) -> str:
    return sha256_bytes(path.read_bytes())


def parse_lock(path: pathlib.Path) -> dict:
    entries, cur = {}, None
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            cur = line[1:-1].strip()
            entries[cur] = {}
        elif "=" in line and cur:
            k, v = line.split("=", 1)
            entries[cur][k.strip()] = v.strip()
    return entries


def parse_xnup(blob: bytes) -> list[tuple[str, bytes]]:
    if len(blob) < 8:
        raise ValueError("XNUP too short")
    magic, size = struct.unpack_from("<II", blob)
    if magic != XNUP_MAGIC:
        raise ValueError(f"not XNUP (magic {magic:#x})")
    if 8 + size > len(blob):
        raise ValueError("XNUP size runs past the blob")
    body, at, out = blob[8:8 + size], 0, []
    while at + 24 <= len(body):
        name_raw, length, _ = struct.unpack_from("<16sII", body, at)
        name = name_raw.rstrip(b"\0").decode("utf-8", errors="replace")
        if not name:
            break
        at += 24
        if at + length > len(body):
            raise ValueError(f"XNUP entry {name} runs past the payload")
        out.append((name, body[at:at + length]))
        at += length + (-length % 16)
    return out


def check_pe(path: pathlib.Path, gates: Gates, label_prefix: str, need_strings: tuple[bytes, ...] = ()) -> dict | None:
    if not path.is_file() or path.stat().st_size == 0:
        gates.fail(f"{label_prefix}: present and non-empty", f"missing {path}")
        return None
    d = path.read_bytes()
    if d[:2] != b"MZ":
        gates.fail(f"{label_prefix}: PE image (MZ)", path.name)
        return None
    pe = struct.unpack_from("<I", d, 0x3C)[0]
    ok = d[pe:pe + 4] == b"PE\0\0"
    machine = struct.unpack_from("<H", d, pe + 4)[0]
    opt_size = struct.unpack_from("<H", d, pe + 20)[0]
    magic = struct.unpack_from("<H", d, pe + 24)[0]
    subsystem = struct.unpack_from("<H", d, pe + 24 + 68)[0]
    image_size = struct.unpack_from("<I", d, pe + 24 + 56)[0]
    reloc_rva, reloc_size = struct.unpack_from("<II", d, pe + 24 + 112 + 5 * 8)
    gates.check(ok and machine == 0xAA64 and magic == 0x20B and subsystem == 10,
                f"{label_prefix}: PE32+ AArch64 EFI application (subsystem 10)",
                f"machine=0x{machine:x} magic=0x{magic:x} subsystem={subsystem}")
    gates.check(opt_size >= 112 + 6 * 8 and reloc_rva != 0 and reloc_size != 0 and
                reloc_rva + reloc_size <= image_size,
                f"{label_prefix}: DIR64 base relocation table present for arbitrary load address")
    for lit in need_strings:
        gates.check(lit in d, f"{label_prefix}: contains {lit.decode('ascii', 'replace')!r}")
    return {"bytes": len(d), "sha256": sha256_bytes(d), "machine": machine, "subsystem": subsystem,
            "image_base": struct.unpack_from("<Q", d, pe + 24 + 24)[0], "reloc_size": reloc_size}


def check_macho(path: pathlib.Path, gates: Gates, label_prefix: str, want_arch: str = "arm64e") -> dict | None:
    if not path.is_file() or path.stat().st_size == 0:
        gates.fail(f"{label_prefix}: present and non-empty", f"missing {path}")
        return None
    d = path.read_bytes()
    magic = struct.unpack_from("<I", d, 0)[0]
    if magic != MACHO_MAGIC_64 or len(d) < 32:
        gates.fail(f"{label_prefix}: 64-bit little-endian Mach-O", f"magic 0x{magic:x}")
        return None
    cputype, cpusubtype, filetype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from("<IIIIIII", d, 4)
    subtype = cpusubtype & 0xFFFFFF
    gates.check(cputype == CPU_TYPE_ARM64, f"{label_prefix}: Mach-O cputype ARM64")
    if want_arch == "arm64e":
        gates.check(subtype == 2, f"{label_prefix}: Mach-O cpusubtype arm64e (2)", f"got {subtype}")
    else:
        gates.check(subtype in (0, 1), f"{label_prefix}: Mach-O cpusubtype arm64 (0/1)", f"got {subtype}")
    segs, entry, off, end = [], None, 32, 32 + sizeofcmds
    for i in range(ncmds):
        if off + 8 > end:
            gates.fail(f"{label_prefix}: load command {i} inside sizeofcmds")
            break
        cmd, cmdsize = struct.unpack_from("<II", d, off)
        if cmdsize < 8 or off + cmdsize > end:
            gates.fail(f"{label_prefix}: load command {i} size sane")
            break
        if cmd == 0x19 and cmdsize >= 72:  # LC_SEGMENT_64
            segname, vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<16sQQQQ", d, off + 8)
            segs.append({"name": segname.rstrip(b"\0").decode("ascii", "replace"),
                         "vmaddr": vmaddr, "vmsize": vmsize, "fileoff": fileoff, "filesize": filesize})
        elif cmd == 0x5 and cmdsize >= 16 + 33 * 8:  # LC_UNIXTHREAD (arm64 thread state)
            entry = struct.unpack_from("<Q", d, off + 16 + 32 * 8)[0]
        off += cmdsize
    real = [s for s in segs if s["vmsize"] != 0]
    vm_lo = min((s["vmaddr"] for s in real), default=0)
    vm_hi = max((s["vmaddr"] + s["vmsize"] for s in real), default=0)
    gates.check(len(real) >= 1, f"{label_prefix}: has LC_SEGMENT_64 segments", f"{len(real)}")
    gates.check(vm_lo >= KERNEL_VIRT_BASE + KERNEL_LINK_OFFSET,
                f"{label_prefix}: lowest segment VA >= KERNEL_VIRT_BASE+KERNEL_LINK_OFFSET (0x{KERNEL_VIRT_BASE + KERNEL_LINK_OFFSET:x})",
                f"vm_lo=0x{vm_lo:x}")
    gates.check(entry is not None and vm_lo <= entry < vm_hi,
                f"{label_prefix}: LC_UNIXTHREAD pc inside segments", f"pc={entry and hex(entry)}")
    gates.check(b"xnu-12377" in d, f"{label_prefix}: contains xnu-12377 version string")
    if want_arch == "arm64e":
        gates.check(b"__pac_keys" in d, f"{label_prefix}: contains __pac_keys section (arm64e PAC)")
    return {"bytes": len(d), "sha256": sha256_bytes(d), "entry": entry, "vm_lo": vm_lo, "vm_hi": vm_hi,
            "segments": [s["name"] for s in real]}


def verify_sha256sums(base: pathlib.Path, gates: Gates, label: str) -> None:
    f = base / "SHA256SUMS"
    if not f.is_file():
        gates.fail(f"{label}: SHA256SUMS present", str(f))
        return
    bad, count = 0, 0
    for line in f.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            bad += 1
            continue
        want, name = parts[0], parts[1].lstrip("*")
        p = base / name
        count += 1
        if not p.is_file() or sha256_file(p) != want:
            bad += 1
            gates.fail(f"{label}: SHA256SUMS entry {name}", "missing or mismatch")
    gates.check(count > 0 and bad == 0, f"{label}: all {count} SHA256SUMS entries verify")


def check_provenance(root: pathlib.Path, gates: Gates) -> None:
    print("== 1. provenance, pins, licences ==")
    lock_path = root / "upstream.lock"
    if not lock_path.is_file():
        gates.fail("upstream.lock present")
        return
    lock = parse_lock(lock_path)
    kernel = lock.get("kernel", {})
    xnuloader = lock.get("xnuloader", {})
    uefi = lock.get("uefi", {})
    gates.check(xnuloader.get("sha") == kernel.get("sha") and bool(kernel.get("sha")),
                "upstream.lock [xnuloader].sha == [kernel].sha")
    gates.check(xnuloader.get("path") == "arch/arm64/boot", "upstream.lock [xnuloader].path == arch/arm64/boot")
    gates.check(xnuloader.get("license") == "APSL-2.0", "upstream.lock [xnuloader].license == APSL-2.0")
    gates.check(uefi.get("sha") == "34f62f9b00028eab92c50f7224890354f31160e0" and uefi.get("ref") == "v0.8.0",
                "upstream.lock [uefi] pins xnu-uefi v0.8.0 (34f62f9b)")

    mod_path = root / "boot/xnuloader/module.json"
    gates.check(mod_path.is_file(), "boot/xnuloader/module.json present")
    if mod_path.is_file():
        mod = json.loads(mod_path.read_text(encoding="utf-8"))
        up = mod.get("upstream", {})
        gates.check(up.get("sha") == kernel.get("sha") and up.get("subdir") == "arch/arm64/boot",
                    "boot/xnuloader/module.json tracks the kernel pin at arch/arm64/boot")
        gates.check(mod.get("version") == "XNULOADER v3", "module manifest version XNULOADER v3")
        gates.check(mod.get("license", {}).get("spdx") == "APSL-2.0", "module manifest licence APSL-2.0")
        gates.check(mod.get("build", {}).get("default_cflags") ==
                    f"-DPAYLOAD_BASE=0x{PAYLOAD_BASE_HAOTIAN:X}ULL -DPAYLOAD_MAX_SIZE=0x{PAYLOAD_MAX_HAOTIAN:08X}ULL",
                    "module manifest haotian payload flags 0xB9000000 / 0x04000000")

    kernel_dir = root / "upstream/kernel"
    boot_dir = kernel_dir / "arch/arm64/boot"
    if boot_dir.is_dir():
        gates.contains(boot_dir / "loader.c", "XNULOADER v3", "XNULOADER v3 banner in arch/arm64/boot/loader.c")
        gates.contains(kernel_dir / "NOTICE.md", "arch/arm64/boot/", "kernel NOTICE.md covers arch/arm64/boot/ (APSL-2.0)")
        gates.contains(kernel_dir / "NOTICE.md", "xnuloader", "kernel NOTICE.md records former xnuloader/ lineage")
        gates.contains(kernel_dir / "CHANGELOG.md", "base/xnuloader/", "kernel CHANGELOG.md records base/xnuloader -> arch/arm64/boot")
        gates.check((kernel_dir / "LICENSES/other/APSL-2.0").is_file(), "kernel LICENSES/other/APSL-2.0 present")
        gates.check((boot_dir / "build.sh").is_file() and (boot_dir / "mkpayload.py").is_file(),
                    "XNULoader upstream build.sh and mkpayload.py present in pinned tree")
        if (kernel_dir / ".git").exists():
            head = subprocess.run(["git", "-C", str(kernel_dir), "rev-parse", "HEAD"], capture_output=True, text=True)
            gates.check(head.returncode == 0 and head.stdout.strip() == kernel.get("sha"),
                        "upstream/kernel checkout HEAD equals upstream.lock [kernel] pin")
    else:
        gates.fail("upstream/kernel checkout present (run scripts/sync-upstream.sh)")

    umod_path = root / "uefi/module.json"
    gates.check(umod_path.is_file(), "uefi/module.json present")
    if umod_path.is_file():
        um = json.loads(umod_path.read_text(encoding="utf-8"))
        uup = um.get("upstream", {})
        gates.check(uup.get("sha") == uefi.get("sha") and uup.get("ref") == "v0.8.0" and
                    uup.get("subdir") == "boot/opencore", "uefi/module.json tracks upstream.lock [uefi] at boot/opencore")
        ps = uup.get("patch_series", {})
        series = ps.get("files") if isinstance(ps.get("files"), list) else (
            [{"file": ps.get("file", ""), "sha256": ps.get("sha256")}] if ps.get("file") else [])
        gates.check(bool(series), "uefi patch series lists its files")
        for frec in series:
            pf = root / str(frec.get("file", ""))
            gates.check(pf.is_file(), f"uefi patch file present: {frec.get('file')}")
            if pf.is_file():
                gates.check(sha256_file(pf) == frec.get("sha256"),
                            f"uefi patch sha256 matches module.json: {pf.name}")
        gates.check((root / "uefi/repo/boot/opencore/Platform/OpenDuet/OpenDuet.c").is_file(),
                    "provided UEFI source snapshot uefi/repo/boot/opencore present")
        gates.check((root / "uefi/repo/NOTICE.md").is_file() and
                    (root / "uefi/repo/LICENSES/other/APSL-2.0").is_file(), "provided UEFI licence notices present")
        for rel, rec in (um.get("preserved_outputs") or {}).items():
            p = root / "uefi" / rel
            if not p.is_file():
                gates.fail(f"preserved UEFI output {rel} present")
                continue
            gates.check(p.stat().st_size == rec.get("bytes", p.stat().st_size) and
                        sha256_file(p) == rec.get("sha256"), f"preserved UEFI output {rel} hash matches manifest")


def check_board_haotian(root: pathlib.Path, gates: Gates) -> None:
    print("== 2. haotian / SM8750 board adaptation (not K90) ==")
    board = root / "board.dts"
    soc = root / "soc.dtsi"
    if not board.is_file() or not soc.is_file():
        gates.fail("board.dts and soc.dtsi present")
        return
    bt = board.read_text(encoding="utf-8", errors="replace")
    st = soc.read_text(encoding="utf-8", errors="replace")
    for lit in ('name = "haotian"', 'soc = "sm8750"', 'description = "Xiaomi 15 Pro"', 'fb-base = <0xFC800000>'):
        gates.check(lit in bt, f"board.dts has haotian marker: {lit}")
    for lit in ("io-base = <0x00100000>", "io-size = <0x7FF00000>", "gic-dist = <0x16000000>",
                "gic-redist = <0x16080000>", "gic-redist-size = <0x200000>", "gic-redist-stride = <0x40000>",
                "ufs = <0x01d84000>", "cores = <8>", "core-shift = <8>", "small-cores = <0x3f>",
                'psci = "smc"'):
        gates.check(lit in st, f"soc.dtsi platform value: {lit}")
    gates.check("tlmm = <0x0f100000>" in st, "soc.dtsi pins.tlmm = 0x0f100000")
    gates.check("annibale" not in bt.lower() and "annibale" not in st.lower(),
                "board package is not K90/annibale")
    gates.check("0xF0000000" not in bt and "0x03700000" not in st,
                "board package carries no K90 payload base/cap (0xF0000000/0x03700000)")

    k90 = root / "upstream/sm8750-k90/common/devices/annibale.conf"
    if k90.is_file():
        kt = k90.read_text(encoding="utf-8", errors="replace")
        gates.check("PAYLOAD_BASE=0xF0000000" in kt and "PAYLOAD_CAP=0x03700000" in kt,
                    "K90 reference pins 0xF0000000/0x03700000 (contrast only, not copied)")
    # the generated loader table, when a build has run
    plat = root / "upstream/kernel/build/boards/platforms.h"
    if plat.is_file():
        pt = plat.read_text(encoding="utf-8", errors="replace")
        m = re.search(r"static const struct platform platform_haotian = \{(.*?)\};", pt, re.S)
        gates.check(m is not None and "annibale" not in pt, "generated platforms.h has platform_haotian and no annibale")
        if m:
            blk = m.group(1)
            for lit in (".io_base = 0x00100000", ".io_size = 0x7ff00000", ".fb_base = 0xfc800000",
                        ".gic_dist = 0x16000000", ".cores = 8", ".core_shift = 8", ".small_cores = 0x3f"):
                gates.check(lit in blk, f"generated platform_haotian has {lit}")


def check_xnuloader_module(root: pathlib.Path, gates: Gates) -> None:
    print("== 3. XNULoader flags, payload and kernel-image contract ==")
    build = root / "boot/xnuloader/build.sh"
    gates.contains(build, "-DPAYLOAD_BASE=0xB9000000ULL", "adapter enforces haotian PAYLOAD_BASE=0xB9000000")
    gates.contains(build, "-DPAYLOAD_MAX_SIZE=0x04000000ULL", "adapter enforces haotian PAYLOAD_MAX_SIZE=0x04000000")
    gates.contains(build, "xnuloader/build.sh", "adapter self-identifies as boot/xnuloader")
    gates.contains(build, "platform_haotian", "adapter checks generated platform_haotian")
    gates.contains(build, "annibale", "adapter rejects annibale/K90 table")
    boot = root / "upstream/kernel/arch/arm64/boot"
    if not boot.is_dir():
        gates.fail("XNULoader source tree present at upstream/kernel/arch/arm64/boot")
        return
    conv = boot / "src/conventions.h"
    gates.contains(conv, "#define PAYLOAD_MAGIC       0x50554E58u", "XNUP magic 0x50554E58")
    gates.contains(conv, "KERNEL_VIRT_BASE    0xFFFFFFF004000000ULL", "KERNEL_VIRT_BASE 0xFFFFFFF004000000")
    gates.contains(conv, "KERNEL_LINK_OFFSET  0x03000000ULL", "KERNEL_LINK_OFFSET 0x03000000")
    gates.contains(conv, "BASE_ALIGN          0x02000000ULL", "memory window alignment 32 MB")
    gates.contains(conv, "MAX_MEM_SIZE        0x1F0000000ULL", "MAX_MEM_SIZE 0x1F0000000")
    gates.contains(conv, "#define MAX_MEM_SIZE_LIMIT  0x480000000ULL", "MAX_MEM_SIZE_LIMIT 0x480000000 (18 GiB window cap)")
    gates.contains(conv, "#define PAYLOAD_MAX_SIZE    0x04000000ULL", "default payload max 0x04000000")
    xnu = boot / "src/xnu.h"
    gates.contains(xnu, "#define BOOT_LINE_LENGTH 1024", "boot_args command line length 1024 (XNU 12377)")
    for field in ("uint16_t revision;", "uint16_t version;", "uint64_t virtBase;", "uint64_t physBase;",
                  "uint64_t memSize;", "uint64_t topOfKernelData;", "struct boot_video video;",
                  "uint64_t deviceTreeP;", "uint32_t deviceTreeLength;", "char commandLine[BOOT_LINE_LENGTH];",
                  "uint64_t bootFlags;", "uint64_t memSizeActual;"):
        gates.check(field in xnu.read_text(encoding="utf-8", errors="replace"), f"boot_args has {field}")
    run = boot / "src/run.c"
    for lit, label in (("ba->revision = 2;", "boot_args.revision = 2"),
                       ("ba->version = 2;", "boot_args.version = 2"),
                       ("ba->virtBase = KERNEL_VIRT_BASE;", "boot_args.virtBase"),
                       ("ba->physBase = phys_base;", "boot_args.physBase"),
                       ("ba->memSize = win_size - PANIC_LOG_RESERVE;", "boot_args.memSize excludes panic log"),
                       ("ba->topOfKernelData = top;", "boot_args.topOfKernelData"),
                       ("ba->deviceTreeP = dt_pa - slide;", "boot_args.deviceTreeP"),
                       ("ba->deviceTreeLength = dt_len;", "boot_args.deviceTreeLength"),
                       ('dt_prop_str(&w, "darwin-board", plat->name);', "FDT /chosen/darwin-board = platform name"),
                       ('dt_prop_u64(&w, "dram-base", phys_base);', "FDT /chosen/dram-base"),
                       ('dt_prop_u64(&w, "dram-size", win_size);', "FDT /chosen/dram-size"),
                       ('dt_prop(&w, "random-seed", seed, sizeof(seed));', "FDT /chosen/random-seed (256 B for Darwin 26)"),
                       ('dt_prop_u64(&w, "boot-epoch", epoch);', "FDT /chosen/boot-epoch"),
                       ('dt_prop_u32(&w, "display-scale", id.scale);', "FDT /chosen/display-scale"),
                       ('dt_prop(&w, "display-size", size, sizeof(size));', "FDT /chosen/display-size"),
                       ('ba->video.v_baseAddr = SCREEN.base;', "boot_args.video.v_baseAddr = GOP fb_base"),
                       ('ba->video.v_display = verbose ? 0 : 1;', "boot_args.video.v_display"),
                       ('ba->video.v_rowBytes = SCREEN.stride;', "boot_args.video.v_rowBytes"),
                       ('ba->video.v_width = SCREEN.width;', "boot_args.video.v_width"),
                       ('ba->video.v_height = SCREEN.height;', "boot_args.video.v_height"),
                       ('ba->video.v_depth = 32;', "boot_args.video.v_depth = 32"),
                       ('dt_begin(&w, "cpus");', "FDT /cpus node"),
                       ('psci_call(PSCI_AFFINITY_INFO', "PSCI affinity probe for SMP cores"),
                       ("kernel_pac_setup(kernel, pi.kernel_size, mh, slide, kern_lo, kern_hi);", "arm64e kernel PAC setup"),
                       ('print("jumping to %x\\n", entry_va + slide);', "jump target entry_va+slide")):
        gates.check(lit in run.read_text(encoding="utf-8", errors="replace"), f"run.c: {label}")
    kboard = root / "upstream/kernel/drivers/board/board.c"
    gates.contains(kboard, "darwin-board", "XNU reads /chosen/darwin-board")
    payload = boot / "src/payload.c"
    gates.contains(payload, 'str_eq(name, "kernel")', "XNULoader reads XNUP entry 'kernel'")
    gates.contains(payload, 'str_eq(name, "ramdisk")', "XNULoader reads XNUP entry 'ramdisk'")
    gates.contains(payload, 'str_eq(name, "cmdline")', "XNULoader reads XNUP entry 'cmdline'")
    gates.contains(payload, 'str_eq(name, "identity")', "XNULoader reads XNUP entry 'identity'")
    gates.contains(payload, 'str_eq(name, "memsize")', "XNULoader reads XNUP entry 'memsize' (memory window ceiling)")
    gates.contains(payload, "MAX_MEM_SIZE_LIMIT", "payload.c clamps memsize to MAX_MEM_SIZE_LIMIT")
    gates.contains(payload, "pi->max_mem = parse_number(text, 16) & ~(BASE_ALIGN - 1);",
                  "payload.c aligns memsize down to BASE_ALIGN (32 MiB)")
    winc = boot / "src/window.c"
    gates.contains(winc, "uint64_t max_mem = pi->max_mem != 0 ? pi->max_mem : MAX_MEM_SIZE;",
                  "window.c defaults the window cap to MAX_MEM_SIZE when no memsize entry is present")
    gates.contains(winc, "if (best_size > max_mem) {", "window.c caps the chosen window at the memsize ceiling")
    gates.contains(winc, "best_size = max_mem;", "window.c honours the memsize ceiling for a forced physbase")
    kp = root / "upstream/kernel/kernel/patches/0002-platform-arm64.patch"
    if kp.is_file():
        ktxt = kp.read_text(encoding="utf-8", errors="replace")
        gates.contains(kp, "#define BOOTSTRAP_TABLE_SIZE (ARM_PGBYTES * 40)",
                      "XNU bootstrap page tables raised to 40 pages of 4K (covers the 18 GiB window cap)")
        gates.check("ARM_PGBYTES * 20" not in ktxt, "the old 20-page bootstrap table (8 GiB) is gone")
    else:
        gates.fail("XNU 0002-platform-arm64.patch present for the bootstrap budget")
    gates.contains(payload, "MH_MAGIC_64", "kernel_layout validates 64-bit Mach-O")
    gates.contains(payload, "LC_SEGMENT_64", "kernel_layout walks LC_SEGMENT_64")
    gates.contains(payload, "LC_UNIXTHREAD", "kernel_layout takes entry from LC_UNIXTHREAD")


def check_uefi_interface(root: pathlib.Path, gates: Gates) -> None:
    print("== 4. OpenDuet UEFI -> XNULoader interface ==")
    boot = root / "upstream/kernel/arch/arm64/boot"
    legacy = root / "upstream/bootloader/Platform/OpenDuet"
    provided = root / "uefi/repo/boot/opencore/Platform/OpenDuet"
    provided_c = provided / "OpenDuet.c"
    if not provided_c.is_file():
        gates.fail("provided UEFI OpenDuet source present at uefi/repo/boot/opencore/Platform/OpenDuet")
        return
    ptext = provided_c.read_text(encoding="utf-8", errors="replace")
    ltext = (legacy / "OpenDuet.c").read_text(encoding="utf-8", errors="replace") if (legacy / "OpenDuet.c").is_file() else ""
    gates.check("static const uint8_t *payload_entry" in ptext or "payload_entry(" in ptext,
                "provided OpenDuet reads XNUP payload entries")
    gates.contains(provided_c, "PAYLOAD_MAGIC", "provided OpenDuet XNUP magic")
    gates.contains(provided_c, '"loader.efi"', "provided OpenDuet extracts loader.efi from the payload")
    gates.contains(provided_c, '"usb-driver"', "provided OpenDuet reads the usb-driver recipe from the payload")
    gates.contains(provided_c, "usb_find(usb, usb_size)", "provided OpenDuet installs the SM8750 USB driver recipe")
    gates.contains(provided_c, "0xaa64", "provided OpenDuet PE loader requires AArch64")
    gates.contains(provided_c, "0x20b", "provided OpenDuet PE loader requires PE32+")
    gates.contains(provided_c, "load_options", "provided OpenDuet sets LoadOptions (UTF-16 cmdline)")
    gates.contains(provided_c, "duet_call_image", "provided OpenDuet starts loader entry")
    if ltext:
        gates.contains(legacy / "OpenDuet.c", '"loader.efi"', "stable OpenDuet extracts loader.efi from the payload")
        gates.contains(legacy / "OpenDuet.c", "load_options", "stable OpenDuet sets LoadOptions (UTF-16 cmdline)")

    if not boot.is_dir():
        gates.fail("XNULoader source present")
        return
    loader_text = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in [boot / "loader.c", *sorted((boot / "src").glob("*.c"))])
    gates.contains(boot / "loader.c", "efi_main(efi_handle image, efi_system_table *st)", "XNULoader entry efi_main(handle, system_table)")
    # every Boot Service / Runtime Service / System Table member the loader actually uses
    used_bs = sorted(set(re.findall(r"BS->([a-z_]+)", loader_text)))
    used_rt = sorted(set(re.findall(r"ST->rt->([a-z_]+)", loader_text)))
    assigned_bs = set(re.findall(r"\bbs\.([a-z_]+)\s*=", ptext))
    assigned_rt = set(re.findall(r"\brt\.([a-z_]+)\s*=", ptext))
    missing_bs = [s for s in used_bs if s not in assigned_bs]
    missing_rt = [s for s in used_rt if s not in assigned_rt]
    gates.check(not missing_bs, f"provided OpenDuet implements all {len(used_bs)} Boot Services used by XNULoader",
                f"missing: {', '.join(missing_bs)}")
    gates.check(not missing_rt, f"provided OpenDuet implements all {len(used_rt)} Runtime Services used by XNULoader",
                f"missing: {', '.join(missing_rt)}")
    gates.check("ST->con_out" in loader_text, "loader uses System Table ConOut for console output")
    for lit in ("ST->tables", "ST->nr_tables"):
        gates.check(lit in loader_text, f"loader reads configuration tables via {lit}")
    gates.contains(provided_c, "EFI_GOP_GUID", "provided OpenDuet publishes GOP")
    gates.contains(provided_c, "EFI_RNG_GUID", "provided OpenDuet publishes EFI_RNG (Darwin 26 entropy)")
    gates.contains(provided_c, "gop_mode.fb_base", "provided OpenDuet GOP mode reports fb_base")
    gates.contains(provided_c, "EFI_DTB_TABLE_GUID", "provided OpenDuet installs the DTB configuration table")
    gates.check("EFI_GOP_GUID            { 0x9042a9de, 0x23dc, 0x4a38" in (provided / "Efi.h").read_text(encoding="utf-8", errors="replace"),
                "provided OpenDuet GOP GUID matches loader/uefi spec (0x9042a9de...)")
    gates.check("0x3152bca5, 0xeade, 0x433d" in (provided / "Efi.h").read_text(encoding="utf-8", errors="replace")
                and "0x3152bca5, 0xeade, 0x433d" in (boot / "efi.h").read_text(encoding="utf-8", errors="replace"),
                "RNG protocol GUID identical in OpenDuet and XNULoader")
    gates.contains(boot / "src/run.c", "EFI_RNG_PROTOCOL_GUID", "loader consumes EFI_RNG_PROTOCOL_GUID")
    # memory map and payload reservation
    gates.contains(boot / "src/window.c", "BS->get_memory_map", "loader reads the UEFI memory map")
    gates.contains(boot / "src/window.c", "pay_lo = PAYLOAD_BASE, pay_hi = PAYLOAD_BASE + PAYLOAD_MAX_SIZE;",
                  "loader keeps its window clear of [PAYLOAD_BASE, PAYLOAD_BASE+PAYLOAD_MAX_SIZE)")
    gates.contains(boot / "src/window.c", "BS->allocate_pages(AllocateAddress, EfiLoaderData", "loader claims its window as EfiLoaderData")
    gates.contains(provided_c, "map_take(c->payload_base, c->payload_max / PAGE, EfiLoaderData)",
                  "provided OpenDuet reserves [payload_base, payload_base+payload_max) as EfiLoaderData")
    gates.contains(provided_c, "memmove((void *)(uintptr_t)c->payload_base, payload, payload_size);",
                  "provided OpenDuet copies XNUP payload to configured payload_base")
    gates.contains(boot / "loader.c", "GOP->mode->fb_base", "loader matches board by GOP fb_base")
    gates.contains(boot / "loader.c", "platforms[i]->fb_base == SCREEN.base", "loader selects platform_haotian by fb_base 0xFC800000")

    # ExitBootServices: design contract
    exit_calls = [p.relative_to(root).as_posix() for p in boot.rglob("*.c") if "exit_boot_services(" in p.read_text(encoding="utf-8", errors="replace")]
    gates.check(not exit_calls, "XNULoader never calls ExitBootServices (UEFI stays resident by design)",
                f"found call in {exit_calls}")
    gates.contains(boot / "src/return.c", "Boot services are never exited", "return.c documents UEFI-resident model")
    gates.contains(boot / "src/return.c", "loader_save_ctx", "loader saves EL1/UEFI context before entering XNU")
    gates.contains(boot / "src/return.c", "loader_return_stub", "kernel returns via loader_return_stub")
    ret = (boot / "src/return.c").read_text(encoding="utf-8", errors="replace")
    gates.check("mov x0, %1" in ret and "br %0" in ret, "jump_to_kernel passes boot_args PA in x0 and branches to entry")
    for bit in ("#0x1", "#0x4", "#0x1000"):
        gates.check(bit in ret, f"jump_to_kernel clears SCTLR_EL1 bit {bit} (MMU/C/I off)")
    gates.contains(provided_c, "bs_exit_boot_services", "provided OpenDuet still provides ExitBootServices for other loaders")


def check_payload_format(root: pathlib.Path, gates: Gates) -> None:
    print("== 5. XNUP payload format + unified module connection ==")
    for rel, label in (("upstream/kernel/arch/arm64/boot/src/conventions.h", "XNULoader"),
                       ("upstream/bootloader/Library/OcBootImageLib.py", "stable OpenDuet packer"),
                       ("uefi/repo/boot/opencore/Library/OcBootImageLib.py", "provided UEFI packer")):
        p = root / rel
        if p.is_file():
            t = p.read_text(encoding="utf-8", errors="replace")
            gates.check("PAYLOAD_MAGIC" in t or "50554E58" in t or "0x50554E58u" in t,
                        f"{label}: knows XNUP magic (0x50554E58)")
    for rel, label in (("upstream/bootloader/Library/OcBootImageLib.py", "stable OpenDuet packer"),
                       ("uefi/repo/boot/opencore/Library/OcBootImageLib.py", "provided UEFI packer")):
        p = root / rel
        if p.is_file():
            gates.contains(p, "struct.pack('<16sII'", f"{label}: XNUP entry is 16s name + u32 size + u32 reserved")
            gates.contains(p, "payload", f"{label}: payload() writer present")
    uefi_lib = root / "uefi/repo/boot/opencore/Library/OcDuetLib.py"
    gates.contains(uefi_lib, "CONFIG = struct.Struct('<4sIQQQQIIIIQI4xQ')", "provided OcDuetLib packs duet_config (ODCF, 80 B)")
    gates.contains(uefi_lib, "def configure(image: bytes", "provided OcDuetLib.configure accepts payload_base override")
    gates.contains(uefi_lib, "payload_base: int = PAYLOAD_BASE", "provided configure exposes payload_base parameter")
    adapters = [("boot/xnuloader/build.sh", "XNULoader adapter"), ("uefi/build.sh", "UEFI adapter")]
    for rel, label in adapters:
        gates.check((root / rel).is_file(), f"{label} {rel} present")
    gates.contains(root / "uefi/build.sh", "OcDuetLib.build", "UEFI adapter invokes upstream OcDuetLib.build (no rewrite)")
    gates.contains(root / "scripts/pack_boot_payload.py", '("usb-driver", usb_recipe)',
                   "pack_boot_payload adds the usb-driver recipe to the unified XNUP")
    gates.contains(root / "scripts/pack_boot_payload.py", "OcUsbLib.entry",
                   "pack_boot_payload derives usb-driver via the provided OcUsbLib")
    gates.contains(root / "scripts/pack_boot_payload.py", "667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5",
                   "pack_boot_payload pins the haotian SM8750 usb-driver recipe sha256")
    gates.contains(root / "uefi/build.sh", "ARMd", "UEFI adapter validates ARMd header")
    gates.contains(root / "uefi/build.sh", "ODCF", "UEFI adapter validates ODCF config block")
    for lit in ("SM8750", "SPMI", "RPMh", "loader.efi"):
        gates.contains(root / "uefi/build.sh", lit, f"UEFI adapter fingerprint: {lit}")
    sm = root / "uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h"
    for lit in ("SM8750 USB", "SPMI", "RPMh LDO on", "eUSB2 repeater"):
        gates.contains(sm, lit, f"provided SM8750 USB module contains {lit!r}")
    gates.contains(root / "uefi/repo/boot/opencore/Platform/OpenPick/OpenPick.S", "bootmonitor.bootmode=",
                   "OpenPick reads bootmonitor.bootmode=normal|recovery")
    patch = root / "uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch"
    if patch.is_file():
        pt = patch.read_text(encoding="utf-8", errors="replace")
        gates.check("Platform/OpenDuet/Sm8750Usb.h" in pt and "Platform/OpenPick/OpenPick.S" in pt,
                    "UEFI patch series carries SM8750 USB + OpenPick changes")
        gates.check(len(re.findall(r"^diff --git ", pt, re.M)) == 17, "UEFI patch 0001 touches 17 files")
    patch2 = root / "uefi/patches/0002-opendu-hand-ufs-to-the-os.patch"
    if patch2.is_file():
        pt2 = patch2.read_text(encoding="utf-8", errors="replace")
        gates.check("Platform/OpenDuet/OpenDuet.c" in pt2 and "if (payload == NULL)" in pt2 and "ufs_start();" in pt2,
                    "UEFI patch 0002 leaves UFS to the OS when a payload is present")
        gates.check(len(re.findall(r"^diff --git ", pt2, re.M)) == 1, "UEFI patch 0002 touches OpenDuet.c only")
    odc = root / "uefi/repo/boot/opencore/Platform/OpenDuet/OpenDuet.c"
    if odc.is_file():
        ot = odc.read_text(encoding="utf-8", errors="replace")
        gates.check(re.search(r"if \(payload == NULL\)\s*\{\s*ufs_start\(\);", ot) is not None,
                    "provided OpenDuet snapshot skips ufs_start() when a payload is present")


def check_uefi_upstream_snapshot(root: pathlib.Path, upstream: pathlib.Path, gates: Gates) -> None:
    print(f"== 6. provided UEFI snapshot vs pinned upstream + patches ({upstream}) ==")
    lock = parse_lock(root / "upstream.lock")
    pin = lock.get("uefi", {}).get("sha")
    if not (upstream / ".git").exists():
        gates.fail("--uefi-upstream is a git checkout")
        return
    head = subprocess.run(["git", "-C", str(upstream), "rev-parse", "HEAD"], capture_output=True, text=True)
    gates.check(head.returncode == 0 and head.stdout.strip() == pin,
                "uefi upstream checkout HEAD == upstream.lock [uefi].sha")
    patches = sorted((root / "uefi/patches").glob("*.patch"))
    gates.check(bool(patches), "uefi/patches has a patch series")
    if not patches:
        return
    with tempfile.TemporaryDirectory() as td:
        work = pathlib.Path(td) / "tree"
        wt = subprocess.run(["git", "-C", str(upstream), "worktree", "add", "--detach", str(work), "HEAD"],
                            capture_output=True, text=True)
        if wt.returncode != 0:
            gates.fail("can create temporary worktree of uefi upstream", wt.stderr.strip()[:160])
            return
        try:
            for p in patches:
                ap = subprocess.run(["git", "-C", str(work), "apply", "--whitespace=nowarn", str(p)],
                                    capture_output=True, text=True)
                gates.check(ap.returncode == 0, f"patch {p.name} applies cleanly to pinned upstream",
                            ap.stderr.strip()[:160])
            ptxt = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in patches)
            files = sorted(set(re.findall(r"^diff --git a/(\S+) b/\S+$", ptxt, re.M)))
            bad = []
            for rel in files:
                a, b = work / rel, root / "uefi/repo" / rel
                if not a.is_file() or not b.is_file():
                    bad.append(rel)
                    continue
                if a.read_bytes().replace(b"\r\n", b"\n") != b.read_bytes().replace(b"\r\n", b"\n"):
                    bad.append(rel)
            gates.check(not bad and len(files) == 17 and
                        "boot/opencore/Platform/OpenDuet/OpenDuet.c" in files,
                        f"uefi/repo snapshot equals pinned upstream + patches for all {len(files)} files",
                        f"differs: {bad[:4]}")
        finally:
            subprocess.run(["git", "-C", str(upstream), "worktree", "remove", "--force", str(work)],
                           capture_output=True, text=True)


def check_artifacts(root: pathlib.Path, art: pathlib.Path, gates: Gates, strict: bool) -> None:
    print(f"== 7. built artifacts in {art} ==")
    if not art.is_dir():
        gates.fail("artifacts directory exists", str(art))
        return
    lock = parse_lock(root / "upstream.lock")
    arch = "arm64e"
    bm = art / "build-manifest.json"
    if bm.is_file():
        try:
            arch = (json.loads(bm.read_text(encoding="utf-8")).get("build") or {}).get("xnu_arch") or arch
        except Exception:
            pass

    def need(rel: str) -> bool:
        p = art / rel
        if not p.is_file() or p.stat().st_size == 0:
            gates.fail(f"artifact {rel} present", "missing or empty")
            return False
        return True

    present = {name: (art / name).is_file() for name in
               ("OpenDuet.bin", "OpenDuet.fd", "loader.efi", "mach.development.bcm2837", "launchd",
                "root.img", "darwin26-arm64e/SHA256SUMS", "boot-payload/MANIFEST.json")}
    if strict:
        for name in ("OpenDuet.bin", "OpenDuet.fd", "loader.efi", "mach.development.bcm2837", "launchd",
                     "root.img", "darwin26-arm64e/SHA256SUMS"):
            need(name)
    if not any(present.values()):
        gates.fail("at least one built artifact present")

    if present["OpenDuet.bin"]:
        d = (art / "OpenDuet.bin").read_bytes()
        gates.check(d[56:60] == b"ARMd" and d[64:68] == b"ODCF" and len(d) % 4096 == 0 and len(d) > 0x100000,
                    "stable OpenDuet.bin: ARMd@56, ODCF@64, 4K-aligned flat image",
                    f"size={len(d)}")
    if present["OpenDuet.fd"]:
        d = (art / "OpenDuet.fd").read_bytes()
        gates.check(d[56:60] == b"ARMd" and d[64:68] == b"ODCF" and len(d) % 4096 == 0 and len(d) > 0x100000,
                    "provided OpenDuet.fd: ARMd@56, ODCF@64, 4K-aligned flat image", f"size={len(d)}")
        for lit in (b"SM8750", b"SPMI", b"RPMh", b"loader.efi"):
            gates.check(lit in d, f"provided OpenDuet.fd fingerprint {lit.decode()!r}")
        if (art / "uefi.sha256").is_file():
            want = (art / "uefi.sha256").read_text(encoding="utf-8").split()[0]
            gates.check(sha256_file(art / "OpenDuet.fd") == want, "OpenDuet.fd matches uefi.sha256")

    loader_info = None
    if present["loader.efi"]:
        loader_info = check_pe(art / "loader.efi", gates, "XNULoader loader.efi",
                               (b"XNULOADER v3", b"haotian", b"darwin-board"))
        if (art / "loader.sha256").is_file():
            want = (art / "loader.sha256").read_text(encoding="utf-8").split()[0]
            gates.check(loader_info is not None and loader_info["sha256"] == want, "loader.efi matches loader.sha256")
        if (art / "loader.build.json").is_file():
            lb = json.loads((art / "loader.build.json").read_text(encoding="utf-8"))
            gates.check(lb.get("upstream", {}).get("sha") == lock.get("kernel", {}).get("sha"),
                        "loader.build.json records the pinned kernel SHA")
            gates.check("0xB9000000" in lb.get("cflags", "") and "0x04000000" in lb.get("cflags", ""),
                        "loader.build.json records haotian payload flags")

    if present["mach.development.bcm2837"]:
        check_macho(art / "mach.development.bcm2837", gates, "XNU mach.development.bcm2837", arch)

    if present["launchd"]:
        d = (art / "launchd").read_bytes()[:4]
        gates.check(d in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf"), "launchd is a 64-bit Mach-O binary")
    if present["darwin26-arm64e/SHA256SUMS"]:
        verify_sha256sums(art / "darwin26-arm64e", gates, "darwin26-arm64e")

    xnup = art / "boot-payload" / "payload" / "haotian-unified.xnup"
    if xnup.is_file():
        try:
            entries = parse_xnup(xnup.read_bytes())
            names = dict(entries)
            gates.check({"loader.efi", "kernel", "ramdisk", "usb-driver"} <= set(names),
                        "haotian-unified.xnup has loader.efi/kernel/ramdisk/usb-driver")
            if "usb-driver" in names:
                gates.check(len(names["usb-driver"]) == 232 and sha256_bytes(names["usb-driver"]) ==
                            "667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5",
                            "haotian-unified.xnup usb-driver is the haotian SM8750 recipe (232 B, sha256 667461ae...)")
            if present["loader.efi"] and "loader.efi" in names:
                gates.check(sha256_bytes(names["loader.efi"]) == sha256_file(art / "loader.efi"),
                            "haotian-unified.xnup loader.efi matches artifact loader.efi")
            if present["mach.development.bcm2837"] and "kernel" in names:
                gates.check(sha256_bytes(names["kernel"]) == sha256_file(art / "mach.development.bcm2837"),
                            "haotian-unified.xnup kernel matches artifact kernel")
        except Exception as exc:
            gates.fail("haotian-unified.xnup parses as XNUP", str(exc))
    elif strict:
        gates.fail("artifact boot-payload/payload/haotian-unified.xnup present")

    bp = art / "boot-payload"
    if present["boot-payload/MANIFEST.json"]:
        verify_sha256sums(bp, gates, "boot-payload")
        try:
            man = json.loads((bp / "MANIFEST.json").read_text(encoding="utf-8"))
            gates.check(man.get("schema") == "hakios.boot-payload/1", "boot-payload MANIFEST schema")
            stages = man.get("stages", {})
            for stage in ("uefi", "xnuloader", "xnu", "darwin", "unified_payload"):
                gates.check(stage in stages, f"boot-payload manifest has stage {stage}")
        except Exception as exc:
            gates.fail("boot-payload MANIFEST.json parses", str(exc))
    elif strict:
        gates.fail("artifact boot-payload/MANIFEST.json present")

    for name in ("OpenDuet.bin", "OpenDuet.fd", "loader.efi", "mach.development.bcm2837", "launchd", "root.img"):
        if present.get(name) and strict:
            gates.check((art / name).stat().st_size > 0, f"artifact {name} non-empty")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", default=str(pathlib.Path(__file__).resolve().parent.parent))
    ap.add_argument("--artifacts", metavar="DIR", help="built out-artifacts directory to inspect")
    ap.add_argument("--strict", action="store_true", help="with --artifacts: require every boot-chain artifact")
    ap.add_argument("--uefi-upstream", metavar="DIR", help="clean xnu-uefi checkout to verify snapshot vs upstream+patch")
    ap.add_argument("--json", metavar="FILE", help="write a machine-readable result")
    args = ap.parse_args()
    root = pathlib.Path(args.repo).resolve()
    gates = Gates()
    check_provenance(root, gates)
    check_board_haotian(root, gates)
    check_xnuloader_module(root, gates)
    check_uefi_interface(root, gates)
    check_payload_format(root, gates)
    if args.uefi_upstream:
        check_uefi_upstream_snapshot(root, pathlib.Path(args.uefi_upstream).resolve(), gates)
    if args.artifacts:
        check_artifacts(root, pathlib.Path(args.artifacts).resolve(), gates, args.strict)
    total = gates.passed + gates.failed
    print(f"\nboot interface: {gates.passed}/{total} checks passed, {gates.failed} failed")
    if args.json:
        pathlib.Path(args.json).write_text(json.dumps({
            "schema": "hakios.boot-interface-test/1", "passed": gates.passed, "failed": gates.failed,
            "total": total, "failures": gates.failures, "artifacts": args.artifacts or None,
            "strict": args.strict,
        }, indent=2) + "\n", encoding="utf-8", newline="\n")
    return 1 if gates.failed else 0


if __name__ == "__main__":
    sys.exit(main())
