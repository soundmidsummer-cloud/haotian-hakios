#!/usr/bin/env python3
"""Summarise a single RAM boot log without emitting identifiers or network addresses."""
import argparse
import hashlib
import json
from pathlib import Path
import re


def review(data):
    log = data.decode(errors="replace")
    def numbers(pattern, cast=int):
        return [cast(v) for v in re.findall(pattern, log)]

    def extent(seq):
        return [min(seq), max(seq)] if seq else None

    def peak(seq):
        return max(seq, default=None)

    commands = re.findall(r"(?:^cmdline: |boot-args = )([^\r\n]+)", log, re.M)
    command = commands[-1].split() if commands else []
    scan = numbers(r"panel scan: a refresh every (\d+) us")
    fps = re.findall(r"fps: (\d+\.\d+): \d+ frames, (\d+\.\d+) a second while moving"
                     r" .*?longest (\d+) ms, (\d+) over 20 ms, (\d+) over 34", log)
    readings = re.findall(r"batt8750: BQ27Z561@0x55: SOC=\d+% V=\d+mV I=(-?\d+)mA T=(-?\d+\.\d+)C", log)
    hottest = numbers(r"thermal: hottest sensor (-?\d+\.\d+) C", float)
    hottest += [v/10 for v in numbers(r"tl: h at \d+ hottest (-?\d+) sensor")]
    hottest += numbers(r"diag: t=\d+s temp=(-?\d+\.\d+) C", float)
    stats = {}
    for task, hits, stores in re.findall(r"ir3 cache\[(SpringBoard|backboardd) \d+\]: (\d+) hits, (\d+) stores", log):
        stats[task] = {"hits": int(hits), "stores": int(stores)}
    return {
        "log_sha256": hashlib.sha256(data).hexdigest(),
        "modem_requested": "modem_sm8750=1" in command if command else None,
        "wds_start_seen": "wds: THE DATA SESSION IS STARTED" in log,
        "memory_reported_MB": numbers(r"memory (\d+) MB, page size \d+, \d+ cpu"),
        "loader_window_MB": numbers(r"set aside\s+(\d+) MB of RAM"),
        "panel_period_us": scan,
        "panel_estimate_hz": [round(1e6/t, 2) for t in scan if t],
        "fb_match_hz": numbers(r"fb_match published (\d+) Hz"),
        "moving_windows": len(fps),
        "moving_fps_range": extent([float(x[1]) for x in fps]),
        "longest_moving_ms": peak([int(x[2]) for x in fps]),
        "over_34_ms": sum(int(x[4]) for x in fps) if fps else None,
        "slowest_windows_s_fps_ms": [[float(t), float(f), int(m)] for t, f, m, _, _ in
                                    sorted(fps, key=lambda x: float(x[1]))[:8]],
        "dpu_slow_waits_max": peak(numbers(r"hw-scaled, (\d+) slow waits")),
        "stale_shown_max": peak(numbers(r"surface, (\d+) of them shown without it")),
        "timer_traps_per_s_max": peak(numbers(r"timer reads trapped: (\d+)/s")),
        "tsens_peak_C": peak(hottest),
        "gauge_C_range": extent([float(t) for _, t in readings]),
        "gauge_mA_range": extent([int(i) for i, _ in readings]),
        "last_ir3_counters": stats,
        "dpu_blocked_seen": bool(re.search(r"(?:wide pair|park) blocked:", log)),
        "critical_seen": any(t >= 95 for t in hottest),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    print(json.dumps(review(args.log.read_bytes()), indent=2))
