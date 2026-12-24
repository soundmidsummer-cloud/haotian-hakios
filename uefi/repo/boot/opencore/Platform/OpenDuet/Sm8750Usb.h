/* SM8750's USB bring-up for USB 2 device mode: the GCC USB30 power domain, clock and resets, TCSRCC's USB2 reference
 * clock gate, the M31 eUSB2 HS PHY and the DWC3 wrapper's QSCRATCH registers.
 *
 * An independent implementation for this project (BSD-2-Clause, as OcUsbLib.py and Usb.h): the register offsets, bits and
 * order are facts from the public Linux drivers (gcc-sm8750.c, tcsrcc-sm8750.c, phy-qcom-m31-eusb2.c, dwc3-qcom.c, gdsc.c,
 * clk-rcg2.c); no code of theirs is copied (see SM8750_M31_EUSB2_DESIGN.md, "Licence"). Every address of a block is the
 * phone's, from its own device tree; every offset inside a block is SM8750's, fixed here. Nothing is touched before the
 * loader asks for the port, every access is bounds-checked, every write is read back, and a step that fails puts back what
 * this module changed.
 *
 * Not here: the eUSB2 repeater (PMIH010x over SPMI on Xiaomi 15 Pro), RPMh regulator and interconnect votes, the QMP USB3
 * PHY, and USB Type-C role detection. Those are left as the bootloader set them; the log says so.
 */

/* Test-only build (diagnostic kit): before the normal bring-up, force the USB30 GDSC off and the eUSB2 repeater
 * unenabled, so the GDSC power-on and the repeater write/tune/poll branches are exercised on silicon. Off in the
 * normal build; a diagnostic one compiles this file with SM8750_USB_DIAG=1. */
#ifndef SM8750_USB_DIAG
#define SM8750_USB_DIAG 0
#endif

enum sm8750_usb_status {
	SM8750_OK = 0,
	SM8750_ERR_ARG = 1,              /* no configuration, or an address/size that is not SM8750's */
	SM8750_ERR_BOUNDS = 2,           /* a register outside its block */
	SM8750_ERR_NO_ANSWER = 3,        /* a block's first read did not come back (bus abort) */
	SM8750_ERR_TCSR = 4,             /* TCSRCC USB2 reference clock gate did not read back as set */
	SM8750_ERR_GDSC_TIMEOUT = 5,     /* USB30 primary GDSC did not report power up */
	SM8750_ERR_GDSC_READBACK = 6,    /* a GDSCR field did not read back as written */
	SM8750_ERR_RCG_TIMEOUT = 7,      /* an RCG update did not complete */
	SM8750_ERR_RCG_READBACK = 8,     /* an RCG configuration did not read back as written */
	SM8750_ERR_CLK_TIMEOUT = 9,      /* a branch's gate status stayed halted */
	SM8750_ERR_CLK_READBACK = 10,    /* a branch's enable bit did not read back */
	SM8750_ERR_RESET = 11,           /* a reset bit did not read back */
	SM8750_ERR_PHY_READBACK = 12,    /* an M31 PHY register did not read back as written */
	SM8750_ERR_WRAPPER = 13,         /* a QSCRATCH register did not read back as written */
	SM8750_ERR_STATE = 14,           /* a call in a state that does not allow it */
	SM8750_ERR_READBACK = 15,        /* internal: sm8750_update's readback did not match (callers map it) */
	SM8750_ERR_SPMI_VERSION = 16,    /* the SPMI arbiter is not a v7 one this module knows */
	SM8750_ERR_SPMI_APID = 17,       /* no APID of our EE maps the repeater's PPID */
	SM8750_ERR_SPMI_TIMEOUT = 18,    /* the SPMI channel did not report DONE */
	SM8750_ERR_SPMI_FAIL = 19,       /* the SPMI channel reported the transaction failed, was denied or dropped */
	SM8750_ERR_SPMI_READBACK = 20,   /* a repeater register did not read back as written */
	SM8750_ERR_REPEATER = 21,        /* the eUSB2 repeater did not report RPTR_OK */
	SM8750_ERR_RPMH_CDB = 22,        /* cmd-db unreadable or a USB LDO missing from it */
	SM8750_ERR_RPMH_TIMEOUT = 23,    /* an RPMh TCS did not complete */
	SM8750_ERR_RPMH = 24,            /* RPMh RSC layout or a register did not answer */
};

/* What OpenCore packed after the entry's HEAD (struct sm8750_usb, version 3, kind 3): flags, reserved, then GCC, TCSRCC and
 * PHY bases, and the four blocks' sizes from the phone's tree. */
struct sm8750_usb {
	uint32_t flags;                  /* 1: the phone's tree wires an eUSB2 repeater to the PHY */
	uint32_t reserved;
	uint64_t gcc;
	uint64_t tcsr;
	uint64_t phy;
	uint64_t gcc_size;
	uint64_t tcsr_size;
	uint64_t phy_size;
	uint64_t dwc3_size;
};
#define SM8750_FLAG_REPEATER 1u
#define SM8750_FLAG_SPMI     2u          /* struct sm8750_spmi follows struct sm8750_usb in the recipe */

/* The SPMI PMIC arbiter (v7, as SM8750 has it) and the eUSB2 repeater wired to the M31 PHY: 128 bytes after
 * struct sm8750_usb when SM8750_FLAG_SPMI is set, all from the phone's tree. PARAMS are the repeater's
 * qcom,param-override-seq pairs (offset, value) for device mode. */
struct sm8750_spmi {
	uint32_t present;                /* 1 */
	uint32_t param_count;            /* pairs used in PARAMS, at most 16 */
	uint64_t core, core_size;        /* SPMI arbiter core */
	uint64_t chnls, chnls_size;      /* read/write channels */
	uint64_t obsrvr, obsrvr_size;    /* observer channels (reads) */
	uint64_t cnfg, cnfg_size;        /* configuration, the APID owner table at +4*apid */
	uint32_t sid;                    /* the PMIC's SPMI slave id (USID) */
	uint32_t ee;                     /* execution environment that owns the repeater's APID (qcom,ee) */
	uint32_t channel;                /* qcom,channel */
	uint32_t reg_base;               /* the repeater's 256-byte window (its reg, 0xfd00) */
	uint32_t reserved0, reserved1;
	uint8_t params[16][2];           /* (register offset, value) */
};
/* SPMI PMIC arbiter v7 (Linux drivers/spmi/spmi-pmic-arb.c; read from the phone: core VERSION 0x70020000, FEATURES
 * 0x80060380, repeater PPID 0x7fd at APID 651 owned by EE 0). */
