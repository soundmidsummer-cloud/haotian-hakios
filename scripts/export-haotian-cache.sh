#!/usr/bin/env bash
# Export the AnnibaleMetal shader caches of a haotian (Xiaomi 15 Pro) RAM boot,
# the zero-flash counterpart of K90's annibale outbox workflow:
#
#   1. pack-darwin26-boot.sh --cache-export SECS --emit-run-files DIR builds
#      resident.img (loader only, XNUP usb=1) and run.payload (kernel + root.img
#      + identity + cmdline, loader_return_after=RUN_SECS) and puts
#      "/hakios/bin/cache_dump SECS &" in /etc/rc, with out_mb=OUTBOX_MB.
#   2. fastboot boot resident.img, fastboot stage run.payload, fastboot oem run.
#      The kernel boots the full Darwin 26 tree; after SECS cache_dump streams
#      /private/var/db/annibale-* to /dev/hakios-out (drivers/board/audio.c,
#      loader_sound slot).  At RUN_SECS the kernel returns to the loader.
#   3. fastboot oem sound; fastboot get_staged cache.outbox (the RWOUT001 +
#      HTCACHE1 stream); fastboot oem log + get_staged run.log; fastboot reboot.
#   4. cache_archive.py unpack -> collect-annibale-cache.sh into
#      work/haotian-shader-cache, ready for pack-darwin26-boot.sh
#      --shader-cache-dir (var.skel f lines materialize them on every boot).
#
# NOTES:
#   - The loader must answer fastboot on USB while resident.  OpenDuet at
#     upstream/bootloader@4a434f86 has no USB stack (H-48/H-62/H-64, D-02), so
#     this step needs a loader/UEFI that provides the HakiOS USB device protocol
#     (K90's Mu-Silicium / stock Qualcomm DXE path); without it, use
#     --prepare-only to produce the images and run them from a capable UEFI.
#   - No partition is written: the flow is fastboot boot/stage/run + get_staged
#     only.  Nothing is sent with flash/erase/-w.
#   - haotian has no `logdump` partition (H-34); the loader's log write step
#     falls back to its console echo and writes no flash.
#
#   scripts/export-haotian-cache.sh --artifact-dir DIR --fw-dir DIR \
#       --annibale-dir DIR [--identity FILE] [--out DIR]
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
FASTBOOT=${FASTBOOT:-fastboot}
ADB=${ADB:-adb}
PY=$(command -v python3 || command -v python || true)

ARTIFACT_DIR=""
FW_DIR=""
ANNIBALE_DIR=""
GPU2_DIR=""
IDENTITY=""
EXTRA_ARGS=""
METAL="2"
SERIAL=""
DUMP_SECS=90
RUN_SECS=""
OUTBOX_MB=64
WORK_DIR="$ROOT/work/tmp/haotian-cache-export"
COLLECT_OUT="$ROOT/work/haotian-shader-cache"
PREPARE_ONLY=0
ALLOW_DIFF=0
NO_SYNC=0

usage() {
	cat <<'EOF'
Usage: scripts/export-haotian-cache.sh --artifact-dir DIR [OPTIONS]

Builds a cache-export boot (full Darwin 26 tree + background cache_dump), runs
it through the resident loader, fetches /dev/hakios-out, unpacks the HTCACHE1
archive and collects the caches into work/haotian-shader-cache.

Options:
  --artifact-dir DIR     Kernel artifact directory (mach.development.bcm2837,
                         loader.efi, OpenDuet.bin, darwin26-arm64e/)   [required]
  --fw-dir DIR           Adreno 830 firmware directory (pack H-84 gate; --metal 2)
  --annibale-dir DIR     AnnibaleMetal.bundle + libannibaleair.dylib (pack --metal 2)
  --gpu2-dir DIR         Optional HakiosMetal.bundle dir, forwarded to pack
  --identity FILE        target product's IDNT blob (from its own IPSW) for the payload, forwarded to pack
  --metal MODE           Metal mode for the export boot (default 2 = AnnibaleMetal,
                         whose caches this tool exports; 0|1|2 accepted)
  --extra-args "ARGS"    Extra kernel boot-args forwarded to pack
  --serial SERIAL        adb/fastboot serial when more than one device is attached
  --dump-secs N          Seconds cache_dump waits after boot before streaming
                         the caches (default 90; 1..3600)
  --run-secs N           loader_return_after for the export run (default:
                         dump-secs + 60; must be greater than --dump-secs)
  --outbox-mb N          out_mb= buffer for /dev/hakios-out, 1..256 MB (default 64)
  --work-dir DIR         Working directory for boot files/outbox/log
                         (default work/tmp/haotian-cache-export)
  --collect-out DIR      Final collected cache directory
                         (default work/haotian-shader-cache; must not be non-empty)
  --prepare-only         Only build export-boot.img/resident.img/run.payload, do
                         not talk to the device
  --allow-different-head Forwarded to pack-darwin26-boot.sh
  --no-sync              Forwarded to pack-darwin26-boot.sh
  -h, --help             Show this help
EOF
}

