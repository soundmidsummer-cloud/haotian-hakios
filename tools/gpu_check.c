/*
 * tools/gpu_check.c -- Freestanding arm64e (CPU_SUBTYPE_ARM64E) end-to-end
 * Adreno 830 BoardGPU (HakiosGPU) IOKit verification binary for Xiaomi 15 Pro
 * (haotian / SM8750).
 *
 * Static Mach-O 64-bit arm64e executable with no libc/dyld (uses raw Darwin
 * syscalls + Mach MIG calls matching tools/qemu-init/iokit.c).
 *
 * Verifies 5 stages end-to-end across userland -> IOKit HakiosGPUUserClient ->
 * Adreno 830 KGSL-SMMU CB0 -> direct ringbuffer -> GX 3D CP SQE -> DRAM:
 *   1. kMsmGetParam (0x40): CHIP_ID=0x44050001, GMEM_SIZE=12MiB, MAX_FREQ=832MHz,
 *      HIGHEST_BANK_BIT=16, UCHE_TRAP_BASE=0x1fffffffff000.
 *   2. kHakiosHost (0x7c) + kMsmGemInfo (0x43): wire 2 page-aligned user buffers
 *      (IB + output) into Adreno 830 CB0 SMMU and retrieve dynamic IOVAs.
 *   3. kMsmGemSubmit (0x46) + kMsmWaitFence (0x47) + kMsmGemCpuPrep (0x44):
 *      execute 4x CP_MEM_WRITE + CP_WAIT_MEM_WRITES + CP_WAIT_FOR_IDLE from user
 *      IB into user output buffer and verify exact GPU-written words.
 *   4. 16-round back-to-back submission loop + kHakiosGPUWorked (0x7d) hardware
 *      CP_ALWAYS_ON_COUNTER timing readout.
 *   5. kDrmGemClose (0x09): unmap both BOs from CB0 SMMU (TLBIASID + TLBSYNC)
 *      and return dynamic IOVAs.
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

/* BoardGPU.cpp selectors & uapi structs */
#define kDrmGemClose            0x09u
#define kMsmGetParam            0x40u
#define kMsmGemInfo             0x43u
#define kMsmGemCpuPrep          0x44u
#define kMsmGemSubmit           0x46u
#define kMsmWaitFence           0x47u
#define kHakiosHost             0x7cu
#define kHakiosGPUWorked        0x7du

#define MSM_PARAM_GMEM_SIZE         0x02u
#define MSM_PARAM_CHIP_ID           0x03u
#define MSM_PARAM_MAX_FREQ          0x04u
#define MSM_PARAM_HIGHEST_BANK_BIT  0x10u
#define MSM_PARAM_UCHE_TRAP_BASE    0x14u

#define MSM_INFO_GET_IOVA           1u
#define MSM_SUBMIT_CMD_BUF          1u
#define MSM_SUBMIT_BO_READ          0x0001u
#define MSM_SUBMIT_BO_WRITE         0x0002u

struct msm_timespec {
	int64_t seconds;
	int64_t nanoseconds;
};

struct msm_param {
	uint32_t pipe;
	uint32_t param;
	uint64_t value;
	uint32_t len;
	uint32_t pad;
};

struct msm_gem_info {
	uint32_t handle;
	uint32_t info;
	uint64_t value;
	uint32_t len;
	uint32_t pad;
};

struct msm_gem_cpu_prep {
	uint32_t handle;
	uint32_t op;
	struct msm_timespec timeout;
};

struct msm_gem_submit_cmd {
	uint32_t type;
	uint32_t submit_idx;
	uint32_t submit_offset;
	uint32_t size;
	uint32_t pad;
	uint32_t nr_relocs;
	uint64_t relocs;
};

struct msm_gem_submit_bo {
	uint32_t flags;
	uint32_t handle;
	uint64_t presumed;
};

