"""Tiny synthetic arm64 dylib. No vendor symbols or files required."""
import struct
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
import gps_abi as abi


def fixture():
    data = bytearray(4096)
    base = 0x180000000
    struct.pack_into("<8I", data, 0, 0xfeedfacf, 0x100000c, 2, 6, 2, 96, 0, 0)
    struct.pack_into("<II16s4Q", data, 32, 0x19, 72, b"__TEXT", base, len(data), 0, len(data))
    struct.pack_into("<6I", data, 104, 2, 24, 128, 4, 256, 256)
    names = [("_getGnssDeviceVersion", 512), ("__ZTVN4gnss15GnssAdaptDeviceE", 1024),
             ("__ZN4gnss15GnssAdaptDevice5resetEv", 640),
             ("__ZN4gnss6Device22getObjectVersionNumberEv", 512)]
    idx = 1
    for i, (name, off) in enumerate(names):
        struct.pack_into("<IBBHQ", data, 128+16*i, idx, 0xf, 1, 0, base+off)
        data[256+idx:256+idx+len(name)] = name.encode()
        idx += len(name)+1
    struct.pack_into("<II", data, 512, 0x52800000 | (2507 << 5), 0xd65f03c0)
    struct.pack_into("<Q", data, 1040, base+512)
    struct.pack_into("<Q", data, 1064, base+640)
    return bytes(data)


sample = fixture()
info, slots = abi.inventory(sample)
assert info["factory_version"] == 2507 and info["object_versions"] == [2507]
assert slots[0] == "getObjectVersionNumber" and slots[3] == "reset"
assert abi.compare(["getObjectVersionNumber", "D1", "D0", "clear"], slots) == dict(compared=2, differing_indices=[3])
assert abi.inventory(sample[:512]+bytes(8)+sample[520:])[0]["factory_version"] is None
for data, kit in [(sample, True), (sample[:-1], False), (bytes(4096), False), (b"", False)]:
    try:
        abi.inventory(data, kit)
    except ValueError:
        continue
    raise AssertionError("malformed or unpinned kit accepted")
with TemporaryDirectory() as tmp, patch("shutil.which", return_value="ipsw"), patch("subprocess.run") as run:
    d = Path(tmp)
    src = d/"local test.ipsw"
    src.touch()
    lib = d/"libolaf.dylib"
    lib.write_bytes(sample)
    run.return_value.returncode = 0
    assert abi.extract(src, d) == lib
    assert run.call_args.args[0][3:6] == [str(src.resolve()), "/usr/lib/libolaf.dylib", "--slide"]
print("PASS GNSS ABI inventory, partial symbols, missing version, kit pin and local input")
