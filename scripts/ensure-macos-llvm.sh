#!/usr/bin/env bash
# All three macOS jobs consume the same release. A cache timeout may leave a partial tree.
set -euo pipefail
dest="$HOME/llvm-19.1.7"
url=https://github.com/llvm/llvm-project/releases/download/llvmorg-19.1.7/LLVM-19.1.7-macOS-X64.tar.xz

complete() {
	local tool
	for tool in clang ld.lld ld64.lld lld-link llvm-objcopy llvm-objdump; do
		[ -x "$1/bin/$tool" ] || return 1
	done
	"$1/bin/clang" --version | grep -F '19.1.7' >/dev/null
}

if complete "$dest"; then exit 0; fi
stage=$(mktemp -d "$HOME/.llvm-stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
# GitHub release asset size. Never extract an incomplete stream into the cache.
for attempt in 1 2 3; do
	mkdir "$stage/tree-$attempt"
	if curl -fsSL --connect-timeout 30 --max-time 600 -o "$stage/archive" "$url" &&
	    [ "$(wc -c < "$stage/archive")" -eq 1574721180 ] &&
	    tar -xJf "$stage/archive" --strip-components=1 -C "$stage/tree-$attempt" &&
	    complete "$stage/tree-$attempt"; then
		if [ -e "$dest" ]; then mv "$dest" "$stage/incomplete"; fi
		mv "$stage/tree-$attempt" "$dest"
		exit 0
	fi
	rm -rf "$stage/tree-$attempt" "$stage/archive"
	echo "LLVM download or extraction failed (attempt $attempt)" >&2
done
exit 1