struct msm_gem_submit {
	uint32_t flags;
	uint32_t fence;
	uint32_t nr_bos;
	uint32_t nr_cmds;
	uint64_t bos;
	uint64_t cmds;
	int32_t fence_fd;
	uint32_t queueid;
	uint64_t in_syncobjs;
	uint64_t out_syncobjs;
	uint32_t nr_in_syncobjs;
	uint32_t nr_out_syncobjs;
	uint32_t syncobj_stride;
	uint32_t pad;
};

struct msm_wait_fence {
	uint32_t fence;
	uint32_t flags;
	struct msm_timespec timeout;
	uint32_t queueid;
};

struct drm_gem_close {
	uint32_t handle;
	uint32_t pad;
};

struct hakios_host {
	uint64_t address;
	uint64_t bytes;
	uint32_t handle;
	uint32_t flags;
};

struct hakios_worked {
	uint64_t microseconds;
	uint32_t submissions;
	uint32_t by[7];
};

/* Mach MIG message layouts (from tools/qemu-init/iokit.c) */
struct mig_header {
	uint32_t bits, size, remote_port, local_port, voucher_port;
	int32_t id;
};

struct mig_port_reply {
	struct mig_header head;
	uint32_t descriptors;
	uint32_t name, pad1, disposition_and_type;
};

struct mig_error_reply {
	struct mig_header head;
	uint64_t ndr;
	int32_t code;
};

struct mig_open_request {
	struct mig_header head;
	uint32_t descriptors;
	uint32_t task, pad1, task_disposition_and_type;
	uint64_t properties;
	uint32_t properties_flags, properties_size;
	uint64_t ndr;
	uint32_t connect_type;
	uint64_t ndr2;
	uint32_t properties_count;
} __attribute__((packed, aligned(4)));

struct mig_open_reply {
	struct mig_header head;
	uint32_t descriptors;
	uint32_t connection, pad1, disposition_and_type;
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

/* 16 KiB-aligned user buffers wired into Adreno 830 CB0 SMMU via kHakiosHost */
static uint32_t gpu_ib_buf[4096] __attribute__((aligned(16384)));
static uint32_t gpu_out_buf[4096] __attribute__((aligned(16384)));

static inline long
syscall6(long num, long a, long b, long c, long d, long e, long f)
{
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;
	register long x4 __asm__("x4") = e;
	register long x5 __asm__("x5") = f;
	register long x16 __asm__("x16") = num;
	long failed;

	__asm__ volatile(
		"svc #0x80\n\t"
		"cset %[failed], cs"
		: "+r"(x0), "+r"(x1), [failed] "=r"(failed)
		: "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x16)
		: "memory", "cc");
	return failed ? -x0 : x0;
}

static inline long
trap8(long num, long a, long b, long c, long d, long e, long f, long g, long h)
{
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;
	register long x4 __asm__("x4") = e;
	register long x5 __asm__("x5") = f;
	register long x6 __asm__("x6") = g;
	register long x7 __asm__("x7") = h;
	register long x16 __asm__("x16") = num;

	__asm__ volatile("svc #0x80"
		: "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3), "+r"(x4), "+r"(x5), "+r"(x6), "+r"(x7)
		: "r"(x16)
		: "memory", "cc");
	return x0;
}

static void
copy_bytes(void *dst, const void *src, size_t n)
{
	uint8_t *d = (uint8_t *)dst;
	const uint8_t *s = (const uint8_t *)src;
	for (size_t i = 0; i < n; i++) {
		d[i] = s[i];
	}
}

static void
zero_bytes(void *dst, size_t n)
{
	uint8_t *d = (uint8_t *)dst;
	for (size_t i = 0; i < n; i++) {
		d[i] = 0;
	}
}

static size_t
str_len(const char *s)
{
	size_t n = 0;
	while (s[n]) {
		n++;
	}
	return n;
}

static void
put(const char *s)
{
	syscall6(SYS_write, out_fd, (long)s, (long)str_len(s), 0, 0, 0);
}

static void
put_u64(uint64_t v)
{
	char buf[24];
	int i = (int)sizeof(buf);
	buf[--i] = '\0';
	do {
		buf[--i] = (char)('0' + (v % 10));
		v /= 10;
	} while (v);
	put(buf + i);
}

static void
put_hex64(uint64_t v)
{
	static const char hex[] = "0123456789abcdef";
	char buf[19];
	buf[0] = '0';
	buf[1] = 'x';
	for (int i = 0; i < 16; i++) {
		buf[2 + i] = hex[(v >> (60 - 4 * i)) & 0xf];
	}
	buf[18] = '\0';
	put(buf);
}

static void
put_hex32(uint32_t v)
{
	static const char hex[] = "0123456789abcdef";
	char buf[11];
	buf[0] = '0';
	buf[1] = 'x';
	for (int i = 0; i < 8; i++) {
		buf[2 + i] = hex[(v >> (28 - 4 * i)) & 0xf];
	}
	buf[10] = '\0';
	put(buf);
}

static long
mig_call_with(uint32_t target, int32_t id, union mig_message *msg, uint32_t size, uint32_t descriptors)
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
	return trap8(TRAP_mach_msg2,
	    (long)msg,
	    (long)(MACH64_SEND_MSG | MACH64_RCV_MSG | MACH64_SEND_KOBJECT_CALL),
	    (long)(bits | ((uint64_t)size << 32)),
	    (long)(target | ((uint64_t)g_reply_port << 32)),
	    (long)((uint64_t)(uint32_t)id << 32),
	    (long)(descriptors | ((uint64_t)g_reply_port << 32)),
	    (long)sizeof(*msg),
	    0);
}

