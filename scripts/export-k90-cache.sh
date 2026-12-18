#!/usr/bin/env bash
# Export the four AnnibaleMetal shader cache directories from a REDMI K90 (annibale / SM8750)
# into a host directory, ready for scripts/collect-annibale-cache.sh.
#
#   scripts/export-k90-cache.sh --k90auto REPO --round ROUND_DIR [--out DIR]
#   scripts/export-k90-cache.sh --adb [SERIAL] [--out DIR]
#
# Transports:
#   --k90auto REPO   K90's own harness (hackios-redmi-k90-annibale): REPO/tools/k90auto/rsh.py
#                    lists each directory ("ls") and fetch.py copies each file off the running
#                    HakiOS (outbox or annsh cat). ROUND_DIR is a round directory of run-auto.py
#                    or "-" for a HakiOS that is running with no run-auto (run/reboot.json
#                    left=running-held or a directly booted device).
#   --adb [SERIAL]   A device whose adb shell can read /private/var/db/annibale-* (e.g. K90 in
#                    Android with root access to the HakiOS data volume, or a HakiOS build that
#                    ships adbd). K90's stock HakiOS has no adbd: use --k90auto there.
#
# The export directory mirrors the device layout:
#   DIR/annibale-pipeharvest/<prog>.harvest, DIR/annibale-aircache/*.air,
#   DIR/annibale-ir3cache/<UUID>/mesa_shader_cache/..., DIR/annibale-nircache/...
# Then: scripts/collect-annibale-cache.sh --from DIR --out work/haotian-shader-cache
#
# Nothing here writes to the phone.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODE=""
REPO=""
ROUND=""
SERIAL=""
OUT="$ROOT/work/tmp/k90-cache-export"
NAMES="annibale-pipeharvest annibale-aircache annibale-ir3cache annibale-nircache"

usage() {
	cat <<'EOF'
Usage: scripts/export-k90-cache.sh --k90auto REPO --round ROUND_DIR [--out DIR]
       scripts/export-k90-cache.sh --adb [SERIAL] [--out DIR]

  --k90auto REPO  Path to a hackios-redmi-k90-annibale checkout (uses tools/k90auto/rsh.py,
                  fetch.py); requires --round
  --round DIR     run-auto.py round directory, or "-" for a HakiOS running without run-auto
  --adb [SERIAL]  Export over adb from a device whose shell can read /private/var/db/annibale-*
                  (SERIAL optional when exactly one device is attached)
  --out DIR       Export directory (default: work/tmp/k90-cache-export; must be absent or empty)
  -h, --help      Show this help

Exports: annibale-pipeharvest, annibale-aircache, annibale-ir3cache, annibale-nircache.
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--k90auto) [ $# -ge 2 ] || { echo "export-k90-cache.sh: --k90auto requires a value" >&2; exit 2; }; MODE=k90auto; REPO="$2"; shift 2 ;;
		--round) [ $# -ge 2 ] || { echo "export-k90-cache.sh: --round requires a value" >&2; exit 2; }; ROUND="$2"; shift 2 ;;
		--adb) MODE=adb; shift; if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then SERIAL="$1"; shift; fi ;;
		--out) [ $# -ge 2 ] || { echo "export-k90-cache.sh: --out requires a value" >&2; exit 2; }; OUT="$2"; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "export-k90-cache.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

[ -n "$MODE" ] || { echo "export-k90-cache.sh: pass --k90auto REPO --round DIR or --adb [SERIAL]" >&2; usage >&2; exit 2; }
PY=$(command -v python3 || command -v python || true)
[ -n "$PY" ] || { echo "export-k90-cache.sh: python3 is required" >&2; exit 1; }

if [ -e "$OUT" ] && [ -n "$(ls -A "$OUT" 2>/dev/null || true)" ]; then
	echo "export-k90-cache.sh: $OUT exists and is not empty; remove it first" >&2
	exit 2
fi
mkdir -p "$OUT"

if [ "$MODE" = "k90auto" ]; then
	[ -n "$REPO" ] || { echo "export-k90-cache.sh: --k90auto needs the K90 repo path" >&2; exit 2; }
	[ -n "$ROUND" ] || { echo "export-k90-cache.sh: --k90auto needs --round DIR (or -)" >&2; exit 2; }
	[ -f "$REPO/tools/k90auto/rsh.py" ] || { echo "export-k90-cache.sh: $REPO/tools/k90auto/rsh.py not found" >&2; exit 2; }
	[ -f "$REPO/tools/k90auto/fetch.py" ] || { echo "export-k90-cache.sh: $REPO/tools/k90auto/fetch.py not found" >&2; exit 2; }

	"$PY" - "$REPO" "$ROUND" "$OUT" "$NAMES" <<'PY'
import pathlib, re, subprocess, sys

repo, rnd, out = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3])
names = sys.argv[4].split()
rsh = repo / "tools/k90auto/rsh.py"
fetch = repo / "tools/k90auto/fetch.py"
LINE = re.compile(r"^([dfl])\s+(\d+)\s+(.+)$")

