"""Small synthetic metadata fixtures only. No Apple files or connected device required."""
import hashlib
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

import audit


VERSION = {"ProductVersion": "26.6.2", "ProductBuildVersion": "23G90"}


def binary(kind, subtype=0x80000002, minimum=0x1a0000, install_name=None):
    commands = [struct.pack("<6I", 0x32, 24, 2, minimum, 0x1a0000, 0)]
    if install_name:
        raw = install_name.encode() + b"\0"
        raw += b"\0" * (-len(raw) % 8)
        commands.append(struct.pack("<6I", 0xd, 24 + len(raw), 24, 0, 0, 0) + raw)
    table = b"".join(commands)
    return struct.pack("<8I", 0xfeedfacf, 0x100000c, subtype, kind,
                       len(commands), len(table), 0, 0) + table


class AuditTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def write(self, rel, data):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def test_ipsw_requires_single_complete_identity(self):
        path = self.root / "fixture.ipsw"
        parts = {k: {"Info": {"Path": k + ".dmg.aea"}} for k in audit.PARTS}
        for complete in (False, True):
            doc = dict(VERSION, BuildIdentities=[
                {"Info": {}, "Manifest": {"OS": parts["OS"]}},
                {"Info": {}, "Manifest": parts if complete else {k: parts[k] for k in audit.PARTS[1:]}},
            ])
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("BuildManifest.plist", plistlib.dumps(doc))
                for k in parts:
                    z.writestr(k + ".dmg.aea", b"opaque")
            if complete:
                self.assertEqual(audit.ipsw(path)["identities"][0]["index"], 1)
            else:
                with self.assertRaisesRegex(ValueError, "single identity"):
                    audit.ipsw(path)

    def test_apfs_geometry_and_checksum(self):
        block = bytearray(4096)
        struct.pack_into("<4sIQ", block, 32, b"NXSB", 4096, 256)
        struct.pack_into("<IQ", block, 180, 1, 1024)
        words = struct.unpack_from("<1022I", block, 8)
        a = sum(words)
        b = sum((1022 - i) * w for i, w in enumerate(words))
        struct.pack_into("<II", block, 0, (-a - b) % 0xffffffff, b % 0xffffffff)
        path = self.write("fixture.apfs", block.ljust(1 << 20, b"\0"))
        self.assertEqual(audit.apfs(path)["volume_oids"], [1024])
        block[80] ^= 1
        path.write_bytes(block.ljust(1 << 20, b"\0"))
        with self.assertRaisesRegex(ValueError, "checksum"):
            audit.apfs(path)
        path.write_bytes(block)
        with self.assertRaisesRegex(ValueError, "geometry"):
            audit.apfs(path)

    def test_pinned_mkapfs_if_available(self):
        tool = Path(__file__).resolve().parents[2] / "upstream/kernel/tools/apfs/mkapfs.py"
        if not tool.is_file():
            self.skipTest("kernel checkout absent")
        system = self.write("system/hello", b"phase8").parent
        data = self.write("data/hello", b"test").parent
        image = self.root / "example.apfs"
        subprocess.run([sys.executable, "-B", str(tool), "-o", str(image),
                        f"System={system}", f"Data={data}"], check=True)
        self.assertEqual(len(audit.apfs(image)["volume_oids"]), 2)

    def test_macho_abi_version_bounds(self):
        for data, msg in ((binary(8, subtype=0), "arm64e"), (binary(8, minimum=0x1b0000), "iOS"),
                          (binary(8)[:-1], "truncated"), (binary(8)[:36] + bytes(20), "cmdsize")):
            with self.subTest(msg=msg), self.assertRaisesRegex(ValueError, msg):
                audit.macho(self.write("bad-plugin", data), 8)

    def make_gpu2(self, name="/usr/lib/libvulkan_freedreno.dylib"):
        info = {"CFBundleIdentifier": "com.apple.HakiosMetal", "CFBundlePackageType": "BNDL",
                "CFBundleExecutable": "HakiosMetal", "NSPrincipalClass": "NativeAdrenoMetalDevice",
                "MinimumOSVersion": "18.5"}
        files = {"HakiosMetal.bundle/Info.plist": plistlib.dumps(info),
                 "HakiosMetal.bundle/HakiosMetal": binary(8) + b"NativeAdrenoMetalDevice\0libvulkan_freedreno.dylib\0",
                 "NativeAdrenoMetal.clients": b"*\n",
                 "HakiosMetal.bundle/libvulkan_freedreno.dylib":
                     binary(6, install_name=name) + b"HakiosGPU\0Adreno (TM) 830\0"}
        for rel, data in files.items():
            self.write(rel, data)
        sums = "".join(f"{hashlib.sha256(data).hexdigest()}  {rel}\n" for rel, data in files.items())
        self.write("SHA256SUMS.txt", sums.encode())

    def test_gpu2_dylib_id_and_hash(self):
        self.make_gpu2("/tmp/wrong.dylib")
        with self.assertRaisesRegex(ValueError, "LC_ID_DYLIB"):
            audit.gpu2(self.root)
        self.make_gpu2()
        self.assertEqual(audit.gpu2(self.root)["plugin"]["minos"], "26.0.0")
        self.write("HakiosMetal.bundle/HakiosMetal", b"damaged")
        with self.assertRaisesRegex(ValueError, "SHA256"):
            audit.gpu2(self.root)

    def test_desktop_record_and_gpu2_provenance(self):
        self.make_gpu2()
        bundle = audit.gpu2(self.root)
        files = {rel: {"sha256": sha} for rel, sha in bundle["sha256"].items()}
        cmd = "rd=md0 ufs_probe=4 root_apfs=ufs_darwin2 touchscreen=1 metal=1 adreno8=14"
        img = self.write("boot.img", b"sample")
        doc = {"schema": 1, "tool": "pack_record.py", "producer": "pack-darwin26-boot.sh",
               "cmdline": cmd, "pack_args": {"metal_mode": 1}, "gpu2": {"files": files},
               "boot_img": {"name": img.name, "sha256": audit.digest(img), "bytes": 6}}
        path = self.write("boot.img.build.json", json.dumps(doc).encode())
        self.assertEqual(audit.record(path, bundle)["args"]["metal"], "1")
        for arg in ("fb_console_keep=1", "var_apfs=1", "metal=1", "mkxpc_hold=1"):
            path.write_text(json.dumps(dict(doc, cmdline=cmd + " " + arg)))
            with self.subTest(arg=arg), self.assertRaises(ValueError):
                audit.record(path)
        files["HakiosMetal.bundle/HakiosMetal"]["sha256"] = "0" * 64
        path.write_text(json.dumps(doc))
        with self.assertRaisesRegex(ValueError, "different"):
            audit.record(path, bundle)

    def test_split_cache_and_job_executables(self):
        self.write("System/Library/CoreServices/SystemVersion.plist", plistlib.dumps(VERSION))
        self.write("sbin/launchd.ios", binary(2))
        self.write("usr/lib/dyld", binary(7))
        for label in audit.JOBS:
            self.write(f"usr/bin/{label}", binary(2))
            job = {"Label": label, "ProgramArguments": [f"/usr/bin/{label}"]}
            self.write(f"System/Library/LaunchDaemons/{label}.plist", plistlib.dumps(job))
        index = bytearray(1024)
        magic = b"dyld_v1  arm64e\0"
        index[:16] = magic
        struct.pack_into("<I", index, 16, 512)
        struct.pack_into("<II", index, 392, 512, 1)
        libraries = sorted(audit.LIBRARIES | audit.IOKIT)
        struct.pack_into("<II", index, 448, 600, len(libraries))
        struct.pack_into("<16sQ32s", index, 512, b"x" * 16, 0, b".01")
        for i, lib in enumerate(libraries):
            struct.pack_into("<I", index, 600 + i * 32 + 24, len(index))
            index.extend(lib.encode() + b"\0")
        self.write(audit.CACHE, index)
        part = self.write(audit.CACHE + ".01", magic + bytes(72) + b"x" * 16)
        self.assertEqual(audit.system(self.root)["dyld_cache"]["subcaches"], [".01"])
        bundle = {"plugin": {"imports": libraries}, "turnip": {"imports": ["/usr/lib/missing"]}}
        with self.assertRaisesRegex(ValueError, "GPU imports"):
            audit.system(self.root, bundle)
        self.write("usr/lib/missing", b"another dylib")
        self.assertEqual(audit.system(self.root, bundle)["gpu2_import_count"], len(libraries) + 1)
        part.write_bytes(magic + bytes(88))
        with self.assertRaisesRegex(ValueError, "wrong subcache"):
            audit.system(self.root)
        struct.pack_into("<I", index, 624, 0xffffffff)
        struct.pack_into("<I", index, 396, 0)
        self.write(audit.CACHE, index)
        with self.assertRaisesRegex(ValueError, "bounds"):
            audit.system(self.root)

    def test_reject_escape_and_wrong_build(self):
        for rel in ("../file", "usr/bin/../../file", "E:/other", r".\outside", "/absolute"):
            with self.assertRaises(ValueError):
                audit.local(self.root, rel)
        with self.assertRaisesRegex(ValueError, "23G90"):
            audit.version(dict(VERSION, ProductVersion="27.0"))


if __name__ == "__main__":
    unittest.main()
