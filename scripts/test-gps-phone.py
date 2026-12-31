"""Host-only APFS, split dyld and ADB transcript tests."""
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
from unittest.mock import patch
import gps_phone as gps

MK = gps.ROOT.parent/"upstream/kernel/tools/apfs/mkapfs.py"


def image(folder, prefix, compressed):
    tree = folder/"tree"
    version = tree/"System/Library/CoreServices/SystemVersion.plist"
    version.parent.mkdir(parents=True)
    version.write_bytes(gps.plistlib.dumps(dict(ProductBuildVersion="23G90")))
    d = tree/prefix/gps.DYLD
    d.mkdir(parents=True)
    main = bytearray(65536)
    sub = bytearray(200000)
    base = 0x180000000
    for buf in (main, sub):
        buf[:15] = b"dyld_v1  arm64e"
    struct.pack_into("<Q", main, 224, base)
    struct.pack_into("<II", main, 392, 1024, 1)
    struct.pack_into("<16sQ32s", main, 1024, b"1"*16, 65536, b".01")
    struct.pack_into("<II", main, 448, 2048, 1)
    struct.pack_into("<Q16xI", main, 2048, base+65536+4096, 3000)
    main[3000:3023] = b"/usr/lib/libolaf.dylib\0"
    sub[88:104] = b"1"*16
    struct.pack_into("<II", sub, 312, 512, 1)
    struct.pack_into("<QQQ", sub, 512, base+65536, len(sub), 0)
    struct.pack_into("<6I", sub, 4096, 0xfeedfacf, 0x100000c, 2, 6, 3, 240)
    struct.pack_into("<II16sQQQQ", sub, 4128, 0x19, 72, b"__LINKEDIT", base+65536+131072,
                     4096, 131072, 4096)
    struct.pack_into("<II16s4Q4I", sub, 4216, 0x19, 152, b"__TEXT", base+65536+4096,
                     65536, 4096, 65536, 5, 5, 1, 0)
    struct.pack_into("<16s16sQQ", sub, 4288, b"__text", b"__TEXT", base+65536+4096+512, 1024)
    trie = b"\0\1_getGnssDeviceVersion\0"
    trie += bytes([len(trie)+1, 3, 0, 128, 4, 0])
    struct.pack_into("<4I", sub, 4200, 0x80000033, 16, 131072, len(trie))
    sub[131072:131072+len(trie)] = trie
    struct.pack_into("<III", sub, 4096+512, 0xd503201f, 0xd2813960, 0xd65f03c0)
    (d/gps.CACHE).write_bytes(main)
    (d/(gps.CACHE+".01")).write_bytes(sub)
    out = folder/"system.apfs"
    subprocess.run([sys.executable, str(MK), "-o", str(out), *(["-z"] if compressed else []),
                    f"System={tree}"], check=True, stdout=subprocess.DEVNULL)
    return out.read_bytes()


def fail(fn):
    try:
        fn()
    except ValueError:
        return
    raise AssertionError("expected refusal")


for compressed in [False, True]:
    with tempfile.TemporaryDirectory() as tmp:
        buf = image(Path(tmp), "System/Cryptexes/OS", compressed)
        reader = gps.Reader(len(buf), lambda o, n: buf[o:o+n])
        idx, build, opener = gps.find_cache(reader)
        assert idx == 0 and build == "23G90"
        assert gps.inspect_cache(opener) == dict(factory_version=2507, device_metadata={"state": "no-type-name"}, exports=["_getGnssDeviceVersion"],
                                                 version_reason="constant-return", version_steps=["hint", "movz", "return"])
        fail(lambda: reader.read(len(buf), 1))
        fail(lambda: gps.Reader(4096, lambda a, b: b"").read(0, 1))

answers = {"devices": b"List of devices attached\nabc\trecovery\n",
           "getprop ro.product.device": b"haotian", "id -u": b"0",
           "readlink -f "+gps.PART: b"/dev/block/sda42",
           "cat /sys/class/block/sda42/uevent": b"DEVTYPE=partition\nPARTNAME=darwin2\n",
           "cat /sys/class/block/sda42/dev": b"8:42",
           "cat /proc/self/mountinfo": b"37 29 8:1 / /vendor ro - ext4 /dev/block/sda1 ro",
           "blockdev --getsize64 /dev/block/sda42": b"65536"}


def fake(cmd, **kwargs):
    key = cmd[-1]
    if re.fullmatch(r"dd if=/dev/block/sda42 bs=4096 skip=0 count=1 2>/dev/null", key):
        return subprocess.CompletedProcess(cmd, 0, b"x"*4096)
    return subprocess.CompletedProcess(cmd, 0, answers[key])


with patch("subprocess.run", fake):
    size, fetch = gps.adb_source(False)
    assert size == 65536 and len(fetch(0, 4096)) == 4096
    fail(lambda: fetch(size, 4096))
    for key, value in [("id -u", b"2000"), ("getprop ro.product.device", b"wrong"),
                       ("cat /proc/self/mountinfo", answers["cat /proc/self/mountinfo"].replace(b"8:1", b"8:42")),
                       ("devices", answers["devices"]+b"x\tdevice\n"),
                       ("cat /sys/class/block/sda42/uevent", b"PARTNAME=userdata\nDEVTYPE=partition\n")]:
        with patch.dict(answers, {key: value}):
            fail(lambda: gps.adb_source(False))
