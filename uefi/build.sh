#!/usr/bin/env bash
# Build the provided OpenDuet UEFI module (uefi/repo = xnu-uefi v0.8.0 + uefi/patches/*).
#
#   uefi/build.sh [--source DIR] [--upstream DIR] [--out DIR] [--tests] [--check]
#
#   --source DIR    boot/opencore directory to build (default: uefi/repo/boot/opencore, the provided snapshot)
#   --upstream DIR  a clean oosexgang/xnu-uefi checkout: verify HEAD == upstream.lock [uefi].sha, apply
#                   uefi/patches/*.patch to it and build from DIR/boot/opencore instead (CI provenance path)
#   --out DIR       output directory (default: out-uefi)
#   --tests         also run the module's Python test-suite and SM8750 C host harness before building
#   --check         verify pins/sources/patches only, build nothing
#
# The UEFI source is NOT rewritten here: the adapter runs uefi/repo's own Library.OcDuetLib.build
# (clang --target=aarch64-none-elf, ld.lld -pie, llvm-objcopy -O binary) and checks the flat image.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=""
UPSTREAM=""
OUT="$ROOT/out-uefi"
RUN_TESTS=0
CHECK_ONLY=0

die() { echo "uefi/build.sh: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
	case "$1" in
		--source) [ $# -ge 2 ] || die "--source needs a directory"; SRC=$2; shift 2 ;;
		--upstream) [ $# -ge 2 ] || die "--upstream needs a directory"; UPSTREAM=$2; shift 2 ;;
		--out) [ $# -ge 2 ] || die "--out needs a directory"; OUT=$2; shift 2 ;;
		--tests) RUN_TESTS=1; shift ;;
		--check) CHECK_ONLY=1; shift ;;
		-h|--help)
			echo "usage: $0 [--source DIR] [--upstream DIR] [--out DIR] [--tests] [--check]" >&2
			exit 0
			;;
		*) die "unknown option: $1" ;;
	esac
done

LOCK="$ROOT/upstream.lock"
MODULE="$ROOT/uefi/module.json"
[ -f "$LOCK" ] || die "missing $LOCK"
[ -f "$MODULE" ] || die "missing $MODULE"

