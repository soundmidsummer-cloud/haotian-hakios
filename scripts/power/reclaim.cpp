#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

#define GPU_CLIENTS 1
#define GPU_KEPT 1
#define GPU_RECLAIM_WAIT_MS 50
#define NSEC_PER_MSEC 1000000ULL
#define NSEC_PER_SEC 1000000000ULL
struct Memory {
	int refs = 1;
	void release() { assert(refs > 0); --refs; }
	void retain() { ++refs; }
};
struct gpu_kept { Memory *memory; uint64_t address, size; };
struct Left { unsigned fence[2]; };
static bool retired, unmap_ok, gGPUReported, close_on_wait;
static unsigned gGPUReclaim = 1, calls, waits, frees;
static uint64_t ticks, ms, mb;
struct HakiosGPUUserClient {
	bool fClosed = false;
	uint64_t fKeptBytes = 0;
	unsigned fLeftCount = 1;
	Left fLeft[1] = {{{0, 7}}};
	gpu_kept *fKept = nullptr;
	void reap() { if (retired) fLeftCount = 0; }
	void dropKept(gpu_kept *);
	uint64_t reclaimAddress(uint64_t);
};
static HakiosGPUUserClient *gGPUClients[1];
static uint64_t mach_absolute_time() { return ticks; }
static void absolutetime_to_nanoseconds(uint64_t delta, uint64_t *ns) { *ns = delta * 1000 / 24; }
static bool hakios_gpu_ready() { return true; }
static bool hakios_gpu_unmap(uint64_t, uint64_t) { return unmap_ok; }
static void hakios_gpu_address_free(uint64_t, uint64_t) { ++frees; }
static bool hakios_gpu_done(unsigned) { return retired; }
static uint64_t hakios_gpu_address(uint64_t) { return ++calls == 3 ? 4096 : 0; }
static void gpuWait(unsigned fence, unsigned budget) {
	assert(fence == 7 && budget == 50 && !waits++);
	ticks += 1200000;
	retired = true;
	// Model close and removal while the global lock is released.
	if (close_on_wait) {
		gGPUClients[0]->fClosed = true;
		gGPUClients[0] = nullptr;
	}
}
static void hakios_gpu_space(uint64_t *, uint32_t *, uint64_t *, unsigned *, unsigned *, uint64_t *, uint32_t *) {}
template<typename... Args>
static void IOLog(const char *fmt, uint64_t, uint64_t kept, uint32_t given, uint32_t, uint64_t waited, Args...) {
	if (!strstr(fmt, "NO_RANGE")) assert(given == 1);
	ms = waited;
	mb = kept;
}
/* DROP */
/* RECLAIM */
int main() {
	for (int mode = 0; mode < 4; ++mode) {
		HakiosGPUUserClient c;
		Memory mem;
		gpu_kept k{&mem, 8192, 1ULL << 20};
		c.fKept = &k;
		c.fKeptBytes = k.size;
		gGPUClients[0] = &c;
		retired = false;
		ticks = waits = calls = frees = ms = mb = 0;
		unmap_ok = mode != 2;
		close_on_wait = mode == 1;
		gGPUReclaim = mode != 3;
		auto addr = c.reclaimAddress(8192);
		if (!gGPUReclaim) {
			assert(!addr && !waits && mem.refs == 1 && calls == 1);
			continue;
		}
		assert(waits == 1 && ms == 50 && mb == 1);
		assert(c.fKeptBytes == 0 && !k.memory);
		assert(frees == unsigned(unmap_ok) && mem.refs == int(!unmap_ok));
		assert(close_on_wait ? (!addr && calls == 2) : (addr == 4096 && calls == 3));
	}
	puts("PASS reclaim 24 MHz, rescan, close during wait, failed unmap, disabled");
}
