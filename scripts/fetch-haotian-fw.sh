#!/usr/bin/env bash
# Fetch and verify the 4 Xiaomi 15 Pro (haotian / SM8750 / Adreno 830) GPU firmware files
# from their verified Google Drive File IDs into work/fw/ (or --out DIR), and write SHA256SUMS.
#
# Verified File ID -> actual Drive filename mapping (cross-checked against Google Drive
# Content-Disposition headers and haotian hardware evidence H-84 / H-121 / H-128):
#   gen80000_zap.mbn  <- 19b6o-JWaEcZkNR6DeDmcDiOts0e_LxLp  (12,088 B, ELF32 DSP6, H-84 e8890669...)
#   gen80000_gmu.bin  <- 1w4c6m5yTYEbZySL8uK1Ztt3V5acupbdt  (88,896 B, H-121/H-128)
#   gen80000_sqe.fw   <- 1z3EUtlW5PhoPLiF1zOkFvizMdXm7DtOA  (111,892 B, H-121/H-128)
#   gen80000_aqe.fw   <- 1g3km1cCkEz2EIfOrEYQTAivQyf2PVFjh  (25,340 B, Step 11 AQE)
#
# Safety rules:
#   - Private device binaries: NEVER commit to git, NEVER upload as public CI artifacts.
#   - Never prints binary contents or credentials; fails closed on any access/format/hash error.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT_DIR="$ROOT/work/fw"
METHOD="auto"
REPEAT_CHECK=0
CHECK_BASELINE=1

usage() {
	cat <<'EOF'
Usage: scripts/fetch-haotian-fw.sh [OPTIONS]

Options:
  --out DIR            Output firmware directory (default: work/fw)
  --method MODE        Download backend: auto | gdown | curl | gdrive (default: auto)
  --repeat-check       Download each File ID twice and verify identical SHA256
  --no-baseline-check  Record hashes without checking against confirmed haotian baseline
  -h, --help           Show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--out) [ $# -ge 2 ] || { echo "fetch-haotian-fw.sh: --out requires a value" >&2; exit 2; }; OUT_DIR="$2"; shift 2 ;;
		--method) [ $# -ge 2 ] || { echo "fetch-haotian-fw.sh: --method requires a value" >&2; exit 2; }; METHOD="$2"; shift 2 ;;
		--repeat-check) REPEAT_CHECK=1; shift ;;
		--no-baseline-check) CHECK_BASELINE=0; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "fetch-haotian-fw.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

case "$METHOD" in
	auto|gdown|curl|gdrive) ;;
	*) echo "fetch-haotian-fw.sh: invalid --method '$METHOD' (use auto|gdown|curl|gdrive)" >&2; exit 2 ;;
esac

PY=$(command -v python3 || command -v python || true)
[ -n "$PY" ] || { echo "fetch-haotian-fw.sh: python3 is required" >&2; exit 1; }

# Exact verified haotian SM8750 / Adreno 830 GPU firmware table:
#   NAME|FILE_ID|CONFIRMED_SHA256|EXPECTED_BYTES
FW_SPECS=(
	"gen80000_zap.mbn|19b6o-JWaEcZkNR6DeDmcDiOts0e_LxLp|e88906693d8f8663789d66e35bc67cbfc2df2571657b8cabec25dbc73e0d5160|12088"
	"gen80000_gmu.bin|1w4c6m5yTYEbZySL8uK1Ztt3V5acupbdt|1ad8175e6cd01ea76c64d20b83600038c52dd29844b48d57b11b769b038863a5|88896"
	"gen80000_sqe.fw|1z3EUtlW5PhoPLiF1zOkFvizMdXm7DtOA|9c8f009bea112d7c06dd2ccb67e889999459e53b92f0f4859f5ea0db067ad6b5|111892"
	"gen80000_aqe.fw|1g3km1cCkEz2EIfOrEYQTAivQyf2PVFjh|f04cb97e1e629b9003a26c5670b8f7e5b7bfeca95d35b2abd581fd8672efed20|25340"
)

