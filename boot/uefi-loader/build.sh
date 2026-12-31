#!/usr/bin/env bash
# Build the provided xnu-uefi loader (ADB mode) for haotian / SM8750 from uefi/repo.
#
#   boot/uefi-loader/build.sh [--src DIR] [--out DIR] [--work DIR] [--check]
#
# The provided UEFI snapshot (uefi/repo, xnu-uefi v0.8.0 = upstream.lock [uefi]) carries its own
# loader under arch/arm64/boot (XNULOADER v3 + adb.c/adb_push.c + the resident other-core start).
# Main-repo XNULoader (boot/xnuloader) has no ADB server and starts USB only for no-kernel/usb
# payloads, so USB enumeration + ADB come from this loader in its no-kernel ADB mode.
#
# The snapshot predates two haotian contract fixes that now live in the pinned kernel's loader:
#   - /chosen property name: the kernel's psci_smp.c reads "hakios,secondary-entry"
#     (the snapshot writes "darwin,secondary-entry"), so secondary cores started without the
#     loader's PAC-key stub and panicked on the first signed return;
#   - Aff2=1 prime cores (MPIDR 0x10000/0x10100 on SM8750): "bootcpu=N" and the /cpus list did
#     not probe Aff2, so `adb shell start` (bootcpu=7) failed with PSCI error 6.
# haotian-multicore.patch also passes this boot's detected panel to /chosen.
# All changes are applied to a scratch copy. The loader is built at haotian's
# PAYLOAD_BASE=0xB9000000 / PAYLOAD_MAX_SIZE=0x04000000.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC="$ROOT/uefi/repo"
OUT="$ROOT/work/xuefi-loader-out"
WORK="$ROOT/work/xuefi-loader-build"
CHECK=0
PATCH="$HERE/haotian-multicore.patch"
HAOTIAN_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL'

die() { echo "uefi-loader: $*" >&2; exit 1; }
usage() { echo "usage: $0 [--src DIR] [--out DIR] [--work DIR] [--check]" >&2; }

while [ $# -gt 0 ]; do
	case "$1" in
		--src) [ $# -ge 2 ] || die "--src needs a directory"; SRC=$2; shift 2 ;;
		--out) [ $# -ge 2 ] || die "--out needs a directory"; OUT=$2; shift 2 ;;
		--work) [ $# -ge 2 ] || die "--work needs a directory"; WORK=$2; shift 2 ;;
		--check) CHECK=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "unknown option: $1" ;;
	esac
done

[ -d "$SRC/arch/arm64/boot" ] || die "no provided xnu-uefi checkout at $SRC (uefi/repo)"
[ -f "$SRC/arch/arm64/boot/loader.c" ] && [ -f "$SRC/arch/arm64/boot/src/adb.c" ] || die "$SRC is not the provided xnu-uefi loader source"
[ -f "$PATCH" ] || die "missing compatibility patch $PATCH"
[ -f "$ROOT/board.dts" ] && [ -f "$ROOT/soc.dtsi" ] || die "missing haotian board.dts / soc.dtsi"

PIN=$(awk '/^\[uefi\]/{f=1;next} /^\[/{f=0} f && $1=="sha"{sub("sha[ \t]*=[ \t]*",""); gsub(/[ \t\r]+$/,""); print; exit}' "$ROOT/upstream.lock")
[ -n "$PIN" ] || die "upstream.lock has no [uefi] sha"

if [ "$CHECK" = 1 ]; then
	grep -q '"hakios,secondary-entry"' "$PATCH" || die "patch does not rename the secondary-entry property"
grep -q '"hakios,panel"' "$PATCH" || die "patch does not pass the detected panel"
	grep -q 'bootcpu=' "$PATCH" && grep -q 'aff2' "$PATCH" || die "patch does not add the Aff2 bootcpu probe"
	grep -q 'MAX_MEM_SIZE_LIMIT' "$PATCH" && grep -q '"memsize"' "$PATCH" || die "patch does not add memsize window support"
	echo "uefi-loader check: ok (provided xnu-uefi pin ${PIN:0:10}, patch $(sha256sum "$PATCH" 2>/dev/null | cut -c1-12 || shasum -a 256 "$PATCH" | cut -c1-12), flags: $HAOTIAN_CFLAGS)"
	exit 0
fi

command -v python3 >/dev/null || die "python3 is required"

echo "uefi-loader: staging provided source (pin ${PIN:0:10}) into $WORK"
rm -rf "$WORK"
mkdir -p "$WORK" "$OUT"
cp -R "$SRC" "$WORK/repo"
chmod +x "$WORK/repo/tools/gen_headers.py"  # snapshot is 0644, build.sh invokes it directly
rm -rf "$WORK/repo/.git" "$WORK/repo/.git-upstream-provided" "$WORK/repo/__pycache__"

# The checkout may be CRLF (Windows); the patch is LF. Normalise only what patch touches.
python3 - "$WORK/repo" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
for rel in (
    "arch/arm64/boot/src/conventions.h",
    "arch/arm64/boot/src/payload.c",
    "arch/arm64/boot/src/window.c",
    "arch/arm64/boot/src/run.c",
    "arch/arm64/boot/src/othercore_start.c",
):
    p = root / rel
    p.write_bytes(p.read_bytes().replace(b"\r\n", b"\n"))
PY

echo "uefi-loader: applying haotian multicore/PAC compatibility patch"
patch -F 0 --no-backup-if-mismatch -p1 -s -d "$WORK/repo" -i "$PATCH"

