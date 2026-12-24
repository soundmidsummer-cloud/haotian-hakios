from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h')
s = p.read_text(encoding='utf-8')

# 1. error codes
old = """\tSM8750_ERR_REPEATER = 21,        /* the eUSB2 repeater did not report RPTR_OK */
};"""
new = """\tSM8750_ERR_REPEATER = 21,        /* the eUSB2 repeater did not report RPTR_OK */
\tSM8750_ERR_RPMH_CDB = 22,        /* cmd-db unreadable or a USB LDO missing from it */
\tSM8750_ERR_RPMH_TIMEOUT = 23,    /* an RPMh TCS did not complete */
\tSM8750_ERR_RPMH = 24,            /* RPMh RSC layout or a register did not answer */
};"""
assert old in s
s = s.replace(old, new, 1)

old = """\tcase SM8750_ERR_REPEATER: return "eUSB2 repeater did not report OK";
\tdefault: return "unknown";"""
new = """\tcase SM8750_ERR_REPEATER: return "eUSB2 repeater did not report OK";
\tcase SM8750_ERR_RPMH_CDB: return "RPMh cmd-db has no USB LDO";
\tcase SM8750_ERR_RPMH_TIMEOUT: return "RPMh TCS timeout";
\tcase SM8750_ERR_RPMH: return "RPMh RSC error";
\tdefault: return "unknown";"""
assert old in s
s = s.replace(old, new, 1)

