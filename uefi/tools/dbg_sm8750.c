/* Host test for Platform/OpenDuet/Sm8750Usb.h: a simulated SM8750 register space (the addresses of Xiaomi 15 Pro's
 * haotian DTB, and its SPMI PMIC arbiter v7 + PMIH010x eUSB2 repeater) drives the module through bring-up, repeater
 * status/initialisation, a PHY read-back failure, timeouts, missing blocks, retry and shutdown.
 *
 *   cc -std=c11 -Wall -Wextra -I../../.. test_sm8750_usb.c -o test_sm8750_usb && ./test_sm8750_usb
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define SM8750_USB_HOST_TEST
#include "E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h"

#define GCC     0x00100000u
#define TCSR    0x0f204008u
#define PHY     0x088e3000u
#define DWC3    0x0a600000u
#define GCC_SZ  0x1f4200u
#define TCSR_SZ 0x3004u
#define PHY_SZ  0x29cu
#define DWC3_SZ 0x100000u

#define SPMI_CORE   0x0c400000u
#define SPMI_CHNLS  0x0c500000u
#define SPMI_OBSRVR 0x0c440000u
#define SPMI_CNFG   0x0c42d000u
#define SPMI_APID   651u
#define SPMI_APID_RW_BASE   (SPMI_CHNLS + 0x1000u * SPMI_APID)
#define SPMI_APID_OBS_BASE  (SPMI_OBSRVR + 0x20u * SPMI_APID)
#define RPTR_BASE   0xfd00u

enum { MODE_OK = 0, MODE_NO_APID = 1, MODE_TIMEOUT = 2, MODE_FAIL = 3, MODE_NEVER_OK = 4, MODE_READBACK_BAD = 5 };

#define A_GDSCR (GCC + 0x39004u)
#define A_CFG   (GCC + 0x39008u)
#define A_MCMD  (GCC + 0x39030u)
#define A_UCMD  (GCC + 0x39048u)

#define MAX_REG 512
#define MAX_LOG 256
#define LOG_LEN 220

static struct { uint64_t addr; uint32_t val; } regs[MAX_REG];
static int reg_count;
static int write_count, log_count, failures, spmi_rw_writes;
static char logs[MAX_LOG][LOG_LEN];
static int probe_fail_addr_valid;
static uint64_t probe_fail_addr;
static int corrupt_phy_valid;
static uint32_t corrupt_phy_offset, corrupt_phy_xor;
static int gdsc_stuck, rcg_stuck, halt_stuck;
static int spmi_mode;
static uint8_t repeater[256];

static void check(int ok, const char *what)
{
	if (!ok) {
		failures++;
		printf("FAIL: %s\n", what);
	}
}

static uint32_t raw(uint64_t addr)
{
	int i;

	for (i = 0; i < reg_count; i++)
		if (regs[i].addr == addr)
			return regs[i].val;
	return 0;
}

static void put(uint64_t addr, uint32_t val)
{
	int i;

	for (i = 0; i < reg_count; i++) {
		if (regs[i].addr == addr) {
			regs[i].val = val;
			return;
		}
	}
	if (reg_count < MAX_REG) {
		regs[reg_count].addr = addr;
		regs[reg_count].val = val;
		reg_count++;
	} else {
		printf("FAIL: simulated register space full\n");
		failures++;
	}
}

static int is_branch(uint64_t addr)
{
	return addr == GCC + 0x3908c || addr == GCC + 0x39090 || addr == GCC + 0x39018 || addr == GCC + 0x39028 || addr == GCC + 0x3902c;
}

static void sim_repeater(int up)
{
	memset(repeater, 0, sizeof(repeater));
	if (up) {
		repeater[SM8750_RPTR_EN_CTL1] = SM8750_RPTR_EN;
		repeater[SM8750_RPTR_STATUS] = SM8750_RPTR_STATUS_OK;
	}
}

static void sim_reset(void)
{
	static const uint64_t branches[] = { GCC + 0x3908c, GCC + 0x39090, GCC + 0x39018, GCC + 0x39028, GCC + 0x3902c };
	unsigned i;

	reg_count = write_count = log_count = spmi_rw_writes = 0;
	probe_fail_addr_valid = corrupt_phy_valid = gdsc_stuck = rcg_stuck = halt_stuck = 0;
	spmi_mode = MODE_OK;
	/* the state just before bring-up on a phone: GDSC off (collapsed), RCGs at other settings, gates halted */
	put(A_GDSCR, 1u);
	put(A_CFG, 0x8000u);
	put(GCC + 0x39000u, 0);
	put(GCC + 0x12000u, 0);
	put(A_MCMD, 0);
	put(A_MCMD + 4, 0x600u);
	put(A_UCMD, 0);
	put(A_UCMD + 4, 0x000u);
	for (i = 0; i < 5; i++)
		put(branches[i], 1u << 31);
	put(TCSR + 0x2000u, 0);
	put(PHY + 0x50u, 0);
	put(PHY + 0x54u, 0);
	/* SPMI arbiter v7 as the phone reports it: core VERSION 0x70020000, FEATURES 0x80060380 (896 APIDs) */
	put(SPMI_CORE, 0x70020000u);
	put(SPMI_CORE + 4u, 0x80060380u);
	put(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_STATUS, SM8750_SPMI_STATUS_DONE);
	put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_STATUS, SM8750_SPMI_STATUS_DONE);
	sim_repeater(1);
}

