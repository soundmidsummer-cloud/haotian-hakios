#!/usr/bin/env bash
# Build-integrity gates for haotian-hakios.
#
#   scripts/verify-build-gates.sh --static         # source tree only: patch series, build lists, CI triggers, boot-args
#   scripts/verify-build-gates.sh --built DIR      # static + post-build artifact/symbol gates on out-artifacts DIR
#
# --static is cheap and runs on every push (check.yml) and before every kernel build.
# --built runs on the macOS runner after the QEMU smoke test and must pass before artifacts are uploaded.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODE=static
DIR=""
case "${1:-}" in
	--static) MODE=static ;;
	--built)  MODE=built; DIR=${2:?--built needs the out-artifacts directory}; [ -d "$DIR" ] || { echo "no such directory: $DIR" >&2; exit 1; } ;;
	*) echo "usage: $0 --static | --built DIR" >&2; exit 2 ;;
esac

fails=0
ok()   { printf '  ok   %s\n' "$1"; }
fail() {
	printf '  FAIL %s\n' "$1" >&2
	fails=$((fails + 1))
	[ "${GITHUB_ACTIONS:-}" = "true" ] && printf '::error title=build-gate::%s\n' "$1"
	return 0
}
skip() { printf '  skip %s\n' "$1"; }
need_file() { [ -s "$1" ] && ok "$1" || fail "missing or empty: ${1#$ROOT/}"; }
has() { # has <file> <literal string> <label>
	if [ -f "$1" ] && LC_ALL=C grep -a -q -F -- "$2" "$1"; then ok "$3"; else fail "$3 (missing '$2' in ${1#$ROOT/})"; fi
}
K="$ROOT/upstream/kernel"

echo "== 1. patch series numbering and lock =="
if command -v python3 >/dev/null 2>&1; then
	if python3 "$ROOT/scripts/build_manifest.py" --repo "$ROOT" --numbering; then :; else fail "patch series numbering"; fi
else
	fail "python3 not found for manifest checks"
fi
need_file "$ROOT/board.dts"; need_file "$ROOT/soc.dtsi"; need_file "$ROOT/upstream.lock"
for f in scripts/apply-patches.sh scripts/pack-darwin26-boot.sh scripts/fetch-ci-and-pack.sh \
         scripts/build-manifest.sh scripts/build_manifest.py scripts/verify-build-gates.sh \
         tools/mkxpc.c .github/workflows/kernel-macos.yml .github/workflows/check.yml; do
	need_file "$ROOT/$f"
done

echo "== 2. CI triggers: kernel workflow must rebuild on every build input =="
WF="$ROOT/.github/workflows/kernel-macos.yml"
for pat in "'board.dts'" "'soc.dtsi'" "'upstream.lock'" "'patches/*.patch'" "'tools/*.c'" "'tools/*.h'" \
           "'scripts/pack-darwin26-boot.sh'" "'scripts/fetch-ci-and-pack.sh'" "'scripts/build-manifest.sh'" \
           "'scripts/build_manifest.py'" "'scripts/verify-build-gates.sh'" "'patches/gpu2/*.patch'"; do
	if LC_ALL=C grep -q -F -- "$pat" "$WF"; then ok "kernel-macos.yml path trigger $pat"; else fail "kernel-macos.yml path trigger missing $pat"; fi
done
for lit in 'HakiosAudio' 'HakiosAudio.plist' 'libhakios26.dylib' 'libhakios-brightness.dylib' 'mkxpc' \
           'verify-build-gates.sh --static' 'verify-build-gates.sh --built' 'build-manifest.json'; do
	if LC_ALL=C grep -q -F -- "$lit" "$WF"; then ok "kernel-macos.yml builds/checks $lit"; else fail "kernel-macos.yml missing $lit"; fi
done
if LC_ALL=C grep -q -F 'bash scripts/apply-patches.sh --check' "$WF"; then ok "CI runs apply-patches --check"; else fail "CI does not run apply-patches --check"; fi
if LC_ALL=C grep -q -F 'verify-build-gates.sh' "$ROOT/.github/workflows/check.yml"; then ok "check.yml runs static gates"; else fail "check.yml does not run verify-build-gates.sh"; fi

