/*
 * Host-side selftest for OpenDuet's USB gadget and UEFI device protocol (Platform/OpenDuet/DuetUsbGadget.c).
 *
 * No hardware: a small model of the DWC3 controller sits behind usb_rd/usb_wr -- it completes endpoint commands,
 * copies control data out of TRBs, arms bulk OUT transfers and injects the events the real core would. The test
 * then plays the loader's part: descriptors from arch/arm64/boot/src/usb.c, one enumeration, SET_ADDRESS,
 * SET_CONFIGURATION, a fastboot-style bulk OUT receive and bulk IN send, a stall and a bus reset.
 *
 * Build (native):   cc -O1 -Wall -Wextra -Werror -fno-builtin -I upstream/bootloader/Platform/OpenDuet \
 *                      tools/duet_usb_selftest.c -o test-duet-usb && ./test-duet-usb
 * Build (wasm32):   clang --target=wasm32 -nostdlib -O1 -Wall -Wextra -Werror -fno-builtin \
 *                      -I upstream/bootloader/Platform/OpenDuet tools/duet_usb_selftest.c \
 *                      -Wl,--no-entry -Wl,--export=test_main -Wl,--export=test_log_ptr -Wl,--export=test_log_len \
 *                      -o test-duet-usb.wasm
 * Exit code 0 = all checks passed; otherwise the number of the failed check (also written to the log).
 */

#include <stdint.h>
#include <stddef.h>

typedef uint64_t efi_status;
typedef struct {
	uint32_t a;
	uint16_t b, c;
	uint8_t d[8];
} efi_guid;

#define EFI_ERR(n)              (0x8000000000000000ULL | (n))
#define EFI_SUCCESS             0
#define EFI_INVALID_PARAMETER   EFI_ERR(2)
#define EFI_UNSUPPORTED         EFI_ERR(3)
#define EFI_NOT_READY           EFI_ERR(6)
#define EFI_OUT_OF_RESOURCES    EFI_ERR(9)

enum { AllocateAnyPages, AllocateMaxAddress };
enum { EfiLoaderData };

/* DWC3 register offsets the gadget uses (same values as DuetUsbHw.c) */
#define DWC3_GEVNTCOUNT         0xc40c
#define DWC3_DCFG               0xc700
#define DWC3_DCTL               0xc704
#define DWC3_DEVTEN             0xc708
#define DWC3_DSTS               0xc70c
#define DWC3_DALEPENA           0xc720
#define DWC3_DEPCMDPAR2(n)      (0xc800 + (n) * 0x10)
#define DWC3_DEPCMDPAR1(n)      (0xc804 + (n) * 0x10)
#define DWC3_DEPCMDPAR0(n)      (0xc808 + (n) * 0x10)
#define DWC3_DEPCMD(n)          (0xc80c + (n) * 0x10)

/* functions the gadget expects from OpenDuet / DuetUsbHw.c; implemented below */
static uint32_t usb_rd(uint32_t offset);
static void usb_wr(uint32_t offset, uint32_t value);
static void usb_udelay(uint32_t us);
static void usb_dc_clean(const void *p, size_t n);
static void usb_dc_inv(void *p, size_t n);
static int usb_hw_start(void);
static efi_status bs_allocate_pages(int how, int type, uint64_t pages, uint64_t *memory);
static efi_status bs_free_pages(uint64_t memory, uint64_t pages);
static efi_status bs_install_protocol_interface(void *h, const efi_guid *g, int t, void *i);
static void *memcpy(void *to, const void *from, size_t n);
static void *memset(void *to, int value, size_t n);

static uint8_t usb_events[4096] __attribute__((aligned(4096)));

static uint64_t mock_ticks;
#define CNTVCT_EL0 mock_ticks
#define CNTFRQ_EL0 19200000ULL
#define READ_SYSREG(name) (name)
static uint32_t usb_start_rptr_status = 0x83u;
static char diag_text[512];
static size_t diag_len;
static unsigned reg_writes;

static void con_fb_putc(char ch)
{
	if (diag_len < sizeof(diag_text)) {
		diag_text[diag_len++] = ch;
	}
}

#include "DuetUsbGadget.c"

/* ------------------------------------------------------------------------------------------------------------ */
/* logging                                                                                                      */
static char test_log[8192];
static int test_log_len;
static int test_fail;

static void log_s(const char *s)
{
	while (*s && test_log_len < (int)sizeof(test_log) - 1) {
		test_log[test_log_len++] = *s++;
	}
}

