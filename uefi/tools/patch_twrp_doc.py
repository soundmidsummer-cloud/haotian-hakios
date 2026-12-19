from pathlib import Path
p = Path('E:/uefi/repo/boot/opencore/Docs/TWRP.md')
s = p.read_text(encoding='utf-8')
old = """| one slot, or two with a recovery partition | `recovery`, with a kernel or (header 3 and 4) started with `boot`'s | `recovery`: the UEFI instead of the recovery |
| two slots, Android 9 to 12 as a rule | in `boot`'s RAM disk | `boot`: the UEFI beside Android |"""
new = """| one slot, or two with a recovery partition that has a kernel | `recovery` | `recovery`: the UEFI instead of the recovery |
| two slots, recovery partition without a kernel (header 3/4, started with `boot`'s; GKI) | `recovery` (its RAM disk) with `boot`'s kernel | `boot`: the UEFI beside Android (a UEFI put in recovery there is never run) |
| two slots, Android 9 to 12 as a rule | in `boot`'s RAM disk | `boot`: the UEFI beside Android |"""
assert old in s
s = s.replace(old, new, 1)
old = """([OpenPick](../Platform/OpenPick/OpenPick.S)) looks at what the bootloader says about the start: an ordinary start is marked
(`androidboot.force_normal_boot=1`, or `skip_initramfs` before Android 10; in the command line or in bootconfig), and goes to
Android. One without the mark is the recovery's, and goes to the UEFI. Anything unclear goes to Android."""
new = """([OpenPick](../Platform/OpenPick/OpenPick.S)) looks at what the bootloader says about the start: an ordinary start is marked
(`androidboot.force_normal_boot=1`, or `skip_initramfs` before Android 10; in the command line or in bootconfig; or
`bootmonitor.bootmode=normal` as on a Xiaomi 15 Pro, with `bootmonitor.bootmode=recovery` for its recovery start), and goes
to Android. One without the mark is the recovery's, and goes to the UEFI. Anything unclear goes to Android."""
new2 = """([OpenPick](../Platform/OpenPick/OpenPick.S)) looks at what the bootloader says about the start: an ordinary start is marked
(`androidboot.force_normal_boot=1`, or `skip_initramfs` before Android 10; in the command line or in bootconfig; or
`bootmonitor.bootmode=normal` as on a Xiaomi 15 Pro, with `bootmonitor.bootmode=recovery` for its recovery start), and goes
to Android. One without the mark is the recovery's, and goes to the UEFI. Anything unclear goes to Android."""
assert old in s
s = s.replace(old, new2, 1)
p.write_text(s, encoding='utf-8')
print('ok')
