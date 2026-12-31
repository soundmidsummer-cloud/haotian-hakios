// Harness for the actual IOMFB wait, completion and delivery methods.
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

using IOReturn = int;
using AbsoluteTime = uint64_t;
using io_user_reference_t = uint64_t;
using OSAsyncReference64 = uint64_t[8];
enum { kIOReturnSuccess, kIOReturnTimeout, kIOReturnBusy, kIOReturnNotOpen, kIOReturnNoResources };
enum { SWAP_QUEUE=2, SWAP_ID=0, SWAP_HELD_MS=700, kMillisecondScale=1000,
       THREAD_UNINT=0, THREAD_TIMED_OUT=1, kFBNotifyFrameInfo=3, kIOUserNotifyOptionCanDrop=1 };
#define IOLog(...) ((void)std::snprintf(nullptr,0,__VA_ARGS__))
#define hakios_tl IOLog
static unsigned gCadence;
static uint32_t gFrameInfoLeadUs;
static unsigned hurry_calls;
static void hakios_adreno8_gpu_hurry(void) { hurry_calls++; }
static bool gTouchLat, latch=true, drop;
static uint64_t now=1ULL<<34, edge, last[8];
static unsigned length, calls, wakes;
static uint64_t mach_absolute_time() { return now; }
static uint64_t absolutetime_to_continuoustime(uint64_t t) { return t+71; }
static uint64_t continuoustime_to_absolutetime(uint64_t t) { return t < 71 ? 0 : t-71; }
static uint64_t phase;
static bool hakios_dpu_te_phase(unsigned hz, uint64_t *edge, uint64_t *period) {
    assert(hz==120);
    *edge=phase; *period=8290;
    return phase!=0;
}
static uint64_t usToAbs(uint64_t us) { return us; }
static unsigned long long micros(uint64_t t) { return t; }
static unsigned refreshHz() { return 120; }
static bool hakios_dpu_present_latch(uint64_t *t,uint32_t *slot) {
    *t=edge; *slot=1; return latch;
}
static uint32_t swapWord(uint32_t id, unsigned) { return id; }
static void clock_interval_to_deadline(unsigned ms,unsigned scale,AbsoluteTime *t) { *t=now+ms*scale; }
static void IOLockLock(bool &held) { assert(!held); held=true; }
static void IOLockUnlock(bool &held) { assert(held); held=false; }
static void IOLockWakeup(bool held,void *,bool one) { assert(held && !one); wakes++; }
static int IOLockSleepDeadline(bool held,void *,AbsoluteTime t,int) {
    assert(held && t>now); return THREAD_TIMED_OUT;
}
struct IOMobileFramebufferUserClient {
    unsigned refs=1, fSent=0, fUnsent=0, fFrameMask=7;
    bool fClosed=false, fLock=false;
    unsigned fPorts[4]={0,0,0,1}, fCallbacks[4]={0,0,0,2}, fRefcons[4]={}, fTask=0;
    void retain() { refs++; }
    void release() { assert(refs>1); refs--; }
    void setAsyncReference64(OSAsyncReference64,unsigned port,unsigned callback,unsigned,unsigned) {
        assert(fLock && refs==3 && port==1 && callback==2);
    }
    int sendAsyncResult64WithOptions(OSAsyncReference64,int,uint64_t *v,unsigned n,unsigned) {
        assert(fLock && n<=8); memcpy(last,v,n*sizeof(*v)); length=n; calls++; return drop;
    }
    void sendFrame(uint32_t,const uint64_t[3]);
};
struct IOMobileFramebuffer {
    bool fSwapLock, fBlocked;
    uint32_t fUnconfirmed, fPresenting, fOnGlass, fSwapsWaiting, fSwapFirst, fSwap[SWAP_QUEUE];
    uint32_t fTakenCount, fDroppedCount, fEstimatedCount, fHurryHist;
    uint8_t fHurryIdx;
    uint64_t fCadStart, fCadPrevious, fCadMax;
    uint32_t fCadSecond, fCadTaken, fCadEstimated, fCadLost, fCadQueueLost;
    uint32_t fDrawWaits, fDrawStale, fCadWaits, fCadStale;
    uint64_t fSubmittedAt, fLastTaken, fLastReported, fReadyAt;
    IOMobileFramebufferUserClient *fListeners[4];
    IOReturn waitSwap(uint32_t,uint32_t);
    void finishPresent(uint32_t,uint64_t);
    IOReturn subscribe(IOMobileFramebufferUserClient *,bool);
    void completeSwap(uint32_t,uint64_t,uint64_t,uint64_t,bool);
};
/* WAIT */
/* FINISH */
/* SEND */