echo "== 3. kernel build list and driver sources (after patches) =="
if [ -f "$K/kernel/patches/0001-build.patch" ]; then
	BL="$K/kernel/patches/0001-build.patch"
	for src in 'bsd/dev/board/cs35l43.c' 'bsd/dev/board/dpu_sm8750.c' 'bsd/dev/board/ufs.c' 'bsd/dev/board/ufshc.c' \
	           'bsd/dev/board/synaptics.c' 'bsd/dev/board/bt_uart.c' 'bsd/dev/board/adreno_gen8.c' \
	           'bsd/dev/board/backlight.c' 'bsd/dev/board/buttons.c' 'bsd/dev/board/scmi_perf.c' \
	           'bsd/dev/board/thermal.c' 'bsd/dev/board/haptic.c' 'iokit/Kernel/BoardHaptics.cpp'; do
		if LC_ALL=C grep -q -F -- "+$src" "$BL"; then ok "build list has $src"; else fail "build list misses $src"; fi
	done
	if [ -f "$K/drivers/board/cs35l43.c" ]; then
		for lit in 'HakiosHapticsReady();' 'cs40l26: LIVE Darwin haptics active' \
		           'cs40l26: /dev/hakios-haptic opened by userland' 'first non-zero actuator waveform'; do
			has "$K/drivers/board/cs35l43.c" "$lit" "cs35l43.c contains '$lit'"
		done
		has "$K/drivers/iokit/BoardHaptics.cpp" 'AHSFirmwareReadyNotifier' "BoardHaptics.cpp defines AHSFirmwareReadyNotifier"
		has "$K/components/audio/audio_plugin.c" 'hakios: audio: the actuator plays:' "audio plugin reports Actuator I/O"
	else
		fail "upstream kernel not patched: $K/drivers/board/cs35l43.c missing"
	fi
	if [ -f "$K/arch/arm64/boot/src/run.c" ]; then
		has "$K/arch/arm64/boot/src/run.c" 'acoustic_id = 8023' "loader emits MobileGestalt acoustic-id 8023"
	fi
else
	skip "upstream/kernel not staged (run scripts/sync-upstream.sh and scripts/apply-patches.sh); kernel source gates skipped"
fi

echo "== 4. pack script defaults and boot-args =="
PK="$ROOT/scripts/pack-darwin26-boot.sh"
has "$PK" 'ENABLE_HAPTICS=1' 'haptics enabled by default in pack script'
has "$PK" 'cs35l43=5' 'cs35l43=5 boot-arg emitted when enabled'
has "$PK" '--no-haptics' 'explicit --no-haptics opt-out documented'
if LC_ALL=C grep -q -l -F 'fb_console_keep=1' "$ROOT"/patches/kernel-*.patch 2>/dev/null; then ok "kernel patch provides fb_console_keep diagnostic tunable"; else fail "fb_console_keep diagnostic patch missing"; fi
if LC_ALL=C grep -q -F 'metal=$METAL_MODE' "$PK"; then ok "metal mode passed through to boot-args"; else fail "metal mode not in boot-args"; fi
if LC_ALL=C grep -q -F 'out-artifacts' "$WF"; then ok "kernel workflow uses out-artifacts"; else fail "kernel workflow missing out-artifacts"; fi

if [ "$MODE" = "static" ]; then
	echo "== build gates (static): $([ "$fails" -eq 0 ] && echo PASS || echo "$fails FAILED") =="
	[ "$fails" -eq 0 ]
	exit $?
fi

echo "== 5. built artifacts in $DIR =="
for a in mach.development.bcm2837 loader.efi OpenDuet.bin launchd root.img SHA256SUMS build-manifest.json; do
	need_file "$DIR/$a"
done
for a in darwin26-arm64e/HakiosAudio darwin26-arm64e/HakiosAudio.plist darwin26-arm64e/libhakios26.dylib \
         darwin26-arm64e/libhakios.dylib darwin26-arm64e/libhakios-statusbar.dylib darwin26-arm64e/libhakios-poster.dylib \
         darwin26-arm64e/libhakios-wallpaper.dylib darwin26-arm64e/libhakios-backlight.dylib \
         darwin26-arm64e/libhakios-brightness.dylib darwin26-arm64e/libhakios-bluetool.dylib \
         darwin26-arm64e/libhakios-console.dylib darwin26-arm64e/SHA256SUMS; do
	need_file "$DIR/$a"
done
[ -f "$DIR/pac_check" ] && ok "pac_check present" || fail "pac_check missing"
[ -f "$DIR/gpu_check" ] && ok "gpu_check present" || fail "gpu_check missing"
[ -f "$DIR/gpu_render" ] && ok "gpu_render present" || fail "gpu_render missing"

python3 - "$DIR" <<'PY'
import os, pathlib, sys
d = pathlib.Path(sys.argv[1]); ci = os.environ.get('GITHUB_ACTIONS') == 'true'
def err(msg):
    print(msg); ci and print('::error title=build-gate::' + msg.strip())
