from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Library/OcUsbLib.py')
s = p.read_text(encoding='utf-8')
a = "SM8750_SPMI_BODY = struct.Struct('<II8Q4I32s')  # present, pairs, 4 x (base,size), sid, ee, channel, 0, 16 x (offset,value)"
b = "SM8750_SPMI_BODY = struct.Struct('<II8Q6I32s')  # present, pairs, 4 x (base,size), sid, ee, channel, reg_base, 0, 0, 16 x (offset,value)"
assert a in s
s = s.replace(a, b)
a = "        out += SM8750_SPMI_BODY.pack(1, len(params) // 2, *regions, sid, ee, channel, 0,\n                                     bytes(params) + bytes(32 - len(params)))"
b = "        out += SM8750_SPMI_BODY.pack(1, len(params) // 2, *regions, sid, ee, channel, reg_base, 0, 0,\n                                     bytes(params) + bytes(32 - len(params)))"
assert a in s
s = s.replace(a, b)
p.write_text(s, encoding='utf-8')

p = Path('E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h')
s = p.read_text(encoding='utf-8')
a = """	uint32_t sid;                    /* the PMIC's SPMI slave id (USID) */
	uint32_t ee;                     /* execution environment that owns the repeater's APID (qcom,ee) */
	uint32_t channel;                /* qcom,channel */
	uint32_t reserved;
	uint8_t params[16][2];           /* (register offset, value) */"""
b = """	uint32_t sid;                    /* the PMIC's SPMI slave id (USID) */
	uint32_t ee;                     /* execution environment that owns the repeater's APID (qcom,ee) */
	uint32_t channel;                /* qcom,channel */
	uint32_t reg_base;               /* the repeater's 256-byte window (its reg, 0xfd00) */
	uint32_t reserved0, reserved1;
	uint8_t params[16][2];           /* (register offset, value) */"""
assert a in s
s = s.replace(a, b)
s = s.replace("/* The SPMI PMIC arbiter (v7, as SM8750 has it) and the eUSB2 repeater wired to the M31 PHY: 120 bytes after",
              "/* The SPMI PMIC arbiter (v7, as SM8750 has it) and the eUSB2 repeater wired to the M31 PHY: 128 bytes after")
p.write_text(s, encoding='utf-8')
print('ok')
