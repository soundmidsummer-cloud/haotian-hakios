#!/usr/bin/env bash
# Download the macOS CI build artifact (kernel + loader + OpenDuet + OpenLaunchd root.img),
# verify SHA-256 digests, install into upstream/bootloader/out/haotian/EFI, validate, and pack boot.img.
#
#   scripts/fetch-ci-and-pack.sh [--run-id RUN_ID] [--branch BRANCH] [--keep-config]
#
# Prerequisite on the laptop:
#   - `gh` authenticated to GitHub
#   - `upstream/bootloader/out/haotian/dump` already captured once from the phone (`./opencore dump --root`)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPO="soundmidsummer-cloud/haotian-hakios"
RUN_ID=""
KEEP_CONFIG=0
BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")

while [ $# -gt 0 ]; do
	case "$1" in
		--run-id) RUN_ID="$2"; shift 2 ;;
		--branch) BRANCH="$2"; shift 2 ;;
		--keep-config) KEEP_CONFIG=1; shift ;;
		*) echo "usage: $0 [--run-id RUN_ID] [--branch BRANCH] [--keep-config]" >&2; exit 2 ;;
	esac
done

command -v gh >/dev/null 2>&1 || { echo "gh CLI is required to download CI artifacts" >&2; exit 1; }
PY=$(command -v python3 || command -v python)
[ -n "$PY" ] || { echo "python3 is required" >&2; exit 1; }

echo "== 1. Syncing pinned upstreams and applying patches =="
bash "$ROOT/scripts/sync-upstream.sh"
bash "$ROOT/scripts/apply-patches.sh"

# Ensure haotian board package is staged inside upstream/kernel/arch/arm64/boot/dts/haotian
STAGE_PKG="$ROOT/work/pkg-stage/haotian"
mkdir -p "$STAGE_PKG"
cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$STAGE_PKG/"
"$PY" "$ROOT/upstream/kernel/tools/device.py" add --from "$ROOT/work/pkg-stage"

if [ -z "$RUN_ID" ]; then
	echo "== 2. Finding latest successful kernel CI run on branch '$BRANCH' =="
	RUN_ID=$(gh run list --repo "$REPO" --workflow kernel-macos.yml --branch "$BRANCH" --status success --limit 1 --json databaseId --jq '.[0].databaseId')
	if [ -z "$RUN_ID" ] || [ "$RUN_ID" = "null" ]; then
		echo "no successful kernel-macos.yml run found on branch '$BRANCH' (pass --run-id ID)" >&2
		exit 1
	fi
fi
echo "   using workflow run: $RUN_ID"

ART_DIR="$ROOT/work/ci-artifact/$RUN_ID"
rm -rf "$ART_DIR"
mkdir -p "$ART_DIR"
gh run download "$RUN_ID" --repo "$REPO" --dir "$ART_DIR"

KERNEL_BIN=$(find "$ART_DIR" -name "mach.development.bcm2837" | head -n 1)
LOADER_BIN=$(find "$ART_DIR" -name "loader.efi" | head -n 1)
DUET_BIN=$(find "$ART_DIR" -name "OpenDuet.bin" | head -n 1)
LAUNCHD_BIN=$(find "$ART_DIR" -name "launchd" | head -n 1)
ROOT_IMG=$(find "$ART_DIR" -name "root.img" | head -n 1)

if [ ! -f "$KERNEL_BIN" ] || [ ! -f "$LOADER_BIN" ]; then
	echo "artifact missing kernel or loader.efi" >&2
	exit 1
fi

echo "== 3. Verifying SHA-256 digests =="
"$PY" - "$ART_DIR" "$KERNEL_BIN" "$LOADER_BIN" <<'PY'
import hashlib, pathlib, sys
art = pathlib.Path(sys.argv[1])
for p_str, sha_name in ((sys.argv[2], "kernel.sha256"), (sys.argv[3], "loader.sha256")):
    p = pathlib.Path(p_str)
    actual = hashlib.sha256(p.read_bytes()).hexdigest()
    matches = list(art.rglob(sha_name))
    if matches:
        expected = matches[0].read_text().split()[0].strip()
        assert actual == expected, f"{p.name} sha256 mismatch: {actual} != {expected}"
    print(f"   ok  {p.name:28s} {actual}")
