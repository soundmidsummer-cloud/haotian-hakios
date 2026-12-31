#!/usr/bin/env python3
"""Summarise a single RAM boot log without emitting identifiers or network addresses."""
import argparse
import hashlib
import json
from pathlib import Path
import re
from collections import Counter


O2_STOP = re.compile(r"o2 (?:TX fault|pause failed|manual window timeout|manual interval rejected|clock lost|trial restore60=0|"
                     r"fallback published 60 Hz blocked=1)|latch timeout swap=")


def cadence(log):
    """Count closed driver buckets in one boot. Neither pixels nor panel idle rates are observed."""
    if "o2 cadence " not in log:
        return None
    pattern = (r"o2 cadence sec=(\d{1,10}) hz=(\d{1,3}) taken=(\d{1,10}) estimated=(\d{1,10}) "
               r"dropped=(\d{1,10}) queue=(\d{1,10}) waits=(\d{1,10}) stale=(\d{1,10}) max_us=(\d{1,20})(?=\s|$)")
    rows = [list(map(int, m)) for m in re.findall(pattern, log)]
    bad_order = any(b[0] <= a[0] for a, b in zip(rows, rows[1:]))
    malformed = log.count("o2 cadence ") - len(rows)
    gaps = sum(max(0, b[0]-a[0]-1) for a, b in zip(rows, rows[1:]))
    stop = bool(O2_STOP.search(log) or re.search(
        r"o2 (?:thermal stop|trial skipped:|fallback published|trial restore60=|track frames=\d+ us=\d+ ok=0)|"
        r"panic\(cpu|HWSCHED fault|GPU fault -|SMMU fault|frameinfo mask=\d+ sent=\d+ unsent=[1-9]", log, re.I))
    markers = (log.count("o2 scan confirmed 120 Hz") == 1 and
               re.findall(r"fb_match published (\d+) Hz", log) == ["120"] and
               re.findall(r"latch pacing enabled at (\d+) Hz", log) == ["120"] and
               bool(re.search(r"frameinfo mask=7 sent=[1-9]\d* unsent=0\b", log)))
    last, run, longest, start = None, 0, 0, None
    for sec, hz, taken, estimated, dropped, queue, waits, stale, gap in rows:
        if sec != last:
            run = 0
        clean = hz == 120 and 118 <= taken <= 126 and not (estimated or dropped or queue or stale) and 0 < gap <= 12500
        run = run + 1 if clean else 0
        if run > longest:
            longest, start = run, sec + 1 - run
        last = sec + 1
    return {
        "closed_seconds": len(rows), "missing_seconds": gaps, "malformed": malformed,
        "bad_order": bad_order, "stop_seen": stop, "markers_120": markers,
        "max_gap_us": max((row[-1] for row in rows), default=None),
        "peak_taken": max((row[2] for row in rows), default=None),
        "layer_waits": sum(row[6] for row in rows), "stale_layers": sum(row[7] for row in rows),
        "queue_timeouts": sum(row[5] for row in rows),
        "longest_clean_120_seconds": longest, "first_best_sec": start,
        "latch_window_candidate": bool(markers and longest >= 60 and not (stop or bad_order or malformed)),
        "distinct_content": "PENDING_DEVICE_TEST", "ltpo": "PENDING_DEVICE_TEST",
    }


