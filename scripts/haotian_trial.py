"""Copy beside d6a0660 run.py. Default: offline build only. --boot: temporary RAM session."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import sys
import tempfile
import time
import zipfile

REV = "d6a066007fcbaf241355f3890762ee7221f5f087"
SUMS = "152e4e8bc8ba097fb1d7fc6636ff8f5af93caef405ffa5c76700fcda901bbbc2"
# The last haotian SCMI log reported key 11 at 3,513,600 kHz. Ask the
# firmware for the next lower entry without guessing that entry's MHz.
CAP = "scmi_prime_mhz=3513"
VM = CAP + " vm_usercopy=1"
MODES = {"cool": CAP, "vm": VM, "clean": VM + " dpu_clean=1",
         "step": VM + " fb_match=1 fb_step=1",
         "gps": VM + " gnss_live=1"}
ROOT = Path(__file__).resolve().parent
CRASH = re.compile(r"hakios: crash (gpsd|locationd|SpringBoard|backboardd)\[\d+\] signal (\d+)")
DIAG = re.compile(r"diag: t=(\d+)s temp=(\S+) C step=(\d+)/(\d+) gpu=(\d+) swap=(\d+)")
LEVEL = re.compile(r"scmi-perf: domain 1 levels: [^\r\n]*?target key (\d+) \((\d+) kHz\)")
LIMIT = 850  # Early host stop at trip + (trip - clear), not a new device thermal trip.


class Stop(Exception):
    pass


def require(ok, code):
    if not ok:
        raise Stop(code)


def inspect(log, fail):
    require(not fail.search(log), "driver-fault")
    rows = DIAG.findall(log)
    require(rows, "missing-diag")
    try:
        for _, value, step, maximum, _, _ in rows:
            require(0 < float(value) < LIMIT/10 and 0 <= int(step) <= int(maximum), "temperature-or-step")
    except ValueError:
        raise Stop("invalid-diag") from None
    temps = re.findall(r"tl: h at \d+ hottest (-?\d+) sensor", log)
    require(temps and all(0 < int(t) < LIMIT for t in temps), "missing-or-hot-TSENS")
    for t in re.findall(r"thermal: (?:hottest sensor )?(-?\d+\.\d+) C", log):
        require(0 < float(t) < LIMIT/10, "thermal-peak")
    crash = CRASH.search(log)
    if crash:
        raise Stop(crash[1] + "-signal-" + crash[2])
    levels = LEVEL.findall(log)
    require(len(levels) == 1, "missing-Prime-table")
    key, khz = map(int, levels[0])
    require(key == 10 and 1017600 < khz <= 3513000, "unexpected-Prime-target")
    domains = re.findall(r"scmi1=(\d+)/(\d+)\(cap=(\d+),busy=\d+%\)", log)
    require(domains and all(int(m) == key and int(r) <= key and int(c) <= key
                            for r, m, c in domains), "Prime-cap-unconfirmed")
    latest = max(rows, key=lambda r: int(r[0]))
    return int(latest[0]), float(latest[1]), khz


def verify():
    require(hashlib.sha256((ROOT/"SHA256SUMS").read_bytes()).hexdigest() == SUMS, "wrong-kit")
    for row in (ROOT/"SHA256SUMS").read_text(encoding="utf8").splitlines():
        digest, name = row.split("  ", 1)
        require(hashlib.sha256((ROOT/name).read_bytes()).hexdigest() == digest, "kit-integrity")
    kit = runpy.run_path(str(ROOT/"run.py"))
    require(kit["verify"]() == REV, "wrong-revision")
    kit["PROFILES"].update(MODES)
    return kit


def capture(kit, work, mode, meta):
    fail = runpy.run_path(str(ROOT/"scripts"/"collect-power.py"))["FAIL"]
    raw = work/"raw"
    raw.mkdir()
    start = time.monotonic()
    prev = None
    for i in range(40):
        if i:
            time.sleep(5)
            data = kit["shell"]("log").encode()
        else:
            data = (work/"startup.log").read_bytes()
        now = time.monotonic()
        elapsed = int(now-start)
        if i:
            (raw/f"{elapsed:04d}-idle.log").write_bytes(data)
        stamp, temp, khz = inspect(data.decode(errors="replace"), fail)
        if prev:
            require(now-prev[0] <= 12 and 0 < stamp-prev[1] <= 12, "stale-or-gap")
        prev = (now, stamp)
        meta.update(last_diag_s=stamp, prime_target_kHz=khz, elapsed_s=elapsed)
        print(f"{elapsed}s  diag={stamp}s  TSENS={temp} C  Prime target={khz} kHz", flush=True)
        if elapsed >= 150:
            return
        if i == 0:
            print("只做短时轻载。保持语言不变，不压测。发热或显示异常立即终止。", flush=True)
        if elapsed >= 120 and not meta.get("prompted"):
            meta["prompted"] = True
            print("最后约 30 秒，" + ("仅在自愿授权后打开地图。" if mode == "gps" else
                  "轻滑两页桌面、下拉收起一次控制中心。" if mode in ("clean","step") else "继续静置。"), flush=True)
    raise Stop("incomplete")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", choices=MODES, nargs="?", default="vm")
    parser.add_argument("--boot", action="store_true")
    args = parser.parse_args()
    mode = args.profile
    kit = verify()
    with tempfile.TemporaryDirectory(prefix="trial-", dir=ROOT) as directory:
        built = kit["build"](Path(directory), mode)
        line = built[1]
        require(line.endswith(" "+MODES[mode]), "profile-mismatch")
        keys = [s.partition("=")[0] for s in line.split()]
        require(len(keys) == len(set(keys)), "duplicate-argument")
        require(not set(keys).intersection(("th_guard","th_ladder","dpu_sync","fb_hz","dpu_hz",
                                           "gnss_probe","xuanyuan_schedd","xuanyuan-schedd")), "unsafe-combination")
        if not args.boot:
            print("Offline build verified. No USB actions.")
            return
        work = ROOT/time.strftime("private-%Y%m%d-%H%M%S-trial-"+mode)
        work.mkdir()
        meta = dict(flags=MODES[mode], early_stop_C=85, outcome="interrupted")
        try:
            print("RAM only. Stay idle. The monitor cannot stop the phone.", flush=True)
            kit["load"](*built, work)
            capture(kit, work, mode, meta)
            meta["outcome"] = "short-capture-complete"
        except Stop as exc:
            meta["outcome"] = str(exc)
            print("STOP", exc, "立即停止操作并冷却。监测程序不会关机。", flush=True)
            raise
        finally:
            print("结束本轮操作。退出采集不会关机或卸载镜像。", flush=True)
            kit["report"](work, "trial-"+mode, REV, meta["outcome"])
            with zipfile.ZipFile(work.with_suffix(".share.zip"), "a") as z:
                z.writestr("trial.json", json.dumps(meta))


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    try:
        main()
    except Stop as exc:
        sys.exit("STOP " + str(exc))