#define SM8750_SPMI_V7_MIN                    0x70000000u
#define SM8750_SPMI_V7_MAX                    0x80000000u
#define SM8750_SPMI_CORE_VERSION              0x0000u
#define SM8750_SPMI_CORE_FEATURES             0x0004u
#define SM8750_SPMI_FEATURES_APIDS_MASK       0x7ffu
#define SM8750_SPMI_CORE_APID_MAP             0x2000u  /* +4*apid: PPID in bits [19:8], IRQ owner in bit 24 */
#define SM8750_SPMI_APID_MAP_PPID_SHIFT       8
#define SM8750_SPMI_APID_MAP_PPID_MASK        0xfffu
#define SM8750_SPMI_CHAN_CMD                  0x00u
#define SM8750_SPMI_CHAN_STATUS               0x08u
#define SM8750_SPMI_CHAN_WDATA0               0x10u
#define SM8750_SPMI_CHAN_RDATA0               0x18u
#define SM8750_SPMI_CHAN_RW_STRIDE            0x1000u  /* read/write channel of an APID */
#define SM8750_SPMI_CHAN_OBS_STRIDE           0x20u    /* observer channel of an APID */
#define SM8750_SPMI_STATUS_DONE               (1u << 0)
#define SM8750_SPMI_STATUS_FAILED             (1u << 1)
#define SM8750_SPMI_STATUS_DENIED             (1u << 2)
#define SM8750_SPMI_STATUS_DROPPED            (1u << 3)
/* arbiter command opcodes (enum pmic_arb_cmd_op_code) */
#define SM8750_SPMI_OP_EXT_WRITEL             0u
#define SM8750_SPMI_OP_EXT_READL              1u
/* repeater registers (Linux phy-qcom-eusb2-repeater.c, offsets inside the SPMI peripheral's 256-byte window) */
#define SM8750_RPTR_STATUS                    0x08u
#define SM8750_RPTR_STATUS_OK                 (1u << 7)
#define SM8750_RPTR_EN_CTL1                   0x46u
#define SM8750_RPTR_EN                        (1u << 7)
#define SM8750_RPTR_FORCE_EN_5                0xe8u
#define SM8750_RPTR_FORCE_VAL_5               0xedu
/* GCC: offsets from gcc-sm8750.c (qcom,sm8750-gcc / qcom,sun-gcc). */
#define SM8750_GCC_USB30_PRIM_BCR             0x39000u
#define SM8750_GCC_USB30_PRIM_GDSCR           0x39004u
#define SM8750_GCC_USB30_PRIM_CFG_GDSCR       0x39008u
#define SM8750_GCC_USB30_PRIM_MASTER_CLK      0x39018u
#define SM8750_GCC_USB30_PRIM_SLEEP_CLK       0x39028u
#define SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK   0x3902cu
#define SM8750_GCC_USB30_PRIM_MASTER_CLK_SRC  0x39030u
#define SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK_SRC 0x39048u
#define SM8750_GCC_CFG_NOC_USB3_PRIM_AXI_CLK  0x3908cu
#define SM8750_GCC_AGGRE_USB3_PRIM_AXI_CLK    0x39090u
#define SM8750_GCC_QUSB2PHY_PRIM_BCR          0x12000u
#define SM8750_GCC_LEAST                       0x39094u   /* bytes a GCC block must cover */
/* GDSC (gdsc.c): SW_COLLAPSE 0 = on, CFG_GDSCR.POWER_UP_COMPLETE says it finished; RETAIN_FF keeps its state. */
#define SM8750_GDSC_SW_COLLAPSE               (1u << 0)
#define SM8750_GDSC_RETAIN_FF                 (1u << 11)
#define SM8750_GDSC_WAIT_MASK                 0x00fff000u
#define SM8750_GDSC_WAIT_VALUE                0x0022f000u  /* en_rest 2, en_few 2, clk_dis 0xf (gcc-sm8750.c) */
#define SM8750_GDSC_CFG_POWER_DOWN            (1u << 15)
#define SM8750_GDSC_CFG_POWER_UP              (1u << 16)
/* Reset control (reset.h): bit 0 asserts, cleared deasserts. */
#define SM8750_BCR_ASSERT                     1u
/* RCG2 (clk-rcg2.c): CMD at +0 (bit 0 update, self-clearing), CFG at +4; M/N/D at +8/+0xc/+0x10. */
#define SM8750_RCG_CMD_UPDATE                 (1u << 0)
#define SM8750_RCG_CMD_ROOT_EN                (1u << 1)
#define SM8750_RCG_CMD_ROOT_OFF               (1u << 31)
#define SM8750_RCG_CMD_OFF                    0x0u
#define SM8750_RCG_CFG_OFF                    0x4u
#define SM8750_RCG_CFG_MASK                   0x0010371fu  /* div[4:0] | src[10:8] | mode[13:12] | hw ctrl[20] */
#define SM8750_RCG_MASTER_CFG                 0x00000105u  /* GPLL0 main / 3 = 200 MHz, no dual edge */
#define SM8750_RCG_UTMI_CFG                   0x00000001u  /* BI_TCXO 19.2 MHz / 1 */
/* Branch (clk-branch.c): bit 0 enables; BRANCH_HALT's bit 31 reads 0 once the clock runs. */
#define SM8750_BRANCH_ENABLE                  (1u << 0)
#define SM8750_BRANCH_HALTED                  (1u << 31)

/* TCSRCC (tcsrcc-sm8750.c): TCSR_USB2_CLKREF_EN is bit 0 at +0x2000 from its reg base; no status bit (DELAY check). */
#define SM8750_TCSR_USB2_CLKREF_EN            0x2000u
#define SM8750_TCSR_LEAST                     0x2004u
#define SM8750_TCSR_ENABLE                    (1u << 0)

/* M31 eUSB2 HS PHY, offsets from its base (phy-qcom-m31-eusb2.c). */
#define SM8750_M31_UTMI_CTRL0                 0x03cu
#define SM8750_M31_SLEEPM                     (1u << 0)
#define SM8750_M31_UTMI_CTRL5                 0x050u
#define SM8750_M31_POR                        (1u << 1)
#define SM8750_M31_HS_PHY_CTRL_COMMON0        0x054u
#define SM8750_M31_PHY_ENABLE                 (1u << 0)
#define SM8750_M31_SIDDQ_SEL                  (1u << 1)
#define SM8750_M31_SIDDQ                      (1u << 2)
#define SM8750_M31_FSEL_MASK                  0x70u
#define SM8750_M31_FSEL_38_4_MHZ              0x60u
#define SM8750_M31_HS_PHY_CTRL2               0x064u
#define SM8750_M31_USB2_SUSPEND_N             (1u << 2)
#define SM8750_M31_USB2_SUSPEND_N_SEL         (1u << 3)
#define SM8750_M31_CFG0                       0x094u
#define SM8750_M31_UTMI_PHY_CMN_CTRL_OVERRIDE (1u << 1)
#define SM8750_M31_FSEL_SEL                   0x0b8u
#define SM8750_M31_FSEL_SEL_BIT               (1u << 0)
#define SM8750_M31_CFG1                       0x154u
#define SM8750_M31_PLL_EN                     (1u << 0)
#define SM8750_M31_XCFGI_7_0                  0x15cu
#define SM8750_M31_PLL_LOCK_TIME_MASK         0x3u
#define SM8750_M31_XCFGI_31_24                0x168u
#define SM8750_M31_HSTX_SLEW_MASK             0x7u
#define SM8750_M31_XCFGI_39_32                0x16cu
#define SM8750_M31_HSTX_PE_MASK               0xcu
#define SM8750_M31_XCFGI_71_64                0x17cu
#define SM8750_M31_HSTX_SWING_MASK            0xfu
#define SM8750_M31_LEAST                      0x180u

