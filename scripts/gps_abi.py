"""Offline GNSS interface inventory. No device access, patching or binary export."""
import argparse
import hashlib
import shutil
import subprocess
import tempfile
import json
from pathlib import Path
import re
import struct
import zipfile

KIT_LIB = "0800b34a7a06814f96b433c4acb4c5eea0600c1f7a6ca07f6c5cc2302287d78e"
LIMIT = 64 << 20


def check(ok, why):
    if not ok:
        raise ValueError(why)


class Image:
    def __init__(self, data):
        self.data = data
        self.segs = []
        self.symbols = {}
        magic, cpu, _, kind, count, size, _, _ = self.read("8I", 0)
        check((magic, cpu, kind) == (0xfeedfacf, 0x100000c, 6), "need thin arm64 Mach-O dylib")
        cursor = 32
        check(size <= len(data)-cursor and count <= 4096, "load commands")
        table = None
        for _ in range(count):
            cmd, n = self.read("II", cursor)
            check(8 <= n <= 32 + size - cursor, "command length")
            if cmd == 0x19:
                check(n >= 72, "segment")
                addr, _, off, length = self.read("4Q", cursor+24)
                check(off+length <= len(data), "segment range")
                self.segs.append((addr, off, length))
            if cmd == 2:
                check(n >= 24 and table is None, "symbol command")
                table = self.read("4I", cursor+8)
            cursor += n
        check(cursor == 32+size and table is not None, "missing symbol table")
        start, count, strings, length = table
        check(count <= 500000 and start+16*count <= len(data) and strings+length <= len(data), "symbol range")
        for i in range(count):
            idx, typ, _, _, addr = self.read("IBBHQ", start+16*i)
            if typ & 0xe0 or (typ & 0xe) != 0xe:
                continue
            check(idx < length, "string range")
            end = data.find(b"\0", strings+idx, min(strings+length, strings+idx+8192))
            if end < 0:
                continue
            name = data[strings+idx:end]
            if name.startswith((b"__ZN", b"__ZTV", b"_getGnssDeviceVersion", b"_newGnssDevice", b"_getVersionString")):
                self.symbols[name] = addr

    def read(self, fmt, offset):
        check(0 <= offset <= len(self.data)-struct.calcsize("<"+fmt), "truncated image")
        return struct.unpack_from("<"+fmt, self.data, offset)

    def file(self, addr, size):
        for base, off, length in self.segs:
            if base <= addr and addr+size <= base+length:
                return off+addr-base
        raise ValueError("unmapped symbol")

    def version(self, name):
        if name not in self.symbols:
            return None
        mov, ret = self.read("II", self.file(self.symbols[name], 8))
        if mov & 0xffe0001f == 0x52800000 and ret == 0xd65f03c0:
            return (mov >> 5) & 65535
        return None

    def slots(self, kit):
        cls = b"HakiosDevice" if kit else b"GnssAdaptDevice"
        tables = [addr for name, addr in self.symbols.items()
                  if name.startswith(b"__ZTV") and name.endswith(cls+b"E")]
        if len(tables) != 1:
            return []
        methods = {}
        for sym, addr in self.symbols.items():
            if not sym.startswith(b"__ZN"):
                continue
            m = re.search(rb"(?:12HakiosDevice|15GnssAdaptDevice|6Device)(D[01]|[0-9]{1,3})", sym)
            if not m:
                continue
            if m[1].startswith(b"D"):
                methods[addr] = m[1].decode()
            else:
                end = m.end()+int(m[1])
                name = sym[m.end():end]
                if sym[end:end+1] == b"E" and re.fullmatch(rb"[a-zA-Z_][a-zA-Z0-9_]+", name):
                    methods[addr] = name.decode()
        offset = self.file(tables[0], 16 + 62*8)
        names = []
        for i in range(62):
            pointer, = self.read("Q", offset+16+i*8)
            # Only the SHA-pinned, zero-based kit uses this arm64e USERLAND24
            # rebase representation. External inputs must already be rebased.
            if kit and pointer >> 62 == 2:
                pointer &= 0xffffffff
            names.append(methods.get(pointer))
        return names


def inventory(data, kit=False):
    if kit:
        check(hashlib.sha256(data).hexdigest() == KIT_LIB, "wrong d6a0660 GNSS library")
    image = Image(data)
    slots = image.slots(kit)
    versions = [image.version(sym) for sym in image.symbols if sym.endswith(b"22getObjectVersionNumberEv")]
    return dict(factory_version=image.version(b"_getGnssDeviceVersion"),
                object_versions=sorted(set(v for v in versions if v is not None)),
                known_slots=sum(v is not None for v in slots),
                exports=[s for s in ("getGnssDeviceVersion", "getVersionString", "newGnssDevice", "newGnssDeviceTest")
                         if ("_"+s).encode() in image.symbols]), slots


def compare(left, right):
    pairs = [(i, a, b) for i, (a, b) in enumerate(zip(left, right)) if a and b]
    return dict(compared=len(pairs), differing_indices=[i for i, a, b in pairs if a != b])


def extract(source, directory):
    check(source.is_file(), "need local 23G90 IPSW or dyld cache")
    tool = shutil.which("ipsw")
    check(tool, "install blacktop/ipsw with dyld extract support or use --olaf")
    cmd = [tool, "dyld", "extract", str(source.resolve()), "/usr/lib/libolaf.dylib",
           "--slide", "--output", str(directory)]
    check(subprocess.run(cmd).returncode == 0, "local extraction failed")
    files = list(directory.rglob("libolaf.dylib"))
    check(len(files) == 1 and files[0].resolve().is_relative_to(directory.resolve()), "expected one libolaf.dylib")
    return files[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--source", type=Path, help="local 23G90 IPSW or dyld cache (requires ipsw)")
    group.add_argument("--olaf", type=Path, help="optional local extracted 23G90 libolaf.dylib")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    with zipfile.ZipFile(root/"root.zip") as z:
        item = z.getinfo("lib/libhakios-gnss.dylib")
        check(item.file_size <= LIMIT, "kit size")
        info, left = inventory(z.read(item), True)
    result = dict(kit=info, target="no-local-image", abi="UNVERIFIED", gps_fix="PENDING_DEVICE_TEST")
    if args.olaf or args.source:
        with tempfile.TemporaryDirectory() as temp:
            target = args.olaf or extract(args.source, Path(temp))
            check(target.is_file() and target.stat().st_size <= LIMIT, "local dylib size")
            result["target"], right = inventory(target.read_bytes())
        result["slot_names"] = compare(left, right)
    print(json.dumps(result, indent=2))
    for n in range(1, 1000):
        path = root/f"gps-abi-{n:03d}.share.json"
        try:
            with path.open("x", encoding="utf8") as f:
                json.dump(result, f, indent=2)
        except FileExistsError:
            continue
        print(path.name)
        return
    raise ValueError("no free output name")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, zipfile.BadZipFile) as exc:
        raise SystemExit(f"STOP {exc}") from None