lock_entry() {
	awk -v sec="[$1]" -v key="$2" '
		$0 == sec { insec = 1; next }
		/^\[/     { insec = 0 }
		insec && $0 ~ "^" key "[ \t]*=" {
			sub("^" key "[ \t]*=[ \t]*", ""); gsub(/[ \t\r]+$/, ""); print; exit
		}' "$LOCK"
}
lock_sha=$(lock_entry uefi sha)
lock_ref=$(lock_entry uefi ref)
[ -n "$lock_sha" ] || die "upstream.lock has no [uefi] sha"

python3 - "$MODULE" "$lock_sha" "$lock_ref" <<'PY'
import json, sys
m = json.load(open(sys.argv[1], encoding='utf-8'))
u = m.get('upstream') or {}
if u.get('sha') != sys.argv[2]:
    sys.exit(f"uefi/module.json upstream.sha {u.get('sha')} != upstream.lock [uefi].sha {sys.argv[2]}")
if u.get('ref') != sys.argv[3]:
    sys.exit(f"uefi/module.json upstream.ref {u.get('ref')} != upstream.lock [uefi].ref {sys.argv[3]}")
ps = m.get('upstream', {}).get('patch_series', {})
series = ps.get('files') if isinstance(ps.get('files'), list) else ([ps] if ps.get('file') else [])
if not series or not all(isinstance(r, dict) and r.get('file') for r in series):
    sys.exit('uefi/module.json has no patch_series.files')
print(f"uefi: module manifest matches upstream.lock [uefi] {sys.argv[3]} {sys.argv[2][:10]}")
PY

apply_patches_to() { # apply_patches_to <upstream-dir>
	local dir=$1 p
	[ -d "$dir/.git" ] || die "--upstream $dir is not a git checkout of xnu-uefi"
	local head
	head=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
	[ "$head" = "$lock_sha" ] || die "upstream checkout HEAD ${head:-unknown} != upstream.lock [uefi].sha $lock_sha"
	if [ -n "$(git -C "$dir" status --porcelain)" ]; then
		die "upstream checkout $dir has local modifications; give a clean v0.8.0 checkout"
	fi
	shopt -s nullglob
	local patches=("$ROOT"/uefi/patches/*.patch)
	shopt -u nullglob
	[ ${#patches[@]} -gt 0 ] || die "no patches in uefi/patches"
	for p in "${patches[@]}"; do
		if [ "$CHECK_ONLY" = 1 ]; then
			git -C "$dir" apply --check --whitespace=nowarn "$p" || die "patch does not apply: ${p#$ROOT/}"
			echo "uefi: ${p#$ROOT/} applies cleanly to $head"
		else
			git -C "$dir" apply --whitespace=nowarn "$p" || die "patch failed: ${p#$ROOT/}"
			echo "uefi: applied ${p#$ROOT/}"
		fi
	done
}

if [ -n "$UPSTREAM" ]; then
	apply_patches_to "$UPSTREAM"
	SRC="$UPSTREAM/boot/opencore"
fi
[ -n "$SRC" ] || SRC="$ROOT/uefi/repo/boot/opencore"
[ -d "$SRC" ] || die "no UEFI source at $SRC"
[ -f "$SRC/Platform/OpenDuet/OpenDuet.c" ] || die "$SRC does not look like boot/opencore (Platform/OpenDuet/OpenDuet.c missing)"
[ -f "$SRC/Library/OcDuetLib.py" ] || die "$SRC/Library/OcDuetLib.py missing"

if [ "$CHECK_ONLY" = 1 ]; then
	echo "uefi check: ok (pin ${lock_sha:0:10}, source $SRC)"
	exit 0
fi

if [ "$RUN_TESTS" = 1 ]; then
	echo "uefi: running module Python tests"
	(cd "$SRC" && python3 -m unittest discover -s Utilities/tests)
	CC_BIN=${CC:-cc}
	if command -v "$CC_BIN" >/dev/null 2>&1; then
		echo "uefi: running SM8750 host harness ($CC_BIN)"
		HARNESS_DIR="$SRC/Utilities/tests/sm8750"
		TMP_BIN=$(mktemp "${TMPDIR:-/tmp}/sm8750_host_test.XXXXXX")
		"$CC_BIN" -std=c11 -O2 -Wall -Wextra -Werror -I"$SRC" "$HARNESS_DIR/test_sm8750_usb.c" -o "$TMP_BIN"
		"$TMP_BIN"
		rm -f "$TMP_BIN"
	else
		echo "uefi: no C compiler ($CC_BIN) for the SM8750 host harness; Python tests already passed" >&2
	fi
fi

mkdir -p "$OUT"
python3 - "$ROOT" "$SRC" "$OUT" "$lock_sha" "$UPSTREAM" <<'PY'
import hashlib, json, pathlib, struct, subprocess, sys

root, src, out, pin, upstream = (pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve(),
                                 pathlib.Path(sys.argv[3]), sys.argv[4], sys.argv[5])
sys.path.insert(0, str(src))
from Library import OcDuetLib  # noqa: E402

target = out / 'OpenDuet.fd'
if target.exists():
    target.unlink()
OcDuetLib.build(target)
if OcDuetLib.warnings:
    sys.exit(f'uefi: OpenDuet build emitted {len(OcDuetLib.warnings)} warning(s): {OcDuetLib.warnings[:3]}')
data = target.read_bytes()
if len(data) < 0x100000 or len(data) % 4096 != 0:
    sys.exit(f'uefi: OpenDuet.fd has unexpected size {len(data)} (want >1 MiB, multiple of 4096)')
if data[56:60] != b'ARMd' or data[64:68] != b'ODCF':
    sys.exit('uefi: OpenDuet.fd has no ARMd header at 56 or no ODCF config block at 64')
for lit in (b'SM8750', b'SPMI', b'RPMh', b'loader.efi'):
    if lit not in data:
        sys.exit(f'uefi: OpenDuet.fd does not contain {lit!r} (wrong source snapshot?)')
sha = hashlib.sha256(data).hexdigest()
(out / 'uefi.sha256').write_text(f'{sha}  OpenDuet.fd\n', encoding='utf-8', newline='\n')

def first_line(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return ((p.stdout or '') + (p.stderr or '')).splitlines()[0].strip()
    except Exception as exc:
        return f'unavailable: {exc}'

patches = []
for p in sorted((root / 'uefi/patches').glob('*.patch')):
    patches.append({'file': p.relative_to(root).as_posix(), 'sha256': hashlib.sha256(p.read_bytes()).hexdigest(),
                    'bytes': p.stat().st_size})
report = {
    'schema': 'hakios.uefi-build/1',
    'module': 'uefi-opendu',
    'version': 'HackiOS UEFI 0.8.0 (xnu-uefi v0.8.0) + SM8750 USB/SPMI/RPMh patch series',
    'upstream': {'repo': 'https://github.com/oosexgang/xnu-uefi.git', 'ref': 'v0.8.0', 'sha': pin,
                 'subdir': 'boot/opencore'},
    'source': {'path': str(src), 'mode': 'upstream+pinned-patches' if upstream else 'provided-snapshot'},
    'patches': patches,
    'tools': {'clang': first_line(['clang', '--version']), 'lld': first_line(['ld.lld', '--version']),
              'python': sys.version.split()[0]},
    'output': {'file': 'OpenDuet.fd', 'bytes': len(data), 'sha256': sha,
               'fingerprint': 'ARMd@56 ODCF@64; strings SM8750/SPMI/RPMh/loader.efi present'},
}
(out / 'uefi.build.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8', newline='\n')
print(f'uefi: {target} {len(data)} bytes sha256 {sha}')
print(f'uefi: wrote {out / "uefi.sha256"} and {out / "uefi.build.json"}')
PY
