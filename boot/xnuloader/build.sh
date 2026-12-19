#!/usr/bin/env bash
# Build XNULoader (loader.efi) for haotian / SM8750 from the pinned kernel checkout.
#
#   boot/xnuloader/build.sh [--kernel DIR] [--out DIR] [--check] [--skip-pin-check]
#
# The loader source stays in upstream/kernel/arch/arm64/boot/ (upstream.lock [kernel]/[xnuloader]).
# This adapter only verifies the pin/board/flags, stages the haotian device package if needed,
# invokes the upstream arch/arm64/boot/build.sh and validates the produced PE32+ image.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
KERNEL=${KERNEL:-$ROOT/upstream/kernel}
OUT=""
CHECK_ONLY=0
SKIP_PIN=0
HAOTIAN_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL'

die() { echo "xnuloader: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
	case "$1" in
		--kernel) [ $# -ge 2 ] || die "--kernel needs a directory"; KERNEL=$2; shift 2 ;;
		--out) [ $# -ge 2 ] || die "--out needs a directory"; OUT=$2; shift 2 ;;
		--check) CHECK_ONLY=1; shift ;;
		--skip-pin-check) SKIP_PIN=1; shift ;;
		-h|--help)
			echo "usage: $0 [--kernel DIR] [--out DIR] [--check] [--skip-pin-check]" >&2
			exit 0
			;;
		*) die "unknown option: $1" ;;
	esac
done

[ -d "$KERNEL/arch/arm64/boot" ] || die "no kernel checkout with arch/arm64/boot at $KERNEL (run scripts/sync-upstream.sh)"
[ -f "$KERNEL/arch/arm64/boot/loader.c" ] || die "$KERNEL/arch/arm64/boot/loader.c missing: not the pinned hakios-xnu-kernel?"
LOCK="$ROOT/upstream.lock"
[ -f "$LOCK" ] || die "missing $LOCK"
lock_entry() {
	awk -v sec="[$1]" -v key="$2" '
		$0 == sec { insec = 1; next }
		/^\[/     { insec = 0 }
		insec && $0 ~ "^" key "[ \t]*=" {
			sub("^" key "[ \t]*=[ \t]*", ""); gsub(/[ \t\r]+$/, ""); print; exit
		}' "$LOCK"
}
kernel_pin=$(lock_entry kernel sha)
xnu_pin=$(lock_entry xnuloader sha)
xnu_path=$(lock_entry xnuloader path)
[ -n "$kernel_pin" ] || die "upstream.lock has no [kernel] sha"
[ "$kernel_pin" = "$xnu_pin" ] || die "upstream.lock [xnuloader].sha ($xnu_pin) != [kernel].sha ($kernel_pin)"
[ "$xnu_path" = "arch/arm64/boot" ] || die "upstream.lock [xnuloader].path is '$xnu_path', expected arch/arm64/boot"

if [ "$SKIP_PIN" = 0 ] && [ -d "$KERNEL/.git" ]; then
	head=$(git -C "$KERNEL" rev-parse HEAD 2>/dev/null || true)
	[ "$head" = "$kernel_pin" ] || die "kernel checkout HEAD ${head:-unknown} != upstream.lock [kernel] $kernel_pin (run scripts/sync-upstream.sh)"
fi

export LOADER_CFLAGS=${LOADER_CFLAGS:-$HAOTIAN_CFLAGS}
case "$LOADER_CFLAGS" in
	*-DPAYLOAD_BASE=0xB9000000ULL*) ;;
	*) die "LOADER_CFLAGS must keep haotian's -DPAYLOAD_BASE=0xB9000000ULL (got: $LOADER_CFLAGS)" ;;
esac
case "$LOADER_CFLAGS" in
	*-DPAYLOAD_MAX_SIZE=0x04000000ULL*) ;;
	*) die "LOADER_CFLAGS must keep haotian's -DPAYLOAD_MAX_SIZE=0x04000000ULL (got: $LOADER_CFLAGS)" ;;
esac

if [ "$CHECK_ONLY" = 1 ]; then
	echo "xnuloader check: ok (pin ${kernel_pin:0:10}, source $xnu_path, flags: $LOADER_CFLAGS)"
	exit 0
fi

# The haotian package is the repo's board.dts / soc.dtsi (never K90's annibale values).
DTS="$KERNEL/arch/arm64/boot/dts/haotian"
if [ ! -f "$DTS/board.dts" ] || [ ! -f "$DTS/soc.dtsi" ]; then
	STAGE="$ROOT/work/pkg-xnuloader/haotian"
	mkdir -p "$STAGE"
	cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$STAGE/"
	python3 "$KERNEL/tools/device.py" add --from "$STAGE" >/dev/null
fi
python3 "$KERNEL/tools/boards.py" check >/dev/null

[ -n "$OUT" ] || OUT="$KERNEL/arch/arm64/boot"
mkdir -p "$OUT"

# Git Bash / MSYS rewrites /option arguments into paths when a native lld-link.exe is used.
# Wrap only the linker flags this build passes (never real paths such as /f/...).
if [ -z "${LOADER_LINK:-}" ]; then
	case "$(uname -s)" in
		MINGW*|MSYS*|CYGWIN*)
			mkdir -p "$ROOT/work/bin"
			WRAP="$ROOT/work/bin/lld-link-msys"
			cat > "$WRAP" <<'WRAPPER'
#!/usr/bin/env bash
args=()
for a in "$@"; do
	case "$a" in
		/subsystem:*|/entry:*|/nodefaultlib|/base:*|/Brepro|/out:*) args+=("-${a#/}") ;;
		*) args+=("$a") ;;
	esac
