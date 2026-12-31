#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "haotian_power.h"

/* OPP */
#define NSEC_PER_MSEC 1000000ULL
#define GMU_AO_GPU_CX_BUSY 0
#define GEN8_CP_RB_RPTR_BR 0
static struct {
	bool hwsched, ready, hfi_failed, dcvs_drain, dcvs_early, preempt;
	struct { unsigned view; } hfi;
	struct { bool registered; unsigned last; } hwctx[2];
	unsigned hwctx_count, fence, gpu, ring_at, gmu;
	unsigned dcvs_now, dcvs_max, dcvs_floor, dcvs_boost_ms, dcvs_boost_lvl;
	unsigned dcvs_hurry_ms, dcvs_hurry_lvl;
	unsigned dcvs_frame_us, dcvs_changes;
	uint64_t dcvs_tick_ns, dcvs_ticked, dcvs_ticks_seen, dcvs_longest_ticks;
	uint64_t total_ticks, dcvs_light_since;
} g_a8;
static unsigned report_retired;
static unsigned gpu_log, g_a8_opp_count, early, hurry_opt, step, votes;
static uint64_t clock_ns, hakios_touch_last, g_a8_hurry_last;
static bool ack;
static bool PE_parse_boot_argn(const char *name, unsigned *arg, size_t size) {
	if (!strcmp(name, "adreno8_early") && early) { *arg = early; return true; }
	if (!strcmp(name, "adreno8_hurry") && hurry_opt) { *arg = hurry_opt; return true; }
	if (!strcmp(name, "adreno8_dcvs_drain")) { *arg = 0; return true; }
	return false;
}
static uint64_t mach_absolute_time(void) { return clock_ns; }
static void absolutetime_to_nanoseconds(uint64_t a, uint64_t *p) { *p = a; }
static unsigned hakios_thermal_step(unsigned *of) { *of = 12; return step; }
#define adreno8_gpu_done(f) true
#define rd(x) 0
#define adreno8_gpu_rd(a,b) 0u
#define delay_for_interval(a,b) assert(0)
static bool send_vote(unsigned id, const unsigned *msg, unsigned len) {
	assert(id == 30 && len == 3 && msg[0] == 1);
	assert(msg[1] >= 1 && msg[1] <= g_a8_opp_count);
	assert(msg[2] == adreno8_opp_bus[msg[1]] && adreno8_opp_lvl[msg[1]]);
	votes++;
	return ack;
}
#define adreno8_hfi_send(ctx,id,msg,len,label) send_vote(id,msg,len)
#define NSEC_PER_USEC 1000
static void quiet_log(const char *format, ...) {}
#define printf quiet_log
/* ARGS */
/* TICK */
#undef printf

#define MIN(a,b) ((a)<(b)?(a):(b))
#define MAX(a,b) ((a)>(b)?(a):(b))
#define SCMI_PERF_LEVEL_SET 7
static uint32_t scmi_top[] = {12}, scmi_now[] = {8}, scmi_cap[] = {12};
static bool scmi_gov_active = true, locked;
static unsigned requested;
static int status_code;
#define lck_mtx_lock(m) do { assert(!locked); locked = true; scmi_cap[0] = 3; } while (0)
#define lck_mtx_unlock(m) do { assert(locked); locked = false; } while (0)
static int scmi_query(unsigned op, unsigned *in, unsigned n, void *out, int size, unsigned *words) {
	assert(locked && op == 7 && n == 2 && in[1] <= scmi_cap[in[0]]);
	requested = in[1];
	return status_code;
}
static bool scmi_fc_write(unsigned domain, unsigned level) {
	assert(locked && requested == level);
	return false;
}
/* SCMI */

static void tick(unsigned ms, unsigned retired_us) {
	clock_ns += ms * NSEC_PER_MSEC;
	g_a8.dcvs_longest_ticks = retired_us * 192ULL / 10;
	g_a8.total_ticks += g_a8.dcvs_longest_ticks;
	adreno8_gpu_dcvs_tick();
}

static void reset(unsigned enabled, unsigned bin) {
	memset(&g_a8, 0, sizeof(g_a8));
	g_a8.hwsched = g_a8.ready = ack = true;
	g_a8.hfi.view = 1;
	g_a8_opp_count = bin;
	early = enabled;
	hurry_opt = 0;
	hakios_touch_last = g_a8_hurry_last = step = votes = 0;
	adreno8_dcvs_parse_args();
	assert(g_a8.dcvs_early == (enabled == 1));
	tick(1, 0);
}

