#!/usr/bin/env python3
"""Exercise the actual Bash parser and cmdline builder without touching firmware or hardware."""
import contextlib
import hashlib
import io
import os
from pathlib import Path
import runpy
import shutil
import sys
import subprocess
import tempfile
import product_profile as profile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
PACK = ROOT / "scripts/pack-darwin26-boot.sh"
kit = runpy.run_path(str(ROOT / "scripts/power-kit.py"))
collector = runpy.run_path(str(ROOT / "scripts/collect-power.py"))
source = PACK.read_text()
script = (source[:source.index("# A failed pack")] + "\nPY=python3\nSENSORS_STAGED=0\n" +
          source[source.index('CMDLINE="-v console_screen'):source.index('echo "== 4. 64 MiB XNUP')] +
          'printf "PLAN|%s|%s|%s\\n" "$MEMSIZE_HEX" "$CMDLINE" "$SHADER_CACHE_DIR"')


def plan(*args, reject=False):
    p = subprocess.run(["bash", "-c", script, PACK, *args], text=True, capture_output=True,
                       env={"PATH": os.environ["PATH"], "HOME": str(ROOT)})
    if reject:
        assert p.returncode == 2, (args, p)
        return
    assert p.returncode == 0, (args, p.stderr)
    tag, mem, line, cache = p.stdout.splitlines()[-1].split("|")
    assert tag == "PLAN"
    return int(mem or "0", 16), line, cache


def simulate(dest, log=None, reject=False):
    clock = [0]

    def read(argv, **kwargs):
        assert argv[:-1] == ["adb", "-s", "UEFI000001", "shell"] and argv[-1] in ("info", "log")
        sample = f"diag: t={clock[0]}s temp=55.0 C step=2/12 gpu=400 swap=2"
        return SimpleNamespace(stdout=(log or sample).encode())

    with patch("subprocess.run", read), patch("time.monotonic", lambda: clock[0]), \
            patch("time.sleep", lambda n: clock.__setitem__(0, clock[0]+n)), contextlib.redirect_stdout(io.StringIO()):
        try:
            collector["capture"](SimpleNamespace(out=dest, serial="UEFI000001", once=False))
        except SystemExit:
            assert reject
        else:
            assert not reject and clock[0] == 780 and len(list(dest.glob("*.log"))) == 30


# cb9235e, no firmware, no optional staging or environment overrides.
mem, baseline, _ = plan()
assert not mem and hashlib.sha256(baseline.encode()).hexdigest() == "f4b8081eb9958c8dbb31c0957569f310118e5f91bcb6e346b0531d6bcb9564ad"
assert plan("--mem-window", "off")[1] == baseline
keys = (*kit["SWITCHES"], "gpu_ib256", "gpu_reclaim", "dpu_sync", "cache_seed")
for key in keys:
    for bad in (key, key + "=2", f"{key}=0 {key}=1"):
        plan("--extra-args", bad, reject=True)
