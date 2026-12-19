#!/usr/bin/env python3
"""QEMU feasibility test for the haotian boot chain.

Boots an OpenDuet image (provided UEFI module or the stable xnu-opencore OpenDuet) with an XNUP
payload (XNULoader + XNU 12377 + root.img) under qemu-system-aarch64 `virt`, captures the PL011
serial log and asserts every stage of OpenDuet -> XNULoader -> XNU -> OpenLaunchd -> shell.

    python3 scripts/qemu_boot_test.py --image /tmp/qemu-duet.img --arch arm64e \
        --log out-artifacts/qemu-boot-uefi.log --json out-artifacts/qemu-boot-uefi.json --label uefi-module

Exit 0 only when the chain reached the shell, no panic / errno 13 occurred and (arm64e) the loader
PAC selftest and both /sbin/pac_check runs passed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys
import threading
import time


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--image", required=True, help="arm64 image passed to QEMU -kernel (OpenDuet + payload)")
    ap.add_argument("--arch", choices=("arm64e", "arm64"), default="arm64e")
    ap.add_argument("--timeout", type=int, default=180)
    ap.add_argument("--label", default="boot-chain")
    ap.add_argument("--log", help="write the captured serial output here")
    ap.add_argument("--json", help="write the machine-readable result here")
    args = ap.parse_args()

    image = pathlib.Path(args.image).resolve()
    if not image.is_file() or image.stat().st_size == 0:
        print(f"qemu_boot_test: image missing or empty: {image}", file=sys.stderr)
        return 1
    qemu = shutil.which("qemu-system-aarch64")
    if not qemu:
        print("qemu_boot_test: qemu-system-aarch64 not found on PATH", file=sys.stderr)
        return 1
    qemu_cpu = "cortex-a710" if args.arch == "arm64e" else "cortex-a76"
    qemu_smp = "2" if args.arch == "arm64e" else "1"
    cmd = [qemu, "-M", "virt,gic-version=3", "-cpu", qemu_cpu, "-smp", qemu_smp, "-m", "6G",
           "-accel", "tcg,tb-size=384", "-kernel", str(image), "-display", "none",
           "-no-reboot", "-monitor", "none", "-serial", "stdio", "-nic", "none"]
    print(f"qemu_boot_test[{args.label}]: {' '.join(cmd)}")

    started = time.time()
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, encoding="utf-8", errors="replace", bufsize=1)
    chunks: list[str] = []

    def reader() -> None:
        assert proc.stdout is not None
        for line in proc.stdout:
            chunks.append(line)

    th = threading.Thread(target=reader, daemon=True)
    th.start()
    try:
        assert proc.stdin is not None
        proc.stdin.write("\n")
        proc.stdin.flush()
    except Exception:
        pass

    # Stop once every required marker is present (the QEMU guest keeps running after reaching the shell),
    # or at the timeout, or when QEMU exits on its own.
    deadline = started + args.timeout
    shell_marker = "OC: Handing over to the shell"
    pac_marker = "pac_check: ALL 4 ARM64E HARDWARE PAC TESTS PASSED!"
    timed_out = False
    while time.time() < deadline:
        text = "".join(chunks)
        ready = shell_marker in text
        if ready and args.arch == "arm64e":
            ready = (text.count(pac_marker) >= 2 and "ROUNDTRIP-OK" in text and "KEYMEM mism=0" in text)
        if ready:
            time.sleep(1.0)  # let the last shell output flush
            break
        if proc.poll() is not None:
            break
        time.sleep(0.5)
    else:
        timed_out = True
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=10)
    th.join(timeout=5)
    out = "".join(chunks)
    duration = round(time.time() - started, 2)

    stages = {
        "openduet_started": "OpenDuet: started at" in out,
        "openduet_mmu_payload": ("OpenDuet: MMU on, page tables" in out or "OpenDuet: MMU on" in out) and
                                "OpenDuet: payload at" in out,
        "openduet_loader_loaded": "OpenDuet: loader.efi at" in out,
        "xnuloader_started": "XNULOADER v3" in out,
        "xnuloader_platform": "platform " in out and "device tree" in out,
        "xnuloader_jump": "jumping to" in out,
        "xnu_darwin_shell": shell_marker in out,
    }
    assertions = {
        "no_panic": "PANIC:" not in out,
        "no_errno_13": "errno 13" not in out,
    }
    if args.arch == "arm64e":
        assertions.update({
            "loader_pac_roundtrip": "ROUNDTRIP-OK" in out,
            "loader_pac_keymem": "KEYMEM mism=0" in out,
            "pac_check_twice": out.count(pac_marker) >= 2,
        })
    ok = all(stages.values()) and all(assertions.values())

    print(f"--- qemu serial tail [{args.label}] ({len(out.splitlines())} lines, {duration}s) ---")
    print("\n".join(out.splitlines()[-60:]))
    print("--- stages ---")
    for k, v in stages.items():
        print(f"  {'ok  ' if v else 'FAIL'} {k}")
    for k, v in assertions.items():
        print(f"  {'ok  ' if v else 'FAIL'} {k}")
    if timed_out and not ok:
        print(f"qemu_boot_test: timed out after {args.timeout}s")

    if args.log:
        lp = pathlib.Path(args.log)
        lp.parent.mkdir(parents=True, exist_ok=True)
        lp.write_text(out, encoding="utf-8", newline="\n")
    if args.json:
        jp = pathlib.Path(args.json)
        jp.parent.mkdir(parents=True, exist_ok=True)
        jp.write_text(json.dumps({
            "schema": "hakios.qemu-boot-test/1",
            "label": args.label,
            "arch": args.arch,
            "cpu": qemu_cpu,
            "smp": qemu_smp,
            "image": str(image),
            "image_sha256": sha256_file(image),
            "image_bytes": image.stat().st_size,
            "passed": ok,
            "timed_out": timed_out,
            "duration_s": duration,
            "stages": stages,
            "assertions": assertions,
            "serial_tail": out.splitlines()[-40:],
        }, indent=2) + "\n", encoding="utf-8", newline="\n")
    print(f"qemu_boot_test[{args.label}]: {'PASS' if ok else 'FAIL'} ({args.arch}, cpu={qemu_cpu}, smp={qemu_smp})")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
