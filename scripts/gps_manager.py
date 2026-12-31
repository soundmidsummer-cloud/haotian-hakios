"""d6a0660 Windows add-on. Offline by default. --boot tests one GPS preference in RAM."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import runpy
import sys
import tempfile
import time
from types import FunctionType

ROOT = Path(__file__).resolve().parent
TRIAL = "840cf8ea52509ff48085c7decd414209cfa10a4bf0e7f82a2837d876d0e5b3b6"
PREF = "UseNewGnssDeviceManager"
PLIST = "var/root/Library/Preferences/com.apple.gpsd.plist"
MOBILE = PLIST.replace("/root/", "/mobile/")
LIB = "/hakios/lib/libhakios-gnss.dylib"


def require(ok, message):
    if not ok:
        raise SystemExit("STOP " + message)


HOME = "/private/var/db/gpsd"


def home_seed(template):
    # init seeds a fresh RAM var. Never change permissions on an existing directory.
    parent = f"d\t777\t0\t0\t{HOME}".encode()
    require(template.splitlines().count(parent) == 1 and (HOME + "/").encode() not in template,
            "unexpected gpsd home")
    return template + (
        f"d\t755\t0\t0\t{HOME}/Library\n"
        f"d\t755\t0\t0\t{HOME}/Library/Preferences\n"
        f"f\t644\t0\t0\t{HOME}/Library/Preferences/com.apple.gpsd.plist\t/{PLIST}\n"
    ).encode()


def overlay(tmp, home=False):
    tree = tmp/"root"
    skel = tree/"etc/var.skel"
    manifest = tmp/"manifest"
    source = tree/PLIST
    prefs = plistlib.loads(source.read_bytes())
    require(prefs == {"ForceGnssDeviceLibraryName": LIB} and (tree/LIB.removeprefix("/hakios/")).is_file(), "GPS library")
    template = skel.read_bytes()
    listing = manifest.read_bytes()
    seed = f"f\t644\t0\t0\t/private/{PLIST}\t/{PLIST}".encode()
    require(template.splitlines().count(seed) == 1 and template.endswith(b"\n")
            and listing.endswith(b"\n") and MOBILE.encode() not in template + listing
            and not (tree/MOBILE).exists(), "unexpected preference seed")
    # No new library override for mobile, only the Boolean.
    template += f"f\t644\t501\t501\t/private/{MOBILE}\t/{MOBILE}\n".encode()
    if home:
        template = home_seed(template)
    require(len(template) < 262144, "init skeleton size")
    for name, values in ((PLIST, prefs), (MOBILE, {})):
        values[PREF] = True
        (tree/name).write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
        require(plistlib.loads((tree/name).read_bytes())[PREF] is True, "plist")
    skel.write_bytes(template)
    manifest.write_bytes(listing + f"0100644\t501\t501\t{MOBILE}\n".encode())


def build(kit, tmp, flags, home=False, live=False):
    if live:
        flags += " gnss_live=1"
    original = kit["build"]
    env = original.__globals__.copy()
    runner = env["py"]
    applied = False

    def stage(name, *args, **kwargs):
        nonlocal applied
        if name == "make_disk.py":
            require(not applied and kwargs.get("cwd") == tmp, "unexpected disk stage")
            overlay(tmp, home)
            applied = True
        return runner(name, *args, **kwargs)

    env.update(py=stage, PROFILES={"manager": flags})
    image = FunctionType(original.__code__, env)(tmp, "manager")
    line = image[1]
    keys = [s.partition("=")[0] for s in line.split()]
    require(applied and line.endswith(" " + flags) and len(keys) == len(set(keys))
            and keys.count("gnss_live") == int(live)
            and not set(keys) & {"gnss_probe", "applog", "var_store", "var_apfs",
                                 "ufs_write", "fb_hz", "dpu_hz", "dpu_sync"}, "configuration")
    return image


# Only export source identifiers and fixed diagnostic tags. Never include
# paths, arbitrary log text, addresses, or location samples in the report.
SOURCE = re.compile(r"(?:^|[/\s])((?:Gnss|Gps|GPS|GNSS|CoreGPS|Hal|Gns)[a-zA-Z0-9_]{0,64}\.(?:cpp|cc|mm|c|h|hpp)):(\d{1,6}):")
FUNCTION = re.compile(r"assertion failure in (?:[a-zA-Z_][a-zA-Z0-9_]*::)*([a-zA-Z_][a-zA-Z0-9_]{0,63})\b")
HINTS = {
    "dlopen": r"\bdlopen\b",
    "dlsym": r"\bdlsym\b",
    "missing_image": r"image not found|library not loaded|no such file",
    "missing_symbol": r"symbol not found|undefined symbol",
    "denied": r"permission denied|operation not permitted|sandbox.*deny",
    "signature": r"code signature|library validation",
    "version": r"getGnssDeviceVersion|interface version|version mismatch",
    "factory": r"\bnewGnssDevice(?:Test)?\b",
    "libolaf": r"\blibolaf\b",
    "hakios": r"libhakios-gnss\.dylib",
    "pci_dependency": r"libPCITransport|libTelephonyUtilDynamic",
    "spi": r"GnssHalCommSpi|createIoPlugin",
}


def details(text, facts):
    if "assertion failure" in text:
        src = SOURCE.search(text)
        if src:
            facts.update(source=src[1], line=int(src[2]))
        fn = FUNCTION.search(text)
        if fn:
            facts["function"] = fn[1]
    if re.search(r"#gdd,|#gdm,|gnss|dlopen|dlsym|dyld|assertion failure|libolaf", text, re.I):
        for name, pattern in HINTS.items():
            if re.search(pattern, text, re.I):
                facts["mentions_" + name] = True
        if re.search(r"version", text, re.I):
            for v in ("2507", "2603"):
                if re.search(r"\b" + v[:2] + r"\.?" + v[2:] + r"\b", text):
                    facts["mentions_" + v] = True


def review(root, stamp):
    require(re.fullmatch(r"[0-9]{8}-[0-9]{6}", stamp), "use YYYYMMDD-HHMMSS")
    work = root/("private-gps-manager-home-live-" + stamp)
    require(work.is_dir() and not work.is_symlink(), "missing " + work.name)
    logs = [work/"startup.log", *sorted((work/"raw").glob("*-idle.log"))]
    rows, events = {}, set()
    for path in logs:
        if path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(work.resolve()):
            log = path.read_bytes().decode("utf8", "replace")
            scan(log, rows)
            events.update(live_events(log))
    require(any(row.get("assertion") for row in rows.values()), "no gpsd assertion in this capture")
    report = dict(gpsd=rows, session_markers=sorted(events), gps_fix="PENDING_DEVICE_TEST")
    for n in range(1, 1000):
        dest = root/f"gps-detail-{stamp}-{n:03d}.share.json"
        try:
            with dest.open("x", encoding="utf8") as out:
                json.dump(report, out, indent=2)
        except FileExistsError:
            continue
        print(json.dumps(report, indent=2), dest.name, sep="\n")
        return
    raise SystemExit("STOP no free output name")


def scan(log, rows):
    # Evidence for a specific SPI failure must be in order in one snapshot.
    # A ring wrap or another thread's service lookup must not supply a missing step.
    lookup, plugin = {}, {}
    for number, line in enumerate(log.splitlines()):
        match = re.search(r"\bgpsd\[([0-9]{1,7})(?::([0-9]+))?\]\s+(.*)", line)
        if not match:
            continue
        pid, thread, text = match.groups()
        key = (pid, thread)
        facts = {}
        if thread and re.search(r"(?:^|\s)#spi,fail,IOServiceGetMatchingService\b", text):
            lookup[key] = number
            plugin.pop(key, None)
        if thread and re.search(r"\bGnssHalCommSpi\.cpp:128: assertion failure in createIoPlugin\b", text):
            if key in lookup and number - lookup[key] <= 32:
                plugin[key] = number
        if (key in plugin and 0 < number - plugin[key] <= 32 and
                re.search(r"#gsdr,type,assert,subtype,createIoPlugin,context,"
                          r"#spi,fail,IOServiceGetMatchingService\b", text)):
            facts["spi_lookup_failure"] = True
        for key, pattern in (
            ("manager", r"Pref: UseNewGnssDeviceManager\s*=\s*([01])\b"),
            ("remote", r"#gdm,Device remote interface version,([0-9]{1,6})\b"),
            ("callback", r"#gdm,newGnssDevice callback,([0-9]{1,3})\b"),
            ("signal", r"^signal ([0-9]{1,3})\b"),
        ):
            m = re.search(pattern, text)
            if m:
                facts[key] = int(m[1])
        if "#gdd,createDevice,forcing gnssDevLibName" in text:
            facts["forcing"] = True
            if LIB in text:
                facts["hakios_path"] = True
        if "assertion failure" in text:
            facts["assertion"] = True
            if "GnssHalCommSpi.cpp:128:" in text and "in createIoPlugin" in text:
                facts["spi128"] = True
        details(text, facts)
        if facts:
            row = rows.setdefault(pid, {})
            for key, value in facts.items():
                if key in row and row[key] != value:
                    row["conflict"] = True
                row[key] = value


def live_events(log):
    # Console lines are not PID tagged. Never attach them to a particular gpsd.
    return {event for event, count in re.findall(
        r"\bhkgnss: (device|start|stop|waiting|pvtm-submit-gps) ([0-9]+)\b", log)
        if event != "device" or count == "1"}


def result(rows, complete, home=False, live=False, events=()):
    if any(row.get("assertion") and row.get("source") == "GpsdUtil.cpp"
           and row.get("line") == 83 and row.get("function") == "deviceVersionCheck"
           and not row.get("conflict") for row in rows.values()):
        return "device-version-check"
    if any(row.get("spi_lookup_failure") and row.get("spi128") and
           not row.get("conflict") for row in rows.values()):
        return "spi-service-lookup"
    for field in ("spi128", "assertion", "signal", "conflict"):
        if any(field in row for row in rows.values()):
            return field
    if len(rows) > 1:
        return "multiple-pids"
    row = next(iter(rows.values()), {})
    if home and live and complete and row.get("callback") == 1 and "device" in events and row.get("manager") == 1:
        return "device-observed-no-crash"
    if (not home or complete) and row.get("manager") == 0:
        return "preference-not-effective"
    if not complete or row.get("manager") != 1 or row.get("callback") != 1:
        return "inconclusive"
    if live and "device" not in events:
        return "device-unconfirmed"
    return "manager-1-no-observed-crash"


def monitor(trial, kit, image, work, home=False, live=False):
    events = set()
    rows = {}
    complete = False
    capture = trial["capture"]
    env = capture.__globals__.copy()
    inspect = env["inspect"]

    def guarded(log, fail):
        scan(log, rows)
        events.update(live_events(log))
        sample = inspect(log, fail)
        reason = result(rows, False, home, live, events)
        if reason != "inconclusive":
            raise trial["Stop"](reason)
        return sample

    env["inspect"] = guarded
    try:
        kit["load"](*image, work)
        FunctionType(capture.__code__, env)(kit, work, "manager", {})
        complete = True
    except trial["Stop"] as exc:
        raise SystemExit("STOP " + str(exc)) from None
    finally:
        print("请退出临时系统，程序不会自动关机。")
        if (work/"startup.log").exists() and not rows:
            startup = (work/"startup.log").read_text(encoding="utf8", errors="replace")
            scan(startup, rows)
            events.update(live_events(startup))
        status = result(rows, complete, home, live, events)
        dest = work.parent/(work.name.removeprefix("private-") + ".share.json")
        with dest.open("x", encoding="utf8") as out:
            json.dump(dict(outcome=status, completed=complete, gpsd=rows,
                           home=home, live=live, session_markers=sorted(events),
                           gps_fix="PENDING_DEVICE_TEST"), out, indent=2)
        print(status, dest.name)
    require(status in ("manager-1-no-observed-crash", "device-observed-no-crash"), status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--boot", action="store_true")
    parser.add_argument("--home", action="store_true", help="seed the candidate gpsd home in RAM")
    parser.add_argument("--live", action="store_true", help="enable gnss_live=1, may activate positioning")
    parser.add_argument("--review", metavar="YYYYMMDD-HHMMSS", help="read existing home-live logs offline")
    args = parser.parse_args()
    if args.review is not None:
        require(not (args.boot or args.live or args.home), "review is offline only")
        return review(ROOT, args.review)
    # Both home variants force the very same 2603 factory. gnss_live
    # affects the session, not the interface advertised to 23G90 gpsd.
    require(not (args.boot and args.home),
            "d6a0660 home forces 2603, incompatible with observed 23G90 gpsd local 2507. Offline only.")
    launcher = ROOT/"haotian_trial.py"
    require(launcher.is_file() and hashlib.sha256(launcher.read_bytes()).hexdigest() == TRIAL,
            "need original 04e3ee1 haotian_trial.py")
    trial = runpy.run_path(str(launcher))
    kit = trial["verify"]()
    with tempfile.TemporaryDirectory(prefix="manager-", dir=ROOT) as tmp:
        image = build(kit, Path(tmp), trial["VM"] + " applog_name=gpsd", args.home, args.live)
        if not args.boot:
            print("Offline build OK. No USB actions.")
            return
        tag = ("-home" if args.home else "") + ("-live" if args.live else "")
        work = ROOT/time.strftime("private-gps-manager" + tag + "-%Y%m%d-%H%M%S")
        work.mkdir()
        print("仅临时启动，静置，不开地图。如有发热或显示异常立即退出。", flush=True)
        monitor(trial, kit, image, work, args.home, args.live)


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    main()