need_val() {
	if [ "$2" -lt 2 ]; then
		echo "export-haotian-cache.sh: $1 requires a value" >&2
		exit 2
	fi
}

while [ $# -gt 0 ]; do
	case "$1" in
		--artifact-dir) need_val "$1" $#; ARTIFACT_DIR="$2"; shift 2 ;;
		--fw-dir) need_val "$1" $#; FW_DIR="$2"; shift 2 ;;
		--annibale-dir) need_val "$1" $#; ANNIBALE_DIR="$2"; shift 2 ;;
		--gpu2-dir) need_val "$1" $#; GPU2_DIR="$2"; shift 2 ;;
		--identity) need_val "$1" $#; IDENTITY="$2"; shift 2 ;;
		--metal) need_val "$1" $#; METAL="$2"; shift 2 ;;
		--extra-args) need_val "$1" $#; EXTRA_ARGS="$2"; shift 2 ;;
		--serial) need_val "$1" $#; SERIAL="$2"; shift 2 ;;
		--dump-secs) need_val "$1" $#; DUMP_SECS="$2"; shift 2 ;;
		--run-secs) need_val "$1" $#; RUN_SECS="$2"; shift 2 ;;
		--outbox-mb) need_val "$1" $#; OUTBOX_MB="$2"; shift 2 ;;
		--work-dir) need_val "$1" $#; WORK_DIR="$2"; shift 2 ;;
		--collect-out) need_val "$1" $#; COLLECT_OUT="$2"; shift 2 ;;
		--prepare-only) PREPARE_ONLY=1; shift ;;
		--allow-different-head) ALLOW_DIFF=1; shift ;;
		--no-sync) NO_SYNC=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "export-haotian-cache.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

[ -n "$ARTIFACT_DIR" ] || { echo "export-haotian-cache.sh: --artifact-dir DIR is required" >&2; usage >&2; exit 2; }
[ -d "$ARTIFACT_DIR" ] || { echo "export-haotian-cache.sh: artifact dir not found: $ARTIFACT_DIR" >&2; exit 2; }
[ -n "$PY" ] || { echo "export-haotian-cache.sh: python3 is required" >&2; exit 1; }
case "$METAL" in 0|1|2) ;; *) echo "export-haotian-cache.sh: --metal must be 0, 1 or 2" >&2; exit 2 ;; esac
case "$DUMP_SECS" in ''|*[!0-9]*) echo "export-haotian-cache.sh: invalid --dump-secs '$DUMP_SECS'" >&2; exit 2 ;; esac
if [ "$DUMP_SECS" -lt 1 ] || [ "$DUMP_SECS" -gt 3600 ]; then
	echo "export-haotian-cache.sh: --dump-secs must be within 1..3600" >&2; exit 2
fi
if [ -z "$RUN_SECS" ]; then
	RUN_SECS=$((DUMP_SECS + 60))
fi
case "$RUN_SECS" in ''|*[!0-9]*) echo "export-haotian-cache.sh: invalid --run-secs '$RUN_SECS'" >&2; exit 2 ;; esac
if [ "$RUN_SECS" -le "$DUMP_SECS" ] || [ "$RUN_SECS" -gt 3600 ]; then
	echo "export-haotian-cache.sh: --run-secs must be greater than --dump-secs and at most 3600" >&2; exit 2
fi
case "$OUTBOX_MB" in ''|*[!0-9]*) echo "export-haotian-cache.sh: invalid --outbox-mb '$OUTBOX_MB'" >&2; exit 2 ;; esac
if [ "$OUTBOX_MB" -lt 1 ] || [ "$OUTBOX_MB" -gt 256 ]; then
	echo "export-haotian-cache.sh: --outbox-mb must be within 1..256" >&2; exit 2
fi
[ -n "$WORK_DIR" ] && [ "$WORK_DIR" != "/" ] || { echo "export-haotian-cache.sh: invalid --work-dir" >&2; exit 2; }

