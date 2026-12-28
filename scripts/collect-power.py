#!/usr/bin/env python3
"""Read only UEFI loader logs. Never start, stop, reboot, push or change boot args."""
import argparse
from pathlib import Path
import re
import subprocess
import time

PHASES = (
    ("cold", 120, "静置，末 30 秒阅读、滑动、松手"),
    ("rise", 180, "开始固定渲染负载，保持亮度和网络条件"),
    ("steady", 300, "继续同一重载，不额外加热"),
    ("cool", 180, "退出负载并静置"),
)
FAIL = re.compile(r"panic\(cpu|HWSCHED fault|GPU fault -|NO_RANGE:|not ACKed; locking|queue corrupt|SMMU fault|wide pair blocked:|park blocked:|cache_dump: FAIL|cache_seed FAILED|o2 trial restore60=0", re.I)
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
    last, previous_elapsed = -1, -1
    for phase, seconds, instruction in PHASES:
        print(phase, seconds, instruction, flush=True)
        until = time.monotonic() + seconds
        while True:
            data = read("log")
            elapsed = int(time.monotonic() - start)
            (out / f"{elapsed:04d}-{phase}.log").write_bytes(data)
            log = data.decode(errors="replace")
            if FAIL.search(log):
                raise SystemExit("发现故障标记，请立即停止负载并检查本地日志")
            rows = DIAG.findall(log)
            if not rows or rows[-1][1] == "na":
                raise SystemExit("PENDING_DEVICE_TEST 缺少有效 diag 温度样本")
            # The last sample alone can hide an intervening critical excursion.
            for _, value, held, levels, _, _ in rows:
                try:
                    safe = 0 < float(value) < 95 and int(held) <= int(levels)
                except ValueError:
                    safe = False
                if not safe:
                    raise SystemExit("温度异常、达到 95°C 或热档越界，请立即停止负载并回退")
            if any(float(v) >= 95 for v in re.findall(r"thermal: (?:hottest sensor )?([0-9]+[.][0-9]+) C", log)) or any(
                    int(v) >= 950 for v in re.findall(r"tl: h at [0-9]+ hottest ([0-9]+) sensor", log)):
                raise SystemExit("捕获到 TSENS 峰值达到 95°C，请立即停止负载并回退")
            t, temp, step, most, gpu, swap = rows[-1]
            if int(t) < last:
                raise SystemExit("时间回退，样本不可比较")
            print(f"{elapsed}s diag={t}s temp={temp} step={step}/{most} gpu={gpu} swap={swap}", flush=True)
            if args.once:
                return
            remaining = until - time.monotonic()
            if remaining <= 0:
                break
            if int(t) == last and remaining > 10 and elapsed - previous_elapsed >= 10:
                raise SystemExit("PENDING_DEVICE_TEST 日志没有更新")
            last, previous_elapsed = int(t), elapsed
            time.sleep(min(30, remaining))



if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", help="new local directory")
    parser.add_argument("--serial", default="UEFI000001")
    parser.add_argument("--once", action="store_true")
    capture(parser.parse_args())
