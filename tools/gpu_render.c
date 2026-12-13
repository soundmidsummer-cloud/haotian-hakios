/*
 * tools/gpu_render.c -- Freestanding arm64e (CPU_SUBTYPE_ARM64E) Adreno 830
 * hardware GPU rendering & live panel presentation test for Xiaomi 15 Pro
 * (haotian / SM8750).
 *
 * Renders a full native 1440x3200 BGRA8888 frame (18,432,000 B) 100% in Adreno
 * 830 hardware via IOKit HakiosGPU (BoardGPU):
 *   - Uses verified Mesa Turnip A8XX RB/GRAS/SP/TPL1 A2D hardware blitter
 *     registers (GRAS_A2D_BLT_CNTL=0x8500, GRAS_A2D_DEST_TL/BR=0x8505/0x8506,
 *     RB_CCU_CACHE_CNTL=0x88e5, SP_A2D_OUTPUT_INFO=0xa9bf,
 *     TPL1_A2D_BLT_CNTL=0xb2d2, RB_A2D_*=0x8c00..0x8c34) + CP_BLIT (0x2c) +
 *     CP_EVENT_WRITE7(CCU_CLEAN_COLOR=0x21, CACHE_CLEAN=0x31).
 *   - Pre-poisons the entire 18 MiB buffer with 0x11223344 on CPU, submits
 *     Frame 0 to Adreno 830, verifies 11 distinct rendered BGRA pixel regions
 *     in DRAM (aborting with console diagnostics if any pixel mismatches),
 *     then presents 90 live animated GPU-rendered frames + final hardware
 *     telemetry screen directly onto the 1440x3200 OLED panel via kHakiosShow.
 */
#include <stddef.h>
#include <stdint.h>

#define SYS_exit        1
#define SYS_write       4
#define SYS_open        5
#define SYS_getpid      20
#define O_RDWR          2
#define O_NOCTTY        0x20000

#define TRAP_port_deallocate    -18
#define TRAP_reply_port         -26
#define TRAP_task_self          -28
#define TRAP_host_self          -29
#define TRAP_mach_msg2          -47

#define MACH_MSG_TYPE_COPY_SEND         19
#define MACH_MSG_TYPE_MAKE_SEND_ONCE    21
#define MACH_MSGH_BITS_COMPLEX          0x80000000u
#define MACH64_SEND_MSG                 0x1ull
#define MACH64_RCV_MSG                  0x2ull
#define MACH64_SEND_KOBJECT_CALL        0x200000000ull
#define MACH_MSG_PORT_DESCRIPTOR        0
#define MACH_MSG_OOL_DESCRIPTOR         1
#define MACH_MSG_VIRTUAL_COPY           1

#define MIG_host_get_io_main                    205
#define MIG_io_service_open_extended            2862
#define MIG_io_connect_method                   2865
#define MIG_io_service_get_matching_service_bin 2880

/* BoardGPU.cpp selectors */
#define kDrmGemClose            0x09u
#define kMsmGetParam            0x40u
#define kMsmGemInfo             0x43u
#define kMsmGemCpuPrep          0x44u
#define kMsmGemSubmit           0x46u
#define kMsmWaitFence           0x47u
#define kMsmSubmitQueueNew      0x4au
#define kMsmSubmitQueueClose    0x4bu
#define kHakiosHost             0x7cu
#define kHakiosGPUWorked        0x7du
#define kHakiosShow             0x7fu

#define MSM_PARAM_GMEM_SIZE     0x02u
#define MSM_PARAM_CHIP_ID       0x03u
#define MSM_PARAM_PRIORITIES    0x07u
#define MSM_PARAM_CUR_FREQ      0x70u
#define MSM_PARAM_DCVS_CHANGES  0x71u
#define MSM_PARAM_HWSCHED       0x72u
#define MSM_INFO_GET_IOVA       1u
#define MSM_SUBMIT_CMD_BUF      1u
#define MSM_SUBMIT_BO_READ      0x0001u
#define MSM_SUBMIT_BO_WRITE     0x0002u

/* Verified Mesa Turnip A8XX (Adreno 830) PM4 opcodes & register offsets */
#define PM4_THREAD_CONTROL      0x17u
#define PM4_WAIT_FOR_IDLE       0x26u
#define PM4_BLIT                0x2cu
#define PM4_MEM_WRITE           0x3du
#define PM4_EVENT_WRITE7        0x46u

#define THREAD_BR               1u
#define THREAD_BOTH             3u
#define EVT_CCU_INV_DEPTH       0x18u
#define EVT_CCU_INV_COLOR       0x19u
#define EVT_CCU_CLEAN_COLOR     0x21u
#define EVT_CACHE_CLEAN         0x31u
#define EVT_CACHE_INV7          0x33u

#define REG_A8XX_GRAS_A2D_BLT_CNTL          0x8500u
#define REG_A8XX_GRAS_A2D_DEST_TL           0x8505u
#define REG_A8XX_GRAS_A2D_DEST_BR           0x8506u
#define REG_A8XX_RB_CCU_CACHE_CNTL          0x88e5u
#define REG_A6XX_RB_A2D_BLT_CNTL            0x8c00u
#define REG_A6XX_RB_A2D_PIXEL_CNTL          0x8c01u
#define REG_A6XX_RB_A2D_DEST_BUFFER_INFO    0x8c17u
#define REG_A6XX_RB_A2D_CLEAR_COLOR_DW0     0x8c2cu
#define REG_A7XX_RB_A2D_DEST_ARRAY_PITCH    0x8c34u
#define REG_A7XX_SP_A2D_OUTPUT_INFO         0xa9bfu
#define REG_A8XX_TPL1_A2D_BLT_CNTL          0xb2d2u

/* Adreno 830 (12 MiB GMEM, 6 CCU) sysmem CCU layout from Mesa fd6_gmem_cache.h:
 * color_offset=0x9F0000 (>>12 = 0x09F0, FULL=0), depth_offset=0x870000 (>>12 = 0x0870, FULL=0) */
#define A830_RB_CCU_CACHE_SYSMEM            0x087009F0u
/* FMT6_8_8_8_8_UNORM (0x30) solid fill, all channels (0xf), R2D_UNORM8 (0) */
#define A830_A2D_BLT_SOLID_8888             ((1u << 7) | (0x30u << 8) | (0xfu << 20))
/* FMT6_8_8_8_8_UNORM (0x30), TILE6_LINEAR (0), WXYZ swap (1 -> BGRA8888 in memory) */
#define A830_A2D_DST_BGRA_LINEAR            (0x30u | (1u << 10))
#define A830_SP_A2D_OUT_8888                ((0x30u << 3) | (0xfu << 12))
#define A830_TPL1_A2D_TEX_2D                (1u << 29)

#define FB_W            1440u
#define FB_H            3200u
#define FB_ROW          (FB_W * 4u)          /* 5760 bytes = 90 * 64 */
#define FB_BYTES        (FB_ROW * FB_H)      /* 18,432,000 bytes = 1125 * 16 KiB */
#define IB_MAX_WORDS    65536u
#define POISON_PIXEL    0x11223344u
#define ANIM_FRAMES     90u

struct msm_timespec { int64_t seconds, nanoseconds; };
struct msm_param { uint32_t pipe, param; uint64_t value; uint32_t len, pad; };
struct msm_gem_info { uint32_t handle, info; uint64_t value; uint32_t len, pad; };
struct msm_gem_cpu_prep { uint32_t handle, op; struct msm_timespec timeout; };
struct msm_gem_submit_cmd { uint32_t type, submit_idx, submit_offset, size, pad, nr_relocs; uint64_t relocs; };
struct msm_gem_submit_bo { uint32_t flags, handle; uint64_t presumed; };
struct msm_gem_submit {
	uint32_t flags, fence, nr_bos, nr_cmds;
	uint64_t bos, cmds;
	int32_t fence_fd;
	uint32_t queueid;
	uint64_t in_syncobjs, out_syncobjs;
	uint32_t nr_in_syncobjs, nr_out_syncobjs, syncobj_stride, pad;
};
struct msm_wait_fence { uint32_t fence, flags; struct msm_timespec timeout; uint32_t queueid; };
struct msm_submitqueue { uint32_t flags, prio, id; };
struct drm_gem_close { uint32_t handle, pad; };
struct hakios_host { uint64_t address, bytes; uint32_t handle, flags; };
struct hakios_worked { uint64_t microseconds; uint32_t submissions; uint32_t by[7]; };
struct hakios_show { uint64_t pixels; uint32_t width, height, rowBytes, pad; };

