"""Exercise the patched SM8750 MCA write path and charge state with a mock GLINK peer."""
import os
from pathlib import Path
import subprocess
import tempfile


def run():
    source = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/adsp_sm8750.c").read_text()

    def section(start, end):
        pos = source.index(start)
        return source[pos:source.index(end, pos)]

    constants = "\n".join(line for line in source.splitlines()
                          if line.startswith(("#define A8750_MCA_", "#define A8750_BATTMGR_")))
    write = section("static bool\na8750_mca_write_raw(", "static void\na8750_mca_snapshot(")
    apply = section("static bool\na8750_mca_apply_charging(", "bool\nhakios_adsp_sm8750_mca_telemetry(")
    step = section("static int\na8750_temp_zone(", "static void\na8750_battmgr_thread(")
    program = constants + r"""
#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#define say(...) do { if (0) printf(__VA_ARGS__); } while (0)
#define lck_mtx_lock(x) ((void)0)
#define lck_mtx_unlock(x) ((void)0)
#define sleep_ms(x) ((void)0)
#define bzero(p, n) memset(p, 0, n)
#define A8750_CH_PMIC 1
static uint32_t a8750_mca_seq;
static struct { uint32_t answers, opcode, prop, seq, len, res; } a8750_bm;
static const uint32_t order[] = {
    A8750_MCA_INPUT_CURR_LMT, A8750_MCA_CHG_CURR, A8750_MCA_TERM_CURR,
    A8750_MCA_TERM_VOLT, A8750_MCA_CP_STATE, A8750_MCA_INPUT_SUSPEND,
    A8750_MCA_ENABLE_CHG
};
enum failure { OK, SEND_ERROR, REFUSED, TIMEOUT, WRONG_SEQ };
static enum failure fault;
static unsigned fail_at, writes, enables, stops, snapshots;
static uint32_t limits[2];
static bool refuse_stop;

static void a8750_mca_snapshot(const char *tag) {
    assert(strcmp(tag, "post") == 0);
    snapshots++;
}

static int a8750_ch_send(int channel, const void *data, uint32_t len) {
    uint32_t q[6];
    memcpy(q, data, sizeof(q));
    assert(channel == A8750_CH_PMIC && len == 276);
    assert(q[0] == A8750_BATTMGR_OWNER && q[1] == A8750_BATTMGR_REQ && q[2] == A8750_MCA_WRITE);
    enum failure result = OK;
    if (q[3] == A8750_MCA_ENABLE_CHG && q[5] == 0) {
        stops++;
        if (refuse_stop) result = REFUSED;
    } else {
        assert(stops == 0 && writes < 7 && q[3] == order[writes]);
        if (writes < 2) limits[writes] = q[5];
        if (q[3] == A8750_MCA_ENABLE_CHG) {
            assert(q[5] == 1);
            enables++;
        }
        if (++writes == fail_at) result = fault;
    }
    if (result == SEND_ERROR) return -1;
    if (result == TIMEOUT) return 0;
    a8750_bm.opcode = q[2];
    a8750_bm.prop = q[3];
    a8750_bm.seq = q[4] + (result == WRONG_SEQ);
    a8750_bm.len = 280;
    a8750_bm.res = (result == REFUSED);
    a8750_bm.answers++;
    return 0;
}
""" + write + apply + step + r"""
static void reset_peer(void) {
    fail_at = writes = enables = stops = snapshots = 0;
    refuse_stop = false;
}

static void poll_ok(struct a8750_charge_state *s, uint32_t type, int32_t temp) {
    reset_peer();
    a8750_mca_charge_step(s, 6, true, 5000000, type, temp);
    assert(writes == 7 && enables == 1 && stops == 0 && snapshots == 1);
    assert(s->applied && s->type == type && !s->disable_pending);
}

static void quiet(struct a8750_charge_state *s, unsigned count, uint32_t type) {
    reset_peer();
    for (unsigned i = 0; i < count; ++i) {
        a8750_mca_charge_step(s, 20+i, true, 5000000, type, 31);
        assert(!writes && !stops && !snapshots && s->applied && s->type == 50);
    }
}

static void unstable_source(void) {
    struct a8750_charge_state s = {0};
    poll_ok(&s, 3, 31);
    assert(limits[0] == 1500 && limits[1] == 2000);
    poll_ok(&s, 50, 31);
    assert(limits[0] == 500 && limits[1] == 500);
    /* Reproduce the burst at t=426..461, including intervening DCP polls. */
    quiet(&s, 6, 3);
    quiet(&s, 1, 50);
    quiet(&s, 8, 3);
    quiet(&s, 1, 50);
    quiet(&s, 14, 3);
    a8750_mca_charge_step(&s, 200, false, 0, 0, 0);
    assert(!writes && !stops);
    quiet(&s, 14, 3);
    quiet(&s, 1, 0);
    quiet(&s, 14, 2);
    quiet(&s, 14, 3);
    poll_ok(&s, 3, 31);
    assert(limits[0] == 1500 && limits[1] == 2000);

    poll_ok(&s, 50, 31);
    quiet(&s, 14, 3);
    fault = REFUSED;
    fail_at = 3;
    a8750_mca_charge_step(&s, 300, true, 5000000, 3, 31);
    assert(writes == 3 && !enables && stops == 1 && !s.applied);
    reset_peer();
    a8750_mca_charge_step(&s, 301, true, 5000000, 3, 31);
    assert(limits[0] == 500 && limits[1] == 500 && enables == 1);
    quiet(&s, 1, 3);
    a8750_mca_charge_step(&s, 303, true, 5000000, 3, 49);
    assert(s.zone == 4 && s.type == 50 && writes == 7 && limits[0] == 500);
    reset_peer();
    a8750_mca_charge_step(&s, 304, true, 5000000, 3, 55);
    assert(stops == 1 && !writes && s.temp_hold);
    reset_peer();
    a8750_mca_charge_step(&s, 305, true, 5000000, 3, 48);
    assert(!writes && !stops);
    poll_ok(&s, 50, 31);
    reset_peer();
    a8750_mca_charge_step(&s, 306, true, 0, 50, 31);
    assert(stops == 1 && !writes && !s.applied);
    poll_ok(&s, 3, 31);
    puts("PASS MCA type 50 burst, recovery, interruptions, failed promotion, thermal and unplug");
}

int main(void) {
    unstable_source();
    /* Each prerequisite must stop the sequence. An unacknowledged enable
     * also needs an explicit disable, even if the firmware may have applied it. */
    for (int f = SEND_ERROR; f <= WRONG_SEQ; ++f) {
        for (unsigned i = 1; i <= 7; ++i) {
            struct a8750_charge_state s = {0};
            reset_peer();
            fault = f;
            fail_at = i;
            a8750_mca_charge_step(&s, 0, true, 5000000, 3, 33);
            assert(writes == i && enables == (i == 7) && stops == 1 && snapshots == 0);
            assert(!s.applied && !s.disable_pending && s.type == 0);
            poll_ok(&s, 3, 33);
        }
    }

    struct a8750_charge_state s = {0};
    poll_ok(&s, 1, 33);
    reset_peer();
    a8750_mca_charge_step(&s, 7, true, 5000000, 1, 34);
    assert(writes == 0 && stops == 0 && s.applied);
    /* Changing charger with an active profile: a failed stop must block
     * all setup writes, even if telemetry is missing on the next poll. */
    fault = REFUSED;
    fail_at = 2;
    refuse_stop = true;
    a8750_mca_charge_step(&s, 8, true, 5000000, 3, 33);
    assert(!s.applied && s.type == 1 && s.disable_pending && stops == 1 && enables == 0);
    a8750_mca_charge_step(&s, 9, false, 0, 0, 0);
    assert(s.disable_pending && stops == 2 && writes == 2);
    refuse_stop = false;
    a8750_mca_charge_step(&s, 10, true, 5000000, 3, 33);
    assert(!s.applied && !s.disable_pending && stops == 3 && writes == 2);
    poll_ok(&s, 3, 33);

    reset_peer();
    fail_at = 4;
    a8750_mca_charge_step(&s, 11, true, 5000000, 3, 49);
    assert(!s.applied && s.zone == 0 && enables == 0 && stops == 1);
    poll_ok(&s, 3, 49);
    reset_peer();
    refuse_stop = true;
    a8750_mca_charge_step(&s, 12, true, 5000000, 3, 55);
    assert(!s.applied && s.disable_pending && s.temp_hold && stops == 1);
    refuse_stop = false;
    a8750_mca_charge_step(&s, 13, true, 5000000, 3, 53);
    a8750_mca_charge_step(&s, 14, true, 5000000, 3, 48);
    assert(!s.disable_pending && s.temp_hold && stops == 2 && writes == 0);
    poll_ok(&s, 3, 47);
    reset_peer();
    a8750_mca_charge_step(&s, 15, true, 5000000, 3, -6);
    assert(!s.applied && stops == 1 && writes == 0);
    poll_ok(&s, 3, 33);
    reset_peer();
    a8750_mca_charge_step(&s, 16, true, 0, 3, 33);
    assert(!s.applied && stops == 1 && writes == 0);
    puts("PASS MCA: 28 write faults, recovery, reconfiguration, stop retries, temperature and unplug");
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "mca.c"
        path.write_text(program)
        binary = path.with_suffix("")
        subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Werror",
                        str(path), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    run()