/* DWC3 wrapper around the controller (dwc3-qcom.c: QSCRATCH at +0xf8800 inside the controller's block). */
#define SM8750_DWC3_QSCRATCH                  0xf8800u
#define SM8750_QSCRATCH_GENERAL_CFG           0x08u
#define SM8750_QSCRATCH_HS_PHY_CTRL           0x10u
#define SM8750_QSCRATCH_SS_PHY_CTRL           0x30u
#define SM8750_QSCRATCH_PIPE_UTMI_CLK_SEL     (1u << 0)
#define SM8750_QSCRATCH_PIPE3_PHYSTATUS_SW    (1u << 3)
#define SM8750_QSCRATCH_PIPE_UTMI_CLK_DIS     (1u << 8)
#define SM8750_QSCRATCH_UTMI_OTG_VBUS_VALID   (1u << 20)
#define SM8750_QSCRATCH_SW_SESSVLD_SEL        (1u << 28)
#define SM8750_QSCRATCH_LANE0_PWR_PRESENT     (1u << 24)
#define SM8750_DWC3_LEAST                     0xfc100u

/* --- the machine's edges: OpenDuet on the phone, the test harness on a computer ---------------------------------- */
#ifdef SM8750_USB_HOST_TEST
uint32_t sm8750_host_read32(uint64_t at);
void sm8750_host_write32(uint64_t at, uint32_t value);
int sm8750_host_probe(uint64_t at, uint32_t *value);
void sm8750_host_wait_us(uint32_t us);
void sm8750_host_log(const char *what, uint64_t value);
#define SM8750_READ32(at)        sm8750_host_read32(at)
#define SM8750_WRITE32(at, v)    sm8750_host_write32((at), (v))
#define SM8750_PROBE(at, v)      sm8750_host_probe((at), (v))
#define SM8750_WAIT_US(us)       sm8750_host_wait_us(us)
#define SM8750_LOG(what, value)  sm8750_host_log((what), (value))
#define SM8750_BARRIER()         ((void)0)
#else
static int sm8750_target_probe(uint64_t at, uint32_t *value) { return duet_probe(at, value); }
static void sm8750_target_wait(uint32_t us) { (void)bs_stall(us); }
static void sm8750_target_log(const char *what, uint64_t value) { say(what, value); }
#define SM8750_READ32(at)        (*(volatile uint32_t *)(uintptr_t)(at))
#define SM8750_WRITE32(at, v)    (*(volatile uint32_t *)(uintptr_t)(at) = (v))
#define SM8750_PROBE(at, v)      sm8750_target_probe((at), (v))
#define SM8750_WAIT_US(us)       sm8750_target_wait(us)
#define SM8750_LOG(what, value)  sm8750_target_log((what), (value))
#define SM8750_BARRIER()         __asm__ volatile ("dsb sy" ::: "memory")
#endif

/* --- what this module remembers between calls ---------------------------------------------------------------- */
static struct {
	int ready;                       /* PHY, clocks and wrapper up; repeated bring-ups do nothing */
	int gdsc_owned;                  /* this module powered the GDSC up (so it may power it down) */
	int tcsr_owned;                  /* this module turned the reference gate on */
	int phy_reset_asserted;
	int phy_owned;                   /* the PHY was taken through reset by this module */
	uint32_t gcc, tcsr, phy, dwc3;
	uint64_t gcc_size, tcsr_size, phy_size, dwc3_size;
	uint32_t flags;
	uint32_t branch_owned;           /* bit i: sm8750_branches[i] was enabled by this module */
	uint32_t master_saved, utmi_saved;
	int master_changed, utmi_changed;
	struct sm8750_spmi spmi;         /* the SPMI arbiter and repeater of the recipe, when it has them */
	int has_spmi;
} sm8750;

const char *sm8750_usb_error_name(int error)
{
	switch (error) {
	case SM8750_OK: return "ok";
	case SM8750_ERR_ARG: return "bad argument";
	case SM8750_ERR_BOUNDS: return "register outside its block";
	case SM8750_ERR_NO_ANSWER: return "block did not answer";
	case SM8750_ERR_TCSR: return "TCSRCC USB2 reference clock gate readback";
	case SM8750_ERR_GDSC_TIMEOUT: return "USB30 GDSC power-up timeout";
	case SM8750_ERR_GDSC_READBACK: return "USB30 GDSC readback";
	case SM8750_ERR_RCG_TIMEOUT: return "RCG update timeout";
	case SM8750_ERR_RCG_READBACK: return "RCG readback";
	case SM8750_ERR_CLK_TIMEOUT: return "clock gate stayed halted";
	case SM8750_ERR_CLK_READBACK: return "clock gate readback";
	case SM8750_ERR_RESET: return "reset readback";
	case SM8750_ERR_PHY_READBACK: return "M31 PHY readback";
	case SM8750_ERR_WRAPPER: return "DWC3 wrapper readback";
	case SM8750_ERR_STATE: return "wrong state";
	case SM8750_ERR_READBACK: return "register readback";
	case SM8750_ERR_SPMI_VERSION: return "SPMI arbiter is not v7";
	case SM8750_ERR_SPMI_APID: return "no APID for the eUSB2 repeater";
	case SM8750_ERR_SPMI_TIMEOUT: return "SPMI channel timeout";
	case SM8750_ERR_SPMI_FAIL: return "SPMI transaction failed";
	case SM8750_ERR_SPMI_READBACK: return "eUSB2 repeater readback";
	case SM8750_ERR_REPEATER: return "eUSB2 repeater did not report OK";
	case SM8750_ERR_RPMH_CDB: return "RPMh cmd-db has no USB LDO";
	case SM8750_ERR_RPMH_TIMEOUT: return "RPMh TCS timeout";
	case SM8750_ERR_RPMH: return "RPMh RSC error";
	default: return "unknown";
	}
}

/* --- bounds and register access -------------------------------------------------------------------------------- */
static int sm8750_bounds(uint32_t base, uint64_t size, uint32_t offset, uint32_t width)
{
	if (base < 0x1000u || (base & 3u) || size > (1ULL << 24) || (uint64_t)offset + width > size) {
		return SM8750_ERR_BOUNDS;
	}
	return SM8750_OK;
}

static int sm8750_read(uint32_t base, uint64_t size, uint32_t offset, uint32_t *value)
{
	int error = sm8750_bounds(base, size, offset, 4);
	if (error) {
		return error;
	}
	*value = SM8750_READ32((uint64_t)base + offset);
	SM8750_BARRIER();
	return SM8750_OK;
}

static int sm8750_write(uint32_t base, uint64_t size, uint32_t offset, uint32_t value)
{
	int error = sm8750_bounds(base, size, offset, 4);

	if (error) {
		return error;
	}
	SM8750_WRITE32((uint64_t)base + offset, value);
	SM8750_BARRIER();
	return SM8750_OK;
}