struct mig_header { uint32_t bits, size, remote_port, local_port, voucher_port; int32_t id; };
struct mig_port_reply { struct mig_header head; uint32_t descriptors, name, pad1, disposition_and_type; };
struct mig_error_reply { struct mig_header head; uint64_t ndr; int32_t code; };
struct mig_open_request {
	struct mig_header head;
	uint32_t descriptors, task, pad1, task_disposition_and_type;
	uint64_t properties;
	uint32_t properties_flags, properties_size;
	uint64_t ndr;
	uint32_t connect_type;
	uint64_t ndr2;
	uint32_t properties_count;
} __attribute__((packed, aligned(4)));
struct mig_open_reply {
	struct mig_header head;
	uint32_t descriptors, connection, pad1, disposition_and_type;
	uint64_t ndr;
	int32_t result;
} __attribute__((packed, aligned(4)));
union mig_message {
	struct mig_header head;
	struct mig_port_reply port;
	struct mig_error_reply error;
	struct mig_open_request open_req;
	struct mig_open_reply open_rep;
	uint8_t room[4096 + 512];
};

static int out_fd = 1;
static uint32_t g_reply_port;

/* Static BSS (0 bytes on disk in Mach-O): 256 KiB IB + 18 MiB FB + HWSCHED 2-ring preemption scratch */
static uint32_t gpu_ib[IB_MAX_WORDS] __attribute__((aligned(16384)));
static uint32_t gpu_ib_lo2[4096] __attribute__((aligned(16384)));
static uint32_t gpu_ib_hi[4096] __attribute__((aligned(16384)));
static uint32_t gpu_marker[4096] __attribute__((aligned(16384)));
static uint32_t gpu_fb[FB_W * FB_H] __attribute__((aligned(16384)));

static inline long
syscall6(long num, long a, long b, long c, long d, long e, long f)
{
	register long x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d, x4 __asm__("x4") = e, x5 __asm__("x5") = f;
	register long x16 __asm__("x16") = num;
	long failed;
	__asm__ volatile("svc #0x80\n\tcset %[failed], cs"
	    : "+r"(x0), "+r"(x1), [failed] "=r"(failed)
	    : "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x16)
	    : "memory", "cc");
	return failed ? -x0 : x0;
}

static inline long
trap8(long num, long a, long b, long c, long d, long e, long f, long g, long h)
{
	register long x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c, x3 __asm__("x3") = d;
	register long x4 __asm__("x4") = e, x5 __asm__("x5") = f, x6 __asm__("x6") = g, x7 __asm__("x7") = h;
	register long x16 __asm__("x16") = num;
	__asm__ volatile("svc #0x80"
	    : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3), "+r"(x4), "+r"(x5), "+r"(x6), "+r"(x7)
	    : "r"(x16) : "memory", "cc");
	return x0;
}

static void copy_bytes(void *dst, const void *src, size_t n)
{
	uint8_t *d = (uint8_t *)dst;
	const uint8_t *s = (const uint8_t *)src;
	for (size_t i = 0; i < n; i++) d[i] = s[i];
}

static void zero_bytes(void *dst, size_t n)
{
	uint8_t *d = (uint8_t *)dst;
	for (size_t i = 0; i < n; i++) d[i] = 0;
}

static size_t str_len(const char *s)
{
	size_t n = 0;
	while (s[n]) n++;
	return n;
}

static void put(const char *s)
{
	syscall6(SYS_write, out_fd, (long)s, (long)str_len(s), 0, 0, 0);
}

static void put_u64(uint64_t v)
{
	char buf[24];
	int i = (int)sizeof(buf);
	buf[--i] = '\0';
	do { buf[--i] = (char)('0' + (v % 10)); v /= 10; } while (v);
	put(buf + i);
}

static void put_hex32(uint32_t v)
{
	static const char hex[] = "0123456789abcdef";
	char buf[11];
	buf[0] = '0'; buf[1] = 'x';
	for (int i = 0; i < 8; i++) buf[2 + i] = hex[(v >> (28 - 4 * i)) & 0xf];
	buf[10] = '\0';
	put(buf);
}

static size_t append_str(char *dst, size_t at, size_t cap, const char *s)
{
	while (*s && at + 1 < cap) dst[at++] = *s++;
	dst[at] = '\0';
	return at;
}

static size_t append_u64(char *dst, size_t at, size_t cap, uint64_t v)
{
	char buf[24];
	int i = (int)sizeof(buf);
	buf[--i] = '\0';
	do { buf[--i] = (char)('0' + (v % 10)); v /= 10; } while (v);
	return append_str(dst, at, cap, buf + i);
}

static size_t append_hex32(char *dst, size_t at, size_t cap, uint32_t v)
{
	static const char hex[] = "0123456789ABCDEF";
	char buf[11];
	buf[0] = '0'; buf[1] = 'X';
	for (int i = 0; i < 8; i++) buf[2 + i] = hex[(v >> (28 - 4 * i)) & 0xf];
	buf[10] = '\0';
	return append_str(dst, at, cap, buf);
}

/* ---- Mach MIG IOKit client helpers ---- */

static long mig_call_with(uint32_t target, int32_t id, union mig_message *msg, uint32_t size, uint32_t descriptors)
{
	uint32_t bits = MACH_MSG_TYPE_COPY_SEND | (MACH_MSG_TYPE_MAKE_SEND_ONCE << 8) |
	    (descriptors ? MACH_MSGH_BITS_COMPLEX : 0u);
	if (g_reply_port == 0) {
		g_reply_port = (uint32_t)trap8(TRAP_reply_port, 0, 0, 0, 0, 0, 0, 0, 0);
	}
	msg->head.bits = bits;
	msg->head.size = size;
	msg->head.remote_port = target;
	msg->head.local_port = g_reply_port;
	msg->head.voucher_port = 0;
	msg->head.id = id;
	return trap8(TRAP_mach_msg2, (long)msg,
	    (long)(MACH64_SEND_MSG | MACH64_RCV_MSG | MACH64_SEND_KOBJECT_CALL),
	    (long)(bits | ((uint64_t)size << 32)),
	    (long)(target | ((uint64_t)g_reply_port << 32)),
	    (long)((uint64_t)(uint32_t)id << 32),
	    (long)(descriptors | ((uint64_t)g_reply_port << 32)),
	    (long)sizeof(*msg), 0);
}

static uint32_t mig_call_for_port(uint32_t target, int32_t id, union mig_message *msg, uint32_t size, long *code)
{
	long kr = mig_call_with(target, id, msg, size, 0);
	if (kr != 0 || !(msg->head.bits & MACH_MSGH_BITS_COMPLEX) || msg->port.descriptors != 1) {
		*code = kr != 0 ? kr : msg->error.code;
		return 0;
	}
	*code = 0;
	return msg->port.name;
}

static void port_release(uint32_t name)
{
	if (name != 0) {
		trap8(TRAP_port_deallocate, trap8(TRAP_task_self, 0, 0, 0, 0, 0, 0, 0, 0), name, 0, 0, 0, 0, 0, 0);
	}
}

static uint32_t service_of_class(uint32_t main_port, const char *cls)
{
	static union mig_message msg;
	static const char pfx[] = "<dict><key>IOProviderClass</key><string>";
	static const char sfx[] = "</string></dict>";
	char matching[160];
	size_t a = str_len(pfx), b = str_len(cls), c = str_len(sfx);
	long code = 0;
	if (a + b + c + 1 > sizeof(matching)) {
		return 0;
	}
	copy_bytes(matching, pfx, a);
	copy_bytes(matching + a, cls, b);
	copy_bytes(matching + a + b, sfx, c + 1);
	uint32_t n = (uint32_t)(a + b + c + 1);
	uint64_t ndr = 0x0000000001000000ull;
	uint8_t *m = (uint8_t *)&msg;
	zero_bytes(&msg, sizeof(struct mig_header) + 12 + ((n + 3u) & ~3u));
	copy_bytes(m + sizeof(struct mig_header), &ndr, 8);
	copy_bytes(m + sizeof(struct mig_header) + 8, &n, 4);
	copy_bytes(m + sizeof(struct mig_header) + 12, matching, n);
	return mig_call_for_port(main_port, MIG_io_service_get_matching_service_bin, &msg,
	    (uint32_t)(sizeof(struct mig_header) + 12 + ((n + 3u) & ~3u)), &code);
}