done
exec lld-link.exe "${args[@]}"
WRAPPER
			chmod +x "$WRAP"
			export LOADER_LINK=lld-link-msys
			export PATH="$ROOT/work/bin:$PATH"
			;;
	esac
fi

echo "xnuloader: building from $KERNEL/arch/arm64/boot (pin ${kernel_pin:0:10})"
LOADER_OUT="$OUT" bash "$KERNEL/arch/arm64/boot/build.sh"
LOADER_LINK=${LOADER_LINK:-}
export LOADER_LINK

python3 - "$ROOT" "$KERNEL" "$OUT" "$kernel_pin" "$LOADER_CFLAGS" "$LOADER_LINK" <<'PY'
import hashlib, json, pathlib, re, struct, subprocess, sys

root, kernel, out, pin, cflags, linker = (pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]),
                                           pathlib.Path(sys.argv[3]), sys.argv[4], sys.argv[5], sys.argv[6])
efi = out / 'loader.efi'
if not efi.is_file() or efi.stat().st_size == 0:
    sys.exit('xnuloader: build.sh finished but loader.efi is missing or empty')
data = efi.read_bytes()

# --- PE32+ AArch64 application, with DIR64 relocations (OpenDuet loads it at any free pages) ---
if data[:2] != b'MZ':
    sys.exit('xnuloader: loader.efi is not a PE image (no MZ)')
pe = struct.unpack_from('<I', data, 0x3C)[0]
if data[pe:pe + 4] != b'PE\0\0':
    sys.exit('xnuloader: loader.efi has no PE signature')
machine = struct.unpack_from('<H', data, pe + 4)[0]
opt_size = struct.unpack_from('<H', data, pe + 20)[0]
subsystem = struct.unpack_from('<H', data, pe + 24 + 68)[0]
magic = struct.unpack_from('<H', data, pe + 24)[0]
base = struct.unpack_from('<Q', data, pe + 24 + 24)[0]
reloc_rva, reloc_size = struct.unpack_from('<II', data, pe + 24 + 112 + 5 * 8)
if machine != 0xAA64 or magic != 0x20B or subsystem != 10:
    sys.exit(f'xnuloader: wrong PE shape machine=0x{machine:x} magic=0x{magic:x} subsystem={subsystem}')
if opt_size < 112 + 6 * 8 or reloc_rva == 0 or reloc_size == 0:
    sys.exit('xnuloader: loader.efi has no base relocation table (OpenDuet relocates it)')
if reloc_rva + reloc_size > struct.unpack_from('<I', data, pe + 24 + 56)[0]:
    sys.exit('xnuloader: loader.efi relocation table lies outside the image')
for lit in (b'XNULOADER v3', b'haotian', b'darwin-board'):
    if lit not in data:
        sys.exit(f'xnuloader: loader.efi does not contain {lit!r} (wrong source or board table)')

# --- generated platform table: haotian present with SM8750 values, no K90/annibale ---
plat = (kernel / 'build/boards/platforms.h')
if not plat.is_file():
    sys.exit(f'xnuloader: generated table missing: {plat}')
ptext = plat.read_text(encoding='utf-8', errors='replace')
m = re.search(r'static const struct platform platform_haotian = \{(.*?)\};', ptext, re.S)
if not m:
    sys.exit('xnuloader: platforms.h has no platform_haotian')
block = m.group(1)
want = {'.name': '"haotian"', '.io_base': '0x00100000', '.io_size': '0x7ff00000',
        '.gic_dist': '0x16000000', '.gic_redist': '0x16080000', '.fb_base': '0xfc800000',
        '.cores': '8', '.core_shift': '8', '.small_cores': '0x3f'}
for key, value in want.items():
    if not re.search(re.escape(key) + r'\s*=\s*' + re.escape(value) + r'\s*,', block):
        sys.exit(f'xnuloader: platform_haotian {key} != {value} (board package is not haotian/SM8750)')
if 'annibale' in ptext:
    sys.exit('xnuloader: platforms.h contains annibale/K90 board data')

sha = hashlib.sha256(data).hexdigest()
(efi.parent / 'loader.sha256').write_text(f'{sha}  loader.efi\n', encoding='utf-8', newline='\n')
def tool_version(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return (p.stdout or p.stderr).splitlines()[0].strip()
    except Exception as exc:
        return f'unavailable: {exc}'
report = {
    'schema': 'hakios.xnuloader-build/1',
    'module': 'xnuloader',
    'version': 'XNULOADER v3',
    'upstream': {'repo': 'https://github.com/oosexgang/hakios-xnu-kernel.git', 'ref': 'common',
                 'sha': pin, 'path': 'arch/arm64/boot'},
    'license': 'APSL-2.0',
    'board': {'name': 'haotian', 'soc': 'sm8750', 'device': 'Xiaomi 15 Pro',
              'fb_base': '0xFC800000', 'payload_base': '0xB9000000', 'payload_max': '0x04000000'},
    'cflags': cflags,
    'tools': {'clang': tool_version(['clang', '--version']),
              'lld_link': tool_version(['lld-link', '--version']),
              'python': sys.version.split()[0]},
    'output': {'file': 'loader.efi', 'bytes': len(data), 'sha256': sha,
               'pe_machine': f'0x{machine:04x}', 'pe_subsystem': subsystem,
               'image_base': f'0x{base:x}', 'reloc_size': reloc_size,
               'platform_haotian': want},
}
(out / 'loader.build.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8', newline='\n')
print(f'xnuloader: {efi} {len(data)} bytes sha256 {sha}')
print(f'xnuloader: wrote {out / "loader.sha256"} and {out / "loader.build.json"}')
PY
