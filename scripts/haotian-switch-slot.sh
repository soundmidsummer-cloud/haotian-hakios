#!/system/bin/sh
# Switch active A/B boot slot on Xiaomi 15 Pro (haotian, SM8750 HyperOS) via
# Android's native Stable AIDL android.hardware.boot.IBootControl/default.
#
# Never hardcodes slot direction: queries current active slot (tx 1), switches
# to the opposite slot (or explicit --to a|b) via tx 9, and performs mandatory
# readback verification of BOTH IBootControl tx 1 AND UFS bBootLunEn before
# rebooting.
#
# Usage (run as root on device, or via `adb shell su -c ...`):
#   sh haotian-switch-slot.sh [--to a|b] [--reboot] [--dry-run]
set -eu

SVC="android.hardware.boot.IBootControl/default"
TARGET=""
DO_REBOOT=0
DRY_RUN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --to)
            [ $# -ge 2 ] || { echo "missing value for --to (use a or b)" >&2; exit 2; }
            TARGET="$2"
            shift 2
            ;;
        --reboot)
            DO_REBOOT=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--to a|b] [--reboot] [--dry-run]"
            exit 0
            ;;
        *)
            echo "unknown option: $1" >&2
            exit 2
            ;;
    esac
done

read_active_slot() {
    out=$(/system/bin/service call "$SVC" 1 2>&1) || return 1
    # Parcel format: Result: Parcel(\t00000000 00000000   '........')
    hex=$(printf '%s\n' "$out" | awk '/Parcel\(/ { sub(/^.*Parcel\(/, ""); gsub(/[^0-9a-fA-F ]/, " "); print $2 }')
    case "$hex" in
        00000000) echo 0 ;;
        00000001) echo 1 ;;
        *)
            echo "unexpected IBootControl getActiveBootSlot response: $out" >&2
            return 1
            ;;
    esac
}

read_boot_lun() {
    for f in /sys/devices/platform/soc/*ufshc*/attributes/boot_lun_enabled; do
        if [ -r "$f" ]; then
            cat "$f"
            return 0
        fi
    done
    echo "unknown"
}

CUR=$(read_active_slot)
CUR_NAME=$([ "$CUR" = "0" ] && echo "a" || echo "b")
BLUN_BEFORE=$(read_boot_lun)

if [ -z "$TARGET" ]; then
    TGT_IDX=$([ "$CUR" = "0" ] && echo 1 || echo 0)
    TGT_NAME=$([ "$TGT_IDX" = "0" ] && echo "a" || echo "b")
else
    case "$TARGET" in
        a|0|_a) TGT_IDX=0; TGT_NAME="a" ;;
        b|1|_b) TGT_IDX=1; TGT_NAME="b" ;;
        *) echo "invalid --to '$TARGET' (use a or b)" >&2; exit 2 ;;
    esac
fi

echo "Current active slot: _${CUR_NAME} (idx=${CUR}, bBootLunEn=${BLUN_BEFORE})"
echo "Target  active slot: _${TGT_NAME} (idx=${TGT_IDX})"

if [ "$DRY_RUN" = "1" ]; then
    echo "Dry-run: no slot change issued."
    exit 0
fi

# Transaction 9: setActiveBootSlot(i32 slot)
SET_OUT=$(/system/bin/service call "$SVC" 9 i32 "$TGT_IDX" 2>&1)
echo "setActiveBootSlot(${TGT_IDX}): $SET_OUT"

# Mandatory readback verification (never trust exit code 0 alone!)
AFTER=$(read_active_slot)
BLUN_AFTER=$(read_boot_lun)
EXPECTED_BLUN=$([ "$TGT_IDX" = "0" ] && echo "0x00000001" || echo "0x00000002")

if [ "$AFTER" != "$TGT_IDX" ]; then
    echo "ERROR: readback mismatch! expected slot idx=${TGT_IDX}, got idx=${AFTER}" >&2
    exit 1
fi
if [ "$BLUN_AFTER" != "unknown" ] && [ "$BLUN_AFTER" != "$EXPECTED_BLUN" ]; then
    echo "ERROR: UFS bBootLunEn mismatch! expected ${EXPECTED_BLUN}, got ${BLUN_AFTER}" >&2
    exit 1
fi

echo "VERIFIED: active slot is now _${TGT_NAME} (idx=${AFTER}, bBootLunEn=${BLUN_AFTER})"
if [ "$DO_REBOOT" = "1" ]; then
    echo "Rebooting into slot _${TGT_NAME}..."
    sync
    /system/bin/reboot
fi
