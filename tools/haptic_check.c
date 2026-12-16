/*
 * tools/haptic_check.c -- Freestanding arm64e (CPU_SUBTYPE_ARM64E) level-B
 * haptics check for Xiaomi 15 Pro (haotian / SM8750): writes test PCM to
 * /dev/hakios-haptic (drivers/board/cs35l43.c, boot-arg cs35l43=5) and lets
 * the CS40L26A driver's own state machine play it on the motor.
 *
 * Static Mach-O executable with no libc/dyld (raw Darwin syscalls, the same
 * svc #0x80 entry and numbers as tools/gpu_check.c; the sleep is SYS_select
 * with a struct timeval, the same as tools/qemu-init/text.c).
 *
 * The node is write-only, non-blocking, and takes raw S16 mono little-endian
 * samples at 48 kHz nominal, frames * 2 bytes per write(), exactly what the
 * HAL plugin (components/audio/audio_plugin.c: actuator_write()) writes.
 * The driver parses the stream in <= 512-byte chunks and does not care how a
 * write() is split; what drives it is wall-clock time:
 *   - peak |sample| > 64 (CS40_SILENT_BELOW) is an active waveform;
 *   - an onset is followed by the 32 ms tap after CS40_SETTLE_US (4 ms);
 *   - active samples more than CS40_TAP_US (60 ms) after the tap put it in
 *     LOOP (200 ms buzz, renewed every 180 ms, capped at 1000 ms, 6 s heat);
 *   - activity is "still there" only within CS40_ACTIVE_US (30 ms) of the
 *     last active write, so a held tone must be written in paced chunks.
 * Amplitude does not select a drive level.
 *
 * Modes:
 *   tap        one 32 ms 130 Hz sine burst (1536 frames, peak 8000), then
 *              20 ms of silence (960 zero frames); one write() per buffer.
 *   hold [MS]  130 Hz sine as 480-frame (10 ms) chunks, one write() followed
 *              by a ~10 ms sleep, for MS ms clamped to 100..500 (default
 *              300), then one 480-frame silence chunk.
 *   seq [N]    N taps, 250 ms apart, N clamped to 1..5 (default 2).
 *
 * Caps: total duration <= 3 s, <= 5 pulses.  No ioctl, no read, no new
 * registers, no sysctl, no reboot; the only files touched are the node and
 * (optionally) /dev/console for output.
 *
 * Exit codes: 0 ok, 2 open failed, 3 write failed or short, 4 usage,
 * 5 timeout (sleep failed or the 3 s guard tripped).
 */
#include <stddef.h>
#include <stdint.h>

#define SYS_exit        1
#define SYS_write       4
#define SYS_open        5
#define SYS_close       6
#define SYS_select      93
#define SYS_gettimeofday 116

#define O_RDWR          2
#define O_WRONLY        1
#define O_NONBLOCK      4
#define O_NOCTTY        0x20000

#define HAPTIC_NODE     "/dev/hakios-haptic"

#define WAVE_FRAMES     4800u   /* 100 ms: 13 whole cycles of 130 Hz at 48 kHz */
#define WAVE_PEAK       8000
#define TAP_FRAMES      1536u   /* 32 ms of 130 Hz tone: the driver's tap length */
#define GAP_FRAMES      960u    /* 20 ms of silence after a tap */
#define CHUNK_FRAMES    480u    /* 10 ms: the HAL's I/O cycle */
#define HOLD_PACE_MS    10u
#define HOLD_MIN_MS     100u
#define HOLD_MAX_MS     500u
#define HOLD_DEF_MS     300u
#define SEQ_MIN         1u
#define SEQ_MAX         5u
#define SEQ_DEF         2u
#define SEQ_GAP_MS      250u
#define TAP_SETTLE_MS   80u
#define MAX_TOTAL_US    3000000LL

static int out_fd = 1;
static int16_t g_wave[WAVE_FRAMES];     /* one period-aligned 100 ms block of 130 Hz sine */
static int16_t g_zero[GAP_FRAMES];
static int64_t g_start_us;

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

static size_t
str_len(const char *s)
{
	size_t n = 0;

	while (s[n] != '\0') {
		n++;
	}
	return n;
}

static int
str_same(const char *a, const char *b)
{
	while (*a != '\0' && *a == *b) {
		a++;
		b++;
	}
	return *a == *b;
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
	} while (v != 0);
	put(buf + i);
}

