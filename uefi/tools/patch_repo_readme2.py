from pathlib import Path
p = Path('E:/uefi/repo/README.md')
s = p.read_text(encoding='utf-8')
old = """Its five USB PMIC LDOs are voted up over RPMh (cmd-db -> `drv@2` TCS) before the PHY and the repeater. On a Xiaomi 15 Pro
the SPMI read path and the RPMh LDO votes are confirmed (the repeater is found already up and nothing is written); the
enable-and-tune branch is host-tested only. `-install` into `recovery` does not fit this phone's split GKI recovery; a
`boot_a` dual boot (OpenPick reads `bootmonitor.bootmode=normal|recovery`) was used instead and is confirmed on the phone
for both Android normal boot and VolUp+Power recovery into the UEFI. USB 3, RPMh CX/interconnect votes, Type-C role
switching and the failure rollback on a phone are not verified."""
new = """Its five USB PMIC LDOs are voted up over RPMh (cmd-db -> `drv@2` TCS) before the PHY and the repeater. On a Xiaomi 15 Pro
the SPMI read path and the RPMh LDO votes are confirmed (the repeater is found already up and nothing is written); the
enable-and-tune branch is host-tested only. Its `recovery` has no kernel of its own (GKI: started with `boot`'s kernel), so
the install ZIP puts the UEFI into `boot` beside Android (OpenPick reads `bootmonitor.bootmode=normal|recovery`) rather
than into recovery; that is confirmed on the phone for both Android normal boot and VolUp+Power recovery into the UEFI.
USB 3, RPMh CX/interconnect votes, Type-C role switching and the failure rollback on a phone are not verified."""
assert old in s
s = s.replace(old, new, 1)
p.write_text(s, encoding='utf-8')
print('ok')
