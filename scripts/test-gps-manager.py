"""Synthetic preference staging and gpsd crash replay without USB."""
import contextlib
import io
import json
from pathlib import Path
import plistlib
import tempfile
from unittest.mock import patch

import gps_manager as gm
import haotian_trial as trial


def rejected(fn):
    try:
        fn()
    except SystemExit:
        return
    raise AssertionError("missing stop")


with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    tree = t/"root"
    for path in (gm.PLIST, gm.MOBILE, "etc/var.skel", "lib/libhakios-gnss.dylib"):
        (tree/path).parent.mkdir(parents=True, exist_ok=True)
    (tree/"lib/libhakios-gnss.dylib").touch()
    skel = tree/"etc/var.skel"
    skel.write_bytes(f"f\t644\t0\t0\t/private/{gm.PLIST}\t/{gm.PLIST}\n".encode())
    (t/"manifest").write_bytes(b"0100644\t0\t0\tetc/var.skel\n")
    (tree/gm.PLIST).write_bytes(plistlib.dumps({}))
    rejected(lambda: gm.overlay(t))
    (tree/gm.PLIST).write_bytes(plistlib.dumps({"ForceGnssDeviceLibraryName": gm.LIB}))
    gm.overlay(t)
    assert plistlib.loads((tree/gm.PLIST).read_bytes()) == {"ForceGnssDeviceLibraryName": gm.LIB, gm.PREF: True}
    assert plistlib.loads((tree/gm.MOBILE).read_bytes()) == {gm.PREF: True}
    assert b"\r" not in skel.read_bytes() and gm.MOBILE.encode() in (t/"manifest").read_bytes()
    rejected(lambda: gm.overlay(t))

prefix = "gpsd[198:2481] [general] "
ok = (prefix + "#gdm,newGnssDevice callback,1\n" + prefix + "#gdm,Device remote interface version,2507\n"
      + prefix + "Pref: UseNewGnssDeviceManager = 1\n")
old = ok.replace("= 1", "= 0")
spi = prefix + "/private/secret/GnssHalCommSpi.cpp:128: assertion failure in createIoPlugin\n"
crash = "hakios: crash gpsd[198] signal 6\n"
rows = {}
gm.scan(old + spi + crash, rows)
spi_facts = dict(manager=0, remote=2507, callback=1, assertion=True, spi128=True, signal=6,
                mentions_version=True, mentions_2507=True, mentions_factory=True, mentions_spi=True,
                source="GnssHalCommSpi.cpp", line=128, function="createIoPlugin")
assert rows["198"] == spi_facts
assert gm.result(rows, False) == "spi128"
lookup = prefix + "#spi,fail,IOServiceGetMatchingService\n"
context = prefix + "#gsdr,type,assert,subtype,createIoPlugin,context,#spi,fail,IOServiceGetMatchingService\n"
for sample, expected in (
    (lookup + spi + context + crash, "spi-service-lookup"),
    (spi + lookup + context, "spi128"),
    (lookup.replace("198:", "199:") + spi + context, "spi128"),
    (lookup + spi + context.replace(":2481", ":1234"), "spi128"),
    (lookup + spi + context.replace("MatchingService", "MatchingServices"), "spi128"),
    (lookup + "\n"*40 + spi + context, "spi128"),
    (context + spi, "spi128"),
):
    facts = {}
    gm.scan(sample, facts)
    assert gm.result(facts, False) == expected
    assert "secret" not in json.dumps(facts)
facts = {}
gm.scan(lookup + spi, facts)
gm.scan(context + crash, facts)
assert gm.result(facts, False) == "spi128"
for text, expected in ((ok, "manager-1-no-observed-crash"), (old, "preference-not-effective"),
                       (ok + old, "conflict"), (ok + spi, "spi128"), (ok + crash, "signal"),
                       (ok + ok.replace("198", "199"), "multiple-pids"), ("", "inconclusive")):
    clock = [0]

    def read(cmd):
        assert cmd == "log"
        return ("scmi-perf: domain 1 levels: target key 10 (3200000 kHz)\n"
                "tl: h at 1 hottest 510 sensor 2\n"
                f"diag: t={clock[0]}s temp=51.0 C step=0/15 gpu=160 swap=0 scmi1=0/10(cap=10,busy=4%)\n" + text)

    with tempfile.TemporaryDirectory() as tmp, patch.object(trial, "ROOT", Path(__file__).resolve().parents[1]), \
            patch("time.monotonic", lambda: clock[0]), patch("time.sleep", lambda n: clock.__setitem__(0, clock[0]+n)), \
            contextlib.redirect_stdout(io.StringIO()):
        work = Path(tmp)/"private-test"
        work.mkdir()
        kit = {"load": lambda w: (w/"startup.log").write_bytes(read("log").encode()), "shell": read}

        def run():
            gm.monitor(vars(trial), kit, (), work)

        if expected.startswith("manager-1"):
            run()
        else:
            rejected(run)
        data = (work.parent/"test.share.json").read_text()
        assert "secret" not in data and json.loads(data)["outcome"] == expected
        assert clock[0] == (150 if text in (ok, "") else 0)