def present_trace(log):
    """Only compare absolute timestamps. Requested time uses a different clock."""
    def distribution(values):
        if not values:
            return None
        values.sort()
        return {"samples": len(values), **{
            f"p{p}": values[(len(values)*p + 99)//100 - 1] for p in (50, 95, 99)}}

    entered = Counter(re.findall(r"tl: s (\d+) at \d+", log))
    terminals = re.findall(r"tl: swap (\d+) requested \d+ released (\d+) status (taken|dropped|timeout)", log)
    if not entered and not terminals and "tl: fi " not in log:
        return None
    finished = Counter(swap for swap, _, _ in terminals)
    results = Counter(state for _, _, state in terminals)
    previous, mismatches = None, 0
    for swap, released, state in terminals:
        if state == "taken":
            mismatches += previous is not None and released != previous
            previous = swap
        elif released != "0":
            mismatches += 1
    valid = {swap for swap, _, state in terminals if state == "taken" and finished[swap] == 1}
    rows = re.findall(r"tl: fi (\d+) ready (\d+) submit (\d+) taken (\d+) slot (\d+) edge (\d+) te ([01])", log)
    seen = Counter(row[0] for row in rows)
    compose, latch, observed, invalid = [], [], [], 0
    intervals, prior = [], None
    for swap, *fields in rows:
        if swap not in valid or seen[swap] != 1 or entered[swap] != 1:
            prior = None
            continue
        ready, submit, taken, slot, edge, te = map(int, fields)
        if not (0 < ready <= submit <= taken and slot <= 2) or (te and taken != edge):
            invalid += 1
            prior = None
            continue
        # Use adjacent IDs only. Missing/timed-out frames and polling cannot
        # establish a TE-to-TE interval. Counts below expose incomplete traces.
        if te and prior and int(swap) == prior[0] + 1:
            if taken <= prior[1]:
                invalid += 1
                prior = None
                continue
            intervals.append(taken - prior[1])
        prior = (int(swap), taken) if te else None
        compose.append(submit - ready)
        # Poll completion includes scheduler latency. Keep it out of TE statistics.
        (latch if te else observed).append(taken - submit)
    return {
        "received": sum(entered.values()), "terminal": dict(results),
        "missing_terminal": sum((entered - finished).values()),
        "missing_entry": sum((finished - entered).values()),
        "duplicate_terminal": sum(n-1 for n in finished.values()),
        "release_mismatch": mismatches, "invalid_timing": invalid,
        "missing_or_duplicate_timing": sum(seen[swap] != 1 for swap in valid),
        "adjacent_te_us": distribution(intervals),
        "ready_to_submit_us": distribution(compose), "submit_to_te_us": distribution(latch),
        "submit_to_observation_us": distribution(observed),
    }


def thermal_history(logs):
    """Merge only overlapping TSENS observations, never other per-boot counters."""
    samples = {}
    periods = set()
    peaks = []
    overlaps = []
    for i, log in enumerate(logs):
        periods.update(map(int, re.findall(r"\bth_period_ms=(\d+)\b", log)))
        rows = re.findall(r"tl: h at (\d+) hottest (-?\d+) sensor (\d+)\b", log)
        part = {}
        for t, temp, index in rows:
            stamp, value, channel = int(t), int(temp), int(index)
            pair = value, channel
            if part.setdefault(stamp, pair) != pair or samples.get(stamp, pair) != pair:
                raise ValueError("conflicting TSENS observations at the same timestamp")
        if i:
            overlap = len(part.keys() & samples.keys())
            if overlap < 3:
                raise ValueError("need at least three matching TSENS samples from the same boot")
            overlaps.append(overlap)
        samples.update(part)
        # A torn timeline line can still carry a valid peak but no sensor index.
        peaks.extend(int(t)/10 for t in re.findall(r"tl: h at \d+ hottest (-?\d+) sensor\b", log))
        peaks.extend(float(t) for t in re.findall(r"thermal: (?:hottest sensor )?(-?\d+\.\d+) C", log))
        peaks.extend(float(t) for t in re.findall(r"diag: t=\d+s temp=(-?\d+\.\d+) C", log))
        peaks.extend(int(t)/10 for t in re.findall(
            r"o2 (?:thermal stop|trial skipped: thermal mode=\d+) hottest=(\d+)", log))
    if len(periods) > 1:
        raise ValueError("inconsistent thermal sampling periods")
    period = next(iter(periods), None)
    times = sorted(samples)
    delta = [b-a for a, b in zip(times, times[1:])]
    gaps = None
    if period and 100 <= period <= 10000 and delta:
        gaps = [[a, b] for a, b in zip(times, times[1:]) if b-a >= 2000*period]
    peak = max(peaks, default=None)
    return {
        "tsens_peak_C": peak, "critical_seen": peak is not None and peak >= 95,
        "tsens_timeline": {
            "samples": len(times), "overlap_samples": overlaps,
            "invalid_samples": sum(not (t > 0 and 0 < v <= 1500 and s < 64)
                                   for t, (v, s) in samples.items()),
            "period_ms": period, "max_gap_us": max(delta, default=None),
            "gaps_us": gaps,
            "critical_samples": [[t, *samples[t]] for t in times if samples[t][0] >= 950],
        },
    }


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
    # The kernel computes late1/late2 from refreshHz(). At 120 Hz they
    # are 12/17 ms. Keep different histograms separate, use moving frames.
    fps = re.findall(r"fps: (\d+\.\d+): \d+ frames, (\d+\.\d+) a second while moving"
                     r" \((\d+) in (\d+) ms\), longest (\d+) ms, (\d+) over (\d+) ms, (\d+) over (\d+)", log)
    hist = {}
    for _, _, count, _, _, late, limit, very_late, high in fps:
        for key, value in ((limit, late), (high, very_late)):
            entry = hist.setdefault(key, {"late": 0, "moving": 0})
            entry["late"] += int(value)
            entry["moving"] += int(count)
    for entry in hist.values():
        frames = entry["moving"]
        entry["per_1000"] = round(1000 * entry["late"] / frames, 2) if frames else None
    readings = re.findall(r"batt8750: BQ27Z561@0x55: SOC=\d+% V=\d+mV I=(-?\d+)mA T=(-?\d+\.\d+)C", log)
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
        "late_by_threshold_ms": hist,
        "o2_windows": [[int(x) for x in row] for row in
                       re.findall(r"o2 window target=(\d+) frames=(\d+) us=(\d+)", log)],
        "o2_te_periods": [[int(hz), int(periods)] for hz, periods in
                          re.findall(r"o2 TE target=(\d+) consecutive=(\d+)", log)],
        "o2_confirmed": "o2 scan confirmed 120 Hz" in log,
        "o2_present_only_verified": "o2 present-only verified 60 Hz" in log,
        "o2_phase_ns": [[int(hz), int(ns)] for hz, ns in
                        re.findall(r"o2 phase hz=(\d+)(?: te_div=\d+)? ticks=\d+ ns=(\d+)", log)],
        "o2_thermal_stop": "o2 thermal stop" in log,
        "o2_tracking_failures": len(re.findall(r"o2 track frames=\d+ us=\d+ ok=0", log)),
        "present_trace": present_trace(log),
        "latch_enabled_hz": numbers(r"latch pacing enabled at (\d+) Hz"),
        "o2_skipped": "o2 trial skipped:" in log,
        "o2_tracking_windows": len(numbers(r"o2 track frames=\d+ us=\d+ ok=(1)")),
        "o2_fallback": "o2 fallback published" in log,
        "o2_blocked": bool(O2_STOP.search(log)),
        "o2_cadence": cadence(log),
        "latch_counts": [[int(n) for n in row] for row in
                         re.findall(r"latch taken=(\d+) dropped=(\d+) estimated=(\d+)", log)],
        "frameinfo_counts": [[int(n) for n in row] for row in
                             re.findall(r"frameinfo mask=(\d+) sent=(\d+) unsent=(\d+)", log)],
        "o2_restore60": numbers(r"o2 trial restore60=(\d)"),
        "cache_seed_files": numbers(r"cache_seed OK files=(\d+)"),
        "cache_seed_failed": "cache_seed FAILED" in log,
        "locationd_aborts": len(re.findall(r"hakios: crash locationd\[\d+\] signal 6\b", log)),
        "gpsd_aborts": len(re.findall(r"hakios: crash gpsd\[\d+\] signal 6\b", log)),
        "gnss_probe_counts": [[int(a), int(b)] for a, b in
                              re.findall(r"loc: probe end reports=(\d+) fixes=(\d+)", log)],
        "gpsd_started": "hkgnss: device 1" in log,
        "gpsd_submitted_gps_counts": numbers(r"hkgnss: pvtm-submit-gps (\d+)"),
        "moving_windows": len(fps),
        "moving_fps_range": extent([float(x[1]) for x in fps]),
        "longest_moving_ms": peak([int(x[4]) for x in fps]),
        "over_34_ms": hist.get("34", {}).get("late"),
        "slowest_windows_s_fps_ms": [[float(t), float(f), int(m)] for t, f, _, _, m, *_ in
                                    sorted(fps, key=lambda x: float(x[1]))[:8]],
        "dpu_slow_waits_max": peak(numbers(r"hw-scaled, (\d+) slow waits")),
        "stale_shown_max": peak(numbers(r"surface, (\d+) of them shown without it")),
        "timer_traps_per_s_max": peak(numbers(r"timer reads trapped: (\d+)/s")),
        **thermal_history([log]),
        "gauge_C_range": extent([float(t) for _, t in readings]),
        "gauge_mA_range": extent([int(i) for i, _ in readings]),
        "last_ir3_counters": stats,
        "dpu_blocked_seen": bool(re.search(r"(?:wide pair|park) blocked:", log)),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--thermal-history", nargs="+", type=Path, metavar="SNAPSHOT",
                        help="thermal data only, with overlapping snapshots of this same boot")
    args = parser.parse_args()
    try:
        if args.thermal_history:
            result = thermal_history(p.read_bytes().decode(errors="replace")
                                     for p in [args.log, *args.thermal_history])
        else:
            result = review(args.log.read_bytes())
    except ValueError as exc:
        parser.error(str(exc))
    print(json.dumps(result, indent=2))
