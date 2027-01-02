#!/usr/bin/env python3
"""Host regression tests for Batch 2 daily-use fixes:
1. Alarm popup (tools/inject_calls.m + pack-darwin26-boot.sh):
   - SpringBoard allows ActivityKit alert/output/input/authorization BSServiceConnection endpoints
     and leaves ACActivityAuthorization/ACActivityCenter enabled while keeping push-token/frequent-updates
     blocked; VoiceMemos/InCallService still block ActivityKit.
   - liveactivitiesd gets libhakios-calls.dylib with apsd-only bypass/sync-XPC guard.
2. Home Screen Weather widget (tools/inject_chrono26.c):
   - com.apple.weather.widget / .WeatherWidget / WeatherWidget.appex are allowed by default,
     opt-in weather_quiet=1 suppresses them, and watchdog widgets (Sleep/Passbook/Stocks/GC) stay blocked.
3. SMS reply input box (tools/inject_sms.m):
   - IMCTSMSUtilities / IMCTSMSUtilitiesManager isMessagesTheDefaultTextApp -> YES in MobileSMS & imagent,
     shouldShowEntryView diagnostic hook, dynamic MCC -> ISO country code mapping in deliver().
4. Bluetooth Page Scan & auto-reconnect after AirDrop/VoiceMemos (kernel-0233 + pack-darwin26-boot.sh):
   - Direct C host tests against drivers/board/bt_hci.h for BT_Q_PAGESCAN (0x400):
     0xfd08/0xfe49/0xff7d/0xfe58 -> 0x0c1a translation & bt_untranslate, 0x0c1a Page Scan preservation
     under ScanCore / paired-disconnected state, proactive post-disconnect (evt 0x0005) Page Scan restore,
     and internal Command Complete swallowing.
   - Persistent MobileBluetooth & Preferences/Bluetooth directories in pack-darwin26-boot.sh.
"""
import os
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
    # 1. Alarm popup (SpringBoard ActivityKit alert/output/input + liveactivitiesd apsd guard)
    calls = must_contain(ROOT / "tools" / "inject_calls.m", [
        'strcmp(getprogname(), "liveactivitiesd") == 0',
        "calls_install_aps_bypass();",
        "calls_install_xpc_guard(false, false);",
        "vm_springboard_allows_activity_endpoint(",
        '"com.apple.activitykit.alert"',
        '"com.apple.activitykit.output"',
        '"com.apple.activitykit.input"',
        '"activity-push-token"',
        '"activity-frequent-updates-observation"',
        '"ClockAngel"',
        '"mobiletimer"',
        "if (!is_springboard)",
    ])
    # VoiceMemos must still block ActivityKit
    assert 'strcmp(getprogname(), "VoiceMemos") == 0' in calls

    # 2. Weather widget unblocked by default, opt-in weather_quiet=1
    must_contain(ROOT / "tools" / "inject_chrono26.c", [
        "static bool g_quiet_weather_widget;",
        'rw_bootarg_token(args, "weather_quiet=1")',
        'if (g_quiet_weather_widget && file && !strcmp(file, "WeatherWidget.appex"))',
        "g_quiet_weather_widget = rw_weather_quiet(boot);",
    ])

    # 3. SMS reply box (default text app guard + CTMessage._replyEnabled + SendEnabledKey + dynamic country code)
    sms = must_contain(ROOT / "tools" / "inject_sms.m", [
        "install_default_text_app_hooks(void)",
        '"IMCTSMSUtilities"',
        '"IMCTSMSUtilitiesManager"',
        '"isMessagesTheDefaultTextApp"',
        "sms_set_ctmessage_reply_enabled(",
        '"_replyEnabled"',
        '"IMDCTMessageDictionarySendEnabledKey"',
        "our_should_show_entry_view(",
        '"CKChatController"',
        '"shouldShowEntryView"',
        "sms_iso_country_code(void)",
        '"kern.hakios.cellular_mcc"',
    ])
    assert 'phoneNumberWithDigits:countryCode:"), m.sender, @"ch"' not in sms, (
        "deliver() must not hardcode Swiss countryCode @\"ch\""
    )

    # 4. Pack script: liveactivitiesd injection + BT persistence directories
    pack = must_contain(ROOT / "scripts" / "pack-darwin26-boot.sh", [
        "ScreenshotServicesService assetsd liveactivitiesd",
        "/private/var/root/Library/Preferences/Bluetooth",
        "/private/var/mobile/Library/MobileBluetooth",
        "/private/var/mobile/Library/Preferences/Bluetooth",
    ])
    assert pack.count("ScreenshotServicesService assetsd liveactivitiesd") >= 2, (
        "liveactivitiesd must be in both libhakios26 and fallback inject.conf blocks"
    )

    # 5. Kernel bt_host.c integration
    must_contain(KERNEL / "drivers" / "board" / "bt_host.c", [
        "static struct bt_pagescan pagescan;",
        "bt_pagescan_reset(&pagescan, true);",
        "bt_pagescan_translate(&pagescan,",
        "bt_pagescan_filter_cmd(&pagescan,",
        "bt_pagescan_swallow_complete(&pagescan,",
        "bt_pagescan_note_event(&pagescan,",
        "bt: classic disconnect -> restoring Page Scan via HCI 0x0c1a",
    ])