want = {'mach.development.bcm2837': 'macho', 'loader.efi': 'pe', 'OpenDuet.bin': 'armd',
        'launchd': 'macho', 'root.img': 'any', 'pac_check': 'macho', 'gpu_check': 'macho', 'gpu_render': 'macho'}
bad = 0
for name, kind in want.items():
    p = d / name
    if not p.is_file() or p.stat().st_size == 0:
        err(f'  FAIL artifact empty/missing: {name}'); bad += 1; continue
    head = p.read_bytes()[:4]
    if kind == 'macho' and head not in (b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf'):
        err(f'  FAIL {name}: not a 64-bit Mach-O (magic {head.hex()})'); bad += 1
    elif kind == 'pe' and head[:2] != b'MZ':
        err(f'  FAIL {name}: not a PE/COFF image (magic {head.hex()})'); bad += 1
    elif kind == 'armd' and p.read_bytes()[56:60] != b'ARMd':
        err(f'  FAIL {name}: not a flat OpenDuet image (no ARMd header at offset 56)'); bad += 1
    else:
        print(f'  ok   {name}: {kind} magic, {p.stat().st_size} bytes')
sys.exit(1 if bad else 0)
PY
if [ $? -ne 0 ]; then fails=$((fails + 1)); fi

echo "== 6. linked driver symbols in built kernel =="
KERN="$DIR/mach.development.bcm2837"
for lit in 'cs40l26: LIVE Darwin haptics active' 'AHSFirmwareReadyNotifier registered' 'cs40l26: /dev/hakios-haptic opened by userland' \
           'first non-zero actuator waveform' 'HakiosGPU' 'AnnibaleGPU' 'HakiosMetal' 'synaptics: ' 'WCN7861' \
           'cs35l43' 'dpu_sm8750' 'BoardBluetooth' 'HakiosHaptics'; do
	has "$KERN" "$lit" "kernel contains '$lit'"
done
has "$DIR/darwin26-arm64e/HakiosAudio" 'hakios: audio: the actuator plays:' "HakiosAudio plugin contains actuator I/O marker"
has "$DIR/darwin26-arm64e/HakiosAudio.plist" 'HakiosAudio' "HakiosAudio.plist names its factory"

echo "== 7. manifest matches artifacts on disk =="
python3 - "$DIR" "$ROOT" <<'PY'
import hashlib, json, os, pathlib, sys
d, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]); ci = os.environ.get('GITHUB_ACTIONS') == 'true'
def err(msg):
    print(msg); ci and print('::error title=build-gate::' + msg.strip())
m = json.loads((d / 'build-manifest.json').read_text(encoding='utf-8'))
b = m.get('build') or {}
if b.get('ok') is not True:
    err('  FAIL manifest build.ok is not true'); sys.exit(1)
if not b.get('ci_run_id'):
    err('  FAIL manifest has no ci_run_id'); sys.exit(1)
bad = 0
for rel, rec in (b.get('artifact_file_sha256') or {}).items():
    p = d / rel
    if not p.is_file():
        err(f'  FAIL manifest lists missing file {rel}'); bad += 1; continue
    got = hashlib.sha256(p.read_bytes()).hexdigest()
    if got != rec['sha256']:
        err(f'  FAIL {rel}: sha256 differs from manifest'); bad += 1
for name, rec in (b.get('artifacts') or {}).items():
    if not rec:
        err(f'  FAIL manifest artifact {name} missing at build time'); bad += 1
if (d / 'SHA256SUMS').is_file():
    for line in (d / 'SHA256SUMS').read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if not line:
            continue
        h, _, name = line.partition('  ')
        p = d / name
        if not p.is_file() or hashlib.sha256(p.read_bytes()).hexdigest() != h:
            err(f'  FAIL SHA256SUMS mismatch: {name}'); bad += 1
print('  ok   manifest and SHA256SUMS agree with artifacts' if bad == 0 else f'  FAIL {bad} artifact mismatches')
sys.exit(1 if bad else 0)
PY
if [ $? -ne 0 ]; then fails=$((fails + 1)); fi

echo "== 8. source state matches manifest built from =="
if python3 "$ROOT/scripts/build_manifest.py" --repo "$ROOT" --check "$DIR/build-manifest.json" 2>/dev/null; then
	ok "source state unchanged since build"
else
	echo "  note: manifest source state differs from current checkout (expected when checking an older artifact; not a failure in --built)"
fi

echo "== build gates (built): $([ "$fails" -eq 0 ] && echo PASS || echo "$fails FAILED") =="
[ "$fails" -eq 0 ]