static uint64_t stamp(unsigned i) { return last[i]+(last[i+1]<<32); }
int main() {
    uint64_t period=0;
    assert(!presentHoldUntil(now,now+18000));
    phase=now-2000;
    uint64_t next=nextPanelPulse(now,0,&period);
    assert(period==8290 && next==now+6290);
    assert(nextPanelPulse(now,next,&period)==next+period);
    assert(nextPanelPulse(next,0,&period)==next+period);
    assert(!presentHoldUntil(now,0) && !presentHoldUntil(now,1));
    assert(!presentHoldUntil(now,next+71) && !presentHoldUntil(now,UINT64_MAX));
    assert(presentHoldUntil(now,next+period+71)==next+100);
    assert(presentHoldUntil(now,next+2*period+71)==next+period+100);
    IOMobileFramebuffer fb{};
    IOMobileFramebufferUserClient c[5];
    for (unsigned i=0;i<4;i++) assert(!fb.subscribe(c+i,true));
    assert(fb.subscribe(c+4,true)==kIOReturnNoResources);
    for (unsigned i=1;i<4;i++) assert(!fb.subscribe(c+i,false) && c[i].refs==1);
    assert(!fb.subscribe(c,true) && c->refs==2);
    constexpr unsigned poll=0x80000000u;
    fb.fSwapFirst=1; fb.fSwapsWaiting=2; fb.fSwap[0]=2; fb.fSwap[1]=1;
    assert(fb.waitSwap(2,poll|1)==kIOReturnBusy && fb.waitSwap(0,poll|2)==kIOReturnBusy);
    fb.fSwapsWaiting=0;
    for (unsigned id=1;id<=1000;id++) {
        fb.fPresenting=id;
        fb.fReadyAt=now+5; fb.fSubmittedAt=now+10; edge=now+8333; now=edge+1;
        assert(fb.waitSwap(id,poll|1)==kIOReturnBusy);
        fb.finishPresent(id,now+71);
        assert(!fb.waitSwap(id,poll|1) && !fb.waitSwap(0,poll|2));
        assert(fb.waitSwap(id,poll)==kIOReturnBusy && !fb.waitSwap(id-1,poll));
        assert(length==8 && last[0]==(poll|7) && last[1]==id);
        assert(stamp(2)==edge+71 && stamp(4)==now+71 && stamp(6)==fb.fReadyAt+71);
    }
    assert(wakes==1000 && calls==1000 && fb.fTakenCount==1000 && !fb.fEstimatedCount);
    assert(fb.waitSwap(1000,0)==kIOReturnTimeout);
    c->fFrameMask=5; fb.completeSwap(1001,0,0,0,false);
    assert(length==6 && stamp(2)==now+71 && stamp(4)==now+71 && fb.fOnGlass==1000);
    fb.fPresenting=1002; fb.fSubmittedAt=now; now+=100; // stale edge
    fb.finishPresent(1002,0);
    assert(fb.fEstimatedCount==1 && stamp(2)==now+71 && fb.fOnGlass==1002);
    drop=true; fb.fPresenting=1003; fb.fSubmittedAt=0; fb.finishPresent(1003,0);
    assert(c->fUnsent==1 && fb.fDroppedCount==1 && fb.fOnGlass==1002);
    c->fClosed=true; latch=false; fb.fPresenting=1004; fb.fSubmittedAt=now;
    fb.finishPresent(1004,0);
    assert(fb.fBlocked && fb.fDroppedCount==2 && calls==1003 && fb.fOnGlass==1002);
    assert(fb.waitSwap(1004,poll|1)==kIOReturnTimeout && fb.waitSwap(0,poll|2)==kIOReturnTimeout);
    assert(!fb.subscribe(c,false) && c->refs==1 && fb.subscribe(c,true)==kIOReturnNotOpen);
    assert(!fb.fCadStart);
    IOMobileFramebuffer meter{};
    gCadence=1; latch=true;
    const uint64_t began=now+20000;
    for (unsigned n=0; n<=7200; n++) {
        edge=began+n*1000000ULL/120;
        now=edge+1;
        meter.fSubmittedAt=edge-10;
        meter.finishPresent(n+1,0);
        assert(meter.fCadSecond==n/120 && meter.fCadTaken==n%120+1);
        assert(!meter.fCadEstimated && !meter.fCadLost && meter.fCadMax<=8334);
    }
    meter.fDrawWaits=2; meter.fDrawStale=1;
    meter.fSubmittedAt=0;
    meter.finishPresent(7202,0);
    assert(meter.fCadLost==1 && meter.fCadWaits==2 && meter.fCadStale==1);
    meter.fDrawWaits=meter.fDrawStale=0;
    meter.fSubmittedAt=now;
    now+=100;
    meter.finishPresent(7203,0);
    assert(meter.fCadEstimated==1);
    meter.fCadQueueLost=1;
    edge=now+3000000; now=edge+1;
    meter.fSubmittedAt=edge-50;
    meter.finishPresent(7204,0);
    assert(!meter.fCadWaits && !meter.fCadStale);
    assert(meter.fCadSecond==63 && meter.fCadMax>=3000000 && !meter.fCadQueueLost);

    // Verify fb_lead_us phase lead (no false hold on 120Hz shifted req) + display-side gpu_hurry
    gCadence = 0;
    gFrameInfoLeadUs = 4000;
    phase = now - 2000;
    uint64_t next2 = nextPanelPulse(now, 0, &period);
    assert(!presentHoldUntil(now, next2 + 3311 + 71));
    assert(!presentHoldUntil(now, next2 - 4000 + 71));
    assert(presentHoldUntil(now, next2 + period + 71) == next2 + 100);
    IOMobileFramebuffer fb2{};
    IOMobileFramebufferUserClient c2{};
    assert(!fb2.subscribe(&c2, true));
    latch = true; drop = false;
    uint64_t base = now + 50000;
    fb2.fPresenting = 1; fb2.fReadyAt = base; fb2.fSubmittedAt = base + 100;
    edge = base + 8290; now = edge + 10;
    fb2.finishPresent(1, 0);
    assert(stamp(2) == edge - 4000 + 71);
    hurry_calls = 0;
    for (unsigned m = 2; m <= 4; m++) {
        uint64_t prev = edge;
        fb2.fPresenting = m;
        fb2.fReadyAt = prev + 8333 + 1200;
        fb2.fSubmittedAt = fb2.fReadyAt + 400;
        edge = prev + 16666;
        now = edge + 10;
        fb2.finishPresent(m, 0);
    }
    assert(hurry_calls == 1);
    gFrameInfoLeadUs = 0;
}
