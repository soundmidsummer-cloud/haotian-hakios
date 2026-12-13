/*
 * tools/pac_check.c -- Freestanding arm64e (CPU_SUBTYPE_ARM64E) hardware PAC
 * verification binary for Xiaomi 15 Pro (haotian / SM8750 Oryon) and QEMU
 * (cortex-a710).
 *
 * Built as a static Mach-O 64-bit arm64e executable with no libc/dyld and no
 * global function-pointer tables via `xcrun --sdk iphoneos clang -arch arm64e
 * -static -nostdlib -ffreestanding -Wl,-e,_start -Wl,-pagezero_size,0x100000000`
 * to produce a standalone /sbin/pac_check.
 *
 * Verifies 4 properties end-to-end under XNU HAS_STD_PAC:
 *   1. Function pointer signing & authenticated call (pacia/autia + blraa).
 *   2. IB/DA/DB pointer authentication round-trips + pacga generic MAC.
 *   3. Per-process key stability across 4,000 syscalls (EL0<->EL1 key swaps)
 *      and compute loops (timer interrupts / SMP scheduling).
 *   4. Hardware enforcement: a forked child that corrupts a pacibsp-signed
 *      return address before retab MUST be killed by a signal (SIGBUS/SIGSEGV/
 *      SIGILL), never returning cleanly.
 */
#include <stdint.h>

#define SYS_exit    1
#define SYS_fork    2
#define SYS_write   4
#define SYS_open    5
#define SYS_wait4   7
#define SYS_getpid  20

#define O_RDWR      2
#define O_NOCTTY    0x20000

static int out_fd = 1;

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
syscall_fork(int *in_child)
{
	register long x0 __asm__("x0") = 0;
	register long x1 __asm__("x1") = 0;
	register long x16 __asm__("x16") = SYS_fork;
	long failed;

	__asm__ volatile(
		"svc #0x80\n\t"
		"cset %[failed], cs"
		: "+r"(x0), "+r"(x1), [failed] "=r"(failed)
		: "r"(x16)
		: "memory", "cc");
	*in_child = !failed && x1 != 0;
	return failed ? -x0 : x0;
}