/* writes VALUE's SET bits and clears its CLEAR bits; reads the register back and wants those bits as written. */
static int sm8750_update(uint32_t base, uint64_t size, uint32_t offset, uint32_t clear, uint32_t set, uint32_t *was,
                         uint32_t *got)
{
	uint32_t old, now, back, mask = clear | set;
	int error = sm8750_bounds(base, size, offset, 4);

	if (error) {
		return error;
	}
	old = SM8750_READ32((uint64_t)base + offset);
	now = (old & ~clear) | set;
	if (now != old) {
		SM8750_WRITE32((uint64_t)base + offset, now);
		SM8750_BARRIER();
	}
	back = SM8750_READ32((uint64_t)base + offset);
	SM8750_BARRIER();
	if (was) {
		*was = old;
	}
	if (got) {
		*got = back;
	}
	return (back & mask) == (set & mask) ? SM8750_OK : SM8750_ERR_READBACK;
}

/* 1: the bits became VALUE within LIMIT_US; 0: they did not; <0: a bounds error. */
static int sm8750_poll(uint32_t base, uint64_t size, uint32_t offset, uint32_t mask, uint32_t value, uint32_t limit_us,
                       uint32_t *last)
{
	uint32_t waited = 0, now = 0;
	int error;

	for (;;) {
		error = sm8750_read(base, size, offset, &now);
		if (error) {
			return -error;
		}
		if ((now & mask) == value) {
			if (last) {
				*last = now;
			}
			return 1;
		}
		if (waited >= limit_us) {
			if (last) {
				*last = now;
			}
			return 0;
		}
		SM8750_WAIT_US(10);
		waited += 10;
	}
}

/* first read of a block: through duet_probe, so a bus that refuses it ends the attempt instead of the UEFI. */
static int sm8750_touch(uint32_t base, uint64_t size, uint32_t offset, const char *what, uint32_t *value)
{
	uint32_t probe = 0;
	int error = sm8750_bounds(base, size, offset, 4);

	if (error) {
		return error;
	}
	if (!SM8750_PROBE((uint64_t)base + offset, &probe)) {
		SM8750_LOG(what, (uint64_t)base + offset);
		return SM8750_ERR_NO_ANSWER;
	}
	if (value) {
		*value = probe;
	}
	return SM8750_OK;
}

/* --- the pieces ----------------------------------------------------------------------------------------------- */
static int sm8750_clkref_on(void)
{
	uint32_t was = 0, bad = 0;
	int error = sm8750_touch(sm8750.tcsr, sm8750.tcsr_size, SM8750_TCSR_USB2_CLKREF_EN,
	                         "SM8750 USB: no answer from TCSRCC at", NULL);

	if (error) {
		return error;
	}
	error = sm8750_update(sm8750.tcsr, sm8750.tcsr_size, SM8750_TCSR_USB2_CLKREF_EN, 0, SM8750_TCSR_ENABLE, &was, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: TCSR_USB2_CLKREF_EN did not read back 1, read", bad);
		return SM8750_ERR_TCSR;
	}
	if (!(was & SM8750_TCSR_ENABLE)) {
		sm8750.tcsr_owned = 1;
	}
	SM8750_LOG("SM8750 USB: TCSRCC USB2 reference clock gate on at", (uint64_t)sm8750.tcsr + SM8750_TCSR_USB2_CLKREF_EN);
	SM8750_WAIT_US(10);                      /* (the gate has no status bit; its reference settles) */
	return SM8750_OK;
}

static int sm8750_gdsc_on(void)
{
	uint32_t gdscr = 0, cfg = 0, bad = 0, last = 0;
	int error;

	error = sm8750_touch(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR,
	                     "SM8750 USB: no answer from GCC at", &gdscr);
	if (error) {
		return error;
	}
	error = sm8750_read(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, &cfg);
	if (error) {
		return error;
	}
#if SM8750_USB_DIAG
	if (cfg & SM8750_GDSC_CFG_POWER_UP) {
		SM8750_LOG("SM8750 USB: DIAG forcing USB30 primary GDSC off, CFG_GDSCR", cfg);
		error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, SM8750_GDSC_RETAIN_FF,
		                      SM8750_GDSC_SW_COLLAPSE, NULL, &bad);
		if (error) {
			SM8750_LOG("SM8750 USB: DIAG GDSC collapse did not read back, read", bad);
			return SM8750_ERR_GDSC_READBACK;
		}
		if (sm8750_poll(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, SM8750_GDSC_CFG_POWER_DOWN,
		                SM8750_GDSC_CFG_POWER_DOWN, 5000, &last) != 1) {
			SM8750_LOG("SM8750 USB: DIAG GDSC did not power down, CFG_GDSCR", last);
			return SM8750_ERR_GDSC_TIMEOUT;
		}
		SM8750_LOG("SM8750 USB: DIAG USB30 primary GDSC forced off, CFG_GDSCR", last);
		error = sm8750_read(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, &cfg);
		if (error) {
			return error;
		}
	}
#endif
	if (cfg & SM8750_GDSC_CFG_POWER_UP) {
		SM8750_LOG("SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR", cfg);
		error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, 0, SM8750_GDSC_RETAIN_FF, NULL, &bad);
		if (error) {
			SM8750_LOG("SM8750 USB: GDSC RETAIN_FF did not read back, read", bad);
			return SM8750_ERR_GDSC_READBACK;
		}
		return SM8750_OK;
	}
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, SM8750_GDSC_WAIT_MASK,
	                      SM8750_GDSC_WAIT_VALUE, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: GDSC wait fields did not read back, read", bad);
		return SM8750_ERR_GDSC_READBACK;
	}
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, SM8750_GDSC_SW_COLLAPSE, 0, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: GDSC SW_COLLAPSE clear did not read back, read", bad);
		return SM8750_ERR_GDSC_READBACK;
	}
	sm8750.gdsc_owned = 1;                   /* (from here on a failure powers it down again) */
	SM8750_WAIT_US(1);
	switch (sm8750_poll(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, SM8750_GDSC_CFG_POWER_UP,
	                    SM8750_GDSC_CFG_POWER_UP, 5000, &last)) {
	case 1:
		break;
	case 0:
		SM8750_LOG("SM8750 USB: USB30 primary GDSC did not power up, CFG_GDSCR", last);
		return SM8750_ERR_GDSC_TIMEOUT;
	default:
		return SM8750_ERR_BOUNDS;
	}
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, 0, SM8750_GDSC_RETAIN_FF, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: GDSC RETAIN_FF did not read back, read", bad);
		return SM8750_ERR_GDSC_READBACK;
	}
	SM8750_LOG("SM8750 USB: USB30 primary GDSC on, CFG_GDSCR", last);
	return SM8750_OK;
}

