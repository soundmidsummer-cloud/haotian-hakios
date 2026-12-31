#!/usr/bin/env python3
"""Reduce one O2 Windows share ZIP at a time, without extracting files or summing snapshots."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

PENDING = "PENDING_DEVICE_TEST"


def check(ok, text):
    if not ok:
        raise ValueError(text)


def merge(table, key, value):
    # A snapshot can end part way through a diagnostic line. Retain complete fields.
    prior = table.setdefault(key, {})
    for k, v in value.items():
        if k != "line":
            check(prior.setdefault(k, v) == v, "conflicting readings within boot")


def spans(indices):
    runs = []
    for n in sorted(indices):
        if not runs or n != runs[-1][1] + 1:
            runs.append([n, n])
        else:
            runs[-1][1] = n
    return runs


def extent(values):
    values = list(values)
    return [min(values), max(values)] if values else None


def read_share(path):
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        check(len(names) == len(set(names)) and len(names) <= 500 and
              sum(i.file_size for i in z.infolist()) <= 96 << 20, "duplicate or oversized ZIP")
        session = json.loads(z.read("session.json"))
        check(re.fullmatch(r"[a-z0-9-]{1,20}", session["mode"]) and
              re.fullmatch("[0-9a-f]{40}", session["commit"]), "invalid session metadata")
        tables = {name[:-13] for name in names if name.endswith("-metrics.json")}
        check(all(re.fullmatch(r"(startup|[0-9]{4,6}-[a-z]+)", n) for n in tables)
              and tables and all(n+".json" in names for n in tables), "expected paired snapshots")
        def read(name):
            return json.loads(z.read(name+".json"))
        snapshots = [(n, read(n), read(n+"-metrics")) for n in sorted(tables, key=lambda n:
                     -1 if n == "startup" else int(n.split("-")[0]))]
    summary = reduce_session(session, snapshots)
    summary["archive_sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
    return summary


def reduce_session(session, snapshots):
    diag, cad, motion = {}, {}, {}
    hosts, temperatures, tsens, currents, traps, trace = [], [], [], [], [], []
    blocked = fallback = malformed = False
    last = None
    for name, report, m in snapshots:
        if name != "startup":
            hosts.append(int(name.split("-")[0]))
        if report.get("tsens_peak_C") is not None:
            tsens.append(report["tsens_peak_C"])
        blocked |= any(report.get(k) for k in ("o2_blocked", "o2_skipped", "critical_seen",
                      "o2_tracking_failures", "o2_thermal_stop", "dpu_blocked_seen"))
        fallback |= bool(report.get("o2_fallback"))
        status = report.get("o2_cadence") or {}
        malformed |= bool(status.get("bad_order") or status.get("malformed"))
        blocked |= bool(status.get("stop_seen"))
        if report.get("present_trace"):
            trace.append(report["present_trace"])
        for row in m["samples"]:
            merge(diag, row["s"], row)
        for row in m["motion"]:
            merge(motion, row["s"], row)
        for row in m["cadence"]:
            check(len(row) == 9 and all(type(x) is int and x >= 0 for x in row), "invalid cadence row")
            check(cad.setdefault(row[0], row) == row, "conflicting latch bucket")
        for row in m["battery"]:
            temperatures.append(row["C"])
            currents.append(row["ma"])
        traps.extend(x["per_s"] for x in m["traps"])
        if m["samples"]:
            end = max(row["s"] for row in m["samples"])
            check(last is None or end >= last, "device clock went backwards")
            last = end
    check(diag and hosts, "no timed diagnostics")
    t = sorted(diag)
    pairs = list(zip(t, t[1:]))
    check(all(diag[b]["swaps"] >= diag[a]["swaps"] for a,b in pairs), "swap counter went backwards")
    prime = {k:v["cpu1"] for k,v in diag.items() if "cpu1" in v}
    zero = {k:v["busy_pct"] for k,v in prime.items() if v["cap"] == 0}
    burst = [k for k,v in zero.items() if v >= 70]
    last_report = snapshots[-1][1]
    span = max((b-a for a,b in zip(hosts,hosts[1:])), default=0)
    best = max(trace, key=lambda item: (item.get("ready_to_submit_us") or {}).get("samples",0), default=None)
    result = {
        "mode": session["mode"], "commit": session["commit"],
        "capture_complete": session.get("capture") == "capture complete, device results need review",
        "last_host_s": max(hosts), "max_snapshot_gap_s": span, "collection_gap": span > 40,
        "reported_panel_hz": last_report["panel_estimate_hz"], "fb_match_hz": last_report["fb_match_hz"],
        "latch_hz": last_report["latch_enabled_hz"], "restore60": last_report["o2_restore60"],
        "stop_seen": blocked, "fallback": fallback,
        "last_latch_print": last_report["latch_counts"][-1:], "last_frameinfo_print": last_report["frameinfo_counts"][-1:],
        "samples":len(t), "seconds_without_diag":t[-1]-t[0]+1-len(t),
        "first_positive_swap_s":next((k for k in t if diag[k]["swaps"]), None),
        "first_ten_swaps_s":next((k for k in t if diag[k]["swaps"]>=10), None),
        "last_swap":diag[t[-1]]["swaps"], "last_diag_s":t[-1],
        "delta_10_in_1s":sum(b-a == 1 and diag[b]["swaps"]-diag[a]["swaps"] == 10 for a,b in pairs),
        "tsens_peak_C":max(tsens,default=None), "battery_C":extent(temperatures),
        "gauge_mA":extent(currents), "timer_traps_peak_per_s":max(traps,default=None),
        "dom1_samples":len(prime), "cap0_samples":len(zero), "cap0_busy_pct":extent(zero.values()),
        "cap0_hot_runs_s":spans(burst), "cap0_hot_count":len(burst),
        "cap0_step":extent(diag[k]["step"] for k in zero),
        "moving_intervals":sum(x["moving"] for x in motion.values()),
        "longest_moving_ms":max((x["longest_ms"] for x in motion.values()),default=None),
        "late_counts":{limit:sum(x["late_by_ms"].get(limit,0) for x in motion.values())
                       for limit in ("12","17","20","34") if any(limit in x["late_by_ms"] for x in motion.values())},
        "best_single_trace":best, "cadence":None, "distinct_frames":PENDING, "ltpo":PENDING,
    }
    if cad:
        eligible = [s for s,hz,n,estimated,dropped,queue,waits,stale,gap in cad.values()
                    if hz == 120 and 118 <= n <= 126 and not (estimated or dropped or queue or stale) and 0 < gap <= 12500]
        result["cadence"] = {
            "closed_buckets":len(cad), "missing_or_idle":max(cad)-min(cad)+1-len(cad),
            "peak_taken":max(row[2] for row in cad.values()),
            "seconds_ge118":sum(row[2]>=118 for row in cad.values()),
            "clean_seconds":len(eligible), "longest_clean_s":max((b-a+1 for a,b in spans(eligible)),default=0),
            "timing_uncertain":malformed,
            **{label:sum(row[i] for row in cad.values()) for i,label in enumerate(
                ("taken","estimated","dropped","queue","waits","stale"),2)}
        }
    return result


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("share", type=Path, nargs="+")
    try:
        print(json.dumps([read_share(f) for f in cli.parse_args().share], indent=2))
    except (OSError, KeyError, TypeError, ValueError, zipfile.BadZipFile) as err:
        cli.error(str(err))
