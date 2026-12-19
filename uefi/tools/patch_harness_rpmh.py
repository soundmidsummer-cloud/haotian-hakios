from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c')
s = p.read_text(encoding='utf-8')

# constants and state
old = """#define RPTR_BASE   0xfd00u
"""
new = """#define RPTR_BASE   0xfd00u

#define CMDDB_BASE  0x81c60000u
#define RPMH_BASE   0x16520000u
#define RPMH_TCS    0x00000d00u
#define MAX_RPMH_CMDS 64
"""
assert old in s
s = s.replace(old, new, 1)

old = """static uint8_t repeater[256];
"""
new = """static uint8_t repeater[256];
static uint8_t cmddb[0x400];
static int rpmh_stuck, cmddb_bad, rpmh_cmd_count;
static uint32_t rpmh_addr[MAX_RPMH_CMDS], rpmh_data[MAX_RPMH_CMDS];
"""
assert old in s
s = s.replace(old, new, 1)

# cmd-db builder + ldo helper before sim_reset
old = """static void sim_reset(void)
{"""
new = """static void cmddb_put32(uint32_t off, uint32_t v)
{
	memcpy(cmddb + off, &v, 4);
}

/* cmd-db as the phone has it: version 1, magic 0x0c0330db, one RSC header (slave 4, count 5) and the five USB LDOs. */
static void cmddb_init(void)
{
	static const struct { const char *id; uint32_t addr; } ldos[] = {
		{ "ldob15", 0x40c00u }, { "ldob5", 0x41300u }, { "ldod2", 0x43000u }, { "ldog3", 0x44000u },
		{ "ldof1", 0x43200u },
	};
	uint32_t i, off;

	memset(cmddb, 0, sizeof(cmddb));
	cmddb_put32(0, 1u);
	cmddb_put32(4, 0x0c0330dbu);
	cmddb_put32(8, 4u | (0x10u << 16));        /* slave 4, header offset 0x10 (entries at 0x90 + 0x10) */
	cmddb_put32(12, 5u << 16);                  /* five entries */
	for (i = 0; i < 5; i++) {
		off = 0xa0u + i * 24u;
		memcpy(cmddb + off, ldos[i].id, strlen(ldos[i].id));
		cmddb_put32(off + 16u, ldos[i].addr);
		cmddb[off + 20u] = 4u;                  /* length */
	}
}

static int ldo_voted(uint32_t base, uint32_t millivolts)
{
	int i, v = 0, m = 0, e = 0;

	for (i = 0; i < rpmh_cmd_count; i++) {
		if (rpmh_addr[i] == base + 0u && rpmh_data[i] == millivolts)
			v = 1;
		if (rpmh_addr[i] == base + 4u && rpmh_data[i] == 1u)
			e = 1;
		if (rpmh_addr[i] == base + 8u && rpmh_data[i] == 7u)
			m = 1;
	}
	return v && m && e;
}

static void sim_reset(void)
{"""
assert old in s
s = s.replace(old, new, 1)

old = """	reg_count = write_count = log_count = spmi_rw_writes = 0;
	probe_fail_addr_valid = corrupt_phy_valid = gdsc_stuck = rcg_stuck = halt_stuck = 0;
	spmi_mode = MODE_OK;"""
new = """	reg_count = write_count = log_count = spmi_rw_writes = 0;
	probe_fail_addr_valid = corrupt_phy_valid = gdsc_stuck = rcg_stuck = halt_stuck = 0;
	rpmh_stuck = cmddb_bad = rpmh_cmd_count = 0;
	memset(rpmh_addr, 0, sizeof(rpmh_addr));
	memset(rpmh_data, 0, sizeof(rpmh_data));
	cmddb_init();
	spmi_mode = MODE_OK;"""
assert old in s
s = s.replace(old, new, 1)

old = """	sim_repeater(1);
}"""
new = """	sim_repeater(1);
	/* RPMh RSC 3.8 (drv@2): version major 3, TCS 0 idle */
	put(RPMH_BASE, 0x00030000u);
	put(RPMH_BASE + RPMH_TCS + 0x2cu, 0);
	put(RPMH_BASE + RPMH_TCS + 0x04u, 0);
}"""
assert old in s
s = s.replace(old, new, 1)

# host_read32: cmd-db
old = """uint32_t sm8750_host_read32(uint64_t at)
{
	uint32_t v;

	if (at >= SPMI_CORE && at < SPMI_CORE + 0x3000u)
		return spmi_map_read(at);"""
new = """uint32_t sm8750_host_read32(uint64_t at)
{
	uint32_t v;

	if (at >= CMDDB_BASE && at < CMDDB_BASE + sizeof(cmddb)) {
		uint32_t off = (uint32_t)(at - CMDDB_BASE);

		if (cmddb_bad && off == 4u)
			return 0;
		memcpy(&v, cmddb + off, 4);
		return v;
	}
	if (at >= SPMI_CORE && at < SPMI_CORE + 0x3000u)
		return spmi_map_read(at);"""