/* microseconds since 1970 (struct timeval: 64-bit seconds, then 32-bit microseconds) */
static int64_t
now_us(void)
{
	int64_t tv[2] = { 0, 0 };

	syscall6(SYS_gettimeofday, (long)tv, 0, 0, 0, 0, 0);
	return tv[0] * 1000000 + (int64_t)(int32_t)tv[1];
}

/* sleep US microseconds with SYS_select and a timeval, as tools/qemu-init/text.c does */
static long
sleep_us(int64_t us)
{
	int64_t tv[2];

	tv[0] = us / 1000000;
	tv[1] = us % 1000000;
	if (tv[1] < 0) {
		tv[1] = 0;
	}
	return syscall6(SYS_select, 0, 0, 0, 0, (long)tv, 0);
}

static uint32_t
peak_of(const int16_t *p, unsigned frames)
{
	uint32_t peak = 0;

	for (unsigned i = 0; i < frames; i++) {
		uint32_t v = p[i] < 0 ? (uint32_t)(-(int32_t)p[i]) : (uint32_t)p[i];

		if (v > peak) {
			peak = v;
		}
	}
	return peak;
}

/*
 * 130 Hz at 48 kHz as a two-pass rotation oscillator (only + - * on double: no libm).
 * Pass 1 finds the largest |sample| of the 4800-sample (13-cycle) block; pass 2
 * scales by 8000 / that maximum, so the block's peak is exactly +/-8000.
 * Step angle 2*pi*130/48000: cos = 0.99985521502657393, sin = 0.01701613893230685.
 */
static void
fill_wave(void)
{
	const double cd = 0.99985521502657393;
	const double sd = 0.01701613893230685;
	double c = 1.0, s = 0.0, maxv = 0.0, scale;

	for (unsigned i = 0; i < WAVE_FRAMES; i++) {
		double a = s < 0.0 ? -s : s;
		double nc;

		if (a > maxv) {
			maxv = a;
		}
		nc = c * cd - s * sd;
		s = s * cd + c * sd;
		c = nc;
	}
	scale = (double)WAVE_PEAK / maxv;
	c = 1.0;
	s = 0.0;
	for (unsigned i = 0; i < WAVE_FRAMES; i++) {
		double v = s * scale;
		double nc;

		g_wave[i] = (int16_t)(v >= 0.0 ? v + 0.5 : v - 0.5);
		nc = c * cd - s * sd;
		s = s * cd + c * sd;
		c = nc;
	}
	for (unsigned i = 0; i < GAP_FRAMES; i++) {
		g_zero[i] = 0;
	}
}

/* One write() of FRAMES frames (FRAMES * 2 bytes) from BUF. 0 on success; -1 after printing why. */
static int
write_frames(int fd, const int16_t *buf, unsigned frames, const char *what, unsigned index)
{
	uint32_t bytes = frames * 2u;
	long w = syscall6(SYS_write, fd, (long)buf, (long)bytes, 0, 0, 0);

	if (w < 0) {
		put("haptic_check: FAIL ");
		put(what);
		put(" write failed: errno=");
		put_u64((uint64_t)(-w));
		put("\n");
		return -1;
	}
	if ((uint32_t)w != bytes) {
		put("haptic_check: FAIL ");
		put(what);
		put(" short write: ");
		put_u64((uint64_t)w);
		put(" of ");
		put_u64((uint64_t)bytes);
		put(" bytes\n");
		return -1;
	}
	put("haptic_check: ");
	put(what);
	put(" ");
	put_u64((uint64_t)index);
	put(": wrote ");
	put_u64((uint64_t)w);
	put("/");
	put_u64((uint64_t)bytes);
	put(" bytes (");
	put_u64((uint64_t)frames);
	put(" frames)\n");
	return 0;
}

/* Sleep MS milliseconds, then enforce the 3 s whole-run cap. 0 ok; -1 after printing why (timeout). */
static int
pause_ms(unsigned ms)
{
	long r = sleep_us((int64_t)ms * 1000);
	int64_t elapsed;

	if (r < 0) {
		put("haptic_check: FAIL timeout: sleep failed, errno=");
		put_u64((uint64_t)(-r));
		put("\n");
		return -1;
	}
	elapsed = now_us() - g_start_us;
	if (elapsed > MAX_TOTAL_US) {
		put("haptic_check: FAIL timeout: elapsed ");
		put_u64((uint64_t)(elapsed / 1000));
		put(" ms exceeds the ");
		put_u64((uint64_t)(MAX_TOTAL_US / 1000));
		put(" ms cap\n");
		return -1;
	}
	return 0;
}

