from pathlib import Path

root = Path('E:/uefi/repo/boot/opencore')

# --- schema ---
p = root / 'Library/OcConfigurationLib.py'
s = p.read_text(encoding='utf-8')
old = """                      'GccSize?': (int, 0), 'TcsrSize?': (int, 0), 'PhySize?': (int, 0), 'Dwc3Size?': (int, 0),
                      'Repeater?': (bool, False)}},"""
new = """                      'GccSize?': (int, 0), 'TcsrSize?': (int, 0), 'PhySize?': (int, 0), 'Dwc3Size?': (int, 0),
                      'Repeater?': (bool, False),
                      # (SM8750: the SPMI PMIC arbiter and the eUSB2 repeater wired to the PHY)
                      'Spmi?': {'Core': (int, 0), 'CoreSize': (int, 0), 'Chnls': (int, 0), 'ChnlsSize': (int, 0),
                                'Obsrvr': (int, 0), 'ObsrvrSize': (int, 0), 'Cnfg': (int, 0), 'CnfgSize': (int, 0),
                                'Sid': (int, 0), 'Ee': (int, 0), 'Channel': (int, 0), 'RegBase': (int, 0),
                                'Params': [(int, 0)]}}},"""
assert old in s
s = s.replace(old, new)
p.write_text(s, encoding='utf-8')

# --- usb_of ---
p = root / 'Platform/OpenCore/OpenCoreBuild.py'
s = p.read_text(encoding='utf-8')
old = """    if usb['controller'] == OcUsbLib.SM8750:
        out.update({'Gcc': usb['gcc'], 'Tcsr': usb['tcsr'], 'Phy': usb['phy'], 'GccSize': usb['gcc_size'],
                    'TcsrSize': usb['tcsr_size'], 'PhySize': usb['phy_size'], 'Dwc3Size': usb['dwc3_size'],
                    'Repeater': bool(usb.get('repeater'))})
    return {'Usb': out}"""
new = """    if usb['controller'] == OcUsbLib.SM8750:
        out.update({'Gcc': usb['gcc'], 'Tcsr': usb['tcsr'], 'Phy': usb['phy'], 'GccSize': usb['gcc_size'],
                    'TcsrSize': usb['tcsr_size'], 'PhySize': usb['phy_size'], 'Dwc3Size': usb['dwc3_size'],
                    'Repeater': bool(usb.get('repeater'))})
        spmi = usb.get('spmi')
        if spmi:
            out['Spmi'] = {'Core': spmi['core'], 'CoreSize': spmi['core_size'], 'Chnls': spmi['chnls'],
                           'ChnlsSize': spmi['chnls_size'], 'Obsrvr': spmi['obsrvr'], 'ObsrvrSize': spmi['obsrvr_size'],
                           'Cnfg': spmi['cnfg'], 'CnfgSize': spmi['cnfg_size'], 'Sid': spmi['sid'], 'Ee': spmi['ee'],
                           'Channel': spmi['channel'], 'RegBase': spmi['reg_base'], 'Params': list(spmi['params'])}
    return {'Usb': out}"""
assert old in s
s = s.replace(old, new)
p.write_text(s, encoding='utf-8')

# --- usb_lines ---
p = root / 'Platform/OpenCore/OpenCore.py'
s = p.read_text(encoding='utf-8')
old = """    if usb['controller'] == OcUsbLib.SM8750:
        return [f'USB: {usb["controller"]} at {usb["base"]:#x}' + (f', {usb["state"]} now' if usb.get('state') else '') +
                ' (OpenDuet\\'s SM8750 module)',
                f'  M31 eUSB2 PHY {usb["phy"]:#x}, GCC {usb["gcc"]:#x}, TCSRCC {usb["tcsr"]:#x}: clocks, resets and PHY are '
                'brought up and read back by OpenDuet',
                *(['  its eUSB2 repeater is in the phone\\'s tree (SPMI): not driven by OpenDuet, left as the bootloader set it']
                  if usb.get('repeater') else ['  no eUSB2 repeater is wired in the tree: USB 2 may not reach the connector'])]"""
new = """    if usb['controller'] == OcUsbLib.SM8750:
        spmi = usb.get('spmi')
        if spmi:
            repeater = (f'  eUSB2 repeater on SPMI slave {spmi["sid"]} at {spmi["reg_base"]:#x} (arbiter core {spmi["core"]:#x}, '
                        f'EE {spmi["ee"]}): OpenDuet reads its status and enables it only when it is not already up')
        elif usb.get('repeater'):
            repeater = ('  its eUSB2 repeater is in the phone\\'s tree, but no SM8750 SPMI arbiter the module knows: left as the '
                        'bootloader set it')
        else:
            repeater = '  no eUSB2 repeater is wired in the tree: USB 2 may not reach the connector'
        return [f'USB: {usb["controller"]} at {usb["base"]:#x}' + (f', {usb["state"]} now' if usb.get('state') else '') +
                ' (OpenDuet\\'s SM8750 module)',
                f'  M31 eUSB2 PHY {usb["phy"]:#x}, GCC {usb["gcc"]:#x}, TCSRCC {usb["tcsr"]:#x}: clocks, resets and PHY are '
                'brought up and read back by OpenDuet', repeater]"""
assert old in s
s = s.replace(old, new)
p.write_text(s, encoding='utf-8')
print('patched config/build/lines')
