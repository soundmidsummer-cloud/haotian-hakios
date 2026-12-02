#!/usr/bin/env bash
# Apply patches/*.patch to the upstream checkouts that scripts/sync-upstream.sh fetched.
#
#   scripts/apply-patches.sh            # apply every patch, skipping the ones already applied
#   scripts/apply-patches.sh --check    # apply nothing; exit 1 if one does not apply cleanly
#   scripts/apply-patches.sh --revert   # take them off again
#
# Each patch is named <checkout>-NNNN-<slug>.patch, so `opencore-0001-...` goes to upstream/bootloader
# (the [bootloader] entry of upstream.lock). Upstream is pinned to a commit; a patch that no longer
# applies is a signal to re-read it, not to force it.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
UP="$ROOT/upstream"
MODE=apply
case "${1:-}" in
	--check) MODE=check ;;
	--revert) MODE=revert ;;
	'') ;;
	*) echo "usage: $0 [--check|--revert]" >&2; exit 2 ;;
esac

# patch file prefix -> checkout directory (from upstream.lock's section names)
dir_of() {
	case "$1" in
		opencore|bootloader) echo "$UP/bootloader" ;;
		kernel) echo "$UP/kernel" ;;
		*) echo "" ;;
	esac
}

shopt -s nullglob
patches=("$ROOT"/patches/*.patch)
[ ${#patches[@]} -gt 0 ] || { echo "no patches in $ROOT/patches"; exit 0; }

rc=0
for p in "${patches[@]}"; do
	name=$(basename "$p")
	prefix=${name%%-*}
	dir=$(dir_of "$prefix")
	if [ -z "$dir" ] || [ ! -d "$dir/.git" ]; then
		echo "$name: no checkout for '${prefix}' (scripts/sync-upstream.sh first)" >&2
		rc=1
		continue
	fi

	# already applied? (reverse applies cleanly, forward does not)
	if git -C "$dir" apply --reverse --check "$p" >/dev/null 2>&1; then
		if [ "$MODE" = revert ]; then
			git -C "$dir" apply --reverse "$p"
			echo "$name: reverted"
		else
			echo "$name: already applied"
		fi
		continue
	fi

	if ! git -C "$dir" apply --check "$p" >/dev/null 2>&1; then
		echo "$name: does NOT apply to $(git -C "$dir" rev-parse --short HEAD) -- re-read it against upstream" >&2
		rc=1
		continue
	fi

	case "$MODE" in
		check) echo "$name: applies cleanly" ;;
		apply) git -C "$dir" apply "$p"; echo "$name: applied" ;;
		revert) echo "$name: not applied, nothing to revert" ;;
	esac
done
exit "$rc"