PY

OC_DIR="$ROOT/upstream/bootloader"
DUMP_DIR="$OC_DIR/out/haotian/dump"
EFI_DIR="$OC_DIR/out/haotian/EFI"

if [ ! -d "$DUMP_DIR" ] && [ -d "$OC_DIR/out/mivendor/dump" ]; then
	DUMP_DIR="$OC_DIR/out/mivendor/dump"
fi

if [ ! -d "$DUMP_DIR" ]; then
	echo "NOTE: no phone dump at $OC_DIR/out/haotian/dump yet."
	echo "      With the phone connected in Android (USB debugging + KSU root), run:"
	echo "        cd upstream/bootloader && ./opencore dump --root"
	echo "      Then re-run this script."
	exit 0
fi

# Unless --keep-config is passed, refresh config.plist, startup.sh, and DeviceTree cleanly from repo truth
# while preserving OC/Logs and OC/Darwin untouched.
if [ "$KEEP_CONFIG" -eq 0 ] && [ -d "$EFI_DIR/OC" ]; then
	if [ -f "$EFI_DIR/OC/config.plist" ]; then
		cp "$EFI_DIR/OC/config.plist" "$EFI_DIR/OC/config.plist.prev"
		rm -f "$EFI_DIR/OC/config.plist"
	fi
	rm -f "$EFI_DIR/OC/Tools/startup.sh" "$EFI_DIR/OC/DeviceTree/"*.dts* "$EFI_DIR/OC/DeviceTree/"*.made
fi

echo "== 4. Building / updating EFI folder at $EFI_DIR =="
(
	cd "$OC_DIR"
	"$PY" -m Platform.OpenCore build "$DUMP_DIR" --out "$OC_DIR/out/haotian" \
		--hakios "$ROOT/upstream/kernel" --kernel "$KERNEL_BIN" --loader "$LOADER_BIN"
)

# Force authoritative board.dts & soc.dtsi (with tlmm = 0x0f100000 fix) into EFI/OC/DeviceTree
mkdir -p "$EFI_DIR/OC/DeviceTree"
cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$EFI_DIR/OC/DeviceTree/"
rm -f "$EFI_DIR/OC/DeviceTree/"*.made

# Install CI-built OpenDuet and OpenLaunchd/root.img (so Windows hosts without ld64.lld still get a 0755 launchd!)
if [ -n "$DUET_BIN" ] && [ -f "$DUET_BIN" ]; then
	cp "$DUET_BIN" "$EFI_DIR/OC/UEFI/OpenDuet.bin"
fi
if [ -n "$LAUNCHD_BIN" ] && [ -f "$LAUNCHD_BIN" ]; then
	mkdir -p "$EFI_DIR/OC/RamDisk"
	cp "$LAUNCHD_BIN" "$EFI_DIR/OC/RamDisk/launchd"
	chmod 755 "$EFI_DIR/OC/RamDisk/launchd" 2>/dev/null || true
fi
if [ -n "$ROOT_IMG" ] && [ -f "$ROOT_IMG" ]; then
	mkdir -p "$EFI_DIR/OC/RamDisk"
	cp "$ROOT_IMG" "$EFI_DIR/OC/RamDisk/root.img"
fi

# Refresh EFI file hashes and rebuild root.img (using OcRamDiskLib's LF 0755 manifest)
(
	cd "$OC_DIR"
	"$PY" -c "from pathlib import Path; from Library import OcConfigurationLib as C, OcRamDiskLib; efi = Path('out/haotian/EFI'); OcRamDiskLib.make(efi, Path('../kernel'), search=False); C.refresh_files(efi)"
	"$PY" -m Platform.OpenCore validate "$EFI_DIR"
	"$PY" -m Platform.OpenCore pack "$EFI_DIR"
	"$PY" -m Platform.OpenCore info "$OC_DIR/out/haotian/boot.img"
)

echo
echo "READY: $OC_DIR/out/haotian/boot.img"
echo "Boot from RAM (zero flash writes): bash scripts/boot-now.sh"