static int sm8750_core_reset(void)
{
	uint32_t was = 0, bad = 0;
	int error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_BCR, 0, SM8750_BCR_ASSERT, &was, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: USB30 reset assert did not read back, read", bad);
		return SM8750_ERR_RESET;
	}
	SM8750_WAIT_US(200);
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_BCR, SM8750_BCR_ASSERT, 0, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: USB30 reset deassert did not read back, read", bad);
		return SM8750_ERR_RESET;
	}
	SM8750_WAIT_US(200);
	SM8750_LOG("SM8750 USB: USB30 core reset asserted 200 us and released, GCC BCR", (uint64_t)sm8750.gcc + SM8750_GCC_USB30_PRIM_BCR);
	return SM8750_OK;
}

static int sm8750_rcg_force(int offset, int on)
{
	uint32_t cmd = 0;
	int error = sm8750_read(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CMD_OFF, &cmd);

	if (error) {
		return error;
	}
	SM8750_WRITE32((uint64_t)sm8750.gcc + offset + SM8750_RCG_CMD_OFF,
	               on ? (cmd | SM8750_RCG_CMD_ROOT_EN) : (cmd & ~SM8750_RCG_CMD_ROOT_EN));
	SM8750_BARRIER();
	return SM8750_OK;
}

/* The master and mock UTMI source are shared RCGs: like Linux's clk_rcg2_shared_ops, force the root on while CFG is
 * written and the update pulsed, then let the branches own it again. */
static int sm8750_rcg_set(uint32_t offset, uint32_t want, uint32_t *saved, int *changed, const char *what)
{
	uint32_t cmd = 0, cfg = 0, bad = 0, back = 0, last = 0;
	int error, forced = 0, polled;

	error = sm8750_read(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CMD_OFF, &cmd);
	if (!error) {
		error = sm8750_read(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CFG_OFF, &cfg);
	}
	if (error) {
		return error;
	}
	if ((cfg & SM8750_RCG_CFG_MASK) == want) {
		SM8750_LOG(what, cfg);
		return SM8750_OK;
	}
	*saved = cfg;
	if (!(cmd & SM8750_RCG_CMD_ROOT_EN)) {
		error = sm8750_rcg_force(offset, 1);
		if (error) {
			return error;
		}
		forced = 1;
		polled = sm8750_poll(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CMD_OFF, SM8750_RCG_CMD_ROOT_OFF, 0,
		                     10000, &last);
		if (polled != 1) {
			SM8750_LOG("SM8750 USB: RCG did not turn on, CMD", last);
			sm8750_rcg_force(offset, 0);
			return SM8750_ERR_RCG_TIMEOUT;
		}
	}
	*changed = 1;                              /* (from here on a failure puts the old CFG back) */
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CFG_OFF, SM8750_RCG_CFG_MASK, want, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: RCG CFG did not read back, wanted, read", ((uint64_t)want << 32) | bad);
		if (forced)
			sm8750_rcg_force(offset, 0);
		return SM8750_ERR_RCG_READBACK;
	}
	SM8750_WRITE32((uint64_t)sm8750.gcc + offset + SM8750_RCG_CMD_OFF,
	               SM8750_READ32((uint64_t)sm8750.gcc + offset + SM8750_RCG_CMD_OFF) | SM8750_RCG_CMD_UPDATE);
	SM8750_BARRIER();
	polled = sm8750_poll(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CMD_OFF, SM8750_RCG_CMD_UPDATE, 0, 20000, &last);
	if (polled != 1) {
		if (polled == 0)
			SM8750_LOG("SM8750 USB: RCG update did not finish, CMD", last);
		if (forced)
			sm8750_rcg_force(offset, 0);
		return polled == 0 ? SM8750_ERR_RCG_TIMEOUT : SM8750_ERR_BOUNDS;
	}
	error = sm8750_read(sm8750.gcc, sm8750.gcc_size, offset + SM8750_RCG_CFG_OFF, &back);
	if (error || (back & SM8750_RCG_CFG_MASK) != want) {
		SM8750_LOG("SM8750 USB: RCG CFG after update, wanted, read", ((uint64_t)want << 32) | back);
		if (forced)
			sm8750_rcg_force(offset, 0);
		return SM8750_ERR_RCG_READBACK;
	}
	if (forced)
		sm8750_rcg_force(offset, 0);
	SM8750_LOG(what, back);
	return SM8750_OK;
}

struct sm8750_branch {
	uint32_t offset;
	int wait_halt;
};

/* cfg_noc, aggre, master, sleep, mock UTMI: the order the older Qualcomm recipes use (bus, master, sleep, utmi). */
static const struct sm8750_branch sm8750_branches[] = {
	{ SM8750_GCC_CFG_NOC_USB3_PRIM_AXI_CLK, 0 },      /* (BRANCH_HALT_VOTED: no halt bit) */
	{ SM8750_GCC_AGGRE_USB3_PRIM_AXI_CLK, 0 },        /* (BRANCH_HALT_VOTED) */
	{ SM8750_GCC_USB30_PRIM_MASTER_CLK, 1 },
	{ SM8750_GCC_USB30_PRIM_SLEEP_CLK, 1 },
	{ SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK, 1 },
};

static int sm8750_branches_on(void)
{
	uint32_t i, was = 0, bad = 0, last = 0;
	int error;

	for (i = 0; i < sizeof(sm8750_branches) / sizeof(sm8750_branches[0]); i++) {
		const struct sm8750_branch *branch = &sm8750_branches[i];
		uint64_t at = (uint64_t)sm8750.gcc + branch->offset;

		error = sm8750_read(sm8750.gcc, sm8750.gcc_size, branch->offset, &was);
		if (error) {
			return error;
		}
		if (!(was & SM8750_BRANCH_ENABLE)) {
			error = sm8750_update(sm8750.gcc, sm8750.gcc_size, branch->offset, 0, SM8750_BRANCH_ENABLE, &was, &bad);
			if (error) {
				SM8750_LOG("SM8750 USB: clock gate did not read back on, gate", at);
				SM8750_LOG("  read", bad);
				return SM8750_ERR_CLK_READBACK;
			}
			sm8750.branch_owned |= 1u << i;
		}
		if (branch->wait_halt) {
			switch (sm8750_poll(sm8750.gcc, sm8750.gcc_size, branch->offset, SM8750_BRANCH_HALTED, 0, 10000, &last)) {
			case 1:
				break;
			case 0:
				SM8750_LOG("SM8750 USB: clock gate stayed halted, gate", at);
				SM8750_LOG("  read", last);
				return SM8750_ERR_CLK_TIMEOUT;
			default:
				return SM8750_ERR_BOUNDS;
			}
		}
		SM8750_LOG("SM8750 USB: clock gate on, gate", at);
	}
	return SM8750_OK;
}