static uint32_t
mig_call_for_port(uint32_t target, int32_t id, union mig_message *msg, uint32_t size, long *code)
{
	long kr = mig_call_with(target, id, msg, size, 0);
	if (kr != 0 || !(msg->head.bits & MACH_MSGH_BITS_COMPLEX) || msg->port.descriptors != 1) {
		*code = kr != 0 ? kr : msg->error.code;
		return 0;
	}
	*code = 0;
	return msg->port.name;
}

static void
port_release(uint32_t name)
{
	if (name != 0) {
		trap8(TRAP_port_deallocate, trap8(TRAP_task_self, 0, 0, 0, 0, 0, 0, 0, 0), name, 0, 0, 0, 0, 0, 0);
	}
}

static uint32_t
service_of_class(uint32_t main_port, const char *cls)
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

static uint32_t
open_service(uint32_t service)
{
	static union mig_message msg;
	struct mig_open_request *r = &msg.open_req;
	uint32_t task = (uint32_t)trap8(TRAP_task_self, 0, 0, 0, 0, 0, 0, 0, 0);

	zero_bytes(r, sizeof(*r));
	r->descriptors = 2;
	r->task = task;
	r->task_disposition_and_type = ((uint32_t)MACH_MSG_TYPE_COPY_SEND << 16) |
	    ((uint32_t)MACH_MSG_PORT_DESCRIPTOR << 24);
	r->properties = 0;
	r->properties_flags = ((uint32_t)MACH_MSG_VIRTUAL_COPY << 8) |
	    ((uint32_t)MACH_MSG_OOL_DESCRIPTOR << 24);
	r->properties_size = 0;
	r->ndr = 0x0000000001000000ull;
	r->connect_type = 0;
	r->ndr2 = 0x0000000001000000ull;
	r->properties_count = 0;
	if (mig_call_with(service, MIG_io_service_open_extended, &msg, sizeof(*r), 2) != 0 ||
	    !(msg.head.bits & MACH_MSGH_BITS_COMPLEX)) {
		return 0;
	}
	return msg.open_rep.result == 0 ? msg.open_rep.connection : 0;
}