static void log_dec(uint32_t v)
{
	char tmp[16];
	int n = 0;

	if (v == 0) {
		log_s("0");
		return;
	}
	while (v != 0) {
		tmp[n++] = (char)('0' + v % 10);
		v /= 10;
	}
	while (n > 0) {
		char c[2] = { tmp[--n], 0 };

		log_s(c);
	}
}

#define CHECK(cond, label) do { \
	if (!(cond)) { \
		log_s("FAIL #"); log_dec(__LINE__); log_s(": " label "\n"); test_fail = __LINE__; return -1; \
	} \
} while (0)

/* ------------------------------------------------------------------------------------------------------------ */
/* freestanding libc bits                                                                                      */
static void *memcpy(void *to, const void *from, size_t n)
{
	uint8_t *t = to;
	const uint8_t *f = from;

	while (n--) {
		*t++ = *f++;
	}
	return to;
}

static void *memset(void *to, int value, size_t n)
{
	uint8_t *t = to;

	while (n--) {
		*t++ = (uint8_t)value;
	}
	return to;
}

static int memcmp(const void *a, const void *b, size_t n)
{
	const uint8_t *x = a, *y = b;

	while (n--) {
		if (*x++ != *y++) {
			return x[-1] < y[-1] ? -1 : 1;
		}
	}
	return 0;
}

static uint64_t heap_top;
static uint8_t heap[256 * 1024] __attribute__((aligned(4096)));

static efi_status bs_allocate_pages(int how, int type, uint64_t pages, uint64_t *memory)
{
	uint64_t at;

	(void)how;
	(void)type;
	if (heap_top == 0) {
		heap_top = (uint64_t)(uintptr_t)heap;
	}
	at = heap_top;
	heap_top += pages * 4096;
	if (heap_top > (uint64_t)(uintptr_t)heap + sizeof(heap)) {
		return EFI_OUT_OF_RESOURCES;
	}
	*memory = at;
	return EFI_SUCCESS;
}

static efi_status bs_free_pages(uint64_t memory, uint64_t pages)
{
	(void)memory;
	(void)pages;
	return EFI_SUCCESS;
}

static int protocol_installed;
static efi_status bs_install_protocol_interface(void *h, const efi_guid *g, int t, void *i)
{
	(void)h;
	(void)g;
	(void)t;
	(void)i;
	protocol_installed = 1;
	return EFI_SUCCESS;
}

static int usb_hw_start(void)
{
	/* H-151: usb_dwc3_core_init() has cleared RUN_STOP during CSftRst. ABL leaves
	 * KEEP_CONNECT set; dwc3_gadget_run_stop(is_on=true) must clear it and raise RUN_STOP. */
	usb_wr(DWC3_DCTL, (1u << 19));
	return 0;
}

static void usb_udelay(uint32_t us)
{
	(void)us;
}

static void usb_dc_clean(const void *p, size_t n)
{
	(void)p;
	(void)n;
}

static void usb_dc_inv(void *p, size_t n)
{
	(void)p;
	(void)n;
}

/* ------------------------------------------------------------------------------------------------------------ */
/* a small DWC3 device-mode model                                                                               */
static uint32_t r_dcfg, r_dctl, r_dsts, r_dalepena, r_devten;
static uint32_t r_par[4][3];            /* [physical ep][PAR0, PAR1, PAR2] */
static uint32_t r_depcmd[4];
static uint32_t ev_tail, ev_pending;
static int setup_armed, host_setup_pending;
static int ep0_started, runstop_cleared_after_ep0;
static int runstop_connect_edge, keep_connect_after_run;
static uint8_t host_setup[8];
static uint8_t *setup_buf;
static struct usb_trb *setup_trb;
static int bulk_out_armed;
static uint8_t *bulk_out_buf;
static uint32_t bulk_out_len;
static struct usb_trb *bulk_out_trb;

static uint8_t host_in[4096];
static uint32_t host_in_len;
static uint8_t host_setup_log[512];
static uint32_t host_setup_log_len;

/* what the controller was programmed with */
struct epcfg {
	int set;
	uint32_t type, maxpacket, fifo, epnum, flags;
};
static struct epcfg epcfg[4];
static int depstartcfg_param = -1;
static int stall_count[4], clearstall_count[4], endtransfer_count[4];
static int ep0_setcfg_count;

