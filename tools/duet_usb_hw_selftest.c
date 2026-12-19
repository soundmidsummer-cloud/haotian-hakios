/*
 * Host-side selftest for OpenDuet's USB hardware chain (Platform/OpenDuet/DuetUsbHw.c), no phone needed.
 *
 * A sparse model of the SPMI v7 arbiter sits behind usb_rd32/usb_wr32. It answers the PPID lookup, completes
 * every command and records the (register, value) pairs usb_repeater_init() writes into the PMIH010x eUSB2
 * repeater. The fixture is haotian's own DTB (H-147): qcom,param-override-seq = 96 bytes = 24 u32 = 12
 * (value, register) pairs covering 0x50..0x5b. Before H-147 the 16-u32 buffer truncated that sequence and
 * the last four tuning registers were never programmed; this test catches that directly.
 *
 * Build (native): cc -O1 -Wall -Wextra -Werror -Wno-unused-function -fno-builtin -ffreestanding \
 *                    -I upstream/bootloader/Platform/OpenDuet tools/duet_usb_hw_selftest.c -o test-duet-usb-hw
 * Build (wasm32): clang --target=wasm32 -nostdlib ... -DDUET_WASM ... (see scripts/test-duet-usb-hw.sh)
 * Exit code 0 = all checks passed; otherwise the number of the failed check (also written to the log).
 */

#include <stdint.h>
#include <stddef.h>

#define DUET_USB_HW_TEST 1

/* helpers DuetUsbHw.c expects from OpenDuet.c */
static int cstrlen(const char *s)
{
	int n = 0;
	while (s[n]) {
		n++;
	}
	return n;
}

static int bytes_same(const void *a, const void *b, size_t n)
{
	const unsigned char *x = (const unsigned char *)a, *y = (const unsigned char *)b;
	for (size_t i = 0; i < n; i++) {
		if (x[i] != y[i]) {
			return 0;
		}
	}
	return 1;
}

static void *memset(void *p, int value, size_t n)
{
	unsigned char *d = (unsigned char *)p;
	for (size_t i = 0; i < n; i++) {
		d[i] = (unsigned char)value;
	}
	return p;
}

/* --- sparse SPMI arbiter / PMIC repeater model --------------------------------------------------------------- */
#define USB_SPMI_CORE       0x0c400000ULL
#define USB_SPMI_CNFG       0x0c42d000ULL
#define USB_SPMI_OBSRVR     0x0c440000ULL
#define USB_SPMI_CHNLS      0x0c500000ULL
#define MODEL_APID          5u
#define MODEL_CHANNELS      64u
#define MODEL_CHN           (USB_SPMI_CHNLS + 0x1000ULL * MODEL_APID)
#define MODEL_OBS           (USB_SPMI_OBSRVR + 0x20ULL * MODEL_APID)
#define MAX_SPMI_WRITES     128

static struct {
	uint8_t reg;
	uint8_t value;
} spmi_writes[MAX_SPMI_WRITES];
static int spmi_write_count;
static uint32_t pending_data;
static int pending_done;
static uint32_t model_status = 0x80u, status_reads;
/* Generic MMIO read-back model for the clock/PHY registers (usb_phy_rmw verifies its writes).
 * dwc3_model is the DWC3 register file usb_dwc3_core_init() maps through usb_hw.dwc3_base (H-151). */
static uint32_t mmio[4096];
static uint32_t dwc3_model[0x4000];   /* covers DWC3 offsets through DEPCMD(n) at 0xc84c */

static void model_write(uint64_t addr, uint32_t value)
{
	mmio[(addr >> 2) & 4095u] = value;
	if (addr == MODEL_CHN + 0x10u) {
		pending_data = value;
	}
	if (addr == MODEL_CHN + 0x00u || addr == MODEL_OBS + 0x00u) {
		if (addr == MODEL_CHN + 0x00u && spmi_write_count < MAX_SPMI_WRITES) {
			spmi_writes[spmi_write_count].reg = (uint8_t)(value >> 4);
			spmi_writes[spmi_write_count].value = (uint8_t)pending_data;
			spmi_write_count++;
		}
		pending_done = 1;
	}
}

static uint32_t model_read(uint64_t addr)
{
	if (addr == USB_SPMI_CORE) {
		return 0x70010000u;                  /* SPMI arbiter v7 */
	}
	if (addr == USB_SPMI_CORE + 0x04u) {
		return MODEL_CHANNELS;
	}
	if (addr >= USB_SPMI_CORE + 0x2000u && addr < USB_SPMI_CORE + 0x2000u + 4u * MODEL_CHANNELS) {
		uint32_t n = (uint32_t)((addr - (USB_SPMI_CORE + 0x2000u)) / 4u);
		return n == MODEL_APID ? (0x7fdu << 8) : 0u;   /* PPID 7 << 8 | 0xfd */
	}
	if (addr >= USB_SPMI_CNFG && addr < USB_SPMI_CNFG + 4u * MODEL_CHANNELS) {
		return 0u;                           /* EE 0 owns every channel */
	}
	if (addr == MODEL_CHN + 0x08u || addr == MODEL_OBS + 0x08u) {
		if (pending_done) {
			pending_done = 0;
			return 1u;                       /* DONE, no FAILURE/DENIED/DROPPED */
		}
		return 0u;                           /* idle */
	}
	if (addr == MODEL_OBS + 0x18u) {
		status_reads++;
		return model_status;                 /* RPTR_STATUS: repeater up */
	}
	return mmio[(addr >> 2) & 4095u];
}

