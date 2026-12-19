#!/usr/bin/env python3
"""Read-only, offline checks for the haotian 23G90 desktop inputs. See docs/PHASE8.md."""
import argparse
from collections import Counter
import hashlib
import json
import mmap
from pathlib import Path
import plistlib
import re
import struct
import sys
from xml.parsers.expat import ExpatError
import zipfile


TARGET = ("26.6.2", "23G90")
IOS_MAX = 0x1A0602
MIB = 1 << 20
PARTS = ("OS", "Cryptex1,SystemOS", "Cryptex1,AppOS")
JOBS = ("com.apple.runningboardd", "com.apple.backboardd", "com.apple.SpringBoard")
LIBRARIES = {
    "/usr/lib/libSystem.B.dylib", "/usr/lib/libobjc.A.dylib",
    *("/System/Library/Frameworks/%s.framework/%s" % (name, name)
      for name in ("Metal", "UIKit", "QuartzCore", "IOSurface")),
}
IOKIT = {"/System/Library/Frameworks/IOKit.framework/" + p for p in ("IOKit", "Versions/A/IOKit")}
SHADERS = (
    "System/Library/Frameworks/QuartzCore.framework/default.metallib",
    *("System/Library/Frameworks/MetalPerformanceShaders.framework/Frameworks/"
      + name + ".framework/default.metallib" for name in ("MPSCore", "MPSImage", "MPSFunctions")),
    *("System/Library/PrivateFrameworks/RenderBox.framework/" + name + ".metallib"
      for name in ("default", "archive")),
)
TURNIP = "libvulkan_freedreno.dylib"
CACHE = "System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e"


def check(valid, reason):
    if not valid:
        raise ValueError(reason)


def local(root, name):
    """Confine paths from job plists or cache records to the supplied tree."""
    check(name and "\\" not in name and ":" not in name and
          all(p not in ("", ".", "..") for p in name.split("/")), f"unsafe path {name!r}")
    root = root.resolve(strict=True)
    path = (root / name).resolve()
    check(path.is_relative_to(root), f"path outside input tree: {name}")
    return path


def size(path):
    check(path.is_file(), f"expected regular file: {path}")
    return path.stat().st_size


def read_small(path):
    check(size(path) <= 16 * MIB, f"oversized metadata: {path}")
    return path.read_bytes()


def digest(path):
    size(path)
    h = hashlib.sha256()
    with path.open("rb") as fp:
        for chunk in iter(lambda: fp.read(MIB), b""):
            h.update(chunk)
    return h.hexdigest()


def version(info):
    found = info["ProductVersion"], info["ProductBuildVersion"]
    check(found == TARGET, f"expected {TARGET}, got {found}")
    return found


def ipsw(path):
    size(path)
    with zipfile.ZipFile(path) as z:
        names = Counter(z.namelist())
        manifest = "BuildManifest.plist"
        check(names[manifest] == 1, "expected one BuildManifest.plist")
        check(z.getinfo(manifest).file_size <= 32 * MIB, "oversized BuildManifest")
        raw = z.read(manifest)
        doc = plistlib.loads(raw)
        result = {"version": version(doc), "manifest_sha256": hashlib.sha256(raw).hexdigest()}
        identities = []
        for i, identity in enumerate(doc["BuildIdentities"]):
            parts = identity["Manifest"]
            if not all(k in parts for k in PARTS):
                continue
            files = {k: parts[k]["Info"]["Path"] for k in PARTS}
            for name in files.values():
                check(names[name] == 1 and z.getinfo(name).file_size > 0,
                      f"identity {i}: missing, empty or duplicate {name}")
            identities.append({"index": i, "device_class": identity["Info"].get("DeviceClass"),
                               "parts": files})
        check(identities, "no single identity has OS and both cryptexes")
        return {**result, "identities": identities}


