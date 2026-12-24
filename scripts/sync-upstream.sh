#!/usr/bin/env bash
# Fetch the upstream repositories this port is built against, at the SHAs in upstream.lock.
#
#   scripts/sync-upstream.sh            # fetch/refresh every entry, print what changed
#   scripts/sync-upstream.sh --check    # change nothing; exit 1 if a pinned SHA moved upstream
#
# Nothing here writes to the phone.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOCK="$ROOT/upstream.lock"
DEST="$ROOT/upstream"
CHECK=0
case "${1:-}" in
	"") ;;
	--check) CHECK=1 ;;
	-h|--help)
		echo "usage: $0 [--check]" >&2
		exit 0
		;;
	*)
		echo "sync-upstream.sh: unknown option: $1" >&2
		echo "usage: $0 [--check]" >&2
		exit 2
		;;
esac
if [ $# -gt 1 ]; then
	echo "sync-upstream.sh: unexpected extra argument: $2" >&2
	exit 2
fi

# Read the lock without tomllib-only dependencies (bash 3.2 on macOS included).
entry() { # entry <section> <key>
	awk -v sec="[$1]" -v key="$2" '
		$0 == sec { insec = 1; next }
		/^\[/     { insec = 0 }
		insec && $0 ~ "^" key "[ \t]*=" {
			sub("^" key "[ \t]*=[ \t]*", ""); gsub(/[ \t]+$/, ""); print; exit
		}' "$LOCK"
}

[ -f "$LOCK" ] || { echo "no upstream.lock" >&2; exit 1; }
mkdir -p "$DEST"

rc=0
for sec in $(grep -oE '^\[[^]]+\]' "$LOCK" | tr -d '[]'); do
	repo=$(entry "$sec" repo); ref=$(entry "$sec" ref); sha=$(entry "$sec" sha); role=$(entry "$sec" role)
	[ -n "$repo" ] || continue
	name=${sec#reference.}
	dir="$DEST/$name"

	if [ "$CHECK" = 1 ]; then
		# A ref is a branch head (refs/heads/REF) or an annotated/lightweight tag (refs/tags/REF,
		# peeled to its commit when annotated, as xnu-uefi's v0.8.0 is).
		have=$(git ls-remote "$repo" "refs/heads/$ref" 2>/dev/null | awk 'NR==1 {print $1}')
		if [ -z "$have" ]; then
			have=$(git ls-remote "$repo" "refs/tags/$ref^{}" 2>/dev/null | awk 'NR==1 {print $1}')
		fi
		if [ -z "$have" ]; then
			have=$(git ls-remote "$repo" "refs/tags/$ref" 2>/dev/null | awk 'NR==1 {print $1}')
		fi
		if [ "$have" = "$sha" ]; then
			printf '%-22s %-6s %s (%s)\n' "$name" "same" "${sha:0:10}" "$role"
		else
			printf '%-22s %-6s pinned %s, upstream %s (%s)\n' \
				"$name" "MOVED" "${sha:0:10}" "${have:0:10}" "$role"
			rc=1
		fi
		continue
	fi

	if [ -d "$dir/.git" ]; then
		if [ -n "$(git -C "$dir" status --porcelain --untracked-files=no)" ]; then
			echo "$name: working tree at $dir has local modifications; clean or reset it before syncing" >&2
			exit 1
		fi
		git -C "$dir" fetch --quiet --depth 1 origin "$sha" 2>/dev/null || git -C "$dir" fetch --quiet origin "$ref"
	else
		git init -q "$dir"
		git -C "$dir" remote add origin "$repo"
		git -C "$dir" fetch --quiet --depth 1 origin "$sha" 2>/dev/null || git -C "$dir" fetch --quiet origin "$ref"
	fi
	if ! git -C "$dir" cat-file -e "${sha}^{commit}" 2>/dev/null; then
		echo "$name: pinned SHA $sha not found on $repo ($ref)" >&2
		exit 1
	fi
	git -C "$dir" checkout -q --detach "$sha"
	printf '%-22s %-8s %s (%s)\n' "$name" "ready" "$(git -C "$dir" rev-parse --short HEAD)" "$role"
done

if [ "$CHECK" = 1 ] && [ "$rc" != 0 ]; then
	echo
	echo "an upstream pin moved: review the diff, then update upstream.lock deliberately." >&2
fi
exit "$rc"