for bad in ("0x2C0000001", "0x500000000", "unknown"):
    plan("--mem-window", bad, reject=True)
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    plan("--shader-cache-dir", work / "missing", reject=True)
    for invalid in ("gnss_live=1", "gnss_probe=1", "fb_step=1", "cache_seed=1", "dpu_sync=1", "fb_cadence=1", "fb_fence_wait=1", "display_nognss=2", "gpsd_compat=2", "gpsd_compat=1 gpsd_compat=0"):
        plan("--extra-args", invalid, reject=True)
    assert plan("--extra-args", "gpsd_compat=1")[1] == baseline + " gpsd_compat=1"
    plan("--cache-stream", "leaf", reject=True)
    plan("--cache-stream", "invalid", "--shader-cache-dir", work, reject=True)
    for trial_mode in ("leaf", "full"):
        opts = ("--shader-cache-dir", work, "--cache-stream", trial_mode)
        assert plan(*opts, "--extra-args", "cache_seed=1")[1] == plan(*opts)[1] + " cache_seed=1"
    common, sync = kit["profile_args"](False, None, False, True, sync=True)
    request = " ".join([common, *sync])
    assert plan("--fb-console-keep", "0", "--extra-args", request)[1].endswith("dpu_sync=1")
    for mode, expected in [
        ("present_sync", ["fb_match=1", "fb_hz=60", "fb_latch=1"]),
        ("panel_only", ["fb_match=1", "fb_hz=60", "dpu_hz=120", "dpu_sync=1"]),
        ("sync", ["fb_match=1", "fb_hz=120", "dpu_hz=120", "fb_step=1", "fb_latch=1", "dpu_sync=1"]),
    ]:
        common, flags = kit["profile_args"](False, None, False, **{mode: True})
        assert flags == expected
        extra = " ".join([common, *flags])
        opts = ("--fb-console-keep", "0", "--extra-args")
        assert plan(*opts, extra)[1].endswith(extra)
        if mode != "panel_only":
            base, measured = kit["profile_args"](False, None, False, cadence=True, display_nognss=True, **{mode: True})
            assert measured == flags + ["fb_cadence=1"] and base == common + " display_nognss=1"
            fixed, waiting = kit["profile_args"](False, None, False, cadence=True, display_nognss=True,
                                                 fence_wait=True, **{mode: True})
            assert fixed == base and waiting == measured + ["fb_fence_wait=1"]
            logged = " ".join([base, *measured])
            assert plan(*opts, logged + " fb_fence_wait=1")[1].split() == plan(*opts, logged)[1].split() + ["fb_fence_wait=1"]
            assert plan(*opts, logged)[1].split() == plan(*opts, base)[1].split() + measured
            for bad in ("fb_cadence=1", "display_nognss=1", "mkxpc_native=1", "bb=1"):
                plan(*opts, logged + " " + bad, reject=True)
            traced, policy = kit["profile_args"](False, None, False, display_trace=True, **{mode: True})
            assert policy == flags and traced == common + " touch_lat=1 tl_console=0"
            real = plan(*opts, " ".join([traced, *policy]))[1]
            assert real.split() == plan(*opts, traced)[1].split() + policy
        if mode != "present_sync":
            for bad in ("bl_dsi=0", "bl_backend=soft", "backlight=1"):
                plan(*opts, extra + " " + bad, reject=True)
        for bad in ("fb_scan=0", "dpu_async=0", "fb_latch=2", "fb_cadence=2", "fb_fence_wait=2", "dpu_hz=120", "dpu_wide=1", "thermal=0"):
            plan(*opts, extra + " " + bad, reject=True)
        plan(*opts, extra.replace("fb_hz=60", "fb_hz=90").replace("fb_hz=120", "fb_hz=90"), reject=True)
    base, cap = kit["profile_args"](False, None, False, cadence=True, sync=True, display_ladder=True)
    assert cap == kit["profile_args"](False, None, False, cadence=True, sync=True)[1] + ["th_ladder=1"]
    command = plan(*opts, " ".join([base, *cap]))[1].split()
    assert {"th_trip=580", "th_clear=500", "th_critical=950", "th_boot_grace=0", "th_ladder=1"} <= set(command)
    for invalid_mode in (dict(sync=True), dict(sync=True, cadence=True, full=True), dict(present_sync=True, cadence=True),
                         dict(sync=True, cadence=True, fence_wait=True)):
        try:
            kit["profile_args"](False, None, False, display_ladder=True, **invalid_mode)
        except SystemExit:
            continue
        raise AssertionError("unsafe comparison allowed")
    for invalid_mode in (dict(panel_only=True), dict(sync=True, display_trace=True), {}):
        try:
            kit["profile_args"](False, None, False, cadence=True, **invalid_mode)
        except SystemExit:
            continue
        raise AssertionError("invalid cadence trial allowed")
    for invalid in (request + " dpu_wide=1", request + " fb_hz=120", request + " fb_scan=0",
                    request.replace("fb_match=1", "fb_match=0")):
        plan("--extra-args", invalid, reject=True)
    for tier, size in (("off", 0), ("12gb", 0x2C0000000), ("16gb", 0x3C0000000)):
        flags = "modem_sm8750=1 " + " ".join(k + "=1" for k in keys if k not in ("dpu_sync", "cache_seed"))
        mem, line, cache = plan("--mem-window", tier, "--shader-cache-dir", work, "--extra-args", flags)
        assert mem == size and line == baseline + " " + flags and Path(cache) == work
    _, line, _ = plan("--diag", "--fb-console-keep", "0", "--extra-args", "diag_sec=1800 diag_period_ms=1000")
    assert line == baseline + " diag=1 tl_console=1 diag_sec=1800 diag_period_ms=1000"
    # All optional tests together can exceed a resident cmdline. Preserve
    # the loader bound and prove it rejects the first byte over budget.
    for size in (879, 880, 1024):
        cmd = "cpus=8 x=" + "a" * (size - 9)
        try:
            kit["adb_payload"](b"L", b"K", b"R", b"U", b"I", cmd)
        except SystemExit:
            assert size >= 880
        else:
            assert size == 879
    flags = " ".join(k + "=1" for k in kit["POLICIES"])
    for wifi in ("0", "4"):
        extra = kit["DIAG"] + (" wifi_coex=0 wifi_credits=2 wifi_settle=250" if wifi == "4" else "")
        _, line, _ = plan("--wifi-stage", wifi, "--cellular", "off", "--extra-args", extra + " " + flags)
        _, adb = kit["adb_payload"](b"L", b"K", b"R", b"U", b"I", line)
        assert adb == line.replace("cpus=8", "cpus=7")
    default_args, default_flags = kit["profile_args"](False, None, False)
    assert default_args == kit["DIAG"] and default_flags == [f"{key}=1" for key in kit["POLICIES"]]
    assert "dpu_wide=1" not in default_flags
    common, flags = kit["profile_args"](True, None, False)
    assert common == kit["DIAG"] + " fbwidth=1320 fbheight=2868" and flags == ["dpu_wide=1"]
    base = plan("--extra-args", common)[1]
    trial = plan("--extra-args", " ".join([common, *flags]))[1]
    assert trial == base + " dpu_wide=1" and base == baseline + " " + common
    try:
        kit["profile_args"](True, ["scmi_scene"], False)
    except SystemExit:
        pass
    else:
        raise AssertionError("mixed display and power experiment")
    for probe in (True, False):
        common, flags = kit["profile_args"](False, None, False, True, probe)
        opts = ("--cellular", "data", "--wifi-stage", "4", "--fb-console-keep", "0",
                "--mem-window", "16gb", "--cache-export", "300", "--run-secs", "3600")
        common_line = plan(*opts, "--extra-args", common)[1]
        _, trial, _ = plan(*opts, "--extra-args", " ".join([common, *flags]))
        assert trial.split() == common_line.split() + flags
        assert ("dpu_hz=120" in trial and "fb_match=1" in trial) == probe
        kit["require_full"](trial)
        for bad in (trial.replace("modem_sm8750=1", ""), trial + " modem_sm8750_noipa=1",
                    trial + " modem_sm8750=0", trial.replace("wifi_sm8750=4", "wifi_sm8750=2")):
            try:
                kit["require_full"](bad)
            except SystemExit:
                pass
            else:
                raise AssertionError("accepted partial Full")
        for tier, size in (("off", 0), ("12gb", 0x2c0000000), ("16gb", 0x3c0000000)):
            payload, cmdline = kit["adb_payload"](b"L", b"K", b"R", b"U", b"I",
                                                  trial + " bt=2 bt_peri=1 bl_auto=1", tier)
            entries = dict(kit["xnup_parse"](payload))
            assert int(entries.get("memsize", b"0").rstrip(b"\0"), 16) == size
            assert ("memsize" in entries) == bool(size) and "cpus=7" in cmdline
    # Private identity and tuning directories stay off the runner. Use synthetic fixtures only.
    doc = profile.load_profile(profile.PROFILE)
    idnt = work / "synthetic.bin"
    idnt.write_bytes(profile.make_idnt("t8150", 1320, 2868, 3))
    volume = work / "volume"
    for name in ("TEST1", "TEST2"):
        directory = volume / "Library/Audio/Tunings" / name
        directory.mkdir(parents=True)
        (directory / "fixture").touch()
    event = volume / "System/Library/EventTimingProfiles/test.plist"
    event.parent.mkdir(parents=True)
    event.write_text("synthetic fixture")
    def preflight(acoustic="TEST1", legacy="TEST2", timing="test.plist"):
        return profile.target_preflight(doc, idnt, volume, acoustic, legacy, timing)
    assert preflight()["legacy_dir_lower"] == "test2"
    def refused(*names):
        try:
            preflight(*names)
        except profile.ProfileError:
            return
        raise AssertionError("invalid target input accepted")
    refused("../outside")
    refused("test1")
    refused("TEST1", "TEST2", "missing.plist")
    event.unlink()
    event.symlink_to(idnt)
    refused()
    event.unlink()
    event.write_text("synthetic fixture")
    idnt.write_bytes(profile.make_idnt("t8140", 1206, 2622, 3, root_model="iPhone17,1"))
    refused()
    assert doc == profile.load_profile(profile.PROFILE)
    simulate(work / "blocked", "wide pair blocked: 1 slow waits, dropping swap", True)
    simulate(work / "ok")
    for i, temp in enumerate(("na", "95.0", "nan", "50.0")):  # last case is a frozen clock
        simulate(work / str(i), f"diag: t=1s temp={temp} C step=3/12 gpu=400 swap=1", True)
    ok = "diag: t=2s temp=50.0 C step=0/15 gpu=160 swap=1"
    for event in ("o2 TX fault", "o2 manual interval rejected", "o2 pause failed", "o2 manual window timeout",
                  "o2 thermal stop hottest=-2730", "o2 clock lost", "latch timeout swap=73",
                  "o2 trial skipped: invalid profile", "o2 track frames=30 us=500000 ok=0"):
        assert collector["FAIL"].search(event)
    assert not collector["FAIL"].search("o2 trial restore60=1\no2 fallback published 60 Hz blocked=0")
    for i, early in enumerate(("diag: t=1s temp=0.0 C step=0/15 gpu=160 swap=0",
                               "thermal: hottest sensor 101.1 C", "tl: h at 100 hottest 951 sensor 1",
                               "tl: h at 100 hottest -2730 sensor 1", "tl: h at 100 hottest 0 sensor 1",
                               "park blocked:", "diag: t=1s temp=98.0 C step=15/15 gpu=160 swap=0")):
        simulate(work / f"early{i}", early + "\n" + ok, True)
    review = runpy.run_path(str(ROOT / "scripts/review-boot.py"))["review"]
    report = review(b"cmdline: wifi_sm8750=4\nmemory 13279 MB, page size 16384, 7 cpu\n"
                    b"panel scan: a refresh every 16585 us, read out in 7066 us\n"
                    b"thermal: hottest sensor 101.1 C\n")
    assert report["critical_seen"] and report["modem_requested"] is False
    assert report["memory_reported_MB"] == [13279] and report["panel_estimate_hz"] == [60.3]
    assert report["gauge_C_range"] is None and report["moving_fps_range"] is None
    simulate(work / "fault", "HWSCHED fault", True)
