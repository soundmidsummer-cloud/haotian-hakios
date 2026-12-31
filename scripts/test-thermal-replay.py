#!/usr/bin/env python3
"""Exercise the offline replay with overlapping, wrapped and corrupted logs."""
import copy
import json
from pathlib import Path
import runpy
import tempfile
import zipfile

code = runpy.run_path(str(Path(__file__).with_name("replay-thermal.py")))
replay = code["replay"]
flags = dict(thermal=2, th_boot_grace=0, th_trip=750, th_clear=650, th_critical=950, th_period_ms=500)
bundle = dict(version=1, logs_matched_to_share=True, missing_logs=0,
              loader={"arguments": [flags]}, snapshots={})
# 86.5 is above the ladder's hard threshold, but below baseline critical.
# At critical all three controllers must hold all 15 rows, even for one sample.
values = [610, 865, 1015, 699, 665, 642, 630] + [540] * 30 + [726, 965, 634]
expected = [0, 1, 15, 15, 15, 14, 13] + list(range(12, -1, -1)) + [0]*17 + [0, 15, 14]
assert len(values) == len(expected)
for key, indices in (("first", range(10)), ("wrapped", [0, 1, 39, *range(2, 39)])):
    snap = dict(sensor=[], hold=[], diag=[dict(max_step=15)], boot=[dict(flags=flags.copy())])
    for line, i in enumerate(indices, 1):
        t = values[i]
        snap["sensor"].append(dict(line=10*line, mach_us=500000*(i+1), hottest_tenths_C=t, index=6))
        if i and expected[i] != expected[i-1]:
            snap["hold"].append(dict(line=10*line+7, temp_C=t/10, step=expected[i], max_step=15))
    bundle["snapshots"][key] = snap

with tempfile.TemporaryDirectory() as tmp:
    archive, csv = Path(tmp)/"detail.zip", Path(tmp)/"out.csv"
    with zipfile.ZipFile(archive, "x") as z:
        z.writestr("detail.json", json.dumps(bundle))
    result = replay(code["read_bundle"](archive), csv)
    assert result["samples"] == 40 and result["critical_samples"] == 2
    assert result["baseline"] == {"max_step_runs": 2, "max_step_samples": 4}
    assert result["ladder"] == result["ladder_guard"] == {"max_step_runs": 2, "max_step_samples": 5}
    lines = csv.read_text().splitlines()
    assert lines[2].endswith(",1,15,15") and lines[3].endswith(",15,15,15")
    assert lines[38].endswith(",0,0,1") and lines[39].endswith(",15,15,15")


def reject(change):
    data = copy.deepcopy(bundle)
    change(data)
    try:
        replay(data)
    except ValueError:
        return
    raise AssertionError("invalid trace accepted")


reject(lambda b: b.update(logs_matched_to_share=False))
reject(lambda b: b.update(missing_logs=1))
reject(lambda b: b["snapshots"]["first"]["boot"][0]["flags"].update(th_clear=600))
reject(lambda b: b["loader"]["arguments"][0].update(th_boot_grace=120))
reject(lambda b: b["snapshots"]["first"]["sensor"][1].update(index=10))
reject(lambda b: b["snapshots"]["wrapped"]["sensor"].pop(20))
reject(lambda b: b["snapshots"]["wrapped"]["sensor"][20].update(hottest_tenths_C=0))
reject(lambda b: b["snapshots"]["first"].update(silent=[{"count":1}]))
reject(lambda b: b["snapshots"]["wrapped"]["hold"].pop(-1))
reject(lambda b: b["snapshots"]["wrapped"]["hold"][-1].update(step=11))
print("PASS baseline, ladder, guard, hot samples, recovery, ring wrap, conflicts, gaps and provenance")