BT_C_TEST = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "bt_hci.h"

static void test_bt_pagescan(void)
{
    struct bt_pagescan ps;
    uint8_t out[32];
    uint16_t orig = 0;

    assert((BT_Q_DEFAULT & BT_Q_PAGESCAN) == BT_Q_PAGESCAN);
    memset(&ps, 0, sizeof(ps));

    /* 1. _ACI_SetBTSCPageScan (0xfd08) enable=1 translates to HCI 0x0c1a (0x02) */
    const uint8_t aci_ps_on[] = { BT_H4_COMMAND, 0x08, 0xfd, 7, 0x01, 0x00, 0x08, 0x12, 0x00, 0x01, 0x00 };
    unsigned n = bt_pagescan_translate(&ps, aci_ps_on, sizeof(aci_ps_on), BT_Q_DEFAULT, out, sizeof(out), &orig);
    assert(n == 5 && orig == 0xfd08u);
    assert(out[0] == BT_H4_COMMAND && out[1] == 0x1a && out[2] == 0x0c && out[3] == 1 && out[4] == 0x02);
    assert(ps.scancore_page == true && ps.chip_scan_enable == 0x02);

    /* Untranslate 0x0c1a Command Complete -> 0xfd08 */
    uint8_t cc[7] = { BT_H4_EVENT, 0x0e, 0x04, 0x01, 0x1a, 0x0c, 0x00 };
    assert(bt_untranslate(cc, sizeof(cc), 0x0c1au, orig));
    assert(cc[4] == 0x08 && cc[5] == 0xfd && cc[6] == 0x00);

    /* 2. Host sends standard 0x0c1a (0x01 Inquiry only) while ScanCore PageScan is on -> upgraded to 0x03 */
    uint8_t hci_scan_inq[] = { BT_H4_COMMAND, 0x1a, 0x0c, 1, 0x01 };
    assert(bt_pagescan_filter_cmd(&ps, hci_scan_inq, sizeof(hci_scan_inq), BT_Q_DEFAULT) == true);
    assert(hci_scan_inq[4] == 0x03);
    assert(ps.host_scan_enable == 0x01 && ps.chip_scan_enable == 0x03);

    /* 3. _ACI_SetBTSCPageScan enable=0 while NOT paired -> drops Page Scan back to Inquiry-only (0x01) */
    const uint8_t aci_ps_off[] = { BT_H4_COMMAND, 0x08, 0xfd, 7, 0x00, 0x00, 0x08, 0x12, 0x00, 0x01, 0x00 };
    orig = 0;
    n = bt_pagescan_translate(&ps, aci_ps_off, sizeof(aci_ps_off), BT_Q_DEFAULT, out, sizeof(out), &orig);
    assert(n == 5 && orig == 0xfd08u && out[4] == 0x01);
    assert(ps.scancore_page == false && ps.chip_scan_enable == 0x01);

    /* 4. _ACI_HRBWriteScanEnable (0xff7d) & BCM 0xfe58 / 0xfe49 */
    const uint8_t aci_hrb[] = { BT_H4_COMMAND, 0x7d, 0xff, 2, 0x02, 0x00 };
    orig = 0;
    n = bt_pagescan_translate(&ps, aci_hrb, sizeof(aci_hrb), BT_Q_DEFAULT, out, sizeof(out), &orig);
    assert(n == 5 && orig == 0xff7du && out[4] == 0x02);

    const uint8_t bcm_hrb[] = { BT_H4_COMMAND, 0x58, 0xfe, 2, 0x00, 0x00 };
    orig = 0;
    n = bt_pagescan_translate(&ps, bcm_hrb, sizeof(bcm_hrb), BT_Q_DEFAULT, out, sizeof(out), &orig);
    assert(n == 5 && orig == 0xfe58u && out[4] == 0x00);

    const uint8_t bcm_ps_on[] = { BT_H4_COMMAND, 0x49, 0xfe, 5, 0x01, 0x00, 0x08, 0x12, 0x00 };
    orig = 0;
    n = bt_pagescan_translate(&ps, bcm_ps_on, sizeof(bcm_ps_on), BT_Q_DEFAULT, out, sizeof(out), &orig);
    assert(n == 5 && orig == 0xfe49u && out[4] == 0x02);

    /* Turn ScanCore off again before pairing scenario */
    const uint8_t bcm_ps_off[] = { BT_H4_COMMAND, 0x49, 0xfe, 5, 0x00, 0x00, 0x08, 0x12, 0x00 };
    assert(bt_pagescan_translate(&ps, bcm_ps_off, sizeof(bcm_ps_off), BT_Q_DEFAULT, out, sizeof(out), &orig) == 5);
    assert(out[4] == 0x00);

    /* 5. Replay 47fb23e scenario: headphones connect (evt 0x03 ACL h=0x0002), pair (evt 0x18),
     * host clears 0x0c1a=0 while connected, then headphones disconnect (evt 0x05 reason=0x13)
     * -> kernel proactively restores Page Scan via internal 0x0c1a=0x02! */
    const uint8_t ev_conn[] = {
        BT_H4_EVENT, 0x03, 11, 0x00, 0x02, 0x00,
        0xb0, 0xf7, 0xc7, 0x18, 0x72, 0x40, 0x01, 0x00
    };
    assert(bt_pagescan_note_event(&ps, ev_conn, sizeof(ev_conn), BT_Q_DEFAULT, out, sizeof(out)) == 0);
    assert(ps.classic_paired && ps.classic_handle == 0x0002u);

    const uint8_t ev_lk[] = {
        BT_H4_EVENT, 0x18, 23,
        0xb0, 0xf7, 0xc7, 0x18, 0x72, 0x40,
        0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15, 0x04
    };
    assert(bt_pagescan_note_event(&ps, ev_lk, sizeof(ev_lk), BT_Q_DEFAULT, out, sizeof(out)) == 0);

    /* While connected (classic_handle != 0), 0x0c1a=0x00 stays 0x00 */
    uint8_t scan_off[] = { BT_H4_COMMAND, 0x1a, 0x0c, 1, 0x00 };
    assert(bt_pagescan_filter_cmd(&ps, scan_off, sizeof(scan_off), BT_Q_DEFAULT) == false);
    assert(scan_off[4] == 0x00 && ps.chip_scan_enable == 0x00);

    /* Disconnect evt 0x05 handle=0x0002 reason=0x13 -> emits internal 0x0c1a (0x02)! */
    const uint8_t ev_disc[] = { BT_H4_EVENT, 0x05, 4, 0x00, 0x02, 0x00, 0x13 };
    n = bt_pagescan_note_event(&ps, ev_disc, sizeof(ev_disc), BT_Q_DEFAULT, out, sizeof(out));
    assert(n == 5);
    assert(out[0] == BT_H4_COMMAND && out[1] == 0x1a && out[2] == 0x0c && out[3] == 1 && out[4] == 0x02);
    assert(ps.classic_handle == 0u && ps.injecting == true && ps.chip_scan_enable == 0x02);

    /* Internal Command Complete for 0x0c1a is swallowed; unrelated Command Complete is NOT */
    const uint8_t cc_other[7] = { BT_H4_EVENT, 0x0e, 0x04, 0x01, 0x0c, 0x20, 0x00 };
    assert(bt_pagescan_swallow_complete(&ps, cc_other, sizeof(cc_other)) == false);
    assert(ps.injecting == true);

    const uint8_t cc_scan[7] = { BT_H4_EVENT, 0x0e, 0x04, 0x01, 0x1a, 0x0c, 0x00 };
    assert(bt_pagescan_swallow_complete(&ps, cc_scan, sizeof(cc_scan)) == true);
    assert(ps.injecting == false);
    /* Second 0x0c1a Command Complete passes through to bluetoothd */
    assert(bt_pagescan_swallow_complete(&ps, cc_scan, sizeof(cc_scan)) == false);

    /* After AirDrop / Settings closes and host sends 0x0c1a=0x00 while paired & disconnected -> kept at 0x02! */
    uint8_t scan_off_after[] = { BT_H4_COMMAND, 0x1a, 0x0c, 1, 0x00 };
    assert(bt_pagescan_filter_cmd(&ps, scan_off_after, sizeof(scan_off_after), BT_Q_DEFAULT) == true);
    assert(scan_off_after[4] == 0x02);

    /* HCI_Reset preserves classic_paired across reconnect, clears injecting/scancore/handle */
    bt_pagescan_reset(&ps, true);
    assert(ps.classic_paired == true && ps.scancore_page == false && ps.classic_handle == 0u && !ps.injecting);

    /* Respects BT_Q_PAGESCAN quirk bit disabled */
    uint8_t raw_off[] = { BT_H4_COMMAND, 0x1a, 0x0c, 1, 0x00 };
    assert(bt_pagescan_translate(&ps, aci_ps_on, sizeof(aci_ps_on), BT_Q_DEFAULT & ~BT_Q_PAGESCAN, out, sizeof(out), &orig) == 0);
    assert(bt_pagescan_filter_cmd(&ps, raw_off, sizeof(raw_off), BT_Q_DEFAULT & ~BT_Q_PAGESCAN) == false);
    assert(raw_off[4] == 0x00);
}