static int
parse_uint(const char *s, unsigned *out)
{
	unsigned v = 0;

	if (*s == '\0') {
		return -1;
	}
	while (*s != '\0') {
		if (*s < '0' || *s > '9') {
			return -1;
		}
		if (v < 100000u) {      /* saturate: anything this large is clamped anyway */
			v = v * 10u + (unsigned)(*s - '0');
		}
		s++;
	}
	*out = v;
	return 0;
}

static void
usage(void)
{
	put("usage: haptic_check [tap | hold [MS] | seq [N]]\n");
	put("  tap        one 32 ms 130 Hz sine burst (1536 frames, peak 8000) + 20 ms silence; default\n");
	put("  hold [MS]  130 Hz held in 10 ms chunks for MS ms, 100..500 (default 300)\n");
	put("  seq [N]    N taps 250 ms apart, 1..5 (default 2)\n");
	put("haptic_check: FAIL usage\n");
}

static void __attribute__((noreturn))
finish(int fd, int code)
{
	if (fd >= 0) {
		(void)syscall6(SYS_close, fd, 0, 0, 0, 0, 0);
	}
	if (code == 0) {
		put("haptic_check: PASS\n");
	}
	syscall6(SYS_exit, code, 0, 0, 0, 0, 0);
	__builtin_unreachable();
}

void __attribute__((noreturn)) haptic_check_main(long argc, char **argv);

__asm__(
	"	.text\n"
	"	.globl	_start\n"
	"	.p2align 2\n"
	"_start:\n"
	"	mov	x9, sp\n"
	"	and	sp, x9, #~15\n"
	"	ldr	x0, [x9]\n"          /* argc */
	"	add	x1, x9, #8\n"        /* argv */
	"	b	_haptic_check_main\n");

