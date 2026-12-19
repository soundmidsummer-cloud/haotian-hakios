import sys, hashlib, struct
from pathlib import Path

base_dir = Path('/mnt/e/uefi')
sys.path.insert(0, str(base_dir / 'repo/boot/opencore'))
from Library import OcBootImageLib, OcDualLib, OcAvbLib
from Platform.OpenCore import OpenCore, OpenCoreBoot

run = base_dir / 'logs/install_run'
efi = run / 'EFI'
dump = run / 'dump'
pick_path = run / 'OpenPick.new'
OcDualLib.build(pick_path)
pick = pick_path.read_bytes()
print('OpenPick built:', len(pick), 'magic', pick[0x40:0x44], 'ARMd', pick[56:60])

free = OpenCore.free_ram(dump)
kit = Path('/tmp/kitcheck3/Darwin-OpenCore')
base, payload = OpenCoreBoot.uefi_alone(efi, kit, free, 'dualboot=1')
print('base', hex(base), 'payload', len(payload))

stock = (run / 'boot_a_twrp_backup.img').read_bytes()
img = OpenCoreBoot.for_place(efi, 'boot', stock, base, payload, b'', pick)
out = base_dir / 'build/Darwin-OpenPick-haotian-boot-test.img'
out.write_bytes(img)
print('wrote', out, len(img), 'sha256', hashlib.sha256(img).hexdigest())

h = OcBootImageLib.header_of(img)
print('header', {k: h[k] for k in ('version', 'page', 'kernel_size', 'ramdisk_size')}, 'sig', struct.unpack_from('<I', img, 1580)[0])
parts = OcBootImageLib.parts_of(img)
print('parts kernel', len(parts.kernel), 'ramdisk', len(parts.ramdisk), 'rest', len(parts.rest))
print('OpenPick at kernel start:', parts.kernel[:4].hex(), 'mark', parts.kernel[0x40:0x44], 'ARMd', parts.kernel[56:60])
# embedded Android kernel must be the stock kernel, byte for byte
packing, android = OcDualLib.taken_apart(OcBootImageLib.parts_of(stock).kernel)
_, new_android = OcDualLib.taken_apart(parts.kernel)
print('android kernel len', len(android), 'match in composed:', new_android == android)
at, size = struct.unpack_from('<QQ', parts.kernel, 0x48)  # android_at, loop? offsets: MARK 4+4, android_at @0x48, darwin_at @0x50, android_size @0x58
print('composed android_at', at, 'android_size', size, 'bytes match', parts.kernel[at:at+size] == android)
fw = OcAvbLib.read_footer(img)
print('AVB partition_size', fw['partition_size'], 'image_size', fw['image_size'])
# confirm OpenPick marker string is in the binary
print('bootmode string in OpenPick:', b'bootmonitor.bootmode=' in parts.kernel[:2 << 20])