int main(void)
{
    test_bt_pagescan();
    printf("bt_pagescan host tests PASS\n");
    return 0;
}
"""

CHRONO_C_TEST = r"""
#define CHRONO26_HOST_TEST 1
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef const void *CFStringRef;
typedef uint32_t CFStringEncoding;
#define kCFStringEncodingUTF8 0x08000100u
#define CFSTR(s) ((CFStringRef)(s))
static inline unsigned long CFGetTypeID(const void *p) { (void)p; return 1ul; }
static inline unsigned long CFStringGetTypeID(void) { return 1ul; }
static inline bool CFEqual(const void *a, const void *b) { return strcmp((const char *)a, (const char *)b) == 0; }
static inline void CFRelease(const void *p) { (void)p; }

#include "inject_chrono26.c"

int main(void)
{
    (void)rw_rewrite_heic_swift_string_core;
    /* Default: Weather widget is ALLOWED (unblocked) */
    g_quiet_maps_widget = false;
    g_quiet_weather_widget = false;
    assert(rw_maps_quiet("bt=2 maps_quiet=1") == true);
    assert(rw_maps_quiet("bt=2") == false);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.weather.widget", false, false) == NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.weather.WeatherWidget", false, false) == NULL);

    /* Watchdog widgets remain blocked */
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.stocks.widget", false, false) != NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.Passbook.PassbookWidgets", false, false) != NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.Health.Sleep.SleepWidgetExtension", false, false) != NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.Home.HomeWidget", false, false) != NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.GameCenterUI.GCWidgets", false, false) != NULL);

    /* Opt-in boot-arg weather_quiet=1 restores suppression */
    assert(rw_weather_quiet("bt=2 sensors=2") == false);
    assert(rw_weather_quiet("bt=2 weather_quiet=10") == false);
    assert(rw_weather_quiet("bt=2 xweather_quiet=1") == false);
    assert(rw_weather_quiet("bt=2 weather_quiet=1 sensors=2") == true);
    assert(rw_weather_quiet("weather_quiet=1") == true);

    g_quiet_weather_widget = true;
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.weather.widget", false, false) != NULL);
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.weather.WeatherWidget", false, false) != NULL);
    /* Global override still allows */
    assert(rw_chrono_match_blocked_widget_bundle_id_v57("com.apple.weather.widget", true, true) == NULL);

    printf("chrono26 weather widget host tests PASS\n");
    return 0;
}
"""


def run_c_tests() -> None:
    with tempfile.TemporaryDirectory(prefix="batch2-daily-") as td:
        bt_src = Path(td) / "bt_test.c"
        bt_bin = Path(td) / "bt_test"
        bt_src.write_text(BT_C_TEST, encoding="utf-8")
        subprocess.run(
            [CC, "-Wall", "-Wextra", "-Werror", "-O2",
             f"-I{KERNEL / 'drivers' / 'board'}",
             str(bt_src), "-o", str(bt_bin)],
            check=True,
        )
        subprocess.run([str(bt_bin)], check=True)

        ch_src = Path(td) / "chrono_test.c"
        ch_bin = Path(td) / "chrono_test"
        ch_src.write_text(CHRONO_C_TEST, encoding="utf-8")
        subprocess.run(
            [CC, "-Wall", "-Wextra", "-Werror", "-O2",
             f"-I{ROOT / 'tools'}",
             str(ch_src), "-o", str(ch_bin)],
            check=True,
        )
        subprocess.run([str(ch_bin)], check=True)


def main() -> int:
    check_static_contracts()
    run_c_tests()
    print(f"test-batch2-daily.py PASS (CC={CC})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