/* --- the module's host hooks ----------------------------------------------------------------------------------- */
int sm8750_host_probe(uint64_t at, uint32_t *value)
{
	if (probe_fail_addr_valid && at == probe_fail_addr)
		return 0;
	*value = raw(at);
	return 1;
}

static uint32_t spmi_map_read(uint64_t at)
{
	if (at >= SPMI_CORE + SM8750_SPMI_CORE_APID_MAP && at < SPMI_CORE + SM8750_SPMI_CORE_APID_MAP + 4u * 1024u) {
		uint32_t i = (uint32_t)((at - (SPMI_CORE + SM8750_SPMI_CORE_APID_MAP)) / 4u);

		if (spmi_mode == MODE_NO_APID)
			return 0;
		if (i == 579u)
			return 0x0007fd00u;            /* PPID 0x7fd, IRQ owner clear, owned by EE 3 */
		if (i == SPMI_APID)
			return 0x0107fd00u;            /* PPID 0x7fd, IRQ owner, owned by EE 0 */
		return 0;
	}
	if (at >= SPMI_CNFG && at < SPMI_CNFG + 4u * 1024u) {
		uint32_t i = (uint32_t)((at - SPMI_CNFG) / 4u);

		if (i == 579u)
			return 3u;                     /* EE 3 owns that APID */
		if (i == SPMI_APID)
			return 0u;                     /* EE 0 (APSS) owns the repeater's */
		return 7u;
	}
	return raw(at);
}

static uint32_t repeater_read(uint32_t low)
{
	uint32_t v;

	if (low == SM8750_RPTR_STATUS) {
		if (!(repeater[SM8750_RPTR_EN_CTL1] & SM8750_RPTR_EN) || spmi_mode == MODE_NEVER_OK)
			return 0;
		return SM8750_RPTR_STATUS_OK;
	}
	v = repeater[low];
	if (spmi_mode == MODE_READBACK_BAD && low == 0x52u)
		v ^= 0x40u;
	return v;
}

uint32_t sm8750_host_read32(uint64_t at)
{
	uint32_t v;

	if (at >= SPMI_CORE && at < SPMI_CORE + 0x3000u)
		return spmi_map_read(at);
	v = raw(at);
	if (corrupt_phy_valid && at >= PHY && at < (uint64_t)PHY + PHY_SZ && (uint32_t)(at - PHY) == corrupt_phy_offset)
		v ^= corrupt_phy_xor;
	return v;
}