static void gpu_test(void) {
	for (unsigned bin = 10; bin <= 14; bin += 4) {
		reset(2, bin);
		assert(!g_a8.dcvs_early);
		reset(1, bin);
		for (int i = 0; i < 2048; ++i) {
			hakios_touch_last = clock_ns;
			step = (i / 128) % 2 ? 12 : 0;
			tick(16, 16000);
			assert(g_a8.dcvs_now >= 1 && g_a8.dcvs_now <= bin);
			if (step == 12) assert(g_a8.dcvs_now == 1);
		}
		step = 0;
		for (int i = 0; i < 40; ++i) tick(16, 0);
		assert(g_a8.dcvs_now == 1);
		reset(0, bin);
		tick(10, 10000);
		assert(!votes);
		reset(1, bin);
		tick(10, 10000);
		assert(votes == 1 && g_a8.dcvs_now == 2);
		for (int i = 0; i < 8; ++i) tick(16, 16000);
		assert(g_a8.dcvs_now == bin);
		step = 12;
		hakios_touch_last = clock_ns;
		tick(1, 0);
		assert(g_a8.dcvs_now == 1);
		step = 0;
		tick(1, 0);
		assert(g_a8.dcvs_now == 7);
		tick(349, 0);
		assert(g_a8.dcvs_now == 7);
		tick(16, 0);
		tick(150, 0);
		assert(g_a8.dcvs_now == 1);
		ack = false;
		tick(16, 16000);
		assert(g_a8.hfi_failed);
		unsigned before = votes;
		tick(16, 16000);
		assert(before == votes);

		/* Verify opt-in adreno8_hurry=1 boosts to OPP 10 (832 MHz) for 5 s,
		 * strictly clamped by thermal cap and expires back to OPP 1 cleanly. */
		reset(1, bin);
		hurry_opt = 1;
		adreno8_dcvs_parse_args();
		assert(g_a8.dcvs_hurry_ms == 5000 && g_a8.dcvs_hurry_lvl == 10);
		g_a8_hurry_last = clock_ns;
		tick(1, 0);
		assert(g_a8.dcvs_now == 10);
		step = 12;
		tick(1, 0);
		assert(g_a8.dcvs_now == 1);
		step = 0;
		tick(1, 0);
		assert(g_a8.dcvs_now == 10);
		tick(5000, 0);
		tick(16, 0);
		tick(150, 0);
		assert(g_a8.dcvs_now == 1);
	}
}

