#!/usr/bin/env bash
# Host-side selftest of OpenDuet's USB hardware chain (SPMI v7 / PMIH010x eUSB2 repeater), no phone needed.
#
# tools/duet_usb_hw_selftest.c includes Platform/OpenDuet/DuetUsbHw.c against a sparse model of the SPMI
# arbiter, and checks that haotian's 12-pair qcom,param-override-seq (H-147) is written in full.
#   bash scripts/test-duet-usb-hw.sh                  # host compiler: cc / clang / gcc
#   DUET_USB_WASM=1 bash scripts/test-duet-usb-hw.sh  # clang --target=wasm32 + node (where no native toolchain)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/tools/duet_usb_hw_selftest.c"
INC="$ROOT/upstream/bootloader/Platform/OpenDuet"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

CFLAGS=(-O1 -Wall -Wextra -Werror -Wno-unused-function -fno-builtin -ffreestanding -I "$INC")

if [ "${DUET_USB_WASM:-0}" = "1" ]; then
	CLANG=${CLANG:-clang}
	NODE=${NODE:-node}
	"$CLANG" --target=wasm32 -nostdlib "${CFLAGS[@]}" -DDUET_WASM \
		-Wl,--no-entry -Wl,--export=test_main -Wl,--export=test_log_ptr -Wl,--export=test_log_len_fn \
		"$SRC" -o "$TMP/selftest.wasm"
	"$NODE" -e '
const fs = require("fs");
const bytes = fs.readFileSync(process.argv[1]);
WebAssembly.instantiate(bytes, {}).then(({ instance }) => {
  const ex = instance.exports;
  const rc = ex.test_main();
  const ptr = ex.test_log_ptr(), len = ex.test_log_len_fn();
  process.stdout.write(Buffer.from(new Uint8Array(ex.memory.buffer, ptr, len)).toString("utf8"));
  process.exit(rc === 0 ? 0 : 1);
}).catch((e) => { console.error(e); process.exit(2); });
' "$TMP/selftest.wasm"
	exit $?
fi

CC=${CC:-}
if [ -z "$CC" ]; then
	for c in clang cc gcc; do
		if command -v "$c" >/dev/null 2>&1; then
			CC=$c
			break
		fi
	done
fi
if [ -z "$CC" ]; then
	echo "test-duet-usb-hw.sh: no host C compiler found (set CC=...)" >&2
	exit 2
fi
"$CC" "${CFLAGS[@]}" "$SRC" -o "$TMP/test-duet-usb-hw"
"$TMP/test-duet-usb-hw"