void sm8750_host_write32(uint64_t at, uint32_t v)
{
	write_count++;
	if (at == A_GDSCR) {
		put(at, v);
		if (v & 1u) {
			if (!gdsc_stuck)
				put(A_CFG, (raw(A_CFG) & ~0x10000u) | 0x8000u);
		} else if (!gdsc_stuck) {
			put(A_CFG, (raw(A_CFG) & ~0x8000u) | 0x10000u);
		}
		return;
	}
	if (at == A_MCMD || at == A_UCMD) {
		if ((v & 1u) && !rcg_stuck)
			v &= ~1u;
		put(at, v);
		return;
	}
	if (is_branch(at)) {
		if (v & 1u) {
			if (!halt_stuck)
				v &= ~(1u << 31);
		} else {
			v |= 1u << 31;
		}
		put(at, v);
		return;
	}
	if (at == SPMI_APID_OBS_BASE) {             /* observer channel command: EXT_READL */
		uint32_t op = v >> 27, low = (v >> 4) & 0xffu;

		if (op != SM8750_SPMI_OP_EXT_READL) {
			put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_STATUS, 0x2u);
			return;
		}
		if (spmi_mode == MODE_TIMEOUT) {
			put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_STATUS, 0);
			return;
		}
		if (spmi_mode == MODE_FAIL) {
			put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_STATUS, 0x2u);
			return;
		}
		put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_RDATA0, repeater_read(low));
		put(SPMI_APID_OBS_BASE + SM8750_SPMI_CHAN_STATUS, SM8750_SPMI_STATUS_DONE);
		return;
	}
	if (at == SPMI_APID_RW_BASE) {              /* read/write channel command: EXT_WRITEL */
		uint32_t op = v >> 27, low = (v >> 4) & 0xffu, data = raw(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_WDATA0) & 0xffu;

		spmi_rw_writes++;
		if (op != SM8750_SPMI_OP_EXT_WRITEL) {
			put(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_STATUS, 0x2u);
			return;
		}
		if (spmi_mode == MODE_TIMEOUT) {
			put(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_STATUS, 0);
			return;
		}
		if (spmi_mode == MODE_FAIL) {
			put(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_STATUS, 0x2u);
			return;
		}
		if (low != SM8750_RPTR_STATUS)
			repeater[low] = (uint8_t)data;
		else if (spmi_mode != MODE_NEVER_OK)
			repeater[SM8750_RPTR_STATUS] = (uint8_t)data;
		put(SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_STATUS, SM8750_SPMI_STATUS_DONE);
		return;
	}
	if (at == SPMI_APID_RW_BASE + SM8750_SPMI_CHAN_WDATA0) {
		spmi_rw_writes++;
		put(at, v);
		return;
	}
	put(at, v);
}

void sm8750_host_wait_us(uint32_t us)
{
	(void)us;
}

void sm8750_host_log(const char *what, uint64_t value)
{
	if (log_count < MAX_LOG) {
		snprintf(logs[log_count], LOG_LEN, "%s | %llu 0x%llx", what, (unsigned long long)value, (unsigned long long)value);
		log_count++;
	}
}

static int logged(const char *part)
{
	int i;

	for (i = 0; i < log_count; i++)
		if (strstr(logs[i], part))
			return 1;
	return 0;
}

static int dbg_dump;
static struct sm8750_usb sm8750_params(uint32_t flags)
{
	struct sm8750_usb cfg;

	memset(&cfg, 0, sizeof(cfg));
	cfg.flags = flags;
	cfg.gcc = GCC;
	cfg.tcsr = TCSR;
	cfg.phy = PHY;
	cfg.gcc_size = GCC_SZ;
	cfg.tcsr_size = TCSR_SZ;
	cfg.phy_size = PHY_SZ;
	cfg.dwc3_size = DWC3_SZ;
	return cfg;
}

static struct sm8750_spmi spmi_params(void)
{
	static const uint8_t tune[12][2] = {
		{ 0x50, 0x00 }, { 0x51, 0x0e }, { 0x52, 0x01 }, { 0x53, 0x07 }, { 0x54, 0x03 }, { 0x55, 0x03 },
		{ 0x56, 0x00 }, { 0x57, 0x06 }, { 0x58, 0x02 }, { 0x59, 0x03 }, { 0x5a, 0x01 }, { 0x5b, 0x02 },
	};
	struct sm8750_spmi s;