# 2. constants + code before SPMI section
marker = "static int sm8750_spmi_apid(const struct sm8750_spmi *s, uint32_t ppid, uint32_t *apid)"
assert marker in s
code = r'''/* --- RPMh: the USB LDOs the M31 PHY and the eUSB2 repeater are supplied from ------------------------------------
 * haotian DTB: /soc/rsc@16500000 (qcom,rpmh-rsc), drv@2 at 0x16520000, qcom,tcs-offset 0xd00, active TCS count 3 first
 * (qcom,tcs-config = <2 3 ...>), stride 0x2a0, RSC 3.8. cmd-db in /reserved-memory/aop_cmd_db_region@81c60000 (0x20000
 * bytes). Five RPMh VRM pmic5-ldo resources: repeater vdd18/vdd3 = ldob15 (1.8 V) / ldob5 (3.104 V); M31 vdd/vdda12/
 * vdd_refgen = ldod2 (0.88 V) / ldog3 (1.2 V) / ldof1 (0.88 V) (Linux qcom-rpmh-regulator.c: voltage in mV at +0,
 * enable at +4, mode at +8; PMIC5 LDO HPM mode 7; rpmh-rsc.c TCS write commands). */
#define SM8750_CMDDb_BASE                     0x81c60000u
#define SM8750_CMDDb_SIZE                     0x00020000u
#define SM8750_CMDDb_DATA                     0x00000090u  /* header: version(4) magic(4) 8*rsc_hdr(16) csum(4) rsvd(4) */
#define SM8750_RPMH_DRV2_BASE                 0x16520000u
#define SM8750_RPMH_DRV2_SIZE                 0x00010000u
#define SM8750_RPMH_TCS_OFFSET                0x00000d00u
#define SM8750_RPMH_IRQ_ENABLE                0x00u
#define SM8750_RPMH_IRQ_STATUS                0x04u
#define SM8750_RPMH_IRQ_CLEAR                 0x08u
#define SM8750_RPMH_CONTROL_V3                0x24u
#define SM8750_RPMH_CMD_ENABLE_V3             0x2cu
#define SM8750_RPMH_CMD_MSGID_V3              0x34u
#define SM8750_RPMH_CMD_ADDR_V3               0x38u
#define SM8750_RPMH_CMD_DATA_V3               0x3cu
#define SM8750_RPMH_CMD_STRIDE_V3             0x18u
#define SM8750_RPMH_CONTROL_V2                0x14u
#define SM8750_RPMH_CMD_ENABLE_V2             0x1cu
#define SM8750_RPMH_CMD_MSGID_V2              0x30u
#define SM8750_RPMH_CMD_ADDR_V2               0x34u
#define SM8750_RPMH_CMD_DATA_V2               0x38u
#define SM8750_RPMH_CMD_STRIDE_V2             0x14u
#define SM8750_RPMH_CMD_MSGID                 0x00010108u /* 8 bytes, write, response required */
#define SM8750_RPMH_CONTROL_ENABLE            (1u << 16)
#define SM8750_RPMH_CONTROL_TRIGGER           (1u << 24)
#define SM8750_RPMH_REG_VOLTAGE               0x0u
#define SM8750_RPMH_REG_ENABLE                0x4u
#define SM8750_RPMH_REG_MODE                  0x8u
#define SM8750_RPMH_LDO_MODE_HPM              7u

struct sm8750_rpmh_ldo {
	const char *id;
	uint32_t millivolts;
};

static const struct sm8750_rpmh_ldo sm8750_usb_ldos[] = {
	{ "ldob15", 1800 },       /* repeater vdd18 */
	{ "ldob5", 3104 },        /* repeater vdd3 */
	{ "ldod2", 880 },         /* M31 vdd */
	{ "ldog3", 1200 },        /* M31 vdda12 */
	{ "ldof1", 880 },         /* M31 vdd_refgen */
};

static int sm8750_cmddb_find(const char *name, uint32_t *addr)
{
	uint32_t magic = 0, version = 0, v = 0, w = 0, i, j, off, slv, hoff, cnt, base, lo, hi, found;
	uint32_t n = 0;
	int error;

	while (name[n] && n < 8u) {
		n++;
	}
	error = sm8750_touch(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, 0x4u, "SM8750 USB: no answer from cmd-db at", &magic);
	if (error) {
		return error;
	}
	if (magic != 0x0c0330dbu) {
		SM8750_LOG("SM8750 USB: cmd-db magic is not the phone's", magic);
		return SM8750_ERR_RPMH_CDB;
	}
	error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, 0x0u, &version);
	if (!error && version != 1u) {
		SM8750_LOG("SM8750 USB: cmd-db version is not 1", version);
		return SM8750_ERR_RPMH_CDB;
	}
	if (error) {
		return error;
	}
	for (i = 0; i < 8u; i++) {
		off = 8u + i * 16u;
		error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, off, &v);
		if (error) {
			return error;
		}
		slv = v & 0xffffu;
		hoff = v >> 16;
		if (!slv) {
			break;
		}
		error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, off + 4u, &w);
		if (error) {
			return error;
		}
		cnt = w >> 16;
		base = SM8750_CMDDb_DATA + hoff;
		if (cnt == 0u || cnt > 512u || (uint64_t)base + (uint64_t)cnt * 24u > SM8750_CMDDb_SIZE) {
			continue;
		}
		for (j = 0; j < cnt; j++) {
			found = base + j * 24u;
			error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, found, &lo);
			if (!error) {
				error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, found + 4u, &hi);
			}
			if (error) {
				return error;
			}
			for (uint32_t k = 0; k < 8u; k++) {
				uint8_t c = (uint8_t)(((k < 4u ? lo : hi) >> ((k & 3u) * 8u)) & 0xffu);
				uint8_t want = k < n ? (uint8_t)name[k] : 0u;

				if (c != want) {
					break;
				}
				if (k == 7u) {
					error = sm8750_read(SM8750_CMDDb_BASE, SM8750_CMDDb_SIZE, found + 16u, addr);
					return error;
				}
			}
		}
	}
	return SM8750_ERR_RPMH_CDB;
}

static int sm8750_rpmh_read(uint32_t offset, uint32_t *value)
{
	return sm8750_read(SM8750_RPMH_DRV2_BASE, SM8750_RPMH_DRV2_SIZE, offset, value);
}

static int sm8750_rpmh_write(uint32_t offset, uint32_t value)
{
	return sm8750_write(SM8750_RPMH_DRV2_BASE, SM8750_RPMH_DRV2_SIZE, offset, value);
}

/* One active-only (AMC) RSC request on TCS 0: A few registers of one VRM resource, then the trigger; waits for the
 * DRV IRQ_STATUS bit and clears the TCS. Bounded: an RSC that does not answer times out instead of hanging. */
static int sm8750_rpmh_send(const uint32_t *addrs, const uint32_t *datas, uint32_t count)
{
	uint32_t ver = 0, ctrl_off, enable_off, msgid_off, addr_off, data_off, stride, tcs, ctrl = 0, en = 0, i, waited = 0;
	uint32_t last = 0, irq_en = 0;
	int error;

	if (count == 0u || count > 8u) {
		return SM8750_ERR_ARG;
	}
	error = sm8750_touch(SM8750_RPMH_DRV2_BASE, SM8750_RPMH_DRV2_SIZE, 0x0u, "SM8750 USB: no answer from RPMh drv at", &ver);
	if (error) {
		return error;
	}
	if (((ver >> 16) & 0xffu) >= 3u) {
		ctrl_off = SM8750_RPMH_CONTROL_V3;
		enable_off = SM8750_RPMH_CMD_ENABLE_V3;
		msgid_off = SM8750_RPMH_CMD_MSGID_V3;
		addr_off = SM8750_RPMH_CMD_ADDR_V3;
		data_off = SM8750_RPMH_CMD_DATA_V3;
		stride = SM8750_RPMH_CMD_STRIDE_V3;
	} else {
		ctrl_off = SM8750_RPMH_CONTROL_V2;
		enable_off = SM8750_RPMH_CMD_ENABLE_V2;
		msgid_off = SM8750_RPMH_CMD_MSGID_V2;
		addr_off = SM8750_RPMH_CMD_ADDR_V2;
		data_off = SM8750_RPMH_CMD_DATA_V2;
		stride = SM8750_RPMH_CMD_STRIDE_V2;
	}
	tcs = SM8750_RPMH_TCS_OFFSET;
	error = sm8750_rpmh_read(tcs + SM8750_RPMH_IRQ_ENABLE, &irq_en);
	if (!error && !(irq_en & 1u)) {
		error = sm8750_rpmh_write(tcs + SM8750_RPMH_IRQ_ENABLE, irq_en | 1u);
	}
	if (!error) {
		error = sm8750_rpmh_write(tcs + SM8750_RPMH_IRQ_CLEAR, 1u);
	}
	if (error) {
		return error;
	}
	/* The previous user (bootloader) may have left a command in flight: wait for TCS 0 to be free. */
	for (i = 0; i < 100u; i++) {
		error = sm8750_rpmh_read(tcs + enable_off, &en);
		if (error) {
			return error;
		}
		if (!en) {
			break;
		}
		SM8750_WAIT_US(100);
	}
	if (en) {
		SM8750_LOG("SM8750 USB: RPMh TCS 0 is busy, CMD_ENABLE", en);
		return SM8750_ERR_RPMH_TIMEOUT;
	}
	for (i = 0; i < count; i++) {
		uint32_t slot = tcs + msgid_off + stride * i;

		error = sm8750_rpmh_write(slot, SM8750_RPMH_CMD_MSGID);
		if (!error) {
			error = sm8750_rpmh_write(slot + (addr_off - msgid_off), addrs[i]);
		}
		if (!error) {
			error = sm8750_rpmh_write(slot + (data_off - msgid_off), datas[i]);
		}
		if (error) {
			return error;
		}
	}
	error = sm8750_rpmh_write(tcs + enable_off, (1u << count) - 1u);
	if (!error) {
		error = sm8750_rpmh_read(tcs + ctrl_off, &ctrl);
	}
	if (!error) {
		error = sm8750_rpmh_write(tcs + ctrl_off, ctrl & ~SM8750_RPMH_CONTROL_TRIGGER);
	}
	if (!error) {
		error = sm8750_rpmh_write(tcs + ctrl_off, ctrl & ~(SM8750_RPMH_CONTROL_TRIGGER | SM8750_RPMH_CONTROL_ENABLE));
	}
	if (!error) {
		error = sm8750_rpmh_write(tcs + ctrl_off, SM8750_RPMH_CONTROL_ENABLE);
	}
	if (!error) {
		error = sm8750_rpmh_write(tcs + ctrl_off, SM8750_RPMH_CONTROL_ENABLE | SM8750_RPMH_CONTROL_TRIGGER);
	}
	if (!error) {
		for (waited = 0; waited <= 100000u; waited += 10u) {
			error = sm8750_rpmh_read(tcs + SM8750_RPMH_IRQ_STATUS, &last);
			if (error) {
				break;
			}
			if (last & 1u) {
				break;
			}
			if (waited == 100000u) {
				error = SM8750_ERR_RPMH_TIMEOUT;
				break;
			}
			SM8750_WAIT_US(10);
		}
	}
	/* Always leave TCS 0 idle and its interrupt status cleared. */
	if (ctrl || error) {
		(void)sm8750_rpmh_write(tcs + ctrl_off, ctrl & ~SM8750_RPMH_CONTROL_TRIGGER);
		(void)sm8750_rpmh_write(tcs + ctrl_off, ctrl & ~(SM8750_RPMH_CONTROL_TRIGGER | SM8750_RPMH_CONTROL_ENABLE));
	}
	(void)sm8750_rpmh_write(tcs + enable_off, 0u);
	(void)sm8750_rpmh_write(tcs + SM8750_RPMH_IRQ_CLEAR, 1u);
	if (error) {
		SM8750_LOG("SM8750 USB: RPMh request failed, IRQ_STATUS / error", ((uint64_t)last << 32) | (uint32_t)error);
		return error;
	}
	return SM8750_OK;
}

static int sm8750_rpmh_usb_power(void)
{
	uint32_t i, addr = 0, addrs[3], datas[3];
	int error;

	SM8750_LOG("SM8750 USB: powering the USB LDOs over RPMh, drv", SM8750_RPMH_DRV2_BASE);
	for (i = 0; i < sizeof(sm8750_usb_ldos) / sizeof(sm8750_usb_ldos[0]); i++) {
		error = sm8750_cmddb_find(sm8750_usb_ldos[i].id, &addr);
		if (error) {
			SM8750_LOG("SM8750 USB: USB LDO missing from RPMh cmd-db, index", i);
			return error;
		}
		addrs[0] = addr + SM8750_RPMH_REG_VOLTAGE;
		datas[0] = sm8750_usb_ldos[i].millivolts;
		addrs[1] = addr + SM8750_RPMH_REG_MODE;
		datas[1] = SM8750_RPMH_LDO_MODE_HPM;
		addrs[2] = addr + SM8750_RPMH_REG_ENABLE;
		datas[2] = 1u;
		error = sm8750_rpmh_send(addrs, datas, 3u);
		if (error) {
			SM8750_LOG("SM8750 USB: RPMh LDO vote failed, resource address", addr);
			return error;
		}
		SM8750_LOG("SM8750 USB: RPMh LDO on, resource address", addr);
	}
	return SM8750_OK;
}

'''
s = s.replace(marker, code + marker, 1)

old = """\tif (!error)
\t\terror = sm8750_branches_on();
\tif (!error && sm8750.has_spmi)
\t\terror = sm8750_repeater_ensure(&sm8750.spmi);"""
new = """\tif (!error)
\t\terror = sm8750_branches_on();
\tif (!error)
\t\terror = sm8750_rpmh_usb_power();
\tif (!error && sm8750.has_spmi)
\t\terror = sm8750_repeater_ensure(&sm8750.spmi);"""
assert old in s
s = s.replace(old, new, 1)

p.write_text(s, encoding='utf-8')
print('patched', len(s))