def apfs(path):
    length = size(path)
    with path.open("rb") as fp:
        block = fp.read(65536)
    check(block[32:36] == b"NXSB", "expected raw APFS container at offset 0")
    block_size, count = struct.unpack_from("<IQ", block, 36)
    check(block_size in (4096, 8192, 16384, 32768, 65536) and
          MIB <= block_size * count <= length, "bad or truncated APFS geometry")
    # APFS object checksum covers bytes after the first 64 bits of the object.
    mod = 0xffffffff
    a = b = 0
    for (value,) in struct.iter_unpack("<I", block[8:block_size]):
        a += value
        b += a
    low = mod - (a + b) % mod
    high = mod - (a + low) % mod
    check(block[:8] == struct.pack("<II", low, high), "bad NXSB checksum")
    slots = struct.unpack_from("<I", block, 180)[0]
    check(1 <= slots <= 100, "invalid nx_max_file_systems")
    oids = [x for x in struct.unpack_from(f"<{slots}Q", block, 184) if x]
    check(oids and len(oids) == len(set(oids)), "empty or duplicate nx_fs_oid")
    return {"block_size": block_size, "blocks": count, "volume_oids": oids,
            "block0_sha256": hashlib.sha256(block[:block_size]).hexdigest()}


def macho(path, expected_type):
    """Require a thin arm64e Mach-O. Check bounds before reading command strings."""
    size(path)
    with path.open("rb") as fp:
        magic, cpu, sub, kind, count, length, _, _ = struct.unpack("<8I", fp.read(32))
        check((magic, cpu, sub & 0xffffff, kind) ==
              (0xfeedfacf, 0x100000c, 2, expected_type), f"wrong Mach-O type/arm64e: {path}")
        check(0 < count <= length // 8 and length <= 4 * MIB, f"bad load commands: {path}")
        data = fp.read(length)
        check(len(data) == length, f"truncated commands: {path}")
    offset = 0
    result = {"imports": []}
    for _ in range(count):
        cmd, n = struct.unpack_from("<II", data, offset)
        check(n >= 8 and n % 8 == 0 and offset + n <= length, f"bad cmdsize: {path}")
        if cmd == 0x32:  # LC_BUILD_VERSION
            check(n >= 24 and "minos" not in result, "invalid LC_BUILD_VERSION")
            platform, minimum, _, tools = struct.unpack_from("<IIII", data, offset + 8)
            check(n == 24 + tools * 8 and platform == 2 and 0 < minimum <= IOS_MAX,
                  f"incompatible iOS deployment target: {path} {platform=} {minimum=:x}")
            result["minos"] = f"{minimum >> 16}.{minimum >> 8 & 255}.{minimum & 255}"
        elif cmd in (0xc, 0xd, 0x8000001f, 0x80000023):  # load, ID, reexport, upward
            start, = struct.unpack_from("<I", data, offset + 8)
            check(24 <= start < n, "bad dylib name offset")
            raw = data[offset + start:offset + n]
            check(b"\0" in raw and raw[0], "unterminated or empty dylib name")
            name = raw.split(b"\0", 1)[0].decode()
            if cmd == 0xd:
                check("id" not in result and kind == 6, "unexpected LC_ID_DYLIB")
                result["id"] = name
            else:
                result["imports"].append(name)
        offset += n
    check(offset == length and "minos" in result, f"invalid command table or missing minos: {path}")
    return result


def gpu2(root):
    prefix = "HakiosMetal.bundle/"
    sums = {}
    for line in read_small(local(root, "SHA256SUMS.txt")).decode().splitlines():
        sha, rel = line.split("  ", 1)
        check(rel not in sums, f"duplicate hash: {rel}")
        sums[rel] = sha
    verified = {}
    for name in ("NativeAdrenoMetal.clients", prefix + "Info.plist",
                 prefix + "HakiosMetal", prefix + TURNIP):
        sha = digest(local(root, name))
        check(sha == sums.get(name), f"SHA256 mismatch: {name}")
        verified[name] = sha
    info = plistlib.loads(read_small(local(root, prefix + "Info.plist")))
    check(info["CFBundleIdentifier"] == "com.apple.HakiosMetal" and
          info["CFBundleExecutable"] == "HakiosMetal" and
          info["NSPrincipalClass"] == "NativeAdrenoMetalDevice" and
          info["CFBundlePackageType"] == "BNDL", "wrong HakiosMetal plugin identity")
    minimum = info["MinimumOSVersion"]
    check(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", minimum) and
          tuple(map(int, minimum.split("."))) <= (26, 6, 2), f"MinimumOSVersion {minimum}")
    plugin = macho(local(root, prefix + "HakiosMetal"), 8)
    driver = macho(local(root, prefix + TURNIP), 6)
    check(driver.get("id") == "/usr/lib/" + TURNIP, "wrong Turnip LC_ID_DYLIB")
    # A useful stale-build signal, not evidence of a successful IOServiceOpen.
    for name, needles in (("HakiosMetal", (b"NativeAdrenoMetalDevice", TURNIP.encode())),
                          (TURNIP, (b"HakiosGPU", b"Adreno (TM) 830"))):
        with local(root, prefix + name).open("rb") as fp, mmap.mmap(fp.fileno(), 0, access=mmap.ACCESS_READ) as data:
            for needle in needles:
                check(data.find(needle + b"\0") >= 0, f"{name} missing marker {needle!r}")
    return {"sha256": verified, "plugin": plugin, "turnip": driver}


def cache(root):
    """Read the modern dyld cache index and match split file UUIDs, without loading GBs."""
    path = local(root, "System/Cryptexes/OS/" + CACHE)
    if not path.is_file():
        path = local(root, CACHE)
    length = size(path)
    with path.open("rb") as fp:
        def at(pos, n):
            check(pos >= 0 and n >= 0 and pos + n <= length, f"dyld index out of bounds: {pos}+{n}")
            fp.seek(pos)
            return fp.read(n)

        header = at(0, 456)
        magic = header[:16]
        check(magic.rstrip(b"\0 ").split() == [b"dyld_v1", b"arm64e"] and
              456 <= struct.unpack_from("<I", header, 16)[0] <= length, "bad dyld cache header")
        subs, nsubs = struct.unpack_from("<II", header, 392)
        images, nimages = struct.unpack_from("<II", header, 448)
        check(nsubs <= 256 and 0 < nimages <= 65536, "invalid dyld table counts")
        seen = set()
        for i in range(nsubs):
            entry = at(subs + 56 * i, 56)
            suffix = entry[24:].split(b"\0", 1)[0].decode()
            check(re.fullmatch(r"\.[a-zA-Z0-9._-]+", suffix) and suffix not in seen,
                  "bad dyld subcache suffix")
            seen.add(suffix)
            part = local(root, path.relative_to(root.resolve()).as_posix() + suffix)
            size(part)
            with part.open("rb") as sub:
                data = sub.read(104)
            check(data[:16] == magic and data[88:104] == entry[:16], f"wrong subcache: {suffix}")
        libs = set()
        for _, _, _, off, _ in struct.iter_unpack("<QQQII", at(images, nimages * 32)):
            raw = at(off, min(1024, length - off))
            check(b"\0" in raw and raw.startswith(b"/"), "bad dyld image path")
            libs.add(raw.split(b"\0", 1)[0].decode())
        check(LIBRARIES <= libs, f"missing cache entries: {sorted(LIBRARIES - libs)}")
        check(IOKIT & libs, "missing IOKit in dyld cache")
        return {"images": nimages, "subcaches": sorted(seen), "uuid": header[88:104].hex()}, libs


def system(root, bundle=None):
    """Check the prepared sda35 layout, not a bare extracted IPSW."""
    info = plistlib.loads(read_small(local(root, "System/Library/CoreServices/SystemVersion.plist")))
    result = {"version": version(info)}
    result["dyld_cache"], libs = cache(root)
    binaries = {"launchd.ios": macho(local(root, "sbin/launchd.ios"), 2),
                "dyld": macho(local(root, "usr/lib/dyld"), 7)}
    roots = ("", "System/Cryptexes/OS/", "System/Cryptexes/App/")
    for label in JOBS:
        name = f"System/Library/LaunchDaemons/{label}.plist"
        job = next((p for r in roots[:2] if (p := local(root, r + name)).is_file()), None)
        check(job, f"missing individual job plist: {label}")
        doc = plistlib.loads(read_small(job))
        program = doc.get("Program") or doc["ProgramArguments"][0]
        check(doc["Label"] == label and program.startswith("/"), f"bad job: {label}")
        exe = next((p for r in roots if (p := local(root, r + program[1:])).is_file()), None)
        check(exe, f"missing job executable: {program}")
        binaries[label] = macho(exe, 2)
    imports = {s for obj in binaries.values() for s in obj["imports"]}
    result["minos"] = {k: v["minos"] for k, v in binaries.items()}
    result["imports_outside_cache"] = sorted(imports - libs)
    # The iOS 27 shader list is a comparison aid, not a required iOS 26 manifest.
    result["missing_shader_candidates"] = [
        name for name in SHADERS if not any(
            (p := local(root, r + name)).is_file() and size(p) for r in roots)]
    if bundle is not None:
        required = set(bundle["plugin"]["imports"]) | set(bundle["turnip"]["imports"])
        missing = sorted(name for name in required - libs if not name.startswith("/") or
                         not any(local(root, r + name[1:]).is_file() for r in roots))
        check(not missing, f"GPU imports not found by exact path (check aliases): {missing}")
        result["gpu2_import_count"] = len(required)
    return result


def record(path, bundle=None):
    doc = json.loads(read_small(path))
    check(doc["schema"] == 1 and doc["tool"] == "pack_record.py" and
          doc["producer"] == "pack-darwin26-boot.sh" and path.name.endswith(".build.json"),
          "expected Darwin26 pack record")
    img = path.with_name(path.name.removesuffix(".build.json"))
    meta = doc["boot_img"]
    check(img.name == meta["name"] and size(img) == meta["bytes"] and
          digest(img) == meta["sha256"], "boot image does not match record")
    required = {"ufs_probe": "4", "rd": "md0", "root_apfs": "ufs_darwin2", "touchscreen": "1"}
    flags = {"fb_console_keep": "0", "var_apfs": "0", "mkxpc_hold": "0"}
    args = {}
    for token in doc["cmdline"].split():
        key, _, value = token.partition("=")
        if key in {*required, *flags, "adreno8", "metal"}:
            check(key not in args, f"duplicate {key}")
            args[key] = value
    for key, value in {**required, **flags}.items():
        check(args.get(key, flags.get(key)) == value, f"desktop requires {key}={value}")
    mode = args.get("metal")
    check(mode in ("0", "1", "2") and int(mode) == doc["pack_args"]["metal_mode"], "bad metal mode")
    if mode != "0":
        check(args.get("adreno8") in ("13", "14"), "unknown GPU path")
    if bundle is not None:
        check(mode == "1", "gpu2 requires metal=1")
        for rel, sha in bundle["sha256"].items():
            if rel.startswith("HakiosMetal.bundle/"):
                check(doc["gpu2"]["files"][rel]["sha256"] == sha, f"pack uses different {rel}")
    return {"image_sha256": meta["sha256"], "args": args}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    checks = {"ipsw": ipsw, "apfs": apfs, "gpu2": gpu2, "system": system, "record": record}
    for name in checks:
        parser.add_argument("--" + name, type=Path)
    args = vars(parser.parse_args())
    if not any(args.values()):
        parser.error("specify one or more offline inputs")
    report = {"scope": "offline-inputs-only"}
    errors = {}
    for name, fn in checks.items():
        if args[name] is not None:
            try:
                report[name] = (fn(args[name], report.get("gpu2")) if name in ("record", "system")
                                else fn(args[name]))
            except (OSError, ValueError, KeyError, TypeError, AttributeError, IndexError, RuntimeError,
                    struct.error, zipfile.BadZipFile, plistlib.InvalidFileException, ExpatError) as exc:
                errors[name] = str(exc)
    print(json.dumps({**report, "errors": errors}, indent=2, sort_keys=True))
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
