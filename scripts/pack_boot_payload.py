#!/usr/bin/env python3
"""Unified boot payload packaging and SHA-256 verification for haotian.

    python3 scripts/pack_boot_payload.py --artifacts out-artifacts --arch arm64e \
        --ci-run-id "$GITHUB_RUN_ID" --ci-workflow "$GITHUB_WORKFLOW" --out out-artifacts
    python3 scripts/pack_boot_payload.py --verify out-artifacts/boot-payload
    python3 scripts/pack_boot_payload.py --selftest

Produces (under --out):
  boot-payload/                      staged unified payload directory
    MANIFEST.json                    stages: uefi, xnuloader, xnu, darwin, unified_payload (+ file hashes)
    SHA256SUMS                       every staged file except SHA256SUMS itself
    uefi/OpenDuet.fd                 provided xnu-uefi OpenDuet (module uefi-opendu)
    uefi/OpenDuet-stable.bin         stable xnu-opencore OpenDuet.bin (unchanged device path reference)
    xnuloader/loader.efi             XNULoader (arch/arm64/boot of pinned kernel)
    xnu/mach.development.bcm2837     XNU 12377 arm64e kernel
    darwin/...                       OpenLaunchd launchd, root.img, darwin26-arm64e/ and test tools
    payload/haotian-unified.xnup     XNUP container: loader.efi + kernel + ramdisk + usb-driver (+ optional cmdline)
  haotian-boot-payload-<arch>.tar.gz      deterministic archive of boot-payload/
  haotian-boot-payload-<arch>.tar.gz.sha256
"""
from __future__ import annotations

import argparse
import datetime
import gzip
import hashlib
import io
import json
import pathlib
import re
import shutil
import struct
import sys
import tarfile
import tempfile

XNUP_MAGIC = 0x50554E58
MACHO_MAGIC_64 = b"\xcf\xfa\xed\xfe"
REQUIRED = ("OpenDuet.bin", "OpenDuet.fd", "loader.efi", "mach.development.bcm2837", "launchd", "root.img")
TOOLS = ("pac_check", "gpu_check", "gpu_render", "haptic_check")
REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import product_profile  # noqa: E402  (the memory window tiers and the 18 GiB hard limit live in the profile)
# SM8750 USB recipe (232 B) the provided OpenDuet looks up as the XNUP entry `usb-driver`
# (uefi/repo/boot/opencore/Library/OcUsbLib.py ENTRY). Generated from haotian's real UEFI config;
# equals uefi/logs/real_dtb_recipe.txt. Without it provided OpenDuet says "no USB driver for this phone".
USB_RECIPE_BYTES = 232
USB_RECIPE_SHA256 = "667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5"


def haotian_usb_recipe() -> bytes:
    cfg_path = REPO_ROOT / "uefi/logs/install_run/EFI/OC/config.plist"
    oc_dir = REPO_ROOT / "uefi/repo/boot/opencore"
    if not cfg_path.is_file() or not (oc_dir / "Library/OcUsbLib.py").is_file():
        raise SystemExit(f"pack_boot_payload: missing haotian USB recipe sources ({cfg_path}, {oc_dir})")
    import plistlib
    sys.path.insert(0, str(oc_dir))
    from Library import OcUsbLib
    usb = plistlib.loads(cfg_path.read_bytes()).get("UEFI", {}).get("Usb")
    try:
        entry = OcUsbLib.entry(usb)
    except Exception as exc:
        raise SystemExit(f"pack_boot_payload: OcUsbLib rejected the haotian USB config: {exc}")
    if len(entry) != USB_RECIPE_BYTES or sha256_bytes(entry) != USB_RECIPE_SHA256:
        raise SystemExit(f"pack_boot_payload: usb-driver recipe mismatch len={len(entry)} sha256={sha256_bytes(entry)}")
    return entry


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def xnup_pack(entries: list[tuple[str, bytes]], cmdline: str = "") -> bytes:
    body = bytearray()
    seen = set()
    if "\0" in cmdline:
        raise ValueError("embedded NUL in cmdline")

    def add(name: str, data: bytes) -> None:
        raw = name.encode("ascii")
        if not raw or b"\0" in raw or name in seen:
            raise ValueError("empty, duplicate or invalid XNUP name")
        seen.add(name)
        if len(raw) > 15:
            raise ValueError(f"XNUP entry name too long: {name}")
        body.extend(struct.pack("<16sII", raw, len(data), 0))
        body.extend(data)
        body.extend(b"\0" * (-len(data) % 16))

    for name, data in entries:
        add(name, data)
    if cmdline:
        add("cmdline", cmdline.encode("utf-8") + b"\0")
    body.extend(b"\0" * 24)
    if 8 + len(body) > 0x03fff000:
        raise ValueError("XNUP exceeds haotian payload window")
    return struct.pack("<II", XNUP_MAGIC, len(body)) + bytes(body)


