#!/usr/bin/env python3
"""Read O2 five-second driver statistics from verified local Windows logs. No USB."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import zipfile

# A per-device download can pin the original snapshot hashes here, outside git.
PRESET = {}
FIELDS = ("frames", "ms", "fps_floor", "driver_us_avg", "before_ready_us_avg",
          "beat_count", "beat_us_avg", "queue_held", "lost", "entry_late")
# IoLog uses hakios_tl's 192-byte array. Never require a newline or the lost tail.
# Match a complete delimiter after every number, including the final counter.
LEGACY = re.compile(
    rb"MiniIOMobileFramebuffer: (\d{1,10}) frames in (\d{1,14}) ms \((\d{1,10}) a second\), "
    rb"(\d{1,17}) us each in the driver, after (\d{1,17}) us waiting for the GPU and, "
    rb"(\d{1,10}) of them, (\d{1,17}) us for the next refresh"
    rb"(?:; (\d{1,10}) swaps waited(?: for the frame before, (\d{1,10}) gave up"
    rb"(?:; (\d{1,10}) swaps came a refresh late themselves)?)?)?")
COMPACT = re.compile(rb"o2 stats1 " + b" ".join([rb"(\d{1,17})"] * 11) + rb"\.")
ANCHOR = re.compile(rb"o2 cadence sec=(\d{1,10}) hz=120 taken=\d{1,10} estimated=\d{1,10} "
                    rb"dropped=\d{1,10} queue=\d{1,10} waits=\d{1,10} stale=\d{1,10} max_us=\d{1,17}\b")
FLIP = re.compile(rb"dpu_sm8750: (\d{1,20}) total hardware flips \((\d{1,20}) hw-scaled, (\d{1,20}) slow waits\)")


def parse(data, counts):
    """Yield only numeric rows. The previous closed bucket is a legacy key, not a time."""
    counts["legacy_prefixes"] += data.count(b" us each in the driver, after ")
    counts["compact_prefixes"] += data.count(b"o2 stats1 ")
    anchors = iter(ANCHOR.finditer(data))
    nxt = next(anchors, None)
    prior = None
    for pattern in (LEGACY, COMPACT):
        for match in pattern.finditer(data):
            values = [None if v is None else int(v) for v in match.groups()]
            if pattern is LEGACY:
                while nxt and nxt.start() < match.start():
                    prior = int(nxt[1])
                    nxt = next(anchors, None)
                if prior is None:
                    counts["unanchored"] += 1
                    continue
                key = ("prev_cadence_sec", prior)
            else:
                key = ("window_start_us", values.pop(0))
            frames, ms, fps = values[:3]
            if (not frames or ms < 5000 or not frames * 1000 // (ms + 1) <= fps <= frames * 1000 // ms
                    or any(v is not None and v > 0xffffffff for v in (frames, values[5], *values[7:]))):
                counts["inconsistent"] += 1
                continue
            yield key, dict(zip(FIELDS, values))


def aggregate(rows):
    if not rows:
        return None
    total = sum(r["frames"] for r in rows)
    out = {"windows": len(rows), "frames": total}
    for k in ("driver_us_avg", "before_ready_us_avg"):
        out[k] = round(sum(r[k] * r["frames"] for r in rows) / total, 2)
    for k in ("queue_held", "lost", "entry_late"):
        seen = [r[k] for r in rows if r[k] is not None]
        out[k + "_windows"] = len(seen)
        out[k] = sum(seen) if len(seen) == len(rows) else None
    return out


def read(folder, hashes):
    counts = Counter()
    table, excluded = {}, set()
    hw = None
    raw = folder / "raw"
    if folder.is_symlink() or raw.is_symlink():
        raise ValueError("linked directory")
    for name, digest in hashes.items():
        if not re.fullmatch(r"[0-9]{4,6}-[a-z]{1,12}", name) or not re.fullmatch("[a-f0-9]{64}", digest):
            raise ValueError("invalid manifest")
        path = raw / (name + ".log")
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 256 << 20:
                counts["unavailable"] += 1
                continue
            data = path.read_bytes()
        except OSError:
            counts["unavailable"] += 1
            continue
        if hashlib.sha256(data).hexdigest() != digest:
            counts["hash_mismatch"] += 1
            continue
        counts["verified"] += 1
        for key, row in parse(data, counts):
            old = table.setdefault(key, row)
            for k, v in row.items():
                if old[k] is None:
                    old[k] = v
                elif v is not None and old[k] != v:
                    excluded.add(key)
        for m in FLIP.finditer(data):
            item = tuple(map(int, m.groups()))
            if hw is None or item[0] > hw[0]:
                hw = item
    rows = [{k[0]: k[1], **r} for k, r in sorted(table.items()) if k not in excluded]
    high = [r for r in rows if r["fps_floor"] >= 90]
    return {"snapshot_counts": dict(counts), "conflicts_excluded": len(excluded),
            "state": "RECORDED" if rows else "NO_USABLE_WINDOWS",
            "windows": len(rows), "all": aggregate(rows), "ge90": aggregate(high),
            "last_flip_counters": hw, "rows": rows}


def manifest(path):
    folder = path.name.removesuffix(".share.zip")
    match = re.fullmatch(r"private-\d{8}-\d{6}-(sync|wake|control|ladder)", folder)
    if not match or not path.name.endswith(".share.zip") or path.is_symlink():
        raise ValueError("expected a local O2 share ZIP")
    with zipfile.ZipFile(path) as z:
        if (len(z.namelist()) > 500 or len(z.namelist()) != len(set(z.namelist())) or
                sum(i.file_size for i in z.infolist()) > 96 << 20):
            raise ValueError("invalid ZIP")
        mode = match[1]
        if json.loads(z.read("session.json"))["mode"] != mode:
            raise ValueError("wrong mode")
        hashes = {n[:-5]: json.loads(z.read(n))["log_sha256"] for n in z.namelist()
                  if re.fullmatch(r"[0-9]{4,6}-[a-z]{1,12}\.json", n)}
    if not hashes:
        raise ValueError("no hashes")
    return mode, path.with_name(folder), hashes


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("share", type=Path, nargs="*", help="original .share.zip next to its private-* folder")
    files = cli.parse_args().share
    if files:
        jobs = [manifest(p) for p in files]
    else:
        jobs = []
        for mode, (folder, hashes) in PRESET.items():
            parent = Path.cwd() if Path(folder).is_dir() else Path(__file__).resolve().parent
            jobs.append((mode, parent / folder, hashes))
    if not jobs:
        cli.error("specify the original sync/wake/control/ladder .share.zip")
    print("只读取通过 SHA256 校验的旧快照，不连接手机。缺失字段保留为 null。")
    result = {"schema": 2, "sessions": [], "continuous_120": "NOT_VERIFIED", "distinct_pixels": "PENDING_DEVICE_TEST"}
    for mode, folder, hashes in jobs:
        record = read(folder, hashes)
        result["sessions"].append({"mode": mode, **record})
        n = record["snapshot_counts"]
        print(mode, "校验通过", n.get("verified", 0), "/", len(hashes), "去重窗口", record["windows"],
              "冲突排除", record["conflicts_excluded"])
        for label, summary in (("全部", record["all"]), ("每秒至少 90 次", record["ge90"])):
            if not summary:
                print(" ", label, "无可用窗口")
                continue
            print(" ", label, "窗口", summary["windows"], "帧", summary["frames"],
                  "准备平均 µs", summary["before_ready_us_avg"], "驱动绘制平均 µs", summary["driver_us_avg"])
            for k, caption in (("queue_held", "入队遇忙"), ("lost", "放弃"), ("entry_late", "入口长间隔")):
                print("   ", caption, summary[k] if summary[k] is not None else "缺失或不全",
                      "覆盖窗口", summary[k + "_windows"], "/", summary["windows"])
    for i in range(1, 1000):
        dest = Path(f"o2-existing-v2-{i:03d}.share.json")
        try:
            with dest.open("x", encoding="utf-8") as f:
                json.dump(result, f, indent=2)
        except FileExistsError:
            continue
        print("仅输出固定标签与数值", dest.name)
        return
    raise SystemExit("输出文件已存在，未覆盖。")


if __name__ == "__main__":
    main()