int main(void) {
	struct th_policy hot = {.trip=750,.clear=650,.critical=950};
	assert(ht_anticipate(719,680,0,&hot)==750);
	assert(ht_anticipate(719,680,1,&hot)==719);
	assert(ht_anticipate(719,TH_NONE,0,&hot)==719);
	assert(ht_anticipate(719,0,0,&hot)==719);
	assert(ht_anticipate(719,730,0,&hot)==719);
	assert(ht_anticipate(1011,670,0,&hot)==1011);
	for (unsigned cap=0; cap<=15; cap++) {
		assert(ht_paced(0,0,cap,false,true,true)==cap/4);
		assert(ht_paced(0,0,cap,true,true,true)==0);
		assert(ht_paced(0,0,cap,false,false,true)==0);
		assert(ht_paced(0,0,cap,false,true,false)==0);
		for (unsigned want=0; want<=15; want++)
			assert(ht_paced(want,0,cap,false,true,true)<=cap);
	}
	struct th_policy p = {580, 500, 950};
	uint32_t s = 0, legacy = 0, cool = 0;
	assert(th_tsens_tenths(0) == TH_NONE);
	assert(th_tsens_tenths(TSENS_VALID) == 0);
	assert(th_tsens_tenths(TSENS_VALID | 1501) == TH_NONE);
	assert(th_tsens_tenths(TSENS_VALID | (4096 - 401)) == TH_NONE);
	assert(th_tsens_tenths(TSENS_VALID | (4096 - 400)) == -400);
	assert(th_hottest((int32_t[]){TH_NONE, 0, 950}, 3) == 950);
	assert(ht_grace(p, 1, 0).trip == p.trip);
	assert(ht_grace(p, 181, 180).trip == 730);
	struct th_policy narrow = {949, 948, 950};
	for (int i = 0; i < 50; ++i) {
		struct th_policy b = ht_grace(narrow, i, 20);
		assert(b.trip < b.critical && b.clear < b.trip);
		assert(ht_step(0, 12, 950, &b, true, &cool) == 12);
		assert(ht_step(12, 12, 0, &b, false, &cool) == 12 && cool == 1);
		assert(ht_step(12, 12, TH_NONE, &b, false, &cool) == 12 && !cool);
	}
	assert(!ht_gpu_busy(259199, 0, 30000000));
	assert(ht_gpu_busy(259200, 0, 30000000));
	assert(!ht_gpu_busy(1, 259200, 30000000));
	assert(ht_classify(100, false, true, false, true) == HT_RENDER);
	assert(ht_classify(0, false, false, false, false) == HT_IDLE);
	assert(ht_classify(300, false, false, false, false) == HT_LIGHT);
	assert(ht_classify(200, true, false, false, false) == HT_TOUCH);
	assert(ht_classify(720, true, true, false, false) == HT_RENDER);
	assert(ht_classify(720, true, true, true, false) == HT_LIMITED);
	assert(ht_cpu(HT_IDLE, 0, true, 2, 14, 14) == 2);
	assert(ht_cpu(HT_TOUCH, 0, true, 0, 10, 10) == 3);
	assert(ht_cpu(HT_RENDER, 200, false, 0, 12, 12) == 9);
	for (unsigned cap = 2; cap <= 14; ++cap)
		for (int scene = 0; scene <= HT_LIMITED; ++scene)
			for (unsigned b = 0; b <= 1000; ++b) {
				unsigned row = ht_cpu(scene, b, true, 2, 14, cap);
				assert(row >= 2 && row <= cap);
			}
	for (int i = 0; i < 120; i++) {
		int t = i < 10 ? 450 : i < 30 ? 500 + (i-10)*4 : i < 90 ? 580 : 490;
		legacy = th_next_step(legacy, 12, t, &p);
		s = ht_step(s, 12, t, &p, false, &cool);
		if (i >= 36 && i < 90) assert(s == 6);
		if (i == 89) {
			assert(legacy == 12 && ht_row(8, 0, s, 12) == 4);
			assert(ht_cpu(HT_LIMITED, 720, true, 0, 8, 4) == 4);
			printf("model at trip: legacy step=%u ladder=%u cap=4/8\n", legacy, s);
		}
	}
	assert(!s);
	/* O2 retest: 15 thermal steps, dom1 rows 0..11. Synthetic constant
	 * recovery-band input, not a replay of the 500 ms sensor stream. */
	{
		unsigned old = 12, staged = 12, releases = 0;
		for (unsigned i = 0; i < 166; ++i) {
			old = th_next_step(old, 15, 549, &p);
			staged = ht_step(staged, 15, 549, &p, false, &releases);
		}
		assert(th_row(11, 0, old) == 0 && old == 12);
		assert(staged == 7 && ht_row(11, 0, staged, 15) == 6);
		assert(ht_step(staged, 15, 660, &p, false, &releases) == 15);
		assert(ht_step(staged, 15, 950, &p, true, &releases) == 15);
		assert(ht_row(11, 0, 15, 15) == 0);
		printf("synthetic 54.9C recovery: legacy step=12 dom1 cap=0, ladder step=7 cap=6; hard stop 66C\n");
	}
	/* Inject noise around trip, then a hot cutoff and a missing sensor
	 * between the two cool readings. Never oscillate or release early. */
	for (unsigned i = 0; i < 1000; i++) {
		s = ht_step(s, 12, i % 2 ? 579 : 581, &p, false, &cool);
		if (i >= 12) assert(s == 7);
	}
	s = ht_step(s, 12, 950, &p, false, &cool);
	assert(s == 12);
	assert(ht_step(s, 12, 490, &p, false, &cool) == 12);
	assert(ht_step(s, 12, 490, &p, true, &cool) == 12);
	assert(ht_step(s, 12, 490, &p, false, &cool) == 12);
	assert(ht_step(s, 12, 490, &p, false, &cool) == 11);
	for (int left = 180; left >= 0; left--) {
		struct th_policy g = ht_grace(p, left, 180);
		assert(g.critical == 950 && g.clear < g.trip && g.trip == 580 + 150*left/180);
	}
	for (unsigned m = 1; m <= 64; m++) {
		assert(ht_step(0, m, 950, &p, false, &cool) == m);
		assert(ht_step(m, m, 450, &p, true, &cool) == m);
		assert(ht_step(m, m, TH_NONE, &p, false, &cool) == m);
		for (unsigned x = 0; x <= m; ++x)
			for (int t = -400; t <= 1500; t++) {
				cool = 0;
				unsigned next = ht_step(x, m, t, &p, false, &cool);
				assert(next <= m && next >= x);
				unsigned again = ht_step(next, m, t, &p, false, &cool);
				assert(again <= m && again + 1 >= next);
				if (next > x) assert(again >= next);
				if (again < next) assert(ht_step(again, m, t, &p, false, &cool) <= again);
			}
	}
	assert(scmi_set_level(0, 12, 0) == 0 && scmi_now[0] == 3 && !locked);
	status_code = -101;
	assert(scmi_set_level(0, 1, 0) == -101 && scmi_now[0] == UINT32_MAX && !locked);
	gpu_test();
	puts("PASS scenes, thermal, stale SCMI vote, DCVS bins, HFI failure");
}