mkdir -p "$WORK_DIR"
WORK_DIR=$(cd "$WORK_DIR" && pwd)
RUN_DIR="$WORK_DIR/run"
RAW_DIR="$WORK_DIR/raw"
BOOT_IMG="$WORK_DIR/export-boot.img"
mkdir -p "$RUN_DIR"
rm -f "$BOOT_IMG" "$BOOT_IMG.sha256" "$BOOT_IMG.build.json" "$WORK_DIR/cache.outbox" "$WORK_DIR/run.log"
rm -rf "$RAW_DIR"

PACK_ARGS=(
	bash "$ROOT/scripts/pack-darwin26-boot.sh"
	--artifact-dir "$ARTIFACT_DIR"
	--metal "$METAL"
	--cache-export "$DUMP_SECS"
	--outbox-mb "$OUTBOX_MB"
	--emit-run-files "$RUN_DIR"
	--run-secs "$RUN_SECS"
	--out "$BOOT_IMG"
)
[ -n "$FW_DIR" ] && PACK_ARGS+=(--fw-dir "$FW_DIR")
[ -n "$ANNIBALE_DIR" ] && PACK_ARGS+=(--annibale-dir "$ANNIBALE_DIR")
[ -n "$GPU2_DIR" ] && PACK_ARGS+=(--gpu2-dir "$GPU2_DIR")
[ -n "$IDENTITY" ] && PACK_ARGS+=(--identity "$IDENTITY")
[ -n "$EXTRA_ARGS" ] && PACK_ARGS+=(--extra-args "$EXTRA_ARGS")
[ "$ALLOW_DIFF" -eq 1 ] && PACK_ARGS+=(--allow-different-head)
[ "$NO_SYNC" -eq 1 ] && PACK_ARGS+=(--no-sync)

echo "== 1. Build cache-export boot and resident-loader files =="
"${PACK_ARGS[@]}"
for f in "$RUN_DIR/resident.img" "$RUN_DIR/run.payload" "$RUN_DIR/run.cmdline"; do
	[ -s "$f" ] || { echo "export-haotian-cache.sh: pack did not produce $f" >&2; exit 1; }
done
echo "   boot.img     : $BOOT_IMG"
echo "   resident.img : $RUN_DIR/resident.img"
echo "   run.payload  : $RUN_DIR/run.payload"
echo "   dump after   : ${DUMP_SECS}s; kernel returns at: ${RUN_SECS}s; outbox: ${OUTBOX_MB} MiB"

if [ "$PREPARE_ONLY" -eq 1 ]; then
	echo
	echo "prepared only (--prepare-only); device flow not run."
	echo "On a loader that answers fastboot on USB:"
	echo "  fastboot boot '$RUN_DIR/resident.img'"
	echo "  fastboot stage '$RUN_DIR/run.payload' && fastboot oem run"
	echo "  (wait ${RUN_SECS}s) fastboot oem sound && fastboot get_staged cache.outbox"
	echo "  python3 scripts/cache_archive.py unpack --in cache.outbox --out raw"
	echo "  bash scripts/collect-annibale-cache.sh --from raw --out work/haotian-shader-cache"
	exit 0
fi

FB=("$FASTBOOT")
AD=("$ADB")
if [ -n "$SERIAL" ]; then
	FB+=(-s "$SERIAL")
	AD+=(-s "$SERIAL")
fi

fb_count() { "${FB[@]}" devices 2>/dev/null | awk '$2=="fastboot"{n++} END{print n+0}' || true; }
adb_count() { "${AD[@]}" devices 2>/dev/null | awk '$2=="device"{n++} END{print n+0}' || true; }

echo "== 2. Device: fastboot -> resident loader =="
command -v "$FASTBOOT" >/dev/null 2>&1 || { echo "export-haotian-cache.sh: fastboot not found ($FASTBOOT)" >&2; exit 1; }
nfb=$(fb_count)
if [ "$nfb" -eq 0 ]; then
	command -v "$ADB" >/dev/null 2>&1 || { echo "export-haotian-cache.sh: no fastboot device and adb not found" >&2; exit 1; }
	nad=$(adb_count)
	if [ "$nad" -eq 0 ]; then
		echo "export-haotian-cache.sh: no device (adb devices and fastboot devices are empty)" >&2
		exit 1
	fi
	if [ "$nad" -gt 1 ] && [ -z "$SERIAL" ]; then
		echo "export-haotian-cache.sh: $nad adb devices attached; pass --serial" >&2
		exit 1
	fi
	echo "   adb device in Android: rebooting to bootloader"
	"${AD[@]}" reboot bootloader
	i=0
	while [ "$i" -lt 45 ]; do
		nfb=$(fb_count)
		[ "$nfb" -ge 1 ] && break
		sleep 2
		i=$((i + 1))
	done
	[ "$nfb" -ge 1 ] || { echo "export-haotian-cache.sh: device did not reach fastboot" >&2; exit 1; }