echo "uefi-loader: adding haotian device package (SM8750; provided board schema has no touch-synaptics feature)"
mkdir -p "$WORK/pkg/haotian"
cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$WORK/pkg/haotian/"
python3 - "$WORK/pkg/haotian/board.dts" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
# The provided v0.8.0 boards.py has no touch-synaptics feature id; the loader only needs platform { }/loader { }.
s = s.replace('"touch-synaptics", ', '').replace('"touch-synaptics",', '').replace(', "touch-synaptics"', '')
p.write_text(s, encoding="utf-8")
PY
( cd "$WORK/repo" && python3 tools/device.py add --from "$WORK/pkg" >/dev/null && python3 tools/boards.py check >/dev/null )

# Git Bash / MSYS rewrites /option arguments when a native lld-link.exe is used (same wrapper as boot/xnuloader).
if [ -z "${LOADER_LINK:-}" ]; then
	case "$(uname -s)" in
		MINGW*|MSYS*|CYGWIN*)
			mkdir -p "$WORK/bin"
			WRAP="$WORK/bin/lld-link-msys"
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
			export PATH="$WORK/bin:$PATH"
			if ! command -v clang >/dev/null 2>&1 && [ -d "/c/Program Files/LLVM/bin" ]; then
				export PATH="/c/Program Files/LLVM/bin:$PATH"
			fi
			export LOADER_CC="${LOADER_CC:-clang}"
			;;
	esac
fi

export LOADER_OUT="$OUT"
export LOADER_CFLAGS="${LOADER_CFLAGS:-$HAOTIAN_CFLAGS}"
case "$LOADER_CFLAGS" in
	*-DPAYLOAD_BASE=0xB9000000ULL*) ;;
	*) die "LOADER_CFLAGS must keep haotian's -DPAYLOAD_BASE=0xB9000000ULL (got: $LOADER_CFLAGS)" ;;
esac
case "$LOADER_CFLAGS" in
	*-DPAYLOAD_MAX_SIZE=0x04000000ULL*) ;;
	*) die "LOADER_CFLAGS must keep haotian's -DPAYLOAD_MAX_SIZE=0x04000000ULL (got: $LOADER_CFLAGS)" ;;
esac

echo "uefi-loader: building loader.efi (provided arch/arm64/boot/build.sh)"
( cd "$WORK/repo/arch/arm64/boot" && bash build.sh >/dev/null )

python3 - "$ROOT" "$OUT" "$WORK/repo" "$PIN" "$PATCH" "$LOADER_CFLAGS" <<'PY'
import hashlib, json, pathlib, re, struct, subprocess, sys
root, out, repo, pin, patch, cflags = (pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]),
                                        sys.argv[4], pathlib.Path(sys.argv[5]), sys.argv[6])
efi = out / "loader.efi"
if not efi.is_file() or efi.stat().st_size == 0:
    sys.exit("uefi-loader: build finished but loader.efi is missing or empty")
d = efi.read_bytes()
if d[:2] != b"MZ":
    sys.exit("uefi-loader: loader.efi is not a PE image")
pe = struct.unpack_from("<I", d, 0x3C)[0]
if d[pe:pe + 4] != b"PE\0\0" or struct.unpack_from("<H", d, pe + 4)[0] != 0xAA64:
    sys.exit("uefi-loader: loader.efi is not PE32+ AArch64")
sysname = struct.unpack_from("<H", d, pe + 24 + 68)[0]
if sysname != 10:
    sys.exit(f"uefi-loader: loader.efi subsystem {sysname} is not an EFI application")
for lit in (b"XNULOADER v3", b"adb: connected", b"hakios,secondary-entry", b"product/audio: acoustic-id",
            b"invalid or duplicate payload memsize", b"resident window "):
    if lit not in d:
        sys.exit(f"uefi-loader: loader.efi does not contain {lit!r}")
if b"darwin,secondary-entry" in d:
    sys.exit("uefi-loader: loader.efi still carries the old darwin,secondary-entry property")
plat = (repo / "build/boards/platforms.h").read_text(encoding="utf-8", errors="replace")
if "platform_haotian" not in plat or ".fb_base = 0xfc800000" not in plat or "annibale" in plat:
    sys.exit("uefi-loader: platforms.h lacks platform_haotian / contains wrong board data")
sha = hashlib.sha256(d).hexdigest()
(out / "loader.sha256").write_text(f"{sha}  loader.efi\n", encoding="utf-8", newline="\n")
def ver(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return (p.stdout or p.stderr).splitlines()[0].strip()
    except Exception as exc:
        return f"unavailable: {exc}"
report = {
    "schema": "hakios.uefi-loader-build/1",
    "module": "uefi-loader",
    "role": "provided xnu-uefi loader in ADB mode (no kernel in payload); USB enumeration + adb shell",
    "upstream": {"repo": "https://github.com/oosexgang/xnu-uefi.git", "ref": "v0.8.0", "sha": pin,
                 "path": "arch/arm64/boot"},
    "license": "APSL-2.0",
    "patch": {"file": "boot/uefi-loader/haotian-multicore.patch", "sha256": hashlib.sha256(patch.read_bytes()).hexdigest()},
    "board": {"name": "haotian", "soc": "sm8750", "fb_base": "0xFC800000",
              "payload_base": "0xB9000000", "payload_max": "0x04000000"},
    "cflags": cflags,
    "tools": {"clang": ver(["clang", "--version"]), "lld_link": ver(["lld-link", "--version"]),
              "python": sys.version.split()[0]},
    "output": {"file": "loader.efi", "bytes": len(d), "sha256": sha},
}
(out / "loader.build.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8", newline="\n")
print(f"uefi-loader: loader.efi {len(d)} B sha256 {sha}")
PY