	memset(&s, 0, sizeof(s));
	s.present = 1;
	s.param_count = 12;
	s.core = SPMI_CORE;
	s.core_size = 0x3000;
	s.chnls = SPMI_CHNLS;
	s.chnls_size = 0x400000;
	s.obsrvr = SPMI_OBSRVR;
	s.obsrvr_size = 0x80000;
	s.cnfg = SPMI_CNFG;
	s.cnfg_size = 0x4000;
	s.sid = 7;
	s.ee = 0;
	s.channel = 0;
	s.reg_base = RPTR_BASE;
	memcpy(s.params, tune, sizeof(tune));
	return s;
}

static int bringup_with_spmi(struct sm8750_usb *cfg, struct sm8750_spmi *spmi)
{
	return sm8750_usb_bringup(cfg, spmi, DWC3, DWC3_SZ);
}

/* --- the scenarios --------------------------------------------------------------------------------------------- */
static void test_success_and_repeat(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI);
	struct sm8750_spmi spmi = spmi_params();
	int error, before;

	sim_reset();
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "success: bring-up returns SM8750_OK");
	if (error)
		printf("  error %d (%s)\n", error, sm8750_usb_error_name(error));
	check((raw(TCSR + 0x2000u) & 1u) == 1u, "success: TCSR_USB2_CLKREF_EN set");
	check((raw(A_GDSCR) & 1u) == 0u, "success: GDSC SW_COLLAPSE cleared (on)");
	check((raw(A_GDSCR) & (1u << 11)) != 0u, "success: GDSC RETAIN_FF set");
	check((raw(A_GDSCR) & SM8750_GDSC_WAIT_MASK) == SM8750_GDSC_WAIT_VALUE, "success: GDSC wait fields written");
	check((raw(A_CFG) & SM8750_GDSC_CFG_POWER_UP) != 0u, "success: GDSC reports power up");
	check((raw(GCC + 0x39000u) & 1u) == 0u, "success: USB30 core reset released");
	check((raw(GCC + 0x12000u) & 1u) == 0u, "success: M31 PHY reset released");
	check((raw(A_MCMD + 4) & SM8750_RCG_CFG_MASK) == SM8750_RCG_MASTER_CFG, "success: master RCG at 200 MHz");
	check((raw(A_UCMD + 4) & SM8750_RCG_CFG_MASK) == SM8750_RCG_UTMI_CFG, "success: UTMI RCG at 19.2 MHz");
	check((raw(A_MCMD) & 1u) == 0u && (raw(A_UCMD) & 1u) == 0u, "success: RCG updates completed");
	check((raw(GCC + 0x3908c) & 1u) && (raw(GCC + 0x39090) & 1u) && (raw(GCC + 0x39018) & 1u) && (raw(GCC + 0x39028) & 1u) &&
	      (raw(GCC + 0x3902c) & 1u), "success: all five GCC USB branches enabled");
	check(!(raw(GCC + 0x39018) & (1u << 31)) && !(raw(GCC + 0x39028) & (1u << 31)) && !(raw(GCC + 0x3902c) & (1u << 31)),
	      "success: master, sleep and UTMI branches report running");
	check((raw(PHY + 0x54u) & 0x77u) == 0x63u, "success: M31 COMMON0 = PHY_ENABLE | SIDDQ_SEL | FSEL 38.4 MHz");
	check((raw(PHY + 0x64u) & 0xcu) == 0x4u, "success: M31 HS_PHY_CTRL2 = SUSPEND_N, SUSPEND_N_SEL cleared");
	check((raw(PHY + 0x3cu) & 1u) == 1u, "success: M31 SLEEPM set");
	check((raw(PHY + 0x154u) & 1u) == 0u, "success: M31 PLL_EN cleared");
	check((raw(PHY + 0xb8u) & 1u) == 1u, "success: M31 FSEL_SEL set");
	check((raw(PHY + 0x17cu) & 0xfu) == 7u, "success: M31 HSTX_SWING = 7");
	check((raw(PHY + 0x16cu) & 0xcu) == 0u && (raw(PHY + 0x168u) & 7u) == 0u && (raw(PHY + 0x15cu) & 3u) == 0u,
	      "success: M31 overrides cleared");
	check((raw(PHY + 0x50u) & 2u) == 0u && (raw(PHY + 0x94u) & 2u) == 0u, "success: POR and override released");
	check((raw(DWC3 + 0xf8808u) & 0x8u) != 0u && (raw(DWC3 + 0xf8808u) & 0x1u) != 0u && (raw(DWC3 + 0xf8808u) & 0x100u) == 0u,
	      "success: QSCRATCH UTMI clock selected as PIPE clock and let run");
	check((raw(DWC3 + 0xf8830u) & (1u << 24)) != 0u, "success: QSCRATCH LANE0_PWR_PRESENT");
	check((raw(DWC3 + 0xf8810u) & ((1u << 20) | (1u << 28))) == ((1u << 20) | (1u << 28)),
	      "success: QSCRATCH VBUS/session valid forced");
	check(logged("eUSB2 repeater on SPMI is in the recipe"), "success: log names the SPMI repeater path");
	check(logged("SPMI repeater PPID, APID"), "success: SPMI PPID/APID found");
	check(logged("eUSB2 repeater already enabled and OK"), "success: an already-up repeater is left alone");
	check(spmi_rw_writes == 0, "success: no SPMI write when the repeater is already enabled and OK");
	check(logged("M31 eUSB2 PHY initialized"), "success: log says the PHY is initialized");
	check(logged("PHY, clocks and wrapper up"), "success: log says the port may start");

	before = write_count;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK && write_count == before, "repeat: second bring-up is a no-op");

	sm8750_usb_shutdown();
	check((raw(TCSR + 0x2000u) & 1u) == 0u, "shutdown: TCSR gate off");
	check((raw(A_GDSCR) & 1u) != 0u && (raw(A_CFG) & SM8750_GDSC_CFG_POWER_DOWN) != 0u, "shutdown: GDSC powered down");
	check((raw(GCC + 0x39018u) & 1u) == 0u && (raw(GCC + 0x3902cu) & 1u) == 0u, "shutdown: gates off");
	check((raw(GCC + 0x12000u) & 1u) != 0u, "shutdown: M31 PHY held in reset");
	check((raw(A_MCMD + 4) & SM8750_RCG_CFG_MASK) == 0x600u, "shutdown: master RCG restored");
	check((raw(A_UCMD + 4) & SM8750_RCG_CFG_MASK) == 0u, "shutdown: UTMI RCG restored");
	sm8750_usb_shutdown();

	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "retry: bring-up works again after shutdown");
	sm8750_usb_shutdown();
}

