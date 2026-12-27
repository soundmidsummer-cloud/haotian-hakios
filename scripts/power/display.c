#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uintptr_t vm_offset_t;
static uint32_t dpu_reg(uint32_t off);
static void dpu_reg_wr(uint32_t off, uint32_t value);
static unsigned sleeps;
#define DPU_SM8750_HOST_TEST
#define dpu_say(...) ((void)0)
#define delay(us) ((void)0)
#define delay_for_interval(us,unit) (++sleeps)
#include "dpu_sm8750.c"

/* Reuse the kernel initializer with simulated VIG registers and mapped splash. */
static uint32_t regs[MDSS_SIZE / 4];
static uint64_t splash[SPLASH_SIZE / 8];
static unsigned clean, enable, scale = 1, mapped, length, stuck, writes;
static bool managed;
static uint32_t dpu_reg(uint32_t off) {
	assert(off < MDSS_SIZE && !(off & 3));
	if (off == CTL(0) + CTL_FLUSH && !stuck) return 0;
	return regs[off / 4];
}
static void dpu_reg_wr(uint32_t off, uint32_t value) {
	assert(off < MDSS_SIZE && !(off & 3));
	regs[off / 4] = value;
	++writes;
}
static bool PE_parse_boot_argn(const char *key, uint32_t *v, size_t n) {
	assert(n == sizeof(*v));
	if (!strcmp(key, "dpu_wide")) *v = enable;
	else if (!strcmp(key, "dpu_clean")) *v = clean;
	else if (!strcmp(key, "dpu_scale")) *v = scale;
	else if (!strcmp(key, "dpu_flip")) *v = 1;
	else return false;
	return true;
}
static void *ml_io_map_wcomb(uint32_t start, uint32_t size) {
	assert(start >= SPLASH_PHYS && (uint64_t)start + size <= SPLASH_PHYS + SPLASH_SIZE);
	mapped = start;
	length = size;
	return (uint8_t *)splash + (start - SPLASH_PHYS);
}
#define pmap_valid_address(pa) managed
#define dpu_look(pa) ((void)0)
#define dpu_clocks_on() true
#define ml_io_map(pa,n) 1u
#undef bzero
#define bzero(dst,n) memset(dst,0,n)
#define __builtin_arm_dsb(n) ((void)0)
/* INIT */
#undef __builtin_arm_dsb
static int start(unsigned mode) {
	enable = mode;
	memset(regs, 0, sizeof(regs));
	dpu_reg_wr(CTL(0) + CTL_INTF_ACTIVE, 6);
	for (unsigned i = 0; i < 2; i++) {
		unsigned b = MDP + sspp_pipes[i].base;
		dpu_reg_wr(b + SSPP_SRC_SIZE, (3200u << 16) | 720u);
		dpu_reg_wr(b + SSPP_OUT_SIZE, (3200u << 16) | 720u);
		dpu_reg_wr(b + SSPP_OUT_XY, i * 720);
		dpu_reg_wr(b + SSPP_SRC0_ADDR, SPLASH_PHYS);
		dpu_reg_wr(b + SSPP_YSTRIDE0, 5760);
	}
	return hakios_dpu_sm8750_init(SPLASH_PHYS, (uint8_t *)splash, 1440, 3200, 5760);
}

static void clean_test(void) {
	clean = 1;
	assert(!start(0) && g_dpu.clean && !g_dpu.wide);
	assert(hakios_dpu_sm8750_backbuffer());
	assert(hakios_dpu_sm8750_flip());
	stuck = 1;
	assert(!hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_backbuffer() && g_dpu.pending);
	stuck = 0;
	/* Native 1 -> scaled 0 -> 1 (aliases both native slots). */
	for (unsigned i = 0; i < 2; ++i) {
		uint8_t *dst = hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_BGRA);
		assert(dst == g_dpu.scale_va[i]);
		assert(!hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_BGRA));
		assert(!hakios_dpu_sm8750_backbuffer());
		*(uint32_t *)dst = 40+i;
		*(uint32_t *)(dst + 4864*2621 + 4*1205) = 77+i;
		assert(hakios_dpu_sm8750_scale_commit());
		assert(dpu_retire_pending(false,0,false));
	}
	stuck = 1;
	assert(!hakios_dpu_sm8750_backbuffer());
	assert(g_dpu.pending && g_dpu.shown == 1 && g_dpu.pending_idx == 2);
	unsigned before = writes;
	assert(!hakios_dpu_sm8750_backbuffer() && !hakios_dpu_sm8750_flip());
	hakios_dpu_sm8750_quiesce();
	assert(writes == before && g_dpu.ready && g_dpu.shown == 1);
	stuck = 0;
	uint32_t *native = (uint32_t *)hakios_dpu_sm8750_backbuffer();
	assert(native == (uint32_t *)splash && g_dpu.shown == 2);
	hakios_dpu_sm8750_copy_front_to_back();
	assert(native[0] == 41 && native[1440*3200-1] == 78);
	assert(hakios_dpu_sm8750_flip());
	assert(!g_dpu.scale_active);
	clean = 0;
}

