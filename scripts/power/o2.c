/* The real sender and mode state machine with simulated DSI and INTF1. */
#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "backlight_core.h"
#include "thermal_core.h"

/* DSI_REGS */
#define BL_DCS 1
#define say(...) ((void)0)
#define dpu_say(...) ((void)0)
#define dsi_reachable(on) true
#define dcs_start() true
#define bl_choose() ((void)0)
#define NSEC_PER_MSEC 1000000
#define NSEC_PER_USEC 1000
static struct { unsigned backend, dsi; bool video_mode; } profile = {1, 0x0ae94000, false};
static unsigned dsi = 0x1000, mode = 2, found_dma_control;
static bool broken, found_known, found_cmd_mode;
static unsigned regs[DSI_SIZE / 4], fifo[4], n, sends, locks, bad_send, fail_rate;
static unsigned jitter, hz = 60, next_hz, te_hz_override;
static bool locked, capture;
static uint64_t ticks = 19200000;
static uint32_t tb_hz = 19200000;
static uint64_t now_us(void) { return ticks * 1000000ULL / tb_hz; }
static void delay(unsigned us) { ticks += (uint64_t)us * tb_hz / 1000000ULL; }
static void delay_for_interval(unsigned n, unsigned unit) { delay(n * unit / 1000); }
static uint64_t mach_absolute_time(void) { return ticks; }
static void absolutetime_to_nanoseconds(uint64_t at, uint64_t *ns) { *ns = at * 1000000000ULL / tb_hz; }
static void clock_interval_to_deadline(uint32_t n, uint32_t unit, uint64_t *dl) {
    *dl = ticks + ((uint64_t)n * unit * tb_hz) / 1000000000ULL;
}
#define __unused __attribute__((unused))
typedef void *thread_call_t;
typedef void *thread_call_param_t;
typedef void (*thread_call_func_t)(thread_call_param_t, thread_call_param_t);
static thread_call_t thread_call_allocate(thread_call_func_t fn, thread_call_param_t p) { (void)fn; (void)p; return (thread_call_t)1; }
static void thread_call_enter(thread_call_t c) { (void)c; }
static void thread_call_enter_delayed(thread_call_t c, uint64_t dl) { (void)c; (void)dl; }
static void thread_call_cancel(thread_call_t c) { (void)c; }
#define LCK_GRP_DECLARE(name, str) int name __unused = 0
#define LCK_MTX_DECLARE(name, grp) int name __unused = 0
#define lck_mtx_lock(p) do { assert(!locked); locked = true; locks++; } while (0)
#define lck_mtx_unlock(p) do { assert(locked); locked = false; } while (0)
static uint32_t rd(unsigned a) { assert((locked || a == dsi+DSI_STATUS) && a >= dsi && a < dsi + DSI_SIZE); return regs[(a-dsi)/4]; }
static void int_clear(unsigned bits) { regs[DSI_INT_CTRL/4] &= ~bits; }
static bool int_wait(unsigned mask, unsigned us) { return sends != bad_send; }
static void wr(unsigned addr, unsigned value) {
    unsigned off = addr - dsi;
    assert(locked && off < DSI_SIZE);
    regs[off/4] = value;
    if (off == DSI_TPG_DMA_FIFO_RESET && value) n = 0;
    if (off == DSI_TEST_PATTERN_GEN_CMD_DMA_INIT_VAL) { assert(n < 4); fifo[n++] = value; }
    if (off != DSI_CMD_MODE_DMA_SW_TRIGGER) return;
    assert(!(regs[DSI_COMMAND_MODE_DMA_CTRL/4] & DMA_CTRL_LOW_POWER));
    unsigned words = regs[DSI_DMA_CMD_LENGTH/4] / 4;
    assert((n == 2 && words == 1 && !fifo[1]) || (n == 4 && words == 4));
    if (words == 1) next_hz = fifo[0] & 0xff00 ? 60 : 120;
    for (unsigned i = 0; i < words; i++) {
        bool last = i + 1 == words;
        uint32_t w = fifo[i];
        assert(w >> 24 == (last ? 0x80u : 0u));
        uint8_t row[] = {w >> 16, 0, 0, last ? 0 : 0x40, 0, 0, 2, w, w >> 8};
        if (capture) assert(fwrite(row, 1, sizeof(row), stdout) == sizeof(row));
    }
    sends++;
}
/* DSI_TX */