static int sm8750_phy_reset(void)
{
	uint32_t was = 0, bad = 0;
	int error = sm8750_touch(sm8750.phy, sm8750.phy_size, SM8750_M31_HS_PHY_CTRL_COMMON0,
	                         "SM8750 USB: no answer from the M31 eUSB2 PHY at", NULL);

	if (error) {
		return error;
	}
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_QUSB2PHY_PRIM_BCR, 0, SM8750_BCR_ASSERT, &was, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: M31 PHY reset assert did not read back, read", bad);
		return SM8750_ERR_RESET;
	}
	sm8750.phy_reset_asserted = 1;
	SM8750_WAIT_US(5);                        /* (the driver's udelay(5) between assert and deassert) */
	error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_QUSB2PHY_PRIM_BCR, SM8750_BCR_ASSERT, 0, NULL, &bad);
	if (error) {
		SM8750_LOG("SM8750 USB: M31 PHY reset deassert did not read back, read", bad);
		return SM8750_ERR_RESET;
	}
	sm8750.phy_reset_asserted = 0;
	sm8750.phy_owned = 1;
	SM8750_LOG("SM8750 USB: M31 eUSB2 PHY reset pulsed 5 us, GCC BCR", (uint64_t)sm8750.gcc + SM8750_GCC_QUSB2PHY_PRIM_BCR);
	return SM8750_OK;
}

/* SETUP, FSEL, OVERRIDE and RESET tables of the M31 driver, in its order; one read-modify-write and readback each. */
struct sm8750_phy_op {
	uint32_t offset, clear, set;
};

static const struct sm8750_phy_op sm8750_m31_init[] = {
	/* setup */
	{ SM8750_M31_CFG0, 0, SM8750_M31_UTMI_PHY_CMN_CTRL_OVERRIDE },
	{ SM8750_M31_UTMI_CTRL5, 0, SM8750_M31_POR },
	{ SM8750_M31_HS_PHY_CTRL_COMMON0, 0, SM8750_M31_PHY_ENABLE },
	{ SM8750_M31_CFG1, SM8750_M31_PLL_EN, 0 },
	{ SM8750_M31_FSEL_SEL, 0, SM8750_M31_FSEL_SEL_BIT },
	/* frequency select 38.4 MHz */
	{ SM8750_M31_HS_PHY_CTRL_COMMON0, SM8750_M31_FSEL_MASK, SM8750_M31_FSEL_38_4_MHZ },
	/* override */
	{ SM8750_M31_XCFGI_39_32, SM8750_M31_HSTX_PE_MASK, 0 },
	{ SM8750_M31_XCFGI_71_64, SM8750_M31_HSTX_SWING_MASK, 7u << 0 },
	{ SM8750_M31_XCFGI_31_24, SM8750_M31_HSTX_SLEW_MASK, 0 },
	{ SM8750_M31_XCFGI_7_0, SM8750_M31_PLL_LOCK_TIME_MASK, 0 },
	/* reset (the driver's reset sequence: these are the values that leave it running) */
	{ SM8750_M31_HS_PHY_CTRL2, 0, SM8750_M31_USB2_SUSPEND_N_SEL },
	{ SM8750_M31_HS_PHY_CTRL2, 0, SM8750_M31_USB2_SUSPEND_N },
	{ SM8750_M31_UTMI_CTRL0, 0, SM8750_M31_SLEEPM },
	{ SM8750_M31_HS_PHY_CTRL_COMMON0, 0, SM8750_M31_SIDDQ_SEL },
	{ SM8750_M31_HS_PHY_CTRL_COMMON0, SM8750_M31_SIDDQ, 0 },
	{ SM8750_M31_UTMI_CTRL5, SM8750_M31_POR, 0 },
	{ SM8750_M31_HS_PHY_CTRL2, SM8750_M31_USB2_SUSPEND_N_SEL, 0 },
	{ SM8750_M31_CFG0, SM8750_M31_UTMI_PHY_CMN_CTRL_OVERRIDE, 0 },
};

static int sm8750_phy_program(void)
{
	uint32_t i, bad = 0, back = 0;
	int error;

	for (i = 0; i < sizeof(sm8750_m31_init) / sizeof(sm8750_m31_init[0]); i++) {
		const struct sm8750_phy_op *op = &sm8750_m31_init[i];

		error = sm8750_update(sm8750.phy, sm8750.phy_size, op->offset, op->clear, op->set, NULL, &bad);
		if (error) {
			SM8750_LOG("SM8750 USB: M31 PHY readback failed, offset", op->offset);
			SM8750_LOG("  write: clear bits, set bits", ((uint64_t)op->clear << 32) | op->set);
			SM8750_LOG("  read back", bad);
			return SM8750_ERR_PHY_READBACK;
		}
	}
	/* final state: PHY enabled, SIDDQ_SEL, FSEL 38.4 MHz, no SIDDQ */
	error = sm8750_read(sm8750.phy, sm8750.phy_size, SM8750_M31_HS_PHY_CTRL_COMMON0, &back);
	if (error) {
		return error;
	}
	if ((back & 0x77u) != 0x63u) {
		SM8750_LOG("SM8750 USB: M31 PHY COMMON0 final value, wanted 0x63, read", back);
		return SM8750_ERR_PHY_READBACK;
	}
	SM8750_LOG("SM8750 USB: M31 eUSB2 PHY initialized, COMMON0", back);
	return SM8750_OK;
}

static int sm8750_wrapper_config(void)
{
	const uint32_t q = SM8750_DWC3_QSCRATCH;
	uint32_t bad = 0;
	int error = sm8750_touch(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_GENERAL_CFG,
	                         "SM8750 USB: no answer from the DWC3 wrapper at", NULL);
	if (error) {
		return error;
	}
	/* PIPE clock off, select UTMI as PIPE clock, then let it run (dwc3-qcom.c, dwc3_qcom_select_utmi_clk) */
	error = sm8750_update(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_GENERAL_CFG, 0,
	                      SM8750_QSCRATCH_PIPE_UTMI_CLK_DIS, NULL, &bad);
	if (!error) {
		SM8750_WAIT_US(200);
		error = sm8750_update(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_GENERAL_CFG, 0,
		                      SM8750_QSCRATCH_PIPE_UTMI_CLK_SEL | SM8750_QSCRATCH_PIPE3_PHYSTATUS_SW, NULL, &bad);
	}
	if (!error) {
		SM8750_WAIT_US(200);
		error = sm8750_update(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_GENERAL_CFG,
		                      SM8750_QSCRATCH_PIPE_UTMI_CLK_DIS, 0, NULL, &bad);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: QSCRATCH GENERAL_CFG readback failed, read", bad);
		return SM8750_ERR_WRAPPER;
	}
	/* session valid forced: the USB2 PHY and the cable are there, and no Type-C stack tells the controller */
	error = sm8750_update(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_SS_PHY_CTRL, 0,
	                      SM8750_QSCRATCH_LANE0_PWR_PRESENT, NULL, &bad);
	if (!error) {
		error = sm8750_update(sm8750.dwc3, sm8750.dwc3_size, q + SM8750_QSCRATCH_HS_PHY_CTRL, 0,
		                      SM8750_QSCRATCH_UTMI_OTG_VBUS_VALID | SM8750_QSCRATCH_SW_SESSVLD_SEL, NULL, &bad);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: QSCRATCH PHY control readback failed, read", bad);
		return SM8750_ERR_WRAPPER;
	}
	SM8750_LOG("SM8750 USB: DWC3 wrapper on UTMI PIPE clock, session forced valid", (uint64_t)sm8750.dwc3 + q);
	return SM8750_OK;
}