choose_backend() {
	if [ "$METHOD" != "auto" ]; then
		echo "$METHOD"
		return 0
	fi
	if command -v gdown >/dev/null 2>&1; then
		echo "gdown"
	elif command -v curl >/dev/null 2>&1; then
		echo "curl"
	elif command -v gdrive >/dev/null 2>&1; then
		echo "gdrive"
	else
		echo "fetch-haotian-fw.sh: none of gdown, curl, or gdrive is installed" >&2
		exit 1
	fi
}

BACKEND=$(choose_backend)
if [ "$BACKEND" = "gdown" ] && ! command -v gdown >/dev/null 2>&1; then
	echo "fetch-haotian-fw.sh: gdown not found on PATH" >&2
	exit 1
fi
if [ "$BACKEND" = "curl" ] && ! command -v curl >/dev/null 2>&1; then
	echo "fetch-haotian-fw.sh: curl not found on PATH" >&2
	exit 1
fi
if [ "$BACKEND" = "gdrive" ] && ! command -v gdrive >/dev/null 2>&1; then
	echo "fetch-haotian-fw.sh: gdrive CLI not found on PATH" >&2
	exit 1
fi

check_remote_name() {
	local fid="$1" expected="$2" actual=""
	if command -v curl >/dev/null 2>&1; then
		local hdr
		hdr=$(curl -sSI -L "https://drive.usercontent.google.com/download?id=${fid}&export=download&confirm=t" \
			| grep -i '^content-disposition:' | tr -d '\r' | tail -n 1 || true)
		if [ -n "$hdr" ]; then
			actual=$("$PY" - "$hdr" <<'PY'
import re, sys
h = sys.argv[1]
m = re.search(r'filename="([^"]+)"', h) or re.search(r'filename=([^;\s]+)', h)
print(m.group(1) if m else "")
PY
)
		fi
	fi
	if [ -z "$actual" ] && command -v gdrive >/dev/null 2>&1; then
		actual=$(gdrive readonly info "$fid" --json 2>/dev/null | "$PY" -c 'import json,sys; print(json.load(sys.stdin).get("name",""))' 2>/dev/null || true)
	fi
	if [ -z "$actual" ]; then
		echo "FAIL: unable to verify remote Google Drive filename for File ID $fid (access denied, quota exceeded, or confirmation page?)" >&2
		exit 1
	fi
	if [ "$actual" != "$expected" ]; then
		echo "FAIL: Google Drive File ID $fid has actual filename '$actual', expected '$expected'" >&2
		exit 1
	fi
}

download_one() {
	local fid="$1" dest="$2"
	rm -f "$dest"
	case "$BACKEND" in
		gdown)
			gdown --quiet "https://drive.google.com/uc?id=${fid}" -O "$dest"
			;;
		curl)
			local http_code
			http_code=$(curl -sSL --fail -o "$dest" -w "%{http_code}" \
				"https://drive.usercontent.google.com/download?id=${fid}&export=download&confirm=t")
			if [ "$http_code" != "200" ]; then
				echo "FAIL: HTTP $http_code downloading File ID $fid" >&2
				rm -f "$dest"
				exit 1
			fi
			;;
		gdrive)
			gdrive readonly download "$fid" --out "$dest" >/dev/null
			;;
	esac
	if [ ! -s "$dest" ]; then
		echo "FAIL: downloaded file is missing or empty for File ID $fid" >&2
		rm -f "$dest"
		exit 1
	fi
}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/fw" "$STAGE/repeat"

