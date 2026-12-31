#!/usr/bin/env bash
# Run on the user's Linux host only. Load one RAM payload, then collect read-only logs.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
out=${OUT:?set OUT to the prepared A/B directory}
profile=${1:?choose baseline or experiment}
case "$profile" in baseline|experiment) ;; *) exit 2 ;; esac
cd "$out"
for item in boot-p8-adb.img "$profile.xnup" "$profile.cmdline" ci.json session.json; do
    test -s "$item"
    cut -c 65- SHA256SUMS | grep -Fx "  $item" >/dev/null
done
sha256sum -c SHA256SUMS
head=$(git -C "$root" rev-parse HEAD)
test "$(python3 -c 'import json; print(json.load(open("ci.json"))["head"])')" = "$head"
options=()
flags=" $(cat "$profile.cmdline") "
if [[ "${O2_COMPARE:-0}" == 1 ]]; then
    for token in fb_hz=120 dpu_sync=1 fb_latch=1 fb_cadence=1; do
        [[ "$flags" == *" $token "* ]] || { echo "O2_COMPARE requires panel-sync with cadence" >&2; exit 2; }
    done
    [[ "$flags" != *" fb_fence_wait=1 "* ]] || { echo "Do not mix wake and ladder trials" >&2; exit 2; }
    options=(--compare)
elif [[ "$flags" == *" fb_latch=1 "* && "$flags" == *" touch_lat=1 "* ]]; then
    hz=60
    if [[ "$flags" == *" fb_hz=120 "* ]]; then hz=120; fi
    options=(--trace-hz "$hz")
fi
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
logs="logs-$profile-$(date +%Y%m%d-%H%M%S)"
timeout 20 adb -s "$serial" shell memory > "$logs-memory.txt"
timeout 120 adb -s "$serial" push "$profile.xnup" /ram/
# adb_info reports screen/processor. Only adb_images parses the pushed XNUP.
images=$(timeout 20 adb -s "$serial" shell images | tr -d '\r')
grep -E '^kernel +[1-9][0-9]* bytes, its RAM disk [1-9][0-9]*$' <<< "$images"
if [[ "$(sed -n 's/^arguments  *//p' <<< "$images")" != "$(cat "$profile.cmdline")" ]]; then
    echo "UEFI arguments differ from $profile.cmdline. Refusing start." >&2
    exit 1
fi
python3 - "$profile.cmdline" "$images" <<'PYTHON'
import json, re, sys
from pathlib import Path
opts = json.loads(Path("session.json").read_text())
flags = Path(sys.argv[1]).read_text().split()
if opts["full"] and (not {"modem_sm8750=1", "wifi_sm8750=4"} <= set(flags)
                     or "modem_sm8750_noipa=1" in flags):
    sys.exit("Full is missing dual network data")
if opts["mem_window"] != "off":
    size = re.search(r"set aside\s+(\d+) MB of RAM", sys.argv[2])
    if not size or not 7936 < int(size[1]) <= {"12gb": 11264, "16gb": 15360}[opts["mem_window"]]:
        sys.exit("Unexpected RAM window. Check loader and cold restart.")
    print("Loader reserved", size[1], "MiB")
PYTHON
printf '%s\n' "$images" > "$logs-images.txt"
timeout 20 adb -s "$serial" shell start | grep '^starting:'
for _ in {1..60}; do
    if timeout 10 adb -s "$serial" shell log | grep -E 'diag: t=[0-9]+s temp=[0-9.-]+ C' >/dev/null; then
        result=0
        python3 "$root/scripts/collect-power.py" "$logs" --serial "$serial" "${options[@]}" || result=$?
        if [[ -d "$logs" ]]; then
            mv "$logs-images.txt" "$logs/images.txt"
            mv "$logs-memory.txt" "$logs/memory.txt"
        fi
        exit "$result"
    fi
    sleep 2
done
timeout 10 adb -s "$serial" shell log > "$logs-startup.log"
exit 1
