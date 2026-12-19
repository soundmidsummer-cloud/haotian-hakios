from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Library/OcUsbLib.py')
s = p.read_text(encoding='utf-8')

s = s.replace(
    "SM8750_REPEATER = 1                      # flags: the phone's tree wires an eUSB2 repeater to the PHY\n",
    "SM8750_REPEATER = 1                      # flags: the phone's tree wires an eUSB2 repeater to the PHY\n"
    "SM8750_SPMI = 2                          # flags: the SPMI body (SM8750_SPMI_BODY) follows struct sm8750_usb\n"
    "SM8750_SPMI_BODY = struct.Struct('<II8Q4I32s')  # present, pairs, 4 x (base,size), sid, ee, channel, 0, 16 x (offset,value)\n"
    "SM8750_SPMI_MINIMUM = {'core': 0x3000, 'chnls': 0x400000, 'obsrvr': 0x8000, 'cnfg': 0x1000}\n")

helper = '''def sm8750_spmi(root: fdt.Node, regs, paths: dict[int, str], phy_node: fdt.Node) -> dict | None:
    """The SPMI PMIC arbiter and the eUSB2 repeater wired to the PHY, as the phone's tree has them: None when any of it is
    missing or not SM8750's shape (then the recipe leaves the repeater to the bootloader)."""
    node = phy_node.cell('usb-repeater')
    found = root.find(paths.get(node, '')) if node else None
    if found is None or not any('eusb2-repeater' in c for c in found.compatible()):
        return None
    reg_base = found.cell('reg')
    if reg_base is None or not 0x100 <= reg_base <= 0xff00 or reg_base & 0xff:
        return None
    parent = root.find(paths[node].rpartition('/')[0])
    cells = parent.cells('reg') if parent else []
    if not cells or not 0 <= cells[0] <= 15:
        return None
    raw = found.cells('qcom,param-override-seq')
    if len(raw) % 2 or len(raw) > 32:
        return None
    params = []
    for i in range(0, len(raw), 2):                     # (value, offset) as the tree has them
        value, offset = raw[i], raw[i + 1]
        if value > 0xff or offset > 0xff:
            return None
        params += [offset, value]
    for path, cell in root.walk():
        if not (cell.enabled() and 'qcom,spmi-pmic-arb' in cell.compatible() and regs.get(path)):
            continue
        names = cell.strings('reg-names')
        if len(names) != len(regs[path]) or not {'core', 'chnls', 'obsrvr', 'cnfg'} <= set(names):
            continue
        if cell.cell('qcom,bus-id', 0) != 0 or cell.cell('qcom,channel', 0) > 5 or cell.cell('qcom,ee', 0) > 5:
            continue
        region = {name: regs[path][i] for i, name in enumerate(names)}
        if any(region[name][1] < least for name, least in SM8750_SPMI_MINIMUM.items()):
            continue
        if any(region[name][0] < 0x1000 or region[name][0] > 0xffffffff for name in SM8750_SPMI_MINIMUM):
            continue
        return {'core': region['core'][0], 'core_size': region['core'][1],
                'chnls': region['chnls'][0], 'chnls_size': region['chnls'][1],
                'obsrvr': region['obsrvr'][0], 'obsrvr_size': region['obsrvr'][1],
                'cnfg': region['cnfg'][0], 'cnfg_size': region['cnfg'][1],
                'sid': cells[0], 'ee': cell.cell('qcom,ee', 0), 'channel': cell.cell('qcom,channel', 0),
                'reg_base': reg_base, 'params': params}
    return None


'''
anchor = "def m31_usb(root: fdt.Node, regs, outer: str, base: int, phy: str, phy_reg: tuple[int, int], paths: dict[int, str],\n"
assert anchor in s and 'def sm8750_spmi' not in s
s = s.replace(anchor, helper + anchor, 1)

