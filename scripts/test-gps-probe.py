"""No USB. Exercise the kernel-only GNSS window and the guarded host monitor."""
import contextlib
import io
from pathlib import Path
import tempfile
from unittest.mock import patch
import gps_probe as g
import haotian_trial as trial

base = "modem_sm8750=1 thermal=2"
g.validate(base+" "+g.FLAGS, base)
for extra in (" gnss_live=1", " init_hold_early=0", " ufs_write=1", " var_store=1"):
    try:
        g.validate(base+extra+" "+g.FLAGS, base+extra)
    except ValueError:
        continue
    raise AssertionError(extra)

start = "\n".join((g.HOLD, g.BEGIN, g.START, g.ON))+"\n"
point = ("loc: satellites 1: 9 listed, 7 heard, 5 tracked, the strongest 30 dB-Hz\n"
         "loc: position report 2: session status 0, A POSITION, 5 satellites, technology 0x1 (1 with a position)\n")
end = "loc: probe end reports=120 fixes=1\n"+g.STOP+"\n"+g.OFF+"\n"
good = start+point+end
row, verdict = g.evidence(good)
assert verdict == "receiver-only-confirmed" and row["peak_tracked"] == 5
for bad in (good+"=== 37 checks, 1 failed ===", good+good, good.replace(g.HOLD, ""), good.replace(g.START, ""), good.replace(g.ON, ""),
            good.replace("0x1", "0x20"), good.replace("status 0", "status 3"),
            good.replace("fixes=1", "fixes=0"), good.replace("5 satellites", "0 satellites"),
            good.replace("A POSITION", "no position"), good.replace(g.STOP, ""),
            good.replace(g.OFF, ""), good+g.ON, good+"gpsd[200:4] startup",
            g.OFF+good.replace(g.OFF, ""), point+start+end, start+end+point, start+end,
            good+"loc: stop request failed", good+"loc: a request was refused: QMI error 4"):
    assert g.evidence(bad)[1] != verdict, bad


def simulate(mode):
    clock = [0]
    def snapshot(cmd):
        assert cmd == "log"
        t = clock[0]
        data = ("scmi-perf: domain 1 levels: target key 10 (3200000 kHz)\n"
                "tl: h at 100 hottest 510 sensor 2\n"
                f"diag: t={1 if mode == 'stale' else t+1}s temp=51.0 C step=0/15 gpu=160 swap=123 "
                "scmi1=0/10(cap=10,busy=4%)\n"+start+point)
        if t >= 120:
            data += end
        if mode == "hot" and t >= 5:
            data = data.replace("510 sensor", "850 sensor")
        if mode == "missing":
            data = data.replace(g.HOLD, "")
        if mode == "refused":
            data = data.replace(g.ON, "").replace(g.OFF, "")
            if t == 5:
                data += "loc: a request was refused: QMI error 42"
        if mode == "no-off":
            data = data.replace(g.OFF, "")
        return data

    report = {}
    with tempfile.TemporaryDirectory() as tmp, patch.object(g, "ROOT", g.ROOT.parent), \
            patch("time.monotonic", lambda: clock[0]), patch("time.sleep", lambda n: clock.__setitem__(0, clock[0]+n)), \
            contextlib.redirect_stdout(io.StringIO()):
        work = Path(tmp)
        (work/"startup.log").write_text(snapshot("log"))
        try:
            result = g.capture(vars(trial), {"shell": snapshot}, work, report)
        except trial.Stop as exc:
            result = str(exc)
        return result, clock[0]


assert simulate("ok") == (verdict, 120)
assert simulate("stale") == ("stale-or-gap", 5)
assert simulate("hot") == ("missing-or-hot-TSENS", 5)
assert simulate("missing") == ("hold-unconfirmed", 45)
assert simulate("no-off") == ("shutdown-unconfirmed", 180)
print("PASS isolated QMI probe, ordered fix, engine shutdown, thermal and timeout guards")

# Three different synthetic failures can yield the 220405 summary. The
# real error, technology and status were not stored and cannot be inferred.
legacy = dict(hold=True, begin=True, started=True, engine_on=False,
              ended=True, stop_sent=True, engine_off=False, satellite_report=False,
              position_lines=1, reports=1, fixes=0)
one = ("loc: position report 1: session status 6, no position, 0 satellites, "
       "technology 0 (0 with a position)\n")
prefix = start.replace(g.ON, "")
tail = "loc: probe end reports=1 fixes=0\n" + g.STOP + "\n"
refusal = "loc: a request was refused: QMI error 42\n"
for tag, log in [
        ("start-send-failed", prefix + g.START_FAIL + "\n" + one + tail),
        ("stop-send-failed", prefix + one + tail + g.STOP_FAIL),
        ("qmi-refusal", prefix + refusal + one + tail),
        ("standalone-refused", prefix + "loc: standalone operation: REFUSED (status 3)\n" + one + tail),
        ("multiple-request-errors", prefix + refusal + one + tail + g.STOP_FAIL)]:
    observations = {}
    assert g.evidence(log, observations) == (legacy, tag)
    assert observations["positions"] == [dict(phase="active", report=1, status=6, valid=False,
                                               satellites=0, technology=0, cumulative_fixes=0)]
    if tag == "qmi-refusal":
        assert observations["qmi_errors"] == [dict(phase="active", code=42)]
    if tag == "standalone-refused":
        assert observations["mode"] == [dict(phase="active", accepted=False, status=3)]

