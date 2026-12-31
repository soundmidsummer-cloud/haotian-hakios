#!/usr/bin/env python3
"""Read only UEFI loader logs. Never start, stop, reboot, push or change boot args."""
import argparse
from pathlib import Path
import re
import runpy
import subprocess
import time

PHASES = (
    ("cold", 120, "静置，末 30 秒阅读、滑动、松手"),
    ("rise", 180, "开始固定渲染负载，保持亮度和网络条件"),
    ("steady", 300, "继续同一重载，不额外加热"),
    ("cool", 180, "退出负载并静置"),
)
FAIL = re.compile(r"panic\(cpu|HWSCHED fault|GPU fault -|NO_RANGE:|not ACKed; locking|queue corrupt|SMMU fault|"
                  r"wide pair blocked:|park blocked:|cache_dump: FAIL|cache_seed FAILED|o2 trial restore60=0|"
                  r"o2 TX fault|o2 pause failed|o2 manual window timeout|o2 manual interval rejected|"
                  r"o2 thermal stop|o2 clock lost|o2 fallback published 60 Hz blocked=1|latch timeout swap=|"
                  r"o2 trial skipped:|o2 track frames=\d+ us=\d+ ok=0", re.I)
DIAG = re.compile(r"diag: t=(\d+)s temp=(\S+) C step=(\d+)/(\d+) gpu=(\d+) swap=(\d+)")


def capture(args):
    def read(command):
        return subprocess.run(["adb", "-s", args.serial, "shell", command],
                              capture_output=True, check=True, timeout=20).stdout

    info = read("info")
    out = Path(args.out)
    out.mkdir(mode=0o700, parents=True, exist_ok=False)
    (out / "info.txt").write_bytes(info)
    start = time.monotonic()
    trace = getattr(args, "trace_hz", None)
    compare = getattr(args, "compare", False)
    if (trace and compare) or (args.once and (trace or compare)):
        raise SystemExit("choose one capture mode")
    last_t = last_swap = None
    previous = advanced = start

    def sample(phase, interval):
        nonlocal last_t, last_swap, previous, advanced
        data = read("log")
        now = time.monotonic()
        elapsed = int(now - start)
        (out / f"{elapsed:04d}-{phase}.log").write_bytes(data)
        log = data.decode(errors="replace")
        if FAIL.search(log):
            raise SystemExit("发现故障标记，请立即停止负载并检查本地日志")
        rows = DIAG.findall(log)
        if not rows:
            raise SystemExit("PENDING_DEVICE_TEST 缺少有效 diag 温度样本")
        for _, value, held, levels, _, _ in rows:
            try:
                safe = 0 < float(value) < 95 and int(held) <= int(levels)
            except ValueError:
                safe = False
            if not safe:
                raise SystemExit("温度异常、达到 95°C 或热档越界，请立即停止负载并回退")
        if any(not 0 < float(v) < 95 for v in re.findall(r"thermal: (?:hottest sensor )?(-?[0-9]+[.][0-9]+) C", log)) or any(
                not 0 < int(v) < 950 for v in re.findall(r"tl: h at [0-9]+ hottest (-?[0-9]+) sensor", log)):
            raise SystemExit("TSENS 读数异常或达到 95°C，请立即停止负载并回退")
        t, temp, step, most, gpu, swap = rows[-1]
        t, swap = int(t), int(swap)
        print(f"{elapsed}s diag={t}s temp={temp} step={step}/{most} gpu={gpu} swap={swap}", flush=True)
        if now - previous > interval + 10 or (last_t is not None and t - last_t > interval + 10):
            raise SystemExit("PENDING_DEVICE_TEST 采样中断，不能按原阶段比较")
        if last_t is not None and (t < last_t or swap < last_swap):
            raise SystemExit("时间或交换计数回退，样本不可比较")
        if t != last_t:
            advanced = now
        elif now - advanced >= 10:
            raise SystemExit("PENDING_DEVICE_TEST 日志没有更新")
        delta = swap - last_swap if last_swap is not None else 0
        last_t, last_swap, previous = t, swap, now
        if (trace or compare) and "o2 fallback published" in log:
            raise SystemExit("PENDING_DEVICE_TEST 显示已回退")
        return log, delta

    if trace or compare:
        # A few boot-logo swaps can precede the first animation by over 50 s.
        # Keep checking temperature while waiting. Require a fresh burst.
        print("等待画面更新，请进入桌面并连续滑动。最长等待 240 秒。", flush=True)
        expected = trace or 120
        ready = False
        while True:
            log, delta = sample("ready", 5)
            ready |= (f"latch pacing enabled at {expected} Hz" in log and
                      f"fb_match published {expected} Hz" in log and
                      ("o2 scan confirmed 120 Hz" if expected == 120 else "o2 present-only verified 60 Hz") in log)
            if previous - start >= 240:
                raise SystemExit("PENDING_DEVICE_TEST 未见目标刷新率和有效交换，请退出检查")
            if ready and delta >= 10:
                break
            time.sleep(5)

    if trace:
        review = runpy.run_path(str(Path(__file__).with_name("review-boot.py")))["present_trace"]
        print("逐帧采集已开始，请连续滑动、下拉控制中心和切换桌面。", flush=True)
        began, best = previous, 0
        while True:
            time.sleep(5)
            log, _ = sample("trace", 5)
            result = review(log) or {}
            # Do not sum overlapping snapshots or count unpaired entries.
            best = max(best, (result.get("ready_to_submit_us") or {}).get("samples", 0))
            print(f"单份快照内有效配对最多 {best} / 1000", flush=True)
            if best >= 1000 and previous - began >= 45:
                return
            if previous - began >= 120:
                raise SystemExit("PENDING_DEVICE_TEST 编号配对不足 1000，保留日志")
    phases = PHASES
    if compare:
        phases = (("settle", 15, "固定亮度，保持桌面静止"),
                  ("motion", 70, "同一编号源或同一组连续滑动，保持相同速度"),
                  ("rest", 65, "停止触摸，保持桌面静止"))
    interval = 10 if compare else 30
    for phase, seconds, instruction in phases:
        print(phase, seconds, instruction, flush=True)
        until = time.monotonic() + seconds
        while True:
            sample(phase, interval)
            remaining = until - time.monotonic()
            if args.once or remaining <= 0:
                break
            time.sleep(min(interval, remaining))
        if args.once:
            return


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", help="new local directory")
    parser.add_argument("--serial", default="UEFI000001")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--once", action="store_true")
    mode.add_argument("--trace-hz", type=int, choices=(60, 120), help="wait for swaps before tracing 1000 paired frames")
    mode.add_argument("--compare", action="store_true", help="same 150 s motion comparison on 120 Hz control and ladder")
    capture(parser.parse_args())