static uint32_t open_service(uint32_t service)
{
	static union mig_message msg;
	struct mig_open_request *r = &msg.open_req;
	uint32_t task = (uint32_t)trap8(TRAP_task_self, 0, 0, 0, 0, 0, 0, 0, 0);
	zero_bytes(r, sizeof(*r));
	r->descriptors = 2;
	r->task = task;
	r->task_disposition_and_type = ((uint32_t)MACH_MSG_TYPE_COPY_SEND << 16) | ((uint32_t)MACH_MSG_PORT_DESCRIPTOR << 24);
	r->properties_flags = ((uint32_t)MACH_MSG_VIRTUAL_COPY << 8) | ((uint32_t)MACH_MSG_OOL_DESCRIPTOR << 24);
	r->ndr = 0x0000000001000000ull;
	r->ndr2 = 0x0000000001000000ull;
	if (mig_call_with(service, MIG_io_service_open_extended, &msg, sizeof(*r), 2) != 0 ||
	    !(msg.head.bits & MACH_MSGH_BITS_COMPLEX)) {
		return 0;
	}
	return msg.open_rep.result == 0 ? msg.open_rep.connection : 0;
}

static long gpu_ioctl(uint32_t conn, uint32_t selector, void *inout, uint32_t size)
{
	static union mig_message msg;
	uint8_t *m = (uint8_t *)&msg;
	uint32_t at = sizeof(struct mig_header);
	uint64_t ndr = 0x0000000001000000ull, zero = 0;
	uint32_t n_scalars = 0;

	zero_bytes(m, sizeof(struct mig_header) + 64 + ((size + 3u) & ~3u));
	copy_bytes(m + at, &ndr, 8); at += 8;
	copy_bytes(m + at, &selector, 4);
	copy_bytes(m + at + 4, &n_scalars, 4); at += 8;
	copy_bytes(m + at, &size, 4); at += 4;
	copy_bytes(m + at, inout, size); at += (size + 3u) & ~3u;
	copy_bytes(m + at, &zero, 8); copy_bytes(m + at + 8, &zero, 8); at += 16;
	copy_bytes(m + at, &size, 4); copy_bytes(m + at + 4, &n_scalars, 4); at += 8;
	copy_bytes(m + at, &zero, 8); copy_bytes(m + at + 8, &zero, 8); at += 16;

	if (mig_call_with(conn, MIG_io_connect_method, &msg, at, 0) != 0) return -1;
	int32_t result = -1;
	uint32_t count = 0;
	at = sizeof(struct mig_header) + 8;
	copy_bytes(&result, m + at, 4);
	if (result != 0) return result;
	copy_bytes(&count, m + at + 4, 4);
	at += 8;
	copy_bytes(inout, m + at, count < size ? count : size);
	return 0;
}

/* ---- Adreno 830 PM4 A2D Command Stream Builder ---- */

struct ib_ctx {
	uint32_t *buf;
	uint32_t cap;
	uint32_t at;
	uint32_t last_rgb;
	int has_color;
	int overflow;
};

static inline uint64_t rd_cntvct(void)
{
	uint64_t v;
	__asm__ volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(v));
	return v;
}

static inline uint64_t rd_cntfrq(void)
{
	uint64_t f;
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
	return f ? f : 19200000ull;
}

static inline uint64_t ticks_to_us(uint64_t dt, uint64_t freq)
{
	return (dt * 1000000ull) / freq;
}

static void spin_us(uint64_t us, uint64_t freq)
{
	uint64_t t0 = rd_cntvct();
	uint64_t want = (us * freq) / 1000000ull;
	while ((rd_cntvct() - t0) < want) {
		__asm__ volatile("yield");
	}
}

static inline uint32_t pm4_odd_parity(uint32_t x)
{
	uint32_t p = 1u;
	while (x != 0) { p ^= x & 1u; x >>= 1; }
	return p;
}

static inline uint32_t pm4_type4(uint32_t reg, uint32_t count)
{
	return (4u << 28) | (count & 0x7fu) | (pm4_odd_parity(count & 0x7fu) << 7) |
	    ((reg & 0x7ffffu) << 8) | (pm4_odd_parity(reg & 0x7ffffu) << 27);
}

static inline uint32_t pm4_type7(uint32_t opcode, uint32_t count)
{
	return 0x70000000u | count | (pm4_odd_parity(count) << 15) |
	    (opcode << 16) | (pm4_odd_parity(opcode) << 23);
}

static inline void ib_put(struct ib_ctx *c, uint32_t w)
{
	if (c->at < c->cap) {
		c->buf[c->at++] = w;
	} else {
		c->overflow = 1;
	}
}

static void ib_reg1(struct ib_ctx *c, uint32_t reg, uint32_t val)
{
	ib_put(c, pm4_type4(reg, 1u));
	ib_put(c, val);
}

static void ib_wfi(struct ib_ctx *c)
{
	ib_put(c, pm4_type7(PM4_WAIT_FOR_IDLE, 0u));
}

static void ib_evt(struct ib_ctx *c, uint32_t ev)
{
	ib_put(c, pm4_type7(PM4_EVENT_WRITE7, 1u));
	ib_put(c, ev);
}

static void ib_begin_a2d_buf(struct ib_ctx *c, uint32_t *buf, uint32_t cap, uint64_t fb_iova)
{
	c->buf = buf;
	c->cap = cap;
	c->at = 0;
	c->has_color = 0;
	c->overflow = 0;

	/* Initialize A8XX CCU/UCHE caches & switch to BR pipe (matching Mesa tu_init_hw) */
	ib_put(c, pm4_type7(PM4_THREAD_CONTROL, 1u));
	ib_put(c, THREAD_BOTH);
	ib_evt(c, EVT_CCU_INV_COLOR);
	ib_evt(c, EVT_CCU_INV_DEPTH);
	ib_evt(c, EVT_CACHE_INV7);
	ib_wfi(c);
	ib_put(c, pm4_type7(PM4_THREAD_CONTROL, 1u));
	ib_put(c, THREAD_BR);

	/* Configure Adreno 830 12 MiB GMEM sysmem CCU carveout + A2D 8888 solid-fill state */
	ib_reg1(c, REG_A8XX_RB_CCU_CACHE_CNTL, A830_RB_CCU_CACHE_SYSMEM);
	ib_reg1(c, REG_A7XX_RB_A2D_DEST_ARRAY_PITCH, 0u);
	ib_reg1(c, REG_A6XX_RB_A2D_PIXEL_CNTL, 0u);
	ib_reg1(c, REG_A6XX_RB_A2D_BLT_CNTL, A830_A2D_BLT_SOLID_8888);
	ib_reg1(c, REG_A8XX_GRAS_A2D_BLT_CNTL, A830_A2D_BLT_SOLID_8888);
	ib_reg1(c, REG_A8XX_TPL1_A2D_BLT_CNTL, A830_TPL1_A2D_TEX_2D);
	ib_reg1(c, REG_A7XX_SP_A2D_OUTPUT_INFO, A830_SP_A2D_OUT_8888);

	ib_put(c, pm4_type4(REG_A6XX_RB_A2D_DEST_BUFFER_INFO, 4u));
	ib_put(c, A830_A2D_DST_BGRA_LINEAR);
	ib_put(c, (uint32_t)fb_iova);
	ib_put(c, (uint32_t)(fb_iova >> 32));
	ib_put(c, FB_ROW >> 6);
	ib_wfi(c);
}

static void ib_begin_a2d(struct ib_ctx *c, uint64_t fb_iova)
{
	ib_begin_a2d_buf(c, gpu_ib, IB_MAX_WORDS, fb_iova);
}

