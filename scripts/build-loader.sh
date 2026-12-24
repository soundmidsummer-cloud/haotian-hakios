#!/usr/bin/env bash
# Build loader.efi on Windows (Git Bash) with LLVM for Windows.
#
#   scripts/build-loader.sh [PATH-TO-KERNEL-CHECKOUT]     (default: upstream/kernel)
#
# Thin launcher: the build itself, the haotian pin/board/flags checks and the PE validation live in
# boot/xnuloader/build.sh (one implementation for Windows and macOS CI). This wrapper only finds the
# Windows LLVM toolchain and puts it on PATH; boot/xnuloader/build.sh supplies the MSYS linker-flag
# wrapper (lld-link accepts -option as well as /option, so Git Bash cannot rewrite them as paths).
# Output: <kernel>/arch/arm64/boot/loader.efi (+ loader.sha256, loader.build.json).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
KERNEL=${1:-$ROOT/upstream/kernel}

[ -d "$KERNEL" ] || { echo "no kernel checkout at $KERNEL (scripts/sync-upstream.sh)" >&2; exit 1; }
[ -f "$KERNEL/arch/arm64/boot/build.sh" ] || { echo "$KERNEL does not look like the kernel repository" >&2; exit 1; }

LLVM_BIN=""
for c in "/c/Program Files/LLVM/bin" "/c/Program Files (x86)/LLVM/bin"; do
	[ -x "$c/clang.exe" ] && LLVM_BIN=$c && break
done
[ -n "$LLVM_BIN" ] || { echo "LLVM for Windows not found (need clang.exe + lld-link.exe)" >&2; exit 1; }

export PATH="$LLVM_BIN:$PATH"
export LOADER_CC=${LOADER_CC:-clang}
# This port's payload area: the loader's own default is 0xF0000000, which hangs on haotian (H-54).
# boot/xnuloader/build.sh enforces the same two flags as the CI workflow.
export LOADER_CFLAGS="${LOADER_CFLAGS:--DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL}"
unset MSYS_NO_PATHCONV MSYS2_ARG_CONV_EXCL 2>/dev/null || true

bash "$ROOT/boot/xnuloader/build.sh" --kernel "$KERNEL"
