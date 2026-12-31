"""Synthetic AOSP dumpsys fixtures. No phone or USB."""
import subprocess
from unittest.mock import patch
import gps_android as a


def sample(n, start="+3s200ms"):
    return ("last location=Location[gps PRIVATE]\n  GNSS_KPI_START\n  KPI logging start time: "+start+"\n"
            "  Number of location reports: %d\n  Number of position accuracy reports: %d\n"
            "  Total number of sv status messages processed: %d\n"
            "  Total number of sv status messages processed, where sv is used in fix: %d\n"
            "  ignored PRIVATE\n  GNSS_KPI_END\n" % (n, n, 4*n, 2*n))


def filtered(text):
    return subprocess.check_output(["sh", "-c", a.KPI.replace("dumpsys location", "cat")], input=text, text=True)


first, last = [filtered(sample(i)) for i in (10, 13)]
assert "PRIVATE" not in first and a.parse(first+first) is None
assert a.parse(first.replace("GNSS_KPI_END", "")) is None
assert a.compare(a.parse(first), a.parse(first))["outcome"] == "no-counter-change"
assert a.compare(a.parse(last), a.parse(first))["outcome"] == "counters-reset"
assert a.compare(a.parse(first), a.parse(sample(20, "+5s")))["outcome"] == "counters-reset"
assert a.compare(a.parse(first), a.parse(last.replace("used in fix: 26", "used in fix: 20")))["outcome"] == "insufficient-evidence"
with patch.object(a, "adb", side_effect=["List of devices attached\nPRIVATE\tdevice", "haotian", "true",
                                         first, "true", last]), patch.object(a.time, "sleep"):
    assert a.collect() == dict(outcome="android-gnss-evidence", samples=["unknown", "unknown"], delta=dict(reports=3, accuracy=3, sv=12, used=6))
print("PASS Android KPI increments, privacy, stale data, resets and missing counters")

# Reproduce 090651 without guessing the number of unique satellites.
observed = dict(reports=0, accuracy=0, sv=45, used=0)
baseline = ("+1s", dict.fromkeys(observed, 0))
assert a.compare(baseline, ("+1s", observed)) == dict(outcome="sv-without-location-report", delta=observed)
flags = " mStarted=false   (changed +1m30s234ms ago)\n mBatchingStarted=false\n"
inactive = filtered(flags + sample(10))
assert a.running(inactive) == "inactive"
assert a.running(filtered(flags.replace("Started=false", "Started=true", 1) + sample(10))) == "started"
assert a.running(filtered(flags.replace("BatchingStarted=false", "BatchingStarted=true") + sample(10))) == "batching"
assert a.running(filtered(flags + flags + sample(10))) == "unknown"
assert a.running(first) == "unknown"
extra = filtered(sample(10).replace("ignored PRIVATE", "Number of CN0 reports: 4\nNumber of TTFF reports: 1"))
assert a.parse(extra)[1]["cn0"] == 4 and a.parse(extra)[1]["ttff"] == 1
devices = ["List of devices attached\nPRIVATE\tdevice", "haotian", "true"]
with patch.object(a, "adb", side_effect=devices+[inactive]+["true",inactive]*3), patch.object(a.time, "sleep"):
    assert a.collect()["outcome"] == "no-active-provider-observed"
with patch.object(a, "adb", side_effect=devices+[last, "true", first]), patch.object(a.time, "sleep"):
    assert a.collect()["outcome"] == "counters-reset"
print("PASS 090651, provider state, batching, optional counters and early exits")