def xnup_parse(blob: bytes) -> list[tuple[str, bytes]]:
    if len(blob) < 8:
        raise ValueError("XNUP too short")
    magic, size = struct.unpack_from("<II", blob)
    if magic != XNUP_MAGIC:
        raise ValueError(f"not XNUP (magic {magic:#x})")
    if 8 + size != len(blob) or len(blob) > 0x03fff000:
        raise ValueError("XNUP size mismatch or overflow")
    body, at, out = blob[8:8 + size], 0, []
    while at + 24 <= len(body):
        name_raw, length, reserved = struct.unpack_from("<16sII", body, at)
        if not any(body[at:at + 24]) and at + 24 == size:
            return out
        name = name_raw.rstrip(b"\0").decode("ascii")
        if reserved or not name or "\0" in name or len(name) > 15 or any(k == name for k, _ in out):
            raise ValueError("invalid or duplicate XNUP entry")
        at += 24
        if at + length > len(body):
            raise ValueError(f"XNUP entry {name} past payload end")
        out.append((name, body[at:at + length]))
        at += length + (-length % 16)
    raise ValueError("XNUP terminator missing")


def need(path: pathlib.Path, what: str) -> bytes:
    if not path.is_file() or path.stat().st_size == 0:
        raise SystemExit(f"pack_boot_payload: missing or empty {what}: {path}")
    return path.read_bytes()


