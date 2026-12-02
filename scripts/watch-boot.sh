#!/usr/bin/env bash
# Watch the phone's screen and boot into HakiOS, in one command: the camera starts first, so the
# stripes are recorded from the very first one.
#
#   scripts/watch-boot.sh                 # 240 s of watching, boot with --secs 180
#   scripts/watch-boot.sh --roi 200,120,400,300
#   scripts/watch-boot.sh --seconds 300 -- --secs 240
#
# Everything after `--` goes to `opencore boot`. The camera must be pointed at the phone's screen:
# Android is not running during the boot, so this is the only way to see it.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WATCH_SECONDS=240
BOOT_ARGS=(--secs 180)
ROI=""

while [ $# -gt 0 ]; do
	case "$1" in
		--seconds) WATCH_SECONDS=$2; shift 2 ;;
		--roi)     ROI=$2; shift 2 ;;
		--)        shift; BOOT_ARGS=("$@"); break ;;
		*)         echo "usage: $0 [--seconds N] [--roi x,y,w,h] [-- BOOT ARGS...]" >&2; exit 2 ;;
	esac
done

command -v python >/dev/null || command -v python3 >/dev/null || { echo "python not found" >&2; exit 1; }
PY=$(command -v python3 || command -v python)
[ -d "$ROOT/upstream/bootloader" ] || { echo "no opencore checkout (scripts/sync-upstream.sh)" >&2; exit 1; }

mkdir -p "$ROOT/logs/screen"
LOG="$ROOT/logs/screen/watch-$(date +%Y%m%d-%H%M%S).txt"

WATCH_ARGS=(--seconds "$WATCH_SECONDS" --out "$ROOT/logs/screen")
[ -n "$ROI" ] && WATCH_ARGS+=(--roi "$ROI")

echo "watching for ${WATCH_SECONDS}s; the phone's screen has to be in the camera"
"$PY" "$ROOT/scripts/watch-screen.py" "${WATCH_ARGS[@]}" 2>&1 | tee "$LOG" &
WATCHER=$!

sleep 3        # let the camera settle before the phone restarts
echo "booting..."
( cd "$ROOT/upstream/bootloader" && echo y | "$PY" -m Platform.OpenCore boot out/haotian/EFI "${BOOT_ARGS[@]}" )

echo "waiting for the watcher to finish (it stops after ${WATCH_SECONDS}s)..."
wait "$WATCHER" || true

echo
echo "record: $LOG"
if ls "$ROOT"/logs/screen/stripe-*.png >/dev/null 2>&1; then
	echo "stripes seen (frames kept next to the log):"
	ls -1 "$ROOT"/logs/screen/stripe-*.png | sed 's|^|  |'
else
	echo "no stripe was seen. Point the camera at the phone, check with:"
	echo "  python scripts/watch-screen.py --aim"
fi
