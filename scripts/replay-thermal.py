#!/usr/bin/env python3
"""Replay one sanitized haotian baseline trace through the patched C policies offline.

The same temperatures are input to each policy. There is no thermal feedback
model, so these counts do not predict temperatures, frame rates or energy.
"""
import argparse
import csv
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

BOARD = Path(__file__).resolve().parents[1] / "upstream/kernel/drivers/board"
POLICIES = ("baseline", "ladder", "ladder_guard")
C_SOURCE = r"""
#include <stdio.h>
#include "haotian_power.h"

int main(void) {
    struct th_policy p;
    unsigned most, base = 0, ladder = 0, guarded = 0, cool = 0, cool_guard = 0;
    int t, prev = TH_NONE;
    if (scanf("%d%d%d%u", &p.trip, &p.clear, &p.critical, &most) != 4) return 1;
    while (scanf("%d", &t) == 1) {
        base = th_next_step(base, most, t, &p);
        ladder = ht_step(ladder, most, t, &p, false, &cool);
        int projected = ht_anticipate(t, prev, guarded, &p);
        guarded = ht_step(guarded, most, projected, &p, false, &cool_guard);
        prev = t;
        if (base > most || ladder > most || guarded > most) return 2;
        if (t >= p.critical && (base != most || ladder != most || guarded != most)) return 3;
        printf("%u %u %u\n", base, ladder, guarded);
    }
    return 0;
}
"""


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def read_bundle(path):
    with zipfile.ZipFile(path) as archive:
        require(archive.namelist() == ["detail.json"], "expected one detail.json")
        require(archive.getinfo("detail.json").file_size <= 32 << 20, "oversized report")
        return json.loads(archive.read("detail.json"))


def unique(table, key, value):
    require(table.setdefault(key, value) == value, "conflicting observations at one timestamp")


def trace(bundle):
    require(bundle["version"] == 1 and bundle["logs_matched_to_share"] is True
            and bundle["missing_logs"] == 0, "need one complete set of hash-matched logs")
    flags, = bundle["loader"]["arguments"]
    require(flags["thermal"] == 2 and flags["th_boot_grace"] == 0
            and not flags.get("th_ladder") and not flags.get("th_guard"), "need baseline without grace")
    trip, clear, critical, period = (flags[k] for k in (
        "th_trip", "th_clear", "th_critical", "th_period_ms"))
    require(all(type(x) is int for x in (trip, clear, critical, period))
            and 0 < clear < trip < critical <= 1500 and 100 <= period <= 10000, "invalid policy")
    samples, observed, maxima = {}, {}, set()
    for snap in bundle["snapshots"].values():
        require(not snap.get("silent"), "cannot reconstruct a silent sensor interval")
        maxima.update(d["max_step"] for d in snap.get("diag", []))
        for boot in snap.get("boot", []):
            require(all(boot["flags"].get(k) == v for k, v in flags.items()), "inconsistent boot flags")
        # Ring buffers wrap in file order. Pair a transition with the preceding
        # thermal sample *in this snapshot*, then merge by absolute microseconds.
        events = [(v["line"], k, v) for k in ("sensor", "hold") for v in snap.get(k, [])]
        previous = None
        for _, kind, event in sorted(events, key=lambda row: row[0]):
            if kind == "sensor":
                timestamp, t, index = (event[k] for k in ("mach_us", "hottest_tenths_C", "index"))
                require(all(type(x) is int for x in (timestamp, t, index))
                        and timestamp > 0 and 0 < t <= 1500 and 0 <= index < 64, "invalid sensor sample")
                unique(samples, timestamp, (t, index))
                previous = timestamp, t
            elif previous is not None:
                maxima.add(event["max_step"])
                if event["temp_C"] == previous[1] / 10:
                    unique(observed, previous[0], event["step"])
                previous = None
    most, = maxima
    require(type(most) is int and 0 < most <= 255, "invalid maximum step")
    times = sorted(samples)
    require(times and samples[times[0]][0] < trip, "need a cool start")
    require(len(times) >= 2 and all(0 < b - a < 2 * period * 1000 for a, b in zip(times, times[1:])),
            "missing readings or gap of two sample periods")
    return (trip, clear, critical, most), [(s, *samples[s]) for s in times], observed


def compute(config, samples):
    data = " ".join(map(str, config)) + "\n" + "".join(f"{t}\n" for _, t, _ in samples)
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "replay"
        subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Werror", "-O2",
                        "-iquote", BOARD, "-x", "c", "-", "-o", exe], input=C_SOURCE, text=True, check=True)
        result = subprocess.run([exe], input=data, text=True, capture_output=True, check=True)
    rows = [tuple(map(int, row.split())) for row in result.stdout.splitlines()]
    require(len(rows) == len(samples) and all(len(r) == len(POLICIES) for r in rows), "short replay")
    return rows


def replay(bundle, csv_path=None):
    config, samples, observed = trace(bundle)
    rows = compute(config, samples)
    modeled = {samples[i][0]: r[0] for i, r in enumerate(rows) if r[0] != (rows[i-1][0] if i else 0)}
    require(modeled == observed, "baseline transition mismatch or missing evidence")
    summary = {"kind": "fixed_trace_replay", "samples": len(rows), "matched_transitions": len(modeled),
               "critical_samples": sum(t >= config[2] for _, t, _ in samples)}
    for j, policy in enumerate(POLICIES):
        full = [r[j] == config[3] for r in rows]
        summary[policy] = {"max_step_samples": sum(full),
                           "max_step_runs": sum(v and (not i or not full[i-1]) for i, v in enumerate(full))}
    if csv_path:
        with open(csv_path, "x", encoding="utf-8", newline="") as stream:
            writer = csv.writer(stream)
            writer.writerow(("mach_us", "hottest_tenths_C", "index", *POLICIES))
            writer.writerows((*s, *r) for s, r in zip(samples, rows))
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zip", type=Path)
    parser.add_argument("--csv", type=Path, help="new file for the per-sample steps")
    args = parser.parse_args()
    try:
        print(json.dumps(replay(read_bundle(args.zip), args.csv), indent=2))
    except (AttributeError, KeyError, TypeError, ValueError, OSError, zipfile.BadZipFile) as err:
        parser.error(str(err))