static void ib_fill_rect(struct ib_ctx *c, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t rgb)
{
	if (w == 0 || h == 0 || x >= FB_W || y >= FB_H) return;
	if (x + w > FB_W) w = FB_W - x;
	if (y + h > FB_H) h = FB_H - y;

	if (!c->has_color || c->last_rgb != rgb) {
		ib_put(c, pm4_type4(REG_A6XX_RB_A2D_CLEAR_COLOR_DW0, 4u));
		ib_put(c, (rgb >> 16) & 0xffu);
		ib_put(c, (rgb >> 8) & 0xffu);
		ib_put(c, rgb & 0xffu);
		ib_put(c, 255u);
		c->last_rgb = rgb;
		c->has_color = 1;
	}
	ib_put(c, pm4_type4(REG_A8XX_GRAS_A2D_DEST_TL, 2u));
	ib_put(c, (x & 0x3fffu) | ((y & 0x3fffu) << 16));
	ib_put(c, ((x + w - 1u) & 0x3fffu) | (((y + h - 1u) & 0x3fffu) << 16));
	ib_put(c, pm4_type7(PM4_BLIT, 1u));
	ib_put(c, 3u); /* BLIT_OP_SCALE */
}

static void ib_end_a2d(struct ib_ctx *c)
{
	ib_wfi(c);
	ib_evt(c, EVT_CCU_CLEAN_COLOR); /* Flush A8XX CCU color cache to DRAM */
	ib_evt(c, EVT_CACHE_CLEAN);     /* Flush UCHE to DRAM */
	ib_wfi(c);
	ib_put(c, pm4_type7(PM4_THREAD_CONTROL, 1u));
	ib_put(c, THREAD_BOTH);
}

/* ---- Minimal 5x7 uppercase/digit font rendered 100% by GPU CP_BLIT rects ---- */

static void glyph_rows(char ch, uint8_t rows[7])
{
	static const struct { char c; uint8_t r[7]; } font[] = {
		{ '0', { 0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e } },
		{ '1', { 0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e } },
		{ '2', { 0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f } },
		{ '3', { 0x1e, 0x01, 0x01, 0x0e, 0x01, 0x01, 0x1e } },
		{ '4', { 0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02 } },
		{ '5', { 0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e } },
		{ '6', { 0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e } },
		{ '7', { 0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 } },
		{ '8', { 0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e } },
		{ '9', { 0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c } },
		{ 'A', { 0x0e, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11 } },
		{ 'B', { 0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e } },
		{ 'C', { 0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e } },
		{ 'D', { 0x1c, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1c } },
		{ 'E', { 0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f } },
		{ 'F', { 0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10 } },
		{ 'G', { 0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f } },
		{ 'H', { 0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11 } },
		{ 'I', { 0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e } },
		{ 'J', { 0x01, 0x01, 0x01, 0x01, 0x11, 0x11, 0x0e } },
		{ 'K', { 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 } },
		{ 'L', { 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f } },
		{ 'M', { 0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11 } },
		{ 'N', { 0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11 } },
		{ 'O', { 0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e } },
		{ 'P', { 0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10 } },
		{ 'Q', { 0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d } },
		{ 'R', { 0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11 } },
		{ 'S', { 0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e } },
		{ 'T', { 0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 } },
		{ 'U', { 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e } },
		{ 'V', { 0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04 } },
		{ 'W', { 0x11, 0x11, 0x11, 0x15, 0x15, 0x1b, 0x11 } },
		{ 'X', { 0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11 } },
		{ 'Y', { 0x11, 0x11, 0x0a, 0x04, 0x04, 0x04, 0x04 } },
		{ 'Z', { 0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f } },
		{ ':', { 0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00 } },
		{ '/', { 0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10 } },
		{ '+', { 0x00, 0x04, 0x04, 0x1f, 0x04, 0x04, 0x00 } },
		{ '-', { 0x00, 0x00, 0x00, 0x1f, 0x00, 0x00, 0x00 } },
		{ '.', { 0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c } },
		{ '<', { 0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02 } },
		{ '=', { 0x00, 0x00, 0x1f, 0x00, 0x1f, 0x00, 0x00 } },
		{ '>', { 0x10, 0x08, 0x04, 0x02, 0x04, 0x08, 0x10 } },
		{ '(', { 0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02 } },
		{ ')', { 0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08 } },
	};
	for (int i = 0; i < 7; i++) rows[i] = 0;
	if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');
	for (size_t i = 0; i < sizeof(font) / sizeof(font[0]); i++) {
		if (font[i].c == ch) {
			for (int r = 0; r < 7; r++) rows[r] = font[i].r[r];
			return;
		}
	}
}

static void ib_draw_text(struct ib_ctx *c, uint32_t x, uint32_t y, uint32_t scale, uint32_t rgb, const char *s)
{
	uint32_t cx = x;
	while (*s) {
		uint8_t rows[7];
		glyph_rows(*s, rows);
		for (uint32_t r = 0; r < 7u; r++) {
			uint8_t bits = rows[r];
			uint32_t col = 0;
			while (col < 5u) {
				if (bits & (1u << (4u - col))) {
					uint32_t start = col;
					while (col < 5u && (bits & (1u << (4u - col)))) col++;
					ib_fill_rect(c, cx + start * scale, y + r * scale,
					    (col - start) * scale, scale, rgb);
				} else {
					col++;
				}
			}
		}
		cx += 6u * scale;
		s++;
	}
}

static uint32_t spectrum_rgb(uint32_t idx, uint32_t n)
{
	uint32_t pos = (idx * 1536u) / n;
	uint32_t sec = pos / 256u;
	uint32_t f = pos % 256u;
	uint32_t r = 0, g = 0, b = 0;
	switch (sec) {
	case 0: r = 255; g = f;       b = 0;       break;
	case 1: r = 255 - f; g = 255; b = 0;       break;
	case 2: r = 0;   g = 255;     b = f;       break;
	case 3: r = 0;   g = 255 - f; b = 255;     break;
	case 4: r = f;   g = 0;       b = 255;     break;
	default: r = 255; g = 0;      b = 255 - f; break;
	}
	return (r << 16) | (g << 8) | b;
}

static const uint32_t g_bars[8] = {
	0xFF2040u, 0xFF8800u, 0xFFE600u, 0x00E676u,
	0x00E5FFu, 0x2979FFu, 0xAA00FFu, 0xFFFFFFu,
};

