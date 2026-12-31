#!/usr/bin/env python3
"""Host-side unit tests for kernel-0202 (SM8750 apps-SMMU Stage-1 probe + fb_direct=1).

Compiles the real MiniFramebufferSm8750Direct.h directly with both GCC and Clang
(and ASan/UBSan when DIRECT_SANITIZE=1) against a simulated SM8750 apps-SMMUv2 +
3-level AArch64 page-table walker.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

HARNESS = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define HAOTIAN_DPU_DIRECT_HOST_TEST 1
#define PAGE_SIZE 16384u
#define NSEC_PER_SEC 1000000000ULL

typedef uintptr_t vm_offset_t;
typedef uint64_t addr64_t;
typedef uint64_t IOByteCount;

#define IOLog(...) do { if (g_verbose) { printf(__VA_ARGS__); fflush(stdout); } } while (0)
static int g_verbose = 0;

static void IODelay(unsigned us) { (void)us; }

static uint64_t g_now_ns = 1000000000ULL;
static uint64_t mach_absolute_time(void) { return g_now_ns; }
static void nanoseconds_to_absolutetime(uint64_t ns, uint64_t *abs) { *abs = ns; }

/* Simulated SM8750 apps-SMMU (128 streams, 84 banks, first_s1=0, 4 KB pages, 128 global pages) */
#define SIM_SMMU_SIZE 0x00100000u
static uint8_t g_smmu_regs[SIM_SMMU_SIZE];
static int g_lock_depth = 0;
static int g_s2cr_writes = 0;
static uint32_t g_inject_fsr = 0;
static uint64_t g_inject_far = 0;
static bool g_verify_kick_ok = true;
static bool g_direct_flip_ok = true;
static int g_direct_flips = 0;
static uint32_t g_last_flip_iova = 0;
static int g_direct_leaves = 0;
static int g_park_calls = 0;

/* Arena tracking: map simulated physical address <-> host pointer for 3-level table walk */
#define MAX_ARENA_SLOTS 32
static uint8_t *g_arena_mem[MAX_ARENA_SLOTS];
static uint64_t g_arena_pa[MAX_ARENA_SLOTS];
static int g_arena_live = 0;
static int g_arena_next = 0;

static uint8_t *sim_pa_to_ptr(uint64_t pa) {
	for (int i = 0; i < g_arena_next; i++) {
		if (g_arena_mem[i] != NULL && pa >= g_arena_pa[i] && pa < g_arena_pa[i] + PAGE_SIZE) {
			return g_arena_mem[i] + (pa - g_arena_pa[i]);
		}
	}
	return NULL;
}

static uint64_t sim_walk(uint64_t ttbr0, uint32_t iova) {
	uint64_t root_pa = ttbr0 & 0x0000fffffffff000ULL;
	uint64_t *l1 = (uint64_t *)(void *)sim_pa_to_ptr(root_pa);
	if (!l1) return 1ULL; /* fault */
	uint32_t idx1 = (iova >> 30) & 0x1ffu;
	uint64_t e1 = l1[idx1];
	if ((e1 & 3ULL) != 3ULL) return 1ULL;
	uint64_t *l2 = (uint64_t *)(void *)sim_pa_to_ptr(e1 & 0x0000fffffffff000ULL);
	if (!l2) return 1ULL;
	uint32_t idx2 = (iova >> 21) & 0x1ffu;
	uint64_t e2 = l2[idx2];
	if ((e2 & 3ULL) == 1ULL) {
		/* 2 MB block */
		uint64_t pa = (e2 & 0x0000ffffffe00000ULL) | (iova & 0x1ff000u);
		return pa;
	}
	if ((e2 & 3ULL) != 3ULL) return 1ULL;
	uint64_t *l3 = (uint64_t *)(void *)sim_pa_to_ptr(e2 & 0x0000fffffffff000ULL);
	if (!l3) return 1ULL;
	uint32_t idx3 = (iova >> 12) & 0x1ffu;
	uint64_t e3 = l3[idx3];
	if ((e3 & 3ULL) != 3ULL) return 1ULL;
	return e3 & 0x0000fffffffff000ULL;
}

static vm_offset_t ml_io_map(uint64_t phys, uint64_t size) {
	assert(phys == 0x15000000UL && size == SIM_SMMU_SIZE);
	return (vm_offset_t)(uintptr_t)g_smmu_regs;
}

static void hakios_apps_smmu_lock(void) { g_lock_depth++; }
static void hakios_apps_smmu_unlock(void) { assert(g_lock_depth > 0); g_lock_depth--; }

static bool hakios_dpu_sm8750_direct_capable(uint32_t *pa, uint32_t *bytes) {
	*pa = 0xfc800000u;
	*bytes = 0x02b00000u;
	return true;
}
static bool hakios_dpu_sm8750_direct_verify_kick(void) { return g_verify_kick_ok; }
static bool hakios_dpu_sm8750_direct_flip(uint32_t iova, uint32_t w, uint32_t h, uint32_t stride, uint32_t fmt) {
	(void)w; (void)h; (void)stride; (void)fmt;
	if (!g_direct_flip_ok) return false;
	g_direct_flips++;
	g_last_flip_iova = iova;
	return true;
}
static void hakios_dpu_sm8750_direct_leave(void) { g_direct_leaves++; }
static bool hakios_dpu_sm8750_direct_park_bootfb(const uint8_t *px, uint32_t w, uint32_t h, uint32_t st, uint32_t fmt) {
	(void)px; (void)w; (void)h; (void)st; (void)fmt;
	g_park_calls++;
	return true;
}

struct FakeMem {
	uint64_t capacity;
	uint64_t base_pa; /* > 4 GB, scattered per 16 KB page */
	uint64_t getCapacity(void) const { return capacity; }
	addr64_t getPhysicalSegment(uint64_t off, IOByteCount *len) const {
		if (off >= capacity) { *len = 0; return 0; }
		uint64_t page_idx = off / PAGE_SIZE;
		uint64_t in_page = off % PAGE_SIZE;
		*len = PAGE_SIZE - in_page;
		if (off + *len > capacity) *len = capacity - off;
		/* Non-contiguous scattered 16 KB pages above 4 GB */
		return base_pa + page_idx * 0x20000ULL + in_page;
	}
};

struct MiniIOSurface {
	uint32_t sid;
	int refcnt;
	FakeMem *memory;
	void *client;
	uint8_t *kbase;
	struct {
		uint32_t width, height, bytesPerRow, offset, pixelFormat, planeCount;
		uint16_t bytesPerElement;
	} info;
	uint8_t *pixels(void) const { return kbase + PAGE_SIZE + info.offset; }
};

static MiniIOSurface *g_surf_table[16];
static MiniIOSurface *MiniIOSurfaceCopy(uint32_t sid) {
	for (int i = 0; i < 16; i++) {
		if (g_surf_table[i] && g_surf_table[i]->sid == sid) {
			g_surf_table[i]->refcnt++;
			return g_surf_table[i];
		}
	}
	return NULL;
}
static void MiniIOSurfaceDrop(MiniIOSurface *s) {
	assert(s && s->refcnt > 0);
	s->refcnt--;
}

/* Forward-declare fbs helpers hooked into MiniFramebufferSm8750Direct.h */
static uint32_t fbs_rd(uint32_t off);
static void fbs_wr(uint32_t off, uint32_t val);
static void fbs_clean(const void *at, size_t bytes) { (void)at; (void)bytes; }
static uint8_t *fbs_alloc_table(uint64_t *pa_out);
static void fbs_free_arena(void);

#include "MiniFramebufferSm8750Direct.h"

static uint32_t fbs_rd(uint32_t off) {
	assert(off + 4 <= SIM_SMMU_SIZE);
	if (fbs.owned && off == fbs.cb_off + FBS_CB_FSR && g_inject_fsr != 0) {
		return g_inject_fsr;
	}
	if (fbs.owned && off == fbs.cb_off + FBS_CB_FAR && g_inject_fsr != 0) {
		return (uint32_t)g_inject_far;
	}
	if (fbs.owned && off == fbs.cb_off + FBS_CB_FAR + 4u && g_inject_fsr != 0) {
		return (uint32_t)(g_inject_far >> 32);
	}
	uint32_t v = 0;
	memcpy(&v, g_smmu_regs + off, 4);
	return v;
}

static void fbs_wr(uint32_t off, uint32_t val) {
	assert(off + 4 <= SIM_SMMU_SIZE);
	if (off >= 0xc00u && off < 0xc00u + 4u * 128u) {
		g_s2cr_writes++;
	}
	/* Enforce Qualcomm SM8750 EL2 hypervisor rule: never write CBAR TYPE=0 (Stage-2). */
	if (fbs.page != 0 && off >= fbs.page && off < fbs.page + 4u * 128u) {
		assert((val & FBS_CBAR_TYPE_MASK) != 0);
	}
	if (fbs.cb_off != 0 && off == fbs.cb_off + FBS_CB_FSR) {
		/* SMMUv2 FSR is write-1-to-clear */
		uint32_t cur = 0;
		memcpy(&cur, g_smmu_regs + off, 4);
		cur &= ~val;
		memcpy(g_smmu_regs + off, &cur, 4);
		g_inject_fsr = 0;
		return;
	}
	memcpy(g_smmu_regs + off, &val, 4);
	/* Simulate hardware ATS1PR translation immediately */
	if (fbs.cb_off != 0 && off == fbs.cb_off + FBS_CB_ATS1PR) {
		uint32_t lo = 0, hi = 0;
		memcpy(&lo, g_smmu_regs + fbs.cb_off + FBS_CB_TTBR0, 4);
		memcpy(&hi, g_smmu_regs + fbs.cb_off + FBS_CB_TTBR0 + 4u, 4);
		uint64_t ttbr0 = (uint64_t)lo | ((uint64_t)hi << 32);
		uint64_t par = sim_walk(ttbr0, val);
		uint32_t plo = (uint32_t)par, phi = (uint32_t)(par >> 32);
		memcpy(g_smmu_regs + fbs.cb_off + FBS_CB_PAR, &plo, 4);
		memcpy(g_smmu_regs + fbs.cb_off + FBS_CB_PAR + 4u, &phi, 4);
		uint32_t zero = 0;
		memcpy(g_smmu_regs + fbs.cb_off + FBS_CB_ATSR, &zero, 4);
	}
}

static uint8_t *fbs_alloc_table(uint64_t *pa_out) {
	if (fbs.arena_left < FBS_GRANULE) {
		if (fbs.page_count >= FBS_MAX_ARENA_PAGES) return NULL;
		uint8_t *mem = (uint8_t *)calloc(1, PAGE_SIZE);
		assert(mem != NULL);
		uint64_t pa = 0x200000000ULL + (uint64_t)g_arena_next * PAGE_SIZE;
		g_arena_mem[g_arena_next] = mem;
		g_arena_pa[g_arena_next] = pa;
		g_arena_next++;
		g_arena_live++;
		fbs.pageMemory[fbs.page_count++] = mem;
		fbs.arena_kva = mem;
		fbs.arena_pa = pa;
		fbs.arena_left = PAGE_SIZE;
	}
	uint8_t *kva = fbs.arena_kva;
	*pa_out = fbs.arena_pa;
	fbs.arena_kva += FBS_GRANULE;
	fbs.arena_pa += FBS_GRANULE;
	fbs.arena_left -= FBS_GRANULE;
	return kva;
}

static void fbs_free_arena(void) {
	for (uint32_t i = 0; i < fbs.page_count; i++) {
		if (fbs.pageMemory[i] != NULL) {
			for (int j = 0; j < g_arena_next; j++) {
				if (g_arena_mem[j] == fbs.pageMemory[i]) {
					g_arena_mem[j] = NULL;
				}
			}
			free(fbs.pageMemory[i]);
			fbs.pageMemory[i] = NULL;
			g_arena_live--;
		}
	}
	fbs.page_count = 0;
	fbs.table_count = 0;
	fbs.root_kva = NULL;
	fbs.root_pa = 0;
	fbs.arena_kva = NULL;
	fbs.arena_pa = 0;
	fbs.arena_left = 0;
	fbs.mapped_blocks = 0;
	fbs.mapped_pages = 0;
}

static void sim_reset_hw(void) {
	memset(g_smmu_regs, 0, sizeof(g_smmu_regs));
	memset(&fbs, 0, sizeof(fbs));
	memset(&fbd, 0, sizeof(fbd));
	g_lock_depth = 0;
	g_s2cr_writes = 0;
	g_inject_fsr = 0;
	g_inject_far = 0;
	g_verify_kick_ok = true;
	g_direct_flip_ok = true;
	g_direct_flips = 0;
	g_last_flip_iova = 0;
	g_direct_leaves = 0;
	g_park_calls = 0;
	g_arena_next = 0;
	g_arena_live = 0;

	/* Program realistic SM8750 haotian apps-SMMU IDR0/IDR1/IDR2 + SMRs/S2CRs */
	uint32_t idr0 = FBS_IDR0_S1TS | FBS_IDR0_SMS | FBS_IDR0_ATOSNS | 128u;
	/* page=4KB (bit31=0), pages=128 ((6+1)=7 => 1<<7), first_s1=0, banks=84 */
	uint32_t idr1 = (6u << 28) | (0u << 16) | 84u;
	uint32_t idr2 = 0x22u;
	memcpy(g_smmu_regs + FBS_SMMU_IDR0, &idr0, 4);
	memcpy(g_smmu_regs + FBS_SMMU_IDR1, &idr1, 4);
	memcpy(g_smmu_regs + FBS_SMMU_IDR2, &idr2, 4);

	/* SMR 0: UFS -> CB0; SMR 1: display SID 0x800 mask 0x02 -> XBL CB 1;
	 * SMR 5: fastrpc -> CB5; SMR 7: audio -> bypass CB82 */
	uint32_t smr0 = FBS_SMR_VALID | 0x0100u, s2cr0 = 0u;
	uint32_t smr1 = FBS_SMR_VALID | (0x0002u << 16) | 0x0800u, s2cr1 = 1u; /* XBL splash CB=1 */
	uint32_t smr5 = FBS_SMR_VALID | (0x0080u << 16) | 0x1004u, s2cr5 = 5u;
	uint32_t smr7 = FBS_SMR_VALID | 0x1001u, s2cr7 = FBS_S2CR_TYPE_BYPASS | 82u;
	memcpy(g_smmu_regs + FBS_SMMU_SMR(0), &smr0, 4);
	memcpy(g_smmu_regs + FBS_SMMU_S2CR(0), &s2cr0, 4);
	memcpy(g_smmu_regs + FBS_SMMU_SMR(1), &smr1, 4);
	memcpy(g_smmu_regs + FBS_SMMU_S2CR(1), &s2cr1, 4);
	memcpy(g_smmu_regs + FBS_SMMU_SMR(5), &smr5, 4);
	memcpy(g_smmu_regs + FBS_SMMU_S2CR(5), &s2cr5, 4);
	memcpy(g_smmu_regs + FBS_SMMU_SMR(7), &smr7, 4);
	memcpy(g_smmu_regs + FBS_SMMU_S2CR(7), &s2cr7, 4);
	/* Mark CB0, CB1, CB2(busy), CB5, CB82 CBAR nonzero */
	uint32_t busy = FBS_CBAR_S1;
	uint32_t gr1 = 0x1000u;
	uint32_t busy_cbs[] = { 0, 1, 2, 5, 82 };
	for (size_t i = 0; i < sizeof(busy_cbs)/sizeof(busy_cbs[0]); i++) {
		memcpy(g_smmu_regs + gr1 + FBS_SMMU_GR1_CBAR(busy_cbs[i]), &busy, 4);
	}
}

static MiniIOSurface make_surface(uint32_t sid, FakeMem *mem, uint8_t *buf, uint32_t w, uint32_t h) {
	MiniIOSurface s;
	memset(&s, 0, sizeof(s));
	s.sid = sid;
	s.refcnt = 1;
	s.memory = mem;
	s.kbase = buf;
	s.info.width = w;
	s.info.height = h;
	s.info.bytesPerRow = ((w * 4u) + 63u) & ~63u;
	s.info.offset = 0;
	s.info.pixelFormat = FBD_FOURCC_BGRA;
	s.info.bytesPerElement = 4;
	s.info.planeCount = 0;
	return s;
}

int main(void) {
	static uint8_t dummy_buf[PAGE_SIZE * 2];
	FakeMem m1 = { 13u << 20, 0x900000000ULL };
	FakeMem m2 = { 13u << 20, 0x940000000ULL };
	FakeMem m3 = { 13u << 20, 0x980000000ULL };
	MiniIOSurface s1 = make_surface(101, &m1, dummy_buf, 1206, 2622);
	MiniIOSurface s2 = make_surface(102, &m2, dummy_buf, 1206, 2622);
	MiniIOSurface s3 = make_surface(103, &m3, dummy_buf, 1206, 2622);
	g_surf_table[0] = &s1; g_surf_table[1] = &s2; g_surf_table[2] = &s3;

	/* Test 1: Step D1 fb_smmu_probe=1 NEVER modifies S2CR and frees arena + test CB */
	sim_reset_hw();
	fbd_run_smmu_probe(&s1);
	assert(fbd.probe_done);
	assert(g_s2cr_writes == 0);
	assert(!fbs.owned && !fbs.routed);
	assert(g_arena_live == 0);
	assert(g_lock_depth == 0);
	/* Confirm chosen bank was CB 3 (skipped CB0, CB1(XBL), CB2(busy)), SCTLR cleared to 0, S2CR untouched */
	assert(fbs.cb == 3u);
	assert(fbs_rd(fbs.cb_off + FBS_CB_SCTLR) == 0);
	assert(fbs_rd(FBS_SMMU_S2CR(1)) == 1u);

	/* Test 2: fb_direct=0 does NOTHING (zero SMMU touches) */
	sim_reset_hw();
	assert(!fbd_show(&s1, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 0));
	assert(g_s2cr_writes == 0 && !fbs.owned && !fbs.routed && g_direct_flips == 0);

	/* Test 3: fb_direct=1 full lifecycle: start, route, verify_kick, map scattered >4GB pages,
	 * translate via hardware walk, flip 3 surfaces, idle trim, quiesce restoring XBL S2CR! */
	sim_reset_hw();
	assert(fbd_show(&s1, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	assert(fbd.ready && fbd.active && fbs.owned && fbs.routed);
	assert(fbs.cb == 3u);
	assert(fbs_rd(FBS_SMMU_S2CR(1)) == 3u);
	assert(g_direct_flips == 1);
	assert(g_last_flip_iova == FBD_IOVA_BASE + PAGE_SIZE);
	assert(s1.refcnt == 2); /* kernel cache holds a ref */
	/* Hardware translation check: splash 0xfc800000 + end page + scattered s1 pixel page */
	assert(fbs_translate(0xfc800000u) == 0xfc800000ULL);
	assert(fbs_translate(0xff2ff000u) == 0xff2ff000ULL);
	assert(fbs_translate(FBD_IOVA_BASE + PAGE_SIZE) == 0x900020000ULL);
	assert(fbs_translate(FBD_IOVA_BASE + 2 * PAGE_SIZE) == 0x900040000ULL);

	/* Flip s2 and s3, then advance 5 seconds to verify idle trim evicts s1 (not current/prev) */
	g_now_ns += 10000000ULL;
	assert(fbd_show(&s2, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	g_now_ns += 5000000000ULL;
	assert(fbd_show(&s3, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	assert(s1.refcnt == 1); /* evicted! */
	assert(s2.refcnt == 2 && s3.refcnt == 2);
	assert(fbs_translate(FBD_IOVA_BASE + PAGE_SIZE) == 0); /* unmapped! */

	/* Quiesce: parks on bootfb AND restores XBL's exact saved_s2cr (CB 1) */
	fbd_quiesce();
	assert(g_park_calls == 1);
	assert(!fbs.routed);
	assert(fbs_rd(FBS_SMMU_S2CR(1)) == 1u);
	assert(g_lock_depth == 0);
	fbs_free_arena();
	assert(g_arena_live == 0);

	/* Test 4: Fail-closed when post-route verify kick fails -> S2CR immediately restored! */
	sim_reset_hw();
	g_verify_kick_ok = false;
	assert(!fbd_show(&s1, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	assert(fbd.failed && !fbd.ready && !fbs.routed && !fbs.owned);
	assert(fbs_rd(FBS_SMMU_S2CR(1)) == 1u);
	assert(g_arena_live == 0);

	/* Test 5: Fail-closed when SMMU fault occurs mid-run -> parks, restores S2CR, drops refs! */
	sim_reset_hw();
	s1.refcnt = 1; s2.refcnt = 1;
	assert(fbd_show(&s1, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	g_inject_fsr = 0x40000002u;
	g_inject_far = 0x80004000ULL;
	assert(!fbd_show(&s2, 0, 0, 1206, 2622, 0, 0, 1206, 2622, 1206, 2622, 1));
	assert(fbd.failed && !fbd.ready && !fbd.active && fbd.faults == 1);
	assert(!fbs.routed && !fbs.owned);
	assert(fbs_rd(FBS_SMMU_S2CR(1)) == 1u);
	assert(s1.refcnt == 1);
	assert(g_arena_live == 0);
	assert(g_lock_depth == 0);

	printf("test-dpu-direct: ALL 5 SM8750 SMMU/DIRECT-SCANOUT TESTS PASSED\n");
	return 0;
}
'''


def main() -> int:
    repo = Path(__file__).resolve().parent.parent
    inc_dir = None
    for cand in (
        Path("/tmp/haotian-0202-src/drivers/iokit"),
        repo / "upstream/kernel/drivers/iokit",
    ):
        if (cand / "MiniFramebufferSm8750Direct.h").is_file():
            inc_dir = cand
            break
    if inc_dir is None:
        sys.exit("MiniFramebufferSm8750Direct.h not found (apply kernel-0202 first)")

    cxx = os.environ.get("CXX", "g++")
    flags = [cxx, "-std=c++17", "-O2", "-Wall", "-Wextra", "-Werror", f"-I{inc_dir}"]
    if os.environ.get("DIRECT_SANITIZE") == "1":
        flags += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]

    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "test_dpu_direct.cpp"
        exe = Path(td) / "test_dpu_direct"
        src.write_text(HARNESS, encoding="utf-8")
        subprocess.run(flags + [str(src), "-o", str(exe)], check=True)
        subprocess.run([str(exe)], check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