def ls(dev_path):
    p = subprocess.run([sys.executable, str(rsh), rnd, "ls", dev_path], capture_output=True, text=True)
    text = (p.stdout or "") + (p.stderr or "")
    if p.returncode != 0:
        if "No such file or directory" in text:
            return None
        sys.exit("export: rsh ls %s failed (exit %d): %s" % (dev_path, p.returncode, text.strip()[:400]))
    entries = []
    for line in p.stdout.splitlines():
        m = LINE.match(line.strip())
        if m:
            entries.append((m.group(1), m.group(3)))
    return entries

def walk(dev_path, rel, cache):
    entries = ls(dev_path)
    if entries is None:
        return False
    for kind, name in entries:
        if name in (".", ".."):
            continue
        if any(c.isspace() for c in name):
            sys.exit("export: unsupported file name with whitespace under %s: %r" % (dev_path, name))
        child_dev = dev_path + "/" + name
        child_rel = (rel + "/" + name) if rel else name
        if kind == "d":
            walk(child_dev, child_rel, cache)
        elif kind == "l":
            print("export: skipping symlink %s" % child_dev, file=sys.stderr)
        elif kind == "f":
            dst = out / cache / child_rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            r = subprocess.run([sys.executable, str(fetch), rnd, child_dev, str(dst)])
            if r.returncode != 0:
                sys.exit("export: fetch %s failed (exit %d)" % (child_dev, r.returncode))
    return True

count = 0
for cache in names:
    if walk("/private/var/db/" + cache, "", cache):
        n = sum(1 for p in (out / cache).rglob("*") if p.is_file()) if (out / cache).is_dir() else 0
        count += n
        print("export: %s: %d files" % (cache, n))
if count == 0:
    sys.exit("export: no annibale cache directory found under /private/var/db on the device")
print("export: %d files into %s" % (count, out))
PY
else
	ADB=${ADB:-adb}
	command -v "$ADB" >/dev/null 2>&1 || { echo "export-k90-cache.sh: adb not found (ADB=$ADB)" >&2; exit 1; }
	if [ -z "$SERIAL" ]; then
		SERIAL=$("$ADB" devices | awk 'NR > 1 && $2 == "device" { print $1; exit }')
	fi
	[ -n "$SERIAL" ] || { echo "export-k90-cache.sh: no adb device in 'device' state (run 'adb devices')" >&2; exit 1; }
	model=$("$ADB" -s "$SERIAL" shell getprop ro.product.model 2>/dev/null | tr -d '\r' || true)
	codename=$("$ADB" -s "$SERIAL" shell getprop ro.product.device 2>/dev/null | tr -d '\r' || true)
	echo "export: adb device $SERIAL model='$model' device='$codename'"
	case "$model $codename" in
		*K90*|*k90*|*annibale*|*Annibale*) ;;
		*) echo "export-k90-cache.sh: warning: '$model'/'$codename' does not look like a REDMI K90 (continuing)" >&2 ;;
	esac
	found=""
	for n in $NAMES; do
		if "$ADB" -s "$SERIAL" shell "test -d /private/var/db/$n" >/dev/null 2>&1; then
			found="$found $n"
		fi
	done
	[ -n "$found" ] || {
		echo "export-k90-cache.sh: /private/var/db/annibale-* not readable on $SERIAL." >&2
		echo "  K90 stock HakiOS has no adbd; use --k90auto REPO --round ROUND_DIR instead." >&2
		echo "  If the device is in Android, the HakiOS data volume is not mounted there (root may be required)." >&2
		exit 1
	}
	if "$ADB" -s "$SERIAL" shell "command -v tar >/dev/null 2>&1" >/dev/null 2>&1; then
		# shellcheck disable=SC2086
		"$ADB" -s "$SERIAL" exec-out "tar -C /private/var/db -cf - $found" | tar -C "$OUT" -xf -
	else
		for n in $found; do
			"$ADB" -s "$SERIAL" pull "/private/var/db/$n" "$OUT/$n" >/dev/null
		done
	fi
	count=$(find "$OUT" -type f | wc -l | tr -d ' ')
	[ "$count" -gt 0 ] || { echo "export-k90-cache.sh: no files exported" >&2; exit 1; }
	echo "export: $count files into $OUT"
fi

echo "next: scripts/collect-annibale-cache.sh --from \"$OUT\" --out work/haotian-shader-cache"