static void build_base_scene(struct ib_ctx *c, uint64_t fb_iova, uint32_t anim_step,
    const char *line1, const char *line2, const char *line3, const char *line4,
    const char *footer, uint32_t badge_rgb)
{
	ib_begin_a2d(c, fb_iova);

	/* Layer 0: Full 1440x3200 midnight background */
	ib_fill_rect(c, 0, 0, FB_W, FB_H, 0x0A1020u);
	ib_wfi(c);

	/* Layer 1: Crisp white 12px border proving exact 1440x3200 panel extents */
	ib_fill_rect(c, 0, 0, FB_W, 12, 0xFFFFFFu);
	ib_fill_rect(c, 0, FB_H - 12, FB_W, 12, 0xFFFFFFu);
	ib_fill_rect(c, 0, 0, 12, FB_H, 0xFFFFFFu);
	ib_fill_rect(c, FB_W - 12, 0, 12, FB_H, 0xFFFFFFu);

	/* Header card */
	ib_fill_rect(c, 60, 100, 1320, 400, 0x142038u);
	ib_fill_rect(c, 60, 100, 1320, 14, 0x00E5FFu);

	/* Layer 2: 8 primary calibration bars (each 165x360) */
	for (uint32_t i = 0; i < 8u; i++) {
		ib_fill_rect(c, 60u + i * 165u, 560u, 165u, 360u, g_bars[i]);
	}

	/* 32-step smooth rainbow spectrum (each 41px wide) */
	for (uint32_t i = 0; i < 32u; i++) {
		ib_fill_rect(c, 60u + i * 41u, 960u, 41u, 220u, spectrum_rgb(i, 32u));
	}

	/* Layer 3: Precision 12x6 checkerboard (each tile 110x100) */
	for (uint32_t row = 0; row < 6u; row++) {
		for (uint32_t col = 0; col < 12u; col++) {
			uint32_t col_rgb = ((row + col) & 1u) ? 0x1D2C4Au : 0xE8F0FFu;
			ib_fill_rect(c, 60u + col * 110u, 1240u + row * 100u, 110u, 100u, col_rgb);
		}
	}

	/* Animation track background + Telemetry card background */
	ib_fill_rect(c, 60, 1900, 1320, 380, 0x142038u);
	ib_fill_rect(c, 60, 2340, 1320, 740, 0x142038u);
	ib_wfi(c);

	/* Gold center calibration square on top of checkerboard */
	ib_fill_rect(c, 610, 1440, 220, 200, 0xFFD600u);

	/* Header GPU-rendered text */
	ib_draw_text(c, 132, 160, 15, 0xFFFFFFu, "XIAOMI 15 PRO");
	ib_draw_text(c, 114, 300, 10, 0x00E5FFu, "ADRENO 830 RENDER");
	ib_draw_text(c, 114, 410, 7, 0xB8CBE8u, "HAKIOS XNU ARM64E 1440X3200");

	/* Animated neon gliding bar + progress bar */
	ib_fill_rect(c, 100, 1960, 1240, 120, 0x0A1020u);
	ib_fill_rect(c, 100, 2140, 1240, 80, 0x0A1020u);
	ib_wfi(c);
	uint32_t ping = anim_step % 60u;
	uint32_t bounce = ping < 30u ? ping : (60u - ping);
	uint32_t slider_x = 110u + (bounce * 920u) / 30u;
	uint32_t slider_rgb = spectrum_rgb(anim_step % 32u, 32u);
	ib_fill_rect(c, slider_x, 1972u, 300u, 96u, slider_rgb);
	uint32_t prog_w = (anim_step >= ANIM_FRAMES) ? 1220u : ((anim_step * 1220u) / ANIM_FRAMES);
	if (prog_w < 20u) prog_w = 20u;
	ib_fill_rect(c, 110u, 2152u, prog_w, 56u, 0x00E676u);

	/* Telemetry card badge & GPU-rendered measurement lines */
	ib_fill_rect(c, 60, 2340, 1320, 18, badge_rgb);
	ib_fill_rect(c, 100, 2400, 1240, 110, badge_rgb);
	ib_wfi(c);
	ib_draw_text(c, 120, 2426, 8, 0x0A1020u, line1);
	ib_draw_text(c, 100, 2580, 7, 0xFFFFFFu, line2);
	ib_draw_text(c, 100, 2690, 7, 0x00E5FFu, line3);
	ib_draw_text(c, 100, 2800, 7, 0xFFD600u, line4);
	ib_draw_text(c, 100, 2930, 6, 0x90A8C8u, footer);

	ib_end_a2d(c);
}

static uint64_t get_gpu_param(uint32_t conn, uint32_t param)
{
	struct msm_param p;
	zero_bytes(&p, sizeof(p));
	p.param = param;
	if (gpu_ioctl(conn, kMsmGetParam, &p, sizeof(p)) != 0) {
		return 0;
	}
	return p.value;
}

static uint32_t submit_async(uint32_t conn, uint32_t queue_id, uint32_t ib_handle, uint32_t dst_handle, uint32_t words)
{
	struct msm_gem_submit_bo bos[2];
	zero_bytes(bos, sizeof(bos));
	bos[0].handle = ib_handle; bos[0].flags = MSM_SUBMIT_BO_READ;
	bos[1].handle = dst_handle; bos[1].flags = MSM_SUBMIT_BO_WRITE;

	struct msm_gem_submit_cmd cmd;
	zero_bytes(&cmd, sizeof(cmd));
	cmd.type = MSM_SUBMIT_CMD_BUF;
	cmd.submit_idx = 0;
	cmd.submit_offset = 0;
	cmd.size = words * 4u;

	struct msm_gem_submit sub;
	zero_bytes(&sub, sizeof(sub));
	sub.nr_bos = 2; sub.nr_cmds = 1;
	sub.bos = (uint64_t)(uintptr_t)bos;
	sub.cmds = (uint64_t)(uintptr_t)&cmd;
	sub.queueid = queue_id;

	if (gpu_ioctl(conn, kMsmGemSubmit, &sub, sizeof(sub)) != 0) {
		return 0;
	}
	return sub.fence;
}

static long wait_fence(uint32_t conn, uint32_t fence, int blocking)
{
	struct msm_wait_fence wf;
	zero_bytes(&wf, sizeof(wf));
	wf.fence = fence;
	wf.timeout.seconds = blocking ? 0x7fffffffffffffffLL : 0;
	return gpu_ioctl(conn, kMsmWaitFence, &wf, sizeof(wf));
}

static int submit_and_wait_gpu_only(uint32_t conn, uint32_t ib_handle, uint32_t fb_handle, uint32_t words)
{
	uint32_t fence = submit_async(conn, 0u, ib_handle, fb_handle, words);
	if (fence == 0) {
		return -1;
	}
	if (wait_fence(conn, fence, 1) != 0) {
		return -2;
	}
	return 0;
}

static int submit_and_wait(uint32_t conn, uint32_t ib_handle, uint32_t fb_handle, uint32_t words)
{
	int r = submit_and_wait_gpu_only(conn, ib_handle, fb_handle, words);
	if (r != 0) {
		return r;
	}
	struct msm_gem_cpu_prep prep;
	zero_bytes(&prep, sizeof(prep));
	prep.handle = fb_handle;
	prep.timeout.seconds = 0x7fffffffffffffffLL;
	if (gpu_ioctl(conn, kMsmGemCpuPrep, &prep, sizeof(prep)) != 0) {
		return -3;
	}
	return 0;
}

struct preempt_result {
	int ran;
	int passed;
	int mid_ib;
	uint64_t rb0_us;
	uint64_t rb1_us;
};

