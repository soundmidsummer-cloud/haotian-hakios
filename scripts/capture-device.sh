#!/usr/bin/env bash
# Capture everything docs/EVIDENCE.md rests on, from the phone, over ADB.
#
#   scripts/capture-device.sh                 # auto-detect the one device
#   scripts/capture-device.sh -s SERIAL       # pick one when several are plugged in
#
# Reads only. Writes into work/device/ (git-ignored: it holds the vendor's device tree).
# Nothing is flashed, nothing on the phone is modified.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/work/device"
SERIAL=""

while getopts "s:" opt; do
	case $opt in
		s) SERIAL=$OPTARG ;;
		*) echo "usage: $0 [-s SERIAL]" >&2; exit 2 ;;
	esac
done

command -v adb >/dev/null || { echo "adb not found" >&2; exit 1; }

if [ -z "$SERIAL" ]; then
	n=$(adb devices | tr -d '\r' | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')
	[ "$n" = "1" ] || { echo "expected exactly one device in 'adb devices', found $n; use -s" >&2; exit 1; }
	SERIAL=$(adb devices | tr -d '\r' | awk 'NR>1 && $2=="device" { print $1 }')
fi
A=(adb -s "$SERIAL")

mkdir -p "$OUT"
echo "device $SERIAL -> $OUT"

# --- H-01..H-04: identity, SoC, boot state, root ------------------------------------------------
{
	echo "# captured $(date -Iseconds) from $SERIAL"
	echo "## ro.product / ro.build"
	"${A[@]}" shell "getprop | grep -E '^\[ro\.(product|build|soc|board|hardware|boot)\.' | sort"
	echo
	echo "## uname"
	"${A[@]}" shell 'uname -a'
	echo
	echo "## /proc/bootconfig (authoritative boot state; getprop may be spoofed by PIF/tricky_store)"
	"${A[@]}" shell 'cat /proc/bootconfig'
	echo
	echo "## id"
	"${A[@]}" shell 'id'
} > "$OUT/props.txt" 2>&1
echo "  props.txt"

# --- H-05: the live device tree ----------------------------------------------------------------
# exec-out, not shell: a pty would translate the binary stream.
"${A[@]}" exec-out "cat /sys/firmware/fdt" > "$OUT/haotian.fdt"
python3 - "$OUT/haotian.fdt" <<'PY'
import struct, sys
p = sys.argv[1]
d = open(p, "rb").read()
magic, size = struct.unpack(">II", d[:8])
ok = magic == 0xD00DFEED and size == len(d)
print("  haotian.fdt  %d bytes  magic=0x%08x  totalsize %s  %s"
      % (len(d), magic, "matches" if ok else "MISMATCH", "OK" if ok else "CORRUPT"))
if not ok:
    sys.exit(1)
PY

# --- H-06..H-10, H-14..H-16: decompile the live tree when dtc is installed ---------------------
if command -v dtc >/dev/null 2>&1; then
	dtc -I dtb -O dts -o "$OUT/haotian.dts" "$OUT/haotian.fdt" 2>/dev/null || true
	echo "  haotian.dts"
elif [ -f "$ROOT/upstream/kernel/tools/devicetree.py" ]; then
	echo "  note: dtc not on PATH; run dtc -I dtb -O dts -o $OUT/haotian.dts $OUT/haotian.fdt before tools/boards.py compare"
fi

# --- H-11..H-13, H-17: display, as Android actually runs it -------------------------------------
{
	echo "## cmdline (panel choice)"
	"${A[@]}" shell 'cat /proc/cmdline' | tr ' ' '\n' | grep -iE 'dsi_display|panel|msm_drm' || true
	echo
	echo "## dmesg: the display mode actually set"
	"${A[@]}" shell 'dmesg' 2>/dev/null | grep -i dsi_display_set_mode | tail -6 || true
	echo
	echo "## wm size / density (logical, not the panel)"
	"${A[@]}" shell 'wm size; wm density'
} > "$OUT/display.txt" 2>&1
echo "  display.txt"

# --- input devices -----------------------------------------------------------------------------
"${A[@]}" shell 'getevent -pl' > "$OUT/input.txt" 2>&1 || true
echo "  input.txt"

# --- storage and slots -------------------------------------------------------------------------
{
	"${A[@]}" shell 'getprop ro.boot.slot_suffix'
	"${A[@]}" shell 'ls -l /dev/block/by-name/' | head -40
} > "$OUT/storage.txt" 2>&1
echo "  storage.txt"

echo
echo "next: tools need the tree as source --"
echo "  wsl -d Ubuntu-24.04 -- dtc -I dtb -O dts -o $OUT/haotian.dts $OUT/haotian.fdt"
echo "then compare the package against it (docs/EVIDENCE.md, V-01)."
