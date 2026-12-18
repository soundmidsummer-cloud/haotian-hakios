#!/usr/bin/env bash
# Host-side selftest of OpenDuet's DWC3 gadget and UEFI USB device protocol (no phone needed).
#
# tools/duet_usb_selftest.c includes Platform/OpenDuet/DuetUsbGadget.c and drives it against a small model of
# the DWC3 controller: enumeration, control transfers, bulk OUT/IN, stalls, reset and disconnect.
#   bash scripts/test-duet-usb.sh                  # host compiler: cc / clang / gcc
#   DUET_USB_WASM=1 bash scripts/test-duet-usb.sh  # clang --target=wasm32 + node (where no native toolchain)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/tools/duet_usb_selftest.c"
INC="$ROOT/upstream/bootloader/Platform/OpenDuet"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if [ "${DUET_USB_WASM:-0}" = "1" ]; then
	CLANG=${CLANG:-clang}
	NODE=${NODE:-node}
	"$CLANG" --target=wasm32 -nostdlib -O1 -Wall -Wextra -Werror -fno-builtin -ffreestanding -DDUET_WASM \
		-I "$INC" "$SRC" \
		-Wl,--no-entry -Wl,--export=test_main -Wl,--export=test_log_ptr -Wl,--export=test_log_len_fn \
		-o "$TMP/selftest.wasm"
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
	echo "test-duet-usb.sh: no host C compiler found (set CC=...)" >&2
	exit 2
fi
"$CC" -O1 -Wall -Wextra -Werror -fno-builtin -ffreestanding -I "$INC" "$SRC" -o "$TMP/test-duet-usb"
"$TMP/test-duet-usb"
