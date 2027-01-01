#!/usr/bin/env python3
"""Host regression tests for Batch 1 daily-use fixes (kernel-0228 + tools/inject_calls.m):
1. Voice call default audio route -> EARPIECE (with user speaker override & call-end restore).
2. Bluetooth HCI SCO/eSCO refusal (0x0408/0x0428 -> Command Status 0x11) + WCN7861 BT_EN-only recovery.
3. VoiceMemos built-in mic fallback under Bluetooth headphones (strip 0x4 | 0x80000, keep A2DP 0x20).
4. SSC/HID gyroscope fixes (ReportInterval/BatchInterval persistence, GyroTemperature, sampleNum, prop_lock).
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KERNEL = Path(os.environ.get("KERNEL_DIR", str(ROOT / "upstream" / "kernel")))
CC = os.environ.get("CC", "cc")


def must_contain(path: Path, needles: list[str]) -> str:
    text = path.read_text(encoding="utf-8")
    for n in needles:
        assert n in text, f"missing expected snippet in {path.name}: {n!r}"
    return text


def check_static_contracts() -> None:
    bt_h = must_contain(KERNEL / "include" / "board" / "bt.h", [
        "bool (*recover)(void);",
    ])
    assert "#include <stdbool.h>" in bt_h

    bt_uart = must_contain(KERNEL / "drivers" / "board" / "bt_uart.c", [
        "bt_peri_mode = (peri != 0);",
        "uart_set_rcg_115200(void)",
        "controller_recover(void)",
        ".recover = controller_recover,",
        "BT_RECOVER_MAX",
        "BT_RECOVER_COOLDOWN_US",
        "pmic_write(0x44, 0)",
        "pmic_write(0x44, 0x80)",
        "wcn_peri_bringup(true)",
    ])
    # Ensure controller_recover never touches shared WLAN RPMh rails or overwrites saved_rcg
    m = re.search(r"static bool\ncontroller_recover\(void\)\n\{(.*?)\n\}\n", bt_uart, re.S)
    assert m, "could not extract controller_recover body"
    rec_body = m.group(1)
    for forbidden in ("rpmh_write", "wlan_pdc", "saved_rcg", "power_on(", "clocks_on("):
        assert forbidden not in rec_body, f"controller_recover must not touch {forbidden}"

    must_contain(KERNEL / "drivers" / "board" / "bt_host.c", [
        "carry_attempt_recovery(",
        "controller->recover()",
        "BT_H4_EVENT, 0x10u, 0x01u, 0x01u",
        "delivered HCI_Hardware_Error to bluetoothd",
    ])

    must_contain(KERNEL / "drivers" / "board" / "modem_sm8750.c", [
        "static bool voice_route_user_set;",
        "prev == 0u && next != 0u && !voice_route_user_set",
        "voice: call active -> default audio route EARPIECE",
        "hakios_audio_sm8750_set_route(true);",
        "voice_route_user_set = true;",
        "voice_route_user_set = false;",
    ])

    must_contain(KERNEL / "drivers" / "board" / "ssc.c", [
        "gyroscope %u (%s%lld.%03d %s%lld.%03d %s%lld.%03d rad/s)",
        "MILLI(m.sample[1].v[0]), MILLI(m.sample[1].v[1]), MILLI(m.sample[1].v[2])",
    ])

    must_contain(KERNEL / "userland" / "userland" / "src" / "inject26.c", [
        "pthread_mutex_t prop_lock;",
        "pthread_mutex_init(&made->prop_lock, NULL);",
        'CFSTR("BatchInterval")',
        'CFSTR("GyroTemperature")',
        "IOHIDEventSetIntegerValue(event, 0x140004u, (CFIndex)(((c & 0xffffu) << 16) | 0x300u));",
        "IOHIDEventSetIntegerValue(event, 0x140005u, (CFIndex)c);",
        "ssc_keep_last(ssc_motion.sensor_ours[s], event);",
        'use_ssc = strstr(arguments, "sensors=1") != NULL;',
        "if (!use_ssc) {",
    ])

    must_contain(ROOT / "tools" / "inject_calls.m", [
        "HK_AV_OPT_ALLOW_BT",
        "HK_AV_OPT_ALLOW_BT_A2DP",
        "HK_AV_OPT_ALLOW_BT_HQ_REC",
        "vm_sanitize_options(",
        "vm_find_builtin_mic(",
        "vm_pin_builtin_mic(",
        "vm_setcat3_fn(",
        "overriding Bluetooth preferredInput -> MicrophoneBuiltIn",
    ])


C_TEST = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "bt_hci.h"

/* 1. BT HCI SCO/eSCO refusal tests directly against drivers/board/bt_hci.h */
static void test_bt_hci_sco(void)
{
    uint8_t ev[32];
    /* 0x0408 HCI_Setup_Synchronous_Connection */
    const uint8_t sco1[] = { BT_H4_COMMAND, 0x08, 0x04, 0x02, 0x01, 0x00 };
    unsigned n = bt_answer_here(sco1, sizeof(sco1), BT_Q_DEFAULT, ev, sizeof(ev));
    assert(n == 7);
    assert(ev[0] == BT_H4_EVENT && ev[1] == 0x0f && ev[2] == 0x04);
    assert(ev[3] == 0x11 && ev[4] == 0x01 && ev[5] == 0x08 && ev[6] == 0x04);

    /* 0x0428 HCI_Enhanced_Setup_Synchronous_Connection (triggered by VoiceMemos) */
    const uint8_t sco2[] = { BT_H4_COMMAND, 0x28, 0x04, 0x02, 0x01, 0x00 };
    n = bt_answer_here(sco2, sizeof(sco2), BT_Q_DEFAULT, ev, sizeof(ev));
    assert(n == 7);
    assert(ev[0] == BT_H4_EVENT && ev[1] == 0x0f && ev[2] == 0x04);
    assert(ev[3] == 0x11 && ev[4] == 0x01 && ev[5] == 0x28 && ev[6] == 0x04);

    /* Respects BT_Q_NO_SCO quirk bit off */
    n = bt_answer_here(sco2, sizeof(sco2), BT_Q_DEFAULT & ~BT_Q_NO_SCO, ev, sizeof(ev));
    assert(n == 0);

    /* Small room guard */
    n = bt_answer_here(sco2, sizeof(sco2), BT_Q_DEFAULT, ev, 6);
    assert(n == 0);

    /* Normal commands still pass through to the controller */
    const uint8_t hci_reset[] = { BT_H4_COMMAND, 0x03, 0x0c, 0x00 };
    assert(bt_answer_here(hci_reset, sizeof(hci_reset), BT_Q_DEFAULT, ev, sizeof(ev)) == 0);
    const uint8_t create_conn[] = { BT_H4_COMMAND, 0x05, 0x04, 0x00 };
    assert(bt_answer_here(create_conn, sizeof(create_conn), BT_Q_DEFAULT, ev, sizeof(ev)) == 0);
    const uint8_t le_scan[] = { BT_H4_COMMAND, 0x0c, 0x20, 0x02, 0x01, 0x00 };
    assert(bt_answer_here(le_scan, sizeof(le_scan), BT_Q_DEFAULT, ev, sizeof(ev)) == 0);
}

/* 2. Voice default earpiece state machine (mirrors drivers/board/modem_sm8750.c) */
static bool m_sub_audio[2];
static uint32_t m_vsid;
static bool m_user_set;
static unsigned m_calls;
static bool m_route_earpiece;
static unsigned m_route_changes;

static void mock_set_route(bool earpiece)
{
    m_route_earpiece = earpiece;
    m_route_changes++;
}

static void mock_sync_audio(void)
{
    uint32_t prev = m_vsid;
    uint32_t next = m_sub_audio[0] ? 0x11c05000u : (m_sub_audio[1] ? 0x11dc5000u : 0u);
    if (next != prev) {
        m_vsid = next;
        if (prev == 0u && next != 0u && !m_user_set) {
            mock_set_route(true);
        }
    }
}

static void mock_user_speaker(bool spk)
{
    m_user_set = true;
    mock_set_route(!spk);
}

static void mock_call_update(unsigned active, bool sub0_audio, bool sub1_audio)
{
    m_sub_audio[0] = sub0_audio;
    m_sub_audio[1] = sub1_audio;
    mock_sync_audio();
    if (active == 0 && m_calls > 0) {
        m_user_set = false;
        mock_set_route(false);
    }
    m_calls = active;
}

static void test_voice_earpiece_routing(void)
{
    m_sub_audio[0] = m_sub_audio[1] = false;
    m_vsid = 0; m_user_set = false; m_calls = 0;
    m_route_earpiece = false; m_route_changes = 0;

    /* Outgoing call dials (ringing, not yet CONVERSATION): stays speaker/idle */
    mock_call_update(1, false, false);
    assert(m_route_earpiece == false && m_route_changes == 0);

    /* Call connects (CONVERSATION): automatically switches to EARPIECE */
    mock_call_update(1, true, false);
    assert(m_route_earpiece == true && m_route_changes == 1);

    /* User taps Speaker ON (first tap!): switches to SPEAKER */
    mock_user_speaker(true);
    assert(m_route_earpiece == false && m_route_changes == 2);

    /* Duplicate CONVERSATION indication does NOT revert user's Speaker choice */
    mock_call_update(1, true, false);
    assert(m_route_earpiece == false && m_route_changes == 2);

    /* User taps Speaker OFF: switches back to EARPIECE */
    mock_user_speaker(false);
    assert(m_route_earpiece == true && m_route_changes == 3);

    /* Call ends: restores SPEAKER and clears user override */
    mock_call_update(0, false, false);
    assert(m_route_earpiece == false && m_user_set == false && m_route_changes == 4);

    /* Next call where user taps Speaker while still ringing: stays SPEAKER on connect */
    mock_call_update(1, false, false);
    mock_user_speaker(true);
    assert(m_route_earpiece == false);
    mock_call_update(1, true, false);
    assert(m_route_earpiece == false);

    /* End call -> clean reset -> SIM2 call defaults to EARPIECE */
    mock_call_update(0, false, false);
    mock_call_update(1, false, true);
    assert(m_vsid == 0x11dc5000u && m_route_earpiece == true);
}

/* 3. VoiceMemos AVAudioSession option sanitizer (mirrors tools/inject_calls.m) */
#define HK_AV_OPT_ALLOW_BT          0x4ul
#define HK_AV_OPT_ALLOW_BT_A2DP     0x20ul
#define HK_AV_OPT_ALLOW_BT_HQ_REC   0x80000ul

static unsigned long sanitize_vm_opts(const char *cat, unsigned long opts)
{
    bool is_pr = cat != NULL && strstr(cat, "PlayAndRecord") != NULL;
    bool is_rec = cat != NULL && (is_pr || strstr(cat, "CategoryRecord") != NULL);
    if (!is_rec) {
        return opts;
    }
    unsigned long out = opts & ~(HK_AV_OPT_ALLOW_BT | HK_AV_OPT_ALLOW_BT_HQ_REC);
    if (is_pr) {
        out |= HK_AV_OPT_ALLOW_BT_A2DP;
    }
    return out;
}

static void test_voicememos_bt_fallback(void)
{
    /* Exact 20-min log value: PlayAndRecord + 0x8000c (AllowBT | DefaultToSpeaker | AllowBTHQRec) */
    assert(sanitize_vm_opts("AVAudioSessionCategoryPlayAndRecord", 0x8000cul) == 0x28ul);
    /* PlayAndRecord with AllowBT only -> A2DP only */
    assert(sanitize_vm_opts("AVAudioSessionCategoryPlayAndRecord", 0x4ul) == 0x20ul);
    /* Record-only strips BT HFP/HQ without adding A2DP */
    assert(sanitize_vm_opts("AVAudioSessionCategoryRecord", 0x80004ul) == 0x0ul);
    /* Playback & Ambient untouched */
    assert(sanitize_vm_opts("AVAudioSessionCategoryPlayback", 0x24ul) == 0x24ul);
    assert(sanitize_vm_opts("AVAudioSessionCategoryAmbient", 0x0ul) == 0x0ul);
}

int main(void)
{
    test_bt_hci_sco();
    test_voice_earpiece_routing();
    test_voicememos_bt_fallback();
    printf("batch1-daily host tests: PASS\n");
    return 0;
}
"""