seen = {}
g.evidence(refusal + good, seen)
assert g.evidence(good, seen)[1] == verdict
assert g.evidence(good + refusal, seen)[1] == "qmi-refusal"
assert g.evidence(good, seen)[1] == "qmi-refusal"
assert seen["qmi_errors"] == [dict(phase="before", code=42), dict(phase="after", code=42)]
assert len(seen["positions"]) == 1
assert simulate("refused") == ("qmi-refusal", 135)
g.observe("loc: XTRA the receiver has: from 123456789 (s since 1970) for 72 hours (status 0)\n"
          "loc: XTRA: 1 server named, the first https://private.invalid/secret\n", seen)
assert seen["xtra"] == [dict(hours=72, status=0)]
assert "private" not in str(seen) and "123456789" not in str(seen)
print("PASS 220405 ambiguity, failure phases, error retention, privacy and bounded stop")

g.validate(base+" "+g.flags(True), base, True)
trace = "".join(f"loc: qmi txn={n} msg={m} result={r} error=0\n"
                for n, m in enumerate((33, 74, 34, 35), 1) for r in (0, -1))
obs = {}
assert g.evidence(good, {}, True)[1] == "qmi-incomplete"
assert g.evidence(trace+good, obs, True)[1] == "receiver-only-confirmed"
g.observe(trace, obs)
assert len(g.transactions(obs)) == 4
for msg in (34, 35, 55):
    obs = {}
    sample = f"loc: qmi txn=5 msg={msg} result=-1 error=0\nloc: qmi txn=5 msg={msg} result=1 error=94\n"
    assert g.evidence(sample+good, obs, True)[1] == "qmi-refusal"
    assert g.transactions(obs)[0]["request"] == g.NAMES[msg]
    assert g.transactions(obs)[0]["state"] == "refused"
    g.observe(sample.replace("error=94", "error=5"), obs)
    assert g.transactions(obs)[0]["state"] == "ambiguous"
assert [p["state"] for p in g.transactions({"qmi": [[1,34,-1,0],[2,34,0,0],[3,35,-1,-5]]})] == [
    "no-response-seen", "unpaired-response", "send-failed"]
print("PASS diagnostic ACK pairing, conflicts and missing responses")

# 082849: both START responses failed, but the two error codes disagree.
obs = {"qmi": [[5, 34, -1, 0], [5, 34, 1, 46], [5, 34, 1, 3]]}
pair, = g.transactions(obs)
assert "error" not in pair and pair["state"] == "ambiguous"
assert [r["error"] for r in pair["responses"]] == [46, 3]
assert g.request_failure(obs) == "qmi-refusal"
assert g.evidence(prefix + one.replace("status 6", "status 7") + tail, obs)[1] == "session-engine-locked"
assert g.diagnosis(obs) == dict(lock_policy="unknown", session_engine_locked=True)
g.observe("loc: lock query status=0 type=2\n", obs)
assert g.diagnosis(obs)["lock_policy"] == "unknown"
obs["qmi"].extend([[7, 59, -1, 0], [7, 59, 0, 0]])
assert g.diagnosis(obs)["lock_policy"] == "mobile-initiated"
for status, kind in [(0, 0), (1, 2), (0, 5)]:
    obs["engine_lock"] = [dict(status=status, type=kind)]
    assert g.diagnosis(obs)["lock_policy"] == "unknown"
print("PASS conflicting START codes, session status 7 and independent GET_ENGINE_LOCK")

# 085549: GET acknowledged but no usable indication. Source and START both
# returned conflicting errors. Preserve the distinction from an unlocked engine.
seen = dict(qmi=[[2,54,-1,0], [2,54,1,1], [2,54,1,3],
                 [3,59,-1,0], [3,59,0,0], [6,34,-1,0], [6,34,1,46], [6,34,1,3]],
            positions=[dict(phase="active", status=7, valid=False)])
assert [p["state"] for p in g.transactions(seen)] == ["ambiguous", "ack", "ambiguous"]
assert g.diagnosis(seen) == dict(lock_policy="unknown", session_engine_locked=True)
assert g.request_failure(seen) == "session-engine-locked"
print("PASS 085549 GET ACK cannot establish lock type")

assert g.session_summary(seen) == dict(start="all-responses-failed", lock_query="ack-without-observed-indication")
assert g.session_summary(dict(seen, engine_lock=[dict(status=1, type=2)]))["lock_query"] == "ack-without-usable-policy"
assert g.session_summary(dict(seen, engine_lock=[dict(status=0, type=2)]))["lock_query"] == "policy-observed"
assert g.session_summary(dict(seen, truncated=True))["start"] == "incomplete"
for extra, result in [([6,34,0,0], "ambiguous"), ([6,34,-1,-1], "ambiguous"), ([7,34,-1,0], "multiple")]:
    assert g.session_summary(dict(qmi=seen["qmi"]+[extra]))["start"] == result
assert g.session_summary(dict(qmi=[[6,34,-1,0]]))["start"] == "no-response-seen"
assert g.session_summary({})["start"] == "not-observed"
print("PASS conflicting error codes, mixed results, query ACK and missing policy")
