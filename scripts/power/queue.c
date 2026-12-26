#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
/* LIMIT */
static struct { bool ready, hwsched; unsigned hwctx_count; } g_a8 = {true, true, 2};
static unsigned calls, fail, accepted;
static uint32_t adreno8_hwctx_submit_slot(unsigned slot, const uint64_t *addr,
    const uint32_t *words, unsigned count) {
	assert(slot == 1 && count && count <= 64 && 8 + 3*count <= 255);
	assert(*addr == accepted && *words == accepted + 1);
	if (++calls == fail) return 0;
	accepted += count;
	return calls;
}
#define adreno8_gpu_submit(a,w,c) 0
/* SUBMIT */

/* Eligibility only. No host inference of actual GMU residency. */
static bool eligible(bool ifpc, bool smoke, bool oob_released, unsigned outstanding, bool failed) {
	return ifpc && smoke && oob_released && !outstanding && !failed;
}
int main(void) {
	uint64_t addr[256];
	uint32_t words[256];
	for (unsigned i = 0; i < 256; i++) {
		addr[i] = i;
		words[i] = i + 1;
	}
	for (unsigned n = 1; n <= 256; n++) {
		unsigned chunks = (n + 63) / 64;
		for (fail = 0; fail <= chunks; fail++) {
			unsigned prefix = 0;
			calls = accepted = 0;
			unsigned result = adreno8_gpu_submit_prio(1, addr, words, n, &prefix);
			if (fail) {
				assert(!result && prefix == fail - 1 && accepted == 64 * prefix);
			} else {
				assert(result == chunks && accepted == n);
			}
		}
	}
	for (unsigned bits = 0; bits < 32; bits++)
		assert(eligible(bits&1, bits&2, bits&4, bits&8, bits&16) == (bits == 7));
	puts("PASS FIFO chunks, prefix fences and IFPC eligibility model");
}