fi
if [ "$nfb" -gt 1 ] && [ -z "$SERIAL" ]; then
	echo "export-haotian-cache.sh: $nfb fastboot devices attached; pass --serial" >&2
	exit 1
fi

echo "   fastboot boot resident.img"
"${FB[@]}" boot "$RUN_DIR/resident.img"

echo "   waiting for the resident loader to answer fastboot..."
loader_ok=0
i=0
while [ "$i" -lt 45 ]; do
	if "${FB[@]}" getvar board 2>&1 | tr -d '\r' | grep -q '^board:'; then
		loader_ok=1
		break
	fi
	sleep 2
	i=$((i + 1))
done
if [ "$loader_ok" -ne 1 ]; then
	echo "export-haotian-cache.sh: the resident loader did not answer fastboot getvar board." >&2
	echo "  OpenDuet (upstream/bootloader@4a434f86) has no USB stack (H-48/H-62/H-64, D-02):" >&2
	echo "  this step needs a loader/UEFI that provides the HakiOS USB device protocol." >&2
	echo "  Hold power ~10 s to leave the loader if it is stuck; then run --prepare-only and boot" >&2
	echo "  the prepared files under a USB-capable UEFI (see docs/A13_HAOTIAN_CACHE_EXPORT.md)." >&2
	exit 1
fi

echo "== 3. stage run.payload + oem run (kernel returns after ${RUN_SECS}s) =="
"${FB[@]}" stage "$RUN_DIR/run.payload"
"${FB[@]}" oem run

deadline=$((RUN_SECS + 120))
waited=0
res=""
while [ "$waited" -lt "$deadline" ]; do
	res=$({ "${FB[@]}" getvar result 2>&1 || true; } | tr -d '\r' | sed -n 's/^result: *//p' | head -n 1)
	case "$res" in
		""|running*) ;;
		*) break ;;
	esac
	sleep 3
	waited=$((waited + 3))
done

if [ -z "$res" ] || [ "${res#running}" != "$res" ]; then
	echo "export-haotian-cache.sh: the run did not return within ${deadline}s (result='${res}')" >&2
	"${FB[@]}" reboot >/dev/null 2>&1 || true
	exit 1
fi
echo "   kernel returned: result=$res"

echo "== 4. fetch /dev/hakios-out (oem sound -> get_staged) and log =="
fetch_failed=0
"${FB[@]}" oem sound || fetch_failed=1
if [ "$fetch_failed" -eq 0 ]; then
	"${FB[@]}" get_staged "$WORK_DIR/cache.outbox" || fetch_failed=1
fi
if "${FB[@]}" oem log; then
	"${FB[@]}" get_staged "$WORK_DIR/run.log" || true
fi
"${FB[@]}" reboot >/dev/null 2>&1 || true
if [ "$fetch_failed" -ne 0 ] || [ ! -s "$WORK_DIR/cache.outbox" ]; then
	echo "export-haotian-cache.sh: could not fetch the cache outbox (see $WORK_DIR/run.log if present)" >&2
	echo "  check the log for: 'hakios-out: /dev/hakios-out takes ... MB', 'cache_dump: PASS'," >&2
	echo "  'the kernel left a sound recording: N bytes at ...'" >&2
	exit 1
fi
echo "   outbox      : $WORK_DIR/cache.outbox ($(wc -c < "$WORK_DIR/cache.outbox" | tr -d ' ') bytes)"

echo "== 5. unpack HTCACHE1 and collect caches =="
"$PY" "$ROOT/scripts/cache_archive.py" unpack --in "$WORK_DIR/cache.outbox" --out "$RAW_DIR"
if [ -d "$COLLECT_OUT" ] && [ -n "$(ls -A "$COLLECT_OUT" 2>/dev/null || true)" ]; then
	echo "export-haotian-cache.sh: $COLLECT_OUT exists and is not empty; move it away or pass --collect-out" >&2
	exit 1
fi
bash "$ROOT/scripts/collect-annibale-cache.sh" --from "$RAW_DIR" --out "$COLLECT_OUT"
echo
echo "READY: caches collected into $COLLECT_OUT"
echo "Next: repack with --shader-cache-dir '$COLLECT_OUT' (plus --metal 2, --annibale-dir, --fw-dir,"
echo "      --identity and --artifact-dir) so var.skel f lines stage them into /private/var at every boot."