static void test_recipe_without_spmi(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER);
	int error;

	sim_reset();
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_OK, "no spmi: old 104-byte recipe still brings the port up");
	check(logged("this recipe has no SPMI block"), "no spmi: log says the repeater is left to the bootloader");
	check(logged("M31 eUSB2 PHY initialized"), "no spmi: PHY still initialized");
	sm8750_usb_shutdown();
}

static void test_repeater_initialisation(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI);
	struct sm8750_spmi spmi = spmi_params();
	int error;

	sim_reset();
	sim_repeater(0);
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "repeater init: bring-up succeeds");
	check((repeater[SM8750_RPTR_EN_CTL1] & SM8750_RPTR_EN) != 0u, "repeater init: EN_CTL1.RPTR_EN set");
	check((repeater[SM8750_RPTR_STATUS] & SM8750_RPTR_STATUS_OK) != 0u, "repeater init: RPTR_STATUS.RPTR_OK set");
	check(repeater[0x50] == 0x00 && repeater[0x51] == 0x0e && repeater[0x52] == 0x01 && repeater[0x53] == 0x07 &&
	      repeater[0x57] == 0x06 && repeater[0x5b] == 0x02, "repeater init: device tune sequence written");
	check(repeater[SM8750_RPTR_FORCE_EN_5] == 0 && repeater[SM8750_RPTR_FORCE_VAL_5] == 0,
	      "repeater init: host-force registers cleared for device mode");
	check(spmi_rw_writes > 0, "repeater init: SPMI read/write channel (APID 651) was used");
	check(logged("eUSB2 repeater is not up, initializing it"), "repeater init: log says it initialised the repeater");
	check(logged("eUSB2 repeater initialized and OK"), "repeater init: log says it is OK");
	check(logged("SPMI repeater PPID, APID"), "repeater init: log names PPID and APID");
	sm8750_usb_shutdown();
}