static void queue_event(uint32_t raw)
{
	if (ev_pending + 4 > sizeof(usb_events)) {
		return;
	}
	*(uint32_t *)(usb_events + ev_tail) = raw;
	ev_tail = (ev_tail + 4) % (uint32_t)sizeof(usb_events);
	ev_pending += 4;
}

static uint32_t ep_event(uint32_t phys, uint32_t ev, uint32_t status)
{
	return (phys << 1) | (ev << 6) | (status << 12);
}

static void host_capture(const uint8_t *data, uint32_t n)
{
	if (host_in_len + n <= sizeof(host_in)) {
		memcpy(host_in + host_in_len, data, n);
		host_in_len += n;
	}
}

static void emulate_start(uint32_t phys, struct usb_trb *trb)
{
	uint32_t len = trb->size & 0xffffffu;
	uint32_t type = (trb->ctrl >> 4) & 0x3fu;
	uint8_t *buf = (uint8_t *)(uintptr_t)(((uint64_t)trb->bph << 32) | trb->bpl);

	if (phys == 0 && type == 2) {                   /* control SETUP */
		if (host_setup_pending) {
			memcpy(buf, host_setup, 8);
			host_setup_pending = 0;
			trb->size = 0;
			trb->ctrl &= ~1u;
			queue_event(ep_event(0, 1, 0x8));
		} else {
			setup_armed = 1;
			setup_buf = buf;
			setup_trb = trb;
		}
	} else if (phys == 1 && type == 5) {            /* control IN data */
		host_capture(buf, len);
		trb->size = 0;
		trb->ctrl &= ~1u;
		queue_event(ep_event(1, 1, 0x8));
	} else if ((phys == 0 || phys == 1) && (type == 3 || type == 4)) {   /* status stage */
		trb->size = 0;
		trb->ctrl &= ~1u;
		queue_event(ep_event(phys, 1, 0x8));
	} else if (phys == 2 && type == 1) {            /* bulk OUT: arm */
		bulk_out_armed = 1;
		bulk_out_buf = buf;
		bulk_out_len = len;
		bulk_out_trb = trb;
	} else if (phys == 3 && type == 1) {            /* bulk IN: complete at once */
		host_capture(buf, len);
		trb->size = 0;
		trb->ctrl &= ~1u;
		queue_event(ep_event(3, 1, 0x8));
	}
}

static void emulate_cmd(uint32_t phys, uint32_t cmd, uint32_t raw)
{
	uint32_t p0 = r_par[phys][0], p1 = r_par[phys][1];

	switch (cmd) {
	case USB_DEPCMD_SETEPCONFIG:
		epcfg[phys].set = 1;
		epcfg[phys].type = (p0 >> 1) & 0x3u;
		epcfg[phys].maxpacket = (p0 >> 3) & 0x7ffu;
		epcfg[phys].fifo = (p0 >> 17) & 0x1fu;
		epcfg[phys].epnum = (p1 >> 25) & 0x1fu;
		epcfg[phys].flags = p1 & 0xffffu;
		if (phys <= 1) {
			ep0_setcfg_count++;
		}
		break;
	case USB_DEPCMD_DEPSTARTCFG:
		depstartcfg_param = (int)((raw >> 16) & 0x7fu);
		break;
	case USB_DEPCMD_SETSTALL:
		stall_count[phys]++;
		break;
	case USB_DEPCMD_CLEARSTALL:
		clearstall_count[phys]++;
		break;
	case USB_DEPCMD_ENDTRANSFER:
		endtransfer_count[phys]++;
		break;
	case USB_DEPCMD_STARTTRANSFER: {
		uint64_t addr = ((uint64_t)p0 << 32) | p1;

		if (phys <= 1) {
			ep0_started = 1;
		}
		emulate_start(phys, (struct usb_trb *)(uintptr_t)addr);
		break;
	}
	default:
		break;
	}
}

static uint32_t usb_rd(uint32_t offset)
{
	if (offset == DWC3_GEVNTCOUNT) {
		return ev_pending;
	}
	if (offset == DWC3_DSTS) {
		/* DEVCTRLHLT reflects RUN_STOP being clear */
		return (r_dctl & (1u << 31)) != 0 ? (r_dsts & ~(1u << 22)) : (r_dsts | (1u << 22));
	}
	if (offset == DWC3_DCFG) {
		return r_dcfg;
	}
	if (offset == DWC3_DCTL) {
		return r_dctl;
	}
	if (offset == DWC3_DEVTEN) {
		return r_devten;
	}
	if (offset == DWC3_DALEPENA) {
		return r_dalepena;
	}
	if (offset >= 0xc80c && offset < 0xc84c && ((offset - 0xc80c) % 0x10) == 0) {
		return r_depcmd[(offset - 0xc80c) / 0x10];
	}
	return 0;
}

