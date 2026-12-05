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

# Return 0 when $1's working tree matches HEAD + sequential application of $2...
series_matches_worktree() {
	local repo=$1
	shift
	local idx_exp idx_cur tree_exp tree_cur p ok=0
	idx_exp=$(mktemp)
	idx_cur=$(mktemp)
	rm -f "$idx_exp" "$idx_cur"
	GIT_INDEX_FILE="$idx_exp" git -C "$repo" read-tree HEAD
	for p in "$@"; do
		if ! GIT_INDEX_FILE="$idx_exp" git -C "$repo" apply --cached --whitespace=nowarn "$p" >/dev/null 2>&1; then
			rm -f "$idx_exp" "$idx_cur"
			return 1
		fi
	done
	tree_exp=$(GIT_INDEX_FILE="$idx_exp" git -C "$repo" write-tree)
	GIT_INDEX_FILE="$idx_cur" git -C "$repo" read-tree HEAD
	GIT_INDEX_FILE="$idx_cur" git -C "$repo" add -A .
	tree_cur=$(GIT_INDEX_FILE="$idx_cur" git -C "$repo" write-tree)
	rm -f "$idx_exp" "$idx_cur"
	[ "$tree_exp" = "$tree_cur" ] && ok=1
	[ "$ok" = 1 ]
}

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
			# If working tree is clean at pinned HEAD, test the whole sequential series in a temp git index
			# (a single `git apply --check a.patch b.patch` rejects two patches that touch adjacent lines of one file).
			if [ -z "$(git -C "$dir" status --porcelain)" ]; then
				tmp_idx=$(mktemp)
				rm -f "$tmp_idx"
				GIT_INDEX_FILE="$tmp_idx" git -C "$dir" read-tree HEAD
				seq_ok=1
				for p in "${group_patches[@]}"; do
					if GIT_INDEX_FILE="$tmp_idx" git -C "$dir" apply --cached --whitespace=nowarn "$p"; then
						echo "$(basename "$p"): applies cleanly (sequential)"
					else
						echo "$(basename "$p"): FAILED sequential check against $(git -C "$dir" rev-parse --short HEAD)" >&2
						seq_ok=0
						rc=1
						break
					fi
				done
				rm -f "$tmp_idx"
				[ "$seq_ok" = 1 ] || true
			else
				if series_matches_worktree "$dir" "${group_patches[@]}"; then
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
			if [ -n "$(git -C "$dir" status --porcelain)" ] && series_matches_worktree "$dir" "${group_patches[@]}"; then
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