old = """    if found is not None and any('eusb2-repeater' in c for c in found.compatible()):
        repeater = True
    return {'controller': SM8750, 'base': base, 'node': outer, 'chip': 'sm8750', 'clocks': True, 'steps': [],
            'gcc': gcc_base, 'gcc_size': gcc_size, 'tcsr': tcsr_base, 'tcsr_size': tcsr_size,
            'phy': phy_base, 'phy_size': phy_size, 'dwc3_size': dwc3_size, 'repeater': repeater, **extra}"""
new = """    if found is not None and any('eusb2-repeater' in c for c in found.compatible()):
        repeater = True
    spmi = sm8750_spmi(root, regs, paths, phy_node) if repeater else None
    return {'controller': SM8750, 'base': base, 'node': outer, 'chip': 'sm8750', 'clocks': True, 'steps': [],
            'gcc': gcc_base, 'gcc_size': gcc_size, 'tcsr': tcsr_base, 'tcsr_size': tcsr_size,
            'phy': phy_base, 'phy_size': phy_size, 'dwc3_size': dwc3_size, 'repeater': repeater, 'spmi': spmi, **extra}"""
assert old in s
s = s.replace(old, new)

old2 = """    flags = SM8750_REPEATER if usb.get('Repeater') else 0
    return HEAD.pack(MAGIC, SM8750_VERSION, KINDS[SM8750], 0, base, iommu, stream, 0) + SM8750_BODY.pack(
        flags, 0, gcc, tcsr, phy, gcc_size, tcsr_size, phy_size, dwc3_size)"""
new2 = """    flags = SM8750_REPEATER if usb.get('Repeater') else 0
    out = HEAD.pack(MAGIC, SM8750_VERSION, KINDS[SM8750], 0, base, iommu, stream, 0) + SM8750_BODY.pack(
        flags, 0, gcc, tcsr, phy, gcc_size, tcsr_size, phy_size, dwc3_size)
    spmi = usb.get('Spmi')
    if spmi:
        if not (usb.get('Repeater') and isinstance(spmi, dict)):
            raise UsbError('Spmi: given without Repeater or not a dictionary')
        regions = []
        for key, name in (('Core', 'core'), ('Chnls', 'chnls'), ('Obsrvr', 'obsrvr'), ('Cnfg', 'cnfg')):
            at, size = spmi.get(key, 0), spmi.get(key + 'Size', 0)
            if not 0x1000 <= at < 1 << 40 or at % 4:
                raise UsbError(f'Spmi > {key}: {at:#x} is not a register block address')
            least = SM8750_SPMI_MINIMUM[name]
            if not least <= size <= 0x1000000:
                raise UsbError(f'Spmi > {key}Size: {size:#x}; SM8750\\'s {name} block needs {least:#x} to {0x1000000:#x} bytes')
            regions += [at, size]
        sid, ee, channel, reg_base = spmi.get('Sid', -1), spmi.get('Ee', 0), spmi.get('Channel', 0), spmi.get('RegBase', 0)
        if not 0 <= sid <= 15 or not 0 <= ee <= 5 or not 0 <= channel <= 5:
            raise UsbError(f'Spmi > Sid, Ee, Channel: {sid}, {ee}, {channel} are not an SPMI slave (0-15), EE (0-5) and channel (0-5)')
        if not 0x100 <= reg_base <= 0xff00 or reg_base & 0xff:
            raise UsbError(f'Spmi > RegBase: {reg_base:#x} is not the 256-byte window of an SPMI peripheral')
        params = spmi.get('Params', [])
        if len(params) % 2 or len(params) > 32 or any(not isinstance(v, int) or not 0 <= v <= 0xff for v in params):
            raise UsbError('Spmi > Params: up to 16 pairs of (offset, value), each 0 to 0xff')
        flags |= SM8750_SPMI
        out += SM8750_SPMI_BODY.pack(1, len(params) // 2, *regions, sid, ee, channel, 0,
                                     bytes(params) + bytes(32 - len(params)))
    return out"""
assert old2 in s
s = s.replace(old2, new2)
p.write_text(s, encoding='utf-8')
print('patched OcUsbLib')