static void usb_wr(uint32_t offset, uint32_t value)
{
	reg_writes++;
	if (offset == DWC3_GEVNTCOUNT) {
		ev_pending = ev_pending >= value ? ev_pending - value : 0;
		return;
	}
	if (offset == DWC3_DCFG) {
		r_dcfg = value;
		return;
	}
	if (offset == DWC3_DCTL) {
		/* H-149: clearing RUN_STOP after EP0's setup TRB is armed strands that transfer */
		if (ep0_started && (value & (1u << 31)) == 0) {
			runstop_cleared_after_ep0 = 1;
		}
		/* H-151: the gadget start must raise RUN_STOP (soft-connect edge) and clear KEEP_CONNECT */
		if ((r_dctl & (1u << 31)) == 0 && (value & (1u << 31)) != 0) {
			runstop_connect_edge = 1;
			if ((value & (1u << 19)) != 0) {
				keep_connect_after_run = 1;
			}
		}
		r_dctl = value;
		return;
	}
	if (offset == DWC3_DEVTEN) {
		r_devten = value;
		return;
	}
	if (offset == DWC3_DALEPENA) {
		r_dalepena = value;
		return;
	}
	if (offset >= 0xc800 && offset < 0xc850) {
		uint32_t phys = (offset - 0xc800) / 0x10, sub = (offset - 0xc800) % 0x10;

		if (phys > 3) {
			return;
		}
		if (sub == 0x0) {
			r_par[phys][2] = value;
		} else if (sub == 0x4) {
			r_par[phys][1] = value;
		} else if (sub == 0x8) {
			r_par[phys][0] = value;
		} else if (sub == 0xc && (value & USB_DEPCMD_CMDACT) != 0) {
			uint32_t cmd = value & 0xfu;

			r_depcmd[phys] = (value & ~USB_DEPCMD_CMDACT) | (0x12u << 16);
			emulate_cmd(phys, cmd, value);
		}
	}
}

/* ------------------------------------------------------------------------------------------------------------ */
/* host side                                                                                                    */
static void reset_model(void)
{
	memset(&r_dcfg, 0, sizeof(r_dcfg));
	memset(r_par, 0, sizeof(r_par));
	memset(r_depcmd, 0, sizeof(r_depcmd));
	memset(epcfg, 0, sizeof(epcfg));
	memset(stall_count, 0, sizeof(stall_count));
	memset(clearstall_count, 0, sizeof(clearstall_count));
	memset(endtransfer_count, 0, sizeof(endtransfer_count));
	r_dctl = r_dsts = r_dalepena = r_devten = 0;
	ev_tail = ev_pending = 0;
	setup_armed = 0;
	host_setup_pending = 0;
	ep0_started = 0;
	runstop_cleared_after_ep0 = 0;
	runstop_connect_edge = 0;
	keep_connect_after_run = 0;
	bulk_out_armed = 0;
	host_in_len = 0;
	host_setup_log_len = 0;
	depstartcfg_param = -1;
	ep0_setcfg_count = 0;
	memset(usb_events, 0, sizeof(usb_events));
}

static void host_setup_packet(uint8_t bm, uint8_t req, uint16_t val, uint16_t idx, uint16_t len)
{
	uint8_t pkt[8] = { bm, req, (uint8_t)val, (uint8_t)(val >> 8), (uint8_t)idx, (uint8_t)(idx >> 8),
		(uint8_t)len, (uint8_t)(len >> 8) };

	if (host_setup_log_len + 8 <= sizeof(host_setup_log)) {
		memcpy(host_setup_log + host_setup_log_len, pkt, 8);
		host_setup_log_len += 8;
	}
	if (setup_armed) {
		memcpy(setup_buf, pkt, 8);
		setup_armed = 0;
		setup_trb->size = 0;
		setup_trb->ctrl &= ~1u;
		queue_event(ep_event(0, 1, 0x8));
	} else {
		memcpy(host_setup, pkt, 8);
		host_setup_pending = 1;
	}
}

