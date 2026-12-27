// Compile the actual presenter copy and drop path against host buffers and lock assertions.
// Host SDK headers must win over drivers/board/time.h (Apple libc++ includes it via vector).
#include <time.h>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <vector>

struct RowJob {
	uint8_t *rawDst;
	const uint8_t *pixels;
	uint32_t stride, rawCopyStride;
	int32_t sx, sy;
	bool rawWhole;
};
/* COPY */

#define SWAP_QUEUE 4
static bool held;
static unsigned wakes;
#define IOLockLock(l) do { assert(!held); held = true; } while (0)
#define IOLockUnlock(l) do { assert(held); held = false; } while (0)
#define IOLockWakeup(l,ev,one) do { assert(held && (one)); ++wakes; } while (0)
struct IOMobileFramebuffer {
	unsigned fSwapFirst = SWAP_QUEUE - 1, fSwapsWaiting = 1, fStatLost = 0, fReportLost = 0;
	void dropQueuedSwap();
};
/* DROP */

/* RATE */
int main() {
	unsigned ok = 0;
	for (unsigned n = 1; n <= 3; ++n) {
		ok = scanFastPeriods(ok, 1, 8333333);
		assert(ok == n);
	}
	assert(!scanFastPeriods(2, 1, 16585000));
	assert(!scanFastPeriods(2, 2, 8333333));
	assert(!scanFastPeriods(2, 1, 0));
	assert(!scanFastPeriods(2, 1, 8750001));
	const unsigned width = 1320 * 4;
	const int height = 2868;
	for (unsigned stride : {5280u, 5312u, 5376u, 6144u, 6656u}) {
		for (bool trim : {false, true}) {
			const size_t bytes = size_t(stride) * height - (trim ? stride - width : 0);
			std::vector<uint8_t> src(bytes, 0xff);
			std::vector<uint8_t> dst(5760u * 3200u + 16u, 0x5a);
			bool whole = !trim && bytes <= 5760u * 3200u;
			uint32_t row = whole ? stride : width;
			for (int y = 0; y < height; ++y)
				memset(src.data() + size_t(y) * stride, y % 251, width);
			RowJob j{dst.data(), src.data(), stride, row, 0, 0, whole};
			for (int i = 0; i < 4; ++i)
				copyRawRows(&j, i * height / 4, (i + 1) * height / 4);
			for (int y = 0; y < height; ++y)
				assert(!memcmp(dst.data() + size_t(y) * row, src.data() + size_t(y) * stride, row));
			assert(dst.at(size_t(height) * row) == 0x5a);
		}
	}
	IOMobileFramebuffer f;
	f.dropQueuedSwap();
	assert(!held && wakes == 1 && f.fSwapFirst == 0 && f.fSwapsWaiting == 0);
	assert(f.fStatLost == 1 && f.fReportLost == 1);
}
