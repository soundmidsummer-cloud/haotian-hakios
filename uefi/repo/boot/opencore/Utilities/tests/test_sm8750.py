"""Xiaomi 15 Pro (haotian, SM8750): the M31 eUSB2 PHY, SPMI repeater and DWC3 recipe OpenCore puts into config.plist,
and the host harness of OpenDuet's SM8750 module (Sm8750Usb.h). The tree here is written after the phone's own haotian.dtb.

  python3 -m unittest discover -s Utilities/tests          from boot/opencore
"""
from __future__ import annotations

import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1]))

from Library import OcConfigurationLib as C  # noqa: E402
from Library import OcDeviceTreeLib as fdt  # noqa: E402
from Library import OcProfileLib, OcUsbLib  # noqa: E402
from Platform.OpenCore import OpenCore, OpenCoreBuild  # noqa: E402

SIZE = OcUsbLib.HEAD.size + OcUsbLib.SM8750_BODY.size + OcUsbLib.SM8750_SPMI_BODY.size  # 40 + 64 + 128 = 232
TUNE = [0x50, 0x00, 0x51, 0x0E, 0x52, 0x01, 0x53, 0x07, 0x54, 0x03, 0x55, 0x03,
        0x56, 0x00, 0x57, 0x06, 0x58, 0x02, 0x59, 0x03, 0x5A, 0x01, 0x5B, 0x02]       # (offset, value)
TUNE_TREE = [0x00, 0x50, 0x0E, 0x51, 0x01, 0x52, 0x07, 0x53, 0x03, 0x54, 0x03, 0x55,
             0x00, 0x56, 0x06, 0x57, 0x02, 0x58, 0x03, 0x59, 0x01, 0x5A, 0x02, 0x5B]  # (value, offset) as DTS


def cells(*values: int) -> bytes:
    return struct.pack(f'>{len(values)}I', *values)


def wide(*values: int) -> bytes:
    return struct.pack(f'>{len(values)}Q', *values)


def haotian() -> fdt.Node:
    """The USB/SPMI part of Xiaomi 15 Pro's tree: GCC at 0x100000, TCSRCC at 0xf204008, M31 eUSB2 PHY at 0x88e3000,
    DWC3 at 0xa600000 through apps-smmu stream 0x40, the PMIH010x eUSB2 repeater (SPMI slave 7, 0xfd00) on the SPMI PMIC
    arbiter (core 0xc400000, chnls 0xc500000, obsrvr 0xc440000, cnfg 0xc42d000; EE 0, channel 0)."""
    root = fdt.Node()
    root.props = {'#address-cells': cells(2), '#size-cells': cells(2),
                  'model': b'Qualcomm Technologies, Inc. Haotian based on SM8750\0',
                  'compatible': b'qcom,sun-mtp\0qcom,sun\0qcom,mtp\0'}
    soc = root.child('soc', create=True)
    soc.props = {'#address-cells': cells(2), '#size-cells': cells(2), 'ranges': b''}

    names = {'reg_names': 'reg-names', 'USB3_GDSC_supply': 'USB3_GDSC-supply', 'usb_phy': 'usb-phy',
             'usb_repeater': 'usb-repeater', 'qcom_channel': 'qcom,channel', 'qcom_ee': 'qcom,ee',
             'qcom_bus_id': 'qcom,bus-id', 'qcom_param_override_seq': 'qcom,param-override-seq',
             'qcom_host_param_override_seq': 'qcom,host-param-override-seq'}

    def node(parent: fdt.Node, name: str, **props) -> fdt.Node:
        child = parent.child(name, create=True)
        child.props = {names.get(key, key): value for key, value in props.items()}
        return child
    node(soc, 'clock-controller@100000', compatible=b'qcom,sun-gcc\0syscon\0', reg=wide(0x100000, 0x1F4200), phandle=cells(53))
    node(soc, 'clock-controller@f204008', compatible=b'qcom,sun-tcsrcc\0syscon\0', reg=wide(0xF204008, 0x3004),
         phandle=cells(93))
    node(soc, 'rpmhcc', phandle=cells(54))
    node(soc, 'apps-smmu@15000000', compatible=b'qcom,qsmmu-v500\0', reg=wide(0x15000000, 0x100000), phandle=cells(124))
    usb = node(soc, 'ssusb@a600000', compatible=b'qcom,dwc-usb3-msm\0', reg=wide(0xA600000, 0x100000, 0x1FC6000, 4),
               phandle=cells(1345), clocks=cells(53, 156, 53, 11, 53, 3, 53, 158, 53, 161), resets=cells(53, 24),
               USB3_GDSC_supply=cells(101))
    node(usb, 'dwc3@a600000', compatible=b'snps,dwc3\0', reg=wide(0xA600000, 0xD93C), iommus=cells(124, 0x40, 0),
         usb_phy=cells(838, 839))
    node(soc, 'hsphy@88e3000', compatible=b'qcom,usb-m31-eusb2-phy\0',
         reg=wide(0x88E3000, 0x29C, 0x88E2000, 4, 0xC278000, 4),
         reg_names=b'eusb2_phy_base\0eud_enable_reg\0eud_detect_reg\0', clocks=cells(54, 27, 93, 2), resets=cells(53, 19),
         usb_repeater=cells(1679), phandle=cells(838))
    node(soc, 'ssphy@88e8000', compatible=b'qcom,usb-ssphy-qmp-dp-combo\0', reg=wide(0x88E8000, 0x3000), phandle=cells(839))
    spmi = node(soc, 'qcom,spmi@c42d000', compatible=b'qcom,spmi-pmic-arb\0',
                reg=wide(0xC42D000, 0x4000, 0xC400000, 0x3000, 0xC500000, 0x400000, 0xC440000, 0x80000, 0xC4C0000, 0x10000),
                reg_names=b'cnfg\0core\0chnls\0obsrvr\0intr\0', qcom_channel=cells(0), qcom_ee=cells(0),
                qcom_bus_id=cells(0), phandle=cells(135))
    spmi.props['#address-cells'] = cells(2)
    spmi.props['#size-cells'] = cells(0)
    pmic = node(spmi, 'qcom,pmih010x@7', compatible=b'qcom,spmi-pmic\0', reg=cells(7, 0))
    pmic.props['#address-cells'] = cells(1)
    pmic.props['#size-cells'] = cells(0)
    node(pmic, 'eusb2-repeater@fd00', compatible=b'qcom,pmic-eusb2-repeater\0', reg=cells(0xFD00), phandle=cells(1679),
         qcom_param_override_seq=cells(*TUNE_TREE),
         qcom_host_param_override_seq=cells(0x00, 0x50, 0x0E, 0x51, 0x05, 0x52, 0x07, 0x53, 0x02, 0x54, 0x03, 0x55,
                                           0x03, 0x56, 0x05, 0x57, 0x02, 0x58, 0x03, 0x59, 0x03, 0x5A, 0x02, 0x5B))
    return root


