#!/usr/bin/env bash
# Send the EFI's boot image from RAM, with a countdown, so the screen can be filmed.
#
#   scripts/boot-now.sh              # phone in Android: restarts to the bootloader, counts, sends
#   scripts/boot-now.sh --in-fastboot  # already in fastboot: count and send straight away
#
# Nothing is written to the phone: this is `fastboot boot`. A reboot brings Android back. If the
# phone ends up stuck in the bootloader afterwards (a failed boot marks the slot unbootable):
#   fastboot --set-active=a && fastboot continue
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMG="$ROOT/upstream/bootloader/out/haotian/boot.img"
[ -f "$IMG" ] || { echo "no image: run opencore pack first ($IMG)" >&2; exit 1; }

if [ "${1:-}" != "--in-fastboot" ]; then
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
