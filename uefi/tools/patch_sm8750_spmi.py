from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h')
s = p.read_text(encoding='utf-8')

# 1. write helper after sm8750_read
anchor = """/* writes VALUE's SET bits and clears its CLEAR bits; reads the register back and wants those bits as written. */"""
assert anchor in s
write_helper = """static int sm8750_write(uint32_t base, uint64_t size, uint32_t offset, uint32_t value)
{
	int error = sm8750_bounds(base, size, offset, 4);

	if (error) {
		return error;
	}
	SM8750_WRITE32((uint64_t)base + offset, value);
	SM8750_BARRIER();
	return SM8750_OK;
}

"""
s = s.replace(anchor, write_helper + anchor, 1)

# 2. SPMI + repeater section before rollback helpers
marker = "static void sm8750_rcg_restore(uint32_t offset, uint32_t saved)"
assert marker in s
spmi_code = r'''/* --- SPMI: the PMIC arbiter and the eUSB2 repeater wired to the M31 PHY ------------------------------------------- */
/* Everything here follows Linux drivers/spmi/spmi-pmic-arb.c (v7: core VERSION 0x70020000, APID map at core+0x2000,
 * owner table at cnfg+4*apid, read/write channel at chnls+0x1000*apid, observer channel at obsrvr+0x20*apid, command
 * (opcode << 27) | (low address byte << 4) | byte count) and phy-qcom-eusb2-repeater.c. Only the repeater's own
 * 256-byte window is touched. When the repeater is already on and OK nothing is written. */
static int sm8750_spmi_apid(const struct sm8750_spmi *s, uint32_t ppid, uint32_t *apid)
{
	uint32_t version = 0, features = 0, count = 0, i, found = 0xffffffffu, map = 0, owner = 0;
	int error;

	error = sm8750_touch((uint32_t)s->core, s->core_size, SM8750_SPMI_CORE_VERSION,
	                     "SM8750 USB: no answer from SPMI arbiter core at", &version);
	if (error) {
		return error;
	}
	if (version < SM8750_SPMI_V7_MIN || version >= SM8750_SPMI_V7_MAX) {
		SM8750_LOG("SM8750 USB: SPMI arbiter is not the v7 this module knows, core VERSION", version);
		return SM8750_ERR_SPMI_VERSION;
	}
	error = sm8750_read((uint32_t)s->core, s->core_size, SM8750_SPMI_CORE_FEATURES, &features);
	if (error) {
		return error;
	}
	count = features & SM8750_SPMI_FEATURES_APIDS_MASK;
	if (count == 0 || count > 1024u || (uint64_t)count * 4u > s->cnfg_size ||
	    SM8750_SPMI_CORE_APID_MAP + (uint64_t)count * 4u > s->core_size) {
		SM8750_LOG("SM8750 USB: SPMI arbiter FEATURES, APID count unusable", ((uint64_t)count << 32) | features);
		return SM8750_ERR_SPMI_VERSION;
	}
	for (i = 0; i < count; i++) {
		error = sm8750_read((uint32_t)s->core, s->core_size, SM8750_SPMI_CORE_APID_MAP + 4u * i, &map);
		if (error) {
			return error;
		}
		if (((map >> SM8750_SPMI_APID_MAP_PPID_SHIFT) & SM8750_SPMI_APID_MAP_PPID_MASK) != ppid) {
			continue;
		}
		error = sm8750_read((uint32_t)s->cnfg, s->cnfg_size, 4u * i, &owner);
		if (error) {
			return error;
		}
		if ((owner & 7u) == s->ee) {
			found = i;                /* (Linux keeps the last APID of our EE for the PPID) */
		}
	}
	if (found == 0xffffffffu) {
		SM8750_LOG("SM8750 USB: no SPMI APID of this EE holds the repeater PPID, EE|PPID", ((uint64_t)s->ee << 32) | ppid);
		return SM8750_ERR_SPMI_APID;
	}
	*apid = found;
	SM8750_LOG("SM8750 USB: SPMI repeater PPID, APID", ((uint64_t)ppid << 32) | found);
	SM8750_LOG("  SPMI arbiter core VERSION, FEATURES", ((uint64_t)features << 32) | version);
	return SM8750_OK;
}

static int sm8750_spmi_wait(uint32_t base, uint64_t size, uint64_t channel, const char *what)
{
	uint32_t status = 0, waited = 0;
	int error;

	for (;;) {
		error = sm8750_read(base, size, (uint32_t)(channel + SM8750_SPMI_CHAN_STATUS), &status);
		if (error) {
			return error;
		}
		if (status & SM8750_SPMI_STATUS_DONE) {
			break;
		}
		if (waited >= 2000u) {
			SM8750_LOG(what, status);
			return SM8750_ERR_SPMI_TIMEOUT;
		}
		SM8750_WAIT_US(10);
		waited += 10;
	}
	if (status & (SM8750_SPMI_STATUS_FAILED | SM8750_SPMI_STATUS_DENIED | SM8750_SPMI_STATUS_DROPPED)) {
		SM8750_LOG(what, status);
		return SM8750_ERR_SPMI_FAIL;
	}
	return SM8750_OK;
}

static int sm8750_spmi_read_reg(const struct sm8750_spmi *s, uint32_t apid, uint8_t offset, uint8_t *value)
{
	uint64_t channel = (uint64_t)SM8750_SPMI_CHAN_OBS_STRIDE * apid;
	uint32_t low = (s->reg_base + offset) & 0xffu, data = 0;
	int error;

	if (channel + 0x20u > s->obsrvr_size) {
		return SM8750_ERR_BOUNDS;
	}
	error = sm8750_touch((uint32_t)s->obsrvr, s->obsrvr_size, (uint32_t)(channel + SM8750_SPMI_CHAN_STATUS),
	                     "SM8750 USB: no answer from the SPMI observer channel at", NULL);
	if (error) {
		return error;
	}
	error = sm8750_write((uint32_t)s->obsrvr, s->obsrvr_size, (uint32_t)(channel + SM8750_SPMI_CHAN_CMD),
	                     (SM8750_SPMI_OP_EXT_READL << 27) | (low << 4));
	if (error) {
		return error;
	}
	error = sm8750_spmi_wait((uint32_t)s->obsrvr, s->obsrvr_size, channel,
	                         "SM8750 USB: SPMI read did not finish, STATUS");
	if (error) {
		return error;
	}
	error = sm8750_read((uint32_t)s->obsrvr, s->obsrvr_size, (uint32_t)(channel + SM8750_SPMI_CHAN_RDATA0), &data);
	if (error) {
		return error;
	}
	*value = (uint8_t)(data & 0xffu);
	return SM8750_OK;
}

static int sm8750_spmi_write_reg(const struct sm8750_spmi *s, uint32_t apid, uint8_t offset, uint8_t value)
{
	uint64_t channel = (uint64_t)SM8750_SPMI_CHAN_RW_STRIDE * apid;
	uint32_t low = (s->reg_base + offset) & 0xffu;
	int error;

	if (channel + 0x20u > s->chnls_size) {
		return SM8750_ERR_BOUNDS;
	}
	error = sm8750_touch((uint32_t)s->chnls, s->chnls_size, (uint32_t)(channel + SM8750_SPMI_CHAN_STATUS),
	                     "SM8750 USB: no answer from the SPMI read/write channel at", NULL);
	if (error) {
		return error;
	}
	error = sm8750_write((uint32_t)s->chnls, s->chnls_size, (uint32_t)(channel + SM8750_SPMI_CHAN_WDATA0), value);
	if (error) {
		return error;
	}
	error = sm8750_write((uint32_t)s->chnls, s->chnls_size, (uint32_t)(channel + SM8750_SPMI_CHAN_CMD),
	                     (SM8750_SPMI_OP_EXT_WRITEL << 27) | (low << 4));
	if (error) {
		return error;
	}
	return sm8750_spmi_wait((uint32_t)s->chnls, s->chnls_size, channel, "SM8750 USB: SPMI write did not finish, STATUS");
}

static int sm8750_repeater_write(const struct sm8750_spmi *s, uint32_t apid, uint8_t offset, uint8_t value)
{
	uint8_t back = 0;
	int error = sm8750_spmi_write_reg(s, apid, offset, value);

	if (error) {
		return error;
	}
	error = sm8750_spmi_read_reg(s, apid, offset, &back);
	if (error) {
		return error;
	}
	if (back != value) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater readback failed, offset", offset);
		SM8750_LOG("  wrote, read", ((uint64_t)value << 8) | back);
		return SM8750_ERR_SPMI_READBACK;
	}
	return SM8750_OK;
}

static int sm8750_repeater_ensure(const struct sm8750_spmi *s)
{
	uint32_t ppid = ((s->sid & 0xfu) << 8) | ((s->reg_base >> 8) & 0xfu), apid = 0, i, waited;
	uint8_t status = 0, ctl = 0, back = 0;
	int error;

	error = sm8750_spmi_apid(s, ppid, &apid);
	if (error) {
		return error;
	}
	error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater does not answer, error code", (uint32_t)error);
		return error;
	}
	if ((status & SM8750_RPTR_STATUS_OK) && (ctl & SM8750_RPTR_EN)) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS",
		           ((uint64_t)ctl << 8) | status);
		return SM8750_OK;
	}
	SM8750_LOG("SM8750 USB: eUSB2 repeater is not up, initializing it; EN_CTL1|STATUS", ((uint64_t)ctl << 8) | status);
	error = sm8750_repeater_write(s, apid, SM8750_RPTR_EN_CTL1, SM8750_RPTR_EN);
	if (error) {
		return error;
	}
	for (i = 0; i < s->param_count && i < 16; i++) {
		uint8_t off = s->params[i][0];

		error = sm8750_repeater_write(s, apid, off, s->params[i][1]);
		if (error) {
			SM8750_LOG("SM8750 USB: eUSB2 repeater tune write failed, offset", off);
			return error;
		}
	}
	/* device mode: the host's 19.2 MHz workaround in the force registers is cleared (driver's set_mode) */
	error = sm8750_repeater_write(s, apid, SM8750_RPTR_FORCE_EN_5, 0);
	if (!error) {
		error = sm8750_repeater_write(s, apid, SM8750_RPTR_FORCE_VAL_5, 0);
	}
	if (error) {
		return error;
	}
	for (waited = 0; waited <= 10000u; waited += 100u) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
		if (error) {
			return error;
		}
		if (status & SM8750_RPTR_STATUS_OK) {
			break;
		}
		if (waited == 10000u) {
			SM8750_LOG("SM8750 USB: eUSB2 repeater did not report RPTR_OK, STATUS", status);
			return SM8750_ERR_REPEATER;
		}
		SM8750_WAIT_US(100);
	}
	error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &back);
	if (error) {
		return error;
	}
	if (!(back & SM8750_RPTR_EN)) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater EN_CTL1 readback is not enabled", back);
		return SM8750_ERR_SPMI_READBACK;
	}
	SM8750_LOG("SM8750 USB: eUSB2 repeater initialized and OK, EN_CTL1|STATUS", ((uint64_t)back << 8) | status);
	return SM8750_OK;
}

static int sm8750_spmi_validate(const struct sm8750_spmi *s)
{
	if (s == NULL || s->present != 1u || s->param_count > 16u || s->sid > 15u || s->ee > 5u || s->channel > 5u ||
	    s->reg_base < 0x100u || s->reg_base > 0xff00u || (s->reg_base & 0xffu) != 0 ||
	    s->core < 0x1000u || s->core > 0xffffffffULL || s->chnls < 0x1000u || s->chnls > 0xffffffffULL ||
	    s->obsrvr < 0x1000u || s->obsrvr > 0xffffffffULL || s->cnfg < 0x1000u || s->cnfg > 0xffffffffULL ||
	    (s->core & 3u) || (s->chnls & 3u) || (s->obsrvr & 3u) || (s->cnfg & 3u) ||
	    s->core_size < 0x3000u || s->core_size > 0x1000000u || s->chnls_size < 0x400000u || s->chnls_size > 0x1000000u ||
	    s->obsrvr_size < 0x8000u || s->obsrvr_size > 0x1000000u || s->cnfg_size < 0x1000u || s->cnfg_size > 0x1000000u) {
		SM8750_LOG("SM8750 USB: SPMI configuration is not SM8750's (bad region, EE or repeater window)", 0);
		return SM8750_ERR_ARG;
	}
	return SM8750_OK;
}

'''
s = s.replace(marker, spmi_code + marker, 1)