void __attribute__((noreturn))
haptic_check_main(long argc, char **argv)
{
	const char *mode = "tap";
	unsigned arg = 0;
	unsigned have_arg = 0;
	long cfd, fd;

	cfd = syscall6(SYS_open, (long)"/dev/console", O_RDWR | O_NOCTTY, 0, 0, 0, 0);
	if (cfd >= 0) {
		out_fd = (int)cfd;
	}
	g_start_us = now_us();

	if (argv == NULL) {
		usage();
		finish(-1, 4);
	}
	if (argc > 3 || (argc >= 2 && argv[1] == NULL) || (argc == 3 && argv[2] == NULL)) {
		usage();
		finish(-1, 4);
	}
	if (argc >= 2) {
		mode = argv[1];
	}
	if (argc == 3) {
		if (parse_uint(argv[2], &arg) != 0) {
			usage();
			finish(-1, 4);
		}
		have_arg = 1;
	}
	if (str_same(mode, "tap")) {
		if (have_arg) {
			usage();
			finish(-1, 4);
		}
	} else if (!str_same(mode, "hold") && !str_same(mode, "seq")) {
		usage();
		finish(-1, 4);
	}

	put("haptic_check: /dev/hakios-haptic mode=");
	put(mode);
	if (have_arg) {
		put(" arg=");
		put_u64((uint64_t)arg);
	}
	put("\n");

	fill_wave();
	if (peak_of(g_wave, TAP_FRAMES) != (uint32_t)WAVE_PEAK ||
	    peak_of(g_wave, WAVE_FRAMES) != (uint32_t)WAVE_PEAK) {
		put("haptic_check: FAIL sine table peak is ");
		put_u64((uint64_t)peak_of(g_wave, WAVE_FRAMES));
		put(", not ");
		put_u64((uint64_t)WAVE_PEAK);
		put("\n");
		finish(-1, 3);
	}

	fd = syscall6(SYS_open, (long)HAPTIC_NODE, O_WRONLY | O_NONBLOCK, 0, 0, 0, 0);
	if (fd < 0) {
		put("haptic_check: open /dev/hakios-haptic failed: errno=");
		put_u64((uint64_t)(-fd));
		put(" (is the kernel running with cs35l43=5 and the driver live?)\n");
		put("haptic_check: FAIL open /dev/hakios-haptic\n");
		finish(-1, 2);
	}
	put("haptic_check: open /dev/hakios-haptic fd=");
	put_u64((uint64_t)fd);
	put("\n");

	if (str_same(mode, "tap")) {
		put("haptic_check: tap 130 Hz sine, frames=1536 bytes=3072 peak=");
		put_u64((uint64_t)peak_of(g_wave, TAP_FRAMES));
		put(" rate=48000Hz\n");
		if (write_frames((int)fd, g_wave, TAP_FRAMES, "tap sine write", 1) != 0) {
			finish((int)fd, 3);
		}
		if (write_frames((int)fd, g_zero, GAP_FRAMES, "tap silence write", 1) != 0) {
			finish((int)fd, 3);
		}
		if (pause_ms(TAP_SETTLE_MS) != 0) {
			finish((int)fd, 5);
		}
		put("haptic_check: close /dev/hakios-haptic\n");
		finish((int)fd, 0);
	}

	if (str_same(mode, "hold")) {
		unsigned ms = have_arg ? arg : HOLD_DEF_MS;
		unsigned chunks;

		if (ms < HOLD_MIN_MS) {
			ms = HOLD_MIN_MS;
		}
		if (ms > HOLD_MAX_MS) {
			ms = HOLD_MAX_MS;
		}
		chunks = ms / HOLD_PACE_MS;
		put("haptic_check: hold 130 Hz sine, ms=");
		put_u64((uint64_t)(chunks * HOLD_PACE_MS));
		put(" chunks=");
		put_u64((uint64_t)chunks);
		put(" chunk_frames=480 chunk_bytes=960 peak=");
		put_u64((uint64_t)peak_of(g_wave, WAVE_FRAMES));
		put(" pace_ms=10\n");
		for (unsigned i = 0; i < chunks; i++) {
			unsigned off = (i * CHUNK_FRAMES) % WAVE_FRAMES;

			if (write_frames((int)fd, g_wave + off, CHUNK_FRAMES, "hold chunk", i + 1u) != 0) {
				finish((int)fd, 3);
			}
			if (pause_ms(HOLD_PACE_MS) != 0) {
				finish((int)fd, 5);
			}
		}
		if (write_frames((int)fd, g_zero, CHUNK_FRAMES, "hold silence chunk", chunks + 1u) != 0) {
			finish((int)fd, 3);
		}
		if (pause_ms(TAP_SETTLE_MS) != 0) {
			finish((int)fd, 5);
		}
		put("haptic_check: hold summary: chunks_ok=");
		put_u64((uint64_t)(chunks + 1u));
		put(" bytes_ok=");
		put_u64((uint64_t)(chunks + 1u) * (uint64_t)(CHUNK_FRAMES * 2u));
		put(" failed=0\n");
		put("haptic_check: close /dev/hakios-haptic\n");
		finish((int)fd, 0);
	}

	/* seq [N] */
	{
		unsigned n = have_arg ? arg : SEQ_DEF;

		if (n < SEQ_MIN) {
			n = SEQ_MIN;
		}
		if (n > SEQ_MAX) {
			n = SEQ_MAX;
		}
		put("haptic_check: seq taps=");
		put_u64((uint64_t)n);
		put(" gap_ms=");
		put_u64((uint64_t)SEQ_GAP_MS);
		put(" tap_frames=1536 tap_bytes=3072 peak=");
		put_u64((uint64_t)peak_of(g_wave, TAP_FRAMES));
		put("\n");
		for (unsigned i = 0; i < n; i++) {
			if (write_frames((int)fd, g_wave, TAP_FRAMES, "seq sine write", i + 1u) != 0) {
				finish((int)fd, 3);
			}
			if (write_frames((int)fd, g_zero, GAP_FRAMES, "seq silence write", i + 1u) != 0) {
				finish((int)fd, 3);
			}
			if (pause_ms(i + 1u < n ? SEQ_GAP_MS : TAP_SETTLE_MS) != 0) {
				finish((int)fd, 5);
			}
		}
		put("haptic_check: seq summary: taps_ok=");
		put_u64((uint64_t)n);
		put(" failed=0\n");
		put("haptic_check: close /dev/hakios-haptic\n");
		finish((int)fd, 0);
	}
}