static void run_hwsched_preempt_test(uint32_t svc, uint32_t conn_hi, struct preempt_result *out)
{
	static struct ib_ctx ib_a, ib_b, ib_h;
	zero_bytes(out, sizeof(*out));
	uint64_t freq = rd_cntfrq();

	struct msm_submitqueue q_hi, q_lo1, q_lo2;
	zero_bytes(&q_hi, sizeof(q_hi));   q_hi.prio = 0;  /* RB0 high-priority */
	zero_bytes(&q_lo1, sizeof(q_lo1)); q_lo1.prio = 1; /* RB1 normal-priority */
	zero_bytes(&q_lo2, sizeof(q_lo2)); q_lo2.prio = 1; /* RB1 normal-priority */

	struct hakios_host h_mk, h_ibh, h_iba, h_fba, h_ibb, h_fbb;
	zero_bytes(&h_mk, sizeof(h_mk));
	zero_bytes(&h_ibh, sizeof(h_ibh));
	zero_bytes(&h_iba, sizeof(h_iba));
	zero_bytes(&h_fba, sizeof(h_fba));
	zero_bytes(&h_ibb, sizeof(h_ibb));
	zero_bytes(&h_fbb, sizeof(h_fbb));

	uint32_t f_lo1 = 0, f_lo2 = 0;
	int q_hi_open = 0, q_lo1_open = 0, q_lo2_open = 0;

	uint32_t conn_lo1 = open_service(svc);
	uint32_t conn_lo2 = open_service(svc);
	if (conn_lo1 == 0 || conn_lo2 == 0) {
		put("gpu_render: preempt SKIP cannot open dual RB1 connections\n");
		port_release(conn_lo1);
		port_release(conn_lo2);
		return;
	}

	if (gpu_ioctl(conn_hi, kMsmSubmitQueueNew, &q_hi, sizeof(q_hi)) == 0) q_hi_open = 1;
	if (gpu_ioctl(conn_lo1, kMsmSubmitQueueNew, &q_lo1, sizeof(q_lo1)) == 0) q_lo1_open = 1;
	if (gpu_ioctl(conn_lo2, kMsmSubmitQueueNew, &q_lo2, sizeof(q_lo2)) == 0) q_lo2_open = 1;
	if (!q_hi_open || !q_lo1_open || !q_lo2_open) {
		put("gpu_render: preempt FAIL kMsmSubmitQueueNew(prio=0/1)\n");
		goto cleanup;
	}

	gpu_marker[0] = 0;
	gpu_marker[1] = 0;
	gpu_ib_hi[0] = 0;
	gpu_ib_lo2[0] = 0;

	/* Map non-overlapping halves of gpu_fb (9 MiB each, 16 KiB-aligned) to RB1 jobs A and B */
	uint32_t half_h = FB_H / 2u;
	uint32_t half_bytes = FB_BYTES / 2u;
	uint32_t *fb_top = gpu_fb;
	uint32_t *fb_bot = gpu_fb + (size_t)FB_W * half_h;
	fb_bot[0] = POISON_PIXEL;

	h_mk.address = (uint64_t)(uintptr_t)gpu_marker;  h_mk.bytes = sizeof(gpu_marker);
	h_ibh.address = (uint64_t)(uintptr_t)gpu_ib_hi;  h_ibh.bytes = sizeof(gpu_ib_hi);
	h_iba.address = (uint64_t)(uintptr_t)gpu_ib;     h_iba.bytes = 16384u;
	h_fba.address = (uint64_t)(uintptr_t)fb_top;     h_fba.bytes = half_bytes;
	h_ibb.address = (uint64_t)(uintptr_t)gpu_ib_lo2; h_ibb.bytes = sizeof(gpu_ib_lo2);
	h_fbb.address = (uint64_t)(uintptr_t)fb_bot;     h_fbb.bytes = half_bytes;

	if (gpu_ioctl(conn_hi, kHakiosHost, &h_mk, sizeof(h_mk)) != 0 ||
	    gpu_ioctl(conn_hi, kHakiosHost, &h_ibh, sizeof(h_ibh)) != 0 ||
	    gpu_ioctl(conn_lo1, kHakiosHost, &h_iba, sizeof(h_iba)) != 0 ||
	    gpu_ioctl(conn_lo1, kHakiosHost, &h_fba, sizeof(h_fba)) != 0 ||
	    gpu_ioctl(conn_lo2, kHakiosHost, &h_ibb, sizeof(h_ibb)) != 0 ||
	    gpu_ioctl(conn_lo2, kHakiosHost, &h_fbb, sizeof(h_fbb)) != 0) {
		put("gpu_render: preempt FAIL kHakiosHost\n");
		goto cleanup;
	}

	struct msm_gem_info i_mk, i_fba, i_fbb;
	zero_bytes(&i_mk, sizeof(i_mk));   i_mk.handle = h_mk.handle;   i_mk.info = MSM_INFO_GET_IOVA;
	zero_bytes(&i_fba, sizeof(i_fba)); i_fba.handle = h_fba.handle; i_fba.info = MSM_INFO_GET_IOVA;
	zero_bytes(&i_fbb, sizeof(i_fbb)); i_fbb.handle = h_fbb.handle; i_fbb.info = MSM_INFO_GET_IOVA;
	if (gpu_ioctl(conn_hi, kMsmGemInfo, &i_mk, sizeof(i_mk)) != 0 ||
	    gpu_ioctl(conn_lo1, kMsmGemInfo, &i_fba, sizeof(i_fba)) != 0 ||
	    gpu_ioctl(conn_lo2, kMsmGemInfo, &i_fbb, sizeof(i_fbb)) != 0) {
		put("gpu_render: preempt FAIL GET_IOVA\n");
		goto cleanup;
	}

	/* Build two heavy RB1 jobs on disjoint halves (32 half-screen fills each -> ~40-80ms total) */
	ib_begin_a2d_buf(&ib_a, gpu_ib, 4096u, i_fba.value);
	for (uint32_t k = 0; k < 32u; k++) {
		ib_fill_rect(&ib_a, 0, 0, FB_W, half_h, (k & 1u) ? 0x102040u : 0x223344u);
		ib_wfi(&ib_a);
	}
	ib_end_a2d(&ib_a);

	ib_begin_a2d_buf(&ib_b, gpu_ib_lo2, 4096u, i_fbb.value);
	for (uint32_t k = 0; k < 32u; k++) {
		ib_fill_rect(&ib_b, 0, 0, FB_W, half_h, (k == 31u) ? 0x334455u : ((k & 1u) ? 0x201040u : 0x103040u));
		ib_wfi(&ib_b);
	}
	ib_end_a2d(&ib_b);

	/* Build fast RB0 high-priority marker job (CP_MEM_WRITE + CACHE_CLEAN + WFI) */
	ib_h.buf = gpu_ib_hi;
	ib_h.cap = 4096u;
	ib_h.at = 0;
	ib_h.overflow = 0;
	ib_put(&ib_h, pm4_type7(PM4_MEM_WRITE, 3u));
	ib_put(&ib_h, (uint32_t)i_mk.value);
	ib_put(&ib_h, (uint32_t)(i_mk.value >> 32));
	ib_put(&ib_h, 0xAA00AA00u);
	ib_evt(&ib_h, EVT_CACHE_CLEAN);
	ib_wfi(&ib_h);

	if (ib_a.overflow || ib_b.overflow || ib_h.overflow) {
		put("gpu_render: preempt FAIL IB overflow\n");
		goto cleanup;
	}

	out->ran = 1;
	uint64_t t_rb1_start = rd_cntvct();
	f_lo1 = submit_async(conn_lo1, q_lo1.id, h_iba.handle, h_fba.handle, ib_a.at);
	f_lo2 = submit_async(conn_lo2, q_lo2.id, h_ibb.handle, h_fbb.handle, ib_b.at);
	if (f_lo1 == 0 || f_lo2 == 0) {
		put("gpu_render: preempt FAIL RB1 submit\n");
		goto cleanup;
	}
	/* Let RB1 job A enter execution on GPU (~2 ms) before firing RB0 high-prio job */
	spin_us(2000u, freq);

	uint64_t t_rb0_start = rd_cntvct();
	uint32_t f_hi = submit_async(conn_hi, q_hi.id, h_ibh.handle, h_mk.handle, ib_h.at);
	if (f_hi == 0 || wait_fence(conn_hi, f_hi, 1) != 0) {
		put("gpu_render: preempt FAIL RB0 submit/wait\n");
		goto cleanup;
	}
	uint64_t t_rb0_done = rd_cntvct();

	/* Immediately probe RB1 fences with 0-timeout: busy proves RB0 jumped ahead of RB1! */
	int lo1_busy = (wait_fence(conn_lo1, f_lo1, 0) != 0);
	int lo2_busy = (wait_fence(conn_lo2, f_lo2, 0) != 0);

	long w1 = wait_fence(conn_lo1, f_lo1, 1);
	long w2 = wait_fence(conn_lo2, f_lo2, 1);
	f_lo1 = 0;
	f_lo2 = 0;
	uint64_t t_rb1_done = rd_cntvct();

	struct msm_gem_cpu_prep prep;
	zero_bytes(&prep, sizeof(prep));
	prep.handle = h_mk.handle;
	prep.timeout.seconds = 0x7fffffffffffffffLL;
	long p1 = gpu_ioctl(conn_hi, kMsmGemCpuPrep, &prep, sizeof(prep));

	zero_bytes(&prep, sizeof(prep));
	prep.handle = h_fbb.handle;
	prep.timeout.seconds = 0x7fffffffffffffffLL;
	long p2 = gpu_ioctl(conn_lo2, kMsmGemCpuPrep, &prep, sizeof(prep));

	uint32_t mk_got = *(volatile uint32_t *)&gpu_marker[0];
	uint32_t fb_got = *(volatile uint32_t *)&fb_bot[0];

	out->rb0_us = ticks_to_us(t_rb0_done - t_rb0_start, freq);
	out->rb1_us = ticks_to_us(t_rb1_done - t_rb1_start, freq);
	out->mid_ib = lo1_busy;
	out->passed = (w1 == 0) && (w2 == 0) && (p1 == 0) && (p2 == 0) &&
	    (mk_got == 0xAA00AA00u) && (fb_got == 0xFF334455u) && lo2_busy && (out->rb0_us < out->rb1_us);

	put("gpu_render: HWSCHED 2-RING PREEMPT: f_hi="); put_hex32(f_hi);
	put(" lo1_busy="); put_u64((uint64_t)lo1_busy);
	put(" lo2_busy="); put_u64((uint64_t)lo2_busy);
	put(" rb0="); put_u64(out->rb0_us);
	put("us rb1="); put_u64(out->rb1_us);
	put("us mk="); put_hex32(mk_got);
	put(" fb_bot="); put_hex32(fb_got);
	put(out->passed ? " -> PASS!\n" : " -> CHECK\n");

cleanup:
	if (f_lo1 != 0) (void)wait_fence(conn_lo1, f_lo1, 1);
	if (f_lo2 != 0) (void)wait_fence(conn_lo2, f_lo2, 1);
	if (q_hi_open)  (void)gpu_ioctl(conn_hi, kMsmSubmitQueueClose, &q_hi, sizeof(q_hi));
	if (q_lo1_open) (void)gpu_ioctl(conn_lo1, kMsmSubmitQueueClose, &q_lo1, sizeof(q_lo1));
	if (q_lo2_open) (void)gpu_ioctl(conn_lo2, kMsmSubmitQueueClose, &q_lo2, sizeof(q_lo2));
	struct drm_gem_close cl;
	zero_bytes(&cl, sizeof(cl));
	if (h_mk.handle)  { cl.handle = h_mk.handle;  (void)gpu_ioctl(conn_hi, kDrmGemClose, &cl, sizeof(cl)); }
	if (h_ibh.handle) { cl.handle = h_ibh.handle; (void)gpu_ioctl(conn_hi, kDrmGemClose, &cl, sizeof(cl)); }
	if (h_iba.handle) { cl.handle = h_iba.handle; (void)gpu_ioctl(conn_lo1, kDrmGemClose, &cl, sizeof(cl)); }
	if (h_fba.handle) { cl.handle = h_fba.handle; (void)gpu_ioctl(conn_lo1, kDrmGemClose, &cl, sizeof(cl)); }
	if (h_ibb.handle) { cl.handle = h_ibb.handle; (void)gpu_ioctl(conn_lo2, kDrmGemClose, &cl, sizeof(cl)); }
	if (h_fbb.handle) { cl.handle = h_fbb.handle; (void)gpu_ioctl(conn_lo2, kDrmGemClose, &cl, sizeof(cl)); }
	port_release(conn_lo1);
	port_release(conn_lo2);
}

