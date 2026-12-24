#!/usr/bin/env python3
"""Assemble the QEMU boot image for a chain test (no compiler needed, pure Python libraries).

Two kinds:
  stable  OpenDuet.bin (xnu-opencore + patches/opencore-*.patch) - the accepted device boot path
  uefi    OpenDuet.fd  (provided xnu-uefi v0.8.0 + uefi/patches/) - the integrated UEFI module

Both carry the same XNULoader + XNU 12377 kernel + a small QEMU root.img (80x25 OpenLaunchd shell) and
are configured with payload_base=0xB9000000 / payload_max=0x04000000 (haotian's flags).

    python3 scripts/make_qemu_chain_image.py --kind stable --artifacts out-artifacts \
        --libs upstream/bootloader --kernel upstream/kernel --arch arm64e --out /tmp/qemu-chain
    python3 scripts/make_qemu_chain_image.py --kind uefi   --artifacts out-artifacts \
        --libs uefi/repo/boot/opencore --kernel upstream/kernel --arch arm64e --out /tmp/qemu-chain
"""
from __future__ import annotations

import argparse
import pathlib
import shutil
import subprocess
import sys
import tempfile

PAYLOAD_BASE = 0xB9000000
PAYLOAD_MAX = 0x04000000


def build_root(libs: pathlib.Path, artifacts: pathlib.Path, kernel: pathlib.Path, root_img: pathlib.Path,
               arch: str) -> None:
    sys.path.insert(0, str(libs))
    from Library import OcRamDiskLib  # noqa: E402

    mkapfs = kernel / "tools/apfs/mkapfs.py"
    if not mkapfs.is_file():
        raise SystemExit(f"make_qemu_chain_image: missing {mkapfs}")
    if arch == "arm64e":
        startup = ("sysctl hw.board.name hw.ncpu hw.optional.arm.FEAT_PAuth hw.optional.arm.FEAT_FPAC\n"
                   "run /sbin/pac_check\nrun /sbin/pac_check\nuptime\nps\n")
    else:
        startup = "sysctl hw.board\nuptime\nps\n"
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td) / "root"
        for d in ("sbin", "dev", "etc/opencore", "mnt", "tmp"):
            (root / d).mkdir(parents=True)
        shutil.copy2(artifacts / "launchd", root / "sbin/launchd")
        (root / "sbin/launchd").chmod(0o755)
        for name in ("pac_check", "gpu_check", "gpu_render", "haptic_check"):
            src = artifacts / name
            if src.is_file():
                shutil.copy2(src, root / "sbin" / name)
                (root / "sbin" / name).chmod(0o755)
        (root / "etc/motd").write_text("HakiOS OpenCore: the small root. help lists the commands.\n",
                                       encoding="utf-8", newline="\n")
        (root / "etc/opencore/picker").write_text("0 0 1\n", encoding="utf-8", newline="\n")
        (root / "etc/opencore/version").write_text(OcRamDiskLib.__version__ + "\n", encoding="utf-8", newline="\n")
        (root / "etc/opencore/screen").write_text("80 25\n", encoding="utf-8", newline="\n")
        (root / "etc/opencore/startup").write_text(startup, encoding="utf-8", newline="\n")
        if root_img.exists():
            root_img.unlink()
        root_img.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([sys.executable, str(mkapfs), "-o", str(root_img), f"Root={root}"], check=True)
    print(f"make_qemu_chain_image: qemu root {root_img} ({root_img.stat().st_size} B)")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--kind", choices=("stable", "uefi"), required=True)
    ap.add_argument("--artifacts", required=True)
    ap.add_argument("--libs", required=True, help="bootloader checkout / boot/opencore providing Library.OcBootImageLib")
    ap.add_argument("--kernel", required=True, help="kernel checkout (for tools/apfs/mkapfs.py)")
    ap.add_argument("--arch", choices=("arm64e", "arm64"), default="arm64e")
    ap.add_argument("--out", required=True)
    ap.add_argument("--root-img", help="use/build this qemu root.img (default: OUT/qemu_root.img)")
    ap.add_argument("--image-out", help="output image path (default: OUT/qemu-duet-<kind>.img)")
    args = ap.parse_args()

    art = pathlib.Path(args.artifacts).resolve()
    libs = pathlib.Path(args.libs).resolve()
    kernel_dir = pathlib.Path(args.kernel).resolve()
    out = pathlib.Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    root_img = pathlib.Path(args.root_img).resolve() if args.root_img else out / "qemu_root.img"
    image_out = pathlib.Path(args.image_out).resolve() if args.image_out else out / f"qemu-duet-{args.kind}.img"
    if not libs.is_dir():
        raise SystemExit(f"make_qemu_chain_image: --libs not a directory: {libs}")
    sys.path.insert(0, str(libs))
    from Library import OcBootImageLib, OcDuetLib  # noqa: E402

    if not root_img.is_file():
        build_root(libs, art, kernel_dir, root_img, args.arch)
    loader = (art / "loader.efi").read_bytes()
    kernel = (art / "mach.development.bcm2837").read_bytes()
    ramdisk = root_img.read_bytes()
    cmdline = "cpus=2 serial=3 rtc=0 rd=md0" if args.arch == "arm64e" else "cpus=1 serial=3 rtc=0 rd=md0"
    payload = OcBootImageLib.payload([("loader.efi", loader), ("kernel", kernel), ("ramdisk", ramdisk)], cmdline)
    if len(payload) > PAYLOAD_MAX - 0x1000:
        raise SystemExit(f"make_qemu_chain_image: payload {len(payload)} exceeds {PAYLOAD_MAX:#x} - 0x1000")

    QEMU_UART = 0x09000000  # QEMU virt PL011, so both OpenDuet's own log and the loader/kernel log reach -serial stdio
    if args.kind == "stable":
        duet = (art / "OpenDuet.bin").read_bytes()
        configured = OcDuetLib.configure(duet, None, len(payload), uart=QEMU_UART, payload_base=PAYLOAD_BASE)
        image = configured + payload
    else:
        duet = (art / "OpenDuet.fd").read_bytes()
        configured = OcDuetLib.configure(duet, None, len(payload), uart=QEMU_UART, payload_base=PAYLOAD_BASE)
        image = configured + payload
    payload_offset = len(duet)

    image_out.write_bytes(image)
    print(f"make_qemu_chain_image[{args.kind}]: {image_out} {len(image)} B "
          f"(openduet {len(duet)} B, payload {len(payload)} B at {payload_offset:#x}, base {PAYLOAD_BASE:#x})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