#define INTF(x) 0
#define SPLASH_PHYS 0xfc800000u
/* TE_REGS */
static struct {
    bool wide, scale_capable, ready, pending;
    unsigned panel_w, panel_h, row_bytes, buffer_pa[1], dst_w[2], shown;
    uint64_t last_kick;
    uint32_t pending_frame;
    bool verify_clock, quiescing, need_start, pending_manual;
    unsigned ctl, flush, pending_idx, waits_long;
    bool tx_fault;
} g_dpu = { false, true, true, false, 1440, 3200, 5760, {SPLASH_PHYS}, {720,720}, 1, 0, 0, true, false, false, false, 0, 3 };
static unsigned sync = 1, fb = 60, latch, kick, freeze_te;
static unsigned thermal = 2;
static int32_t hottest = 510;
static void hakios_thermal_status(int32_t *t, uint32_t *step, uint32_t *most, uint32_t *grace) {
    assert(!step && !most && !grace);
    *t = hottest;
}
static bool identity = true, clocks = true, stuck;
typedef void *DTEntry;
enum { kSuccess=0 };
static struct hakios_board { const char *name; } board = {"haotian"};
static const struct hakios_board *hakios_board(void) { return &board; }
static const char *panel_name = "o2_42_02_0a_dsc_cmd";
static int SecureDTLookupEntry(void *root, const char *path, DTEntry *entry) {
    assert(!root && !strcmp(path,"/chosen"));
    *entry = &board;
    return !identity;
}
static int SecureDTGetProperty(DTEntry entry, const char *key, const void **data, unsigned *size) {
    assert(entry == &board && !strcmp(key, "hakios,panel"));
    *data = panel_name;
    *size = strlen(panel_name)+1;
    return kSuccess;
}
/* IDENTITY */
static bool dpu_scan_live(void) { return clocks; }
static bool PE_parse_boot_argn(const char *key, uint32_t *value, size_t bytes) {
    assert(bytes == sizeof(*value));
    *value = !strcmp(key,"dpu_sync") ? sync : !strcmp(key,"fb_latch") ? latch :
             !strcmp(key,"thermal") ? thermal : !strcmp(key,"dpu_hz") ? (sync ? 120 : 0) :
             !strcmp(key,"fb_hz") ? fb : !strcmp(key,"fb_still") ? 0 :
             !strcmp(key,"fb_still_ms") ? 1000 : 1;
    return true;
}
#define __builtin_arm_dsb(x) ((void)0)
#define CTL(x) (x)
enum { CTL_FLUSH=4, CTL_START=8 };
static bool o2_manual_start;
static uint32_t o2_saved_vsync, o2_saved_ar;
static uint32_t ar_cfg = 0x80000001u, vsync_cfg = 0x00180031u, manual_frames;
static void dpu_o2_diag_te(const char *tag) { (void)tag; }
static uint32_t hakios_backlight_dsi_status(void) { assert(!g_dpu.quiescing); return regs[DSI_STATUS/4]; }
static uint32_t period_ms = 500, ar_stuck, ctl_busy;
static uint64_t dpu_te_edge(void);
/* THERMAL_FRESH */
/* QUIESCE_READ */
static unsigned dpu_reg(unsigned reg) {
    assert(clocks);
    /* DPU INTF_TEAR always clocks from 19.2 MHz XO regardless of tb24. */
    uint64_t hw_ticks = tb_hz == 24000000 ? (ticks * 4ULL) / 5ULL : ticks;
    unsigned scan_hz = fail_rate == 60 ? 120u : ((ar_cfg & (1u << 31)) ? 60u : hz);
    unsigned period = 19200000 / scan_hz;
    unsigned te_period = 19200000 / (te_hz_override ? te_hz_override : hz);
    switch (reg) {
    case 0xac: return (ar_cfg & (1u << 31)) ? (unsigned)(hw_ticks / period) : manual_frames;
    case 0x2c0: return ar_stuck;
    case CTL_FLUSH: return stuck ? 3 : 0;
    case CTL_START: return ctl_busy;
    case INTF_TEAR_AUTOREFRESH_CONFIG: return ar_cfg;
    case INTF_TEAR_SYNC_CONFIG_VSYNC: return vsync_cfg;
    case INTF_TEAR_VSYNC_INIT_VAL:
    case INTF_TEAR_START_POS: return 3200;
    case INTF_TEAR_INT_COUNT_VAL: return freeze_te ? 3200 : 3200 + (hw_ticks % te_period) / 49;
    default: assert(0); return 0;
    }
}
static void dpu_reg_wr(unsigned addr, unsigned value) {
    if (addr == INTF_TEAR_AUTOREFRESH_CONFIG) {
        ar_cfg = value;
        return;
    }
    if (addr == INTF_TEAR_SYNC_CONFIG_VSYNC) {
        vsync_cfg = value;
        return;
    }
    if (addr == CTL_START) {
        assert(value == 1u && !(ar_cfg & (1u << 31)));
        manual_frames++;
        if (jitter && manual_frames == jitter) delay(14000u);
        else if (jitter && manual_frames == jitter + 1) delay(2600u);
        else delay(fail_rate == 120 ? 16667u : 8300u);
        return;
    }
    assert(addr == CTL_FLUSH && value == g_dpu.flush);
    if (!o2_manual_start) {
        assert(g_dpu.last_kick == ticks && !locked && sends >= 2);
        if (next_hz != fail_rate) hz = next_hz;
    }
    kick++;
}
/* TX_IDLE */
/* KICK */
/* O2 */

