"""Read Android GNSS KPI counter deltas only. No settings or provider changes."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time

LABELS = {
    "reports": "Number of location reports",
    "accuracy": "Number of position accuracy reports",
    "sv": "Total number of sv status messages processed",
    "used": "Total number of sv status messages processed, where sv is used in fix",
}
EXTRA = {"cn0": "Number of CN0 reports", "ttff": "Number of TTFF reports"}
# Filter on the device. Never transfer last locations, package lists or event logs.
KPI = ("dumpsys location | grep -E '^[[:space:]]*(m(Started|BatchingStarted)=(true|false)"
       "([[:space:]]+\\(changed [0-9+dhms.]+ ago\\))?|GNSS_KPI_(START|END)|KPI logging start time: [0-9+dhms.]+|("
       + "|".join([*LABELS.values(), *EXTRA.values()]) + "): [0-9]+)[[:space:]]*$'")


def parse(text):
    lines = [line.strip() for line in text.splitlines()]
    if lines.count("GNSS_KPI_START") != 1 or lines.count("GNSS_KPI_END") != 1:
        return None
    lines = lines[lines.index("GNSS_KPI_START")+1:lines.index("GNSS_KPI_END")]
    def field(label, pattern):
        matches = [m[1] for line in lines if (m := re.fullmatch(re.escape(label)+r": ("+pattern+")", line))]
        return matches[0] if len(matches) == 1 else None
    epoch = field("KPI logging start time", r"[0-9+dhms.]{1,60}")
    values = {k: field(v, r"[0-9]{1,10}") for k, v in LABELS.items()}
    if not epoch or None in values.values():
        return None
    for key, label in EXTRA.items():
        value = field(label, r"[0-9]{1,10}")
        if value is not None:
            values[key] = value
    return epoch, {k: int(v) for k, v in values.items()}


def running(text):
    # AOSP prints both flags just above GNSS_KPI_START. Ambiguous vendor
    # output never counts as proof of an inactive receiver.
    def flag(name):
        matches = re.findall(r"^\s*" + name + r"=(true|false)(?=\s|$)", text, re.M)
        return matches[0] if len(matches) == 1 else None
    normal, batch = flag("mStarted"), flag("mBatchingStarted")
    if normal == "true":
        return "started"
    if batch == "true":
        return "batching"
    if normal == batch == "false":
        return "inactive"
    return "unknown"


def compare(first, last):
    if not first or not last:
        return dict(outcome="kpi-unavailable")
    diff = {key: last[1][key]-first[1][key] for key in LABELS}
    for key in EXTRA:
        if key in first[1] and key in last[1]:
            diff[key] = last[1][key]-first[1][key]
    if first[0] != last[0] or min(diff.values()) < 0:
        return dict(outcome="counters-reset")
    if diff["used"] > diff["sv"] or diff["accuracy"] > diff["reports"]:
        return dict(outcome="inconsistent-counters")
    both = diff["accuracy"] > 0 and diff["used"] > 0
    if both:
        outcome = "android-gnss-evidence"
    elif diff["sv"] and not diff["used"] and not diff["reports"]:
        outcome = "sv-without-location-report"
    elif not any(diff.values()):
        outcome = "no-counter-change"
    else:
        outcome = "insufficient-evidence"
    return dict(outcome=outcome, delta=diff)


def adb(*args):
    result = subprocess.run(["adb", *args], capture_output=True, timeout=20)
    if result.returncode:
        raise OSError("adb")
    return result.stdout.decode("utf8", "replace").strip()


def collect():
    devices = adb("devices").splitlines()
    if len(devices) != 2 or not devices[1].endswith("\tdevice"):
        raise SystemExit("请只连接一台已授权 USB 调试的 Android 手机。")
    def shell(command):
        return adb("-s", devices[1].split()[0], "shell", command)
    if shell("getprop ro.product.device") != "haotian":
        raise SystemExit("需要原厂 Android haotian。")
    def enabled():
        return shell("cmd location is-location-enabled")
    state = enabled()
    if state != "true":
        return dict(outcome="location-disabled" if state == "false" else "setting-unavailable")
    print("请保持 GNSS 应用在前台持续请求精确定位。每 10 秒检查一次，最多 18 个间隔。", flush=True)
    states = []
    previous = None
    for i in range(19):
        if i:
            time.sleep(10)
            if enabled() != "true":
                return dict(outcome="setting-changed", samples=states)
        raw = shell(KPI)
        current = parse(raw)
        states.append(running(raw))
        if not current:
            return dict(outcome="kpi-unavailable", samples=states)
        if previous is None:
            first = current
        elif "delta" not in (step := compare(previous, current)):
            return dict(**step, samples=states)
        previous = current
        result = compare(first, current)
        print(f"{i+1}/19 GNSS={states[-1]}", result.get("delta"), flush=True)
        if result["outcome"] == "android-gnss-evidence":
            break
        if i >= 3 and set(states) == {"inactive"} and result["outcome"] == "no-counter-change":
            print("未观察到定位引擎启动。请确认应用已开始实时定位。")
            result["outcome"] = "no-active-provider-observed"
            break
    return dict(**result, samples=states)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--adb", action="store_true", help="monitor Android GNSS counters and provider state")
    if not cli.parse_args().adb:
        cli.print_help()
        return
    try:
        report = collect()
    except (OSError, subprocess.TimeoutExpired):
        raise SystemExit("ADB 不可用或读取超时，未保存原始输出。") from None
    report.update(schema=2, source="android-control", hakios_gps="PENDING_DEVICE_TEST")
    path = Path(__file__).resolve().with_name(time.strftime("gps-android-%Y%m%d-%H%M%S.share.json"))
    with path.open("x", encoding="utf8") as stream:
        json.dump(report, stream, indent=2)
    print(report, path.name)


if __name__ == "__main__":
    main()
