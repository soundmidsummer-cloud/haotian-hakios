#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef uintptr_t vm_offset_t;
/* DPU */
/* PLAN */
static unsigned retires;
#define dpu_retire_pending(...) (++retires)
/* BEGIN */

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
	uint8_t slots[3];
	g_dpu.ready = g_dpu.scale_capable = true;
	g_dpu.scale_en = g_dpu.seam_en = 1;
	g_dpu.dst_w[0] = g_dpu.dst_w[1] = 720;
	g_dpu.dst_h = 3200;
	for (unsigned i = 0; i < 3; ++i) g_dpu.scale_va[i] = slots + i;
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
	assert(!retires && !g_dpu.scale_inflight);
	assert(hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_BGRA) == &slots[2]);
	g_dpu.scale_active = g_dpu.pending = true;
	g_dpu.pending_idx = 2;
	assert(hakios_dpu_sm8750_scale_begin(1206,2622,4864,DPU_FOURCC_L10R) == &slots[1]);
	assert(retires == 2);
	struct synaptics_contact out[SYNAPTICS_CONTACTS] = {0};
	unsigned mask = 0;
	syna_commit_obj((struct syna_raw_obj){0,1,1,1}, out, &mask);
	assert(!mask);
	panel_x = 1440; panel_y = 3200;
	coordinates(1206,2622);
	fw_max_x = panel_x; fw_max_y = panel_y; panel_x = panel_y = 0;
	coordinates(1320,2868);
	puts("PASS QSEED plan, 13 MiB refusal, free slot selection and normalized contact axes");
}
