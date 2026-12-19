from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Library/OcUsbLib.py')
s = p.read_text(encoding='utf-8')
old = """    flags = SM8750_REPEATER if usb.get('Repeater') else 0
    out = HEAD.pack(MAGIC, SM8750_VERSION, KINDS[SM8750], 0, base, iommu, stream, 0) + SM8750_BODY.pack(
        flags, 0, gcc, tcsr, phy, gcc_size, tcsr_size, phy_size, dwc3_size)
    spmi = usb.get('Spmi')
    if spmi:"""
new = """    flags = SM8750_REPEATER if usb.get('Repeater') else 0
    spmi_body = b''
    spmi = usb.get('Spmi')
    if spmi:"""
assert old in s
s = s.replace(old, new)
old2 = """        flags |= SM8750_SPMI
        out += SM8750_SPMI_BODY.pack(1, len(params) // 2, *regions, sid, ee, channel, reg_base, 0, 0,
                                     bytes(params) + bytes(32 - len(params)))
    return out"""
new2 = """        flags |= SM8750_SPMI
        spmi_body = SM8750_SPMI_BODY.pack(1, len(params) // 2, *regions, sid, ee, channel, reg_base, 0, 0,
                                          bytes(params) + bytes(32 - len(params)))
    return HEAD.pack(MAGIC, SM8750_VERSION, KINDS[SM8750], 0, base, iommu, stream, 0) + SM8750_BODY.pack(
        flags, 0, gcc, tcsr, phy, gcc_size, tcsr_size, phy_size, dwc3_size) + spmi_body"""
assert old2 in s
s = s.replace(old2, new2)
p.write_text(s, encoding='utf-8')

p = Path('E:/uefi/repo/boot/opencore/Utilities/tests/test_sm8750.py')
s = p.read_text(encoding='utf-8')
old = """        root = haotian()
        root.find('/soc/qcom,spmi@c42d000/qcom,pmih010x@7/eusb2-repeater@fd00').props.pop('qcom,param-override-seq')
        self.assertIsNone(usb_of(root)['spmi'])"""
new = """        root = haotian()
        root.find('/soc/qcom,spmi@c42d000').props['qcom,ee'] = cells(6)       # (not an EE of SM8750's arbiter)
        self.assertIsNone(usb_of(root)['spmi'])"""
assert old in s
s = s.replace(old, new)
p.write_text(s, encoding='utf-8')
print('ok')