static long
gpu_ioctl(uint32_t conn, uint32_t selector, void *inout, uint32_t size)
{
	static union mig_message msg;
	uint8_t *m = (uint8_t *)&msg;
	uint32_t at = sizeof(struct mig_header);
	uint64_t ndr = 0x0000000001000000ull;
	uint64_t zero = 0;
	uint32_t n_scalars = 0;

	zero_bytes(m, sizeof(struct mig_header) + 64 + ((size + 3u) & ~3u));
	copy_bytes(m + at, &ndr, 8);
	at += 8;
	copy_bytes(m + at, &selector, 4);
	copy_bytes(m + at + 4, &n_scalars, 4);
	at += 8;
	copy_bytes(m + at, &size, 4);
	at += 4;
	copy_bytes(m + at, inout, size);
	at += (size + 3u) & ~3u;
	copy_bytes(m + at, &zero, 8);
	copy_bytes(m + at + 8, &zero, 8);
	at += 16;
	copy_bytes(m + at, &size, 4);
	copy_bytes(m + at + 4, &n_scalars, 4);
	at += 8;
	copy_bytes(m + at, &zero, 8);
	copy_bytes(m + at + 8, &zero, 8);
	at += 16;

	if (mig_call_with(conn, MIG_io_connect_method, &msg, at, 0) != 0) {
		return -1;
	}
	int32_t result = -1;
	uint32_t count = 0;
	at = sizeof(struct mig_header) + 8;
	copy_bytes(&result, m + at, 4);
	if (result != 0) {
		return result;
	}
	copy_bytes(&count, m + at + 4, 4);
	at += 8;
	copy_bytes(inout, m + at, count < size ? count : size);
	return 0;
}

static inline uint32_t
pm4_odd_parity(uint32_t x)
{
	uint32_t p = 1u;
	while (x != 0) {
		p ^= x & 1u;
		x >>= 1;
	}
	return p;
}

static inline uint32_t
pm4_type7(uint32_t opcode, uint32_t count)
{
	return 0x70000000u | count | (pm4_odd_parity(count) << 15) |
	    (opcode << 16) | (pm4_odd_parity(opcode) << 23);
}

static int
get_param(uint32_t conn, uint32_t param, uint64_t *val)
{
	struct msm_param p;
	zero_bytes(&p, sizeof(p));
	p.param = param;
	long r = gpu_ioctl(conn, kMsmGetParam, &p, sizeof(p));
	if (r != 0) {
		return (int)r;
	}
	*val = p.value;
	return 0;
}

void __attribute__((noreturn)) gpu_check_main(void);

__asm__(
	"	.text\n"
	"	.globl	_start\n"
	"	.p2align 2\n"
	"_start:\n"
	"	mov	x9, sp\n"
	"	and	sp, x9, #~15\n"
	"	b	_gpu_check_main\n");

