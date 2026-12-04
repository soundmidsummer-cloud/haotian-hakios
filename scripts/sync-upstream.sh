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
[ "${1:-}" = "--check" ] && CHECK=1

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
		have=$(git ls-remote "$repo" "$ref" 2>/dev/null | awk '{print $1}')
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
		git -C "$dir" fetch --quiet --depth 1 origin "$sha" 2>/dev/null || git -C "$dir" fetch --quiet origin
	else
		git init -q "$dir"
		git -C "$dir" remote add origin "$repo"
		git -C "$dir" fetch --quiet --depth 1 origin "$sha" 2>/dev/null || git -C "$dir" fetch --quiet origin
	fi
	git -C "$dir" checkout -q --detach "$sha" 2>/dev/null || {
		echo "$name: $sha not reachable; fetching $ref" >&2
		git -C "$dir" fetch --quiet origin "$ref"
		git -C "$dir" checkout -q --detach FETCH_HEAD
	}
	printf '%-22s %-8s %s (%s)\n' "$name" "ready" "$(git -C "$dir" rev-parse --short HEAD)" "$role"
done

if [ "$CHECK" = 1 ] && [ "$rc" != 0 ]; then
	echo
	echo "an upstream pin moved: review the diff, then update upstream.lock deliberately." >&2
fi
exit "$rc"