/* XferNotReady(CONTROL_STATUS) on the endpoint the host sends the status stage to */
static void host_status(uint32_t phys)
{
	queue_event(ep_event(phys, 3, 2));
}

static void host_kick_bulk(uint32_t phys)
{
	queue_event(ep_event(phys, 3, 0));
}

static void host_bulk_out(const uint8_t *data, uint32_t len)
{
	uint32_t residual;

	if (!bulk_out_armed || len > bulk_out_len) {
		return;
	}
	memcpy(bulk_out_buf, data, len);
	residual = bulk_out_len - len;
	bulk_out_trb->size = (residual & 0xffffffu) | (0xeu << 28);    /* SHORT|IOC|LST */
	bulk_out_trb->ctrl &= ~1u;
	bulk_out_armed = 0;
	queue_event(ep_event(2, 1, 0xeu));
}

static void host_device_event(uint32_t type)
{
	queue_event(1u | (type << 8));
}

/* events the device side (loader) received */
struct got_event {
	uint32_t msg;
	uint32_t status, ep, bytes;
};
static struct got_event got[64];
static int got_count;

static void pump(int rounds)
{
	for (int i = 0; i < rounds; i++) {
		uint32_t msg = 0xffffffffu;
		uint64_t size = 0;
		usb_dev_event_data data;

		memset(&data, 0, sizeof(data));
		if (usb_duet_handle_event(&msg, &size, &data) != EFI_SUCCESS) {
			break;
		}
		if (msg == USB_EVT_NO_EVENT) {
			continue;
		}
		if (got_count < 64) {
			got[got_count].msg = msg;
			got[got_count].status = data.transfer.status;
			got[got_count].ep = data.transfer.endpoint_index;
			got[got_count].bytes = (uint32_t)data.transfer.bytes_completed;
			got_count++;
		}
	}
}

static int count_msg(uint32_t msg, uint32_t ep)
{
	int n = 0;

	for (int i = 0; i < got_count; i++) {
		if (got[i].msg == msg && (msg != USB_EVT_TRANSFER_NOTIFICATION || got[i].ep == ep)) {
			n++;
		}
	}
	return n;
}

/* the loader's descriptors (arch/arm64/boot/src/usb.c) */
static const uint8_t dev_desc[18] = { 18, 1, 0x10, 0x02, 0, 0, 0, 64, 0xd1, 0x18, 0x0d, 0xd0, 0x00, 0x01, 1, 2, 3, 1 };
static const uint8_t cfg_desc[32] = {
	9, 2, 32, 0, 1, 1, 0, 0x80, 0x50,
	9, 4, 0, 0, 2, 0xff, 0x42, 0x03, 4,
	7, 5, 0x81, 2, 0x00, 0x02, 0,
	7, 5, 0x01, 2, 0x00, 0x02, 0,
};
static const uint8_t qual_desc[10] = { 10, 6, 0x00, 0x02, 0xff, 0xff, 0xff, 64, 1, 0 };
static const uint8_t str0[4] = { 4, 3, 0x09, 0x04 };
static const uint8_t str_mfr[8] = { 8, 3, 'X', 0, 'N', 0, 'U', 0 };
static const uint8_t str_prod[20] = { 20, 3, 'x', 0, 'n', 0, 'u', 0, 'l', 0, 'o', 0, 'a', 0, 'd', 0, 'e', 0, 'r', 0 };

static void do_setup(uint8_t bm, uint8_t req, uint16_t val, uint16_t idx, uint16_t len)
{
	host_setup_packet(bm, req, val, idx, len);
	pump(12);
}

static void do_status(uint32_t phys)
{
	host_status(phys);
	pump(12);
}