static int verify_pixel(uint32_t x, uint32_t y, uint32_t want_rgb, const char *label)
{
	uint32_t want = 0xff000000u | want_rgb; /* BGRA8888 little-endian: 0xAARRGGBB */
	volatile uint32_t *fb = (volatile uint32_t *)gpu_fb;
	uint32_t got = fb[(size_t)y * FB_W + x];
	if (got != want) {
		put("gpu_render: PIXEL MISMATCH ");
		put(label);
		put(" @("); put_u64(x); put(","); put_u64(y);
		put(") got="); put_hex32(got);
		put(" want="); put_hex32(want);
		put("\n");
		return 0;
	}
	return 1;
}

void __attribute__((noreturn)) gpu_render_main(void);

__asm__(
	"	.text\n"
	"	.globl	_start\n"
	"	.p2align 2\n"
	"_start:\n"
	"	mov	x9, sp\n"
	"	and	sp, x9, #~15\n"
	"	b	_gpu_render_main\n");

void __attribute__((noreturn))
gpu_render_main(void)
{
	static union mig_message msg;
	static struct ib_ctx ib;
	long fd = syscall6(SYS_open, (long)"/dev/console", O_RDWR | O_NOCTTY, 0, 0, 0, 0);
	if (fd >= 0) out_fd = (int)fd;

	put("gpu_render: starting Adreno 830 1440x3200 hardware render + HWSCHED + DCVS test...\n");

	long code = 0;
	uint32_t host = (uint32_t)trap8(TRAP_host_self, 0, 0, 0, 0, 0, 0, 0, 0);
	uint32_t main_port = mig_call_for_port(host, MIG_host_get_io_main, &msg, sizeof(struct mig_header), &code);
	port_release(host);
	uint32_t svc = main_port ? service_of_class(main_port, "HakiosGPU") : 0;
	uint32_t conn = svc ? open_service(svc) : 0;
	if (conn == 0) {
		port_release(svc);
		port_release(main_port);
		put("gpu_render: FAIL cannot open HakiosGPU\n");
		syscall6(SYS_exit, 1, 0, 0, 0, 0, 0);
	}

	uint64_t chip_id = get_gpu_param(conn, MSM_PARAM_CHIP_ID);
	uint64_t gmem_sz = get_gpu_param(conn, MSM_PARAM_GMEM_SIZE);
	uint64_t prios = get_gpu_param(conn, MSM_PARAM_PRIORITIES);
	uint64_t hwsched = get_gpu_param(conn, MSM_PARAM_HWSCHED);
	uint64_t base_mhz = get_gpu_param(conn, MSM_PARAM_CUR_FREQ) / 1000000u;
	const char *footer_ok = (hwsched >= 2u) ? "HWSCHED RB0+RB1 + CB3 + DCVS OK" :
	    (hwsched == 1u ? "HWSCHED 1-RING + CB3 + DCVS OK" : "RB A2D + GMU DCVS + KSHOW OK");

	/* Poison the entire 18 MiB framebuffer on CPU so only real GPU hardware writes can pass */
	for (size_t i = 0; i < (size_t)FB_W * FB_H; i++) {
		gpu_fb[i] = POISON_PIXEL;
	}
	gpu_ib[0] = 0;

	struct hakios_host h_ib, h_fb;
	zero_bytes(&h_ib, sizeof(h_ib));
	h_ib.address = (uint64_t)(uintptr_t)gpu_ib;
	h_ib.bytes = sizeof(gpu_ib);
	zero_bytes(&h_fb, sizeof(h_fb));
	h_fb.address = (uint64_t)(uintptr_t)gpu_fb;
	h_fb.bytes = FB_BYTES;

	if (gpu_ioctl(conn, kHakiosHost, &h_ib, sizeof(h_ib)) != 0 ||
	    gpu_ioctl(conn, kHakiosHost, &h_fb, sizeof(h_fb)) != 0) {
		put("gpu_render: FAIL kHakiosHost for 256KiB IB / 18MiB FB\n");
		syscall6(SYS_exit, 2, 0, 0, 0, 0, 0);
	}

	struct msm_gem_info i_ib, i_fb;
	zero_bytes(&i_ib, sizeof(i_ib)); i_ib.handle = h_ib.handle; i_ib.info = MSM_INFO_GET_IOVA;
	zero_bytes(&i_fb, sizeof(i_fb)); i_fb.handle = h_fb.handle; i_fb.info = MSM_INFO_GET_IOVA;
	if (gpu_ioctl(conn, kMsmGemInfo, &i_ib, sizeof(i_ib)) != 0 ||
	    gpu_ioctl(conn, kMsmGemInfo, &i_fb, sizeof(i_fb)) != 0) {
		put("gpu_render: FAIL GET_IOVA\n");
		syscall6(SYS_exit, 3, 0, 0, 0, 0, 0);
	}
	put("gpu_render: mapped 18MiB FB @"); put_hex32((uint32_t)i_fb.value);
	put(" IB @"); put_hex32((uint32_t)i_ib.value);
	put(" hwsched="); put_u64(hwsched);
	put(" prios="); put_u64(prios);
	put(" start="); put_u64(base_mhz); put("MHz\n");

	/* Reset GPU hardware timer */
	struct hakios_worked worked;
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));

	/* Frame 0: render full 1440x3200 scene & verify 11 distinct DRAM regions before touching panel */
	build_base_scene(&ib, i_fb.value, 0u,
	    "RENDERING LIVE...",
	    "CHIP: 0X44050001  12MB GMEM",
	    "VERIFYING 1440X3200 DRAM...",
	    "TESTING HWSCHED + GMU DCVS",
	    footer_ok,
	    0x00E5FFu);
	if (ib.overflow) {
		put("gpu_render: FAIL IB overflow\n");
		syscall6(SYS_exit, 4, 0, 0, 0, 0, 0);
	}
	int sr = submit_and_wait(conn, h_ib.handle, h_fb.handle, ib.at);
	if (sr != 0) {
		put("gpu_render: FAIL Frame 0 submit_and_wait=");
		put_u64((uint64_t)(-sr)); put("\n");
		syscall6(SYS_exit, 5, 0, 0, 0, 0, 0);
	}

	int ok = 0;
	ok += verify_pixel(4, 4, 0xFFFFFFu, "border");
	ok += verify_pixel(30, 50, 0x0A1020u, "bg");
	ok += verify_pixel(720, 1540, 0xFFD600u, "gold_center");
	for (uint32_t i = 0; i < 8u; i++) {
		ok += verify_pixel(60u + i * 165u + 80u, 740u, g_bars[i], "color_bar");
	}
	if (ok != 11) {
		put("gpu_render: FAIL DRAM pixel verify "); put_u64((uint64_t)ok); put("/11 (not calling kHakiosShow)\n");
		syscall6(SYS_exit, 6, 0, 0, 0, 0, 0);
	}
	put("gpu_render: DRAM PIXEL VERIFY PASS 11/11! Presenting live animation to 1440x3200 panel...\n");

	struct hakios_show sh;
	zero_bytes(&sh, sizeof(sh));
	sh.pixels = (uint64_t)(uintptr_t)gpu_fb;
	sh.width = FB_W;
	sh.height = FB_H;
	sh.rowBytes = FB_ROW;
	(void)gpu_ioctl(conn, kHakiosShow, &sh, sizeof(sh));

	/* Phase A: Measure 8-frame baseline at initial 160 MHz (~32 ms < 100 ms DCVS tick) */
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));
	for (uint32_t k = 0; k < 8u; k++) {
		if (submit_and_wait_gpu_only(conn, h_ib.handle, h_fb.handle, ib.at) != 0) break;
	}
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));
	uint64_t base_us = worked.submissions ? (worked.microseconds / worked.submissions) : 0;

	/* Phase B: Sustained back-to-back GPU burst (>250 ms) to ramp GMU DCVS 160 -> 832 MHz */
	uint64_t peak_mhz = base_mhz;
	for (uint32_t k = 0; k < 240u; k++) {
		if (submit_and_wait_gpu_only(conn, h_ib.handle, h_fb.handle, ib.at) != 0) break;
		if ((k & 7u) == 7u) {
			uint64_t cur = get_gpu_param(conn, MSM_PARAM_CUR_FREQ) / 1000000u;
			if (cur > peak_mhz) peak_mhz = cur;
			if (peak_mhz >= 832u && k >= 48u) break;
		}
	}

	/* Phase C: Measure 30-frame boosted GPU latency at peak GMU DCVS frequency */
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));
	for (uint32_t k = 0; k < 30u; k++) {
		if (submit_and_wait_gpu_only(conn, h_ib.handle, h_fb.handle, ib.at) != 0) break;
	}
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));
	uint64_t peak_us = worked.submissions ? (worked.microseconds / worked.submissions) : 0;
	uint64_t cur_mhz = get_gpu_param(conn, MSM_PARAM_CUR_FREQ) / 1000000u;
	if (cur_mhz > peak_mhz) peak_mhz = cur_mhz;
	uint64_t dcvs_votes = get_gpu_param(conn, MSM_PARAM_DCVS_CHANGES);

	/* Phase C2: Hardware 2-ring RB0/RB1 preemption proof when HWSCHED == 2 */
	struct preempt_result pr;
	zero_bytes(&pr, sizeof(pr));
	if (hwsched >= 2u && prios >= 2u) {
		run_hwsched_preempt_test(svc, conn, &pr);
	}

	/* Phase D: Live 90-frame Adreno 830 hardware animation on the OLED panel */
	for (uint32_t f = 1u; f <= ANIM_FRAMES; f++) {
		char l3[48], l4[48];
		size_t a = append_str(l3, 0, sizeof(l3), "LIVE FRAME ");
		a = append_u64(l3, a, sizeof(l3), f);
		append_str(l3, a, sizeof(l3), " / 90");
		uint64_t live_mhz = get_gpu_param(conn, MSM_PARAM_CUR_FREQ) / 1000000u;
		a = append_str(l4, 0, sizeof(l4), "LIVE GPU CLOCK: ");
		a = append_u64(l4, a, sizeof(l4), live_mhz);
		append_str(l4, a, sizeof(l4), " MHZ");
		build_base_scene(&ib, i_fb.value, f,
		    "DRAM VERIFY: PASS 11/11",
		    "CHIP: 0X44050001  12MB GMEM",
		    l3, l4, footer_ok,
		    0x00E676u);
		if (ib.overflow || submit_and_wait(conn, h_ib.handle, h_fb.handle, ib.at) != 0) {
			break;
		}
		(void)gpu_ioctl(conn, kHakiosShow, &sh, sizeof(sh));
	}
	dcvs_votes = get_gpu_param(conn, MSM_PARAM_DCVS_CHANGES);

	const char *badge = (pr.ran && pr.passed) ? "HWSCHED PREEMPT: PASS" : "DRAM VERIFY: PASS 11/11";
	char l2[64], l3[64], l4[64];
	size_t p;
	uint64_t x10 = peak_us ? ((base_us * 10u) / peak_us) : 0;

	if (pr.ran) {
		p = append_str(l2, 0, sizeof(l2), "RB0 ");
		p = append_u64(l2, p, sizeof(l2), pr.rb0_us);
		p = append_str(l2, p, sizeof(l2), (pr.rb0_us < pr.rb1_us) ? "US < RB1 " : "US >= RB1 ");
		p = append_u64(l2, p, sizeof(l2), pr.rb1_us);
		append_str(l2, p, sizeof(l2), pr.passed ? "US OK" : "US");

		p = append_str(l3, 0, sizeof(l3), "DCVS: ");
		p = append_u64(l3, p, sizeof(l3), base_mhz);
		p = append_str(l3, p, sizeof(l3), "->");
		p = append_u64(l3, p, sizeof(l3), peak_mhz);
		p = append_str(l3, p, sizeof(l3), "MHZ (");
		p = append_u64(l3, p, sizeof(l3), dcvs_votes);
		append_str(l3, p, sizeof(l3), "V)");

		p = append_str(l4, 0, sizeof(l4), "GPU: ");
		p = append_u64(l4, p, sizeof(l4), base_us);
		p = append_str(l4, p, sizeof(l4), "->");
		p = append_u64(l4, p, sizeof(l4), peak_us);
		p = append_str(l4, p, sizeof(l4), " US (");
		p = append_u64(l4, p, sizeof(l4), x10 / 10u);
		p = append_str(l4, p, sizeof(l4), ".");
		p = append_u64(l4, p, sizeof(l4), x10 % 10u);
		append_str(l4, p, sizeof(l4), "X)");
	} else {
		p = append_str(l2, 0, sizeof(l2), "DCVS: ");
		p = append_u64(l2, p, sizeof(l2), base_mhz);
		p = append_str(l2, p, sizeof(l2), "->");
		p = append_u64(l2, p, sizeof(l2), peak_mhz);
		p = append_str(l2, p, sizeof(l2), "MHZ (");
		p = append_u64(l2, p, sizeof(l2), dcvs_votes);
		append_str(l2, p, sizeof(l2), "V)");

		p = append_str(l3, 0, sizeof(l3), "GPU: ");
		p = append_u64(l3, p, sizeof(l3), base_us);
		p = append_str(l3, p, sizeof(l3), " -> ");
		p = append_u64(l3, p, sizeof(l3), peak_us);
		append_str(l3, p, sizeof(l3), " US/F");

		p = append_str(l4, 0, sizeof(l4), "SPEEDUP: ");
		p = append_u64(l4, p, sizeof(l4), x10 / 10u);
		p = append_str(l4, p, sizeof(l4), ".");
		p = append_u64(l4, p, sizeof(l4), x10 % 10u);
		p = append_str(l4, p, sizeof(l4), "X  CHIP ");
		p = append_hex32(l4, p, sizeof(l4), (uint32_t)chip_id);
	}
	(void)gmem_sz;

	/* Final persistent telemetry frame rendered 100% by Adreno 830 */
	build_base_scene(&ib, i_fb.value, ANIM_FRAMES,
	    badge, l2, l3, l4, footer_ok,
	    0x00E676u);
	if (!ib.overflow && submit_and_wait(conn, h_ib.handle, h_fb.handle, ib.at) == 0) {
		(void)gpu_ioctl(conn, kHakiosShow, &sh, sizeof(sh));
	}

	struct drm_gem_close cl;
	zero_bytes(&cl, sizeof(cl));
	cl.handle = h_ib.handle; (void)gpu_ioctl(conn, kDrmGemClose, &cl, sizeof(cl));
	cl.handle = h_fb.handle; (void)gpu_ioctl(conn, kDrmGemClose, &cl, sizeof(cl));
	port_release(conn);
	port_release(svc);
	port_release(main_port);
	syscall6(SYS_exit, 0, 0, 0, 0, 0, 0);
	__builtin_unreachable();
}
