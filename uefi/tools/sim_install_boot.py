import sys, hashlib, shutil
from pathlib import Path

sys.path.insert(0, '/mnt/e/uefi/repo/boot/opencore')
from Platform.OpenCore import OpenCore, OpenCoreBoot
from Library import OcBootImageLib, OcDualLib, OcDuetLib

run = Path('/mnt/e/uefi/logs/install_run')
efi = run / 'EFI'
kit = Path('/tmp/ck/Darwin-OpenCore')          # last unzipped kit (diag)
assert (kit / 'prebuilt/OpenDuet').is_file(), kit
# what the kit's own Python sees: SOURCE is inside the kit, so prebuilt/OpenDuet is used instead of compiling
OcDuetLib.SOURCE = kit / 'boot/opencore/Platform/OpenDuet'
shutil.copy2(kit / 'prebuilt/OpenDuet', efi / 'OC/UEFI/OpenDuet.bin')
dump = run / 'dump'
free = OpenCore.free_ram(dump)
base, payload = OpenCoreBoot.uefi_alone(efi, kit, free, 'dualboot=1')
print('base', hex(base), 'payload', len(payload))
stock = Path('/mnt/e/uefi/build/Darwin-OpenPick-haotian-boot-test.img').read_bytes()
pick = (kit / 'prebuilt/OpenPick').read_bytes()
img = OpenCoreBoot.for_place(efi, 'boot', stock, base, payload, b'', pick)
print('new image', len(img), 'fits stock', len(img) <= len(stock), 'sha256', hashlib.sha256(img).hexdigest())
old = OcBootImageLib.parts_of(stock)
new = OcBootImageLib.parts_of(img)
p0, a0 = OcDualLib.taken_apart(old.kernel)
p1, a1 = OcDualLib.taken_apart(new.kernel)
print('android kernel preserved byte for byte:', a0 == a1, len(a1))
print('new kernel marker', new.kernel[:4].hex(), 'header', {k: OcBootImageLib.header_of(img)[k] for k in ('version', 'kernel_size', 'ramdisk_size')})
print('OpenDuet diag inside new kernel:', b'DIAG forcing eUSB2 repeater off' in new.kernel)
print('OpenDuet normal init strings inside:', b'eUSB2 repeater is not up, initializing it' in new.kernel)
print('OpenPick bootmonitor mark inside:', b'bootmonitor.bootmode' in new.kernel[:1 << 20])
Path('/tmp/install_boot_sim.img').write_bytes(img)
