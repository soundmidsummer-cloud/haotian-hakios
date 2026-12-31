"""Read only the exported GNSS factory version from haotian darwin2. No boot or flash."""
import argparse
import functools
import hashlib
import json
import plistlib
from pathlib import Path
import re
import shlex
import struct
import subprocess
import sys
import types
import zlib

ROOT = Path(__file__).resolve().parent
BLOCK = 4096
CHUNK = 262144
PART = "/dev/block/by-name/darwin2"
CACHE = "dyld_shared_cache_arm64e"
DYLD = "System/Library/Caches/com.apple.dyld/"
APFS_SHA = "7d5ba42693f04884be13e6a0b5ba8650903f7eea5b83afbf033f0bce04ace20c"


def check(ok, code):
    if not ok:
        raise ValueError(code)


def adb_source(su):
    def run(*args):
        p = subprocess.run(["adb", *args], capture_output=True, timeout=45)
        check(p.returncode == 0, "adb-command-failed")
        return p.stdout

    devices = [x.split() for x in run("devices").splitlines()[1:] if x.strip()]
    check(len(devices) == 1 and devices[0][1:] in ([b"device"], [b"recovery"]),
          "need-one-authorized-Android-or-recovery-ADB")
    serial = devices[0][0].decode("ascii")

    def read(cmd, privileged=True):
        if privileged and su:
            cmd = "su -c " + shlex.quote(cmd)
        return run("-s", serial, "exec-out", cmd)

    check(read("getprop ro.product.device", False).strip() == b"haotian", "not-haotian")
    check(read("id -u").strip() == b"0", "need-root-recovery-or-authorized-su")
    path = read("readlink -f " + PART).strip().decode("ascii")
    check(re.fullmatch(r"/dev/block/sda[1-9][0-9]*", path), "unexpected-darwin2-link")
    sysdir = "/sys/class/block/" + path.split("/")[-1]
    info = read("cat " + sysdir + "/uevent").splitlines()
    check(b"PARTNAME=darwin2" in info and b"DEVTYPE=partition" in info, "wrong-partition")
    dev = read("cat " + sysdir + "/dev").strip()
    mounts = read("cat /proc/self/mountinfo").splitlines()
    check(re.fullmatch(rb"\d+:\d+", dev) and mounts and
          all(len(row.split()) >= 6 and row.split()[2] != dev for row in mounts), "mounted-or-unknown")
    size = int(read("blockdev --getsize64 " + path).strip())
    check(0 < size <= 256 * (1 << 30) and size % BLOCK == 0, "partition-size")

    def fetch(off, n):
        check(0 <= off < size and 0 < n <= CHUNK and off+n <= size
              and not (off % BLOCK or n % BLOCK), "bad-read")
        buf = read(f"dd if={path} bs=4096 skip={off//BLOCK} count={n//BLOCK} 2>/dev/null")
        check(len(buf) == n, "short-ADB-read")
        return buf
    return size, fetch


class Reader:
    def __init__(self, size, fetch):
        self.size, self.fetch, self.count = size, fetch, 0
        self.chunk = functools.lru_cache(maxsize=128)(self._chunk)

    def _chunk(self, off):
        self.count += 1
        check(self.count <= 1024, "read-budget")
        if self.count % 32 == 0:
            print("Read requests", self.count, flush=True)
        n = min(CHUNK, self.size-off)
        data = self.fetch(off, n)
        check(len(data) == n, "short-read")
        return data

    def read(self, off, n):
        check(0 <= off <= self.size and 0 <= n <= 16 << 20 and off+n <= self.size, "range")
        out = bytearray()
        while n:
            start = off // CHUNK * CHUNK
            k = min(n, CHUNK - (off-start))
            out += self.chunk(start)[off-start:off-start+k]
            off += k
            n -= k
        return bytes(out)


def apfs_module():
    path = ROOT/"gps_apfs.py"
    if not path.is_file():
        path = ROOT.parent/"upstream/kernel/tools/apfs/apfs.py"
    src = path.read_bytes().replace(b"\r\n", b"\n")
    check(hashlib.sha256(src).hexdigest() == APFS_SHA, "wrong-APFS-reader")
    m = types.ModuleType("gps_apfs")
    exec(compile(src, str(path), "exec"), m.__dict__)
    return m


