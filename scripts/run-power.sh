#!/usr/bin/env bash
# Run on the user's Linux host only. Load one RAM payload, then collect read-only logs.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
out=${OUT:?set OUT to the prepared A/B directory}
profile=${1:?choose baseline or experiment}
case "$profile" in baseline|experiment) ;; *) exit 2 ;; esac
cd "$out"
for item in boot-p8-adb.img "$profile.xnup" "$profile.cmdline" ci.json; do
    test -s "$item"
    cut -c 65- SHA256SUMS | grep -Fx "  $item" >/dev/null
done
sha256sum -c SHA256SUMS
head=$(git -C "$root" rev-parse HEAD)
test "$(python3 -c 'import json; print(json.load(open("ci.json"))["head"])')" = "$head"
serial=UEFI000001
devices=$(fastboot devices)
test "$(awk '$2=="fastboot"{n++} END{print n+0}' <<< "$devices")" = 1
fastboot getvar product 2>&1 | grep -w haotian
online=$(adb devices)
if awk -v s="$serial" '$1==s{seen=1} END{exit !seen}' <<< "$online"; then
    echo "An existing UEFI session is present. Cold boot first." >&2
    exit 1
fi
fastboot boot boot-p8-adb.img
timeout 90 adb -s "$serial" wait-for-device
timeout 120 adb -s "$serial" push "$profile.xnup" /ram/
# adb_info reports screen/processor. Only adb_images parses the pushed XNUP.
images=$(timeout 20 adb -s "$serial" shell images | tr -d '\r')
grep -E '^kernel +[1-9][0-9]* bytes, its RAM disk [1-9][0-9]*$' <<< "$images"
if [[ "$(sed -n 's/^arguments  *//p' <<< "$images")" != "$(cat "$profile.cmdline")" ]]; then
    echo "UEFI arguments differ from $profile.cmdline. Refusing start." >&2
    exit 1
fi
logs="logs-$profile-$(date +%Y%m%d-%H%M%S)"
printf '%s\n' "$images" > "$logs-images.txt"
timeout 20 adb -s "$serial" shell start | grep '^starting:'
for _ in {1..60}; do
    if timeout 10 adb -s "$serial" shell log | grep -E 'diag: t=[0-9]+s temp=[0-9.-]+ C' >/dev/null; then
        python3 "$root/scripts/collect-power.py" "$logs" --serial "$serial"
        mv "$logs-images.txt" "$logs/images.txt"
        exit 0
    fi
    sleep 2
done
timeout 10 adb -s "$serial" shell log > "$logs-startup.log"
exit 1
