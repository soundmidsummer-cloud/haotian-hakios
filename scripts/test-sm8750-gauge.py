"""Exercise the actual SM8750 gauge code in a patched kernel tree using scripted I2C reads."""
from pathlib import Path
import os
import subprocess
import tempfile


def run():
    source = (Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board/battery_sm8750.c").read_text()
    confirm = source[source.index("static bool\nbq_confirm_soc"):source.index("static void\nbattery_sm8750_thread")]
    capacity = source[source.index("bool rem_ok ="):source.index("if (round == 0")]
    program = r"""
#include <assert.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#define sleep_us(x) ((void)0)
#define say(...) ((void)0)
enum { BQ_REG_REM_CAP, BQ_REG_FULL_CAP, BQ_REG_SOC };
static int values[2], read_count;
static uint16_t last_full;
static unsigned capacity_errors;
static bool bq_read_u16_retry(int reg, uint16_t *out) {
    assert(read_count < 2);
    assert(reg == BQ_REG_SOC || reg == read_count);
    int v = values[read_count++];
    *out = (uint16_t)v;
    return v >= 0;
}
""" + confirm + r"""
static void check_soc(int prior, int sample, int second, int third, int expected) {
    uint16_t soc = sample;
    values[0] = second;
    values[1] = third;
    read_count = 0;
    int result = bq_confirm_soc(&soc, prior) ? soc : -1;
    assert(result == expected);
}
static void check_capacity(int soc, int r, int f, int expected, int expected_full) {
    values[0] = r;
    values[1] = f;
    read_count = 0;
    uint16_t rem = 0, full = 0;
""" + capacity + r"""
    assert(rem == expected && full == expected_full);
}
int main(void) {
    /* A negative bus value simulates failure. A negative result rejects this sample. */
    check_soc(95, 0, 95, 95, 95);
    check_soc(94, 1, 94, 94, 94);
    check_soc(95, 0, 95, 94, -1);
    check_soc(95, 0, -1, 95, -1);
    check_soc(95, 0, 0, -1, 0);
    check_soc(1, 0, -1, -1, 0);
    check_soc(-1, 1, 1, -1, 1);
    check_soc(-1, 0, 96, 96, 96);
    check_soc(99, 100, -1, -1, 100);
    check_soc(0, 95, 95, 95, 95);

    /* Reproduce the on-device 89 -> 0 -> 89 trace even if both reads said 0. */
    int pending = -1;
    assert(bq_accept_poll(89, 4303, 90, &pending));
    assert(!bq_accept_poll(0, 4303, 89, &pending));
    assert(bq_accept_poll(89, 4303, 89, &pending) && pending == -1);
    assert(!bq_accept_poll(1, 4304, 89, &pending));
    assert(bq_accept_poll(89, 4303, 89, &pending));
    assert(!bq_accept_poll(0, 3800, 89, &pending));
    assert(bq_accept_poll(0, 3800, 89, &pending));
    assert(bq_accept_poll(0, 3300, 89, &pending));
    assert(bq_accept_poll(1, 3550, 2, &pending));
    assert(!bq_accept_poll(0, 4303, -1, &pending));
    assert(bq_accept_poll(93, 4303, -1, &pending));
    assert(!bq_accept_poll(98, 4303, 49, &pending));
    assert(bq_accept_poll(97, 4303, 49, &pending));

    /* Simulate successive samples, retaining the last valid full capacity. */
    check_capacity(94, -1, -1, 0, 0);
    check_capacity(94, 5424, 5774, 5424, 5774);
    check_capacity(94, 0, 5774, 5428, 5774);
    check_capacity(94, -1, -1, 5428, 5774);
    check_capacity(0, 0, 5774, 0, 5774);
    check_capacity(1, 0, 5774, 0, 5774);
    check_capacity(2, 0, 0, 115, 5774);
    check_capacity(60, 6001, 6000, 3600, 6000);
    check_capacity(100, 0, -1, 6000, 6000);

    /* Charge status consistency: SOC=100% must not flap between FULL (4) and CHARGING (1). */
    bool ext = false;
    assert(bq_charge_status(100, true,  true, 4818000, 3, &ext) == 4 && ext);
    assert(bq_charge_status(100, false, true, 4818000, 3, &ext) == 4 && ext);
    assert(bq_charge_status(100, false, true, 4865000, 4, &ext) == 4 && ext);
    assert(bq_charge_status(100, false, true, 4865000, 5, &ext) == 4 && ext);
    assert(bq_charge_status(99,  true,  true, 4818000, 3, &ext) == 1 && ext);
    assert(bq_charge_status(99,  false, true, 4818000, 3, &ext) == 1 && ext);
    assert(bq_charge_status(100, false, true, 5000000, 7, &ext) == 3 && ext);
    assert(bq_charge_status(100, false, true, 5000000, 0, &ext) == 3 && ext);
    assert(bq_charge_status(100, false, true, 0,       0, &ext) == 2 && !ext);
    assert(bq_charge_status(100, true,  false, 0,      0, &ext) == 4 && ext);
    assert(bq_charge_status(80,  true,  false, 0,      0, &ext) == 1 && ext);
    assert(bq_charge_status(80,  false, false, 0,      0, &ext) == 2 && !ext);
    puts("PASS 10 SOC, 13 poll, 9 capacity and 12 charge-status checks");
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "gauge.c"
        path.write_text(program)
        binary = path.with_suffix("")
        subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Werror",
                        str(path), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    run()