def usb_of(root: fdt.Node, held: list[dict] | None = None) -> dict:
    regs = OcProfileLib.regs_by_path(root)
    if held is None:
        held = [{'name': 'a600000.dwc3', 'state': 'configured', 'node': '/soc/ssusb@a600000/dwc3@a600000'}]
    return OcUsbLib.driver(root, regs, held)


def dump(folder: Path, root: fdt.Node) -> dict:
    (folder / 'dtb').mkdir()
    (folder / 'dtb' / 'android.dtb').write_bytes(fdt.to_dtb(root))
    (folder / 'display.json').write_text(json.dumps({'width': 1440, 'height': 3200}))
    (folder / 'usb.json').write_text(json.dumps([{'name': 'a600000.dwc3', 'state': 'configured',
                                                  'node': '/sys/firmware/devicetree/base/soc/ssusb@a600000/dwc3@a600000'}]))
    (folder / 'partitions.json').write_text(json.dumps({'lk': {}, 'boot': {}, 'recovery': {}}))
    (folder / 'props.json').write_text(json.dumps({
        'ro.product.device': 'haotian', 'ro.product.manufacturer': 'Xiaomi', 'ro.soc.manufacturer': 'Qualcomm',
        'ro.soc.model': 'SM8750', 'ro.board.platform': 'sun', 'ro.hardware': 'qcom'}))
    return OcProfileLib.profile(folder)


def good_entry() -> dict:
    return {'Controller': 'SM8750', 'Base': 0xA600000, 'Iommu': 0x15000000, 'Stream': 0x40, 'Gcc': 0x100000,
            'Tcsr': 0xF204008, 'Phy': 0x88E3000, 'GccSize': 0x1F4200, 'TcsrSize': 0x3004, 'PhySize': 0x29C,
            'Dwc3Size': 0x100000, 'Repeater': True, 'Steps': [],
            'Spmi': {'Core': 0xC400000, 'CoreSize': 0x3000, 'Chnls': 0xC500000, 'ChnlsSize': 0x400000,
                     'Obsrvr': 0xC440000, 'ObsrvrSize': 0x80000, 'Cnfg': 0xC42D000, 'CnfgSize': 0x4000,
                     'Sid': 7, 'Ee': 0, 'Channel': 0, 'RegBase': 0xFD00, 'Params': TUNE}}


