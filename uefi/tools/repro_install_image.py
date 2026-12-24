import sys, hashlib, struct
from pathlib import Path

base_dir = Path('/mnt/e/uefi')
sys.path.insert(0, str(base_dir / 'repo/boot/opencore'))
from Library import OcProfileLib, OcBootImageLib
from Platform.OpenCore import OpenCore, OpenCoreBoot

run = base_dir / 'logs/install_run'
efi = run / 'EFI'
dump = run / 'dump'
p = OcProfileLib.profile(dump)
print('profile maker/codename:', p.get('maker'), p.get('codename'))
free = OpenCore.free_ram(dump)
kit = Path('/tmp/kitcheck3/Darwin-OpenCore')
base, payload = OpenCoreBoot.uefi_alone(efi, kit, free, 'dualboot=1')
print('uefi_alone base', hex(base), 'payload len', len(payload))

out = run / 'UEFI-repro.img'
img_fast = OpenCoreBoot.image_of(efi, payload, out, base)
h1 = hashlib.sha256(img_fast.read_bytes()).hexdigest()
h2 = hashlib.sha256((run / 'UEFI-install.img').read_bytes()).hexdigest()
print('fastboot image repro', img_fast.stat().st_size, h1[:16], 'pulled', h2[:16], 'MATCH' if h1 == h2 else 'DIFF')

stock = (run / 'haotian-recovery_a-457af179cdd0.img').read_bytes()
boot = Path('/mnt/d/platform-tools/haotian_backup_20261022_210848/partitions/boot_a.img').read_bytes()
rec = OpenCoreBoot.for_place(efi, 'recovery', stock, base, payload, boot, b'')
h3 = hashlib.sha256(rec).hexdigest()
print('recovery image len', len(rec), 'sha', h3, 'written-record c2a32dc6...',
      'MATCH' if h3.startswith('c2a32dc651a46040') else 'DIFF')
(run / 'recovery_repro.img').write_bytes(rec)


def show(tag, b):
    hv = struct.unpack_from('<I', b, 40)[0] if len(b) > 44 else -1
    ks, rs = struct.unpack_from('<II', b, 8)
    print(tag, 'len', len(b), 'magic', b[:8], 'hdrver', hv, 'kernel_size', ks, 'ramdisk_size', rs)
    if hv == 4:
        print('  cmdline', b[44:44 + 120].split(b'\0')[0])
        print('  avb footer at', b.rfind(b'AVBf'))
        print('  last 32', b[-32:].hex())
    if hv == 4:
        sig = struct.unpack_from('<I', b, 1580)[0]
        print('  signature_size', sig)


show('STOCK(TWRP)', stock)
show('NEW(recovery)', rec)
try:
    parts = OcBootImageLib.parts_of(rec)
    print('repro parts kernel', len(parts.kernel), 'ramdisk', len(parts.ramdisk), 'rest', len(parts.rest))
    print('kernel first bytes', parts.kernel[:16].hex())
    print('ramdisk first bytes', parts.ramdisk[:16].hex())
except Exception as e:
    print('parts_of error', type(e).__name__, e)
