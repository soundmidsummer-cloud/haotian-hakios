from pathlib import Path

# --- OcRecoveryLib.place_of: split recovery (kernel_size 0) goes to boot beside Android ---
p = Path('E:/uefi/repo/boot/opencore/Library/OcRecoveryLib.py')
s = p.read_text(encoding='utf-8')
start = s.index('def place_of(')
end = s.index('def recovery_in(')
new_fn = '''def place_of(device: LocalDevice, props: dict[str, str], say=print) -> Place:
    """Where this phone keeps its recovery and how its bootloader starts it; a DeviceError where the UEFI cannot take its
    place. Nothing is written."""
    block = OcInstallLib.partition(device, 'recovery')
    split = ''
    if block is not None:
        name, head = Path(block).name, device.su_bytes(f'head -c 4096 {block}')
        if head[:8] != b'ANDROID!':
            raise DeviceError(f'{name} holds no Android boot image: how this phone starts its recovery is not known here')
        own = struct.unpack_from('<I', head, 8)[0]
        if own:
            return Place('recovery', block, f'the recovery has a partition of its own, {name}')
        # (no kernel in it: the bootloader starts it with boot's kernel (BOARD_EXCLUDE_KERNEL_FROM_RECOVERY_IMAGE), so a
        # UEFI put in recovery there is not run; it goes into boot beside Android where OpenPick picks it for recovery)
        split = name
    block = OcInstallLib.partition(device, 'boot')
    slot = props.get('ro.boot.slot_suffix', '')
    if block is None:
        raise DeviceError('neither a recovery nor a boot partition was found by name')
    # (a phone with one slot and no recovery by that name keeps it in a way of its maker's: boot is not touched)
    if not slot:
        raise DeviceError('this phone has one slot and no partition named recovery: where its recovery is, is not known here')
    vendor = OcInstallLib.by_name(device, ('vendor_boot' + slot, 'vendor_boot'))
    within = [(Path(part).name, kind) for part in (block, vendor) if part for kind in [recovery_in(Path(part))] if kind]
    where = ' and '.join(f'{name} ({kind})' for name, kind in within)
    # How a start is told from another. The bootloader marks those of Android, and Android's own init needs the mark:
    # androidboot.force_normal_boot=1, or skip_initramfs before Android 10. With no mark the same files are the recovery.
    tree, config = device.su('cat /proc/device-tree/chosen/bootargs 2>/dev/null || cat /proc/cmdline'), \\
        device.su('cat /proc/bootconfig 2>/dev/null')
    told = [name for name, words in (('the command line', tree), ('bootconfig', config)) if 'androidboot.' in words]
    if not told:
        raise DeviceError('the bootloader says nothing about the start (no androidboot. argument): Android and the recovery '
                          'could not be told apart')
    if not split and not where:
        raise DeviceError(f'no recovery was found in {Path(block).name}' + (f' or {Path(vendor).name}' if vendor else ''))
    if OcInstallLib.by_name(device, ('misc',)) is None:
        raise DeviceError('this phone has no misc partition')
    if split:
        return Place('boot', block, f'the recovery has a partition of its own, {split}, and is started with boot\\'s kernel; '
                     f'the UEFI goes into {Path(block).name} beside Android (OpenPick); which start it is, stands in '
                     f'{" and ".join(told)}')
    return Place('boot', block, f'the recovery is in {where}, started with {Path(block).name}\\'s kernel; which start it is, '
                 f'stands in {" and ".join(told)}')


'''
s = s[:start] + new_fn + s[end:]
p.write_text(s, encoding='utf-8')

# --- OpenCore.recovery: messages for the boot target ---
p = Path('E:/uefi/repo/boot/opencore/Platform/OpenCore/OpenCore.py')
s = p.read_text(encoding='utf-8')
old = """    if place:
        step('4. Putting it in the recovery\\'s place')"""
new = """    if place:
        step('4. Putting it in boot beside Android' if place.target == 'boot' else '4. Putting it in the recovery\\'s place')"""
assert old in s
s = s.replace(old, new, 1)
old = """        say()
        say('  The UEFI is in the recovery\\'s place. Android starts as before.')
        say('  The UEFI again: the phone off, then volume up + power.')
        say(f'  What was in {name}: {record["file"]}')
        say(f'  To have the recovery back: fastboot flash {name}, and that file')
        say(f'RESULT {image}')
        return 0"""
new = """        say()
        if place.target == 'boot':
            say('  The UEFI is in boot beside Android. Android starts as before.')
            say('  The UEFI: the phone off, then volume up + power (or a restart to recovery).')
            say(f'  What was in {name}: {record["file"]}')
            say(f'  To have boot as it was: fastboot flash {name}, and that file')
        else:
            say('  The UEFI is in the recovery\\'s place. Android starts as before.')
            say('  The UEFI again: the phone off, then volume up + power.')
            say(f'  What was in {name}: {record["file"]}')
            say(f'  To have the recovery back: fastboot flash {name}, and that file')
        say(f'RESULT {image}')
        return 0"""
assert old in s
s = s.replace(old, new, 1)
p.write_text(s, encoding='utf-8')

# --- test_recovery: split recovery now targets boot beside Android ---
p = Path('E:/uefi/repo/boot/opencore/Utilities/tests/test_recovery.py')
s = p.read_text(encoding='utf-8')
old = """        none = bootimg.android_image(b'', 4, b'', 0, '', 4096, TWRP)
        self.assertIn('boot\\'s kernel', self.found({'boot_a': self.boot(NORMAL, 4), 'recovery_a': none})[2])"""
new = """        none = bootimg.android_image(b'', 4, b'', 0, '', 4096, TWRP)
        target, block, said = self.found({'boot_a': self.boot(NORMAL, 4), 'recovery_a': none, 'misc': b''})
        self.assertEqual((target, block), ('boot', 'boot_a'))
        self.assertIn('boot\\'s kernel', said)
        self.assertIn('beside Android', said)"""
assert old in s
s = s.replace(old, new, 1)
p.write_text(s, encoding='utf-8')
print('patched place_of and messages')
