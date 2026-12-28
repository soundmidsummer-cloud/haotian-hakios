#!/usr/bin/env bash
# Run unmodified scenario assertions against the patched drivers and model boards.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kernel="$root/upstream/kernel"
here="$kernel/workbench"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash "$kernel/tools/kernel-view.sh" "$work/kernel"
src="$work/kernel/bsd/dev"
boards="$work/boards"
python3 "$kernel/tools/gen_headers.py" --devices "$here/devices" --out "$boards" hakios
mkdir "$work/identity"
python3 "$kernel/arch/arm64/boot/mkidentity.py" --placeholder > "$work/identity/identity.h"
flags=(-std=gnu11 -Wall -Wextra -Wno-unknown-pragmas -Wno-unused-parameter -O2 -pthread
    -I"$here" -I"$here/fakekernel" -I"$src" -I"$src/.." -I"$boards" -I"$work/identity"
    -I"$kernel/arch/arm64/boot" "$here/fakekernel/fakekernel.c")
for model in scmi_perf thermal_driver nas loc_xtra touch_synaptics ufs_whitelist ufs_native_read \
             sensor_axes wifi_sm8750 audio_device adreno_driver; do
    binary="$work/$model"
    "${CC:-cc}" "${flags[@]}" "$here/${model}_test.c" -o "$binary"
    if [ "$model" = sensor_axes ]; then
        timeout 120 "$binary"
        continue
    fi
    # The Wi-Fi model lists two scenarios on one line.
    scenarios=$("$binary" | tr ' ' '\n')
    test -n "$scenarios"
    while IFS= read -r scenario; do
        timeout 120 "$binary" "$scenario"
    done <<< "$scenarios"
done