print("PASS APFS plain and zlib, dyld subcache and export, ADB read-only and refusal cases")


def decode(*ops, constant=None):
    words = {4096+i*4: op for i, op in enumerate(ops)}
    consts = []
    if constant is not None:
        words[4096+64] = constant
        consts = [(4160, 4164)]

    def read(pc, n):
        assert n == 4
        return struct.pack("<I", words[pc])

    return gps.factory_result(read, 4096, [(4096, 4096+4*len(ops))], consts)


RET = 0xd65f03c0
MOV = 0x52813960
for ops in [(MOV, RET), (0xd503245f, MOV, 0xd65f0fff), (0xd503201f, MOV, RET),
            (0x14000002, 0, 0x52813968, 0x2a0803e0, RET),
            (0xa9bf7bfd, 0x910003fd, MOV, 0xa8c17bfd, RET),
            (0x52813888, 0x11001d00, RET), (0x18000200, RET),
            (0x90000008, 0xb9404100, RET), (0x10000208, 0xb9400100, RET)]:
    assert decode(*ops, constant=2507)["factory_version"] == 2507, ops
assert decode(0xd2814560, RET)["factory_version"] == 2603
for ops, reason in [
        ((0x14000000,), "cycle"), ((MOV,), "outside-image-text"),
        ((MOV, 0x94000000, RET), "call"), ((MOV, 0x54000040, RET), "conditional"),
        ((0x14000002, RET), "outside-image-text"), ((0x52813968, RET), "unresolved-return"),
        ((0x18000200, RET), "not-static-constant"), ((0xb9404100, RET), "unknown-base"),
        ((0x52800000, RET), "not-four-digit-version"), ((0xd503201f,)*24, "step-limit")]:
    result = decode(*ops)
    assert result["factory_version"] is None and result["version_reason"] == reason, result
print("PASS bounded factory return forms and unknown/dynamic refusal")

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    stamp = "20261228-211314"
    folder = root/("private-gps-manager-home-live-"+stamp)
    folder.mkdir()
    assert gps.version_labels(root, stamp) == {"status": "no-version-assert"}
    (folder/"startup.log").write_text(
        "gpsd[200:9] #gdd,version,expected,25.07,actual,2603\n"
        "gpsd[201:1] #gdd,version,expected,2603\n"
        "gpsd[200:1] #gdd,remote interface version 25070\n"
        "gpsd[200:1] #gdd,local interface version 2507.4\n"
        "gpsd[200:1] #gdd,version 2603 2507 /Users/secret\n"
        "gpsd[200:9] GpsdUtil.cpp:83: assertion failure in deviceVersionCheck\n")
    assert gps.version_labels(root, stamp) == {"200": {"version_assert": True, "expected": 2507, "actual": 2603}}
    (folder/"raw").mkdir()
    (folder/"raw/0005-idle.log").write_text("gpsd[200:4] version expected: 2603\n")
    assert gps.version_labels(root, stamp)["200"]["expected"] == "conflict"
    fail(lambda: gps.version_labels(root, "../bad"))
print("PASS optional offline version labels, snapshot conflicts, privacy and PID boundaries")

# Alternative compiler frame layouts after a hint, not handset bytes.
sub, save, fp = 0xd100c3ff, 0xa9027bfd, 0x910083fd
restore, release = 0xa9427bfd, 0x9100c3ff
for body in [(sub, save, fp, MOV, restore, release),
             (0xa9be4ff4, MOV, 0xa8c24ff4),
             (sub, save, fp, MOV+8, 0xb9000fe8, 0xb9400fe0, restore, release)]:
    assert decode(0xd503201f, *body, RET)["factory_version"] == 2507
for body in [(sub, MOV), (sub, save, MOV, release), (save, MOV),
             (sub, save, save, MOV, restore, release), (sub, 0xb9400fe0, release),
             (sub, save, MOV+8, 0xb90023e8, restore, release), (sub, MOV, 0x910043ff)]:
    assert decode(0xd503201f, *body, RET)["factory_version"] is None

data = bytearray(4096)
label = b"N4gnss15GnssAdaptDeviceE" + bytes(1)
data[64:64+len(label)] = label
struct.pack_into("<Q", data, 520, 64)
struct.pack_into("<QQ", data, 600, 0, 512)
struct.pack_into("<62Q", data, 616, *([2048]*62))
struct.pack_into("<II", data, 2048, MOV, RET)


def metadata():
    return gps.device_metadata(lambda addr, n: data[addr:addr+n], [(2048, 2056)], [],
                               [(32, 256)], [(512, 1536)])


assert metadata() == dict(state="plain-pointer-run", in_image_prefix=62,
                          slot0_constant=2507, slot0_reason="constant-return")
struct.pack_into("<QQQQQ", data, 1200, 0, 512, 2048, 2048, 2048)
assert metadata() == {"state": "ambiguous-table"}
struct.pack_into("<Q", data, 520, 0)
assert metadata() == {"state": "no-plain-type-reference"}
data[64] = 0
assert metadata() == {"state": "no-type-name"}
print("PASS alternate compiler frames, invalid spill/restore, RTTI ambiguity and missing evidence")