def stream(node, oid, size):
    extents = node.vol.extents(oid)
    container = node.vol.c

    def read(off, n):
        check(0 <= off <= size and 0 <= n <= 16 << 20 and off+n <= size, "extent-range")
        out = bytearray()
        for logical, length, phys in extents:
            if logical <= off < logical+length and phys:
                take = min(n, logical+length-off)
                out += container.image.read(phys*container.block_size + off-logical, take)
                off += take
                n -= take
                if not n:
                    break
        check(n == 0, "missing-extent")
        return bytes(out)
    return read


def file_reader(apfs, node):
    check(node and node.is_reg and 0 < node.size <= 8 << 30, "unexpected-cache-file")
    if not node.decmpfs:
        return stream(node, node.private_id, node.size)
    kind, = struct.unpack_from("<I", node.decmpfs, 4)
    if kind == 3 and node.size <= 65536:
        content = node.contents()
        return Reader(len(content), lambda o, n: content[o:o+n]).read
    check(kind == 4, "unsupported-compression")
    flags, data = node.xattrs[apfs.RSRC_FORK_XATTR_NAME]
    check(flags & apfs.XATTR_DATA_STREAM, "no-resource-stream")
    raw = stream(node, *struct.unpack_from("<QQ", data))
    base = 4 + struct.unpack(">I", raw(0, 4))[0]
    count, = struct.unpack("<I", raw(base, 4))
    check(count == (node.size+65535)//65536, "piece-count")

    @functools.lru_cache(maxsize=32)
    def piece(i):
        off, n = struct.unpack("<II", raw(base+4+i*8, 8))
        check(0 < n <= 65537, "piece-size")
        buf = raw(base+off, n)
        if buf.startswith(b"\xff"):
            result = buf[1:]
        else:
            decoder = zlib.decompressobj()
            result = decoder.decompress(buf, 65537)
            check(decoder.eof, "invalid-zlib")
        check(len(result) == min(65536, node.size-i*65536), "piece-length")
        return result

    def read(off, n):
        check(0 <= off and 0 < n <= 16 << 20 and off+n <= node.size, "compressed-range")
        content = b"".join(piece(i) for i in range(off//65536, (off+n-1)//65536+1))
        return content[off % 65536:off % 65536+n]
    return read


def find_cache(reader):
    apfs = apfs_module()
    build = 'unknown'
    origin = 0
    for index in range(2):
        if origin+4096 > reader.size:
            break
        head = reader.read(origin, 4096)
        if index and head[32:36] != b"NXSB":
            break
        bs, blocks = struct.unpack_from("<IQ", head, 36)
        size = bs*blocks
        check(head[32:36] == b"NXSB" and bs in (4096, 8192, 16384, 32768, 65536)
              and 0 < size <= reader.size-origin and struct.unpack_from("<I", head, 104)[0] <= 8192,
              "invalid-APFS-container")
        image = Reader(size, lambda off, n, base=origin: reader.read(base+off, n))
        apfs.open_image = lambda path: image
        container = apfs.Container("darwin2")
        for vol in container.volumes():
            version = vol.lookup("System/Library/CoreServices/SystemVersion.plist")
            if version and index == 0:
                node = vol.inode(version[0])
                if node and node.is_reg and 0 < node.size <= 65536:
                    try:
                        code = plistlib.loads(file_reader(apfs, node)(0, node.size)).get("ProductBuildVersion")
                        if code:
                            build = "23G90" if code == "23G90" else "other"
                    except (ValueError, plistlib.InvalidFileException):
                        pass
            for folder in ("System/Cryptexes/OS/"+DYLD, DYLD):
                if vol.lookup(folder+CACHE):
                    def open_cache(suffix):
                        hit = vol.lookup(folder+CACHE+suffix)
                        check(hit, "missing-cache-shard")
                        return file_reader(apfs, vol.inode(hit[0]))
                    return index, build, open_cache
        origin += size
    raise ValueError("no-dyld-cache")


def exported(trie, name):
    def integer(p):
        v = 0
        for shift in range(0, 64, 7):
            x = trie[p]
            p += 1
            v |= (x & 127) << shift
            if x < 128:
                return v, p
        raise ValueError("bad-uleb")
    pos = 0
    while True:
        n, p = integer(pos)
        if not name:
            check(n > 0 and p+n <= len(trie), "not-exported")
            flags, j = integer(p)
            check(flags == 0, "non-regular-export")
            value, end = integer(j)
            check(end <= p+n, "export-range")
            return value
        p += n
        edges = trie[p]
        p += 1
        for _ in range(edges):
            end = trie.index(0, p)
            label = trie[p:end]
            offset, p = integer(end+1)
            if label and name.startswith(label):
                pos, name = offset, name[len(label):]
                break
        else:
            return None


def signed(value, bits):
    return value - (1 << bits) if value & (1 << (bits-1)) else value


def factory_result(vm, entry, code, constants):
    """Read a bounded constant-return expression, never execute target code.

    Only __text in this image and known, immutable __TEXT sections are
    eligible. An address is never treated as an integer result.
    """
    trace = []
    regs = {}
    seen = set()
    pc = entry
    depth = 0
    saved = {}
    spills = {}

    def finish(reason, value=None):
        return dict(factory_version=value, version_reason=reason, version_steps=trace)

    def contains(ranges, address):
        return address % 4 == 0 and any(lo <= address <= hi-4 for lo, hi in ranges)

    if entry is None:
        return finish("missing-export")
    for _ in range(24):
        if not contains(code, pc):
            return finish("outside-image-text")
        if pc in seen:
            return finish("cycle")
        seen.add(pc)
        op, = struct.unpack("<I", vm(pc, 4))
        dst, src = op & 31, (op >> 5) & 31
        base = regs.get(src)
        if op in (0xd503201f, 0xd503245f, 0xd503249f, 0xd50324df,
                  0xd503233f, 0xd503237f, 0xd50323bf, 0xd50323ff):
            trace.append("hint")
        elif op & 0xffc003ff in (0xd10003ff, 0x910003ff):
            amount = (op >> 10) & 4095
            if not amount or amount % 16 or amount > 4096:
                return finish("bad-stack-size")
            if op >> 24 == 0xd1:
                if depth:
                    return finish("nested-stack")
                trace.append("allocate")
                depth = amount
            else:
                if saved or depth != amount:
                    return finish("unbalanced-stack")
                trace.append("release")
                depth = 0
                spills.clear()
        elif op & 0xffc003e0 in (0xa98003e0, 0xa90003e0, 0xa94003e0, 0xa8c003e0):
            # Only callee-saved register pairs in a bounded SP-relative frame.
            mode = op >> 22
            delta = signed((op >> 15) & 127, 7)*8
            pair = (dst, (op >> 10) & 31)
            if not (min(pair) >= 19 and max(pair) <= 30 and pair[0] != pair[1]):
                return finish("unsupported-pair")
            if mode == 0xa9800000 >> 22:
                if depth or delta >= 0 or delta % 16:
                    return finish("bad-pair-allocation")
                depth = -delta
            offset = delta if mode in (0xa9000000 >> 22, 0xa9400000 >> 22) else 0
            if not 0 <= offset <= depth-16:
                return finish("pair-out-of-frame")
            if op & (1 << 22):
                if saved.pop(offset, None) != pair:
                    return finish("mismatched-restore")
                for reg in pair:
                    regs.pop(reg, None)
                if mode == 0xa8c00000 >> 22:
                    if delta != depth or saved:
                        return finish("unbalanced-pair")
                    depth = 0
                    spills.clear()
                trace.append("restore")
            else:
                if any(abs(k-offset) < 16 for k in saved):
                    return finish("overlapping-save")
                saved[offset] = pair
                for k in range(offset, offset+16, 4):
                    spills.pop(k, None)
                trace.append("save")
        elif op & 0xffc003ff == 0x910003fd and depth:
            if (op >> 10) & 4095 >= depth:
                return finish("bad-fp")
            trace.append("fp")
        elif op & 0xffc003e0 in (0xb90003e0, 0xb94003e0) and dst < 29:
            offset = ((op >> 10) & 4095)*4
            if offset+4 > depth or any(k <= offset < k+16 for k in saved):
                return finish("invalid-spill")
            if op & (1 << 22):
                trace.append("reload")
                if offset not in spills:
                    return finish("unknown-spill")
                regs[dst] = spills[offset]
            else:
                trace.append("spill")
                value = regs.get(dst)
                if not value or value[0] != "int":
                    return finish("unknown-spill")
                spills[offset] = value
        elif op in (0xd65f03c0, 0xd65f0bff, 0xd65f0fff):
            trace.append("return")
            v = regs.get(0)
            if depth or saved or not v or v[0] != "int":
                return finish("unresolved-return")
            if not 1000 <= v[1] <= 9999:
                return finish("not-four-digit-version")
            return finish("constant-return", v[1])
        elif op & 0xfc000000 == 0x14000000:
            trace.append("branch")
            pc += signed(op & 0x3ffffff, 26)*4
            continue
        elif op & 0xfc000000 == 0x94000000:
            return finish("call")
        elif op & 0xff000010 == 0x54000000 or op & 0x7c000000 == 0x34000000:
            return finish("conditional")
        elif dst >= 29:
            return finish("unsupported-control-or-frame")
        elif op & 0x7fe00000 == 0x52800000:
            trace.append("movz")
            regs[dst] = ("int", (op >> 5) & 65535)
        elif op & 0x7fe0ffe0 == 0x2a0003e0:
            trace.append("copy")
            value = regs.get((op >> 16) & 31)
            if not value or (value[0] == "addr" and not op >> 31):
                return finish("unknown-register")
            regs[dst] = value
        elif op & 0x1f000000 == 0x10000000:
            delta = signed((((op >> 5) & 0x7ffff) << 2) | ((op >> 29) & 3), 21)
            page = op >> 31
            trace.append("adrp" if page else "adr")
            regs[dst] = ("addr", (pc & ~4095) + delta*4096 if page else pc+delta)
        elif op & 0x7f800000 == 0x11000000:
            trace.append("add")
            if not base or (base[0] == "addr" and not op >> 31):
                return finish("unknown-addend")
            delta = ((op >> 10) & 4095) << (12 if op & (1 << 22) else 0)
            regs[dst] = (base[0], base[1]+delta)
        elif op & 0xffc00000 == 0xb9400000 or op & 0xff000000 == 0x18000000:
            if op & 0xff000000 == 0x18000000:
                trace.append("literal")
                target = pc + signed((op >> 5) & 0x7ffff, 19)*4
            else:
                trace.append("load")
                if not base or base[0] != "addr":
                    return finish("unknown-base")
                target = base[1] + ((op >> 10) & 4095)*4
            if not contains(constants, target):
                return finish("not-static-constant")
            regs[dst] = ("int", struct.unpack("<I", vm(target, 4))[0])
        else:
            return finish("unsupported-class-%d" % ((op >> 25) & 15))
        pc += 4
    return finish("step-limit")


def device_metadata(vm, code, constants, names, tables):
    """Conservative RTTI cross-check: only plain, already resolved pointers.

    Use a unique Itanium type name, type_info name field and primary table
    (zero offset to top). A pointer run is NOT a verified slot count.
    """
    status = {"state": "no-type-name"}
    if sum(hi-lo for lo, hi in names+tables) > 4 << 20:
        return {"state": "section-budget"}
    key = b"N4gnss15GnssAdaptDeviceE" + bytes(1)
    name_targets = set()
    for lo, hi in names:
        if hi > lo:
            for hit in re.finditer(key, vm(lo, hi-lo)):
                name_targets.add(lo+hit.start())
    if not name_targets:
        return status
    blobs = [(lo, vm(lo, hi-lo)) for lo, hi in tables if hi > lo]
    type_infos = set()
    for lo, blob in blobs:
        for i in range(8, len(blob)-7, 8):
            if (lo+i) % 8 == 0 and struct.unpack_from("<Q", blob, i)[0] in name_targets:
                type_infos.add(lo+i-8)
    if not type_infos:
        return {"state": "no-plain-type-reference"}
    candidates = []
    for lo, blob in blobs:
        for i in range(8, len(blob)-15, 8):
            if (lo+i) % 8 or struct.unpack_from("<QQ", blob, i-8)[0] != 0:
                continue
            if struct.unpack_from("<Q", blob, i)[0] not in type_infos:
                continue
            run = []
            for p in range(i+8, min(len(blob)-7, i+8+128*8), 8):
                target, = struct.unpack_from("<Q", blob, p)
                if target % 4 or not any(begin <= target <= end-4 for begin, end in code):
                    break
                run.append(target)
            if len(run) >= 3:
                candidates.append(run)
    if len(candidates) != 1:
        return {"state": "ambiguous-table" if candidates else "no-plain-table"}
    run = candidates[0]
    first = factory_result(vm, run[0], code, constants)
    return {"state": "plain-pointer-run", "in_image_prefix": len(run),
            "slot0_constant": first["factory_version"], "slot0_reason": first["version_reason"]}


def inspect_cache(open_cache):
    main = open_cache("")
    head = main(0, 512)
    check(head.startswith(b"dyld_v1") and b"arm64e" in head[:16], "cache-format")
    start, count = struct.unpack_from("<II", head, 448)
    check(0 < count <= 65536, "image-count")
    table = main(start, count*32)
    for i in range(count):
        address, path = struct.unpack_from("<Q16xI", table, i*32)
        if main(path, 23).startswith(b"/usr/lib/libolaf.dylib\0"):
            break
    else:
        raise ValueError("libolaf-absent")
    region, = struct.unpack_from("<Q", head, 224)
    offset, count = struct.unpack_from("<II", head, 392)
    check(count <= 256, "cache-count")
    shards = [(region, "", head[88:104])]
    for i in range(count):
        uuid, delta, suffix = struct.unpack("<16sQ32s", main(offset+56*i, 56))
        suffix = suffix.split(b"\0")[0].decode("ascii")
        check(re.fullmatch(r"\.[0-9A-Za-z.]{1,31}", suffix), "cache-suffix")
        shards.append((region+delta, suffix, uuid))

    @functools.lru_cache(maxsize=12)
    def mappings(suffix, uuid):
        read = main if not suffix else open_cache(suffix)
        h = read(0, 512)
        check(h[88:104] == uuid, "shard-uuid")
        off, n = struct.unpack_from("<II", h, 312)
        check(0 < n <= 128, "mapping-count")
        return read, [struct.unpack("<QQQ", read(off+56*i, 24)) for i in range(n)]

    def vm(addr, n):
        for base, suffix, uuid in sorted(shards, reverse=True):
            if base > addr:
                continue
            read, entries = mappings(suffix, uuid)
            for begin, length, off in entries:
                if begin <= addr and addr+n <= begin+length:
                    return read(off+addr-begin, n)
        raise ValueError("unmapped-cache-address")

    magic, cpu, _, kind, count, size = struct.unpack("<6I", vm(address, 24))
    check((magic, cpu, kind) == (0xfeedfacf, 0x100000c, 6) and count < 4096 and 0 < size < 1048576,
          "invalid-libolaf-header")
    cmds = vm(address+32, size)
    p, link, exports = 0, None, None
    code, constants, names_data, tables = [], [], [], []
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", cmds, p)
        check(8 <= length <= size-p, "invalid-load-command")
        if cmd == 0x19:
            check(length >= 72, "short-segment")
            segment = cmds[p+8:p+24].rstrip(bytes(1))
            info = struct.unpack_from("<QQQQ", cmds, p+24)
            if segment == b"__LINKEDIT":
                link = info
            if segment in (b"__TEXT", b"__DATA_CONST", b"__AUTH_CONST", b"__DATA"):
                start_vm, vm_size, _, _ = info
                prot, nsects = struct.unpack_from("<II", cmds, p+60)
                check(72 + 80*nsects <= length, "bad-segment-size")
                if segment == b"__TEXT":
                    check(start_vm == address and not prot & 2 and prot & 4, "bad-text-segment")
                for i in range(nsects):
                    name, owner, start, size_bytes = struct.unpack_from("<16s16sQQ", cmds, p+72+80*i)
                    check(owner.rstrip(bytes(1)) == segment and start_vm <= start and
                          start+size_bytes <= start_vm+vm_size, "bad-text-section")
                    name = name.rstrip(bytes(1))
                    if segment != b"__TEXT":
                        if name in (b"__const", b"__auth_const"):
                            tables.append((start, start+size_bytes))
                        continue
                    if name in (b"__const", b"__cstring"):
                        names_data.append((start, start+size_bytes))
                    if name == b"__text":
                        code.append((start, start+size_bytes))
                    elif name in (b"__const", b"__literal4", b"__literal8", b"__literal16"):
                        constants.append((start, start+size_bytes))
        if cmd == 0x80000033:
            exports = struct.unpack_from("<II", cmds, p+8)
        if cmd in (0x22, 0x80000022) and not exports:
            exports = struct.unpack_from("<II", cmds, p+40)
        p += length
    check(link and exports and p == size, "no-export-table")
    addr, _, fileoff, length = link
    off, n = exports
    check(fileoff <= off and 0 < n <= 4 << 20 and off+n <= fileoff+length, "export-range")
    trie = vm(addr+off-fileoff, n)
    names = ["_getGnssDeviceVersion", "_getVersionString", "_newGnssDevice", "_newGnssDeviceTest"]
    symbols = {key: exported(trie, key.encode()) for key in names}
    factory = symbols[names[0]]
    result = factory_result(vm, address+factory if factory else None, code, constants)
    try:
        result["device_metadata"] = device_metadata(vm, code, constants, names_data, tables)
    except (ValueError, KeyError, struct.error):
        result["device_metadata"] = {"state": "unavailable"}
    result["exports"] = [key for key in names if symbols[key] is not None]
    return result


def version_labels(root, stamp):
    """Optional comparison evidence only. Never feed log values into factory_result."""
    check(re.fullmatch(r"[0-9]{8}-[0-9]{6}", stamp), "bad-review-stamp")
    work = root/("private-gps-manager-home-live-" + stamp)
    if not work.is_dir() or work.is_symlink() or not work.resolve().is_relative_to(root.resolve()):
        return {"status": "no-session"}
    files = [work/"startup.log", *sorted((work/"raw").glob("*-idle.log"))]
    records = {}
    # No substring matches inside getGnssDeviceVersion or version numbers
    # without explicit roles. Repeated ring snapshots are idempotent.
    pair = re.compile(
        r"\b(local|remote|expected|actual|required|received|client|server|host|library|gpsd)"
        r"(?:[ ,:_-]+(?:interface|device|version|ver|is)){0,4}[ ,:=_-]+"
        r"(25\.?07|26\.?03)(?![\w.]|\.[0-9])", re.I)
    for path in files:
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(work.resolve()):
            continue
        with path.open("rb") as src:
            for line in src:
                match = re.search(rb"\bgpsd\[([0-9]{1,7})(?::[0-9]+)?\]\s+(.+)", line)
                if not match:
                    continue
                text = match[2].decode("utf8", "replace")
                if "version" not in text.lower():
                    continue
                row = records.setdefault(match[1].decode(), {})
                if "GpsdUtil.cpp:83:" in text and "assertion failure in deviceVersionCheck" in text:
                    row["version_assert"] = True
                for role, number in pair.findall(text):
                    key = role.lower()
                    value = int(number.replace(".", ""))
                    row[key] = value if row.get(key, value) == value else "conflict"
    return {pid: row for pid, row in records.items() if row.get("version_assert")} or {"status": "no-version-assert"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--adb", action="store_true", help="one haotian in Android or trusted recovery")
    source.add_argument("--image", type=Path, help="local raw darwin2 APFS")
    parser.add_argument("--su", action="store_true", help="explicitly use an already installed Android su")
    parser.add_argument("--review", metavar="YYYYMMDD-HHMMSS", help="also review the named local home-live session")
    args = parser.parse_args()
    check(not args.su or args.adb, "su-needs-adb")
    report = dict(stage="open", abi="UNVERIFIED", gps_fix="PENDING_DEVICE_TEST")
    try:
        if args.adb:
            reader = Reader(*adb_source(args.su))
        else:
            check(args.image.is_file(), "missing-image")
            def local(off, n):
                with args.image.open("rb") as f:
                    f.seek(off)
                    return f.read(n)
            reader = Reader(args.image.stat().st_size, local)
        report["stage"] = "apfs"
        index, build, opener = find_cache(reader)
        report.update(container=index, build=build, stage="cache-found")
        report.update(inspect_cache(opener))
        report["stage"] = "exports"
        report["status"] = "version-read" if report["factory_version"] is not None else "unknown-version"
    except Exception as exc:
        code = str(exc)
        report["status"] = "STOP"
        report["reason"] = code if type(exc) is ValueError and re.fullmatch("[a-zA-Z0-9-]{1,64}", code) else type(exc).__name__
    if args.review:
        try:
            report["log_labels"] = version_labels(ROOT, args.review)
        except (OSError, ValueError):
            report["log_labels"] = {"status": "unavailable"}
    for i in range(1, 1000):
        dest = ROOT/f"gps-phone-{i:03d}.share.json"
        try:
            with dest.open("x", encoding="utf8") as f:
                json.dump(report, f, indent=2)
        except FileExistsError:
            continue
        print(report, dest.name, sep="\n")
        return int(report["status"] == "STOP")
    raise SystemExit("no free output name")


if __name__ == "__main__":
    sys.exit(main())
