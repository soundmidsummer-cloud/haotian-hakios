"""Isolated d6a0660 GNSS receiver trial. Offline unless --boot is explicit."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import sys
import tempfile
import time
import zipfile

ROOT = Path(__file__).resolve().parent
PIN = "840cf8ea52509ff48085c7decd414209cfa10a4bf0e7f82a2837d876d0e5b3b6"
FLAGS = "scmi_prime_mhz=3513 init_hold_early=1 gnss_probe=1"
HOLD = "init_hold_early: staying here, the console above is the record"
BEGIN = "loc: probe begin 120s"
START = "loc: a session is asked for: started"
ON = "loc: the GNSS engine is ON"
OFF = "loc: the GNSS engine is off"
STOP = "loc: stop request sent"
END = re.compile(r"loc: probe end reports=(\d+) fixes=(\d+)\b")
REPORT = re.compile(r"loc: position report (\d+): session status (\d+), (A POSITION|no position), "
                    r"(\d+) satellites, technology ((?:0x)?[0-9a-f]+) \((\d+) with a position\)")
SKY = re.compile(r"loc: satellites \d+: \d+ listed, (\d+) heard, (\d+) tracked,")


START_FAIL = "loc: a session is asked for: the request could not be sent"
STOP_FAIL = "loc: stop request failed"
DENIAL = re.compile(r"loc: a request was refused: QMI error (-?[0-9]{1,5})\b")
MODE = re.compile(r"loc: standalone operation: (set|REFUSED) \(status (-?[0-9]{1,10})\)")
XTRA = re.compile(r"loc: XTRA the receiver has: from [0-9]+ \(s since 1970\) for ([0-9]{1,10}) hours \(status (-?[0-9]{1,10})\)")
UNKNOWN_ENGINE = "loc: the GNSS engine is ?"


QMI = re.compile(r"loc: qmi txn=([0-9]{1,5}) msg=([0-9]{1,5}) result=(-?[0-9]{1,5}) error=(-?[0-9]{1,10})\b")
NAMES = {59: "get-engine-lock", 33: "register", 74: "mode", 34: "start", 35: "stop", 54: "xtra-source", 55: "xtra-validity",
         56: "time", 57: "position", 167: "xtra-part"}


def transactions(observations):
    pairs = {}
    for txn, msg, result, error in observations.get("qmi", []):
        pair = pairs.setdefault((txn, msg), dict(txn=txn, msg=msg, request=NAMES.get(msg, "other")))
        if result == -1:
            if "send" in pair:
                pair["conflict"] = True
            pair["send"] = error
        else:
            pair.setdefault("responses", []).append(dict(result=result, error=error))
            if "result" in pair:
                pair["conflict"] = True
            pair.update(result=result, error=error)
    for pair in pairs.values():
        if pair.get("conflict") or not 0 < pair["txn"] <= 65535:
            state = "ambiguous"
            pair.pop("result", None)
            pair.pop("error", None)
        elif "send" not in pair:
            state = "unpaired-response"
        elif pair["send"]:
            state = "send-failed"
        elif "result" not in pair:
            state = "no-response-seen"
        elif pair["result"] == 1:
            state = "refused"
        elif pair["result"] or pair["error"]:
            state = "unexpected-result"
        else:
            state = "ack"
        pair["state"] = state
    return list(pairs.values())


def observe(log, observations):
    """Preserve numeric evidence even if the console ring wraps. No raw lines."""
    def record(group, value):
        items = observations.setdefault(group, [])
        if value not in items:
            if len(items) >= 32:
                observations["truncated"] = True
            else:
                items.append(value)

    for status, kind in re.findall(r"loc: lock query status=([0-9]{1,10}) type=([0-9]{1,10})\b", log):
        record("engine_lock", dict(status=int(status), type=int(kind)))
    for fields in QMI.findall(log):
        record("qmi", list(map(int, fields)))
    before, begin, window = log.partition(BEGIN)
    if not begin:
        # Cannot infer whether we are before BEGIN or have lost that line.
        sections = [("unscoped", before)]
    else:
        end = END.search(window)
        sections = [("before", before), ("active", window[:end.start()] if end else window)]
        if end:
            sections.append(("after", window[end.end():]))
    for phase, text in sections:
        for code in DENIAL.findall(text):
            if int(code):
                record("qmi_errors", dict(phase=phase, code=int(code)))
        for event, marker in (("start-send-failed", START_FAIL), ("stop-send-failed", STOP_FAIL),
                              ("engine-unknown", UNKNOWN_ENGINE), ("engine-on", ON), ("engine-off", OFF)):
            if marker in text:
                record("events", dict(phase=phase, event=event))
        for result, status in MODE.findall(text):
            record("mode", dict(phase=phase, accepted=result == "set", status=int(status)))
        for hours, status in XTRA.findall(text):
            record("xtra", dict(hours=int(hours), status=int(status)))
        for p in REPORT.finditer(text):
            record("positions", dict(phase=phase, report=int(p[1]), status=int(p[2]),
                                     valid=p[3] == "A POSITION", satellites=int(p[4]),
                                     technology=int(p[5], 16), cumulative_fixes=int(p[6])))
        for heard, tracked in SKY.findall(text):
            if phase == "active":
                for key, val in (("peak_heard", heard), ("peak_tracked", tracked)):
                    observations[key] = max(observations.get(key, 0), int(val))


def diagnosis(observations):
    """Separate the position-session reason from the independent policy query."""
    pairs = transactions(observations)
    lock = observations.get("engine_lock", [])
    reads = [p for p in pairs if p["msg"] == 59]
    policy = "unknown"
    if (len(reads) == 1 and reads[0]["state"] == "ack" and len(lock) == 1
            and lock[0]["status"] == 0):
        policy = {1: "none", 2: "mobile-initiated", 3: "mobile-terminated", 4: "all"}.get(lock[0]["type"], "unknown")
    positions = [p for p in observations.get("positions", []) if p["phase"] == "active"]
    locked = any(p["status"] == 7 and not p["valid"] for p in positions)
    return dict(lock_policy=policy, session_engine_locked=locked)


def session_summary(observations):
    """Separate local submission, remote status and policy. Never infer engine ON."""
    pairs = transactions(observations)
    starts = [p for p in pairs if p["msg"] == 34]
    queries = [p for p in pairs if p["msg"] == 59]
    start = "not-observed" if not starts else "multiple"
    if len(starts) == 1:
        p = starts[0]
        start = p["state"]
        replies = p.get("responses", [])
        sends = [r for r in observations["qmi"] if r[:3] == [p["txn"], 34, -1]]
        if (start == "ambiguous" and 0 < p["txn"] <= 65535 and len(sends) == 1
                and p.get("send") == 0 and len(replies) > 1
                and all(r["result"] == 1 for r in replies)):
            start = "all-responses-failed"
    query = "not-observed" if not queries else "multiple"
    if len(queries) == 1:
        query = queries[0]["state"]
        if query == "ack":
            if not observations.get("engine_lock"):
                query = "ack-without-observed-indication"
            elif diagnosis(observations)["lock_policy"] == "unknown":
                query = "ack-without-usable-policy"
            else:
                query = "policy-observed"
    if observations.get("truncated"):
        return dict(start="incomplete", lock_query="incomplete")
    return dict(start=start, lock_query=query)


def request_failure(observations):
    # Phase is reception order, never a claim about the refused message ID.
    if diagnosis(observations)["session_engine_locked"]:
        return "session-engine-locked"
    errors = {e["event"] for e in observations.get("events", [])
              if e["phase"] in ("active", "after") and e["event"].endswith("-failed")}
    if any(e["phase"] in ("active", "after") for e in observations.get("qmi_errors", [])):
        errors.add("qmi-refusal")
    if any(e["phase"] in ("active", "after") and not e["accepted"] for e in observations.get("mode", [])):
        errors.add("standalone-refused")
    for pair in transactions(observations):
        if any(r["result"] == 1 for r in pair.get("responses", [])):
            errors.add("qmi-refusal")
        elif pair["state"] == "send-failed":
            errors.add("qmi-send-failed")
    if observations.get("truncated"):
        return "diagnostic-overflow"
    if len(errors) > 1:
        return "multiple-request-errors"
    return next(iter(errors), None)


def flags(diag):
    return FLAGS + (" gnss_qmi_diag=1 gnss_lock_read=1" if diag else "")


def validate(line, baseline, diag=False):
    keys = [t.partition("=")[0] for t in line.split()]
    if (line != baseline+" "+flags(diag) or "gnss_qmi_diag" in baseline or "gnss_lock_read" in baseline or len(keys) != len(set(keys))
            or set(keys) & {"gnss_live", "var_apfs", "var_store", "ufs_write", "init_hold", "boot_log"}
            or "modem_sm8750=1" not in line.split()):
        raise ValueError("profile-mismatch")


def evidence(log, observations=None, diag=False):
    if observations is None:
        observations = {}
    observe(log, observations)
    # Use a single ordered snapshot. Never add counts across ring-buffer reads.
    row = dict(hold=HOLD in log, begin=False, started=False, engine_on=False,
               ended=False, stop_sent=False, engine_off=False, satellite_report=False)
    if re.search(r"\b(?:gpsd|locationd|SpringBoard|backboardd)\[\d+|hkgnss: device", log):
        return row, "unexpected-userspace"
    if re.search(r"=== \d+ checks, [1-9]\d* failed ===", log):
        return row, "init-check-failed"
    if log.count(BEGIN) > 1 or len(END.findall(log)) > 1:
        return row, "multiple-probes"
    if BEGIN not in log:
        return row, "missing-begin"
    row["begin"] = True
    window = log.split(BEGIN, 1)[1]
    end = END.search(window)
    body = window[:end.start()] if end else window
    row["started"] = START in body
    row["engine_on"] = ON in body
    sky = SKY.findall(body)
    if sky:
        row.update(peak_heard=max(int(x) for x, _ in sky), peak_tracked=max(int(y) for _, y in sky))
    points = list(REPORT.finditer(body))
    row["position_lines"] = len(points)
    if row["started"] and row["engine_on"]:
        ready = max(body.index(START), body.index(ON))
        row["satellite_report"] = any(
            p.start() > ready and 0 < int(p[1]) and p[2] in ("0", "1") and p[3] == "A POSITION"
            and int(p[4]) > 0 and int(p[5], 16) & 1 and int(p[6]) > 0 for p in points)
    if not end:
        return row, "missing-end"
    total, fixes = map(int, end.groups())
    row.update(ended=True, reports=total, fixes=fixes)
    tail = window[end.end():]
    row["stop_sent"] = STOP in tail
    row["engine_off"] = STOP in tail and OFF in tail.split(STOP, 1)[1] and ON not in tail
    if (fixes > total or any(int(p[1]) > total or int(p[6]) > fixes or int(p[6]) > int(p[1]) for p in points)):
        return row, "inconsistent-counts"
    failure = request_failure(observations)
    if failure:
        return row, failure
    if (not row["hold"] or body.count(START) != 1 or not row["engine_on"]
            or OFF in body or STOP in body or START in tail or tail.count(STOP) != 1):
        return row, "incomplete-lifecycle"
    if not row["engine_off"]:
        return row, "shutdown-unconfirmed"
    if not points:
        return row, "no-position-report"
    if not row["satellite_report"]:
        return row, "no-confirmed-satellite-position"
    if diag:
        pairs = transactions(observations)
        if (any(p["state"] != "ack" for p in pairs) or
                any(sum(p["msg"] == msg for p in pairs) != 1 for msg in (33, 74, 34, 35))):
            return row, "qmi-incomplete"
    return row, "receiver-only-confirmed"


def capture(trial, kit, tmp, report):
    fail = runpy.run_path(str(ROOT/"scripts"/"collect-power.py"))["FAIL"]
    start = time.monotonic()
    previous = None
    stop_seen = None
    observations = report.setdefault("observations", {})
    for i in range(40):
        if i:
            time.sleep(5)
            log = kit["shell"]("log")
        else:
            log = (tmp/"startup.log").read_text(encoding="utf8", errors="replace")
        row, reason = evidence(log, observations, "kernel_sha256" in report)
        report["transactions"] = transactions(observations)
        report["diagnosis"] = diagnosis(observations)
        report["session_summary"] = session_summary(observations)
        report["receiver"] = row
        stamp, temp, _ = trial["inspect"](log, fail)
        now = time.monotonic()
        elapsed = int(now-start)
        if previous and not (0 < stamp-previous[1] <= 12 and now-previous[0] <= 12):
            raise trial["Stop"]("stale-or-gap")
        previous = now, stamp
        report["elapsed_s"] = elapsed
        print(f"{elapsed}s TSENS={temp} C hold={row['hold']} probe={row['begin']} end={row['ended']}", flush=True)
        if reason in ("unexpected-userspace", "multiple-probes", "inconsistent-counts", "init-check-failed"):
            raise trial["Stop"](reason)
        if elapsed >= 45 and not row["hold"]:
            raise trial["Stop"]("hold-unconfirmed")
        if row["ended"] and row["engine_off"] and row["hold"] and reason != "qmi-incomplete":
            return reason
        if row["stop_sent"] and stop_seen is None:
            stop_seen = now
        # Do not spend another minute at the console after a failed request
        # if ON was never seen. This timeout is NOT engine-off evidence.
        if (stop_seen is not None and now-stop_seen >= 15 and request_failure(observations)
                and not any(e["event"] == "engine-on" for e in observations.get("events", []))):
            return request_failure(observations)
        if elapsed >= 180:
            return reason
    raise trial["Stop"]("incomplete")


def replace_kernel(built, digest):
    from pack_boot_payload import xnup_pack, xnup_parse
    path, line, _, disk = built
    data = (ROOT/"gnss-kernel"/"mach.development.bcm2837").read_bytes()
    if hashlib.sha256(data).hexdigest() != digest or b"loc: lock query status=" not in data or b"loc: qmi txn=" not in data or BEGIN.encode() not in data:
        raise SystemExit("STOP wrong GNSS kernel")
    nodes = xnup_parse(path.read_bytes())
    if nodes[-1] != ("cmdline", line.encode()+b"\0") or [n for n, _ in nodes].count("kernel") != 1:
        raise SystemExit("STOP unexpected payload")
    nodes = [(n, data if n == "kernel" else b) for n, b in nodes]
    payload = xnup_pack(nodes[:-1], line)
    if len(payload) > 0x3fff000 or xnup_parse(payload) != nodes:
        raise SystemExit("STOP GNSS payload size or verification failed")
    path.write_bytes(payload)
    print("Final diagnostic XNUP SHA256", hashlib.sha256(payload).hexdigest(), flush=True)
    return path, line, len(data), disk


def main(kernel_pin=None):
    diag = kernel_pin is not None
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--log", type=Path, help="offline summary from a separately saved plain-text console log")
    mode.add_argument("--boot", action="store_true", help="temporary kernel-only receiver test, no desktop")
    args = parser.parse_args()
    if args.log:
        if args.log.suffix.lower() == ".json" or not args.log.is_file() or args.log.stat().st_size > 32 << 20:
            raise SystemExit("STOP need a plain-text console log, not an old JSON summary")
        log = args.log.read_text(encoding="utf8", errors="replace")
        if BEGIN not in log:
            raise SystemExit("STOP missing probe begin")
        details = {}
        row, reason = evidence(log, details, diag)
        print(json.dumps(dict(schema=5, session_summary=session_summary(details), diagnosis=diagnosis(details), transactions=transactions(details), source="offline-log", receiver=row, observations=details,
                              outcome=reason, gpsd="not-tested", gps_fix="PENDING_DEVICE_TEST"), indent=2))
        return
    helper = ROOT/"haotian_trial.py"
    if hashlib.sha256(helper.read_bytes()).hexdigest() != PIN:
        raise SystemExit("STOP wrong haotian_trial.py")
    trial = runpy.run_path(str(helper))
    kit = trial["verify"]()
    with zipfile.ZipFile(ROOT/"root.zip") as z:
        if HOLD.encode() not in z.read("sbin/launchd"):
            raise SystemExit("STOP missing init hold")
    if BEGIN.encode() not in (ROOT/"mach.development.bcm2837").read_bytes():
        raise SystemExit("STOP missing receiver probe")
    kit["PROFILES"]["receiver"] = flags(diag)
    with tempfile.TemporaryDirectory(prefix="receiver-", dir=ROOT) as name:
        tmp = Path(name)
        built = kit["build"](tmp, "receiver")
        baseline = (ROOT/"baseline.txt").read_text().strip()
        if (ROOT/"sensors-dump").exists():
            baseline = baseline.replace(" sensors=1 ", " sensors=1 bl_auto=1 ")
        validate(built[1], baseline, diag)
        if diag:
            built = replace_kernel(built, kernel_pin)
        if not args.boot:
            print("Offline build OK. No USB actions.")
            return
        print("仅测试卫星接收器，不进入桌面。全程看护，STOP 或结束后手动长按电源键重启。", flush=True)
        report = dict(schema=5, outcome="interrupted", gpsd="not-tested", gps_fix="PENDING_DEVICE_TEST")
        if diag:
            report["kernel_sha256"] = kernel_pin
        dest = ROOT/time.strftime("gps-receiver-%Y%m%d-%H%M%S.share.json")
        with dest.open("x", encoding="utf8") as out:
            try:
                kit["load"](*built, tmp)
                report["outcome"] = capture(trial, kit, tmp, report)
            except trial["Stop"] as exc:
                report["outcome"] = str(exc)
            finally:
                print("立即手动重启退出临时系统。监控结束不会自动关机。", flush=True)
                json.dump(report, out, indent=2)
                print(report["outcome"], dest.name)
        if report["outcome"] != "receiver-only-confirmed":
            raise SystemExit("STOP")


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    main()