# 3. bringup signature and body
old_sig = "static int sm8750_usb_bringup(const struct sm8750_usb *cfg, uint64_t dwc3, uint64_t dwc3_size)\n{\n\tint error;\n\n\tif (sm8750.ready) {\n\t\treturn SM8750_OK;\n\t}\n\tif (!cfg || !dwc3) {\n\t\treturn SM8750_ERR_ARG;\n\t}\n"
new_sig = "static int sm8750_usb_bringup(const struct sm8750_usb *cfg, const struct sm8750_spmi *spmi, uint64_t dwc3,\n                             uint64_t dwc3_size)\n{\n\tint error;\n\n\tif (sm8750.ready) {\n\t\treturn SM8750_OK;\n\t}\n\tif (!cfg || !dwc3 || (cfg->flags & ~(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI))) {\n\t\treturn SM8750_ERR_ARG;\n\t}\n\tsm8750.has_spmi = 0;\n\tif (cfg->flags & SM8750_FLAG_SPMI) {\n\t\terror = sm8750_spmi_validate(spmi);\n\t\tif (error) {\n\t\t\treturn error;\n\t\t}\n\t\tsm8750.spmi = *spmi;\n\t\tsm8750.has_spmi = 1;\n\t}\n"
assert old_sig in s
s = s.replace(old_sig, new_sig, 1)

