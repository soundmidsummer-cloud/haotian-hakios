#!/usr/bin/env bash
# Send the EFI's boot image from RAM, with a countdown, so the screen can be filmed.
#
#   scripts/boot-now.sh                    # phone in Android: restarts to the bootloader, counts, sends
#   scripts/boot-now.sh --in-fastboot      # already in fastboot: count and send straight away
#   scripts/boot-now.sh --img FILE         # send another packed image (default: upstream/bootloader/out/haotian/boot.img)
#   scripts/boot-now.sh --allow-unrecorded # DEBUG ONLY: allow an image without its build record
#
# Build-record gate (before anything touches fastboot): FILE must carry the sidecars written by
# scripts/pack_record.py -- FILE.sha256 and FILE.build.json. `pack_record.py verify` must pass:
# the image's actual SHA-256 equals FILE.sha256 and FILE.build.json boot_img.sha256, and the
# recorded inputs / artifact manifest are consistent. Any mismatch aborts. If either sidecar is
# missing the image is refused unless --allow-unrecorded is given.
#
# Nothing is written to the phone: this is `fastboot boot`. A reboot brings Android back. If the
# phone ends up stuck in the bootloader afterwards (a failed boot marks the slot unbootable):
#   fastboot --set-active=a && fastboot continue
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG="$ROOT/upstream/bootloader/out/haotian/boot.img"
IN_FASTBOOT=0
ALLOW_UNRECORDED=0

usage() {
	echo "usage: $0 [--in-fastboot] [--img FILE] [--allow-unrecorded]"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--in-fastboot) IN_FASTBOOT=1; shift ;;
		--img)
			[ $# -ge 2 ] || { echo "boot-now.sh: --img requires a value" >&2; exit 2; }
			IMG="$2"
			shift 2
			;;
		--allow-unrecorded) ALLOW_UNRECORDED=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "boot-now.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done
[ -f "$IMG" ] || { echo "no image: run opencore pack first ($IMG)" >&2; exit 1; }

PY=$(command -v python3 || command -v python || true)
if [ ! -f "${IMG}.sha256" ] || [ ! -f "${IMG}.build.json" ]; then
	if [ "$ALLOW_UNRECORDED" -eq 1 ]; then
		echo "WARNING: --allow-unrecorded: ${IMG}.sha256 / ${IMG}.build.json missing; booting WITHOUT a build record" >&2
	else
		echo "boot-now.sh: refusing to boot an unrecorded image: missing ${IMG}.sha256 or ${IMG}.build.json" >&2
		echo "  re-pack (scripts/fetch-ci-and-pack.sh or scripts/pack-darwin26-boot.sh writes the record), or pass --allow-unrecorded" >&2
		exit 1
	fi
else
	[ -n "$PY" ] || { echo "boot-now.sh: python3 is required to verify the boot.img build record" >&2; exit 1; }
	"$PY" "$ROOT/scripts/pack_record.py" verify --img "$IMG"
	"$PY" - "${IMG}.build.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
a = r.get("artifact") or {}
print(f"record: producer={r.get('producer')} recorded_at={r.get('recorded_at')}")
print(f"record: manifest_head={a.get('manifest_head') or 'n/a'} ci_run_id={a.get('ci_run_id') or 'n/a'} allow_different_head={a.get('allow_different_head')}")
PY
fi

if [ "$IN_FASTBOOT" -eq 0 ]; then
	echo "[$(date '+%H:%M:%S')] restarting into the bootloader"
	adb reboot bootloader
	for _ in $(seq 1 20); do sleep 1; fastboot devices 2>/dev/null | grep -q . && break; done
fi
fastboot devices 2>/dev/null | grep -q . || { echo "the phone is not in fastboot" >&2; exit 1; }

echo "start recording now: the screen changes about 2 s after the send"
for n in 5 4 3 2 1; do printf '  %d\n' "$n"; sleep 1; done
echo "[$(date '+%H:%M:%S')] >>> SENDING <<<"
fastboot boot "$IMG"
echo "[$(date '+%H:%M:%S')] sent; Android comes back in about 20 s"
