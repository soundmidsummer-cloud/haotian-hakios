"""Checks the SM8750 recipe against Xiaomi 15 Pro's own haotian.dtb (outside the repository, evidence only)."""
import json
import sys
import tempfile
from pathlib import Path

OPENCORE = Path('/mnt/e/uefi/repo/boot/opencore')
sys.path.insert(0, str(OPENCORE))
from Library import OcConfigurationLib as C, OcDeviceTreeLib as fdt, OcProfileLib, OcUsbLib  # noqa: E402
from Platform.OpenCore import OpenCore, OpenCoreBuild  # noqa: E402

blob = Path('/mnt/e/uefi/reference/haotian/haotian.dtb').read_bytes()
root = fdt.parse_dtb(blob)
regs = OcProfileLib.regs_by_path(root)
held = [{'name': 'a600000.dwc3', 'state': 'configured',
         'node': '/sys/firmware/devicetree/base/soc/ssusb@a600000/dwc3@a600000'}]
print('root compatible:', root.compatible())
print('model:', root.string('model'))
usb = OcUsbLib.driver(root, regs, held)
print('driver:', json.dumps({k: (hex(v) if isinstance(v, int) else v) for k, v in usb.items()}, ensure_ascii=False))
with tempfile.TemporaryDirectory() as work:
    w = Path(work)
    (w / 'dtb').mkdir()
    (w / 'dtb' / 'android.dtb').write_bytes(blob)
    (w / 'display.json').write_text(json.dumps({'width': 1440, 'height': 3200}))
    (w / 'usb.json').write_text(json.dumps([{'name': 'a600000.dwc3', 'state': 'configured',
                                             'node': '/sys/firmware/devicetree/base/soc/ssusb@a600000/dwc3@a600000'}]))
    (w / 'partitions.json').write_text(json.dumps({'lk': {}, 'boot': {}, 'recovery': {}}))
    (w / 'props.json').write_text(json.dumps({
        'ro.product.device': 'haotian', 'ro.product.manufacturer': 'Xiaomi', 'ro.soc.manufacturer': 'Qualcomm',
        'ro.soc.model': 'SM8750', 'ro.board.platform': 'sun', 'ro.hardware': 'qcom'}))
    p = OcProfileLib.profile(w)
print('profile soc/vendor/device:', p.get('soc'), p.get('vendor'), p.get('device'), '| model_tree:', p.get('model_tree'))
print('profile usb:', json.dumps({k: (hex(v) if isinstance(v, int) else v) for k, v in p['usb'].items()}, ensure_ascii=False))
config = OpenCoreBuild.make_config(p, [], 'the live tree', [])
print('config UEFI>Usb:', json.dumps({k: (hex(v) if isinstance(v, int) else v) for k, v in config['UEFI']['Usb'].items()},
                                     ensure_ascii=False))
errors, warnings = C.check_config(config, kernel=False)
print('check_config Usb errors:', [e for e in errors if 'Usb' in e])
entry = OcUsbLib.entry(config['UEFI']['Usb'])
print('entry bytes:', len(entry), 'hex:', entry.hex())
print('usb_lines:')
for line in OpenCore.usb_lines(p):
    print('  ', line)
