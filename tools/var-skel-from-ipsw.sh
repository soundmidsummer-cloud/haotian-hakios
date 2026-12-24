#!/usr/bin/env bash
# var-skel-from-ipsw.sh -- the `7z l -slt` listing of an iOS 26.6.2 (23G90) root filesystem,
# which pack-darwin26-boot.sh --ios-listing turns into the data volume's skeleton with the kernel
# repo's mkvarskel.py.
#
#   tools/var-skel-from-ipsw.sh <IPSW> [OUT.slt]       (default OUT: work/rootfs-23G90.slt)
#   tools/var-skel-from-ipsw.sh --dmg <NAME> <IPSW> [OUT.slt]   pick the DMG by name
#
# An IPSW is a zip of DMGs; the listing mkvarskel.py wants is of the *root* DMG inside it, so this
# does three things and nothing else: list the zip, extract the one DMG that is the system image,
# list that. 7-Zip (7z/7zz) does both halves; Apple's own files are read, never modified, and the
# extracted DMG is removed on the way out.
#
# Which DMG is the root: iOS names them by hash, not by role, so the choice is the largest one
# (the system image is by far the biggest DMG in an IPSW), or whatever --dmg names. A listing that
# turns out to be of the wrong image is easy to see: mkvarskel.py prints few private/var directories
# and init's `made > 50` check fails on the phone, so check the output's `grep -c '^d'` first.
set -euo pipefail

SELF=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$SELF/.." && pwd)

DMG_NAME=""
if [ "${1:-}" = "--dmg" ]; then
	DMG_NAME="${2:?--dmg needs a name}"
	shift 2
fi
IPSW="${1:?usage: $0 [--dmg NAME] <IPSW> [OUT.slt]}"
OUT="${2:-$ROOT/work/rootfs-23G90.slt}"

[ -f "$IPSW" ] || { echo "var-skel-from-ipsw.sh: no such IPSW: $IPSW" >&2; exit 2; }

SEVENZ=""
for c in 7zz 7z 7za; do
	if command -v "$c" >/dev/null 2>&1; then SEVENZ=$c; break; fi
done
[ -n "$SEVENZ" ] || {
	echo "var-skel-from-ipsw.sh: 7-Zip not found (7zz/7z/7za)." >&2
	echo "  Debian/Ubuntu: apt install 7zip | macOS: brew install 7zip | Windows: 7-Zip on PATH" >&2
	exit 2
}

echo "== 1. the DMGs in $(basename "$IPSW") =="
LIST=$("$SEVENZ" l -slt "$IPSW" | tr -d '\r')
DMGS=$(printf '%s\n' "$LIST" | awk '
	/^Path = /{p=substr($0,8)}
	/^Size = /{s=substr($0,8)}
	/^$/{ if (p ~ /\.dmg$/ && s ~ /^[0-9]+$/) printf "%s\t%s\n", s, p; p=""; s="" }
	END{ if (p ~ /\.dmg$/ && s ~ /^[0-9]+$/) printf "%s\t%s\n", s, p }')
[ -n "$DMGS" ] || { echo "var-skel-from-ipsw.sh: no .dmg inside $IPSW" >&2; exit 2; }
printf '%s\n' "$DMGS" | sort -t $'\t' -k1,1rn | awk -F '\t' 'NR <= 10 {printf "  %12s  %s\n", $1, $2}'

if [ -n "$DMG_NAME" ]; then
	PICK=$(printf '%s\n' "$DMGS" | awk -F '\t' -v want="$DMG_NAME" 'index($2, want) > 0 && !found {print $2; found=1}')
	[ -n "$PICK" ] || { echo "var-skel-from-ipsw.sh: --dmg '$DMG_NAME' matches none of the above" >&2; exit 2; }
else
	PICK=$(printf '%s\n' "$DMGS" | sort -t $'\t' -k1,1rn | awk -F '\t' 'NR == 1 {print $2}')
fi
echo "  -> $PICK"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "== 2. extracting it =="
"$SEVENZ" x -y -o"$TMP" "$IPSW" "$PICK" >/dev/null
DMG="$TMP/$PICK"
[ -f "$DMG" ] || { echo "var-skel-from-ipsw.sh: extraction produced no $PICK" >&2; exit 2; }

echo "== 3. listing $(basename "$PICK") =="
mkdir -p "$(dirname "$OUT")"
"$SEVENZ" l -slt "$DMG" | tr -d '\r' > "$OUT"

DIRS=$(grep -c '^Path = private/var' "$OUT" || true)
echo "   wrote $OUT"
echo "   private/var entries: $DIRS"
if [ "${DIRS:-0}" -lt 50 ]; then
	echo "   WARNING: fewer than 50 entries under private/var -- this is probably not the system image." >&2
	echo "   Try --dmg <other NAME> from the list above." >&2
fi
