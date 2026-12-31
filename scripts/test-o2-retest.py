#!/usr/bin/env python3
"""Read-only O2 capture boundaries and reduction of overlapping Windows snapshots."""
import contextlib
import io
import json
from pathlib import Path
import runpy
from types import SimpleNamespace
import tempfile
from unittest.mock import patch
import zipfile
from o2_review import read_share

root = Path(__file__).resolve().parent
collect = runpy.run_path(str(root / "collect-power.py"))
review = runpy.run_path(str(root / "review-boot.py"))["review"]


def capture(dest, hz, error=None):
    clock = [0]
    marker = ("o2 scan confirmed 120 Hz" if hz != 60 else "o2 present-only verified 60 Hz")
    marker += f"\nlatch pacing enabled at {hz or 120} Hz\nfb_match published {hz or 120} Hz\n"

    def synthetic(argv, **kw):
        assert argv[:-1] == ["adb", "-s", "test", "shell"] and argv[-1] in ("info", "log")
        t = clock[0]
        if error == "gap" and t == 30:
            clock[0] += 296
        n = 0 if t < 52 else 2 if t < 110 else 33 + 50*(t-110)
        if error == "freeze":
            t = 1
        log = "" if error == "marker" else marker
        log += f"diag: t={t}s temp={95 if error == 'hot' and t == 45 else 52}.0 C step=1/15 gpu=222 swap={n}\n"
        if error == "rollback" and t >= 120:
            log += "o2 fallback published 60 Hz blocked=0\n"
        if hz and t >= 110 and error != "empty":
            for i in range(1, min(n,1000)+1):
                x = i*8333
                log += (f"tl: s {i} at {x-3}\ntl: fi {i} ready {x-2} submit {x-1} taken {x} slot {i%2} edge {x} te 1\n"
                        f"tl: swap {i} requested 42 released {i-1} status taken\n")
        return SimpleNamespace(stdout=log.encode())

    with patch("subprocess.run", synthetic), patch("time.monotonic", lambda: clock[0]), \
            patch("time.sleep", lambda n: clock.__setitem__(0, clock[0]+n)), contextlib.redirect_stdout(io.StringIO()):
        try:
            collect["capture"](SimpleNamespace(out=dest, once=False, trace_hz=hz, compare=not hz, serial="test"))
        except SystemExit as e:
            assert error, e
        else:
            assert not error
    return clock[0]


with tempfile.TemporaryDirectory() as tmp:
    p = Path(tmp)
    for hz in (60,120):
        base = p/str(hz)
        assert capture(base, hz) == 155
        assert (base/"0110-ready.log").exists()
        trace = review((base/"0155-trace.log").read_bytes())["present_trace"]
        assert trace["received"] == trace["terminal"]["taken"] == 1000
        assert trace["adjacent_te_us"]["samples"] == 999
    assert capture(p/"compare", None) == 260
    for error, end in (("gap",326), ("marker",240), ("freeze",10), ("hot",45), ("rollback",120), ("empty",230)):
        assert capture(p/error,120,error) == end

    def bundle(changed=False):
        path = p/"test.zip"
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("session.json", json.dumps({"commit":"a"*40,"mode":"sync","capture":"incomplete"}))
            for s, times in ((572,[100,101,102]),(898,[102,104])):
                name = f"{s:04d}-steady"
                z.writestr(name+".json", json.dumps(review(b"")))
                metrics = {"cadence":[],"battery":[],"traps":[],"samples":[],"motion":[]}
                for t in times:
                    metrics["cadence"].append([t,120,119+int(changed and s==898),0,0,0,0,0,8500])
                    row = {"s":t,"swaps":t,"step":12}
                    if not (t==102 and s==898):
                        row["cpu1"] = {"cap":0,"busy_pct":99}
                    metrics["samples"].append(row)
                z.writestr(name+"-metrics.json", json.dumps(metrics))
        return path
    result=read_share(bundle())
    assert result["cap0_hot_runs_s"]==[[100,102],[104,104]]
    assert result["collection_gap"] and result["max_snapshot_gap_s"]==326 and not result["capture_complete"]
    assert result["cadence"]["longest_clean_s"]==3 and result["cadence"]["taken"]==4*119
    try:
        read_share(bundle(True))
    except ValueError:
        pass
    else:
        raise AssertionError("accepted conflicting cadence rows")
print("PASS first animation, trace pairs, thermal stop, frozen and suspended capture, overlap and conflicting readings")
