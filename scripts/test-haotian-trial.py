"""Run the short-session controller without a device or private files."""
import contextlib
import io
from pathlib import Path
import tempfile
from unittest.mock import patch
import haotian_trial as trial
import runpy

FAIL = runpy.run_path(str(Path(__file__).with_name("collect-power.py")))["FAIL"]
BASE = ("scmi-perf: domain 1 levels: 16 entries (1017600..4320000 kHz, keys 0..15), "
        "target key 10 (3200000 kHz)\ntl: h at 1000000 hottest 510 sensor 20 limit - asked - gpu 160\n")


def sample(t):
    return f"diag: t={t}s temp=51.0 C step=0/15 gpu=160 swap=123 grace=0s scmi1=0/10(cap=10,busy=4%)\n"


log = BASE + sample(79) + sample(111) + sample(80)
assert trial.inspect(log, FAIL) == (111, 51.0, 3200000)
for bad in (log.replace("key 10", "key 11"), log.replace("3200000", "3513600"),
            log.replace("cap=10", "cap=11"), log.replace("scmi1", "other"),
            log.replace("hottest 510", "hottest 850"), log + "thermal: 96.5 C: held back 15 of 15",
            log + "HWSCHED fault", log + "hakios: crash locationd[47] signal 6",
            log + "hakios: crash gpsd[197] signal 6", log.replace("51.0", "na"),
            log.replace("51.0", "nan"), log.replace("step=0", "step=16")):
    try:
        trial.inspect(bad, FAIL)
    except trial.Stop:
        continue
    raise AssertionError("missed a stop condition")


def simulate(fault):
    clock = [0]

    def read(cmd):
        assert cmd == "log"
        t = clock[0]
        if fault == "gap" and t == 5:
            clock[0] += 188
        data = BASE + sample(1 if fault == "stale" else t+1)
        if fault == "crash" and t >= 105:
            data += "hakios: crash gpsd[197] signal 6"
        return data

    with tempfile.TemporaryDirectory() as tmp, patch.object(trial, "ROOT", Path(__file__).parent.parent), \
            patch("time.monotonic", lambda: clock[0]), patch("time.sleep", lambda n: clock.__setitem__(0,clock[0]+n)), \
            contextlib.redirect_stdout(io.StringIO()):
        work = Path(tmp)
        (work/"startup.log").write_text(read("log"))
        meta = {}
        try:
            trial.capture({"shell":read}, work, "clean", meta)
        except trial.Stop as exc:
            assert not meta.get("prompted")
            return str(exc)
        assert clock[0] == 150 and meta["prompted"]
        return "done"


assert simulate("gap") == simulate("stale") == "stale-or-gap"
assert simulate("crash") == "gpsd-signal-6"
assert simulate(None) == "done"
print("PASS short haotian trial, observed SCMI cap, wrapped logs, early abort and gap detection")