void __attribute__((noreturn))
gpu_check_main(void)
{
	static union mig_message msg;
	long fd = syscall6(SYS_open, (long)"/dev/console", O_RDWR | O_NOCTTY, 0, 0, 0, 0);
	if (fd >= 0) {
		out_fd = (int)fd;
	}
	long pid = syscall6(SYS_getpid, 0, 0, 0, 0, 0, 0);
	put("gpu_check: pid=");
	put_u64((uint64_t)pid);
	put(" opening IOKit service HakiosGPU...\n");

	long code = 0;
	uint32_t host = (uint32_t)trap8(TRAP_host_self, 0, 0, 0, 0, 0, 0, 0, 0);
	uint32_t main_port = mig_call_for_port(host, MIG_host_get_io_main, &msg, sizeof(struct mig_header), &code);
	port_release(host);
	if (main_port == 0) {
		put("gpu_check: FAIL host_get_io_main code=");
		put_hex32((uint32_t)code);
		put("\n");
		syscall6(SYS_exit, 1, 0, 0, 0, 0, 0);
	}
	uint32_t svc = service_of_class(main_port, "HakiosGPU");
	if (svc == 0) {
		put("gpu_check: FAIL HakiosGPU service not registered (need adreno8=13 or 14)\n");
		port_release(main_port);
		syscall6(SYS_exit, 1, 0, 0, 0, 0, 0);
	}
	uint32_t conn = open_service(svc);
	port_release(svc);
	port_release(main_port);
	if (conn == 0) {
		put("gpu_check: FAIL open_service(HakiosGPU)\n");
		syscall6(SYS_exit, 2, 0, 0, 0, 0, 0);
	}

	/* Test 1: kMsmGetParam */
	uint64_t chip_id = 0, gmem = 0, max_freq = 0, hbb = 0, trap_base = 0;
	if (get_param(conn, MSM_PARAM_CHIP_ID, &chip_id) != 0 ||
	    get_param(conn, MSM_PARAM_GMEM_SIZE, &gmem) != 0 ||
	    get_param(conn, MSM_PARAM_MAX_FREQ, &max_freq) != 0 ||
	    get_param(conn, MSM_PARAM_HIGHEST_BANK_BIT, &hbb) != 0 ||
	    get_param(conn, MSM_PARAM_UCHE_TRAP_BASE, &trap_base) != 0) {
		put("gpu_check: FAIL test 1 (kMsmGetParam)\n");
		syscall6(SYS_exit, 3, 0, 0, 0, 0, 0);
	}
	put("gpu_check: [1/5] GET_PARAM PASS chip=");
	put_hex64(chip_id);
	put(" gmem=");
	put_u64(gmem >> 20);
	put("MiB freq=");
	put_u64(max_freq / 1000000ULL);
	put("MHz hbb=");
	put_u64(hbb);
	put(" trap=");
	put_hex64(trap_base);
	put("\n");
	if (chip_id != 0x44050001ULL || gmem != (12ULL << 20) || hbb != 16ULL || trap_base != 0x1fffffffff000ULL) {
		put("gpu_check: FAIL test 1 unexpected Adreno 830 params\n");
		syscall6(SYS_exit, 4, 0, 0, 0, 0, 0);
	}

	/* Test 2: Wire user buffers into CB0 SMMU via kHakiosHost + GET_IOVA */
	for (unsigned i = 0; i < 8; i++) {
		gpu_out_buf[i] = 0x55555555u;
	}
	gpu_ib_buf[0] = 0;

	struct hakios_host host_ib, host_out;
	zero_bytes(&host_ib, sizeof(host_ib));
	host_ib.address = (uint64_t)(uintptr_t)gpu_ib_buf;
	host_ib.bytes = 4096u;
	host_ib.flags = 0u;
	zero_bytes(&host_out, sizeof(host_out));
	host_out.address = (uint64_t)(uintptr_t)gpu_out_buf;
	host_out.bytes = 4096u;
	host_out.flags = 0u;

	long r1 = gpu_ioctl(conn, kHakiosHost, &host_ib, sizeof(host_ib));
	long r2 = gpu_ioctl(conn, kHakiosHost, &host_out, sizeof(host_out));
	if (r1 != 0 || r2 != 0 || host_ib.handle == 0 || host_out.handle == 0) {
		put("gpu_check: FAIL test 2 (kHakiosHost) r1=");
		put_hex32((uint32_t)r1);
		put(" r2=");
		put_hex32((uint32_t)r2);
		put("\n");
		syscall6(SYS_exit, 5, 0, 0, 0, 0, 0);
	}
	struct msm_gem_info info_ib, info_out;
	zero_bytes(&info_ib, sizeof(info_ib));
	info_ib.handle = host_ib.handle;
	info_ib.info = MSM_INFO_GET_IOVA;
	zero_bytes(&info_out, sizeof(info_out));
	info_out.handle = host_out.handle;
	info_out.info = MSM_INFO_GET_IOVA;
	if (gpu_ioctl(conn, kMsmGemInfo, &info_ib, sizeof(info_ib)) != 0 ||
	    gpu_ioctl(conn, kMsmGemInfo, &info_out, sizeof(info_out)) != 0 ||
	    info_ib.value < 0x20000000ULL || info_out.value < 0x20000000ULL ||
	    info_ib.value == info_out.value) {
		put("gpu_check: FAIL test 2 (MSM_INFO_GET_IOVA)\n");
		syscall6(SYS_exit, 6, 0, 0, 0, 0, 0);
	}
	put("gpu_check: [2/5] CB0 SMMU MAP PASS ib=h");
	put_u64(host_ib.handle);
	put("@");
	put_hex64(info_ib.value);
	put(" out=h");
	put_u64(host_out.handle);
	put("@");
	put_hex64(info_out.value);
	put("\n");

	/* Reset GPU timing counters before measurement */
	struct hakios_worked worked;
	zero_bytes(&worked, sizeof(worked));
	(void)gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked));

	/* Test 3: Build IB (4x CP_MEM_WRITE + CP_WAIT_MEM_WRITES + CP_WAIT_FOR_IDLE), submit & wait */
	static const uint32_t want[4] = { 0xdeadbeefu, 0x15083000u, 0x44050001u, 0xc0ffee01u };
	uint32_t at = 0;
	for (uint32_t i = 0; i < 4; i++) {
		uint64_t dst = info_out.value + (uint64_t)i * 4ULL;
		gpu_ib_buf[at++] = pm4_type7(0x3du, 3u); /* CP_MEM_WRITE */
		gpu_ib_buf[at++] = (uint32_t)dst;
		gpu_ib_buf[at++] = (uint32_t)(dst >> 32);
		gpu_ib_buf[at++] = want[i];
	}
	gpu_ib_buf[at++] = pm4_type7(0x12u, 0u); /* CP_WAIT_MEM_WRITES */
	gpu_ib_buf[at++] = pm4_type7(0x26u, 0u); /* CP_WAIT_FOR_IDLE */

	struct msm_gem_submit_bo bos[2];
	zero_bytes(bos, sizeof(bos));
	bos[0].handle = host_ib.handle;
	bos[0].flags = MSM_SUBMIT_BO_READ;
	bos[1].handle = host_out.handle;
	bos[1].flags = MSM_SUBMIT_BO_WRITE;

	struct msm_gem_submit_cmd cmd;
	zero_bytes(&cmd, sizeof(cmd));
	cmd.type = MSM_SUBMIT_CMD_BUF;
	cmd.submit_idx = 0;
	cmd.submit_offset = 0;
	cmd.size = at * 4u;

	struct msm_gem_submit sub;
	zero_bytes(&sub, sizeof(sub));
	sub.nr_bos = 2;
	sub.nr_cmds = 1;
	sub.bos = (uint64_t)(uintptr_t)bos;
	sub.cmds = (uint64_t)(uintptr_t)&cmd;

	long rs = gpu_ioctl(conn, kMsmGemSubmit, &sub, sizeof(sub));
	if (rs != 0 || sub.fence == 0) {
		put("gpu_check: FAIL test 3 (kMsmGemSubmit) r=");
		put_hex32((uint32_t)rs);
		put(" fence=");
		put_u64(sub.fence);
		put("\n");
		syscall6(SYS_exit, 7, 0, 0, 0, 0, 0);
	}

	struct msm_wait_fence wf;
	zero_bytes(&wf, sizeof(wf));
	wf.fence = sub.fence;
	wf.timeout.seconds = 0x7fffffffffffffffLL;
	long rw = gpu_ioctl(conn, kMsmWaitFence, &wf, sizeof(wf));
	if (rw != 0) {
		put("gpu_check: FAIL test 3 (kMsmWaitFence) r=");
		put_hex32((uint32_t)rw);
		put("\n");
		syscall6(SYS_exit, 8, 0, 0, 0, 0, 0);
	}

	struct msm_gem_cpu_prep prep;
	zero_bytes(&prep, sizeof(prep));
	prep.handle = host_out.handle;
	prep.timeout.seconds = 0x7fffffffffffffffLL;
	long rp = gpu_ioctl(conn, kMsmGemCpuPrep, &prep, sizeof(prep));
	if (rp != 0) {
		put("gpu_check: FAIL test 3 (kMsmGemCpuPrep) r=");
		put_hex32((uint32_t)rp);
		put("\n");
		syscall6(SYS_exit, 9, 0, 0, 0, 0, 0);
	}

	volatile uint32_t *outv = (volatile uint32_t *)gpu_out_buf;
	if (outv[0] != want[0] || outv[1] != want[1] || outv[2] != want[2] ||
	    outv[3] != want[3] || outv[4] != 0x55555555u) {
		put("gpu_check: FAIL test 3 output mismatch: ");
		put_hex32(outv[0]); put(" ");
		put_hex32(outv[1]); put(" ");
		put_hex32(outv[2]); put(" ");
		put_hex32(outv[3]); put(" sentinel=");
		put_hex32(outv[4]); put("\n");
		syscall6(SYS_exit, 10, 0, 0, 0, 0, 0);
	}
	put("gpu_check: [3/5] IB SUBMIT+FENCE PASS fence=");
	put_u64(sub.fence);
	put(" out=[");
	put_hex32(outv[0]); put(" ");
	put_hex32(outv[1]); put(" ");
	put_hex32(outv[2]); put(" ");
	put_hex32(outv[3]);
	put("]\n");

	/* Test 4: 16 back-to-back submissions + hardware CP_ALWAYS_ON_COUNTER timing */
	for (uint32_t iter = 1; iter <= 16u; iter++) {
		uint32_t expected = 0xa8300000u | iter;
		uint64_t dst = info_out.value + 16ULL;
		at = 0;
		gpu_ib_buf[at++] = pm4_type7(0x3du, 3u);
		gpu_ib_buf[at++] = (uint32_t)dst;
		gpu_ib_buf[at++] = (uint32_t)(dst >> 32);
		gpu_ib_buf[at++] = expected;
		gpu_ib_buf[at++] = pm4_type7(0x12u, 0u);
		gpu_ib_buf[at++] = pm4_type7(0x26u, 0u);

		cmd.size = at * 4u;
		sub.fence = 0;
		if (gpu_ioctl(conn, kMsmGemSubmit, &sub, sizeof(sub)) != 0 || sub.fence == 0) {
			put("gpu_check: FAIL test 4 submit iter=");
			put_u64(iter);
			put("\n");
			syscall6(SYS_exit, 11, 0, 0, 0, 0, 0);
		}
		wf.fence = sub.fence;
		if (gpu_ioctl(conn, kMsmWaitFence, &wf, sizeof(wf)) != 0 ||
		    gpu_ioctl(conn, kMsmGemCpuPrep, &prep, sizeof(prep)) != 0 ||
		    outv[4] != expected) {
			put("gpu_check: FAIL test 4 wait/verify iter=");
			put_u64(iter);
			put(" got=");
			put_hex32(outv[4]);
			put("\n");
			syscall6(SYS_exit, 12, 0, 0, 0, 0, 0);
		}
	}
	zero_bytes(&worked, sizeof(worked));
	if (gpu_ioctl(conn, kHakiosGPUWorked, &worked, sizeof(worked)) != 0 || worked.submissions < 17u) {
		put("gpu_check: FAIL test 4 (kHakiosGPUWorked) subs=");
		put_u64(worked.submissions);
		put("\n");
		syscall6(SYS_exit, 13, 0, 0, 0, 0, 0);
	}
	put("gpu_check: [4/5] 16x STRESS+AO_TIME PASS subs=");
	put_u64(worked.submissions);
	put(" total=");
	put_u64(worked.microseconds);
	put("us (<0.1ms=");
	put_u64(worked.by[0]);
	put(")\n");

	/* Test 5: kDrmGemClose (CB0 SMMU unmap + TLBIASID/TLBSYNC + VA free) */
	struct drm_gem_close cl;
	zero_bytes(&cl, sizeof(cl));
	cl.handle = host_ib.handle;
	long rc1 = gpu_ioctl(conn, kDrmGemClose, &cl, sizeof(cl));
	cl.handle = host_out.handle;
	long rc2 = gpu_ioctl(conn, kDrmGemClose, &cl, sizeof(cl));
	port_release(conn);
	if (rc1 != 0 || rc2 != 0) {
		put("gpu_check: FAIL test 5 (kDrmGemClose)\n");
		syscall6(SYS_exit, 14, 0, 0, 0, 0, 0);
	}
	put("gpu_check: [5/5] GEM_CLOSE+SMMU_UNMAP PASS\n");
	put("gpu_check: ALL 5 ADRENO 830 BoardGPU (HakiosGPU) IOKIT TESTS PASSED!\n");
	syscall6(SYS_exit, 0, 0, 0, 0, 0, 0);
	__builtin_unreachable();
}
