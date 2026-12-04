#!/usr/bin/env bash
# Apply patches/*.patch sequentially to the upstream checkouts fetched by scripts/sync-upstream.sh.
#
#   scripts/apply-patches.sh            # apply every patch in order, skipping if the full series is already applied
#   scripts/apply-patches.sh --check    # apply nothing; verify the full series applies sequentially in order
#   scripts/apply-patches.sh --revert   # revert applied patches in reverse order (NNNN -> 0001)
#
# Each patch is named <checkout>-NNNN-<slug>.patch, so `opencore-0001-...` goes to upstream/bootloader
# and `kernel-0001-...` goes to upstream/kernel.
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

dir_of() {
	case "$1" in
		opencore|bootloader) echo "$UP/bootloader" ;;
		kernel) echo "$UP/kernel" ;;
		*) echo "" ;;
	esac
}

shopt -s nullglob
all_patches=("$ROOT"/patches/*.patch)
[ ${#all_patches[@]} -gt 0 ] || { echo "no patches in $ROOT/patches"; exit 0; }

rc=0
for group in kernel opencore; do
	dir=$(dir_of "$group")
	group_patches=("$ROOT"/patches/"$group"-*.patch)
	[ ${#group_patches[@]} -gt 0 ] || continue

	if [ -z "$dir" ] || [ ! -d "$dir/.git" ]; then
		echo "$group: no checkout at $dir (run scripts/sync-upstream.sh first)" >&2
		rc=1
		continue
	fi

	case "$MODE" in
		check)
			# If working tree is clean at pinned HEAD, test the whole sequential series at once.
			if [ -z "$(git -C "$dir" status --porcelain)" ]; then
				if git -C "$dir" apply --check "${group_patches[@]}"; then
					for p in "${group_patches[@]}"; do
						echo "$(basename "$p"): applies cleanly (sequential)"
					done
				else
					echo "$group: sequential patch series FAILED against $(git -C "$dir" rev-parse --short HEAD)" >&2
					rc=1
				fi
			else
				# Already applied in working tree? Check reverse in reverse order.
				rev_patches=()
				for (( idx=${#group_patches[@]}-1; idx>=0; idx-- )); do
					rev_patches+=("${group_patches[$idx]}")
				done
				if git -C "$dir" apply --reverse --check "${rev_patches[@]}" >/dev/null 2>&1; then
					for p in "${group_patches[@]}"; do
						echo "$(basename "$p"): already applied (verified)"
					done
				else
					echo "$group: checkout $dir has dirty/partial state; run --revert or sync-upstream.sh first" >&2
					rc=1
				fi
			fi
			;;
		apply)
			rev_patches=()
			for (( idx=${#group_patches[@]}-1; idx>=0; idx-- )); do
				rev_patches+=("${group_patches[$idx]}")
			done
			if [ -n "$(git -C "$dir" status --porcelain)" ] && git -C "$dir" apply --reverse --check "${rev_patches[@]}" >/dev/null 2>&1; then
				for p in "${group_patches[@]}"; do
					echo "$(basename "$p"): already applied"
				done
				continue
			fi
			for p in "${group_patches[@]}"; do
				name=$(basename "$p")
				if git -C "$dir" apply --whitespace=nowarn "$p"; then
					echo "$name: applied"
				else
					echo "$name: FAILED to apply to $(git -C "$dir" rev-parse --short HEAD)" >&2
					rc=1
					break
				fi
			done
			;;
		revert)
			for (( idx=${#group_patches[@]}-1; idx>=0; idx-- )); do
				p="${group_patches[$idx]}"
				name=$(basename "$p")
				if git -C "$dir" apply --reverse --check "$p" >/dev/null 2>&1; then
					git -C "$dir" apply --reverse "$p"
					echo "$name: reverted"
				else
					echo "$name: not applied, nothing to revert"
				fi
			done
			;;
	esac
done
exit "$rc"
