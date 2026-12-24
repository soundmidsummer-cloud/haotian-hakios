#!/usr/bin/env python3
"""Watch a phone's screen through a camera and log the boot's coloured stripes.

OpenDuet draws full-width stripes before HakiOS's loader takes over, and each colour means it got one
stage further:

    white   OpenDuet started
    blue    its MMU is on
    green   the payload is in place
    yellow  (the loader's own)

Android is not running while they are on screen, so `adb screencap` cannot see them: the only way is a
camera pointed at the phone. This script reads frames, decides which stripe colours are on screen, and
writes down when each first appeared -- so a boot that ends in a reset still leaves a record.

    python scripts/watch-screen.py --aim                 # is the phone in view? (one frame, a picture)
    python scripts/watch-screen.py --seconds 240         # watch, print, log
    python scripts/watch-screen.py --seconds 240 --roi x,y,w,h --record --out logs/screen

A colour is reported as present only when it covers whole ROWS (a band), not when a few pixels happen to
be that colour: a white wall or a blue jumper should not read as a stage reached.
"""
from __future__ import annotations

import argparse
import csv
import sys
import time
from pathlib import Path

try:
    import cv2
    import numpy as np
except ImportError:  # pragma: no cover - the message is the point
    sys.exit("watch-screen: needs opencv-python and numpy: python -m pip install --user opencv-python numpy")

# BGR, as OpenCV gives them. A pixel belongs to a colour when the channel that defines it is high and the
# others are low; white is all three high with no tint.
COLOURS = ("white", "blue", "green", "yellow")


def masks(frame_bgr: "np.ndarray") -> dict[str, "np.ndarray"]:
    b, g, r = cv2.split(frame_bgr.astype(np.int16))
    hi = np.maximum(np.maximum(r, g), b)
    lo = np.minimum(np.minimum(r, g), b)
    return {
        # bright and untinted
        "white": (lo >= 150) & ((hi - lo) <= 40),
        # blue wins by a margin over both others
        "blue": (b >= 115) & ((b - np.maximum(r, g)) >= 45),
        "green": (g >= 115) & ((g - np.maximum(r, b)) >= 45),
        # red and green up together, blue down
        "yellow": (np.minimum(r, g) >= 120) & (b <= 95),
    }


def bands(mask: "np.ndarray", width: int, min_frac: float, min_rows: int) -> list[tuple[int, int]]:
    """Runs of consecutive rows that the colour covers across at least MIN_FRAC of the width."""
    covered = (mask.sum(axis=1) >= width * min_frac)
    out: list[tuple[int, int]] = []
    start = None
    for y, on in enumerate(covered):
        if on and start is None:
            start = y
        elif not on and start is not None:
            if y - start >= min_rows:
                out.append((start, y - 1))
            start = None
    if start is not None and len(covered) - start >= min_rows:
        out.append((start, len(covered) - 1))
    return out