/* ------------------------------------------------------------------------------------------------------------ */
static int test_main_body(void)
{
	static const void *strings[5] = { str0, str_mfr, str_prod, str_prod, str0 };
	static const void *descs[2] = { cfg_desc, cfg_desc };
	usb_dev_desc_set set;
	static uint8_t rxbuf[2048];
	static uint8_t txbuf[2048];
	static const char no_host[] =
	    "\nRUN DCTL 80000000 DSTS 00820001\nNOW DCTL 80000000 DSTS 008E0001"
	    "\nRPTR 00000083 EVT 00000000\nRST 00000000 CONN 00000000\nSETUP 00000000 LAST 00000000\n";

	mock_ticks = 123;
	diag_len = 0;
	reset_model();
	usb_duet_register();
	CHECK(protocol_installed == 1, "protocol registered");

	set.device_descriptor = dev_desc;
	set.descriptors = descs;
	set.ss_device_descriptor = NULL;
	set.ss_descriptors = NULL;
	set.device_qualifier = qual_desc;
	set.bos = NULL;
	set.string_count = 5;
	set.strings = strings;
	r_dsts = 0x820001;
	CHECK(usb_duet_start_ex(&set) == EFI_SUCCESS, "start for no-host case");
	unsigned before = reg_writes;
	r_dsts = 0x8e0001;
	mock_ticks += 5 * CNTFRQ_EL0 - 1;
	pump(1);
	CHECK(!diag_len, "no early framebuffer write");
	mock_ticks++;
	pump(8);
	CHECK(diag_len == sizeof(no_host) - 1 && !memcmp(diag_text, no_host, diag_len),
	      "one H-152 screen snapshot, raw DCTL/DSTS, repeater and zero events");
	CHECK(reg_writes == before && setup_armed && !got_count, "snapshot preserves registers, EP0 and queue");
	CHECK(usb_duet_stop() == EFI_SUCCESS, "stop after diagnostic");
	diag_len = 0;
	reset_model();
	CHECK(usb_duet_start_ex(&set) == EFI_SUCCESS, "start_ex");
	CHECK(setup_armed == 1, "setup TRB armed after start");
	CHECK(runstop_cleared_after_ep0 == 0, "RUN_STOP not cleared after EP0 setup TRB (H-149)");
	CHECK(runstop_connect_edge == 1, "RUN_STOP 0->1 soft-connect edge after EP0 (H-151)");
	CHECK(keep_connect_after_run == 0, "KEEP_CONNECT cleared on gadget start (H-151)");
	CHECK(depstartcfg_param == 0, "DEPSTARTCFG param 0 for ep0");
	CHECK(epcfg[0].set && epcfg[0].epnum == 0 && epcfg[0].type == 0 && epcfg[0].maxpacket == 64, "ep0 out cfg");
	CHECK(epcfg[1].set && epcfg[1].epnum == 1 && epcfg[1].type == 0 && epcfg[1].maxpacket == 64, "ep0 in cfg");
	CHECK(r_dalepena == 3u, "DALEPENA ep0 out/in");
	CHECK((r_devten & 0xf) == 0xf, "DEVTEN reset/connect/disconnect/link");
	CHECK((r_dcfg & 7u) == 0, "DCFG high speed");

	/* the host plugs in: connect done, USB reset, then SETUP packets */
	host_device_event(2);
	host_device_event(1);
	pump(8);
	CHECK(usb_diag.events == 2 && usb_diag.connects == 1 && usb_diag.resets == 1 && usb_diag.last == 0x101,
	      "new session counts connect/reset events before acknowledging them");
	CHECK(ep0_setcfg_count >= 2, "connect-done re-programs endpoint 0");
	CHECK((r_dcfg & (0x7fu << 3)) == 0, "address zero after reset");
	CHECK(setup_armed == 1, "setup TRB still armed after reset");

	/* GET_DESCRIPTOR(DEVICE, 64) */
	host_in_len = 0;
	do_setup(0x80, 6, 0x0100, 0, 64);
	CHECK(usb_diag.setups == 1, "one setup packet counted");
	CHECK(host_in_len == 18, "device descriptor length");
	CHECK(host_in[0] == 18 && host_in[1] == 1, "device descriptor header");
	CHECK(host_in[2] == 0x00 && host_in[3] == 0x02, "bcdUSB 2.00");
	CHECK(host_in[7] == 64, "bMaxPacketSize0 64");
	CHECK(host_in[8] == 0xd1 && host_in[9] == 0x18, "idVendor");
	do_status(0);
	CHECK(setup_armed == 1, "setup re-armed after control IN + status OUT");

	/* GET_DESCRIPTOR(CONFIGURATION, 9) then full */
	host_in_len = 0;
	do_setup(0x80, 6, 0x0200, 0, 9);
	CHECK(host_in_len == 9, "config header length");
	CHECK(host_in[1] == 2 && (host_in[2] | (host_in[3] << 8)) == 32, "config total length 32");
	do_status(0);
	host_in_len = 0;
	do_setup(0x80, 6, 0x0200, 0, 32);
	CHECK(host_in_len == 32, "config full length");
	CHECK(host_in[20] == 0x81 && host_in[27] == 0x01, "bulk IN 0x81 then bulk OUT 0x01");
	CHECK(host_in[21] == 2 && host_in[28] == 2, "bulk endpoint attributes");
	CHECK(host_in[22] == 0 && host_in[23] == 2 && host_in[29] == 0 && host_in[30] == 2, "bulk endpoints 512 bytes");
	do_status(0);

	/* GET_DESCRIPTOR(STRING 0) */
	host_in_len = 0;
	do_setup(0x80, 6, 0x0300, 0x0409, 4);
	CHECK(host_in_len == 4 && host_in[1] == 3 && host_in[2] == 0x09 && host_in[3] == 0x04, "langid string");
	do_status(0);

	/* GET_DESCRIPTOR(DEVICE_QUALIFIER) */
	host_in_len = 0;
	do_setup(0x80, 6, 0x0600, 0, 10);
	CHECK(host_in_len == 10 && host_in[1] == 6, "device qualifier");
	do_status(0);

	/* SET_ADDRESS(5) */
	do_setup(0x00, 5, 5, 0, 0);
	CHECK((r_dcfg & (0x7fu << 3)) == (5u << 3), "DCFG address 5");
	do_status(1);
	CHECK(setup_armed == 1, "setup re-armed after SET_ADDRESS status IN");

	/* SET_CONFIGURATION(1) -> Connected + bulk endpoints */
	do_setup(0x00, 9, 1, 0, 0);
	CHECK(depstartcfg_param == 2, "DEPSTARTCFG param 2 for bulk");
	CHECK(epcfg[2].set && epcfg[2].type == 2 && epcfg[2].maxpacket == 512 && epcfg[2].epnum == 2 && epcfg[2].fifo == 0,
	      "bulk OUT phys 2 config");
	CHECK(epcfg[3].set && epcfg[3].type == 2 && epcfg[3].maxpacket == 512 && epcfg[3].epnum == 3 && epcfg[3].fifo == 1,
	      "bulk IN phys 3 config");
	CHECK((r_dalepena & ((1u << 2) | (1u << 3))) == ((1u << 2) | (1u << 3)), "DALEPENA bulk pair");
	do_status(1);
	pump(8);
	CHECK(count_msg(USB_EVT_DEVICE_STATE_CHANGE, 0) == 1, "one Connected event");
	CHECK(got[got_count - 1].status == USB_STATE_CONNECTED || got[0].status == USB_STATE_CONNECTED, "Connected state");
	CHECK(setup_armed == 1, "setup re-armed after SET_CONFIGURATION");

	/* GET_CONFIGURATION */
	host_in_len = 0;
	do_setup(0x80, 8, 0, 0, 1);
	CHECK(host_in_len == 1 && host_in[0] == 1, "GET_CONFIGURATION = 1");
	do_status(0);

	/* GET_STATUS(device) */
	host_in_len = 0;
	do_setup(0x80, 0, 0, 0, 2);
	CHECK(host_in_len == 2 && host_in[0] == 0 && host_in[1] == 0, "GET_STATUS device zeros");
	do_status(0);

	/* bulk OUT: the loader queues a 511-byte receive; the host sends "getvar:board" */
	got_count = 0;
	memset(rxbuf, 0, sizeof(rxbuf));
	CHECK(usb_duet_send(0x01, 511, rxbuf) == EFI_SUCCESS, "send OUT queued");
	CHECK(bulk_out_armed == 0, "OUT waits for XferNotReady when the host has not asked yet");
	host_kick_bulk(2);
	pump(8);
	CHECK(bulk_out_armed == 1, "OUT transfer started on XferNotReady");
	host_bulk_out((const uint8_t *)"getvar:board", 12);
	pump(12);
	CHECK(got_count == 1, "one bulk OUT notification");
	CHECK(got[0].msg == USB_EVT_TRANSFER_NOTIFICATION && got[0].ep == 0x01, "OUT notification endpoint 0x01");
	CHECK(got[0].status == USB_XFER_STATUS_COMPLETE_OK && got[0].bytes == 12, "OUT completion OK 12 bytes");
	CHECK(memcmp(rxbuf, "getvar:board", 12) == 0, "OUT data landed in the loader's buffer");

	/* a second receive with the host kicking first (pending XferNotReady) */
	got_count = 0;
	host_kick_bulk(2);
	pump(6);
	CHECK(usb_duet_send(0x01, 511, rxbuf) == EFI_SUCCESS, "second OUT queued");
	CHECK(bulk_out_armed == 1, "second OUT started immediately from the pending XferNotReady");
	host_bulk_out((const uint8_t *)"getvar:result", 13);
	pump(12);
	CHECK(got_count == 1 && got[0].bytes == 13, "second OUT 13 bytes");

	/* bulk IN: the loader answers with 12 bytes */
	got_count = 0;
	host_in_len = 0;
	memcpy(txbuf, "DATA0000000c", 12);
	CHECK(usb_duet_send(0x81, 12, txbuf) == EFI_SUCCESS, "send IN queued");
	host_kick_bulk(3);
	pump(12);
	CHECK(host_in_len == 12 && memcmp(host_in, "DATA0000000c", 12) == 0, "host got the IN data");
	CHECK(got_count == 1 && got[0].ep == 0x81 && got[0].status == USB_XFER_STATUS_COMPLETE_OK && got[0].bytes == 12,
	      "IN notification endpoint 0x81 12 bytes");

	/* unsupported request stalls endpoint 0 and re-arms SETUP */
	do_setup(0xc0, 0x42, 0, 0, 0);
	CHECK(stall_count[0] >= 1, "SETSTALL on ep0 for an unsupported request");
	CHECK(setup_armed == 1, "setup re-armed after stall");

	/* endpoint HALT feature on the bulk IN endpoint */
	do_setup(0x02, 3, 0, 0x81, 0);
	CHECK(stall_count[3] == 1, "SET_FEATURE ENDPOINT_HALT on 0x81 -> SETSTALL phys 3");
	do_status(1);
	host_in_len = 0;
	do_setup(0x82, 0, 0, 0x81, 2);
	CHECK(host_in_len == 2 && host_in[0] == 1, "GET_STATUS endpoint 0x81 halted");
	do_status(0);
	do_setup(0x02, 1, 0, 0x81, 0);
	CHECK(clearstall_count[3] == 1, "CLEAR_FEATURE ENDPOINT_HALT -> CLEARSTALL phys 3");
	do_status(1);

	/* bus reset while configured: Disconnected event, bulk endpoints off, then enumerate again */
	got_count = 0;
	host_device_event(1);
	pump(8);
	CHECK((r_dalepena & ((1u << 2) | (1u << 3))) == 0, "bulk DALEPENA cleared on reset");
	CHECK(count_msg(USB_EVT_DEVICE_STATE_CHANGE, 0) == 1 && got[0].status == USB_STATE_DISCONNECTED,
	      "Disconnected event on reset");
	CHECK(setup_armed == 1, "setup still armed after second reset");
	host_in_len = 0;
	do_setup(0x80, 6, 0x0100, 0, 18);
	CHECK(host_in_len == 18, "GET_DESCRIPTOR after reset");
	do_status(0);
	do_setup(0x00, 5, 7, 0, 0);
	do_status(1);
	CHECK((r_dcfg & (0x7fu << 3)) == (7u << 3), "address 7 after re-enumeration");
	got_count = 0;
	do_setup(0x00, 9, 1, 0, 0);
	do_status(1);
	pump(8);
	CHECK(count_msg(USB_EVT_DEVICE_STATE_CHANGE, 0) == 1 && got[0].status == USB_STATE_CONNECTED,
	      "Connected event after re-enumeration");

	/* disconnect event while configured */
	got_count = 0;
	mock_ticks += 6 * CNTFRQ_EL0;
	host_device_event(0);
	pump(8);
	CHECK(!diag_len, "no diagnostic after first configuration even after disconnect");
	CHECK(count_msg(USB_EVT_DEVICE_STATE_CHANGE, 0) == 1 && got[0].status == USB_STATE_DISCONNECTED,
	      "Disconnected event on cable disconnect");
	CHECK(usb_duet_stop() == EFI_SUCCESS, "stop");
	return 0;
}

int test_main(void)
{
	test_log_len = 0;
	test_fail = 0;
	test_main_body();
	if (test_fail == 0) {
		log_s("PASS: DWC3 gadget/protocol selftest\n");
		return 0;
	}
	return test_fail;
}

int test_log_ptr(void)
{
	return (int)(uintptr_t)test_log;
}

int test_log_len_fn(void)
{
	return test_log_len;
}

#ifndef DUET_WASM
extern long write(int fd, const void *buf, unsigned long count);

int main(void)
{
	int rc = test_main();

	(void)write(1, test_log, (unsigned long)test_log_len);
	return rc;
}
#endif