assert old in s
s = s.replace(old, new, 1)

# host_write32: RPMh before generic put
old = """	if (at == SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_WDATA0) {
		spmi_rw_writes++;
		put(at, v);
		return;
	}
	put(at, v);
}"""
new = """	if (at == SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_WDATA0) {
		spmi_rw_writes++;
		put(at, v);
		return;
	}
	if (at >= RPMH_BASE && at < RPMH_BASE + 0x10000u) {
		uint32_t off = (uint32_t)(at - RPMH_BASE);

		if (off == RPMH_TCS + 0x24u && (v & 0x01010000u) == 0x01010000u) {
			uint32_t en = raw(RPMH_BASE + RPMH_TCS + 0x2cu), i;

			put(at, v);
			for (i = 0; i < 8u; i++) {
				uint32_t slot = RPMH_BASE + RPMH_TCS + 0x34u + 0x18u * i;

				if (!(en & (1u << i)))
					continue;
				if (raw(slot) == 0x00010108u && rpmh_cmd_count < MAX_RPMH_CMDS) {
					rpmh_addr[rpmh_cmd_count] = raw(slot + 4u);
					rpmh_data[rpmh_cmd_count] = raw(slot + 8u);
					rpmh_cmd_count++;
				}
			}
			put(RPMH_BASE + RPMH_TCS + 0x2cu, 0);
			if (!rpmh_stuck)
				put(RPMH_BASE + RPMH_TCS + 0x04u, 1);
			return;
		}
		if (off == RPMH_TCS + 0x08u) {
			put(at, v);
			put(RPMH_BASE + RPMH_TCS + 0x04u, 0);
			return;
		}
		put(at, v);
		return;
	}
	put(at, v);
}"""
assert old in s
s = s.replace(old, new, 1)

# success assertions
old = """	check(logged("PHY, clocks and wrapper up"), "success: log says the port may start");
"""
new = """	check(logged("PHY, clocks and wrapper up"), "success: log says the port may start");
	check(logged("powering the USB LDOs over RPMh, drv"), "success: log names the RPMh drv");
	check(rpmh_cmd_count == 15, "success: five RPMh LDO votes (voltage, mode, enable) were sent");
	check(ldo_voted(0x40c00u, 1800u), "success: repeater vdd18 ldob15 1.8 V, HPM, enabled");
	check(ldo_voted(0x41300u, 3104u), "success: repeater vdd3 ldob5 3.104 V, HPM, enabled");
	check(ldo_voted(0x43000u, 880u), "success: M31 vdd ldod2 0.88 V, HPM, enabled");
	check(ldo_voted(0x44000u, 1200u), "success: M31 vdda12 ldog3 1.2 V, HPM, enabled");
	check(ldo_voted(0x43200u, 880u), "success: M31 refgen ldof1 0.88 V, HPM, enabled");
	check(logged("RPMh LDO on, resource address"), "success: log says each LDO is on");
"""
assert old in s
s = s.replace(old, new, 1)

# new test
old = """int main(void)
{"""
new = """static void test_rpmh_failure(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI);
	struct sm8750_spmi spmi = spmi_params();
	int error;

	sim_reset();
	cmddb_bad = 1;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_RPMH_CDB, "rpmh: bad cmd-db magic is reported");
	check(logged("cmd-db magic is not the phone's"), "rpmh: cmd-db magic failure logged");
	check((raw(TCSR + 0x2000u) & 1u) == 0u && (raw(GCC + 0x12000u) & 1u) == 0u, "rpmh: cmd-db failure rolled back");
	check((raw(PHY + 0x54u) & 0x77u) != 0x63u, "rpmh: M31 was not initialized without LDOs");
	cmddb_bad = 0;

	sim_reset();
	rpmh_stuck = 1;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_RPMH_TIMEOUT, "rpmh: a TCS that never completes times out");
	check(logged("RPMh request failed"), "rpmh: timeout logged");
	check((raw(RPMH_BASE + RPMH_TCS + 0x2cu) & 0x7u) == 0u, "rpmh: TCS left idle after timeout");
	check((raw(TCSR + 0x2000u) & 1u) == 0u && (raw(GCC + 0x39018u) & 1u) == 0u, "rpmh: timeout rolled clocks back");
	rpmh_stuck = 0;
}

int main(void)
{"""
assert old in s
s = s.replace(old, new, 1)

old = """	test_bad_arguments();
	if (failures) {"""
new = """	test_bad_arguments();
	test_rpmh_failure();
	if (failures) {"""
assert old in s
s = s.replace(old, new, 1)

p.write_text(s, encoding='utf-8')
print('patched harness')