/* --- SPMI: the PMIC arbiter and the eUSB2 repeater wired to the M31 PHY ------------------------------------------- */
/* Everything here follows Linux drivers/spmi/spmi-pmic-arb.c (v7: core VERSION 0x70020000, APID map at core+0x2000,
 * owner table at cnfg+4*apid, read/write channel at chnls+0x1000*apid, observer channel at obsrvr+0x20*apid, command
 * (opcode << 27) | (low address byte << 4) | byte count) and phy-qcom-eusb2-repeater.c. Only the repeater's own
 * 256-byte window is touched. When the repeater is already on and OK nothing is written. If SPMI cannot be read at all,
 * the repeater is left as the bootloader set it and the port still comes up (a boot where the bootloader did not use USB
 * then has no repeater, and the log says why); once read as not up, a failed initialisation is an error of the port. */
/* --- RPMh: the USB LDOs the M31 PHY and the eUSB2 repeater are supplied from ------------------------------------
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
	uint32_t ppid = ((s->sid & 0xfu) << 8) | ((s->reg_base >> 8) & 0xffu), apid = 0, i, waited;
	uint8_t status = 0, ctl = 0, back = 0;
	int error;

	error = sm8750_spmi_apid(s, ppid, &apid);
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater could not be read (SPMI APID), left as the bootloader set it; error code",
		           (uint32_t)error);
		return SM8750_OK;
	}
	error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater status could not be read over SPMI, left as the bootloader set it; error code",
		           (uint32_t)error);
		return SM8750_OK;
	}
#if SM8750_USB_DIAG
	/* test-only: put the repeater back to unenabled so the write / tune / clear / poll branch runs here */
	SM8750_LOG("SM8750 USB: DIAG forcing eUSB2 repeater off, EN_CTL1|STATUS", ((uint64_t)ctl << 8) | status);
	error = sm8750_repeater_write(s, apid, SM8750_RPTR_EN_CTL1, 0);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: DIAG forcing the eUSB2 repeater off failed, error code", (uint32_t)error);
		return error;
	}
	SM8750_LOG("SM8750 USB: DIAG eUSB2 repeater forced off, EN_CTL1|STATUS", ((uint64_t)ctl << 8) | status);
#endif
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

static void sm8750_rcg_restore(uint32_t offset, uint32_t saved)
{
	uint32_t now = SM8750_READ32((uint64_t)sm8750.gcc + offset + SM8750_RCG_CFG_OFF);

	SM8750_WRITE32((uint64_t)sm8750.gcc + offset + SM8750_RCG_CFG_OFF,
	               (now & ~SM8750_RCG_CFG_MASK) | (saved & SM8750_RCG_CFG_MASK));
	SM8750_BARRIER();
	SM8750_WRITE32((uint64_t)sm8750.gcc + offset, SM8750_READ32((uint64_t)sm8750.gcc + offset) | SM8750_RCG_CMD_UPDATE);
	SM8750_BARRIER();
}

/* --- what goes back when a step fails ------------------------------------------------------------------------- */
static void sm8750_rollback(int error)
{
	uint32_t was = 0, bad = 0, last = 0, i;

	SM8750_LOG("SM8750 USB: rolling back, error code", (uint32_t)error);
	if (sm8750.phy_owned || sm8750.phy_reset_asserted) {
		if (sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_QUSB2PHY_PRIM_BCR, 0, SM8750_BCR_ASSERT, NULL, &bad))
			SM8750_LOG("SM8750 USB: rollback could not hold the M31 PHY in reset, read", bad);
		else
			SM8750_LOG("SM8750 USB: rollback held the M31 PHY in reset, GCC BCR", (uint64_t)sm8750.gcc + SM8750_GCC_QUSB2PHY_PRIM_BCR);
		sm8750.phy_reset_asserted = 1;
		sm8750.phy_owned = 0;
	}
	for (i = 0; i < sizeof(sm8750_branches) / sizeof(sm8750_branches[0]); i++) {
		if (!(sm8750.branch_owned & (1u << i)))
			continue;
		if (sm8750_update(sm8750.gcc, sm8750.gcc_size, sm8750_branches[i].offset, SM8750_BRANCH_ENABLE, 0, NULL, &bad))
			SM8750_LOG("SM8750 USB: rollback could not gate a clock, read", bad);
		else
			SM8750_LOG("SM8750 USB: rollback gated clock, gate", (uint64_t)sm8750.gcc + sm8750_branches[i].offset);
	}
	sm8750.branch_owned = 0;
	if (sm8750.master_changed) {
		sm8750_rcg_restore(SM8750_GCC_USB30_PRIM_MASTER_CLK_SRC, sm8750.master_saved);
		SM8750_LOG("SM8750 USB: rollback restored master RCG CFG", sm8750.master_saved & SM8750_RCG_CFG_MASK);
		sm8750.master_changed = 0;
	}
	if (sm8750.utmi_changed) {
		sm8750_rcg_restore(SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK_SRC, sm8750.utmi_saved);
		SM8750_LOG("SM8750 USB: rollback restored UTMI RCG CFG", sm8750.utmi_saved & SM8750_RCG_CFG_MASK);
		sm8750.utmi_changed = 0;
	}
	if (sm8750.gdsc_owned) {
		sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, 0, SM8750_GDSC_SW_COLLAPSE, &was, &bad);
		if (sm8750_poll(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, SM8750_GDSC_CFG_POWER_DOWN,
		                SM8750_GDSC_CFG_POWER_DOWN, 5000, &last) == 1)
			SM8750_LOG("SM8750 USB: rollback powered the USB30 GDSC down, CFG_GDSCR", last);
		else
			SM8750_LOG("SM8750 USB: rollback could not power the USB30 GDSC down, CFG_GDSCR", last);
		sm8750.gdsc_owned = 0;
	}
	if (sm8750.tcsr_owned) {
		sm8750_update(sm8750.tcsr, sm8750.tcsr_size, SM8750_TCSR_USB2_CLKREF_EN, SM8750_TCSR_ENABLE, 0, NULL, &bad);
		SM8750_LOG("SM8750 USB: rollback gated the TCSRCC USB2 reference clock at",
		           (uint64_t)sm8750.tcsr + SM8750_TCSR_USB2_CLKREF_EN);
		sm8750.tcsr_owned = 0;
	}
	sm8750.ready = 0;
}

/* --- what the rest of OpenDuet calls -------------------------------------------------------------------------- */
/* Brings the PHY, its clocks and the wrapper up, or fails with a code (enum sm8750_usb_status) after putting back what
 * it changed. Calling it again once up returns SM8750_OK and touches nothing. */