def selftest() -> int:
    """The detector against a frame this script draws: three stripes it must find, and traps it must not."""
    h, w = 240, 320
    frame = np.full((h, w, 3), 18, np.uint8)              # a dark screen

    def stripe(y0, y1, bgr):
        frame[y0:y1, :] = bgr

    stripe(10, 20, (255, 255, 255))                        # white
    stripe(120, 130, (255, 0, 0))                          # blue (BGR)
    stripe(220, 230, (0, 255, 0))                          # green (BGR)
    # traps: a small bright square (not full width), and a tinted one
    frame[60:75, 20:60] = (255, 255, 255)
    frame[170:180, 200:320] = (0, 200, 255)                # yellow, only half a row

    m = masks(frame)
    found = {c: bands(m[c], w, 0.60, 3) for c in COLOURS}
    expect = {"white": [(10, 19)], "blue": [(120, 129)], "green": [(220, 229)], "yellow": []}
    ok = True
    for c, want in expect.items():
        got = found[c]
        good = got == want
        ok = ok and good
        print(f"  {c:6s} want {want}  got {got}  {'ok' if good else 'WRONG'}")
    print("selftest:", "passed" if ok else "FAILED")
    return 0 if ok else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Watch a phone's screen for OpenDuet's stripe colours.")
    ap.add_argument("--camera", type=int, default=0, help="camera index (default 0)")
    ap.add_argument("--width", type=int, default=640)
    ap.add_argument("--height", type=int, default=480)
    ap.add_argument("--fps", type=float, default=10.0, help="frames a second to look at (default 10)")
    ap.add_argument("--seconds", type=float, default=240.0, help="how long to watch (default 240)")
    ap.add_argument("--roi", default="", help="only this part of the frame: x,y,w,h")
    ap.add_argument("--min-frac", type=float, default=0.60, help="row coverage a band needs (default 0.60)")
    ap.add_argument("--min-rows", type=int, default=3, help="rows a band needs (default 3)")
    ap.add_argument("--out", default="logs/screen", help="where the log, frames and recording go")
    ap.add_argument("--record", action="store_true", help="also record what the camera saw, as .avi")
    ap.add_argument("--aim", action="store_true", help="one frame, say what is in view, save a PNG, stop")
    ap.add_argument("--quiet", action="store_true", help="only the events, not every sample")
    ap.add_argument("--selftest", action="store_true",
                    help="check the detector against a synthetic frame, then stop (no camera needed)")
    args = ap.parse_args()

    if args.selftest:
        return selftest()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    cap = cv2.VideoCapture(args.camera, cv2.CAP_DSHOW) if sys.platform == "win32" else cv2.VideoCapture(args.camera)
    if not cap.isOpened():
        sys.exit(f"watch-screen: camera {args.camera} did not open")
    cap.set(cv2.CAP_PROP_FRAME_WIDTH, args.width)
    cap.set(cv2.CAP_PROP_FRAME_HEIGHT, args.height)

    roi = None
    if args.roi:
        try:
            x, y, w, h = (int(v) for v in args.roi.split(","))
        except ValueError:
            sys.exit("watch-screen: --roi wants x,y,w,h")
        if x < 0 or y < 0 or w <= 0 or h <= 0:
            sys.exit("watch-screen: --roi requires x>=0, y>=0, w>0, h>0")
        roi = (x, y, w, h)

    writer = None
    rows: list[tuple[float, dict[str, float], dict[str, int]]] = []
    first: dict[str, float] = {}
    shot: dict[str, Path] = {}
    t0 = time.monotonic()
    last_print = 0.0
    seen_any = False

    print(f"watching camera {args.camera} for {args.seconds:g}s; log in {out}/", flush=True)
    if args.aim:
        print("(--aim: one frame, then it stops)", flush=True)

    try:
        while True:
            now = time.monotonic()
            elapsed = now - t0
            if elapsed >= args.seconds:
                break
            ok, frame = cap.read()
            if not ok:
                time.sleep(0.05)
                continue
            if roi:
                x, y, w, h = roi
                frame = frame[y:y + h, x:x + w]
                if frame.size == 0:
                    sys.exit("watch-screen: --roi lies outside the captured camera frame")
            height, width = frame.shape[:2]

            m = masks(frame)
            frac = {c: float(m[c].mean()) for c in COLOURS}
            band = {c: bands(m[c], width, args.min_frac, args.min_rows) for c in COLOURS}
            rows.append((elapsed, frac, {c: len(band[c]) for c in COLOURS}))

            if args.record and writer is None:
                fourcc = cv2.VideoWriter_fourcc(*"MJPG")
                writer = cv2.VideoWriter(str(out / "run.avi"), fourcc, args.fps, (width, height))
            if writer is not None:
                writer.write(frame)

            for c in COLOURS:
                if band[c] and c not in first:
                    first[c] = elapsed
                    seen_any = True
                    top, bottom = band[c][0]
                    print(f"  [{elapsed:6.1f}s] {c.upper():6s} band rows {top}-{bottom} "
                          f"({bottom - top + 1} rows, {frac[c] * 100:.0f}% of the frame)", flush=True)
                    p = out / f"stripe-{c}-{time.strftime('%H%M%S')}.png"
                    cv2.imwrite(str(p), frame)
                    shot[c] = p
                elif not band[c] and c in first and args.quiet is False:
                    pass  # (a stripe that went away says the next stage may have started; the timeline has it)

            if not args.quiet and (now - last_print) >= 1.0:
                last_print = now
                line = "  ".join(f"{c[:1].upper()}{frac[c] * 100:5.1f}%" for c in COLOURS)
                print(f"  [{elapsed:6.1f}s] {line}", flush=True)

            if args.aim:
                p = out / "aim.png"
                cv2.imwrite(str(p), frame)
                h, w = frame.shape[:2]
                print(f"  frame saved: {p}   ({w}x{h})", flush=True)
                print(f"  if the phone is only part of it, crop: --roi x,y,{w // 2},{h // 2}", flush=True)
                print("  (a bright window or ceiling can read as white: the crop is what keeps it out)", flush=True)
                break

            # keep a steady rate: the camera is faster than we need
            slack = (1.0 / args.fps) - (time.monotonic() - now)
            if slack > 0:
                time.sleep(slack)
    except KeyboardInterrupt:
        print("\nstopped.", flush=True)
    finally:
        cap.release()
        if writer is not None:
            writer.release()

    # --- what happened -------------------------------------------------------------------------
    stamp = time.strftime("%Y%m%d-%H%M%S")
    if rows:
        with (out / f"watch-{stamp}.csv").open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(["seconds"] + [f"{c}_frac" for c in COLOURS] + [f"{c}_bands" for c in COLOURS])
            for elapsed, frac, nb in rows:
                w.writerow([f"{elapsed:.2f}"] + [f"{frac[c]:.4f}" for c in COLOURS] + [nb[c] for c in COLOURS])

    print()
    if not seen_any:
        print("no stripe colour was seen at all.")
        if args.aim:
            print("aim the camera at the phone's screen and run --aim again; the frame was saved above.")
        else:
            print("either the phone never drew one (OpenDuet did not start), or the camera was not on the")
            print("screen. Re-run with --aim, put the phone in view, then watch again.")
        return 2

    print("first seen, in the order they appeared:")
    for c, t in sorted(first.items(), key=lambda kv: kv[1]):
        print(f"  {c:6s} at {t:6.1f}s   ({shot[c].name})")
    missing = [c for c in COLOURS if c not in first]
    if missing:
        print(f"  never: {', '.join(missing)}")
        print()
        print("what that means for HakiOS, in order:")
        if "white" in missing:
            print("  no white  -> OpenDuet did not start: ABL did not hand over, or the image was refused")
        elif "blue" in missing:
            print("  no blue   -> OpenDuet started, its MMU setup failed")
        elif "green" in missing:
            print("  no green  -> OpenDuet started but the payload never landed (PAYLOAD_BASE / memory map)")
        else:
            print("  white, blue and green are there: the loader had its payload; the failure is after that")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