print("PASS gpsd RAM preference, PID correlation, redaction, early stop, incomplete and 150s replay")

parent = b"d\t777\t0\t0\t/private/var/db/gpsd\n"
staged = gm.home_seed(parent)
assert staged.startswith(parent) and staged.count(b"\n") == 4
assert staged.endswith(f"f\t644\t0\t0\t{gm.HOME}/Library/Preferences/com.apple.gpsd.plist\t/{gm.PLIST}\n".encode())
for bad in (b"", parent*2, staged, parent.replace(b"777", b"755")):
    rejected(lambda: gm.home_seed(bad))

events = gm.live_events("hkgnss: device 1\nhkgnss: waiting 3\nhkgnss: secret 99")
assert events == {"device", "waiting"} and not gm.live_events("hkgnss: device 0")
trace = (old + spi + crash).replace("198", "203")
rows = {}
gm.scan(trace, rows)
assert rows == {"203": spi_facts}
assert gm.result(rows, False, True, True, events) == "spi128"
rows = {}
gm.scan(ok + prefix + "#gdd,createDevice,forcing gnssDevLibName " + gm.LIB, rows)
assert rows["198"]["forcing"] and rows["198"]["hakios_path"]
assert gm.result(rows, True, True, True) == "device-unconfirmed"
assert gm.result(rows, False, True, True, events) == "inconclusive"
assert gm.result(rows, True, True, True, events) == "device-observed-no-crash"
rows["198"]["manager"] = 0
assert gm.result(rows, True, True, True, events) == "preference-not-effective"
print("PASS PID 203 replay, RAM gpsd home guards and independent session evidence")

# PID 200: replay known fields only. The alternate source below is synthetic.
with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
    root = Path(tmp)
    stamp = "20261228-211314"
    work = root/("private-gps-manager-home-live-" + stamp)
    (work/"raw").mkdir(parents=True)
    p = "gpsd[200:9] "
    (work/"startup.log").write_text(p + "Pref: UseNewGnssDeviceManager = 1\n" +
                                    p + "#gdd,createDevice,forcing gnssDevLibName\n")
    capture = work/"raw/0005-idle.log"
    capture.write_text(p + "assertion failure\nhakios: crash gpsd[200] signal 6\n")
    gm.review(root, stamp)
    data = json.loads((root/f"gps-detail-{stamp}-001.share.json").read_bytes())
    assert data["gpsd"] == {"200": dict(manager=1, forcing=True, assertion=True, signal=6)}
    assert data["session_markers"] == []
    capture.write_text(p + "#gdd,dlopen image not found /Users/secret/foo\n" +
                       p + "/private/secret/GnssSynthetic.cpp:73: assertion failure in example\n" +
                       "gpsd[201:7] #gdd,dlsym symbol not found\n" + crash)
    gm.review(root, stamp)
    raw = (root/f"gps-detail-{stamp}-002.share.json").read_text()
    assert "secret" not in raw and "/Users" not in raw
    row = json.loads(raw)["gpsd"]["200"]
    assert row["source"] == "GnssSynthetic.cpp" and row["line"] == 73 and row["function"] == "example"
    assert row["mentions_dlopen"] and row["mentions_missing_image"]
    assert "mentions_dlsym" not in row and "signal" not in row
    rejected(lambda: gm.review(root, "../" + stamp))
    rejected(lambda: gm.review(root, "20261228-211315"))
print("PASS offline PID 200 replay, missing assertion site, loader hints and session isolation")

pid200 = {}
gm.scan("gpsd[200:3] GpsdUtil.cpp:83: assertion failure in deviceVersionCheck\n"
        "hakios: crash gpsd[200] signal 6\n", pid200)
assert gm.result(pid200, False, True, True) == "device-version-check"
for extra in ([], ["--live"]):
    with patch("sys.argv", ["gps_manager.py", "--boot", "--home", *extra]):
        with patch.object(gm.hashlib, "sha256", side_effect=AssertionError("late guard")):
            try:
                gm.main()
            except SystemExit as exc:
                assert "2603" in str(exc) and "2507" in str(exc)
            else:
                raise AssertionError("missing version guard")
print("PASS device version assertion and known crashing trial guard")