static int sm8750_usb_bringup(const struct sm8750_usb *cfg, const struct sm8750_spmi *spmi, uint64_t dwc3,
                             uint64_t dwc3_size)
{
	int error;

	if (sm8750.ready) {
		return SM8750_OK;
	}
	if (!cfg || !dwc3 || (cfg->flags & ~(SM8750_FLAG_REPEATER | SM8750_FLAG_SPMI))) {
		return SM8750_ERR_ARG;
	}
	sm8750.has_spmi = 0;
	if (cfg->flags & SM8750_FLAG_SPMI) {
		error = sm8750_spmi_validate(spmi);
		if (error) {
			return error;
		}
		sm8750.spmi = *spmi;
		sm8750.has_spmi = 1;
	}
	sm8750.gcc = (uint32_t)cfg->gcc;
	sm8750.tcsr = (uint32_t)cfg->tcsr;
	sm8750.phy = (uint32_t)cfg->phy;
	sm8750.dwc3 = (uint32_t)dwc3;
	sm8750.gcc_size = cfg->gcc_size;
	sm8750.tcsr_size = cfg->tcsr_size;
	sm8750.phy_size = cfg->phy_size;
	sm8750.dwc3_size = dwc3_size;
	sm8750.flags = cfg->flags;
	sm8750.gdsc_owned = sm8750.tcsr_owned = sm8750.phy_reset_asserted = sm8750.phy_owned = 0;
	sm8750.branch_owned = 0;
	sm8750.master_changed = sm8750.utmi_changed = 0;
	if (cfg->gcc > 0xffffffffULL || cfg->tcsr > 0xffffffffULL || cfg->phy > 0xffffffffULL || dwc3 > 0xffffffffULL ||
	    cfg->gcc < 0x1000u || cfg->tcsr < 0x1000u || cfg->phy < 0x1000u || dwc3 < 0x1000u ||
	    ((cfg->gcc | cfg->tcsr | cfg->phy | (uint32_t)dwc3) & 3u) ||
	    cfg->gcc_size < SM8750_GCC_LEAST || cfg->tcsr_size < SM8750_TCSR_LEAST || cfg->phy_size < SM8750_M31_LEAST ||
	    dwc3_size < SM8750_DWC3_LEAST) {
		SM8750_LOG("SM8750 USB: configuration is not SM8750's (bad address or size)", 0);
		return SM8750_ERR_ARG;
	}
	SM8750_LOG("SM8750 USB: GCC", sm8750.gcc);
	SM8750_LOG("SM8750 USB: TCSRCC", sm8750.tcsr);
	SM8750_LOG("SM8750 USB: M31 eUSB2 PHY", sm8750.phy);
	SM8750_LOG("SM8750 USB: DWC3", sm8750.dwc3);
	if (sm8750.flags & SM8750_FLAG_REPEATER) {
		if (sm8750.has_spmi) {
			SM8750_LOG("SM8750 USB: eUSB2 repeater on SPMI is in the recipe; its status is read and it is enabled only if "
			           "not already up", 1);
		} else {
			SM8750_LOG("SM8750 USB: eUSB2 repeater is in the phone's tree; this recipe has no SPMI block, it stays as "
			           "the bootloader set it", 1);
		}
	} else {
		SM8750_LOG("SM8750 USB: no eUSB2 repeater in the phone's tree; USB 2 may not reach the connector", 0);
	}
	error = sm8750_clkref_on();
	if (!error)
		error = sm8750_gdsc_on();
	if (!error)
		error = sm8750_core_reset();
	if (!error)
		error = sm8750_rcg_set(SM8750_GCC_USB30_PRIM_MASTER_CLK_SRC, SM8750_RCG_MASTER_CFG, &sm8750.master_saved,
		                       &sm8750.master_changed, "SM8750 USB: USB30 master clock source CFG (200 MHz)");
	if (!error)
		error = sm8750_rcg_set(SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK_SRC, SM8750_RCG_UTMI_CFG, &sm8750.utmi_saved,
		                       &sm8750.utmi_changed, "SM8750 USB: mock UTMI clock source CFG (19.2 MHz)");
	if (!error)
		error = sm8750_branches_on();
	if (!error)
		error = sm8750_rpmh_usb_power();
	if (!error && sm8750.has_spmi)
		error = sm8750_repeater_ensure(&sm8750.spmi);
	if (!error)
		error = sm8750_phy_reset();
	if (!error)
		error = sm8750_phy_program();
	if (!error)
		error = sm8750_wrapper_config();
	if (error) {
		SM8750_LOG("SM8750 USB: bring-up failed, error code", (uint32_t)error);
		sm8750_rollback(error);
		return error;
	}
	sm8750.ready = 1;
	SM8750_LOG("SM8750 USB: PHY, clocks and wrapper up: device mode may start", sm8750.phy);
	return SM8750_OK;
}

/* Takes the port back down after bring-up: PHY in reset, the gates and GDSC this module turned on off again. What the
 * bootloader had on before this module touched it is left as it was. Not called when OpenDuet merely stops the
 * controller for the kernel: the PHY then stays up for the next usb_start_ex. */
#ifndef SM8750_USB_HOST_TEST
__attribute__((unused))           /* (the port keeps the PHY up between starts; tests and a power policy call this) */
#endif
static void sm8750_usb_shutdown(void)
{
	uint32_t was = 0, bad = 0, last = 0, i;

	if (!sm8750.ready) {
		return;
	}
	SM8750_LOG("SM8750 USB: taking the port down", sm8750.phy);
	if (sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_QUSB2PHY_PRIM_BCR, 0, SM8750_BCR_ASSERT, NULL, &bad))
		SM8750_LOG("SM8750 USB: shutdown could not reset the M31 PHY, read", bad);
	else
		sm8750.phy_reset_asserted = 1;
	for (i = 0; i < sizeof(sm8750_branches) / sizeof(sm8750_branches[0]); i++) {
		if (!(sm8750.branch_owned & (1u << i)))
			continue;
		if (!sm8750_update(sm8750.gcc, sm8750.gcc_size, sm8750_branches[i].offset, SM8750_BRANCH_ENABLE, 0, NULL, &bad))
			SM8750_LOG("SM8750 USB: shutdown gated clock, gate", (uint64_t)sm8750.gcc + sm8750_branches[i].offset);
	}
	sm8750.branch_owned = 0;
	if (sm8750.gdsc_owned) {
		sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, 0, SM8750_GDSC_SW_COLLAPSE, &was, &bad);
		if (sm8750_poll(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, SM8750_GDSC_CFG_POWER_DOWN,
		                SM8750_GDSC_CFG_POWER_DOWN, 5000, &last) == 1)
			SM8750_LOG("SM8750 USB: shutdown powered the USB30 GDSC down, CFG_GDSCR", last);
		sm8750.gdsc_owned = 0;
	}
	if (sm8750.tcsr_owned) {
		sm8750_update(sm8750.tcsr, sm8750.tcsr_size, SM8750_TCSR_USB2_CLKREF_EN, SM8750_TCSR_ENABLE, 0, NULL, &bad);
		sm8750.tcsr_owned = 0;
	}
	if (sm8750.master_changed) {
		sm8750_rcg_restore(SM8750_GCC_USB30_PRIM_MASTER_CLK_SRC, sm8750.master_saved);
		sm8750.master_changed = 0;
	}
	if (sm8750.utmi_changed) {
		sm8750_rcg_restore(SM8750_GCC_USB30_PRIM_MOCK_UTMI_CLK_SRC, sm8750.utmi_saved);
		sm8750.utmi_changed = 0;
	}
	sm8750.phy_owned = 0;
	sm8750.ready = 0;
}
