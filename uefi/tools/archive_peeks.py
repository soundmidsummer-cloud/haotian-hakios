import subprocess

lines = ['# live device register peeks (old build, 2026-12-19 08:52-09:07, adb UEFI000001)']
items = [
    ('0xc400000', '4', 'SPMI arbiter core: VERSION 0x70020000 (v7), FEATURES 0x80060380 (896 APIDs)'),
    ('0xc440000', '8', 'SPMI observer channel base'),
    ('0xc445160', '8', 'SPMI observer channel APID 651 (offset 0x20*651)'),
    ('0xc78b000', '8', 'SPMI read/write channel APID 651 (offset 0x1000*651)'),
    ('0xc42d000', '4', 'SPMI cnfg (owner table at cnfg+4*apid)'),
    ('0x88e3054', '2', 'M31 COMMON0 = 0x6b6b6b6b (byte replicated; &0x77 = 0x63), CFG1'),
    ('0x88e3064', '1', 'M31 HS_PHY_CTRL2 = 0x07070707 (SUSPEND_N set, SUSPEND_N_SEL clear)'),
    ('0x139004', '2', 'USB30 GDSCR 0xfa22f800 (SW_COLLAPSE=0, RETAIN_FF=1, wait 0x22f000), CFG_GDSCR 0x04070000 (POWER_UP bit16)'),
    ('0x139030', '2', 'USB30 master RCG CMD=0, CFG=0x105 (200 MHz)'),
    ('0x112000', '1', 'GCC QUSB2PHY_PRIM_BCR bit0=0 (reset released)'),
    ('0xf206008', '1', 'TCSRCC USB2 reference clock gate = 1'),
    ('0xa6f8808', '1', 'DWC3 QSCRATCH GENERAL_CFG = 0x0000000d (UTMI_CLK_SEL bit0, PHYSTATUS_SW bit3, UTMI_CLK_DIS bit8 clear)'),
    ('0xa6f8830', '1', 'DWC3 QSCRATCH SS_PHY_CTRL = 0x01000000 (LANE0_PWR_PRESENT)'),
    ('0xa6f8810', '1', 'DWC3 QSCRATCH HS_PHY_CTRL = 0x10100000 (OTG_VBUS_VALID bit20, SW_SESSVLD_SEL bit28)'),
]
for addr, cnt, note in items:
    out = subprocess.check_output(['adb', '-s', 'UEFI000001', 'shell', 'peek', addr, cnt], text=True,
                                  errors='replace', timeout=30).strip()
    lines.append(f'$ adb shell peek {addr} {cnt}    # {note}\n{out}')
lines.append('# APID map scan (peek 0xc402000 0x400): PPID 0x7fd appears at APID 579 (raw 0x0007fd00, irq_owner 0) and '
             'APID 651 (raw 0x0107fd00, irq_owner 1);')
lines.append('# owner table: apid 579 -> cnfg+4*579 (0xc42d90c) = 0x3 (EE 3); apid 651 -> cnfg+4*651 (0xc42da2c) = 0x0 '
             '(EE 0, APSS) -> chosen.')
with open('E:/uefi/logs/device_peek_spmi.txt', 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines) + '\n')
print('saved', len(lines))