static uint32_t usb_rd32(uint64_t address) { return model_read(address); }
static void usb_wr32(uint64_t address, uint32_t value) { model_write(address, value); }
/* CSftRst (DWC3_DCTL bit 30) self-clears once the clocks synchronize; model that on the first delay. */
static void usb_udelay(uint32_t us) { (void)us; dwc3_model[0xc704u / 4u] &= ~(1u << 30); }
static void usb_dc_clean(const void *p, size_t n) { (void)p; (void)n; }
static void usb_dc_inv(void *p, size_t n) { (void)p; (void)n; }

#include "DuetUsbHw.c"

/* --- logging / checks ---------------------------------------------------------------------------------------- */
static char test_log[4096];
static int test_log_len;
static int test_fail;

static void log_s(const char *s)
{
	while (*s && test_log_len < (int)sizeof(test_log) - 1) {
		test_log[test_log_len++] = *s++;
	}
}

static void log_u(uint32_t v)
{
	char b[16];
	int n = 0;
	do {
		b[n++] = (char)('0' + (v % 10));
		v /= 10;
	} while (v);
	while (n) {
		log_s(" ");
		test_log[test_log_len - 1] = b[--n];
	}
}

#define CHECK(cond, what) do { \
	if (!(cond)) { \
		log_s("FAIL: "); log_s(what); log_s(" (line "); log_u((uint32_t)__LINE__); log_s(")\n"); \
		if (test_fail == 0) test_fail = (int)__LINE__; \
	} \
} while (0)

/* haotian's qcom,param-override-seq, device mode (H-147): (value, register) pairs, 0x50..0x5b */
static const uint32_t haotian_override[24] = {
	0x00, 0x50, 0x0e, 0x51, 0x05, 0x52, 0x07, 0x53, 0x03, 0x54, 0x03, 0x55,
	0x00, 0x56, 0x06, 0x57, 0x02, 0x58, 0x03, 0x59, 0x01, 0x5a, 0x02, 0x5b
};
static const uint8_t expected_tune[12] = {
	0x00, 0x0e, 0x05, 0x07, 0x03, 0x03, 0x00, 0x06, 0x02, 0x03, 0x01, 0x02
};

static int last_value(uint8_t reg, uint8_t *out)
{
	int found = 0;
	for (int i = 0; i < spmi_write_count; i++) {
		if (spmi_writes[i].reg == reg) {
			*out = spmi_writes[i].value;
			found = 1;
		}
	}
	return found;
}

static void test_main_body(void)
{
	uint32_t status = 0;
	uint8_t value = 0;
	int rc;

	CHECK(USB_OVERRIDE_MAX >= 24, "override buffer holds haotian's 24 u32");
	for (int i = 0; i < 24; i++) {
		usb_hw.overrides[i] = haotian_override[i];
	}
	usb_hw.override_count = 24;
	usb_hw.repeater_slave = 7;
	usb_hw.repeater_base = 0xfd00;

	rc = usb_repeater_init(&status);
	CHECK(rc == 0, "usb_repeater_init succeeds");
	CHECK((status & 0x80u) != 0, "RPTR_STATUS reports repeater up");
	CHECK(last_value(0x46, &value) && value == 0x80, "EN_CTL1 enables the repeater");
	CHECK(last_value(0xe8, &value) && value == 0, "device mode clears FORCE_EN_5");
	CHECK(last_value(0xed, &value) && value == 0, "device mode clears FORCE_VAL_5");
	for (int i = 0; i < 12; i++) {
		uint8_t reg = (uint8_t)(0x50u + (uint32_t)i);
		CHECK(last_value(reg, &value) && value == expected_tune[i],
		      "all 12 tuning registers 0x50..0x5b carry the DTB values");
	}
	CHECK(spmi_write_count >= 12 + 6, "no override pair was dropped");

	/* H-151: ABL leaves its fastboot gadget running (RUN_STOP=1) and KEEP_CONNECT set. The whole chain
	 * must assert CSftRst with RUN_STOP clear, so usb_dwc3_run() later produces the 0->1 soft-connect
	 * edge; otherwise the host never sees a connection (no PnP arrival event on H-150). */
	memset(dwc3_model, 0, sizeof(dwc3_model));
	dwc3_model[0xc704u / 4u] = (1u << 31) | (1u << 19);
	usb_hw.dwc3_base = (uint64_t)(uintptr_t)dwc3_model;
	usb_hw.hsphy_base = 0;
	model_status = 0x83u;
	status_reads = 0;
	rc = usb_hw_start();
	CHECK(rc == 0, "usb_hw_start succeeds with a modelled DWC3 register file (H-151)");
	CHECK(usb_start_rptr_status == model_status && status_reads == 1,
	      "H-152 diagnostic preserves raw RPTR_STATUS without extra reads");
	CHECK((dwc3_model[0xc704u / 4u] & (1u << 31)) == 0,
	      "CSftRst clears RUN_STOP left set by ABL (H-151)");
	CHECK((dwc3_model[0xc704u / 4u] & (0xfu << 5)) == 0,
	      "CSftRst write clears ULSTCHNGREQ (dctl_write_safe, H-151)");
}

int test_main(void)
{
	test_log_len = 0;
	test_fail = 0;
	test_main_body();
	if (test_fail == 0) {
		log_s("PASS: OpenDuet USB hardware/repeater selftest (12 override pairs)\n");
		return 0;
	}
	return test_fail;
}

int test_log_ptr(void) { return (int)(uintptr_t)test_log; }
int test_log_len_fn(void) { return test_log_len; }

#ifndef DUET_WASM
extern long write(int fd, const void *buf, unsigned long count);

int main(void)
{
	int rc = test_main();
	(void)write(1, test_log, (unsigned long)test_log_len);
	return rc;
}
#endif