old_log = """	if (sm8750.flags & SM8750_FLAG_REPEATER) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater is in the phone's tree; SPMI is not driven here, it stays as the "
		           "bootloader set it", 1);
	} else {
		SM8750_LOG("SM8750 USB: no eUSB2 repeater in the phone's tree; USB 2 may not reach the connector", 0);
	}"""
new_log = """	if (sm8750.flags & SM8750_FLAG_REPEATER) {
		if (sm8750.has_spmi) {
			SM8750_LOG("SM8750 USB: eUSB2 repeater on SPMI is in the recipe; its status is read and it is enabled only if "
			           "not already up", 1);
		} else {
			SM8750_LOG("SM8750 USB: eUSB2 repeater is in the phone's tree; this recipe has no SPMI block, it stays as "
			           "the bootloader set it", 1);
		}
	} else {
		SM8750_LOG("SM8750 USB: no eUSB2 repeater in the phone's tree; USB 2 may not reach the connector", 0);
	}"""
assert old_log in s
s = s.replace(old_log, new_log, 1)

old_chain = """	if (!error)
		error = sm8750_branches_on();
	if (!error)
		error = sm8750_phy_reset();"""
new_chain = """	if (!error)
		error = sm8750_branches_on();
	if (!error && sm8750.has_spmi)
		error = sm8750_repeater_ensure(&sm8750.spmi);
	if (!error)
		error = sm8750_phy_reset();"""
assert old_chain in s
s = s.replace(old_chain, new_chain, 1)
p.write_text(s, encoding='utf-8')
print('patched Sm8750Usb.h')