class Sm8750(unittest.TestCase):
    def test_the_phone_gets_its_own_recipe(self):
        usb = usb_of(haotian())
        self.assertEqual(usb['controller'], 'SM8750')
        self.assertEqual((usb['base'], usb['iommu'], usb['stream']), (0xA600000, 0x15000000, 0x40))
        self.assertEqual((usb['gcc'], usb['gcc_size']), (0x100000, 0x1F4200))
        self.assertEqual((usb['tcsr'], usb['tcsr_size']), (0xF204008, 0x3004))
        self.assertEqual((usb['phy'], usb['phy_size']), (0x88E3000, 0x29C))
        self.assertEqual(usb['dwc3_size'], 0x100000)
        self.assertTrue(usb['repeater'])
        self.assertEqual(usb['steps'], [])
        self.assertEqual(usb['node'], '/soc/ssusb@a600000')
        self.assertEqual(usb['spmi'], {
            'core': 0xC400000, 'core_size': 0x3000, 'chnls': 0xC500000, 'chnls_size': 0x400000,
            'obsrvr': 0xC440000, 'obsrvr_size': 0x80000, 'cnfg': 0xC42D000, 'cnfg_size': 0x4000,
            'sid': 7, 'ee': 0, 'channel': 0, 'reg_base': 0xFD00, 'params': TUNE})

    def test_the_entry_is_version_3_with_spmi_body(self):
        entry = OcUsbLib.entry(good_entry())
        self.assertEqual(len(entry), SIZE)
        self.assertEqual(len(entry), 232)
        magic, version, kind, count, base, iommu, stream, pad = OcUsbLib.HEAD.unpack_from(entry)
        self.assertEqual((magic, version, kind, count, base, iommu, stream, pad), (b'ODUS', 3, 3, 0, 0xA600000, 0x15000000, 0x40, 0))
        body = OcUsbLib.SM8750_BODY.unpack_from(entry, OcUsbLib.HEAD.size)
        self.assertEqual(body, (3, 0, 0x100000, 0xF204008, 0x88E3000, 0x1F4200, 0x3004, 0x29C, 0x100000))  # flags 1|2
        spmi = OcUsbLib.SM8750_SPMI_BODY.unpack_from(entry, OcUsbLib.HEAD.size + OcUsbLib.SM8750_BODY.size)
        self.assertEqual(spmi[:2], (1, 12))
        self.assertEqual(spmi[2:10], (0xC400000, 0x3000, 0xC500000, 0x400000, 0xC440000, 0x80000, 0xC42D000, 0x4000))
        self.assertEqual(spmi[10:14], (7, 0, 0, 0xFD00))
        self.assertEqual(spmi[16], bytes(TUNE) + bytes(8))

    def test_without_spmi_the_old_104_byte_entry_is_kept(self):
        entry = {k: v for k, v in good_entry().items() if k not in ('Spmi',)}
        blob = OcUsbLib.entry(entry)
        self.assertEqual(len(blob), 104)
        self.assertEqual(OcUsbLib.SM8750_BODY.unpack_from(blob, OcUsbLib.HEAD.size)[0], 1)

    def test_profile_to_config_and_payload(self):
        with tempfile.TemporaryDirectory() as work:
            p = dump(Path(work), haotian())
        self.assertEqual((p['soc'], p['usb']['controller']), ('sm8750', 'SM8750'))
        config = OpenCoreBuild.make_config(p, [], 'the live tree', [])
        usb = config['UEFI']['Usb']
        self.assertEqual((usb['Controller'], usb['Gcc'], usb['Tcsr'], usb['Phy'], usb['Repeater']),
                         ('SM8750', 0x100000, 0xF204008, 0x88E3000, True))
        self.assertEqual(usb['Spmi'], {'Core': 0xC400000, 'CoreSize': 0x3000, 'Chnls': 0xC500000, 'ChnlsSize': 0x400000,
                                       'Obsrvr': 0xC440000, 'ObsrvrSize': 0x80000, 'Cnfg': 0xC42D000, 'CnfgSize': 0x4000,
                                       'Sid': 7, 'Ee': 0, 'Channel': 0, 'RegBase': 0xFD00, 'Params': TUNE})
        errors, _ = C.check_config(config, kernel=False)
        self.assertEqual([error for error in errors if 'Usb' in error], [])
        entry = OcUsbLib.entry(usb)
        self.assertEqual(len(entry), SIZE)
        self.assertEqual(OcUsbLib.HEAD.unpack_from(entry)[1:4], (3, 3, 0))
        lines = ' '.join(OpenCore.usb_lines(p))
        self.assertIn("OpenDuet's SM8750 module", lines)
        self.assertIn('M31 eUSB2 PHY 0x88e3000', lines)
        self.assertIn('eUSB2 repeater on SPMI slave 7 at 0xfd00', lines)
        self.assertIn('enables it only when it is not already up', lines)

    def test_only_sm8750_and_only_with_its_links(self):
        root = haotian()
        root.props['compatible'] = b'qcom,kona-mtp\0qcom,kona\0'
        self.assertIn('only driven on SM8750', usb_of(root)['why'])

        root = haotian()
        root.find('/soc/hsphy@88e3000').props['clocks'] = cells(54, 27)
        self.assertIn('TCSR_USB2_CLKREF_EN', usb_of(root)['why'])

        root = haotian()
        root.find('/soc/hsphy@88e3000').props['resets'] = cells(54, 19)
        self.assertIn('reset is not one of GCC', usb_of(root)['why'])

        root = haotian()
        soc = root.find('/soc')
        soc.children.remove(root.find('/soc/clock-controller@100000'))
        self.assertIn('GCC of SM8750', usb_of(root)['why'])

        root = haotian()
        root.find('/soc/hsphy@88e3000').props['reg'] = wide(0x88E3000, 0x100)
        self.assertIn('bytes in the tree', usb_of(root)['why'])

    def test_spmi_missing_or_unusable_is_left_to_the_bootloader(self):
        root = haotian()
        root.find('/soc/qcom,spmi@c42d000').props['status'] = b'disabled\0'
        usb = usb_of(root)
        self.assertEqual(usb['controller'], 'SM8750')
        self.assertTrue(usb['repeater'])
        self.assertIsNone(usb['spmi'])
        lines = ' '.join(OpenCore.usb_lines({'usb': usb}))
        self.assertIn('no SM8750 SPMI arbiter', lines)
        blob = OcUsbLib.entry({'Controller': 'SM8750', 'Base': usb['base'], 'Gcc': usb['gcc'], 'Tcsr': usb['tcsr'],
                               'Phy': usb['phy'], 'GccSize': usb['gcc_size'], 'TcsrSize': usb['tcsr_size'],
                               'PhySize': usb['phy_size'], 'Dwc3Size': usb['dwc3_size'], 'Repeater': True,
                               'Iommu': usb['iommu'], 'Stream': usb['stream'], 'Steps': []})
        self.assertEqual(len(blob), 104)

        root = haotian()
        root.find('/soc/qcom,spmi@c42d000').props['qcom,ee'] = cells(6)       # (not an EE of SM8750's arbiter)
        self.assertIsNone(usb_of(root)['spmi'])

        root = haotian()
        root.find('/soc/hsphy@88e3000').props.pop('usb-repeater')
        usb = usb_of(root)
        self.assertFalse(usb['repeater'])
        self.assertIsNone(usb['spmi'])
        self.assertIn('no eUSB2 repeater', ' '.join(OpenCore.usb_lines({'usb': usb})))

    def test_a_bad_entry_is_refused(self):
        good = good_entry()
        spmi = good['Spmi']
        cases = (({'Gcc': 0}, 'Gcc'), ({'Phy': 0x88E3002}, 'Phy'), ({'GccSize': 0x39090}, 'GccSize'),
                 ({'TcsrSize': 0x2003}, 'TcsrSize'), ({'Dwc3Size': 0xD93C}, 'Dwc3Size'),
                 ({'Iommu': 0x15000000, 'Stream': 0x10000}, 'Stream'), ({'Gcc': 0xA600000}, 'overlap'),
                 ({'Steps': ['wait 10']}, 'Steps'),
                 ({'Repeater': False}, 'Spmi'), ({'Spmi': {**spmi, 'Ee': 6}}, 'Ee'), ({'Spmi': {**spmi, 'Sid': 16}}, 'Sid'),
                 ({'Spmi': {**spmi, 'ChnlsSize': 0x200000}}, 'ChnlsSize'), ({'Spmi': {**spmi, 'RegBase': 0xFD08}}, 'RegBase'),
                 ({'Spmi': {**spmi, 'Params': [1, 2, 3]}}, 'Params'), ({'Spmi': {**spmi, 'Params': [1, 256]}}, 'Params'))
        for change, why in cases:
            with self.subTest(change):
                with self.assertRaises(OcUsbLib.UsbError) as caught:
                    OcUsbLib.entry({**good, **change})
                self.assertIn(why, str(caught.exception))

    @unittest.skipUnless(shutil.which('gcc') or shutil.which('cc'), 'no host C compiler for the SM8750 harness')
    def test_the_module_passes_its_host_harness(self):
        compiler = shutil.which('gcc') or shutil.which('cc')
        source = HERE / 'sm8750' / 'test_sm8750_usb.c'
        with tempfile.TemporaryDirectory() as work:
            exe = Path(work) / ('test_sm8750_usb' + ('.exe' if os.name == 'nt' else ''))
            build = subprocess.run([compiler, '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                                    f'-I{HERE.parents[1] / "Platform/OpenDuet"}', str(source), '-o', str(exe)],
                                   capture_output=True, text=True)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('all checks passed', run.stdout)


if __name__ == '__main__':
    unittest.main()