static void test_spmi_failures(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI);
	struct sm8750_spmi spmi = spmi_params();
	int error;

	sim_reset();
	put(SPMI_CORE, 0x60000000u);              /* not v7 */
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_VERSION, "spmi version: a non-v7 arbiter is refused");
	check(logged("SPMI arbiter is not the v7"), "spmi version: logged");
	check((raw(TCSR + 0x2000u) & 1u) == 0u && (raw(GCC + 0x39018u) & 1u) == 0u, "spmi version: rollback undid clocks/GDSC");

	sim_reset();
	sim_repeater(0);
	spmi_mode = MODE_NO_APID;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_APID, "spmi apid: no APID of our EE for the PPID is an error");
	check(logged("no SPMI APID of this EE"), "spmi apid: logged");

	sim_reset();
	sim_repeater(0);
	spmi_mode = MODE_TIMEOUT;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_TIMEOUT, "spmi timeout: a channel that never reports DONE times out");
	check(logged("SPMI"), "spmi timeout: logged");

	sim_reset();
	sim_repeater(0);
	spmi_mode = MODE_FAIL;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_FAIL, "spmi fail: a failed transaction is an error");
	check(logged("SPMI"), "spmi fail: logged");

	sim_reset();
	sim_repeater(0);
	spmi_mode = MODE_READBACK_BAD;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_READBACK, "spmi readback: a repeater register that does not read back is an error");
	check(logged("eUSB2 repeater readback failed, offset"), "spmi readback: logged with the offset");

	sim_reset();
	sim_repeater(0);
	spmi_mode = MODE_NEVER_OK;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_REPEATER, "repeater: RPTR_OK never set is an error");
	check(logged("did not report RPTR_OK"), "repeater: logged");

	/* bad SPMI arguments never touch MMIO */
	sim_reset();
	spmi = spmi_params();
	spmi.present = 2;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_ARG && write_count == 0, "spmi args: present must be 1, no MMIO written");
	spmi = spmi_params();
	spmi.chnls_size = 0x1000;                 /* too small for 1024 APIDs x 0x1000 */
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_ARG && write_count == 0, "spmi args: channel region too small refused");
	cfg = sm8750_params(SM8750_FLAG_SPMI);    /* SPMI flag without a body */
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_ARG && write_count == 0, "spmi args: flag without body refused");
}

static void test_phy_readback_failure(void)
{
	struct sm8750_usb cfg = sm8750_params(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI);
	struct sm8750_spmi spmi = spmi_params();
	int error;

	sim_reset();
	corrupt_phy_valid = 1;
	corrupt_phy_offset = SM8750_M31_XCFGI_71_64;
	corrupt_phy_xor = 8u;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_PHY_READBACK, "readback: PHY write that does not read back is reported");
	check(logged("M31 PHY readback failed, offset"), "readback: log names the failing PHY offset");
	check(logged("rolling back, error code"), "readback: log says it rolled back");
	check((raw(GCC + 0x12000u) & 1u) == 1u, "readback: rollback holds the M31 PHY in reset");
	check((raw(GCC + 0x39018u) & 1u) == 0u && (raw(GCC + 0x3902cu) & 1u) == 0u, "readback: rollback gates the clocks");
	check((raw(A_GDSCR) & 1u) != 0u && (raw(A_CFG) & SM8750_GDSC_CFG_POWER_DOWN) != 0u, "readback: rollback powers the GDSC down");
	check((raw(TCSR + 0x2000u) & 1u) == 0u, "readback: rollback gates the TCSR reference clock");
	check((raw(A_MCMD + 4) & SM8750_RCG_CFG_MASK) == 0x600u, "readback: rollback restores the master RCG");
	check((raw(A_UCMD + 4) & SM8750_RCG_CFG_MASK) == 0u, "readback: rollback restores the UTMI RCG");
	corrupt_phy_valid = 0;
	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "readback: retry after rollback succeeds");
	sm8750_usb_shutdown();
}

