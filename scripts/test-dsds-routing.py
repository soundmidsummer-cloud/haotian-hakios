"""Run the patched DSDS tick and WMS paths against a local, in-memory transport."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "upstream/kernel/drivers/board/modem_sm8750.c").read_text()


def section(start, end):
    i = source.index(start)
    return source[i:source.index(end, i)]


test = r'''
#include <string.h>
#include <stdbool.h>
#include <stdint.h>
#include <errno.h>
#include <assert.h>
#include <stdio.h>
#define say(...) ((void)0)
#define lck_mtx_lock(x) assert(!locked++)
#define lck_mtx_unlock(x) assert(!--locked)
#define SYSCTL_INT(...)
#define bzero(x,n) memset(x, 0, n)
#define __unused
static int locked, sends, binds;
static int cellular_voice_slot = 1, cellular_sim_mask = 3, sim_slot_state[] = {1,1};
static uint64_t clock_us;
static uint64_t now_us(void) { return clock_us; }

static int port_send(void *p, unsigned n, unsigned port, uint8_t *q, size_t len) {
    assert(!locked && len >= 7);
    if (q[3] == 0x4c) {
        assert(len == 11 && q[10] == cellular_voice_slot - 1);
        binds++;
    } else {
        assert(q[3] == 0x20);
        sends++;
    }
    return 0;
}

static const uint8_t *qmi_tlv(const uint8_t *m, size_t len, int t, uint16_t *size) {
    assert(len == 14 && t == 2);
    *size = 4;
    return m + 10;
}

static struct { bool connected; int confirmed_slot; } nas_client = {true,1}, nas_client2 = {true,2};
static bool nas_opened = true, nas2_opened = true, nas_rebind_pending;
static int nas_control_sub = 0, nas_bound_sub, nas_next_us, control, report;
static bool fail_bind;
static void nas_ctl_bind_sub(uint8_t sub) { control = sub; }
static int hakios_nas_client_bind_sub(void *client, uint8_t sub) {
    assert(client == &nas_client);
    if (fail_bind) return -1;
    report = sub;
    return 0;
}
static void tick(int want_mask, int want_data, int want_voice) {
'''
test += section('/* 2b. Dynamic NAS reporting', '/* 3. Dynamic Voice')
test += '}\n'
test += section('#define WMS_SET_EVENT_REPORT', 'static LCK_GRP_DECLARE(sms_lock_grp')
test += section('static int wms_bound_slot', 'static void\nwms_read')
test += section('static int\nsms_transmit', 'static void\nsms_answer')
test += section('static void\nwms_receive', '} else if (message == WMS_SET_EVENT_REPORT') + '}}\n'
test += r'''
int main(void) {
    tick(3, 2, 0);
    assert(control == 1 && report == 0);
    tick(3, 2, 1);
    assert(control == 1 && report == 0);
    tick(2, 2, 1);
    assert(report == 1);
    nas_client2.confirmed_slot = 0;
    tick(3, 2, 1);
    assert(report == 1);
    nas_client2.confirmed_slot = 2;
    fail_bind = true;
    tick(3, 2, 1);
    assert(nas_bound_sub == 1);
    fail_bind = false;
    tick(3, 2, 1);
    assert(report == 0 && control == 1);
    tick(3, 1, 1);
    assert(report == 0 && control == 0);

    wms_port = (void*)1;
    wms_port_number = 1;
    wms_node = 5;
    uint8_t bind[] = {1,1,0,0}, msg[10] = {0};
    uint8_t ack[] = {2,1,2,0x4c,0,7,0,2,4,0,0,0,0,0};
    wms_request(WMS_BIND_SUBSCRIPTION, bind, sizeof bind);
    assert(binds == 1 && !wms_bound_slot);
    assert(sms_transmit(msg, sizeof msg, -1, false, 1) == EAGAIN);
    wms_receive(NULL, 4, 1, ack, sizeof ack);
    assert(!wms_bound_slot);
    ack[1] = 2;
    wms_receive(NULL, 5, 1, ack, sizeof ack);
    assert(!wms_bound_slot);
    ack[1] = 1;
    wms_receive(NULL, 5, 1, ack, sizeof ack);
    assert(wms_bound_slot == 1);
    assert(!sms_transmit(msg, sizeof msg, -1, false, 1) && sends == 1);

    /* A pending multipart delivery must not migrate to the new line. */
    cellular_voice_slot = 2;
    bind[3] = 1;
    wms_request(WMS_BIND_SUBSCRIPTION, bind, sizeof bind);
    assert(binds == 1 && sms_transmit(msg, sizeof msg, -1, true, 1) == EAGAIN);
    assert(sms_transmit(msg, sizeof msg, -1, false, 2) == EAGAIN);
    sms_out[0].used = false;
    wms_request(WMS_BIND_SUBSCRIPTION, bind, sizeof bind);
    assert(binds == 2 && !wms_bound_slot);
    ack[1] = 3;
    ack[10] = 1;
    wms_receive(NULL, 5, 1, ack, sizeof ack);
    assert(!wms_bound_slot);
    clock_us = 5000001;
    wms_request(WMS_BIND_SUBSCRIPTION, bind, sizeof bind);
    assert(binds == 3);
    ack[1] = 4;
    ack[10] = 0;
    wms_receive(NULL, 5, 1, ack, sizeof ack);
    assert(wms_bound_slot == 2);
    cellular_sim_mask = 1;
    assert(sms_transmit(msg, sizeof msg, -1, false, 2) == EAGAIN);
    cellular_sim_mask = 3;
    assert(!sms_transmit(msg, sizeof msg, -1, false, 2));
    assert(sends == 2 && !locked);
    puts("PASS independent NAS reports, fallback, rebind and WMS line selection");
}
'''
with tempfile.TemporaryDirectory() as directory:
    binary = Path(directory) / "routing"
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-fsanitize=undefined",
                    "-fsanitize-undefined-trap-on-error", "-x", "c", "-", "-o", binary],
                   input=test, text=True, check=True)
    subprocess.run([binary], check=True)