int main(void) {
    regs[DSI_CTRL/4] = 0x1f5;
    regs[DSI_HW_VERSION/4] = 0x20090000;
    regs[DSI_COMMAND_MODE_DMA_CTRL/4] = DMA_CTRL_LOW_POWER;
    regs[DSI_DMA_CMD_LENGTH/4] = 77;
    capture = true;
    assert(dpu_o2_timing(0, NULL) && dpu_o2_timing(1, NULL));
    assert(hakios_dpu_submit_time() == ticks);
    assert(hz == 60 && locks == 2 && sends == 4 && kick == 2);
    capture = false;
    sends = 0;
    regs[DSI_STATUS/4] = DSI_STATUS_CMD_MDP_BUSY;
    assert(!dpu_o2_timing(0, NULL) && !locked && !sends);
    regs[DSI_STATUS/4] = DSI_STATUS_CMD_DMA_BUSY;
    assert(!dpu_o2_timing(0, NULL) && !locked && !sends);
    regs[DSI_STATUS/4] = 0;
    regs[DSI_TEST_PATTERN_GEN_CTRL/4] = 1;
    assert(!dpu_o2_timing(0, NULL) && !locked && !sends);
    regs[DSI_TEST_PATTERN_GEN_CTRL/4] = 0;
    bad_send = 1;
    assert(!dpu_o2_timing(0, NULL) && !locked && sends == 1 && kick == 2);
    assert(regs[DSI_DMA_CMD_LENGTH/4] == 77 && regs[DSI_COMMAND_MODE_DMA_CTRL/4] == DMA_CTRL_LOW_POWER);
    sends = bad_send = 0;
    assert(!dpu_o2_rate(12,0,120) && !dpu_o2_rate(12,130000000,120));
    assert(!dpu_o2_rate(UINT32_MAX,100000000,120));
    sync = 0;
    assert(dpu_o2_trial() && !sends);
    latch = 1;
    assert(dpu_o2_trial() && !sends && hakios_dpu_te_ready(60) && !hakios_dpu_te_ready(120));
    uint64_t pulse = 0, period = 0;
    assert(hakios_dpu_te_phase(60, &pulse, &period) && period > 319950 && period < 320050);
    assert(!hakios_dpu_te_phase(120, &pulse, &period));
    delay(20);
    assert(dpu_o2_sample_phase() == pulse);
    delay(100000);
    assert(!hakios_dpu_te_phase(60, &pulse, &period));
    assert(dpu_o2_sample_phase() > pulse && hakios_dpu_te_phase(60, &pulse, &period));
    hz = 120;
    ticks = pulse + 160000 + 2000;
    assert(!dpu_o2_sample_phase() && o2_edge == pulse);
    hz = 60;
    latch = 0;
    sync = 1; identity = false;
    assert(dpu_o2_trial() && !sends && !hakios_dpu_o2_confirm(true));
    identity = true;
    board.name = "annibale";
    assert(dpu_o2_trial() && !sends);
    board.name = "haotian";
    panel_name = "o2_42_02_0a_dsc_cmd_extra";
    assert(dpu_o2_trial() && !sends);
    panel_name = "o2_42_02_0a_dsc_cmd";
    thermal = 1;
    assert(dpu_o2_trial() && !sends);
    thermal = 2;
    hottest = 950;
    assert(dpu_o2_trial() && !sends);
    hottest = 510;
    g_dpu.wide = true;
    assert(dpu_o2_trial() && !sends);
    g_dpu.wide = false; freeze_te = 1;
    assert(dpu_o2_trial() && !sends);
    freeze_te = 0;
    regs[DSI_STATUS/4] = DSI_STATUS_CMD_DMA_BUSY;
    assert(dpu_o2_trial() && !sends && !hakios_dpu_o2_fault());
    regs[DSI_STATUS/4] = 0;
    assert(dpu_o2_trial() && hz == 120 && sends == 2 && o2_manual_start && g_dpu.need_start && !(ar_cfg & (1u << 31)));
    assert(!hakios_dpu_o2_confirm(false) && o2_state == O2_RESTORED && !o2_manual_start && !g_dpu.need_start && ar_cfg == 0x80000001u);
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true) && o2_manual_start);
    assert(hakios_dpu_te_ready(120) && !hakios_dpu_te_ready(60));
    for (unsigned i = 1; i <= 64; i++) {
        uint64_t previous = o2_edge;
        delay(8333);
        assert(dpu_o2_sample_phase() > previous);
        assert(hakios_dpu_te_phase(120, &pulse, &period) && period > 159900 && period < 160100);
        assert(!hakios_dpu_te_phase(60, &pulse, &period));
    }
    ticks += 120ULL * 19200000;
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED && !o2_manual_start && ar_cfg == 0x80000001u);
    assert(hakios_dpu_te_ready(60) && !hakios_dpu_te_ready(120));
    unsigned before_nolatch = sends;
    fb = 120;
    assert(dpu_o2_trial() && sends == before_nolatch);  /* no latch */
    latch = 1;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    delay(500000);
    assert(hakios_dpu_o2_monitor(false));
    /* Dropping TE to 60 Hz (counter exceeds 120 Hz window) triggers restore. */
    hz = 60;
    delay(500000);
    ticks = (ticks / 320000ULL + 1ULL) * 320000ULL + 260000ULL;
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED && !o2_manual_start && ar_cfg == 0x80000001u);
    hottest = TH_NONE;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    delay(4000000);
    assert(hakios_dpu_o2_monitor(false));
    delay(1100000);
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED);
    hottest = 600;
    assert(dpu_o2_trial());
    hottest = 950;
    assert(!hakios_dpu_o2_confirm(true) && o2_state == O2_RESTORED);
    hottest = 600;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    hottest = TH_NONE;
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED);
    hottest = 949;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    assert(hakios_dpu_o2_monitor(false));
    hottest = 950;
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED);
    hottest = 600;
    fail_rate = 120;
    assert(dpu_o2_trial() && o2_state == O2_RESTORED);
    fail_rate = 0; bad_send = sends + 2;
    assert(dpu_o2_trial() && o2_state == O2_RESTORED && !locked);
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    freeze_te = 1;
    delay(500000);
    assert(!hakios_dpu_o2_monitor(false) && hakios_dpu_o2_fault());
    freeze_te = 0;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    assert(!hakios_dpu_o2_monitor(true) && o2_state == O2_RESTORED);
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    unsigned before = sends;
    clocks = false;
    assert(!hakios_dpu_o2_monitor(false) && hakios_dpu_o2_fault() && sends == before);
    assert(!hakios_dpu_te_ready(120) && !hakios_dpu_te_ready(60));
    clocks = true; stuck = true; g_dpu.pending = true; g_dpu.pending_idx = 1;
    uint64_t edge = 0;
    uint32_t slot = 0;
    assert(!hakios_dpu_present_latch(&edge, &slot) && g_dpu.pending);
    stuck = false;
    assert(hakios_dpu_present_latch(&edge, &slot) && slot == 1 && edge <= ticks && !g_dpu.pending);
    assert(!hakios_dpu_present_latch(&edge, &slot));
    fail_rate = 60;
    assert(!dpu_o2_restore() && hakios_dpu_o2_fault());

    /* Verify default tb24=1 (24 MHz mach_absolute_time vs 19.2 MHz DPU TEAR). */
    tb_hz = 24000000;
    ticks = 24000000;
    ar_cfg = 0x80000001u; o2_manual_start = false; g_dpu.need_start = false;
    hz = 60; next_hz = 0; fail_rate = 0; bad_send = 0; sends = 0;
    sync = 0; fb = 60; latch = 1; thermal = 2; hottest = 510;
    clocks = true; stuck = false; freeze_te = 0; g_dpu.pending = false;
    assert(dpu_o2_trial() && !sends && hakios_dpu_te_ready(60) && !hakios_dpu_te_ready(120));
    assert(hakios_dpu_te_phase(60, &pulse, &period) && period > 399900 && period < 400100);
    delay(20);
    assert(dpu_o2_sample_phase() == pulse);
    delay(16667);
    assert(dpu_o2_sample_phase() > pulse);
    sync = 1; fb = 120; latch = 1;
    assert(dpu_o2_trial() && hz == 120 && hakios_dpu_o2_confirm(true));
    assert(hakios_dpu_te_ready(120) && !hakios_dpu_te_ready(60));
    assert(hakios_dpu_te_phase(120, &pulse, &period) && period > 199900 && period < 200100);
    for (unsigned i = 1; i <= 32; i++) {
        uint64_t previous = o2_edge;
        delay(8334);
        assert(dpu_o2_sample_phase() > previous);
        assert(hakios_dpu_te_phase(120, &pulse, &period) && period > 199900 && period < 200100);
    }
    /* Verify haotian real-hardware case: 60 Hz scanout + 120 Hz external TE @ 24 MHz. */
    ar_cfg = 0x80000001u; o2_manual_start = false; g_dpu.need_start = false;
    hz = 60; te_hz_override = 120; sends = 0;
    sync = 0; fb = 60; latch = 1;
    assert(dpu_o2_trial() && !sends && o2_te_div == 2u && hakios_dpu_te_ready(60) && !hakios_dpu_te_ready(120));
    assert(hakios_dpu_te_phase(60, &pulse, &period) && period > 399800 && period < 400200);
    delay(20);
    assert(dpu_o2_sample_phase() == pulse);
    delay(16667); /* 2 TE pulses = 1 scanout frame */
    assert(dpu_o2_sample_phase() > pulse);
    assert(hakios_dpu_te_phase(60, &pulse, &period) && period > 399800 && period < 400200);
    delay(25000); /* 3 TE pulses (odd parity) must still lock 60 Hz scanout period */
    assert(dpu_o2_sample_phase() > pulse);
    assert(hakios_dpu_te_phase(60, &pulse, &period) && period > 399800 && period < 400200);
    /* Stage 2 (--panel-only): pausing autorefresh + manual CTL_START locks 120 Hz and restores 60 Hz cleanly. */
    ar_cfg = 0x80000001u;
    sync = 1; fb = 60; latch = 0; sends = 0;
    regs[DSI_STATUS/4] = DSI_STATUS_CMD_DMA_BUSY;
    assert(dpu_o2_trial() && !sends && !o2_manual_start && ar_cfg == 0x80000001u && !hakios_dpu_o2_fault());
    regs[DSI_STATUS/4] = 0;
    assert(dpu_o2_trial() && sends == 2 && hz == 120 && o2_te_div == 1u && o2_manual_start && g_dpu.need_start && !(ar_cfg & (1u << 31)));
    assert(hakios_dpu_o2_confirm(true) && hakios_dpu_te_ready(120) && !hakios_dpu_te_ready(60));
    /* Rollback restores XBL autorefresh (0x80000001) + 60 Hz scanout (te_div=2) cleanly. */
    assert(!hakios_dpu_o2_monitor(true) && o2_state == O2_RESTORED && !o2_manual_start && !g_dpu.need_start && ar_cfg == 0x80000001u && o2_te_div == 2u);
    assert(hakios_dpu_te_ready(60) && !hakios_dpu_te_ready(120));
    /* If manual CTL_START cannot sustain 120 Hz, trial restores autorefresh + 60 Hz cleanly. */
    fail_rate = 120; sends = 0;
    assert(dpu_o2_trial() && o2_state == O2_RESTORED && !o2_manual_start && ar_cfg == 0x80000001u && o2_te_div == 2u);
    /* Frozen TE during rollback still fails closed (O2_FAULT). */
    fail_rate = 0;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    freeze_te = 1;
    assert(!hakios_dpu_o2_monitor(true) && hakios_dpu_o2_fault());
    freeze_te = 0;
    te_hz_override = 0;
    /* Exercise the actual 0194 retirement code, not a successful FLUSH stub. */
    ar_cfg = 0x80000001u; hz = 60;
    ar_stuck = 1;
    assert(!dpu_o2_pause_autorefresh() && !o2_manual_start && ar_cfg == 0x80000001u);
    ar_stuck = 0;
    assert(dpu_o2_pause_autorefresh());
    jitter = manual_frames + 4;
    assert(!dpu_o2_window_manual_120()); /* 14 + 2.6 ms hides inside a valid 12-beat mean */
    jitter = 0;
    assert(dpu_o2_window_manual_120());
    g_dpu.pending = g_dpu.pending_manual = true;
    g_dpu.pending_frame = manual_frames;
    g_dpu.pending_idx = 2;
    g_dpu.last_kick = ticks;
    assert(!dpu_retire_pending(false,0,false) && g_dpu.pending);
    clocks = false;
    assert(!dpu_flush_done() && g_dpu.pending);
    clocks = true;
    manual_frames += 2;
    assert(!dpu_flush_done()); /* discontinuity, not proof of our frame */
    manual_frames -= 2;
    ctl_busy = 1;
    regs[DSI_STATUS/4] = 4;
    delay(20000);
    assert(!dpu_flush_done());
    ctl_busy = 0;
    assert(dpu_retire_pending(false,0,false) && g_dpu.shown == 2 && !g_dpu.pending);
    g_dpu.pending_manual = true;
    g_dpu.pending_frame = UINT32_MAX;
    manual_frames = 0;
    assert(dpu_flush_done());
    g_dpu.quiescing = true;
    regs[DSI_STATUS/4] = 0;
    assert(dpu_o2_wait_tx_idle(false));
    assert(!dpu_o2_idle(0xffffffffu) && !dpu_o2_idle(2u));
    before = kick;
    regs[DSI_STATUS/4] = 4;
    assert(!dpu_kick() && kick == before && g_dpu.tx_fault);
    regs[DSI_STATUS/4] = 0;
    assert(!dpu_kick() && kick == before);
    g_dpu.tx_fault = g_dpu.quiescing = g_dpu.pending_manual = false;
    dpu_o2_resume_autorefresh();
    te_hz_override = 120; hz = 60;
    fb = 120; sync = latch = 1;
    hottest = 0;
    before = sends;
    assert(dpu_o2_trial() && before == sends);
    hottest = 510;
    assert(dpu_o2_trial() && hakios_dpu_o2_confirm(true));
    o2_sample_at = ticks;
    delay(1499999);
    assert(hakios_thermal_o2_fresh());
    delay(1);
    assert(!hakios_thermal_o2_fresh());
    assert(!hakios_dpu_o2_monitor(false) && o2_state == O2_RESTORED);
    /* Unknown timebase must fail closed. */
    tb_hz = 10000000;
    assert(dpu_te_edge() == 0);
}