static void test_gdsc_timeout(void)
{
	struct sm8750_usb cfg = sm8750_params(0);
	int error;

	sim_reset();
	gdsc_stuck = 1;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_GDSC_TIMEOUT, "gdsc timeout: reported");
	check(logged("GDSC did not power up"), "gdsc timeout: logged");
	check((raw(TCSR + 0x2000u) & 1u) == 0u, "gdsc timeout: rollback gates the reference clock it turned on");
	check((raw(GCC + 0x12000u) & 1u) == 0u, "gdsc timeout: PHY was never touched");
	gdsc_stuck = 0;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_OK, "gdsc timeout: retry succeeds");
	sm8750_usb_shutdown();
}

static void test_no_answer(void)
{
	struct sm8750_usb cfg = sm8750_params(0);
	int error;

	sim_reset();
	probe_fail_addr_valid = 1;
	probe_fail_addr = TCSR + 0x2000u;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_NO_ANSWER, "no answer: TCSRCC abort is a clean error");
	check(write_count == 0, "no answer: nothing was written before the abort");
	check(logged("no answer from TCSRCC"), "no answer: logged with the block");

	sim_reset();
	probe_fail_addr_valid = 1;
	probe_fail_addr = PHY + 0x54u;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_NO_ANSWER, "no answer: M31 PHY abort is a clean error");
	check(logged("no answer from the M31 eUSB2 PHY"), "no answer: PHY logged");
	check((raw(TCSR + 0x2000u) & 1u) == 0u && (raw(A_GDSCR) & 1u) != 0u, "no answer: rollback undoes clocks and GDSC");
	probe_fail_addr_valid = 0;
}

static void test_stuck_clock_paths(void)
{
	struct sm8750_usb cfg = sm8750_params(0);
	int error;

	sim_reset();
	rcg_stuck = 1;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_RCG_TIMEOUT, "rcg stuck: timeout reported");
	check(logged("RCG update did not finish"), "rcg stuck: logged");
	rcg_stuck = 0;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_OK, "rcg stuck: retry succeeds");
	sm8750_usb_shutdown();

	sim_reset();
	halt_stuck = 1;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_CLK_TIMEOUT, "halt stuck: timeout reported");
	check(logged("clock gate stayed halted"), "halt stuck: logged");
	halt_stuck = 0;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_OK, "halt stuck: retry succeeds");
	sm8750_usb_shutdown();
}

static void test_bad_arguments(void)
{
	struct sm8750_usb cfg = sm8750_params(0);
	int error;

	sim_reset();
	error = sm8750_usb_bringup(NULL, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_ARG, "args: NULL rejected");
	cfg = sm8750_params(0);
	cfg.phy = PHY + 1;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_ARG, "args: misaligned PHY base rejected");
	cfg = sm8750_params(0);
	cfg.gcc_size = 0x39090;
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_ARG, "args: GCC block too small rejected");
	cfg = sm8750_params(0);
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, 0xd93c);
	check(error == SM8750_ERR_ARG, "args: DWC3 block without QSCRATCH rejected");
	cfg = sm8750_params(0);
	error = sm8750_usb_bringup(&cfg, NULL, 0, DWC3_SZ);
	check(error == SM8750_ERR_ARG, "args: no DWC3 base rejected");
	cfg = sm8750_params(0x80);
	error = sm8750_usb_bringup(&cfg, NULL, DWC3, DWC3_SZ);
	check(error == SM8750_ERR_ARG, "args: unknown flags rejected");
	check(write_count == 0, "args: no MMIO write on rejected arguments");
	check(strcmp(sm8750_usb_error_name(SM8750_ERR_PHY_READBACK), "M31 PHY readback") == 0, "args: error names");
	check(strcmp(sm8750_usb_error_name(SM8750_ERR_SPMI_APID), "no APID for the eUSB2 repeater") == 0, "args: SPMI error names");
}

int main(void)
{
	test_success_and_repeat();
	test_recipe_without_spmi();
	test_repeater_initialisation();
	test_spmi_failures();
	test_phy_readback_failure();
	test_gdsc_timeout();
	test_no_answer();
	test_stuck_clock_paths();
	test_bad_arguments();
	if (failures) {
		printf("sm8750 host test: %d check(s) failed\n", failures);
		return 1;
	}
	printf("sm8750 host test: all checks passed\n");
	return 0;
}