static void pair_test(void) {
	const uint32_t pa1 = SPLASH_PHYS + (18u << 20);
	bool wide;
	assert(!dpu_wide_layout(1, SPLASH_PHYS, 1440, 3200, 5760, pa1 - (1u << 20)));
	assert(!dpu_wide_layout(1, SPLASH_PHYS, 1440, 3200, 5760, 0xffff0000u));
	assert(!dpu_wide_layout(1, SPLASH_PHYS, 1440, 3200, 5700, pa1));
	assert(!start(2) && !g_dpu.wide);
	scale = 0;
	assert(!start(1) && !g_dpu.scale_capable && !g_dpu.wide);
	scale = 1;
	managed = true;
	assert(start(1) < 0 && !g_dpu.ready);
	managed = false;
	assert(!start(1) && g_dpu.wide && !g_dpu.scale_va[2]);
	assert(mapped == pa1 && length == (18u << 20));
	assert(g_dpu.buffer[1] == g_dpu.scale_va[1] && g_dpu.scale_pa[1] == pa1);
	assert(!hakios_dpu_sm8750_scale_begin(1320,2868,6656,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_scale_begin(1320,2868,5248,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_scale_begin(1320,2868,5280,0));
	assert(!hakios_dpu_sm8750_scale_begin(0x40000528u,2868,5280,DPU_FOURCC_BGRA));
	assert(hakios_dpu_sm8750_scale_begin(1440,3200,5760,DPU_FOURCC_BGRA));
	hakios_dpu_sm8750_scale_abort();
	assert(!hakios_dpu_sm8750_scale_commit());
	assert(!hakios_dpu_sm8750_scale_begin(1440,3200,5764,DPU_FOURCC_BGRA));
	for (unsigned i = 0; i < 256; i++) {
		unsigned stride = (unsigned[]){5280,5312,5376,6144}[i % 4];
		unsigned fmt = i % 2 ? DPU_FOURCC_L10R : DPU_FOURCC_BGRA;
		assert(hakios_dpu_sm8750_prepare(&wide) && wide);
		assert(g_dpu.wide_reported == (i != 0));
		unsigned slot = g_dpu.shown ^ 1u;
		uint8_t *dst = hakios_dpu_sm8750_scale_begin(1320,2868,stride,fmt);
		assert(dst == g_dpu.buffer[slot] && dst != g_dpu.buffer[g_dpu.shown]);
		assert(!hakios_dpu_sm8750_scale_begin(1320,2868,stride,fmt));
		assert(!hakios_dpu_sm8750_backbuffer());
		assert(hakios_dpu_sm8750_scale_commit());
		assert(g_dpu.pending && g_dpu.pending_idx == slot);
		for (unsigned j = 0; j < 2; j++) {
			unsigned b = MDP + sspp_pipes[j].base;
			assert(dpu_reg(b + SSPP_SRC0_ADDR) == g_dpu.buffer_pa[slot]);
			assert(dpu_reg(b + SSPP_YSTRIDE0) == stride);
			assert(dpu_reg(b + SSPP_SRC_XY) == j * 658u);
			assert(dpu_reg(b + QSEED_OFFSET + QSEED_OP_MODE) & QSEED_OP_ENABLE);
		}
	}
	stuck = 1;
	unsigned before = writes;
	assert(!hakios_dpu_sm8750_prepare(&wide) && sleeps && g_dpu.waits_long == 1);
	assert(!hakios_dpu_sm8750_scale_begin(1320,2868,5280,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_backbuffer() && !hakios_dpu_sm8750_flip());
	unsigned waited = sleeps;
	hakios_dpu_sm8750_quiesce();
	assert(sleeps == waited && writes == before && g_dpu.pending);
	stuck = 0;
	assert(hakios_dpu_sm8750_prepare(&wide) && g_dpu.shown == 0);
	*(uint32_t *)g_dpu.buffer[0] = 0xc00003ffu;
	assert(hakios_dpu_sm8750_backbuffer() == g_dpu.buffer[1]);
	hakios_dpu_sm8750_copy_front_to_back();
	assert(*(uint32_t *)g_dpu.buffer[1] == 0xff0000ffu);
	assert(hakios_dpu_sm8750_flip() && !g_dpu.scale_active);
	assert(hakios_dpu_sm8750_prepare(&wide) && g_dpu.shown == 1);
	uint32_t *pixels = (uint32_t *)hakios_dpu_sm8750_scale_begin(1320,2868,5280,DPU_FOURCC_BGRA);
	assert(pixels == (uint32_t *)splash);
	pixels[0] = 42;
	pixels[1320*2868-1] = 17;
	assert(hakios_dpu_sm8750_scale_commit());
	assert(hakios_dpu_sm8750_prepare(&wide) && !g_dpu.shown);
	stuck = 1;
	hakios_dpu_sm8750_quiesce();
	assert(g_dpu.ready && g_dpu.pending && g_dpu.pending_idx == 1 && pixels[1320*2868-1] == 17);
	stuck = 0;
	hakios_dpu_sm8750_quiesce();
	assert(!g_dpu.ready && !g_dpu.pending && !g_dpu.shown && sleeps == waited);
	assert(pixels[0] == 42 && pixels[1440*3200-1] == 17);
	assert(dpu_reg(MDP + sspp_pipes[0].base + SSPP_SRC0_ADDR) == SPLASH_PHYS);
}

#define SYNAPTICS_CONTACTS 10
static uint32_t fw_max_x, fw_max_y, panel_x, panel_y;
struct synaptics_contact { bool active; uint16_t x, y; };
/* CONTACT */

static void coordinates(unsigned width, unsigned height) {
	struct synaptics_contact out[SYNAPTICS_CONTACTS] = {0};
	unsigned prev_x = 0, prev_y = 0;
	for (unsigned i = 0; i <= 3201; ++i) {
		unsigned mask = 0;
		syna_commit_obj((struct syna_raw_obj){0, 1, i, i}, out, &mask);
		assert(out[0].active && mask == 1);
		unsigned x = out[0].x * width / 65535, y = out[0].y * height / 65535;
		unsigned ideal_x = i >= 1440 ? width : i * width / 1440;
		unsigned ideal_y = i >= 3200 ? height : i * height / 3200;
		assert(prev_x <= x && x <= ideal_x && x + 1 >= ideal_x);
		assert(prev_y <= y && y <= ideal_y && y + 1 >= ideal_y);
		prev_x = x;
		prev_y = y;
		syna_commit_obj((struct syna_raw_obj){0, 1, 0, 0}, out, &mask);
		assert(out[0].x * width / 65535 == x && out[0].y * height / 65535 == y);
	}
	assert(prev_x == width && prev_y == height);
}

int main(void) {
	struct dpu_scale_plan p;
	bool wide;
	assert(!start(0) && hakios_dpu_sm8750_prepare(&wide) && !wide);
	assert(mapped == SPLASH_PHYS + (13u << 20) && length == (26u << 20));
	assert(1320u * 2868 * 4 * DPU_SCALE_SLOTS > SPLASH_SIZE);
	for (unsigned align = 4; align <= 256; align *= 2) {
		unsigned stride = (5280 + align - 1) & ~(align - 1);
		assert(dpu_sm8750_scale_plan(1320,2868,720,720,3200,stride,DPU_FOURCC_BGRA,0,0,true,&p));
		assert(p.src_x[1] == 658 && p.src_w[0] == 662 && p.src_w[1] == 662);
		assert(p.dst_x[1] == 720 && p.init_phase_x[1] == 0 && (p.preload[1] & 255) == 6);
		assert(p.phase_step_h == (1320ULL << 21)/1440 && p.phase_step_v == (2868ULL << 21)/3200);
		assert(!hakios_dpu_sm8750_scale_begin(1320,2868,stride,DPU_FOURCC_BGRA));
	}
	assert(!hakios_dpu_sm8750_scale_begin(1206,2622,4820,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_scale_begin(359,2622,4824,DPU_FOURCC_BGRA));
	assert(!hakios_dpu_sm8750_scale_begin(1206,2622,4824,0));
	assert(!g_dpu.scale_inflight);
	assert(hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_BGRA) == g_dpu.scale_va[2]);
	assert(hakios_dpu_sm8750_scale_commit());
	stuck = 1;
	g_dpu.pending_idx = 2;
	assert(hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_L10R) == g_dpu.scale_va[1]);
	stuck = 0;
	clean_test();
	pair_test();
	struct synaptics_contact out[SYNAPTICS_CONTACTS] = {0};
	unsigned mask = 0;
	syna_commit_obj((struct syna_raw_obj){0,1,1,1}, out, &mask);
	assert(!mask);
	panel_x = 1440; panel_y = 3200;
	coordinates(1206,2622);
	fw_max_x = panel_x; fw_max_y = panel_y; panel_x = panel_y = 0;
	coordinates(1320,2868);
	puts("PASS QSEED plan, legacy ring, wide pair, flush timeout, restore and normalized contact axes");
}