echo "== Fetching Xiaomi 15 Pro (haotian) Adreno 830 GPU firmware (backend=$BACKEND) =="
NOW_UTC=$("$PY" -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')
SUMS_TMP="$STAGE/SHA256SUMS"
{
	echo "# Xiaomi 15 Pro (haotian / SM8750 / Adreno 830) GPU firmware SHA256SUMS"
	echo "# Generated: $NOW_UTC (backend=$BACKEND)"
	echo "# Columns below standard checksums: # meta <filename> file_id=<id> bytes=<size> sha256=<hash> downloaded_at=<utc> status=PASS"
} > "$SUMS_TMP"

for spec in "${FW_SPECS[@]}"; do
	IFS='|' read -r name fid base_sha base_bytes <<< "$spec"
	check_remote_name "$fid" "$name"

	target="$STAGE/fw/$name"
	download_one "$fid" "$target"

	# Strict binary format, size, and baseline verification (never prints raw bytes)
	read -r actual_sha actual_bytes fmt_label <<< "$("$PY" - "$target" "$name" "$base_sha" "$base_bytes" "$CHECK_BASELINE" <<'PY'
import hashlib, pathlib, struct, sys

p = pathlib.Path(sys.argv[1])
name = sys.argv[2]
base_sha = sys.argv[3]
base_bytes = int(sys.argv[4])
check_base = int(sys.argv[5])

data = p.read_bytes()
size = len(data)
if size == 0:
    sys.exit(f"FAIL: {name}: empty file")
head = data[:256].lstrip()
if head.startswith((b"<html", b"<!DOCTYPE", b"<!doctype", b"<?xml")):
    sys.exit(f"FAIL: {name}: received HTML/XML instead of firmware binary (Google Drive confirmation/quota/auth page)")

if name == "gen80000_zap.mbn":
    if size < 4096 or data[:6] != b"\x7fELF\x01\x01":
        sys.exit(f"FAIL: {name}: expected ELF32 little-endian image (>=4096 B), got {size} B")
    e_machine = struct.unpack_from("<H", data, 18)[0]
    if e_machine != 0xA4:
        sys.exit(f"FAIL: {name}: unexpected ELF e_machine={e_machine:#x} (expected 0xa4 QUALCOMM DSP6)")
    fmt = "ELF32-QCOM-DSP6"
elif name == "gen80000_gmu.bin":
    if size < 4096 or (size % 4) != 0 or data[:4] != b"\x00\x00\x00\x00":
        sys.exit(f"FAIL: {name}: invalid GMU firmware container ({size} B)")
    fmt = "QCOM-GMU-BIN"
elif name in ("gen80000_sqe.fw", "gen80000_aqe.fw"):
    if size < 4096 or (size % 4) != 0:
        sys.exit(f"FAIL: {name}: invalid Adreno microcode binary ({size} B)")
    fmt = "ADRENO-UCODE-FW"
else:
    sys.exit(f"FAIL: unexpected firmware filename: {name}")

digest = hashlib.sha256(data).hexdigest()
if check_base:
    if digest != base_sha:
        sys.exit(f"FAIL: {name}: sha256 {digest} != confirmed haotian baseline {base_sha}")
    if size != base_bytes:
        sys.exit(f"FAIL: {name}: size {size} != confirmed haotian baseline {base_bytes}")

print(digest, size, fmt)
PY
)"

	if [ "$REPEAT_CHECK" -eq 1 ]; then
		rtarget="$STAGE/repeat/$name"
		download_one "$fid" "$rtarget"
		rsha=$("$PY" -c 'import hashlib, pathlib, sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())' "$rtarget")
		if [ "$rsha" != "$actual_sha" ]; then
			echo "FAIL: $name repeat download mismatch: $rsha != $actual_sha" >&2
			exit 1
		fi
	fi

	printf '  ok   %-18s %7s B  %-15s  id=%s  sha256=%s\n' "$name" "$actual_bytes" "$fmt_label" "$fid" "$actual_sha"
	printf '# meta %s file_id=%s bytes=%s sha256=%s downloaded_at=%s status=PASS\n' \
		"$name" "$fid" "$actual_bytes" "$actual_sha" "$NOW_UTC" >> "$SUMS_TMP"
	printf '%s  %s\n' "$actual_sha" "$name" >> "$SUMS_TMP"
done

mkdir -p "$OUT_DIR"
for spec in "${FW_SPECS[@]}"; do
	IFS='|' read -r name _ _ _ <<< "$spec"
	cp "$STAGE/fw/$name" "$OUT_DIR/$name"
done
cp "$SUMS_TMP" "$OUT_DIR/SHA256SUMS"

# Final self-verify in destination directory
(
	cd "$OUT_DIR"
	if command -v sha256sum >/dev/null 2>&1; then
		grep -v '^#' SHA256SUMS | sha256sum -c - >/dev/null
	else
		grep -v '^#' SHA256SUMS | shasum -a 256 -c - >/dev/null
	fi
)

echo "READY: $OUT_DIR (4 verified haotian GPU firmware files + SHA256SUMS)"