def run_c_tests() -> None:
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "batch1_test.c"
        exe = Path(td) / "batch1_test"
        src.write_text(C_TEST, encoding="utf-8")
        subprocess.run(
            [CC, "-std=gnu11", "-Wall", "-Wextra", "-Werror",
             "-I", str(KERNEL / "drivers" / "board"),
             str(src), "-o", str(exe)],
            check=True,
        )
        subprocess.run([str(exe)], check=True)


def run_upstream_bt_workbench() -> None:
    """Verify upstream bt_hci_test + bt_host_test + bt_uart_test still compile & pass."""
    here = KERNEL / "workbench"
    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        subprocess.run(["bash", str(KERNEL / "tools" / "kernel-view.sh"), str(work / "kernel")], check=True)
        src = work / "kernel" / "bsd" / "dev"
        boards = work / "boards"
        subprocess.run(
            ["python3", str(KERNEL / "tools" / "gen_headers.py"),
             "--devices", str(here / "devices"), "--out", str(boards), "hakios"],
            check=True,
        )
        (work / "identity").mkdir()
        ident = subprocess.check_output(
            ["python3", str(KERNEL / "arch" / "arm64" / "boot" / "mkidentity.py"), "--placeholder"],
            text=True,
        )
        (work / "identity" / "identity.h").write_text(ident, encoding="utf-8")
        flags = [
            CC, "-std=gnu11", "-Wall", "-Wextra", "-Wno-unknown-pragmas", "-Wno-unused-parameter",
            "-O2", "-pthread",
            f"-I{here}", f"-I{here / 'fakekernel'}", f"-I{src}", f"-I{src.parent}",
            f"-I{boards}", f"-I{work / 'identity'}", f"-I{KERNEL / 'arch' / 'arm64' / 'boot'}",
            str(here / "fakekernel" / "fakekernel.c"),
        ]
        bt_stub = work / "bt_stub.c"
        bt_stub.write_text("void hakios_bt_set_state(int s) { (void)s; }\n", encoding="utf-8")
        for name in ("bt_hci_test", "bt_host_test", "bt_uart_test", "bt_queue_test"):
            exe = work / name
            extra = [str(bt_stub)] if name == "bt_uart_test" else []
            subprocess.run(flags + [str(here / f"{name}.c")] + extra + ["-o", str(exe)], check=True)
            out = subprocess.check_output([str(exe)], text=True).strip()
            if name in ("bt_host_test", "bt_uart_test") and out and " " in out and "PASS" not in out.upper() and "OK" not in out.upper():
                for sc in out.split():
                    subprocess.run([str(exe), sc], check=True)
            print(f"upstream workbench {name} ({CC}): PASS")


def main() -> int:
    check_static_contracts()
    run_c_tests()
    run_upstream_bt_workbench()
    print(f"ALL test-batch1-daily checks PASSED ({CC})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
