// Deterministic interleavings at the IOKit lock handoff. Extract the actual
// publisher and condition loop, including the pre-sleep recheck.
#include <cassert>
#include <cstdint>
struct MiniIOSurface { uint32_t drawn; };
static MiniIOSurface layer{7}, other{7};
static int lockObject, *gGPULock = &lockObject;
enum { THREAD_AWAKENED, THREAD_TIMED_OUT, THREAD_UNINT };
static unsigned sleeps, wakes, mode;
static bool locked;
static uint64_t now;
static uint64_t mach_absolute_time() { return now; }
static void IOLockLock(int *p) { assert(p == gGPULock && !locked); locked = true; }
static void IOLockUnlock(int *p) { assert(p == gGPULock && locked); locked = false; }
static void IOLockWakeup(int *p, void *event, bool one) {
    assert(locked && p == gGPULock && !one);
    assert(event == (mode == 1 && sleeps == 1 ? &other.drawn : &layer.drawn));
    ++wakes;
}
static int IOLockSleepDeadline(int *, void *, uint64_t, int);
/* MARK */
/* WRITE */
static int IOLockSleepDeadline(int *p, void *event, uint64_t until, int how) {
    assert(gSurfaceWaiters == 1 && event == &layer.drawn && until == 33000 && how == THREAD_UNINT);
    ++sleeps;
    IOLockUnlock(p);
    IOLockLock(p); // GPU owns the same lock during publication
    if (mode == 0) publishSurfaceWrite(&layer, 8);
    if (mode == 1 && sleeps == 1) publishSurfaceWrite(&other, 9);
    if (mode == 1 && sleeps == 2) publishSurfaceWrite(&layer, 10);
    IOLockUnlock(p);
    IOLockLock(p); // reacquired by the display thread
    now += mode >= 2 ? 33000 : 100;
    assert(sleeps <= 2);
    return mode == 2 ? THREAD_TIMED_OUT : THREAD_AWAKENED;
}

int main() {
    MiniIOSurfaceWaitForWrite(&layer, 0, 33000);
    MiniIOSurfaceWaitForWrite(&layer, 6, 33000); // already published
    MiniIOSurfaceWaitForWrite(&layer, 7, 0);
    assert(!sleeps && !locked);
    for (mode = 0; mode < 4; ++mode) {
        now = sleeps = wakes = 0;
        layer.drawn = 7;
        MiniIOSurfaceWaitForWrite(&layer, 7, 33000);
        assert(!gSurfaceWaiters && !locked && sleeps == (mode == 1 ? 2u : 1u));
        assert(MiniIOSurfaceDrawMark(&layer) == (mode == 0 ? 8 : mode == 1 ? 10 : 7));
        assert(wakes == (mode >= 2 ? 0 : sleeps));
        IOLockLock(gGPULock);
        publishSurfaceWrite(&layer, 11);
        IOLockUnlock(gGPULock);
        assert(wakes == (mode >= 2 ? 0 : sleeps));
    }
}
