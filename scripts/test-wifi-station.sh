#!/usr/bin/env bash
# Host-side station simulation using the exact generated code from mk-ath12k-haotian.sh.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
B=${1:-"$ROOT/work/ath12k-build"}
W="$B/ath12kwifi"
if [ ! -f "$B/gen/src/nw_sta.c" ]; then
	echo "Run tools/mk-ath12k-haotian.sh --build-dir $B first to prepare the pinned sources" >&2
	exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$W/tests/sta_sim.c" "$work/"
patch -d "$work" -p1 -F 0 < "$ROOT/tools/ath12k-station-test.patch"
patch -d "$work" -p1 -F 0 < "$ROOT/tools/ath12k-scan-test.patch"
"${CC:-clang}" -D_POSIX_C_SOURCE=200809L -include "$W/shim/libc/errno.h" -std=gnu11 -w -g \
	-DCONFIG_ATH12K_DEBUG -include lx_pci.h -I "$W/shim/include" -I "$W/include" \
	-I "$B/gen/pinned" -I "$W/src" -I "$B/gen/ath12k-src" "$work/sta_sim.c" \
	"$W/shim/src/lx_rt.c" "$B/gen/src/nw_sta.c" "$W/src/nw_crypto.c" \
	"$B/gen/src/nw_mac80211.c" "$W/src/nw_net.c" -o "$work/sim"
echo 'Ethernet TX offload'
env -u NATIVE_TX "$work/sim"
echo 'Native Wi-Fi TX'
NATIVE_TX=1 "$work/sim"