static void
put(const char *s)
{
	long n = 0;
	while (s[n]) {
		n++;
	}
	syscall6(SYS_write, out_fd, (long)s, n, 0, 0, 0);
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

static volatile int target_called;
static volatile uint64_t sample_data_word = 0x55aa1234ULL;

static void __attribute__((noinline, used))
pac_target(void)
{
	target_called++;
}

static int
test_ia_blraa(void)
{
	uint64_t roundtrip_ok = 0, changed = 0, signed_val = 0;

	__asm__ volatile(
		".arch_extension pauth\n\t"
		"adrp x9, _pac_target@PAGE\n\t"
		"add  x9, x9, _pac_target@PAGEOFF\n\t"
		"mov  x10, x9\n\t"
		"mov  x11, #0x1234\n\t"
		"pacia x9, x11\n\t"
		"mov  %2, x9\n\t"
		"cmp  x9, x10\n\t"
		"cset %w1, ne\n\t"
		"autia x9, x11\n\t"
		"cmp  x9, x10\n\t"
		"cset %w0, eq\n\t"
		: "=r"(roundtrip_ok), "=r"(changed), "=r"(signed_val)
		:
		: "x9", "x10", "x11", "cc");

	if (!changed || !roundtrip_ok) {
		put("pac_check: [1] FAIL pacia/autia roundtrip\n");
		return 1;
	}

	target_called = 0;
	__asm__ volatile(
		".arch_extension pauth\n\t"
		"adrp x9, _pac_target@PAGE\n\t"
		"add  x9, x9, _pac_target@PAGEOFF\n\t"
		"mov  x11, #0x1234\n\t"
		"pacia x9, x11\n\t"
		"blraa x9, x11\n\t"
		:
		:
		: "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9",
		  "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17",
		  "x30", "memory", "cc");

	if (target_called != 1) {
		put("pac_check: [1] FAIL blraa did not invoke target\n");
		return 1;
	}

	put("pac_check: [1] PASS pacia/autia + blraa (signed=");
	put_hex64(signed_val);
	put(")\n");
	return 0;
}

static int
test_ib_da_db_ga(void)
{
	uint64_t raw_i = 0x0000000100004000ULL;
	uint64_t raw_d = (uint64_t)(uintptr_t)&sample_data_word;
	uint64_t mod = 0x5678ULL;
	uint64_t ib = raw_i, da = raw_d, db = raw_d;
	uint64_t ib_s, da_s, db_s;

	__asm__ volatile(".arch_extension pauth\n\tpacib %0, %1" : "+r"(ib) : "r"(mod));
	ib_s = ib;
	__asm__ volatile(".arch_extension pauth\n\tautib %0, %1" : "+r"(ib) : "r"(mod));

	__asm__ volatile(".arch_extension pauth\n\tpacda %0, %1" : "+r"(da) : "r"(mod));
	da_s = da;
	__asm__ volatile(".arch_extension pauth\n\tautda %0, %1" : "+r"(da) : "r"(mod));

	__asm__ volatile(".arch_extension pauth\n\tpacdb %0, %1" : "+r"(db) : "r"(mod));
	db_s = db;
	__asm__ volatile(".arch_extension pauth\n\tautdb %0, %1" : "+r"(db) : "r"(mod));

	if (ib_s == raw_i || ib != raw_i ||
	    da_s == raw_d || da != raw_d ||
	    db_s == raw_d || db != raw_d) {
		put("pac_check: [2] FAIL pacib/pacda/pacdb roundtrip\n");
		return 1;
	}

	uint64_t m1, m2, m3;
	__asm__ volatile(".arch_extension pauth\n\tpacga %0, %1, %2" : "=r"(m1) : "r"(0x1111ULL), "r"(0ULL));
	__asm__ volatile(".arch_extension pauth\n\tpacga %0, %1, %2" : "=r"(m2) : "r"(0x2222ULL), "r"(0ULL));
	__asm__ volatile(".arch_extension pauth\n\tpacga %0, %1, %2" : "=r"(m3) : "r"(0x1111ULL), "r"(0ULL));

	if ((m1 >> 32) == 0 || m1 != m3 || m1 == m2) {
		put("pac_check: [2] FAIL pacga MAC check\n");
		return 1;
	}

	put("pac_check: [2] PASS pacib/pacda/pacdb + pacga (ga=");
	put_hex64(m1 >> 32);
	put(" vs ");
	put_hex64(m2 >> 32);
	put(")\n");
	return 0;
}

struct sig4 {
	uint64_t ia, ib, da, ga;
};

static void
sign4(struct sig4 *s)
{
	uint64_t p = 0x0000000100004000ULL, m = 0x1234ULL;
	uint64_t ia = p, ib = p, da = p, ga = 0;

	__asm__ volatile(".arch_extension pauth\n\tpacia %0, %1" : "+r"(ia) : "r"(m));
	__asm__ volatile(".arch_extension pauth\n\tpacib %0, %1" : "+r"(ib) : "r"(m));
	__asm__ volatile(".arch_extension pauth\n\tpacda %0, %1" : "+r"(da) : "r"(m));
	__asm__ volatile(".arch_extension pauth\n\tpacga %0, %1, %2" : "=r"(ga) : "r"(p), "r"(m));
	s->ia = ia;
	s->ib = ib;
	s->da = da;
	s->ga = ga;
}

static int
test_key_stability(void)
{
	struct sig4 first, now;
	uint64_t bad_ia = 0, bad_ib = 0, bad_da = 0, bad_ga = 0;
	volatile uint64_t sink = 0;

	sign4(&first);
	for (int i = 0; i < 4000; i++) {
		(void)syscall6(SYS_getpid, 0, 0, 0, 0, 0, 0);
		sign4(&now);
		bad_ia += (now.ia != first.ia);
		bad_ib += (now.ib != first.ib);
		bad_da += (now.da != first.da);
		bad_ga += (now.ga != first.ga);
	}
	for (int i = 0; i < 20; i++) {
		for (uint64_t k = 0; k < 50000; k++) {
			sink += k;
		}
		sign4(&now);
		bad_ia += (now.ia != first.ia);
		bad_ib += (now.ib != first.ib);
		bad_da += (now.da != first.da);
		bad_ga += (now.ga != first.ga);
	}
	(void)sink;

	if (bad_ia | bad_ib | bad_da | bad_ga) {
		put("pac_check: [3] FAIL key drift ia=");
		put_u64(bad_ia);
		put(" ib=");
		put_u64(bad_ib);
		put(" da=");
		put_u64(bad_da);
		put(" ga=");
		put_u64(bad_ga);
		put("\n");
		return 1;
	}

	put("pac_check: [3] PASS 4020 rounds key stability (ia=");
	put_hex64(first.ia);
	put(" ib=");
	put_hex64(first.ib);
	put(")\n");
	return 0;
}

__attribute__((naked, noinline))
static void
bent_return(void)
{
	__asm__ volatile(
		".arch_extension pauth\n\t"
		"pacibsp\n\t"
		"stp x29, x30, [sp, #-16]!\n\t"
		"mov x29, sp\n\t"
		"ldr x9, [sp, #8]\n\t"
		"add x9, x9, #8\n\t"
		"str x9, [sp, #8]\n\t"
		"ldp x29, x30, [sp], #16\n\t"
		"retab\n\t");
}

static int
test_bent_return_fault(void)
{
	int in_child = 0;
	long pid = syscall_fork(&in_child);
	if (pid < 0) {
		put("pac_check: [4] FAIL fork failed\n");
		return 1;
	}
	if (in_child) {
		bent_return();
		put("pac_check: [4] FAIL bent_return survived retab!\n");
		syscall6(SYS_exit, 42, 0, 0, 0, 0, 0);
		for (;;) {
		}
	}

	int status = 0;
	long waited = syscall6(SYS_wait4, pid, (long)&status, 0, 0, 0, 0);
	if (waited != pid) {
		put("pac_check: [4] FAIL wait4 mismatch\n");
		return 1;
	}

	int sig = status & 0x7f;
	if (sig == 0 || sig == 0x7f) {
		put("pac_check: [4] FAIL child not killed by signal (status=");
		put_hex64((uint64_t)(unsigned int)status);
		put(")\n");
		return 1;
	}

	put("pac_check: [4] PASS bent_return fault enforced (child pid=");
	put_u64((uint64_t)pid);
	put(" killed by sig=");
	put_u64((uint64_t)sig);
	put(")\n");
	return 0;
}

void pac_check_main(void);

__asm__(
	"	.text\n"
	"	.globl	_start\n"
	"	.p2align 2\n"
	"_start:\n"
	"	mov	x9, sp\n"
	"	and	sp, x9, #~15\n"
	"	b	_pac_check_main\n");

void
pac_check_main(void)
{
	long fd = syscall6(SYS_open, (long)"/dev/console", O_RDWR | O_NOCTTY, 0, 0, 0, 0);
	if (fd >= 0) {
		out_fd = (int)fd;
	}

	long pid = syscall6(SYS_getpid, 0, 0, 0, 0, 0, 0);
	put("pac_check: arm64e pid=");
	put_u64((uint64_t)pid);
	put(" (CPU_SUBTYPE_ARM64E, native hardware PAC)\n");

	int fails = 0;
	fails += test_ia_blraa();
	fails += test_ib_da_db_ga();
	fails += test_key_stability();
	fails += test_bent_return_fault();

	if (fails == 0) {
		put("pac_check: ALL 4 ARM64E HARDWARE PAC TESTS PASSED!\n");
	} else {
		put("pac_check: FAILED (");
		put_u64((uint64_t)fails);
		put(" failures)\n");
	}

	syscall6(SYS_exit, fails ? 1 : 0, 0, 0, 0, 0, 0);
	for (;;) {
	}
}