print("PASS cb9235e defaults, power args, memory tiers, cache, display A/B, target preflight, diagnostic limits, XNUP and read-only capture")

# Exercise the real host launch script with an isolated PATH and no device tools.
# The UEFI command routing and output shape come from the pinned loader source.
adb_source = (ROOT / "uefi/repo/arch/arm64/boot/src/adb.c").read_text()
assert 'str_eq(line, "images")) {\n\t\tadb_images();' in adb_source
assert 'str_eq(line, "info")) {\n\t\tadb_info();' in adb_source
fmt = adb_source.split('adb_print("kernel     ', 1)[1].split('",', 1)[0]
reply = ("kernel     " + fmt.replace(r"\n", "\r\n")) % (4096, 2048, "cpus=7")
reply += "\r\nset aside  13280 MB of RAM, a system's image of up to 1 MB in it"
with tempfile.TemporaryDirectory() as tmp:
    out = Path(tmp)
    tools = out / "bin"
    tools.mkdir()
    for name in ("bash", "dirname", "git", "awk", "grep", "sha256sum", "tr", "timeout", "cut",
                 "sed", "cat", "date", "mv"):
        (tools / name).symlink_to(shutil.which(name))
    head = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    fixture = {"session.json": '{"full":false,"mem_window":"16gb"}',
               "boot-p8-adb.img": "MOCK", "baseline.xnup": "mock payload",
               "baseline.cmdline": "cpus=7\n", "ci.json": '{"head":"' + head + '"}'}
    for name, value in fixture.items():
        (out / name).write_text(value)
    (out / "SHA256SUMS").write_text("".join(hashlib.sha256(v.encode()).hexdigest() + "  " + k + "\n"
                                           for k, v in fixture.items()))
    mocks = {
        "fastboot": """case "$*" in
devices) echo "MOCK fastboot" ;;
'getvar product') echo "product: haotian" ;;
'boot boot-p8-adb.img') exit 0 ;;
*) exit 2 ;; esac""",
        "adb": """case "$*" in
devices) echo "List of devices attached" ;;
'-s UEFI000001 wait-for-device'|'-s UEFI000001 push baseline.xnup /ram/') ;;
'-s UEFI000001 shell memory') echo 'memory map' ;;
'-s UEFI000001 shell info') echo "processor MIDR 0" ;;
'-s UEFI000001 shell images') printf '%s' "$IMAGES" ;;
'-s UEFI000001 shell start') echo start >> starts; echo "starting: mock" ;;
'-s UEFI000001 shell log') echo 'diag: t=1s temp=50.0 C step=1/12 gpu=100 swap=1' ;;
*) exit 3 ;; esac""",
        "python3": f'''if [[ "$1" == */collect-power.py ]]; then exec "{sys.executable}" "$@" --once; fi
exec "{sys.executable}" "$@"''',
    }
    for name, body in mocks.items():
        f = tools / name
        f.write_text("#!/bin/bash\n" + body + "\n")
        f.chmod(0o700)
    reject_compare = subprocess.run(["bash", ROOT / "scripts/run-power.sh", "baseline"], cwd=ROOT,
                                    env={"OUT": tmp, "PATH": str(tools), "IMAGES": reply, "O2_COMPARE":"1"},
                                    capture_output=True, text=True, timeout=10)
    assert reject_compare.returncode == 2 and "O2_COMPARE requires" in reject_compare.stderr
    assert not (out / "starts").exists()
    for answer in ("processor MIDR 0", reply.replace("cpus=7", "cpus=8"),
                   reply.replace("disk 2048", "disk 0"), reply.replace("13280", "7936"), reply):
        result = subprocess.run(["bash", ROOT / "scripts/run-power.sh", "baseline"], cwd=ROOT,
                                env={"OUT": tmp, "PATH": str(tools), "IMAGES": answer},
                                capture_output=True, text=True, timeout=10)
        if answer != reply:
            assert result.returncode and not (out / "starts").exists()
        else:
            assert result.returncode == 0, (result.stdout, result.stderr)
            assert (out / "starts").read_text() == "start\n"
            assert len(list(out.glob("logs-baseline-*/images.txt"))) == 1
print("PASS isolated UEFI images gate, wrong arguments, missing RAM disk and single start")