def check_inputs(art: pathlib.Path, arch: str) -> dict:
    if arch not in ("arm64e", "arm64"):
        raise SystemExit(f"pack_boot_payload: unsupported arch {arch}")
    for name in REQUIRED:
        need(art / name, f"artifact {name}")
    for name in ("OpenDuet.bin", "OpenDuet.fd"):
        d = (art / name).read_bytes()
        if d[56:60] != b"ARMd" or d[64:68] != b"ODCF" or len(d) % 4096 != 0:
            raise SystemExit(f"pack_boot_payload: {name} is not a flat OpenDuet image (ARMd@56, ODCF@64, 4K aligned)")
    d = (art / "loader.efi").read_bytes()
    if d[:2] != b"MZ":
        raise SystemExit("pack_boot_payload: loader.efi is not a PE image")
    pe = struct.unpack_from("<I", d, 0x3C)[0]
    if d[pe:pe + 4] != b"PE\0\0" or struct.unpack_from("<H", d, pe + 4)[0] != 0xAA64:
        raise SystemExit("pack_boot_payload: loader.efi is not a PE32+ AArch64 image")
    k = (art / "mach.development.bcm2837").read_bytes()
    if k[:4] != MACHO_MAGIC_64 or b"xnu-12377" not in k:
        raise SystemExit("pack_boot_payload: mach.development.bcm2837 is not an xnu-12377 64-bit little-endian Mach-O")
    if (art / "launchd").read_bytes()[:4] != MACHO_MAGIC_64:
        raise SystemExit("pack_boot_payload: launchd is not a 64-bit Mach-O")
    d26 = art / "darwin26-arm64e"
    if not (d26 / "SHA256SUMS").is_file():
        raise SystemExit("pack_boot_payload: darwin26-arm64e/SHA256SUMS missing")
    for line in (d26 / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        h, _, name = line.partition("  ")
        p = d26 / name
        if not p.is_file() or sha256_file(p) != h:
            raise SystemExit(f"pack_boot_payload: darwin26-arm64e/{name} does not match its SHA256SUMS")
    return {}


def write_sha256sums(base: pathlib.Path, manifest_name: str = "MANIFEST.json") -> None:
    lines = []
    for p in sorted(base.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(base).as_posix()
        if rel in ("SHA256SUMS", manifest_name):
            continue
        lines.append(f"{sha256_file(p)}  {rel}")
    (base / "SHA256SUMS").write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def tree_files(base: pathlib.Path) -> dict:
    out = {}
    for p in sorted(base.rglob("*")):
        if p.is_file() and p.name != "SHA256SUMS":
            rel = p.relative_to(base).as_posix()
            out[rel] = {"sha256": sha256_file(p), "bytes": p.stat().st_size}
    return out


def resolve_memsize(tier: str) -> str:
    """The payload's memsize value for a --mem-window tier: "" for off/default, else 0xHEX (validated)."""
    try:
        doc = product_profile.load_profile(product_profile.PROFILE)
        value = product_profile.resolve_mem_window(doc, tier)
    except (product_profile.ProfileError, ValueError) as exc:
        raise SystemExit(f"pack_boot_payload: --mem-window: {exc}")
    probs = product_profile.validate_mem_window_value(doc, value)
    if probs:
        raise SystemExit(f"pack_boot_payload: --mem-window {tier}: {'; '.join(probs)}")
    return "" if value is None else f"0x{value:X}"


def pack(art: pathlib.Path, out: pathlib.Path, arch: str, ci_run_id: str, ci_workflow: str,
         cmdline: str = "", created_at: str | None = None, mem_window: str = "off") -> dict:
    check_inputs(art, arch)
    memsize = resolve_memsize(mem_window)
    stage = out / "boot-payload"
    if stage.exists():
        shutil.rmtree(stage)
    (stage / "uefi").mkdir(parents=True)
    (stage / "xnuloader").mkdir()
    (stage / "xnu").mkdir()
    (stage / "darwin").mkdir()
    (stage / "payload").mkdir()

    shutil.copy2(art / "OpenDuet.fd", stage / "uefi/OpenDuet.fd")
    shutil.copy2(art / "OpenDuet.bin", stage / "uefi/OpenDuet-stable.bin")
    for extra in ("uefi.sha256", "uefi.build.json"):
        if (art / extra).is_file():
            shutil.copy2(art / extra, stage / "uefi" / extra)
    shutil.copy2(art / "loader.efi", stage / "xnuloader/loader.efi")
    for extra in ("loader.sha256", "loader.build.json"):
        if (art / extra).is_file():
            shutil.copy2(art / extra, stage / "xnuloader" / extra)
    shutil.copy2(art / "mach.development.bcm2837", stage / "xnu/mach.development.bcm2837")
    if (art / "kernel.sha256").is_file():
        shutil.copy2(art / "kernel.sha256", stage / "xnu/kernel.sha256")
    shutil.copy2(art / "launchd", stage / "darwin/launchd")
    shutil.copy2(art / "root.img", stage / "darwin/root.img")
    for name in TOOLS:
        if (art / name).is_file():
            shutil.copy2(art / name, stage / "darwin" / name)
    shutil.copytree(art / "darwin26-arm64e", stage / "darwin/darwin26-arm64e")

    loader = (art / "loader.efi").read_bytes()
    kernel = (art / "mach.development.bcm2837").read_bytes()
    ramdisk = (art / "root.img").read_bytes()
    usb_recipe = haotian_usb_recipe()
    entries_in = [("loader.efi", loader), ("kernel", kernel), ("ramdisk", ramdisk), ("usb-driver", usb_recipe)]
    if memsize:
        entries_in.append(("memsize", memsize.encode("ascii") + b"\0"))
    xnup = xnup_pack(entries_in, cmdline)
    (stage / "payload/haotian-unified.xnup").write_bytes(xnup)
    entries = [{"name": n, "bytes": len(d), "sha256": sha256_bytes(d)} for n, d in xnup_parse(xnup)]

    def rec(rel: str) -> dict:
        p = stage / rel
        return {"file": rel, "sha256": sha256_file(p), "bytes": p.stat().st_size}

    d26 = tree_files(stage / "darwin/darwin26-arm64e")
    manifest = {
        "schema": "hakios.boot-payload/1",
        "created_at": created_at or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "arch": arch,
        "ci": {"run_id": ci_run_id, "workflow": ci_workflow},
        "stages": {
            "uefi": {
                **rec("uefi/OpenDuet.fd"),
                "module": "uefi-opendu",
                "source": "uefi/repo (oosexgang/xnu-uefi v0.8.0 + uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch + 0002-opendu-hand-ufs-to-the-os.patch)",
                "upstream": {"repo": "https://github.com/oosexgang/xnu-uefi.git", "ref": "v0.8.0",
                             "sha": "34f62f9b00028eab92c50f7224890354f31160e0"},
                "stable_reference": {**rec("uefi/OpenDuet-stable.bin"),
                                     "note": "xnu-opencore@4a434f86 + patches/opencore-*.patch; unchanged stable device path"},
            },
            "xnuloader": {
                **rec("xnuloader/loader.efi"),
                "module": "xnuloader",
                "version": "XNULOADER v3",
                "upstream": {"repo": "https://github.com/oosexgang/hakios-xnu-kernel.git", "ref": "common",
                             "sha": "f6255b626910bede2f147b91f763af359119fd9f", "path": "arch/arm64/boot"},
                "payload_base": "0xB9000000",
                "payload_max": "0x04000000",
            },
            "xnu": {
                **rec("xnu/mach.development.bcm2837"),
                "version": "xnu-12377",
                "arch": arch,
                "note": "built from pinned hakios-xnu-kernel + patches/kernel-*.patch (stable path unchanged)",
            },
            "darwin": {
                "launchd": rec("darwin/launchd"),
                "root": rec("darwin/root.img"),
                "tools": {n: rec(f"darwin/{n}") for n in TOOLS if (stage / "darwin" / n).is_file()},
                "darwin26_arm64e": {"files": len(d26), "sha256": sha256_bytes(
                    json.dumps(d26, sort_keys=True).encode())},
            },
            "unified_payload": {
                **rec("payload/haotian-unified.xnup"),
                "format": "XNUP (magic 0x50554E58, 16s name + u32 size + u32 reserved, 16-byte padded)",
                "cmdline": cmdline,
                "memsize": memsize or None,
                "entries": entries,
            },
        },
    }
    files = {}
    for p in sorted(stage.rglob("*")):
        if p.is_file() and p.name not in ("MANIFEST.json", "SHA256SUMS"):
            rel = p.relative_to(stage).as_posix()
            files[rel] = {"sha256": sha256_file(p), "bytes": p.stat().st_size}
    manifest["files"] = files
    (stage / "MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8", newline="\n")
    write_sha256sums(stage)

    # deterministic tar.gz: sorted entries, zero mtime/uid/gid, gzip mtime 0
    tar_path = out / f"haotian-boot-payload-{arch}.tar.gz"
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tf:
        for p in sorted(stage.rglob("*")):
            if not p.is_file():
                continue
            rel = "boot-payload/" + p.relative_to(stage).as_posix()
            data = p.read_bytes()
            ti = tarfile.TarInfo(rel)
            ti.size = len(data)
            ti.mtime = 0
            ti.mode = 0o755 if rel.endswith(("loader.efi", "launchd", "pac_check", "gpu_check", "gpu_render",
                                              "haptic_check", "OpenDuet.fd", "OpenDuet-stable.bin", "mkxpc",
                                              "rwtouch", "init", "child", "var_store", "cache_dump")) else 0o644
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = ""
            tf.addfile(ti, io.BytesIO(data))
    with tar_path.open("wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as gz:
            gz.write(buf.getvalue())
    tar_sha = sha256_file(tar_path)
    (out / f"{tar_path.name}.sha256").write_text(f"{tar_sha}  {tar_path.name}\n", encoding="utf-8", newline="\n")
    print(f"pack_boot_payload: staged {len(files)} files -> {stage}")
    print(f"pack_boot_payload: archive {tar_path} {tar_path.stat().st_size} bytes sha256 {tar_sha}")
    return manifest


def verify(base: pathlib.Path) -> None:
    if not base.is_dir():
        raise SystemExit(f"verify: not a directory: {base}")
    sums = base / "SHA256SUMS"
    man_path = base / "MANIFEST.json"
    if not sums.is_file() or not man_path.is_file():
        raise SystemExit("verify: SHA256SUMS or MANIFEST.json missing")
    listed = {}
    for line in sums.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        h, sep, name = line.partition("  ")
        if not sep:
            raise SystemExit(f"verify: malformed SHA256SUMS line: {line!r}")
        listed[name] = h
    bad = 0
    for name, want in listed.items():
        p = base / name
        if not p.is_file():
            print(f"FAIL missing file listed in SHA256SUMS: {name}")
            bad += 1
        elif sha256_file(p) != want:
            print(f"FAIL sha256 mismatch: {name}")
            bad += 1
    for p in sorted(base.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(base).as_posix()
        if rel in ("SHA256SUMS", "MANIFEST.json"):
            continue
        if rel not in listed:
            print(f"FAIL file not covered by SHA256SUMS: {rel}")
            bad += 1
    man = json.loads(man_path.read_text(encoding="utf-8"))
    if man.get("schema") != "hakios.boot-payload/1":
        print("FAIL manifest schema")
        bad += 1
    files = man.get("files") or {}
    for rel, rec in files.items():
        p = base / rel
        if not p.is_file() or sha256_file(p) != rec.get("sha256") or p.stat().st_size != rec.get("bytes"):
            print(f"FAIL manifest file entry mismatch: {rel}")
            bad += 1
    for stage in ("uefi", "xnuloader", "xnu", "darwin", "unified_payload"):
        if stage not in (man.get("stages") or {}):
            print(f"FAIL manifest stage missing: {stage}")
            bad += 1
    up = (man.get("stages") or {}).get("unified_payload") or {}
    xnup_path = base / up.get("file", "")
    if not xnup_path.is_file():
        print("FAIL unified payload file missing")
        bad += 1
    else:
        blob = xnup_path.read_bytes()
        if sha256_bytes(blob) != up.get("sha256"):
            print("FAIL unified payload sha256 differs from manifest")
            bad += 1
        ents = xnup_parse(blob)
        names = dict(ents)
        for field in ("cmdline", "memsize"):
            val = up.get(field)
            if names.get(field) != (val.encode() + b"\0" if val else None):
                print(f"FAIL unified payload {field} differs from manifest")
                bad += 1
        if up.get("memsize") and resolve_memsize(up["memsize"]) != up["memsize"]:
            raise SystemExit("invalid payload memsize in manifest")
        expected = [e["name"] for e in up.get("entries") or []]
        if [n for n, _ in ents] != expected:
            print(f"FAIL unified payload entries {[n for n, _ in ents]} != manifest {expected}")
            bad += 1
        for e in up.get("entries") or []:
            if e["name"] not in names or sha256_bytes(names[e["name"]]) != e["sha256"]:
                print(f"FAIL unified payload entry mismatch: {e['name']}")
                bad += 1
        if "usb-driver" not in names or len(names["usb-driver"]) != USB_RECIPE_BYTES \
                or sha256_bytes(names["usb-driver"]) != USB_RECIPE_SHA256:
            print("FAIL unified payload lacks the haotian SM8750 usb-driver recipe (provided OpenDuet would report no USB driver)")
            bad += 1
    if bad:
        raise SystemExit(f"verify: FAILED ({bad} problem{'s' if bad != 1 else ''})")
    print(f"verify: PASS ({len(listed)} files, {len(files)} manifest entries, stages uefi/xnuloader/xnu/darwin/unified_payload)")


def selftest() -> int:
    with tempfile.TemporaryDirectory() as td:
        t = pathlib.Path(td)
        art = t / "art"
        (art / "darwin26-arm64e").mkdir(parents=True)
        flat = bytearray(0x101000)
        flat[56:60] = b"ARMd"
        flat[64:68] = b"ODCF"
        (art / "OpenDuet.bin").write_bytes(flat)
        (art / "OpenDuet.fd").write_bytes(bytes(flat[:-4096]))
        pe = bytearray(0x200)
        pe[0:2] = b"MZ"
        struct.pack_into("<I", pe, 0x3C, 0x80)
        pe[0x80:0x84] = b"PE\0\0"
        struct.pack_into("<H", pe, 0x84, 0xAA64)
        (art / "loader.efi").write_bytes(pe)
        (art / "mach.development.bcm2837").write_bytes(MACHO_MAGIC_64 + b"\0" * 60 + b"xnu-12377 test")
        (art / "launchd").write_bytes(MACHO_MAGIC_64 + b"\0" * 60)
        (art / "root.img").write_bytes(b"rootfs-test")
        (art / "pac_check").write_bytes(MACHO_MAGIC_64 + b"pac")
        (art / "darwin26-arm64e" / "init").write_bytes(MACHO_MAGIC_64 + b"init")
        (art / "darwin26-arm64e" / "SHA256SUMS").write_text(
            f"{sha256_file(art / 'darwin26-arm64e/init')}  init\n", encoding="utf-8")
        out = t / "out"
        out.mkdir()
        man = pack(art, out, "arm64e", "0", "selftest", cmdline="debug=0x8")
        verify(out / "boot-payload")
        assert man["stages"]["xnuloader"]["payload_base"] == "0xB9000000"
        # off (default): the payload carries no memsize entry, the loader keeps MAX_MEM_SIZE (7.75 GiB)
        assert man["stages"]["unified_payload"]["memsize"] is None
        names0 = dict(xnup_parse((out / "boot-payload/payload/haotian-unified.xnup").read_bytes()))
        assert "memsize" not in names0
        # --mem-window 16gb: the payload carries memsize = 0x3C0000000 (15 GiB tier), NUL-terminated text
        out2 = t / "out2"
        out2.mkdir()
        man2 = pack(art, out2, "arm64e", "0", "selftest", mem_window="16gb")
        verify(out2 / "boot-payload")
        names2 = dict(xnup_parse((out2 / "boot-payload/payload/haotian-unified.xnup").read_bytes()))
        assert names2.get("memsize") == b"0x3C0000000\0", names2.get("memsize")
        assert man2["stages"]["unified_payload"]["memsize"] == "0x3C0000000"
        for bad in ("bogus", "0x2C0000001", "0x500000000"):
            try:
                pack(art, t / "badwin", "arm64e", "0", "selftest", mem_window=bad)
            except SystemExit:
                pass
            else:
                raise SystemExit(f"selftest: bad --mem-window {bad!r} was accepted")
        # negative: tamper with the payload -> verify must fail
        (out / "boot-payload/xnu/mach.development.bcm2837").write_bytes(b"tampered")
        try:
            verify(out / "boot-payload")
        except SystemExit:
            pass
        else:
            raise SystemExit("selftest: tampered payload was not rejected")
        # negative: truncated / wrong magic input rejected
        bad = t / "bad"
        shutil.copytree(art, bad)
        (bad / "OpenDuet.fd").write_bytes(b"not-opendu")
        try:
            pack(bad, t / "badout", "arm64e", "0", "selftest")
        except SystemExit:
            pass
        else:
            raise SystemExit("selftest: bad OpenDuet.fd was not rejected")
    print("pack_boot_payload selftest: PASS (pack + verify + memsize switch off/16gb + tamper + bad input negatives)")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--artifacts", metavar="DIR")
    ap.add_argument("--out", metavar="DIR")
    ap.add_argument("--arch", default="arm64e")
    ap.add_argument("--ci-run-id", default="")
    ap.add_argument("--ci-workflow", default="")
    ap.add_argument("--cmdline", default="", help="optional boot arguments stored in the unified XNUP payload")
    ap.add_argument("--mem-window", default="off", metavar="TIER",
                    help="memory window ceiling written as the memsize XNUP entry: off (default, 7.75 GiB), "
                         "12gb (11 GiB), 16gb (15 GiB) or 0xHEX (32 MiB aligned, <= 18 GiB)")
    ap.add_argument("--verify", metavar="DIR", help="verify an existing boot-payload directory")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    if args.verify:
        verify(pathlib.Path(args.verify).resolve())
        return 0
    if not args.artifacts:
        ap.error("--artifacts DIR is required (or --verify / --selftest)")
    art = pathlib.Path(args.artifacts).resolve()
    out = pathlib.Path(args.out).resolve() if args.out else art
    out.mkdir(parents=True, exist_ok=True)
    pack(art, out, args.arch, args.ci_run_id, args.ci_workflow, cmdline=args.cmdline, mem_window=args.mem_window)
    return 0


if __name__ == "__main__":
    sys.exit(main())
