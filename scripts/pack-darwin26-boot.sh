#!/usr/bin/env bash
# Assemble a Phase 8 Darwin 26 (iOS 26.6.2 / 23G90) RAM boot image (and boot.img) for
# Xiaomi 15 Pro (haotian / SM8750 / Adreno 830) with sda35 flash root (/dev/ufs_darwin):
#
#   scripts/pack-darwin26-boot.sh [OPTIONS]
#
# Key safety gates enforced before packing:
#   - H-84: verifies gen80000_zap.mbn (ELF32) and Adreno 830 firmware in fw/ (--plain fw)
#   - H-85: in --metal 2/annibale (or when --air-dylib is given), verifies arm64e Mach-O
#           subtype and LC_ID_DYLIB == /annibale/lib/libannibaleair.dylib
#   - H-90: generates a strict LF (\n) APFS manifest with explicit 0100755 modes for all
#           executables/dylibs so Windows/NTFS hosts never emit 0100666 (errno 13)
#   - 64 MiB redline: enforces XNUP payload <= 0x04000000 - 0x1000 (0xB9000000..0xBD000000)
#           so md0 never collides with live SM8750 UFS DMA at 0xBD000000 (kernel-0044)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPO="soundmidsummer-cloud/haotian-hakios"
BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")

RUN_ID=""
ARTIFACT_DIR=""
FW_DIR=""
AIR_DYLIB=""
VAR_SKEL=""
IOS_LISTING=""
IOS_VERSION="${IOS_VERSION:-26.6.2}"
IOS_BUILD="${IOS_BUILD:-23G90}"
VAR_APFS=0
UFS_WRITE=0
DUALBOOT_MENU=0
ALLOW_RO_VAR_APFS=0
RC_CMD=""
RC_PRE_CMD=""
LAUNCHDAEMONS_DIR=""
XPC_DIR=""
METAL_ARG="2"
ROOT_APFS="ufs_darwin2"
IDENTITY_BIN="${IDENTITY_BIN:-}"
MEM_WINDOW="${MEM_WINDOW:-off}"
EXTRA_ARGS=""
WIFI_STAGE=""
CELLULAR=""
PRINT_RADIO=0
CONSOLE_LOG=""
EXEC_ENV="backboardd,SpringBoard:CA_DISABLE_SECURE_INDICATOR=1"
NO_BB_INJECT=0
OUT_IMG=""
RAMDISK_ONLY=0
NO_SYNC=0
FB_CONSOLE_KEEP=0
FB_CONSOLE_KEEP_SET=0
ALLOW_DIFFERENT_HEAD=0
SHADER_CACHE_DIR=""
CACHE_STREAM=""
CACHE_EXPORT_SECS=0
OUTBOX_MB=64
EMIT_RUN_FILES=""
RUN_SECS=180
DIAG=0

usage() {
	cat <<'EOF'
Usage: scripts/pack-darwin26-boot.sh [OPTIONS]

Options:
  --artifact-dir DIR     Path to CI artifact directory (contains mach.development.bcm2837,
                         loader.efi, OpenDuet.bin, darwin26-arm64e/)
  --run-id ID            Download kernel-macos.yml artifact for GitHub Actions run ID
  --branch BRANCH        Branch used when auto-selecting latest successful CI run
  --fw-dir DIR           Directory with phone firmware (gen80000_zap.mbn, gmu, sqe, aqe, ...)
  --metal MODE           Metal mode: 0|off, 1|hakios (HakiosMetal),
                         2|annibale (default, AnnibaleMetal + AnnibaleGPU, enforces H-84 & H-85)
  --gpu2-dir DIR         Directory containing arm64e HakiosMetal.bundle (+ optional NativeAdrenoMetal.clients)
  --annibale-dir DIR     Directory containing arm64e AnnibaleMetal.bundle + libannibaleair.dylib (for --metal 2)
  --metal-clients SPEC   Contents for /hakios/lib/NativeAdrenoMetal.clients
                         (default for --metal 1: backboardd,SpringBoard,PosterBoard,CollectionsPoster)
  --air-dylib FILE       Path to arm64e libannibaleair.dylib (required for --metal 2/annibale)
  --identity FILE        target product's IDNT blob (from its own IPSW) for the XNUP payload
                         (required by Darwin 26 libignition; Apple data, never committed)
  --mem-window TIER      Physical memory window ceiling, written as the XNUP payload's "memsize"
                         entry (independent switch, off by default): off|default (loader MAX_MEM_SIZE
                         = 7.75 GiB, 7935 MB after the 1 MiB panic log); 12gb (0x2C0000000 = 11 GiB);
                         16gb (0x3C0000000 = 15 GiB); or 0xHEX (32 MiB aligned, <= 0x480000000 = 18 GiB,
                         the most the 40-page 4K bootstrap tables of kernel-0150 cover). The window is
                         still min(largest free block, cap): a 12 GB phone cannot give 16 GB. RAM size
                         (hw.memsize) is never faked. Off leaves the payload byte-identical in entries.
  --var-skel FILE        Optional iOS 26.6.2 (23G90) var.skel template
  --ios-listing FILE     Optional `7z l -slt` listing of the 23G90 root filesystem: builds the real
                         data-volume skeleton with the kernel repo's mkvarskel.py (init wants >50
                         directories; the built-in stub has 86)
  --ios-version VER      Version written into the data volume's manifests (default: 26.6.2)
  --ios-build BUILD      Build written into those manifests (default: 23G90)
  --rc-cmd "CMD"         DEBUG: write "exec CMD" into /etc/rc instead of launchd. With
                         "CMD=/hakios/bin/rwtouch read" the boot stops there and its log stays on
                         the screen (rwtouch prints nothing until something touches).
  --rc-pre-cmd "CMD"     Put "CMD &" at the top of /etc/rc: a background command that runs before
                         the launchd exec (e.g. "/hakios/bin/rwtouch wait 25 open com.apple.Preferences").
  --ufs-write            Enable SM8750 partition-locked UFS write access (ufs_write=1) strictly
                         restricted to LUN 0 darwin_var (sda36). Default off (100% read-only).
                         Must be paired with --var-apfs.
  --var-apfs             Use the phone's own data volume (sda36 / darwin_var) as /private/var
                         instead of a memory filesystem (init.c mount_var_apfs, "var_apfs=1").
                         Requires --ufs-write (or --allow-readonly-var-apfs for custom backends).
  --dualboot-menu        Enable 5-second SM8750 volume-key Dual-Boot Menu in XNULoader
                         (dualboot_menu=1; for standalone boot_b images, default off).
  --allow-readonly-var-apfs
                         Explicitly acknowledge read-only UFS when passing --var-apfs without --ufs-write
  --launchdaemons DIR    Optional LaunchDaemons directory to bind over sda35
  --xpc DIR              Optional xpc directory to bind over sda35
  --root-apfs DEV        Flash root block device under /dev/ (default: ufs_darwin2)
  --console-log "NAMES"  Inject libhakios-console.dylib into space-separated process names
  --exec-env "SPEC"      Override kernel exec_env= boot-arg (default: backboardd,SpringBoard:CA_DISABLE_SECURE_INDICATOR=1)
  --no-bb-inject         DEBUG ONLY: skip libhakios26.dylib (breaks CASecureIndicatorLayer & touch on 23G90)
  --dpu-flip MODE        SM8750 DPU 12.0 hardware flip mode: 0=off, 1=active, 2=look-only, 3=clocks-only
                         (default: 1 for --metal 1, 0 otherwise)
  --dpu-scale MODE       SM8750 DPU 12.0 QSEED3LITE hardware scaling + 3-buffer ring: 0=off, 1=on
                         (default: 1 when --dpu-flip 1)
  --no-haptics           Disable CS40L26A live Darwin haptics (cs35l43=5)
  --print-radio-args     Print resolved radio/extra args without packing or contacting the device
  --cellular off|register|data  SM8750 off (default), registration without IPA, or IPA/WDS IPv4
  --wifi-stage 0|1|2|4   WCN7861 off (default), survey, PCIe, or full ath12k + en0
  --no-speaker           Disable SM8750 LPASS ADSP + dual CS35L43-A1 stereo speakers
                         (default: enabled on --metal 2 as adsp_sm8750=1 audio_sm8750=1)
  --speaker-test-tone    Enable 0.5 s -26 dBFS 1 kHz stereo boot test tone (audio_sm8750=2)
  --bt                   Force WCN7861 Bluetooth on: appends "bt=2 bt_peri=1" unless
                         --extra-args already sets bt=. Warns (but still appends) when the
                         5 WCN7861 firmware files are not found in --fw-dir.
  --sensors-dir DIR      Directory of Xiaomi 15 Pro sensor registry/config files staged into
                         /fw/sensors with auto-generated /fw/sensors/manifest (auto-detects
                         work/sensors-dump when present)
  --no-bt                Disable automatic Bluetooth boot-args (no bt=2 bt_peri=1)
                         (default: auto -- append "bt=2 bt_peri=1" only when --fw-dir
                         contains brhperifw20.tlv, brhperinv20.bin, tmel_peach_20.elf,
                         brhbtfw20.tlv and brhbtnv20.bin at its top level)
  --extra-args "ARGS"    Extra kernel boot-args appended to cmdline
  --fb-console-keep 0|1  Append fb_console_keep=1 to boot-args (default: 0; keeps the kernel
                         framebuffer console on screen: show() skips userland draw/flip so no
                         userland frame is presented; not an overlay; skipped when
                         --extra-args already sets fb_console_keep=)
  --allow-different-head Acknowledge that the CI artifact's build-manifest.json git.head differs
                         from the repo HEAD (default: abort; the acknowledgement is recorded in
                         boot.img.build.json as artifact.allow_different_head=true)
  --shader-cache-dir DIR Stage AnnibaleMetal shader caches from DIR into the image
                         (/etc/hakios-varcache/<name>/...) and append var.skel d/f lines so init
                         copies them into /private/var/db/{annibale-pipeharvest,annibale-aircache,
                         annibale-ir3cache,annibale-nircache} at every boot (the RAM data volume is
                         empty otherwise). DIR holds one or more of those four subdirectories, as
                         written by scripts/collect-annibale-cache.sh. Default: work/haotian-shader-cache
                         when that directory exists.
  --cache-stream MODE    Pack the specified --shader-cache-dir as HTCACHE1, bypassing var.skel.
                         leaf = AIR/NIR/IR3, full = also harvest. Add cache_seed=1 only on
                         the trial boot to restore into RAM. Never use with --var-apfs.
  --cache-export SECS    Prepend "/hakios/bin/cache_dump SECS &" to /etc/rc (background, before
                         launchd) so the boot streams the four AnnibaleMetal caches to
                         /dev/hakios-out, and append "out_mb=OUTBOX_MB" to boot-args unless
                         --extra-args already sets out_mb= (A-13.8; used by
                         scripts/export-haotian-cache.sh, not for normal boots).
  --outbox-mb MB         With --cache-export: size of the /dev/hakios-out buffer (out_mb=), 1..256
                         MB (default 64); the loader hands it to the host after the run ("oem sound").
  --emit-run-files DIR   Also write DIR/resident.img (loader-only boot image, XNUP usb=1) and
                         DIR/run.payload (XNUP payload without the loader) for the resident-loader
                         cache export flow (scripts/export-haotian-cache.sh).
  --run-secs N           loader_return_after=N written into the emitted run.payload's cmdline only
                         (default 180; needs --emit-run-files; must exceed --cache-export SECS).
  --diag                 Diagnostic image: append "diag=1 diag_sec=300 diag_period_ms=5000
                         tl_console=1" (kernel a12.8 sampler: a diag: line every 5 s for 5 minutes and a
                         final swap summary) and default fb_console_keep=1 so the kernel console stays
                         on screen for a video recording (--fb-console-keep 0 overrides). Keys already
                         set in --extra-args are not duplicated.
  --out FILE             Output boot.img (or .apfs when --ramdisk-only)
  --ramdisk-only         Build and validate the APFS RAM boot image + 64 MiB check only
  --no-sync              Skip scripts/sync-upstream.sh and scripts/apply-patches.sh
  -h, --help             Show this help
EOF
}

need_val() {
	if [ "$2" -lt 2 ]; then
		echo "pack-darwin26-boot.sh: $1 requires a value" >&2
		exit 2
	fi
}

GPU2_DIR=""
BT_FW_DIR=""
SENSORS_DIR=""
ANNIBALE_DIR=""
METAL_CLIENTS=""
DPU_FLIP=""
DPU_SCALE=""
ENABLE_HAPTICS=1
ENABLE_SPEAKER=1
SPEAKER_TEST_TONE=0
ENABLE_BT=auto
CORENFC_TEST_SECS=0
CORENFC_TEST_HWMANAGER=0
# WCN7861 (FastConnect 7900 / Peach v2) Bluetooth firmware staged into /fw: bt_uart.c loads all five at bt=2 bt_peri=1
BT_FW_FILES=(brhperifw20.tlv brhperinv20.bin tmel_peach_20.elf brhbtfw20.tlv brhbtnv20.bin)

while [ $# -gt 0 ]; do
	case "$1" in
		--artifact-dir) need_val "$1" $#; ARTIFACT_DIR="$2"; shift 2 ;;
		--run-id) need_val "$1" $#; RUN_ID="$2"; shift 2 ;;
		--branch) need_val "$1" $#; BRANCH="$2"; shift 2 ;;
		--fw-dir) need_val "$1" $#; FW_DIR="$2"; shift 2 ;;
		--bt-fw-dir) need_val "$1" $#; BT_FW_DIR="$2"; shift 2 ;;
		--sensors-dir) need_val "$1" $#; SENSORS_DIR="$2"; shift 2 ;;
		--metal) need_val "$1" $#; METAL_ARG="$2"; shift 2 ;;
		--gpu2-dir) need_val "$1" $#; GPU2_DIR="$2"; shift 2 ;;
		--annibale-dir) need_val "$1" $#; ANNIBALE_DIR="$2"; shift 2 ;;
		--metal-clients) need_val "$1" $#; METAL_CLIENTS="$2"; shift 2 ;;
		--air-dylib) need_val "$1" $#; AIR_DYLIB="$2"; shift 2 ;;
		--var-skel) need_val "$1" $#; VAR_SKEL="$2"; shift 2 ;;
		--ios-listing) need_val "$1" $#; IOS_LISTING="$2"; shift 2 ;;
		--ios-version) need_val "$1" $#; IOS_VERSION="$2"; shift 2 ;;
		--ios-build) need_val "$1" $#; IOS_BUILD="$2"; shift 2 ;;
		--var-apfs) VAR_APFS=1; shift ;;
		--ufs-write) UFS_WRITE=1; shift ;;
		--dualboot-menu) DUALBOOT_MENU=1; shift ;;
		--allow-readonly-var-apfs) ALLOW_RO_VAR_APFS=1; shift ;;
		--rc-cmd) need_val "$1" $#; RC_CMD="$2"; shift 2 ;;
		--rc-pre-cmd) need_val "$1" $#; RC_PRE_CMD="$2"; shift 2 ;;
		--identity) need_val "$1" $#; IDENTITY_BIN="$2"; shift 2 ;;
		--mem-window) need_val "$1" $#; MEM_WINDOW="$2"; shift 2 ;;
		--launchdaemons) need_val "$1" $#; LAUNCHDAEMONS_DIR="$2"; shift 2 ;;
		--xpc) need_val "$1" $#; XPC_DIR="$2"; shift 2 ;;
		--root-apfs) need_val "$1" $#; ROOT_APFS="$2"; shift 2 ;;
		--console-log) need_val "$1" $#; CONSOLE_LOG="$2"; shift 2 ;;
		--exec-env) need_val "$1" $#; EXEC_ENV="$2"; shift 2 ;;
		--no-bb-inject) NO_BB_INJECT=1; shift ;;
		--dpu-flip) need_val "$1" $#; DPU_FLIP="$2"; shift 2 ;;
		--dpu-scale) need_val "$1" $#; DPU_SCALE="$2"; shift 2 ;;
		--no-haptics) ENABLE_HAPTICS=0; shift ;;
		--print-radio-args) PRINT_RADIO=1; shift ;;
		--cellular)
			need_val "$1" $#
			case "$2" in
				off|register|data) CELLULAR="$2" ;;
				*) echo "invalid --cellular (use off, register or data)" >&2; exit 2 ;;
			esac
			shift 2 ;;
		--wifi-stage)
			need_val "$1" $#
			case "$2" in
				0|1|2|4) WIFI_STAGE="$2" ;;
				*) echo "invalid --wifi-stage (use 0, 1, 2 or 4)" >&2; exit 2 ;;
			esac
			shift 2 ;;
		--no-speaker) ENABLE_SPEAKER=0; shift ;;
		--speaker-test-tone) SPEAKER_TEST_TONE=1; shift ;;
		--bt) ENABLE_BT=1; shift ;;
		--no-bt) ENABLE_BT=0; shift ;;
		--extra-args) need_val "$1" $#; EXTRA_ARGS="$2"; shift 2 ;;
		--fb-console-keep) need_val "$1" $#; FB_CONSOLE_KEEP="$2"; FB_CONSOLE_KEEP_SET=1; shift 2 ;;
		--allow-different-head) ALLOW_DIFFERENT_HEAD=1; shift ;;
		--shader-cache-dir) need_val "$1" $#; SHADER_CACHE_DIR="$2"; shift 2 ;;
		--cache-stream) need_val "$1" $#; CACHE_STREAM="$2"; shift 2 ;;
		--cache-export) need_val "$1" $#; CACHE_EXPORT_SECS="$2"; shift 2 ;;
		--corenfc-test-secs) need_val "$1" $#; CORENFC_TEST_SECS="$2"; shift 2 ;;
		--corenfc-test-hwmanager) CORENFC_TEST_HWMANAGER=1; shift ;;
		--outbox-mb) need_val "$1" $#; OUTBOX_MB="$2"; shift 2 ;;
		--emit-run-files) need_val "$1" $#; EMIT_RUN_FILES="$2"; shift 2 ;;
		--run-secs) need_val "$1" $#; RUN_SECS="$2"; shift 2 ;;
		--diag) DIAG=1; shift ;;
		--out) need_val "$1" $#; OUT_IMG="$2"; shift 2 ;;
		--ramdisk-only) RAMDISK_ONLY=1; shift ;;
		--no-sync) NO_SYNC=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "pack-darwin26-boot.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

if [ -n "$CELLULAR" ]; then
	if [[ "$EXTRA_ARGS" =~ (^|[[:space:]])modem_sm8750(_noipa)?= ]]; then
		echo "choose --cellular or explicit modem enable/IPA flags, not both" >&2
		exit 2
	fi
	case "$CELLULAR" in
		off) radio_args="modem_sm8750=0" ;;
		register) radio_args="modem_sm8750=1 modem_sm8750_noipa=1" ;;
		data) radio_args="modem_sm8750=1" ;;
	esac
	EXTRA_ARGS="$radio_args${EXTRA_ARGS:+ $EXTRA_ARGS}"
fi

if [ -n "$WIFI_STAGE" ]; then
	if [[ "$EXTRA_ARGS" =~ (^|[[:space:]])wifi_sm8750= ]]; then
		echo "choose --wifi-stage or wifi_sm8750= in --extra-args, not both" >&2
		exit 2
	fi
	EXTRA_ARGS="wifi_sm8750=$WIFI_STAGE${EXTRA_ARGS:+ $EXTRA_ARGS}"
fi

# XNU and the Metal parser must see the same single boolean per switch.
case "$EXTRA_ARGS" in
	*$'\n'*|*$'\r'*|*$'\t'*) echo "use one space-separated boot argument line" >&2; exit 2 ;;
esac
seen_switches=" "
read -r -a extra_words <<< "$EXTRA_ARGS"
for word in ${extra_words[@]+"${extra_words[@]}"}; do
	key=${word%%=*}
	case "$key" in
		vm_usercopy|cache_seed|gnss_live|gnss_probe|gpsd_compat|fb_step|fb_latch|fb_cadence|fb_fence_wait|display_nognss|dpu_sync|dpu_wide|maps_quiet|dpu_clean|fb_match|scmi_pace|th_guard|scmi_scene|th_ladder|adreno8_early|net_idle|wifi_quiet|metal_quiet|gpu_ib256|gpu_reclaim|m2_log)
			if [[ "$word" != "$key="[01] || "$seen_switches" == *" $key "* ]]; then
				echo "expected exactly one $key=0 or $key=1" >&2; exit 2
			fi
			seen_switches+="$key "
			;;
	esac
done

if [ "$PRINT_RADIO" = 1 ]; then
	printf '%s\n' "$EXTRA_ARGS"
	exit 0
fi

case "$METAL_ARG" in
	0|off|none) METAL_MODE=0; METAL_LABEL="software (metal=0)" ;;
	1|hakios)   METAL_MODE=1; METAL_LABEL="HakiosMetal (metal=1)" ;;
	2|annibale) METAL_MODE=2; METAL_LABEL="AnnibaleMetal + AnnibaleGPU (metal=2)" ;;
	*) echo "pack-darwin26-boot.sh: invalid --metal value '$METAL_ARG' (use 0|off, 1|hakios, 2|annibale)" >&2; exit 2 ;;
esac

if [ -n "$ANNIBALE_DIR" ] && [ -z "$AIR_DYLIB" ] && [ -f "$ANNIBALE_DIR/libannibaleair.dylib" ]; then
	AIR_DYLIB="$ANNIBALE_DIR/libannibaleair.dylib"
fi

# --diag: console visible by default unless the caller chose --fb-console-keep explicitly
if [ "$DIAG" -eq 1 ] && [ "$FB_CONSOLE_KEEP_SET" -eq 0 ]; then
	FB_CONSOLE_KEEP=1
fi
if [[ -n "$CACHE_STREAM" ]]; then
	if [[ "$CACHE_STREAM" != leaf && "$CACHE_STREAM" != full ]] || [[ -z "$SHADER_CACHE_DIR" ]] || [[ "$VAR_APFS" != 0 && "$UFS_WRITE" != 1 ]]; then
		echo "cache-stream needs leaf or full, explicit cache directory and RAM /var (or --ufs-write --var-apfs)" >&2
		exit 2
	fi
elif [[ " $EXTRA_ARGS " == *" cache_seed=1 "* ]]; then
	echo "cache_seed=1 needs --cache-stream" >&2
	exit 2
fi
# shader cache: explicit --shader-cache-dir, else work/haotian-shader-cache when present
if [ -z "$SHADER_CACHE_DIR" ] && [ -d "$ROOT/work/haotian-shader-cache" ]; then
	SHADER_CACHE_DIR="$ROOT/work/haotian-shader-cache"
	echo "   shader-cache: using $SHADER_CACHE_DIR (default; work/haotian-shader-cache)"
fi
[ -z "$SHADER_CACHE_DIR" ] || [ -d "$SHADER_CACHE_DIR" ] || { echo "pack-darwin26-boot.sh: --shader-cache-dir directory not found: $SHADER_CACHE_DIR" >&2; exit 2; }

case "$CACHE_EXPORT_SECS" in ''|*[!0-9]*) echo "pack-darwin26-boot.sh: invalid --cache-export value '$CACHE_EXPORT_SECS' (seconds 1..3600)" >&2; exit 2 ;; esac
if [ "$CACHE_EXPORT_SECS" -gt 3600 ]; then
	echo "pack-darwin26-boot.sh: --cache-export $CACHE_EXPORT_SECS exceeds 3600 s" >&2; exit 2
fi
if [ "$CACHE_EXPORT_SECS" -gt 0 ] && [ -n "$RC_CMD" ]; then
	echo "pack-darwin26-boot.sh: --cache-export cannot be combined with --rc-cmd (rc-cmd replaces launchd; no shaders compile)" >&2; exit 2
fi
case "$OUTBOX_MB" in ''|*[!0-9]*) echo "pack-darwin26-boot.sh: invalid --outbox-mb value '$OUTBOX_MB' (1..256)" >&2; exit 2 ;; esac
if [ "$OUTBOX_MB" -lt 1 ] || [ "$OUTBOX_MB" -gt 256 ]; then
	echo "pack-darwin26-boot.sh: --outbox-mb $OUTBOX_MB is outside 1..256 (drivers/board/audio.c out_init caps out_mb at 256)" >&2; exit 2
fi
case "$RUN_SECS" in ''|*[!0-9]*) echo "pack-darwin26-boot.sh: invalid --run-secs value '$RUN_SECS' (1..3600)" >&2; exit 2 ;; esac
if [ "$RUN_SECS" -lt 1 ] || [ "$RUN_SECS" -gt 3600 ]; then
	echo "pack-darwin26-boot.sh: --run-secs $RUN_SECS is outside 1..3600" >&2; exit 2
fi
if [ "$CACHE_EXPORT_SECS" -gt 0 ] && [ "$RUN_SECS" -le "$CACHE_EXPORT_SECS" ]; then
	echo "pack-darwin26-boot.sh: --run-secs $RUN_SECS must be greater than --cache-export $CACHE_EXPORT_SECS (the dump runs before the kernel returns)" >&2; exit 2
fi
if [ -n "$EMIT_RUN_FILES" ] && [ "$RAMDISK_ONLY" -eq 1 ]; then
	echo "pack-darwin26-boot.sh: --emit-run-files cannot be combined with --ramdisk-only" >&2; exit 2
fi

if [ "$UFS_WRITE" -eq 1 ] && [ "$VAR_APFS" -eq 0 ]; then
	echo "pack-darwin26-boot.sh: --ufs-write requires --var-apfs (partition-locked darwin_var persistence only)." >&2
	exit 2
fi
if [ "$VAR_APFS" -eq 1 ] && [ "$UFS_WRITE" -eq 0 ] && [ "$ALLOW_RO_VAR_APFS" -eq 0 ]; then
	echo "pack-darwin26-boot.sh: --var-apfs mounts /private/var read-write and requires --ufs-write (partition-locked darwin_var)." >&2
	echo "  Omit --var-apfs to use the RAM /private/var tmpfs, pass --ufs-write --var-apfs for persistent /private/var, or pass --allow-readonly-var-apfs for custom backends." >&2
	exit 2
fi
[ -z "$VAR_SKEL" ] || [ -f "$VAR_SKEL" ] || { echo "pack-darwin26-boot.sh: --var-skel file not found: $VAR_SKEL" >&2; exit 2; }
[ -z "$IOS_LISTING" ] || [ -f "$IOS_LISTING" ] || { echo "pack-darwin26-boot.sh: --ios-listing file not found: $IOS_LISTING" >&2; exit 2; }
[ -z "$LAUNCHDAEMONS_DIR" ] || [ -d "$LAUNCHDAEMONS_DIR" ] || { echo "pack-darwin26-boot.sh: --launchdaemons directory not found: $LAUNCHDAEMONS_DIR" >&2; exit 2; }
[ -z "$XPC_DIR" ] || [ -d "$XPC_DIR" ] || { echo "pack-darwin26-boot.sh: --xpc directory not found: $XPC_DIR" >&2; exit 2; }
[ -z "$IDENTITY_BIN" ] || [ -f "$IDENTITY_BIN" ] || { echo "pack-darwin26-boot.sh: --identity file not found: $IDENTITY_BIN" >&2; exit 2; }
case "$FB_CONSOLE_KEEP" in
	0|1) ;;
	*) echo "pack-darwin26-boot.sh: invalid --fb-console-keep value '$FB_CONSOLE_KEEP' (use 0|1)" >&2; exit 2 ;;
esac

# A failed pack must never leave a previous image + sidecars that look like the current output.
if [ "$RAMDISK_ONLY" -eq 0 ]; then
	OUT_IMG=${OUT_IMG:-$ROOT/work/darwin26/boot-darwin26-metal${METAL_MODE}.img}
	mkdir -p "$(dirname "$OUT_IMG")"
	rm -f "$OUT_IMG" "${OUT_IMG}.sha256" "${OUT_IMG}.build.json"
fi

PY=$(command -v python3 || command -v python || true)
[ -n "$PY" ] || { echo "pack-darwin26-boot.sh: python3 is required" >&2; exit 1; }

# A ramdisk may be staged independently, but any supplied IDNT must match
# the compiled product, or the pinned legacy kit with the same UI/audio inputs.
if [ -n "$IDENTITY_BIN" ]; then
	"$PY" "$ROOT/scripts/product_profile.py" verify-pack "$IDENTITY_BIN" || exit 2
fi
if [ "$NO_SYNC" -eq 0 ]; then
	echo "== 1. Syncing pinned upstreams and verifying patch series =="
	bash "$ROOT/scripts/sync-upstream.sh"
	bash "$ROOT/scripts/apply-patches.sh"
fi

MKAPFS="$ROOT/upstream/kernel/tools/apfs/mkapfs.py"
[ -f "$MKAPFS" ] || { echo "pack-darwin26-boot.sh: missing $MKAPFS (run scripts/sync-upstream.sh)" >&2; exit 1; }

# Resolve CI artifact directory
if [ -z "$ARTIFACT_DIR" ]; then
	if [ -n "$RUN_ID" ]; then
		command -v gh >/dev/null 2>&1 || { echo "pack-darwin26-boot.sh: gh CLI required for --run-id" >&2; exit 1; }
		ARTIFACT_DIR="$ROOT/work/ci-artifact/$RUN_ID"
		rm -rf "$ARTIFACT_DIR"
		mkdir -p "$ARTIFACT_DIR"
		echo "== Downloading CI artifact for run $RUN_ID =="
		gh run download "$RUN_ID" --repo "$REPO" --dir "$ARTIFACT_DIR"
	elif [ -d "$ROOT/work/ci-artifact" ]; then
		ARTIFACT_DIR=$(find "$ROOT/work/ci-artifact" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1 || true)
	fi
	if [ -z "$ARTIFACT_DIR" ] && command -v gh >/dev/null 2>&1; then
		echo "== Finding latest successful kernel-macos.yml run on '$BRANCH' =="
		RUN_ID=$(gh run list --repo "$REPO" --workflow kernel-macos.yml --branch "$BRANCH" --status success --limit 1 --json databaseId --jq '.[0].databaseId' || true)
		if [ -n "$RUN_ID" ] && [ "$RUN_ID" != "null" ]; then
			ARTIFACT_DIR="$ROOT/work/ci-artifact/$RUN_ID"
			rm -rf "$ARTIFACT_DIR"
			mkdir -p "$ARTIFACT_DIR"
			gh run download "$RUN_ID" --repo "$REPO" --dir "$ARTIFACT_DIR"
		fi
	fi
fi

[ -n "$ARTIFACT_DIR" ] && [ -d "$ARTIFACT_DIR" ] || {
	echo "pack-darwin26-boot.sh: no CI artifact directory found (pass --artifact-dir DIR or --run-id ID)" >&2
	exit 1
}

# gh run download creates sibling directories for component and final archives.
if [ -d "$ARTIFACT_DIR/haotian-kernel-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)" ]; then
	sha=$(git -C "$ROOT" rev-parse HEAD)
	if [ "$METAL_MODE" = 2 ] && [ -z "$ANNIBALE_DIR" ]; then
		ANNIBALE_DIR="$ARTIFACT_DIR/haotian-annibale-metal-arm64e-$sha"
		AIR_DYLIB=${AIR_DYLIB:-"$ANNIBALE_DIR/libannibaleair.dylib"}
	fi
	ARTIFACT_DIR="$ARTIFACT_DIR/haotian-kernel-$sha"
fi
# Final CI archives also contain boot-payload/ copies. Prefer manifest roots.
KERNEL_BIN=$(find "$ARTIFACT_DIR" -name "mach.development.bcm2837" -type f | head -n 1 || true)
LOADER_BIN=$(find "$ARTIFACT_DIR" -name "loader.efi" -type f | head -n 1 || true)
DUET_BIN=$(find "$ARTIFACT_DIR" -name "OpenDuet.bin" -type f | head -n 1 || true)
D26_DIR=$(find "$ARTIFACT_DIR" -name "darwin26-arm64e" -type d | head -n 1 || true)

if [ -f "$ARTIFACT_DIR/mach.development.bcm2837" ]; then KERNEL_BIN="$ARTIFACT_DIR/mach.development.bcm2837"; fi
if [ -f "$ARTIFACT_DIR/loader.efi" ]; then LOADER_BIN="$ARTIFACT_DIR/loader.efi"; fi
if [ -f "$ARTIFACT_DIR/OpenDuet.bin" ]; then DUET_BIN="$ARTIFACT_DIR/OpenDuet.bin"; fi
if [ -d "$ARTIFACT_DIR/darwin26-arm64e" ]; then D26_DIR="$ARTIFACT_DIR/darwin26-arm64e"; fi
if [ "$METAL_MODE" = 2 ]; then
	for file in mkxpc libhakios26.dylib; do
		[ -s "$D26_DIR/$file" ] || { echo "Missing Darwin 26 component: $file" >&2; exit 1; }
	done
fi
[ -f "$D26_DIR/init" ] || {
	echo "pack-darwin26-boot.sh: darwin26-arm64e/init missing under $ARTIFACT_DIR" >&2
	exit 1
}
if [ "$RAMDISK_ONLY" -eq 0 ]; then
	[ -f "$KERNEL_BIN" ] || { echo "pack-darwin26-boot.sh: mach.development.bcm2837 missing under $ARTIFACT_DIR" >&2; exit 1; }
	[ -f "$LOADER_BIN" ] || { echo "pack-darwin26-boot.sh: loader.efi missing under $ARTIFACT_DIR" >&2; exit 1; }
	[ -f "$DUET_BIN" ] || { echo "pack-darwin26-boot.sh: OpenDuet.bin missing under $ARTIFACT_DIR" >&2; exit 1; }
fi

ARTIFACT_MANIFEST="$ARTIFACT_DIR/build-manifest.json"
REPO_HEAD=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)
echo "== 1b. Artifact trust check (build-manifest.json) =="
if [ -f "$ARTIFACT_MANIFEST" ]; then
	"$PY" - "$ARTIFACT_DIR" "$ARTIFACT_MANIFEST" "$KERNEL_BIN" "$LOADER_BIN" "$DUET_BIN" "$REPO_HEAD" "$ALLOW_DIFFERENT_HEAD" <<'PY'
import hashlib, json, pathlib, sys
art = pathlib.Path(sys.argv[1])
mp = pathlib.Path(sys.argv[2])
inputs = [("kernel", sys.argv[3]), ("loader", sys.argv[4]), ("OpenDuet", sys.argv[5])]
repo_head = sys.argv[6]
allow = sys.argv[7] == "1"
raw = mp.read_bytes()
try:
    m = json.loads(raw.decode("utf-8"))
except Exception as exc:
    sys.exit(f"TRUST FAIL: {mp} is not valid JSON: {exc}")
b = m.get("build") if isinstance(m.get("build"), dict) else {}
if b.get("ok") is not True:
    sys.exit(f"TRUST FAIL: {mp} build.ok is not true; refusing an incomplete CI artifact")
amap = b.get("artifact_file_sha256") if isinstance(b.get("artifact_file_sha256"), dict) else {}
for label, path_s in inputs:
    if not path_s:
        continue
    p = pathlib.Path(path_s)
    if not p.is_file():
        sys.exit(f"TRUST FAIL: {label} file not found: {p}")
    try:
        rel = p.resolve().relative_to(art.resolve()).as_posix()
    except ValueError:
        sys.exit(f"TRUST FAIL: {label} {p} is not inside artifact dir {art}")
    rec = amap.get(rel)
    if not isinstance(rec, dict) or not rec.get("sha256"):
        sys.exit(f"TRUST FAIL: {mp.name} has no build.artifact_file_sha256 entry for {rel}")
    data = p.read_bytes()
    got = hashlib.sha256(data).hexdigest()
    if got != rec["sha256"] or (rec.get("bytes") is not None and len(data) != rec.get("bytes")):
        sys.exit(f"TRUST FAIL: {rel} sha256/bytes differ from {mp.name} (disk {got[:16]}.. {len(data)} B vs manifest {str(rec['sha256'])[:16]}.. {rec.get('bytes')} B)")
    print(f"   ok   {rel:28s} matches manifest ({len(data)} B, {got[:16]}..)")
git = m.get("git") if isinstance(m.get("git"), dict) else {}
mhead = git.get("head") or ""
ps = m.get("patch_series") if isinstance(m.get("patch_series"), dict) else {}
bg = ps.get("by_group") if isinstance(ps.get("by_group"), dict) else {}
counts = " ".join(f"{k}={v.get('count')}" for k, v in sorted(bg.items()) if isinstance(v, dict))
print(f"   manifest {mp.name} sha256={hashlib.sha256(raw).hexdigest()}")
print(f"   manifest head={mhead or 'unknown'} ci_run_id={b.get('ci_run_id')} patch_series: {counts or 'n/a'}")
if mhead and repo_head and mhead != repo_head:
    if allow:
        print(f"   WARNING: manifest head {mhead} != repo HEAD {repo_head}; acknowledged with --allow-different-head")
    else:
        sys.exit(f"TRUST FAIL: artifact build-manifest.json git.head {mhead} != repo HEAD {repo_head}; the artifact was built from another commit. Re-run CI on this commit or pass --allow-different-head to acknowledge (recorded in boot.img.build.json).")
PY
else
	echo "   WARNING: no build-manifest.json in $ARTIFACT_DIR; recording boot.img without manifest provenance" >&2
fi

echo "== 2. Pre-flight checks: Darwin 26 userland, H-84 (zap), H-85 (AIR) =="
echo "   metal mode: $METAL_LABEL"
echo "   artifacts : $D26_DIR"

REQ_D26=(
	init child var_store rwtouch haptic_check cache_dump net_test HakiosAudio HakiosAudio.plist
	libhakios.dylib libhakios-sb.dylib libhakios-statusbar.dylib
	libhakios-poster.dylib libhakios-wallpaper.dylib libhakios-backlight.dylib
	libhakios-brightness.dylib libhakios-bluetool.dylib libhakios-console.dylib
	libhakios-cellular.dylib libhakios-line-ui.dylib
	libhakios-bb26.dylib
	libhakios-sms.dylib libhakios-calls.dylib libhakios-audiomg.dylib libhakios-audiomxd.dylib libhakios-chrono.dylib
	liblocationd-silo.dylib libhakios-gnss.dylib libhakios-locationd.dylib
	xtra_fetch nfc_bridge hakios_nfcd nfc_corenfc_test
)
for item in "${REQ_D26[@]}"; do
	if [ ! -f "$D26_DIR/$item" ] || [ ! -s "$D26_DIR/$item" ]; then
		echo "pack-darwin26-boot.sh: missing or empty required darwin26-arm64e artifact: $item" >&2
		exit 1
	fi
done

# Auto-detect firmware dir from phone dump if not explicitly specified
OC_DIR="$ROOT/upstream/bootloader"
if [ -z "$FW_DIR" ]; then
	for cand in \
		"$ROOT/work/fw" \
		"$OC_DIR/out/haotian/EFI/OC/Firmware/fw-gpu" \
		"$OC_DIR/out/haotian/dump/firmware"; do
		if [ -d "$cand" ] && [ -f "$cand/gen80000_zap.mbn" ]; then
			FW_DIR="$cand"
			break
		fi
	done
fi

# H-84 check: gen80000_zap.mbn + Adreno 830 firmware (hard gate for Metal != 0, or whenever --fw-dir is provided)
if [ "$METAL_MODE" -ne 0 ] || [ -n "$FW_DIR" ]; then
	if [ -z "$FW_DIR" ] || [ ! -d "$FW_DIR" ]; then
		echo "H-84 FAIL: --metal $METAL_ARG requires --fw-dir containing gen80000_zap.mbn & Adreno 830 firmware" >&2
		exit 1
	fi
	"$PY" - "$FW_DIR" "$METAL_MODE" <<'PY'
import hashlib, pathlib, sys
fw = pathlib.Path(sys.argv[1])
metal_mode = int(sys.argv[2])
zap = fw / "gen80000_zap.mbn"
if not zap.is_file():
    sys.exit(f"H-84 FAIL: missing {zap} (required for Adreno 830 PAS 13 authentication)")
data = zap.read_bytes()
if len(data) < 4096 or data[:5] != b"\x7fELF\x01":
    sys.exit(f"H-84 FAIL: {zap} is not a valid ELF32 zap image ({len(data)} bytes)")
digest = hashlib.sha256(data).hexdigest()
note = "matches haotian H-84 digest" if digest.startswith("e8890669") else f"non-reference sha256={digest[:12]}"
print(f"   H-84 ok   gen80000_zap.mbn ({len(data)} B, ELF32, {note})")
for name in ("gen80000_gmu.bin", "gen80000_sqe.fw", "gen80000_aqe.fw"):
    p = fw / name
    if not p.is_file():
        if metal_mode != 0:
            sys.exit(f"H-84 FAIL: missing Adreno 830 firmware {p}")
        print(f"   H-84 warn optional firmware not in {fw}: {name}")
    else:
        print(f"   H-84 ok   {name} ({p.stat().st_size} B)")
PY
else
	echo "   H-84 skip no --fw-dir in software mode (pass --fw-dir to bundle Adreno 830 firmware)"
fi

# H-85 check: libannibaleair.dylib (hard gate for --metal 2/annibale, or whenever --air-dylib is provided)
if [ "$METAL_MODE" -eq 2 ] && [ -z "$AIR_DYLIB" ]; then
	echo "H-85 FAIL: --metal 2 (AnnibaleMetal) requires --air-dylib <arm64e libannibaleair.dylib>" >&2
	exit 1
fi
if [ -n "$AIR_DYLIB" ]; then
	"$PY" - "$AIR_DYLIB" <<'PY'
import pathlib, struct, sys
p = pathlib.Path(sys.argv[1])
if not p.is_file():
    sys.exit(f"H-85 FAIL: missing AIR compiler library: {p}")
data = p.read_bytes()
if len(data) < 32:
    sys.exit(f"H-85 FAIL: {p} is too small ({len(data)} bytes)")
magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds = struct.unpack_from("<IIIIII", data, 0)
if magic != 0xFEEDFACF:
    sys.exit(f"H-85 FAIL: {p} is not a 64-bit little-endian Mach-O (magic={magic:#x}; fat binaries must be thin arm64e)")
if cputype != 0x0100000C or (cpusubtype & 0xFF) != 2:
    sys.exit(f"H-85 FAIL: {p} is not arm64e (cputype={cputype:#x}, cpusubtype={cpusubtype:#x})")
off = 32
install_name = None
for _ in range(ncmds):
    if off + 8 > len(data):
        break
    cmd, cmdsize = struct.unpack_from("<II", data, off)
    if cmdsize < 8 or off + cmdsize > len(data):
        break
    if cmd == 0xD:  # LC_ID_DYLIB
        name_off = struct.unpack_from("<I", data, off + 8)[0]
        raw = data[off + name_off : off + cmdsize]
        install_name = raw.split(b"\0", 1)[0].decode("utf-8", errors="replace")
        break
    off += cmdsize
expected = "/annibale/lib/libannibaleair.dylib"
if install_name != expected:
    sys.exit(f"H-85 FAIL: {p} LC_ID_DYLIB is '{install_name}', expected '{expected}'")
print(f"   H-85 ok   {p.name} (arm64e, {len(data)} B, install_name={install_name})")
PY
fi

echo "== 3. Staging Darwin 26 RAM boot tree & LF 0100755 manifest =="
STAGE_WORK=$(mktemp -d)
trap 'rm -rf "$STAGE_WORK"' EXIT
TREE="$STAGE_WORK/root"
MANIFEST="$STAGE_WORK/manifest"

mkdir -p \
	"$TREE/sbin" "$TREE/bin" "$TREE/lib" "$TREE/lib/HakiosAudio.driver" \
	"$TREE/hal" "$TREE/etc" "$TREE/share" "$TREE/dev" \
	"$TREE/flash" "$TREE/Cryptexes" \
	"$TREE/private/var" "$TREE/private/preboot"
chmod 755 "$STAGE_WORK" "$TREE"

# PID 1 is /sbin/launchd (which runs our init, switching root to sda35 /dev/ufs_darwin)
cp "$D26_DIR/init" "$TREE/sbin/launchd"
cp "$D26_DIR/init" "$TREE/sbin/init"
cp "$D26_DIR/child" "$TREE/bin/child"
cp "$D26_DIR/var_store" "$TREE/bin/var_store"
cp "$D26_DIR/rwtouch" "$TREE/bin/rwtouch"
cp "$D26_DIR/haptic_check" "$TREE/bin/haptic_check"
chmod 755 "$TREE/bin/haptic_check"
cp "$D26_DIR/cache_dump" "$TREE/bin/cache_dump"
chmod 755 "$TREE/bin/cache_dump"
# net_test: the network steps run at boot by /etc/rc (cell: en1's DHCP through configd's IPConfiguration)
cp "$D26_DIR/net_test" "$TREE/bin/net_test"
chmod 755 "$TREE/bin/net_test"
cp "$D26_DIR/xtra_fetch" "$TREE/bin/xtra_fetch"
chmod 755 "$TREE/bin/xtra_fetch"
cp "$D26_DIR/nfc_bridge" "$TREE/bin/nfc_bridge"
chmod 755 "$TREE/bin/nfc_bridge"
if [ -f "$D26_DIR/hakios_nfcd" ]; then
	cp "$D26_DIR/hakios_nfcd" "$TREE/bin/hakios_nfcd"
	chmod 755 "$TREE/bin/hakios_nfcd"
fi
if [ -f "$D26_DIR/nfc_corenfc_test" ]; then
	cp "$D26_DIR/nfc_corenfc_test" "$TREE/bin/nfc_corenfc_test"
	chmod 755 "$TREE/bin/nfc_corenfc_test"
fi

for dylib in "$D26_DIR"/*.dylib; do
	cp "$dylib" "$TREE/lib/"
done
if [ -n "$AIR_DYLIB" ]; then
	cp "$AIR_DYLIB" "$TREE/lib/libannibaleair.dylib"
fi
if [ -n "$ANNIBALE_DIR" ]; then
	[ -d "$ANNIBALE_DIR/AnnibaleMetal.bundle" ] || { echo "pack-darwin26-boot.sh: missing $ANNIBALE_DIR/AnnibaleMetal.bundle" >&2; exit 2; }
	[ -f "$ANNIBALE_DIR/AnnibaleMetal.bundle/AnnibaleMetal" ] || { echo "pack-darwin26-boot.sh: missing $ANNIBALE_DIR/AnnibaleMetal.bundle/AnnibaleMetal" >&2; exit 2; }
	[ -f "$ANNIBALE_DIR/AnnibaleMetal.bundle/Info.plist" ] || { echo "pack-darwin26-boot.sh: missing $ANNIBALE_DIR/AnnibaleMetal.bundle/Info.plist" >&2; exit 2; }
	mkdir -p "$TREE/lib/AnnibaleMetal.bundle"
	cp -R "$ANNIBALE_DIR/AnnibaleMetal.bundle"/. "$TREE/lib/AnnibaleMetal.bundle/"
	echo "   metal-k90 AnnibaleMetal.bundle + libannibaleair.dylib"
elif [ "$METAL_MODE" -eq 2 ]; then
	echo "pack-darwin26-boot.sh: --metal 2 (AnnibaleMetal) requires --annibale-dir <dir containing AnnibaleMetal.bundle + libannibaleair.dylib>" >&2
	exit 2
fi
if [ "$METAL_MODE" = 1 ] && [ ! -s "$GPU2_DIR/HakiosMetal.bundle/HakiosMetal" ]; then
	echo "Metal 1 requires --gpu2-dir with HakiosMetal" >&2
	exit 1
fi
if [ -n "$GPU2_DIR" ]; then
	[ -d "$GPU2_DIR/HakiosMetal.bundle" ] || { echo "pack-darwin26-boot.sh: missing $GPU2_DIR/HakiosMetal.bundle" >&2; exit 2; }
	mkdir -p "$TREE/lib/HakiosMetal.bundle"
	cp -R "$GPU2_DIR/HakiosMetal.bundle"/. "$TREE/lib/HakiosMetal.bundle/"
	if [ -n "$METAL_CLIENTS" ]; then
		printf '%s\n' "$METAL_CLIENTS" | tr ',' '\n' > "$TREE/lib/NativeAdrenoMetal.clients"
	else
		# Verified haotian flagship 4-process UI allowlist: keeps backboardd compositing, SpringBoard,
		# and Posters on Adreno 830 Metal while letting Preferences (Settings) render instantaneously
		# on CPU CoreAnimation without Metal heap OOM white-screens or wildcard (*) icon corruption.
		printf '%s\n' backboardd SpringBoard PosterBoard CollectionsPoster > "$TREE/lib/NativeAdrenoMetal.clients"
	fi
	echo "   metal-ui  $(tr '\n' ',' < "$TREE/lib/NativeAdrenoMetal.clients" | sed 's/,$//')"
fi

cp "$D26_DIR/HakiosAudio" "$TREE/lib/HakiosAudio.driver/HakiosAudio"
cp "$D26_DIR/HakiosAudio.plist" "$TREE/lib/HakiosAudio.driver/Info.plist"

if [ -n "$LAUNCHDAEMONS_DIR" ]; then
	mkdir -p "$TREE/LaunchDaemons" "$TREE/empty"
	cp -R "$LAUNCHDAEMONS_DIR"/. "$TREE/LaunchDaemons/"
fi
if [ -n "$XPC_DIR" ]; then
	mkdir -p "$TREE/xpc"
	cp -R "$XPC_DIR"/. "$TREE/xpc/"
fi

MKAPFS_PLAIN=()
if [ -n "$FW_DIR" ] && [ -d "$FW_DIR" ]; then
	mkdir -p "$TREE/fw" "$TREE/fw-gpu"
	for fwf in "$FW_DIR"/*; do
		[ -f "$fwf" ] || continue
		base=$(basename "$fwf")
		case "$base" in
			SHA256SUMS|SHA256SUMS.*|*.json) continue ;;
		esac
		cp "$fwf" "$TREE/fw/$base"
	done
	for gfw in "$FW_DIR"/gen80000_*; do
		[ -f "$gfw" ] && cp "$gfw" "$TREE/fw-gpu/"
	done
	if [ -f "$FW_DIR/vpu35_4v.mbn" ]; then
		cp "$FW_DIR/vpu35_4v.mbn" "$TREE/fw-gpu/"
	fi
	MKAPFS_PLAIN=(--plain fw --plain fw-gpu)
fi
if [ -n "$BT_FW_DIR" ] && [ -d "$BT_FW_DIR" ]; then
	mkdir -p "$TREE/fw"
	for _btfw in "${BT_FW_FILES[@]}"; do
		if [ -f "$BT_FW_DIR/$_btfw" ]; then
			cp "$BT_FW_DIR/$_btfw" "$TREE/fw/$_btfw"
		fi
	done
	if [ ${#MKAPFS_PLAIN[@]} -eq 0 ]; then
		MKAPFS_PLAIN=(--plain fw)
	fi
fi
if [ -z "$SENSORS_DIR" ] && [ -d "$ROOT/work/sensors-dump/mnt/vendor/persist/sensors/registry/registry" ]; then
	SENSORS_DIR="$ROOT/work/sensors-dump"
fi
SENSORS_STAGED=0
if [ -n "$SENSORS_DIR" ] && [ -d "$SENSORS_DIR" ]; then
	mkdir -p "$TREE/fw/sensors"
	for ssub in mnt odm vendor sys; do
		if [ -d "$SENSORS_DIR/$ssub" ]; then
			cp -R "$SENSORS_DIR/$ssub" "$TREE/fw/sensors/"
		fi
	done
	"$PY" - "$TREE/fw/sensors" <<'SMANIFEST'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
# RAM-only staged override for Xiaomi 15 Pro under-OLED TCS3720 ALS: without Android mi_disp
# brightness feedback, the stock default display_brightness=255 + residuals_enabled=1 subtracts
# phantom max-brightness OLED leakage and clamps indoor lux to 0. Zero both persist & odm RAM copies.
tcs_cfg = root / 'mnt/vendor/persist/sensors/registry/registry/sm8750_tcs3720_fb.json.tcs3720_fb_platform.als.def_config'
if tcs_cfg.is_file():
    try:
        doc = json.loads(tcs_cfg.read_text(encoding='utf-8'))
        sec = doc.get('tcs3720_fb_platform.als.def_config')
        if isinstance(sec, dict):
            if isinstance(sec.get('display_brightness'), dict):
                sec['display_brightness']['data'] = '0'
            if isinstance(sec.get('residuals_enabled'), dict):
                sec['residuals_enabled']['data'] = '0'
            # kernel-0124: without mi_disp VSYNC sync, a 1 ms gated window under the OLED sees ~no light:
            # integrate 50 ms continuously (free-running mode 0), auto-gain kept.
            if isinstance(sec.get('a_time_us'), dict):
                sec['a_time_us']['data'] = '50000'
            if isinstance(sec.get('a_mode_cfg'), dict):
                sec['a_mode_cfg']['data'] = '0'
            tcs_cfg.write_text(json.dumps(doc, separators=(',', ':')), encoding='utf-8')
            print("   sensors   RAM-staged persist TCS3720 als.def_config: display_brightness=0, residuals_enabled=0")
    except Exception as exc:
        print(f"   sensors   WARN: could not adjust staged persist TCS3720 def_config: {exc}")
odm_tcs = root / 'odm/etc/sensors/config/sm8750_tcs3720_fb.json'
if odm_tcs.is_file():
    try:
        doc = json.loads(odm_tcs.read_text(encoding='utf-8'))
        sec = doc.get('tcs3720_fb_platform', {}).get('.als', {}).get('.def_config')
        if isinstance(sec, dict):
            if isinstance(sec.get('display_brightness'), dict):
                sec['display_brightness']['data'] = '0'
            if isinstance(sec.get('residuals_enabled'), dict):
                sec['residuals_enabled']['data'] = '0.0'
            if isinstance(sec.get('a_time_us'), dict):
                sec['a_time_us']['data'] = '50000'
            if isinstance(sec.get('a_mode_cfg'), dict):
                sec['a_mode_cfg']['data'] = '0.0'
            odm_tcs.write_text(json.dumps(doc, indent=2), encoding='utf-8')
            print("   sensors   RAM-staged odm sm8750_tcs3720_fb.json: display_brightness=0, residuals_enabled=0.0")
    except Exception as exc:
        print(f"   sensors   WARN: could not adjust staged odm TCS3720 config: {exc}")
rels = sorted(
    p.relative_to(root).as_posix()
    for p in root.rglob('*')
    if p.is_file() and p.name != 'manifest'
)
(root / 'manifest').write_bytes(('\n'.join(rels) + ('\n' if rels else '')).encode('utf-8'))
print(f"   sensors   staged {len(rels)} files into /fw/sensors (manifest {len(rels)} lines)")
SMANIFEST
	if [ -s "$TREE/fw/sensors/manifest" ]; then
		SENSORS_STAGED=1
		if [ ${#MKAPFS_PLAIN[@]} -eq 0 ]; then
			MKAPFS_PLAIN=(--plain fw)
		fi
	fi
fi

printf 'Darwin with iOS %s (%s) user space, haotian HakiOS\n' "$IOS_VERSION" "$IOS_BUILD" > "$TREE/etc/motd"
# init.c flash_root_mode=2 automatically maps /sbin/launchd.darwin -> /sbin/launchd.ios on sda35
# A-13.8 --cache-export: a background cache_dump runs before the launchd exec line (one dump per boot)
if [ -n "$RC_CMD" ]; then
	printf 'exec %s\n' "$RC_CMD" > "$TREE/etc/rc"
else
	if [ -n "$RC_PRE_CMD" ]; then
		printf '%s &\n' "$RC_PRE_CMD" > "$TREE/etc/rc"
		echo "   rc-pre-cmd background command before launchd"
	elif [ "$CACHE_EXPORT_SECS" -gt 0 ]; then
		printf '/hakios/bin/cache_dump %s &\n' "$CACHE_EXPORT_SECS" > "$TREE/etc/rc"
		echo "   cache-export /hakios/bin/cache_dump $CACHE_EXPORT_SECS & before launchd (out_mb=$OUTBOX_MB)"
	else
		: > "$TREE/etc/rc"
	fi
	if [ "$CACHE_EXPORT_SECS" -gt 0 ] && [ -n "$RC_PRE_CMD" ]; then
		printf '/hakios/bin/cache_dump %s &\n' "$CACHE_EXPORT_SECS" >> "$TREE/etc/rc"
		echo "   cache-export /hakios/bin/cache_dump $CACHE_EXPORT_SECS & before launchd (out_mb=$OUTBOX_MB)"
	fi
	# mobile data: a launchd job (com.hakios.cell, in launchd's own bootstrap namespace) runs net_test cell: it waits
	# for en1 (the modem's packets through the IPA) and asks configd's IPConfiguration for DHCP on it; it returns at
	# once unless the kernel was given modem_sm8750=1 (and not modem_sm8750_noipa=1)
	mkdir -p "$TREE/etc/launchd"
	cat > "$TREE/etc/launchd/com.hakios.cell.plist" <<'CELLJOB'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.hakios.cell</string>
	<key>ProgramArguments</key>
	<array>
		<string>/hakios/bin/net_test</string>
		<string>cell</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>StandardOutPath</key>
	<string>/dev/console</string>
	<key>StandardErrorPath</key>
	<string>/dev/console</string>
</dict>
</plist>
CELLJOB
	cat > "$TREE/etc/launchd/com.hakios.xtra.plist" <<'XTRAJOB'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.hakios.xtra</string>
	<key>ProgramArguments</key>
	<array>
		<string>/hakios/bin/xtra_fetch</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>60</integer>
	<key>StandardOutPath</key>
	<string>/private/var/log/xtra.log</string>
	<key>StandardErrorPath</key>
	<string>/private/var/log/xtra.log</string>
</dict>
</plist>
XTRAJOB
	if [ -f "$D26_DIR/pandora_sink" ]; then
		cp "$D26_DIR/pandora_sink" "$TREE/bin/pandora_sink"; chmod 755 "$TREE/bin/pandora_sink"
		BT_SINK_EXCLUDE=0
		if [ "$ENABLE_BT" != "0" ]; then
			case " $EXTRA_ARGS " in
				*" bt=1"*|*" bt=2"*) BT_SINK_EXCLUDE=1 ;;
				*" bt=0"*) BT_SINK_EXCLUDE=0 ;;
				*)
					_bt_ok=1
					for _btfw in "${BT_FW_FILES[@]}"; do
						if [ ! -f "$TREE/fw/$_btfw" ]; then
							_bt_ok=0
							break
						fi
					done
					if [ "$_bt_ok" -eq 1 ] || [ "$ENABLE_BT" = "1" ]; then
						BT_SINK_EXCLUDE=1
					fi
					;;
			esac
		fi
		cat > "$TREE/etc/launchd/com.hakios.xpc-sink.plist" <<'XPCSINK'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>EnablePressuredExit</key>
	<false/>
	<key>ExitTimeOut</key>
	<integer>3</integer>
	<key>ImmediateRejectServices</key>
	<array>
		<string>com.apple.STExtractionService</string>
		<string>com.apple.ScreenTimeAgent.communication</string>
		<string>com.apple.ScreenTimeAgent.persistence</string>
		<string>com.apple.ScreenTimeAgent.private</string>
		<string>com.apple.StreamingUnzipService</string>
		<string>com.apple.nearbyd.xpc.nearbyinteraction</string>
		<string>com.apple.nearbyd.xpc.nearbyinteraction.observer</string>
		<string>com.apple.nfcd.hwmanager</string>
		<string>com.apple.osanalytics.osanalyticshelper</string>
		<string>com.apple.passd.assertions</string>
		<string>com.apple.passd.in-app-payment</string>
		<string>com.apple.passd.library</string>
		<string>com.apple.passd.payment</string>
		<string>com.apple.powerlog.plxpclogger.xpc</string>
		<string>com.apple.spaceattributiond</string>
		<string>com.apple.thermalmonitor.ctl</string>
	</array>
	<key>JetsamProperties</key>
	<dict>
		<key>ActiveSoftMemoryLimit</key>
		<integer>32</integer>
		<key>InactiveHardMemoryLimit</key>
		<integer>32</integer>
		<key>JetsamPriority</key>
		<integer>90</integer>
	</dict>
	<key>Label</key>
	<string>com.hakios.xpc-sink</string>
	<key>MachServices</key>
	<dict>
		<key>com.apple.BTAudioHALPlugin.xpc</key>
		<true/>
		<key>com.apple.BTServer.le</key>
		<true/>
		<key>com.apple.BluetoothDOServer</key>
		<true/>
		<key>com.apple.STExtractionService</key>
		<true/>
		<key>com.apple.ScreenTimeAgent.communication</key>
		<true/>
		<key>com.apple.ScreenTimeAgent.persistence</key>
		<true/>
		<key>com.apple.ScreenTimeAgent.private</key>
		<true/>
		<key>com.apple.StatusKit.local</key>
		<true/>
		<key>com.apple.StatusKit.presence</key>
		<true/>
		<key>com.apple.StatusKit.publish</key>
		<true/>
		<key>com.apple.StatusKit.subscribe</key>
		<true/>
		<key>com.apple.StreamingUnzipService</key>
		<true/>
		<key>com.apple.backupd</key>
		<true/>
		<key>com.apple.bluetooth.classic.xpc</key>
		<true/>
		<key>com.apple.bluetooth.xpc</key>
		<true/>
		<key>com.apple.nearbyd.xpc.nearbyinteraction</key>
		<true/>
		<key>com.apple.nearbyd.xpc.nearbyinteraction.observer</key>
		<true/>
		<key>com.apple.nfcd.hwmanager</key>
		<true/>
		<key>com.apple.osanalytics.osanalyticshelper</key>
		<true/>
		<key>com.apple.passd.assertions</key>
		<true/>
		<key>com.apple.passd.in-app-payment</key>
		<true/>
		<key>com.apple.passd.library</key>
		<true/>
		<key>com.apple.passd.payment</key>
		<true/>
		<key>com.apple.powerlog.plxpclogger.xpc</key>
		<true/>
		<key>com.apple.server.bluetooth</key>
		<true/>
		<key>com.apple.server.bluetooth.classic.xpc</key>
		<true/>
		<key>com.apple.server.bluetooth.general.xpc</key>
		<true/>
		<key>com.apple.server.bluetooth.le.att.xpc</key>
		<true/>
		<key>com.apple.spaceattributiond</key>
		<true/>
		<key>com.apple.thermalmonitor.ctl</key>
		<true/>
		<key>com.apple.usbaudiod</key>
		<true/>
		<key>com.apple.wifianalyticsd</key>
		<true/>
		<key>com.apple.wifianalyticsd.devicestore</key>
		<true/>
	</dict>
	<key>ProgramArguments</key>
	<array>
		<string>/hakios/bin/pandora_sink</string>
		<string>/hakios/etc/launchd/com.hakios.xpc-sink.plist</string>
	</array>
	<key>RunAtLoad</key>
	<false/>
	<key>StandardErrorPath</key>
	<string>/dev/null</string>
	<key>StandardOutPath</key>
	<string>/dev/null</string>
	<key>UserName</key>
	<string>root</string>
</dict>
</plist>
XPCSINK
		if [ "$BT_SINK_EXCLUDE" -eq 1 ]; then
			"$PY" - "$TREE/etc/launchd/com.hakios.xpc-sink.plist" <<'BT_UNSINK'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1])
d = plistlib.loads(p.read_bytes())
bt_svcs = {
    "com.apple.BTAudioHALPlugin.xpc",
    "com.apple.BTServer.le",
    "com.apple.BluetoothDOServer",
    "com.apple.bluetooth.classic.xpc",
    "com.apple.bluetooth.xpc",
    "com.apple.server.bluetooth",
    "com.apple.server.bluetooth.classic.xpc",
    "com.apple.server.bluetooth.general.xpc",
    "com.apple.server.bluetooth.le.att.xpc",
}
ms = d.get("MachServices", {})
for k in bt_svcs:
    ms.pop(k, None)
p.write_bytes(plistlib.dumps(d, fmt=plistlib.FMT_XML))
BT_UNSINK
			echo "   xpc-sink  /hakios/bin/pandora_sink + com.hakios.xpc-sink.plist (wifip2pd + native BT live)"
		else
			echo "   xpc-sink  /hakios/bin/pandora_sink + com.hakios.xpc-sink.plist (wifip2pd live; BT sunk)"
		fi
	fi
	if [ -f "$D26_DIR/hakios_nfcd" ]; then
		if [ -f "$TREE/etc/launchd/com.hakios.xpc-sink.plist" ]; then
			"$PY" - "$TREE/etc/launchd/com.hakios.xpc-sink.plist" <<'NFC_UNSINK'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1])
d = plistlib.loads(p.read_bytes())
d.get("MachServices", {}).pop("com.apple.nfcd.hwmanager", None)
if "ImmediateRejectServices" in d:
    d["ImmediateRejectServices"] = [s for s in d["ImmediateRejectServices"] if s != "com.apple.nfcd.hwmanager"]
p.write_bytes(plistlib.dumps(d, fmt=plistlib.FMT_XML))
NFC_UNSINK
		fi
		mkdir -p "$TREE/etc/launchd"
		cat > "$TREE/etc/launchd/com.hakios.corenfc.plist" <<'CORENFC'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>EnablePressuredExit</key>
	<false/>
	<key>ExitTimeOut</key>
	<integer>3</integer>
	<key>JetsamProperties</key>
	<dict>
		<key>ActiveSoftMemoryLimit</key>
		<integer>32</integer>
		<key>InactiveHardMemoryLimit</key>
		<integer>32</integer>
		<key>JetsamPriority</key>
		<integer>90</integer>
	</dict>
	<key>KeepAlive</key>
	<false/>
	<key>Label</key>
	<string>com.hakios.corenfc</string>
	<key>MachServices</key>
	<dict>
		<key>com.apple.nfcd.hwmanager</key>
		<true/>
		<key>com.apple.nfcd.service.corenfc</key>
		<true/>
	</dict>
	<key>ProgramArguments</key>
	<array>
		<string>/hakios/bin/hakios_nfcd</string>
	</array>
	<key>RunAtLoad</key>
	<false/>
	<key>StandardErrorPath</key>
	<string>/dev/console</string>
	<key>StandardOutPath</key>
	<string>/dev/console</string>
	<key>UserName</key>
	<string>root</string>
</dict>
</plist>
CORENFC
		echo "   corenfc   /hakios/bin/hakios_nfcd + com.hakios.corenfc.plist (on-demand corenfc + reader-only hwmanager)"
		if [ "$CORENFC_TEST_SECS" -gt 0 ] && [ -f "$D26_DIR/nfc_corenfc_test" ]; then
			_nfc_extra_arg=""
			if [ "$CORENFC_TEST_HWMANAGER" -eq 1 ]; then
				_nfc_extra_arg="		<string>--hwmanager</string>"
			fi
			cat > "$TREE/etc/launchd/com.hakios.corenfctest.plist" <<CORENFCTEST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>KeepAlive</key>
	<false/>
	<key>Label</key>
	<string>com.hakios.corenfctest</string>
	<key>MachServices</key>
	<dict>
		<key>com.hakios.corenfctest</key>
		<true/>
	</dict>
	<key>ProgramArguments</key>
	<array>
		<string>/hakios/bin/nfc_corenfc_test</string>
		<string>--delay</string>
		<string>25</string>
		<string>--timeout</string>
		<string>${CORENFC_TEST_SECS}</string>
${_nfc_extra_arg}
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardErrorPath</key>
	<string>/dev/console</string>
	<key>StandardOutPath</key>
	<string>/dev/console</string>
	<key>UserName</key>
	<string>root</string>
</dict>
</plist>
CORENFCTEST
			echo "   corenfc   staged opt-in launchd test job com.hakios.corenfctest.plist (timeout=${CORENFC_TEST_SECS}s hwmanager=${CORENFC_TEST_HWMANAGER})"
		fi
	fi
	if [ -f "$D26_DIR/mkxpc" ]; then
		# mkxpc runs as PID 1: bindfs-mounts a generated /System/Library/xpc/launchd.plist, then execs launchd.ios
		cp "$D26_DIR/mkxpc" "$TREE/bin/mkxpc"; chmod 755 "$TREE/bin/mkxpc"
		printf 'exec /hakios/bin/mkxpc\n' >> "$TREE/etc/rc"
	else
		printf 'exec /sbin/launchd.darwin\n' >> "$TREE/etc/rc"
	fi
fi
if [ "$NO_BB_INJECT" -eq 1 ]; then
	echo "WARNING: --no-bb-inject skips libhakios26.dylib (will break CASecureIndicatorLayer and touch on Darwin 26 23G90!)" >&2
fi
if [ -f "$D26_DIR/libhakios26.dylib" ] && [ "$NO_BB_INJECT" -eq 0 ]; then
	# Darwin 26: libhakios26.dylib provides 24 MiB pthread stacks (metal=0 software CA),
	# async libEDR server (prevents 40s/frame deadlock), virtual HID touch/buttons,
	# 23G90 activation/setup/Siri-orb/CASecureIndicatorLayer/crash-watch fixes, and PosterBoard RAM-var fixes.
	# Omit libhakios-sb.dylib here to avoid inject_shader_hud.m (Adreno 642L HUD) and 16.5/27.2 hook conflicts.
	cat > "$TREE/etc/inject.conf" <<CONF
/hakios/lib/libhakios26.dylib backboardd SpringBoard PosterBoard Preferences SharingUIService SharingViewService AirDrop
/hakios/lib/libhakios-bb26.dylib CommCenter abm-helper
/hakios/lib/libhakios-cellular.dylib Preferences SpringBoard MobilePhone MobileSMS callservicesd imagent IMDPersistenceAgent ToggleCellularDataModeExtension ControlCenterControlsExtension
/hakios/lib/libhakios-line-ui.dylib Preferences MobilePhone MobileSMS SpringBoard ToggleCellularDataModeExtension ControlCenterControlsExtension
/hakios/lib/libhakios-sms.dylib imagent IMDPersistenceAgent MessagesBlastDoorService UnknownSendersBlastDoorService MobileSMS
/hakios/lib/libhakios-calls.dylib callservicesd InCallService MobilePhone SpringBoard VoiceMemos cameracaptured ScreenshotServicesService assetsd liveactivitiesd
/hakios/lib/libhakios-chrono.dylib chronod
/hakios/lib/libhakios.dylib containermanagerd containermanagerd_system
/hakios/lib/libhakios-statusbar.dylib Compass Measure Maps Weather Preferences MobilePhone MobileSafari Photos SharingUIService SharingViewService AirDrop @apps
/hakios/lib/libhakios-poster.dylib PosterBoard
/hakios/lib/libhakios-wallpaper.dylib CollectionsPoster
/hakios/lib/libhakios-backlight.dylib SpringBoard
/hakios/lib/libhakios-brightness.dylib backboardd SpringBoard Preferences DisplayAndBrightnessSettingsExt ControlCenterControlsExtension
/hakios/lib/libhakios-bluetool.dylib BlueTool bluetoothd
/hakios/lib/libhakios-gnss.dylib gpsd
/hakios/lib/liblocationd-silo.dylib locationd
/hakios/lib/libhakios-locationd.dylib locationd
CONF
else
	if [ "$NO_BB_INJECT" -eq 1 ]; then
		LIBHAKIOS_TARGETS="containermanagerd containermanagerd_system"
	else
		LIBHAKIOS_TARGETS="backboardd containermanagerd containermanagerd_system"
	fi
	cat > "$TREE/etc/inject.conf" <<CONF
/hakios/lib/libhakios.dylib $LIBHAKIOS_TARGETS
/hakios/lib/libhakios-sb.dylib SpringBoard
/hakios/lib/libhakios-statusbar.dylib Compass Measure Maps Weather Preferences MobilePhone MobileSafari Photos SharingUIService SharingViewService AirDrop @apps
/hakios/lib/libhakios-poster.dylib PosterBoard
/hakios/lib/libhakios-wallpaper.dylib CollectionsPoster
/hakios/lib/libhakios-backlight.dylib SpringBoard
/hakios/lib/libhakios-brightness.dylib backboardd SpringBoard Preferences DisplayAndBrightnessSettingsExt ControlCenterControlsExtension
/hakios/lib/libhakios-bb26.dylib CommCenter abm-helper
/hakios/lib/libhakios-cellular.dylib Preferences SpringBoard MobilePhone MobileSMS callservicesd imagent IMDPersistenceAgent ToggleCellularDataModeExtension ControlCenterControlsExtension
/hakios/lib/libhakios-line-ui.dylib Preferences MobilePhone MobileSMS SpringBoard ToggleCellularDataModeExtension ControlCenterControlsExtension
/hakios/lib/libhakios-sms.dylib imagent IMDPersistenceAgent MessagesBlastDoorService UnknownSendersBlastDoorService MobileSMS
/hakios/lib/libhakios-calls.dylib callservicesd InCallService MobilePhone SpringBoard VoiceMemos cameracaptured ScreenshotServicesService assetsd liveactivitiesd
/hakios/lib/libhakios-chrono.dylib chronod
/hakios/lib/libhakios-bluetool.dylib BlueTool bluetoothd
/hakios/lib/libhakios-gnss.dylib gpsd
/hakios/lib/liblocationd-silo.dylib locationd
/hakios/lib/libhakios-locationd.dylib locationd
CONF
fi
if [ -f "$D26_DIR/libhakios-vt.dylib" ]; then
	# M1: let audiomxd connect directly to real airplayd (com.apple.coremedia.endpointmanager.xpc)
	# instead of libhakios-audiomxd.dylib's zero-endpoint stub, and inject Iris/AVC VT plugin.
	printf '/hakios/lib/libhakios-vt.dylib videocodecd mediaserverd mediaplaybackd replayd airplayd assetsd\n' >> "$TREE/etc/inject.conf"
else
	printf '/hakios/lib/libhakios-audiomxd.dylib audiomxd\n' >> "$TREE/etc/inject.conf"
fi
# NOTE: Do NOT inject libhakios-brightness.dylib into backboardd (per K90 inject.c:827-831:
# brightness hooks in backboardd cause it to stop taking "HakiOS touch screen" intermittently).
# NOTE: Do NOT inject libhakios-mad.dylib into mobileactivationd on haotian arm64e:
# inj26.sh builds it without hardware PAC, causing mobileactivationd to SIGTRAP (esr 0xf2000001)
# every 5 seconds. libhakios26.dylib already handles SpringBoard activation (_setupActivationState).
if [ -n "$CONSOLE_LOG" ]; then
	printf '/hakios/lib/libhakios-console.dylib %s\n' "$CONSOLE_LOG" >> "$TREE/etc/inject.conf"
fi

# --- the data volume's start: the skeleton, and the files iOS expects to find in it ---------------
#
# /private/var is a fresh memory filesystem at every boot (init/init.c:1187). init mounts it and then
# creates what etc/var.skel lists, copying in the files it names -- so anything iOS expects to *exist*
# there has to be in this image and in that list. Four of them are made here, from a version string
# and nothing else:
#
#   persona.kb          usermanagerd aborts without it, and runningboardd, backboardd and
#                       SpringBoard then wait behind it (darwin26-boot.md, item 7)
#   imdsmsrecordstore   Messages' migration mark, kIMDPersistenceLastBuild (a later stage)
#   com.apple.appstored LastOSBuildVersion, without which appstored migrates at every launch and
#                       deadlocks on its own lock (a later stage)
#   MobileTimerFlags    FeatureFlags/core_data, off before 27 (a later stage)
#
# The skeleton itself is the one thing that should not be hand-written: iOS's template has a few
# hundred directories and init asks for more than 50 (init.c:1243). --ios-listing takes the `7z l
# -slt` listing of the 23G90 root filesystem and runs the kernel repo's mkvarskel.py on it.
mkdir -p "$TREE/var/keybags" "$TREE/var/mobile/Library/Preferences/ByHost" \
	"$TREE/var/root/Library/Preferences" \
	"$TREE/var/preferences/FeatureFlags/Domain"

"$PY" - "$TREE" "$IOS_BUILD" "$IOS_VERSION" <<'MANIFESTS'
import datetime, os, plistlib, sys
tree, build, version = sys.argv[1], sys.argv[2], sys.argv[3]
prefs = os.path.join(tree, 'var/mobile/Library/Preferences')
for name in ('com.apple.imdsmsrecordstore.plist', 'ByHost/com.apple.imdsmsrecordstore..plist'):
	with open(os.path.join(prefs, name), 'wb') as f:
		plistlib.dump({'kIMDPersistenceLastBuild': build}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.appstored.plist'), 'wb') as f:
	plistlib.dump({'LastOSBuildVersion': build}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.migration.plist'), 'wb') as f:
	plistlib.dump({'LastSystemVersion': build, 'DMLastMigrationResults': {'success': True, 'buildVersion': build}}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.purplebuddy.plist'), 'wb') as f:
	plistlib.dump({'SetupDone': True, 'SetupFinishedAllSteps': True, 'SetupVersion': 99,
	               'ForceNoBuddy': True, 'SetupState': 'SetupUsingAssistant',
	               'SetupLastExit': datetime.datetime(2026, 10, 1)}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.springboard.plist'), 'wb') as f:
	plistlib.dump({'BKNoWatchdogs': True, 'FBDisableWatchdog': True, 'FBLaunchWatchdogScale': 20.0,
	               'SBAutoLockTime': -1, 'SBShowBatteryPercentage': True}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.frontboard.plist'), 'wb') as f:
	plistlib.dump({'FBDisableWatchdog': True, 'FBLaunchWatchdogScale': 20.0}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.keyboard.preferences.plist'), 'wb') as f:
	plistlib.dump({'DidShowContinuousPathIntroduction': True}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.assistant.support.plist'), 'wb') as f:
	plistlib.dump({'Offline Dictation Status': {}}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.VideoProcessing.plist'), 'wb') as f:
	plistlib.dump({'threading': 'auto', 'max-threads': '7'}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(tree, 'var/preferences/com.apple.libEDR.plist'), 'wb') as f:
	plistlib.dump({'MinEDRScalingFactorLimit': 1.0}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(tree, 'var/preferences/FeatureFlags/Domain/MobileTimerFlags.plist'), 'wb') as f:
	plistlib.dump({'core_data': {'Enabled': int(version.split('.')[0]) >= 27}}, f)
with open(os.path.join(tree, 'var/keybags/persona.kb'), 'wb') as f:
	plistlib.dump({'UsePersonaManifestVersion': 1, 'UsePersonaGenerationID': 1,
	               'UserPersonaDictionary': {}}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.locationd.plist'), 'wb') as f:
	plistlib.dump({'LocationServicesEnabled': True, 'LocationServicesEnabledIn8.0': True,
	               'CompassIgnoreCalibration': True}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(tree, 'var/root/Library/Preferences/com.apple.locationd.plist'), 'wb') as f:
	plistlib.dump({'LocationServicesEnabled': True, 'LocationServicesEnabledIn8.0': True,
	               'CompassIgnoreCalibration': True}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.coregps.plist'), 'wb') as f:
	plistlib.dump({'ForceCoreGPSAvailable': True, 'UseLegacyLibXpc': False}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(tree, 'var/root/Library/Preferences/com.apple.coregps.plist'), 'wb') as f:
	plistlib.dump({'ForceCoreGPSAvailable': True, 'UseLegacyLibXpc': False}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(prefs, 'com.apple.InCallService.plist'), 'wb') as f:
	plistlib.dump({'TUCallDisplayStyle': 1, 'incomingCallDisplayStyle': 1, 'callDisplayStyle': 1}, f, fmt=plistlib.FMT_BINARY)
with open(os.path.join(tree, 'var/root/Library/Preferences/com.apple.gpsd.plist'), 'wb') as f:
	plistlib.dump({'ForceGnssDeviceLibraryName': '/hakios/lib/libhakios-gnss.dylib'}, f, fmt=plistlib.FMT_BINARY)
MANIFESTS

if [ -n "$VAR_SKEL" ]; then
	cp "$VAR_SKEL" "$TREE/etc/var.skel"
elif [ -n "$IOS_LISTING" ]; then
	MKVARSKEL="$ROOT/upstream/kernel/darwin/tools/mkvarskel.py"
	if [ ! -f "$MKVARSKEL" ]; then
		echo "pack-darwin26-boot.sh: --ios-listing needs $MKVARSKEL -- run scripts/sync-upstream.sh first" >&2
		exit 2
	fi
	"$PY" "$MKVARSKEL" "$IOS_LISTING" > "$TREE/etc/var.skel"
else
	cat > "$TREE/etc/var.skel" <<'SKEL'
d	1777	0	0	/private/var/tmp
d	755	0	0	/private/var/run
d	755	202	202	/private/var/run/CoreAudio
d	755	0	0	/private/var/boot
d	755	0	0	/private/var/audit
d	755	0	0	/private/var/cores
d	755	0	0	/private/var/empty
d	755	0	0	/private/var/folders
d	755	0	0	/private/var/hardware
d	755	64	64	/private/var/installd
d	755	64	64	/private/var/installd/Library
d	755	64	64	/private/var/installd/Library/Caches
d	755	64	64	/private/var/installd/Library/MobileInstallation
d	755	0	0	/private/var/log
d	755	0	0	/private/var/log/com.apple.xpc.launchd
d	755	0	0	/private/var/logs
d	755	0	0	/private/var/msgs
d	755	0	0	/private/var/networkd
d	755	0	0	/private/var/protected
d	755	0	0	/private/var/spool
d	755	0	0	/private/var/staged_system_apps
d	755	0	0	/private/var/vm
d	755	25	25	/private/var/wireless
d	755	0	0	/private/var/MobileAsset
d	755	0	0	/private/var/MobileAsset/AssetsV2
d	755	0	0	/private/var/MobileSoftwareUpdate
d	755	64	64	/private/var/Keychains
d	755	0	0	/private/var/db
d	755	0	0	/private/var/db/bluetooth
d	755	0	0	/private/var/db/com.apple.xpc.launchd
d	755	0	0	/private/var/db/lockdown
d	755	0	0	/private/var/db/lsd
d	755	0	0	/private/var/db/MobileIdentityData
d	755	0	0	/private/var/db/ManagedConfiguration
d	755	0	0	/private/var/db/eligibilityd
d	755	0	0	/private/var/db/TCC
d	755	0	0	/private/var/db/timezone
d	755	272	272	/private/var/db/uuidtext
d	755	272	272	/private/var/db/diagnostics
d	755	272	272	/private/var/db/diagnostics/timesync
d	1777	0	0	/private/var/db/hakios-metal-cache
d	755	501	501	/private/var/db/hakios-metal-cache/501
d	1777	0	0	/private/var/db/arcturus-engine-cache
d	755	501	501	/private/var/db/arcturus-engine-cache/501
d	755	0	0	/private/var/preferences
d	755	0	0	/private/var/preferences/SystemConfiguration
d	755	0	0	/private/var/preferences/Logging
d	755	0	0	/private/var/preferences/Logging/Subsystems
d	755	0	0	/private/var/preferences/FeatureFlags
d	755	0	0	/private/var/preferences/FeatureFlags/Domain
d	755	0	0	/private/var/Managed Preferences
d	755	0	0	/private/var/Managed Preferences/mobile
d	755	0	0	/private/var/containers
d	775	64	64	/private/var/containers/Bundle
d	775	64	64	/private/var/containers/Bundle/Application
d	775	64	64	/private/var/containers/Bundle/System
d	755	0	0	/private/var/containers/Data
d	755	0	0	/private/var/containers/Data/System
d	755	0	0	/private/var/containers/Shared
d	755	0	0	/private/var/containers/Shared/SystemGroup
d	755	0	0	/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache
d	755	0	0	/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library
d	755	0	0	/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches
d	700	0	0	/private/var/root
d	700	0	0	/private/var/root/Library
d	700	0	0	/private/var/root/Library/Caches
d	700	0	0	/private/var/root/Library/Keychains
d	700	0	0	/private/var/root/Library/Logs
d	700	0	0	/private/var/root/Library/Preferences
d	700	0	0	/private/var/root/Library/Preferences/Bluetooth
d	700	0	0	/private/var/root/Library/Preferences/ByHost
d	755	501	501	/private/var/mobile
d	755	501	501	/private/var/mobile/tmp
d	755	501	501	/private/var/mobile/Documents
d	755	501	501	/private/var/mobile/Media
d	755	501	501	/private/var/mobile/Media/Recordings
d	755	501	501	/private/var/mobile/Media/DCIM
d	755	501	501	/private/var/mobile/Media/DCIM/100APPLE
d	755	501	501	/private/var/mobile/Media/PhotoData
d	755	501	501	/private/var/mobile/Media/PhotoData/Caches
d	755	501	501	/private/var/mobile/Media/PhotoData/CPLAssets
d	755	501	501	/private/var/mobile/Media/PhotoData/Metadata
d	755	501	501	/private/var/mobile/Media/PhotoData/MISC
d	755	501	501	/private/var/mobile/Media/PhotoData/Mutations
d	755	501	501	/private/var/mobile/Media/PhotoData/OutgoingTemp
d	755	501	501	/private/var/mobile/Media/PhotoData/PhotoCloudSharingData
d	755	501	501	/private/var/mobile/Media/PhotoData/Sync
d	755	501	501	/private/var/mobile/Media/PhotoData/Thumbnails
d	755	501	501	/private/var/mobile/Media/PhotoData/UBF
d	755	501	501	/private/var/mobile/Media/PhotoData/Videos
d	755	501	501	/private/var/mobile/Media/Photos
d	755	501	501	/private/var/mobile/Containers
d	755	501	501	/private/var/mobile/Containers/Data
d	755	501	501	/private/var/mobile/Containers/Data/Application
d	755	501	501	/private/var/mobile/Containers/Data/InternalDaemon
d	755	501	501	/private/var/mobile/Containers/Data/PluginKitPlugin
d	755	501	501	/private/var/mobile/Containers/Shared
d	755	501	501	/private/var/mobile/Containers/Shared/AppGroup
d	755	501	501	/private/var/mobile/Library
d	755	501	501	/private/var/mobile/Library/Recordings
d	755	501	501	/private/var/mobile/Library/ReplayKit
d	755	501	501	/private/var/mobile/Library/Application Support
d	755	501	501	/private/var/mobile/Library/Audio
d	755	501	501	/private/var/mobile/Library/BackBoard
d	755	501	501	/private/var/mobile/Library/Bluetooth
d	755	501	501	/private/var/mobile/Library/MobileBluetooth
d	755	501	501	/private/var/mobile/Library/Keychains
d	755	501	501	/private/var/mobile/Library/Caches
d	755	501	501	/private/var/mobile/Library/Caches/com.apple.LaunchServices
d	755	501	501	/private/var/mobile/Library/Caches/com.apple.IconServices
d	755	501	501	/private/var/mobile/Library/Caches/com.apple.ReplayKit
d	755	501	501	/private/var/mobile/Library/Caches/com.apple.assetsd
d	755	501	501	/private/var/mobile/Library/CoreDuet
d	755	501	501	/private/var/mobile/Library/CoreDuet/Knowledge
d	755	501	501	/private/var/mobile/Library/FrontBoard
d	755	501	501	/private/var/mobile/Library/Logs
d	755	501	501	/private/var/mobile/Library/MobileInstallation
d	755	501	501	/private/var/mobile/Library/Preferences
d	755	501	501	/private/var/mobile/Library/Preferences/Bluetooth
d	755	501	501	/private/var/mobile/Library/Preferences/ByHost
d	755	501	501	/private/var/mobile/Library/SpringBoard
d	755	501	501	/private/var/mobile/Library/TCC
d	755	501	501	/private/var/mobile/Library/UserConfigurationProfiles
d	755	501	501	/private/var/mobile/Library/SMS
d	755	501	501	/private/var/mobile/Library/SMS/Attachments
d	755	501	501	/private/var/mobile/Library/SMS/Drafts
d	755	501	501	/private/var/mobile/Library/Messages
d	755	501	501	/private/var/mobile/Library/CallHistoryDB
d	755	501	501	/private/var/mobile/Library/Voicemail
d	755	501	501	/private/var/mobile/Library/AddressBook
l	/usr/share/zoneinfo.default	/private/var/db/timezone/zoneinfo
l	/var/db/timezone/zoneinfo/UTC	/private/var/db/timezone/localtime
SKEL
	echo "pack-darwin26-boot.sh: note: using built-in 86-directory iOS 26 var.skel (pass --ios-listing for an IPSW-exact template)" >&2
fi

# --- optional AnnibaleMetal shader cache: stage it in the image and let var.skel materialize it ----------
if [ -n "$CACHE_STREAM" ]; then
	"$PY" "$ROOT/scripts/cache_seed.py" "$SHADER_CACHE_DIR" "$TREE/etc/cache.seed" "$CACHE_STREAM"
elif [ -n "$SHADER_CACHE_DIR" ]; then
	"$PY" - "$SHADER_CACHE_DIR" "$TREE" "$STAGE_WORK/varcache.skel" <<'PY'
import os, pathlib, shutil, sys
src = pathlib.Path(sys.argv[1]); tree = pathlib.Path(sys.argv[2]); out = pathlib.Path(sys.argv[3])
NAMES = ("annibale-pipeharvest", "annibale-aircache", "annibale-ir3cache", "annibale-nircache")
MAX_TOTAL = 32 << 20
if not any((src / n).is_dir() for n in NAMES):
    sys.exit("shader-cache: %s has none of %s" % (src, ", ".join(NAMES)))
dirs, files, total, counts = [], [], 0, {}
for name in NAMES:
    sd = src / name
    if not sd.is_dir():
        continue
    for cur, dnames, fnames in os.walk(sd):
        dnames.sort(); fnames.sort()
        rel_cur = pathlib.Path(cur).relative_to(sd)
        for d in dnames:
            rel = (rel_cur / d).as_posix() if str(rel_cur) != "." else d
            dirs.append("/private/var/db/%s/%s" % (name, rel))
        for f in fnames:
            if f.startswith("."):
                continue
            p = pathlib.Path(cur) / f
            if not p.is_file() or p.is_symlink():
                continue
            rel = (rel_cur / f).as_posix() if str(rel_cur) != "." else f
            head = p.open("rb").read(8)
            if f.endswith(".harvest") and not head.startswith(b"ANNHARV"):
                sys.exit("shader-cache: %s is not a harvest file (magic %r)" % (p, head))
            if f.endswith(".air") and p.stat().st_size == 0:
                sys.exit("shader-cache: empty AIR cache file %s" % p)
            dst = tree / "etc/hakios-varcache" / name / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(p, dst)
            files.append(("/private/var/db/%s/%s" % (name, rel), "/etc/hakios-varcache/%s/%s" % (name, rel)))
            total += p.stat().st_size
            counts[name] = counts.get(name, 0) + 1
if total > MAX_TOTAL:
    sys.exit("shader-cache: %d bytes staged exceeds the %d byte cap" % (total, MAX_TOTAL))
for tgt, srcp in files:
    if len(tgt) >= 200 or len(srcp) >= 200:
        sys.exit("shader-cache: path too long for init.c in_image()/var.skel: %s" % tgt)
lines = ["d\t777\t0\t0\t%s" % d for d in dirs]
lines += ["f\t666\t0\t0\t%s\t%s" % (t, sp) for t, sp in files]
out.write_text(("\n".join(lines) + "\n") if lines else "", encoding="utf-8")
print("   shader-cache: %d files, %d bytes staged (%s)" % (len(files), total,
    ", ".join("%s=%d" % (k, counts[k]) for k in NAMES if k in counts)))
PY
fi

# Assemble etc/var.skel cleanly: persona.kb first, all parent dirs guaranteed before appended files,
# and verify size < 262144 bytes (init/init.c mount_writable() skeleton[262144] buffer).
"$PY" - "$TREE/etc/var.skel" "$STAGE_WORK/varcache.skel" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
varcache = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else None
orig_lines = [ln for ln in p.read_text(encoding="utf-8").replace("\r\n", "\n").splitlines() if ln.strip()]
seen_dirs = set()
for ln in orig_lines:
    parts = ln.split("\t")
    if len(parts) >= 5 and parts[0] == "d":
        seen_dirs.add(parts[4])

head = [
    "d\t700\t0\t0\t/private/var/keybags",
    "f\t600\t0\t0\t/private/var/keybags/persona.kb\t/var/keybags/persona.kb",
]
seen_dirs.add("/private/var/keybags")
orig_lines = [
    ln for ln in orig_lines
    if not (len(ln.split("\t")) >= 5 and ln.split("\t")[0] == "d" and ln.split("\t")[4] == "/private/var/keybags")
]

required_dirs = [
    ("755", "501", "501", "/private/var/mobile"),
    ("755", "501", "501", "/private/var/mobile/Library"),
    ("755", "501", "501", "/private/var/mobile/Library/Preferences"),
    ("755", "501", "501", "/private/var/mobile/Library/Preferences/ByHost"),
    ("755", "501", "501", "/private/var/mobile/Library/SMS"),
    ("755", "501", "501", "/private/var/mobile/Library/SMS/Attachments"),
    ("755", "501", "501", "/private/var/mobile/Library/SMS/Drafts"),
    ("755", "501", "501", "/private/var/mobile/Library/Messages"),
    ("755", "501", "501", "/private/var/mobile/Library/CallHistoryDB"),
    ("755", "501", "501", "/private/var/mobile/Library/Voicemail"),
    ("755", "501", "501", "/private/var/mobile/Library/AddressBook"),
    ("755", "501", "501", "/private/var/mobile/Library/Carrier Bundles"),
    ("755", "501", "501", "/private/var/mobile/Library/Carrier Bundles/BundleLinks"),
    ("755", "501", "501", "/private/var/mobile/Library/Carrier Bundles/Library"),
    ("755", "501", "501", "/private/var/mobile/Library/Carrier Bundles/Library/Preferences"),
    ("755", "501", "501", "/private/var/mobile/Library/Carrier Bundles/Overlay"),
    ("755", "501", "501", "/private/var/mobile/Library/CountryBundles"),
    ("755", "501", "501", "/private/var/mobile/Library/CountryBundles/BundleLinks"),
    ("755", "25", "25", "/private/var/wireless"),
    ("755", "25", "25", "/private/var/wireless/Library"),
    ("755", "25", "25", "/private/var/wireless/Library/Preferences"),
    ("755", "25", "25", "/private/var/wireless/Library/Databases"),
    ("755", "25", "25", "/private/var/wireless/Library/Logs"),
    ("755", "25", "25", "/private/var/wireless/Library/CallHistory"),
    ("755", "25", "25", "/private/var/wireless/Library/Carrier Bundles"),
    ("755", "0", "0", "/private/var/preferences"),
    ("755", "0", "0", "/private/var/preferences/FeatureFlags"),
    ("755", "0", "0", "/private/var/preferences/FeatureFlags/Domain"),
    ("700", "0", "0", "/private/var/root"),
    ("700", "0", "0", "/private/var/root/Library"),
    ("700", "0", "0", "/private/var/root/Library/Preferences"),
    ("755", "0", "0", "/private/var/root/Library/Caches"),
    ("755", "0", "0", "/private/var/root/Library/Caches/locationd"),
    ("755", "0", "0", "/private/var/root/Library/Caches/com.apple.wifid"),
    ("777", "0", "0", "/private/var/db/locationd"),
    ("755", "501", "501", "/private/var/mobile/Library/locationd"),
    ("755", "501", "501", "/private/var/mobile/Library/ControlCenter"),
    ("755", "501", "501", "/private/var/mobile/Library/chronod"),
    ("755", "501", "501", "/private/var/mobile/Library/chronod/icons"),
    ("777", "0", "0", "/private/var/db/gpsd"),
    # K90 var.skel.extra's four AnnibaleMetal cache directories (0777 so root/mobile/_iconservices share them)
    ("777", "0", "0", "/private/var/db/annibale-aircache"),
    ("777", "0", "0", "/private/var/db/annibale-ir3cache"),
    ("777", "0", "0", "/private/var/db/annibale-nircache"),
    ("777", "0", "0", "/private/var/db/annibale-pipeharvest"),
]
tail = []
for mode, uid, gid, d in required_dirs:
    if d not in seen_dirs:
        tail.append(f"d\t{mode}\t{uid}\t{gid}\t{d}")
        seen_dirs.add(d)
tail.extend([
    "f\t600\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.imdsmsrecordstore.plist\t/var/mobile/Library/Preferences/com.apple.imdsmsrecordstore.plist",
    "f\t600\t501\t501\t/private/var/mobile/Library/Preferences/ByHost/com.apple.imdsmsrecordstore..plist\t/var/mobile/Library/Preferences/ByHost/com.apple.imdsmsrecordstore..plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.appstored.plist\t/var/mobile/Library/Preferences/com.apple.appstored.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.migration.plist\t/var/mobile/Library/Preferences/com.apple.migration.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.purplebuddy.plist\t/var/mobile/Library/Preferences/com.apple.purplebuddy.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.springboard.plist\t/var/mobile/Library/Preferences/com.apple.springboard.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.frontboard.plist\t/var/mobile/Library/Preferences/com.apple.frontboard.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.keyboard.preferences.plist\t/var/mobile/Library/Preferences/com.apple.keyboard.preferences.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.assistant.support.plist\t/var/mobile/Library/Preferences/com.apple.assistant.support.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.VideoProcessing.plist\t/var/mobile/Library/Preferences/com.apple.VideoProcessing.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.locationd.plist\t/var/mobile/Library/Preferences/com.apple.locationd.plist",
    "f\t644\t0\t0\t/private/var/root/Library/Preferences/com.apple.locationd.plist\t/var/root/Library/Preferences/com.apple.locationd.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.coregps.plist\t/var/mobile/Library/Preferences/com.apple.coregps.plist",
    "f\t644\t0\t0\t/private/var/root/Library/Preferences/com.apple.coregps.plist\t/var/root/Library/Preferences/com.apple.coregps.plist",
    "f\t644\t501\t501\t/private/var/mobile/Library/Preferences/com.apple.InCallService.plist\t/var/mobile/Library/Preferences/com.apple.InCallService.plist",
    "f\t644\t0\t0\t/private/var/root/Library/Preferences/com.apple.gpsd.plist\t/var/root/Library/Preferences/com.apple.gpsd.plist",
    "f\t644\t0\t0\t/private/var/preferences/com.apple.libEDR.plist\t/var/preferences/com.apple.libEDR.plist",
    "f\t644\t0\t0\t/private/var/preferences/FeatureFlags/Domain/MobileTimerFlags.plist\t/var/preferences/FeatureFlags/Domain/MobileTimerFlags.plist",
])
if varcache is not None and varcache.is_file():
    for line in varcache.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) >= 5 and parts[0] == "d":
            if parts[4] in seen_dirs:
                continue
            seen_dirs.add(parts[4])
        tail.append(line)
out = ("\n".join(head + orig_lines + tail) + "\n").encode("utf-8")
if len(out) >= 262144:
    sys.exit(f"pack-darwin26-boot.sh: etc/var.skel is {len(out)} bytes (>= 262144 byte init.c buffer limit)")
print(f"   var.skel   {len(out)} bytes, {len(head + orig_lines + tail)} lines")
p.write_bytes(out)
PY

# 300,000-byte pattern verified by init.c test_files()
"$PY" -c 'import sys; sys.stdout.buffer.write(bytes((i * 31 + (i >> 8)) & 0xFF for i in range(300000)))' > "$TREE/share/pattern.bin"

# Generate strict LF manifest with explicit 040755 dirs, 0100755 Mach-O executables/dylibs, 0100644 data, 0120755 symlinks
"$PY" - "$TREE" "$MANIFEST" <<'PY'
import os, pathlib, sys
tree = pathlib.Path(sys.argv[1])
manifest = pathlib.Path(sys.argv[2])

lines = []
for cur, dirs, files in os.walk(tree):
    dirs.sort()
    files.sort()
    rel_cur = pathlib.Path(cur).relative_to(tree)
    if str(rel_cur) != ".":
        lines.append(f"040755\t0\t0\t{rel_cur.as_posix()}")
    for name in files:
        p = pathlib.Path(cur) / name
        rel = p.relative_to(tree).as_posix()
        if p.is_symlink():
            lines.append(f"0120755\t0\t0\t{rel}\t{os.readlink(p)}")
            continue
        is_exec = (
            rel.startswith("sbin/")
            or rel.startswith("bin/")
            or rel.endswith(".dylib")
            or rel == "lib/HakiosAudio.driver/HakiosAudio"
            or rel == "lib/HakiosMetal.bundle/HakiosMetal"
            or rel == "lib/AnnibaleMetal.bundle/AnnibaleMetal"
        )
        mode = "0100755" if is_exec else "0100644"
        lines.append(f"{mode}\t0\t0\t{rel}")

# Symlinks created purely in manifest (no host symlink dependency on Windows/NTFS)
lines.append("0120755\t0\t0\ttmp\t/private/var/tmp")
lines.append("0120755\t0\t0\thal/HakiosAudio.driver\t/hakios/lib/HakiosAudio.driver")
lines.append("0120755\t0\t0\tCryptexes/OS\t/System/Cryptexes/OS")
lines.append("0120755\t0\t0\tCryptexes/App\t/System/Cryptexes/App")

raw = ("\n".join(lines) + "\n").encode("utf-8")
assert b"\r" not in raw, "CR byte leaked into LF manifest"
manifest.write_bytes(raw)
exec_count = sum(1 for l in lines if l.startswith("0100755\t"))
print(f"   manifest  {len(lines)} entries ({exec_count} explicit 0100755 executables, strict LF)")
PY

mkdir -p "$ROOT/work/darwin26"
RAMDISK_OUT="$ROOT/work/darwin26/darwin26-root.apfs"
if [ "$RAMDISK_ONLY" -eq 1 ] && [ -n "$OUT_IMG" ]; then
	RAMDISK_OUT="$OUT_IMG"
fi
rm -f "$RAMDISK_OUT"
"$PY" "$MKAPFS" -z "${MKAPFS_PLAIN[@]}" -o "$RAMDISK_OUT" "Root=$TREE,manifest=$MANIFEST"
echo "   ramdisk   $RAMDISK_OUT ($(stat -c %s "$RAMDISK_OUT" 2>/dev/null || stat -f %z "$RAMDISK_OUT") bytes)"

CMDLINE="-v console_screen=1 console_scale=2 crash_console=1 launchd_unsecure_cache=1 ignition_level=${IGNITION_LEVEL:-1} unentitled_ios_sim_launch=1 exec_env=$EXEC_ENV cpus=8 rd=md0 ufs_probe=4 root_apfs=$ROOT_APFS scmi_perf=2 scmi_perf_doorbell=2 backlight=2 thermal=2 buttons=1 touchscreen=1 metal=$METAL_MODE"
if [ "$METAL_MODE" -eq 0 ]; then
	CMDLINE="$CMDLINE siri_orb=0"
fi
if [ "$UFS_WRITE" = 1 ]; then
	CMDLINE="$CMDLINE ufs_write=1"
fi
if [ "$VAR_APFS" = 1 ]; then
	CMDLINE="$CMDLINE var_apfs=1"
fi
if [ "$DUALBOOT_MENU" = 1 ]; then
	CMDLINE="$CMDLINE dualboot_menu=1"
fi
if [ "$METAL_MODE" -ne 0 ] || [ -n "$FW_DIR" ]; then
	case " $EXTRA_ARGS " in
		*" adreno8="*) ;;
		*) CMDLINE="$CMDLINE adreno8=14" ;;
	esac
	case " $EXTRA_ARGS " in
		*" adreno8_ifpc="*) ;;
		*) CMDLINE="$CMDLINE adreno8_ifpc=1" ;;
	esac
	case " $EXTRA_ARGS " in
		*" adreno8_preempt="*) ;;
		*) CMDLINE="$CMDLINE adreno8_preempt=0" ;;
	esac
	case " $EXTRA_ARGS " in
		*" adreno8_dcvs_drain="*) ;;
		*)
			if [ "$METAL_MODE" -eq 2 ]; then
				CMDLINE="$CMDLINE adreno8_dcvs_drain=0"
			else
				CMDLINE="$CMDLINE adreno8_dcvs_drain=1"
			fi
			;;
	esac
fi
if [ -z "$DPU_FLIP" ]; then
	if [ "$METAL_MODE" -ne 0 ]; then
		DPU_FLIP="1"
	else
		DPU_FLIP="0"
	fi
fi
case "$DPU_FLIP" in
	0) ;;
	1|2|3) CMDLINE="$CMDLINE dpu_flip=$DPU_FLIP" ;;
	*) echo "pack-darwin26-boot.sh: invalid --dpu-flip value '$DPU_FLIP' (use 0|1|2|3)" >&2; exit 2 ;;
esac
if [ -z "$DPU_SCALE" ]; then
	if [ "$DPU_FLIP" = "1" ]; then
		DPU_SCALE="1"
	else
		DPU_SCALE="0"
	fi
fi
case "$DPU_SCALE" in
	0)
		if [ "$DPU_FLIP" = "1" ]; then
			CMDLINE="$CMDLINE dpu_scale=0"
		fi
		;;
	1)
		if [ "$DPU_FLIP" = "1" ]; then
			CMDLINE="$CMDLINE dpu_scale=1"
		fi
		;;
	*) echo "pack-darwin26-boot.sh: invalid --dpu-scale value '$DPU_SCALE' (use 0|1)" >&2; exit 2 ;;
esac
# Solidify verified haotian flagship tuning for hardware Metal (--metal 1 / --metal 2).
if [ "$METAL_MODE" -eq 1 ]; then
	case " $EXTRA_ARGS " in
		*" pandora_tu_debug="*) ;;
		*) CMDLINE="$CMDLINE pandora_tu_debug=nocb" ;;
	esac
fi
if [ "$METAL_MODE" -eq 2 ]; then
	case " $EXTRA_ARGS " in
		*" gpu_coherent="*) ;;
		*) CMDLINE="$CMDLINE gpu_coherent=1" ;;
	esac
fi
if [ "$METAL_MODE" -ne 0 ]; then
	case " $EXTRA_ARGS " in
		*" th_trip="*) ;;
		*)
			if [ "$METAL_MODE" -eq 2 ]; then
				CMDLINE="$CMDLINE th_trip=580"
			else
				CMDLINE="$CMDLINE th_trip=850"
			fi
			;;
	esac
	case " $EXTRA_ARGS " in
		*" th_clear="*) ;;
		*)
			if [ "$METAL_MODE" -eq 2 ]; then
				CMDLINE="$CMDLINE th_clear=500"
			else
				CMDLINE="$CMDLINE th_clear=780"
			fi
			;;
	esac
	case " $EXTRA_ARGS " in
		*" th_critical="*) ;;
		*)
			if [ "$METAL_MODE" -eq 2 ]; then
				CMDLINE="$CMDLINE th_critical=950"
			else
				CMDLINE="$CMDLINE th_critical=1020"
			fi
			;;
	esac
	case " $EXTRA_ARGS " in
		*" th_period_ms="*) ;;
		*) CMDLINE="$CMDLINE th_period_ms=500" ;;
	esac
	case " $EXTRA_ARGS " in
		*" th_boot_grace="*) ;;
		*) CMDLINE="$CMDLINE th_boot_grace=0" ;;
	esac
fi
case " $EXTRA_ARGS " in
	*" psci_idle="*) ;;
	*) CMDLINE="$CMDLINE psci_idle=1" ;;
esac
case " $EXTRA_ARGS " in
	*" psci_cl5="*) ;;
	*) CMDLINE="$CMDLINE psci_cl5=1" ;;
esac
# Read-only TI BQ27Z561 @ 0x55 fuel gauge poller (kernel-0104; override with battery_sm8750=0)
case " $EXTRA_ARGS " in
	*" battery_sm8750="*) ;;
	*) CMDLINE="$CMDLINE battery_sm8750=1" ;;
esac
if [ "$ENABLE_HAPTICS" -eq 1 ]; then
	case " $EXTRA_ARGS " in
		*" cs35l43="*) ;;
		*) CMDLINE="$CMDLINE cs35l43=5" ;;
	esac
fi
if [ "$ENABLE_SPEAKER" -eq 1 ] && [ "$METAL_MODE" -eq 2 ]; then
	case " $EXTRA_ARGS " in
		*" adsp_sm8750="*) ;;
		*) CMDLINE="$CMDLINE adsp_sm8750=1" ;;
	esac
	case " $EXTRA_ARGS " in
		*" sensors="*) ;;
		*) CMDLINE="$CMDLINE sensors=1" ;;
	esac
	if [ "$SENSORS_STAGED" -eq 1 ]; then
		case " $EXTRA_ARGS " in
			*" bl_auto="*) ;;
			*) CMDLINE="$CMDLINE bl_auto=1" ;;
		esac
	fi
	case " $EXTRA_ARGS " in
		*" audio_sm8750="*) ;;
		*)
			if [ "$SPEAKER_TEST_TONE" -eq 1 ]; then
				CMDLINE="$CMDLINE audio_sm8750=2"
			else
				CMDLINE="$CMDLINE audio_sm8750=1"
			fi
			;;
	esac
fi
# Optional diagnostic: keep the kernel framebuffer console on screen (show() then skips userland draw/flip; not an overlay)
if [ "$FB_CONSOLE_KEEP" = "1" ]; then
	case " $EXTRA_ARGS " in
		*" fb_console_keep="*) ;;
		*) CMDLINE="$CMDLINE fb_console_keep=1" ;;
	esac
fi
# --diag a12.8: kernel 5-minute diag sampler (diag=1) and the thermal/latency lines on the console
if [ "$DIAG" -eq 1 ]; then
	for diag_default in diag=1 diag_sec=300 diag_period_ms=5000; do
		case " $EXTRA_ARGS " in
			*" ${diag_default%%=*}="*) ;;
			*) CMDLINE="$CMDLINE $diag_default" ;;
		esac
	done
	case " $EXTRA_ARGS " in
		*" tl_console="*) ;;
		*) CMDLINE="$CMDLINE tl_console=1" ;;
	esac
	echo "   diag      see final boot-args for overrides, fb_console_keep=$FB_CONSOLE_KEEP"
fi
# A-13.8 --cache-export: out_mb=N creates /dev/hakios-out (drivers/board/audio.c out_init; max 256 MB)
if [ "$CACHE_EXPORT_SECS" -gt 0 ]; then
	case " $EXTRA_ARGS " in
		*" out_mb="*) echo "   cache-export extra-args already sets out_mb=; leaving it as given" ;;
		*) CMDLINE="$CMDLINE out_mb=$OUTBOX_MB" ;;
	esac
fi
# WCN7861 Bluetooth (H-141: verified with explicit bt=2 bt_peri=1). Auto mode only enables it when
# the 5 firmware files are staged at the top level of FW_DIR (they are copied to /fw, where bt_uart.c looks).
if [ "$ENABLE_BT" != "0" ]; then
	case " $EXTRA_ARGS " in
		*" bt="*)
			echo "   bt        boot-arg bt= already set in --extra-args; leaving Bluetooth args untouched"
			;;
		*)
			BT_FW_OK=0
			BT_FW_NOTE=""
			if [ -z "${TREE:-}" ] && [ -z "$FW_DIR" ] && [ -z "$BT_FW_DIR" ]; then
				BT_FW_NOTE="no --fw-dir/--bt-fw-dir (and none auto-detected), so the WCN7861 firmware is not staged in /fw"
			else
				BT_FW_MISSING=""
				for _btfw in "${BT_FW_FILES[@]}"; do
					if [ ! -f "${TREE:-}/fw/$_btfw" ] &&
					   { [ -z "$BT_FW_DIR" ] || [ ! -f "$BT_FW_DIR/$_btfw" ]; } &&
					   { [ -z "$FW_DIR" ] || [ ! -f "$FW_DIR/$_btfw" ]; }; then
						BT_FW_MISSING="${BT_FW_MISSING:+$BT_FW_MISSING }$_btfw"
					fi
				done
				if [ -z "$BT_FW_MISSING" ]; then
					BT_FW_OK=1
				else
					BT_FW_NOTE="missing in /fw: $BT_FW_MISSING"
				fi
			fi
			if [ "$BT_FW_OK" -eq 1 ]; then
				CMDLINE="$CMDLINE bt=2 bt_peri=1"
				echo "   bt        enabled bt=2 bt_peri=1 (all 5 WCN7861 firmware files staged in /fw)"
			elif [ "$ENABLE_BT" = "1" ]; then
				CMDLINE="$CMDLINE bt=2 bt_peri=1"
				echo "pack-darwin26-boot.sh: WARNING: --bt forces bt=2 bt_peri=1, but $BT_FW_NOTE; the PERI/TME-L/HCI firmware download will fail (bt_uart.c logs 'PERI fw /fw/... missing')" >&2
			else
				echo "   bt        auto: bt=2 bt_peri=1 not added ($BT_FW_NOTE)"
			fi
			;;
	esac
fi
if [ -n "$EXTRA_ARGS" ]; then
	CMDLINE="$CMDLINE $EXTRA_ARGS"
fi
# Product profile: loader product strings (product_model_number=, product_region=, product_regulatory=)
# only when the active product's loader_strings are set (product/iphone17promax.json); empty for the
# shipped baseline, where the loader keeps its documented defaults. An --extra-args word earlier on
# the cmdline wins, because the loader takes the first match.
if [ -n "$PY" ] && [ -f "$ROOT/scripts/product_profile.py" ]; then
	PRODUCT_LOADER_ARGS=$("$PY" "$ROOT/scripts/product_profile.py" loader-args) || exit 2
	if [ -n "$PRODUCT_LOADER_ARGS" ]; then
		CMDLINE="$CMDLINE $PRODUCT_LOADER_ARGS"
	fi
fi
"${PY:-python3}" "$ROOT/scripts/validate-session.py" "$CMDLINE" || exit 2
# Memory window switch (Phase 3, kernel-0150/0151): off by default (no memsize entry -> loader keeps
# MAX_MEM_SIZE 0x1F0000000 = 7.75 GiB). A tier name or 0xHEX is resolved through the profile
# (device.memory.window: 12gb = 0x2C0000000, 16gb = 0x3C0000000, hard limit 0x480000000 = 18 GiB).
MEMSIZE_HEX=""
case "$MEM_WINDOW" in
	off|default|"") ;;
	*)
		if [ -z "$PY" ] || [ ! -f "$ROOT/scripts/product_profile.py" ]; then
			echo "pack-darwin26-boot.sh: --mem-window $MEM_WINDOW needs python3 and scripts/product_profile.py" >&2
			exit 2
		fi
		if ! MEMSIZE_HEX=$("$PY" "$ROOT/scripts/product_profile.py" mem-window "$MEM_WINDOW"); then
			echo "pack-darwin26-boot.sh: --mem-window $MEM_WINDOW rejected (see above)" >&2
			exit 2
		fi
		[ -n "$MEMSIZE_HEX" ] || { echo "pack-darwin26-boot.sh: --mem-window $MEM_WINDOW resolved to nothing" >&2; exit 2; }
		echo "   mem-window  $MEM_WINDOW -> payload memsize=$MEMSIZE_HEX"
		;;
esac

echo "== 4. 64 MiB XNUP payload redline check (0xB9000000..0xBD000000; UFS DMA @ 0xBD000000) =="
if [ "$RAMDISK_ONLY" -eq 1 ]; then
	"$PY" - "$RAMDISK_OUT" "$KERNEL_BIN" "$LOADER_BIN" "$CMDLINE" "$OC_DIR" "$IDENTITY_BIN" "$MEMSIZE_HEX" <<'PY'
import pathlib, sys
ramdisk = pathlib.Path(sys.argv[1])
kernel = pathlib.Path(sys.argv[2]) if sys.argv[2] else None
loader = pathlib.Path(sys.argv[3]) if sys.argv[3] else None
cmdline = sys.argv[4]
oc_dir = pathlib.Path(sys.argv[5])
identity = pathlib.Path(sys.argv[6]) if sys.argv[6] else None
memsize = sys.argv[7] if len(sys.argv) > 7 else ""
PAYLOAD_ROOM = 0x04000000 - 0x1000  # 64 MiB - 4 KiB
rd_sz = ramdisk.stat().st_size
if kernel and kernel.is_file() and loader and loader.is_file() and (oc_dir / "Library").is_dir():
    sys.path.insert(0, str(oc_dir))
    from Library import OcBootImageLib
    pay = OcBootImageLib.payload(
        [("loader.efi", loader.read_bytes()),
         ("kernel", kernel.read_bytes()),
         ("ramdisk", ramdisk.read_bytes())]
        + ([("identity", identity.read_bytes())] if identity else [])
        + ([("memsize", memsize.encode("ascii") + b"\0")] if memsize else []),
        cmdline,
    )
    total = len(pay)
    headroom = PAYLOAD_ROOM - total
    print(f"   loader.efi : {loader.stat().st_size:>10d} B ({loader.stat().st_size / 1048576:5.2f} MiB)")
    print(f"   kernel     : {kernel.stat().st_size:>10d} B ({kernel.stat().st_size / 1048576:5.2f} MiB)")
    print(f"   ramdisk    : {rd_sz:>10d} B ({rd_sz / 1048576:5.2f} MiB)")
    print(f"   XNUP total : {total:>10d} B ({total / 1048576:5.2f} MiB) / {PAYLOAD_ROOM / 1048576:5.2f} MiB max")
    if total > PAYLOAD_ROOM:
        sys.exit(f"REDLINE FAIL: XNUP payload exceeds 64 MiB window by {-headroom} bytes!")
    print(f"   headroom   : {headroom:>10d} B ({headroom / 1048576:5.2f} MiB free before 0xBD000000 UFS DMA)")
else:
    if rd_sz > PAYLOAD_ROOM:
        sys.exit(f"REDLINE FAIL: ramdisk alone ({rd_sz} B) exceeds 64 MiB window!")
    print(f"   ramdisk    : {rd_sz:>10d} B ({rd_sz / 1048576:5.2f} MiB) [kernel/loader not supplied]")
PY
	echo "READY (ramdisk-only): $RAMDISK_OUT"
	echo "boot-args: $CMDLINE"
	exit 0
fi

OUT_IMG=${OUT_IMG:-$ROOT/work/darwin26/boot-darwin26-metal${METAL_MODE}.img}
mkdir -p "$(dirname "$OUT_IMG")"

EFI_DIR="$OC_DIR/out/haotian/EFI"
"$PY" - "$OC_DIR" "$EFI_DIR" "$DUET_BIN" "$LOADER_BIN" "$KERNEL_BIN" "$RAMDISK_OUT" "$CMDLINE" "$OUT_IMG" "$IDENTITY_BIN" "$EMIT_RUN_FILES" "$RUN_SECS" "$MEMSIZE_HEX" <<'PY'
import os, pathlib, sys
oc_dir = pathlib.Path(sys.argv[1])
efi_dir = pathlib.Path(sys.argv[2])
duet_bin = pathlib.Path(sys.argv[3])
loader_bin = pathlib.Path(sys.argv[4])
kernel_bin = pathlib.Path(sys.argv[5])
ramdisk_bin = pathlib.Path(sys.argv[6])
cmdline = sys.argv[7]
out_img = pathlib.Path(sys.argv[8])
identity = pathlib.Path(sys.argv[9]) if sys.argv[9] else None
run_dir = sys.argv[10] if len(sys.argv) > 10 else ""
run_secs = sys.argv[11] if len(sys.argv) > 11 else "180"
memsize = sys.argv[12] if len(sys.argv) > 12 else ""

sys.path.insert(0, str(oc_dir))
from Library import OcAvbLib, OcBootImageLib, OcConfigurationLib as C, OcDuetLib

PAYLOAD_ROOM = OcDuetLib.PAYLOAD_MAX - 0x1000  # 0x03FFF000
pay = OcBootImageLib.payload(
    [("loader.efi", loader_bin.read_bytes()),
     ("kernel", kernel_bin.read_bytes()),
     ("ramdisk", ramdisk_bin.read_bytes())]
    + ([("identity", identity.read_bytes())] if identity else [])
    + ([("memsize", memsize.encode("ascii") + b"\0")] if memsize else []),
    cmdline,
)
total = len(pay)
headroom = PAYLOAD_ROOM - total
print(f"   loader.efi : {loader_bin.stat().st_size:>10d} B ({loader_bin.stat().st_size / 1048576:5.2f} MiB)")
print(f"   kernel     : {kernel_bin.stat().st_size:>10d} B ({kernel_bin.stat().st_size / 1048576:5.2f} MiB)")
print(f"   ramdisk    : {ramdisk_bin.stat().st_size:>10d} B ({ramdisk_bin.stat().st_size / 1048576:5.2f} MiB)")
print(f"   XNUP total : {total:>10d} B ({total / 1048576:5.2f} MiB) / {PAYLOAD_ROOM / 1048576:5.2f} MiB max")
if total > PAYLOAD_ROOM:
    sys.exit(f"REDLINE FAIL: XNUP payload ({total} B) exceeds 64 MiB window by {-headroom} bytes!")
print(f"   headroom   : {headroom:>10d} B ({headroom / 1048576:5.2f} MiB free before 0xBD000000 UFS DMA)")

# Pack Android boot.img using EFI config/DTB/AVB when phone dump exists, else raw haotian GOP defaults
dtb_bytes = b""
header_ver = 4
payload_base = 0xB9000000
os_version = 0
android_cmdline = ""
page_size = 4096
fb = (0xFC800000, 1440, 3200, 1440)
avb_cfg = None

if (efi_dir / "OC/config.plist").is_file():
    cfg = C.load(efi_dir)
    uefi = cfg["UEFI"]
    dtb_path = efi_dir / uefi["DeviceTree"]
    if dtb_path.is_file():
        dtb_bytes = dtb_path.read_bytes()
    fb_base = cfg["Booter"]["Loader"]["FramebufferBase"]
    out_cfg = uefi["Output"]
    if fb_base and out_cfg["Width"] and out_cfg["Height"]:
        fb = (fb_base, out_cfg["Width"], out_cfg["Height"], out_cfg["Stride"] or out_cfg["Width"])
    fb_fast = cfg["Booter"]["Fastboot"]
    header_ver = fb_fast["HeaderVersion"]
    payload_base = uefi["PayloadBase"]
    os_version = fb_fast["OsVersion"]
    android_cmdline = fb_fast["Cmdline"]
    page_size = fb_fast["PageSize"]
    avb_cfg = fb_fast["Avb"]
else:
    print("   note: no phone EFI dump at upstream/bootloader/out/haotian/EFI; packing with haotian GOP defaults (no stock DTB/AVB)")

image = OcDuetLib.boot_image(
    duet_bin.read_bytes(), pay, dtb_bytes, fb,
    header_ver, payload_base, os_version, android_cmdline, page_size,
)
if avb_cfg and avb_cfg.get("Footer"):
    image = OcAvbLib.hash_footer(image, avb_cfg["PartitionSize"], avb_cfg["Properties"], avb_cfg["KernelCmdline"])
# Write to a sibling temp file and atomically replace: OUT_IMG only ever holds a complete image.
tmp_img = out_img.with_name(out_img.name + ".tmp")
tmp_img.write_bytes(image)
os.replace(tmp_img, out_img)
print(f"   packed    : {out_img} ({len(image)} B, header v{header_ver}, payload_base={payload_base:#x})")

# A-13.8: resident-loader cache-export files (loader-only image + kernel/ramdisk payload without loader)
if run_dir:
    rdir = pathlib.Path(run_dir)
    rdir.mkdir(parents=True, exist_ok=True)
    run_cmd = cmdline if "loader_return_after=" in cmdline else (cmdline + f" loader_return_after={run_secs}").strip()
    entries = [("kernel", kernel_bin.read_bytes()), ("ramdisk", ramdisk_bin.read_bytes())]
    if identity:
        entries.append(("identity", identity.read_bytes()))
    if memsize:
        entries.append(("memsize", memsize.encode("ascii") + b"\0"))
    run_pay = OcBootImageLib.payload(entries, run_cmd)
    (rdir / "run.payload").write_bytes(run_pay)
    res_pay = OcBootImageLib.payload([("loader.efi", loader_bin.read_bytes())], usb=True)
    res_img = OcDuetLib.boot_image(duet_bin.read_bytes(), res_pay, dtb_bytes, fb, header_ver, payload_base,
                                   os_version, android_cmdline, page_size)
    if avb_cfg and avb_cfg.get("Footer"):
        res_img = OcAvbLib.hash_footer(res_img, avb_cfg["PartitionSize"], avb_cfg["Properties"],
                                       avb_cfg["KernelCmdline"])
    (rdir / "resident.img").write_bytes(res_img)
    (rdir / "run.cmdline").write_text(run_cmd + "\n", encoding="utf-8")
    print(f"   run files  : {rdir}/resident.img ({len(res_img)} B), run.payload ({len(run_pay)} B), "
          f"loader_return_after={run_secs}")
PY

echo "== 5. Recording boot.img sha256 + build record (pack_record.py) =="
PACK_ARGS_JSON=$("$PY" - "$METAL_MODE" "$METAL_ARG" "$EXTRA_ARGS" "$FB_CONSOLE_KEEP" "$ENABLE_HAPTICS" "$ENABLE_BT" "$DPU_FLIP" "$DPU_SCALE" "$VAR_APFS" "$RUN_ID" "$DIAG" "$SHADER_CACHE_DIR" "$CACHE_EXPORT_SECS" "$OUTBOX_MB" "$RUN_SECS" "$MEMSIZE_HEX" "$CACHE_STREAM" "$UFS_WRITE" "$DUALBOOT_MENU" <<'PY'
import json, sys
a = sys.argv[1:]
print(json.dumps({
    "metal_mode": int(a[0]),
    "metal_arg": a[1],
    "extra_args": a[2],
    "fb_console_keep": int(a[3]),
    "enable_haptics": int(a[4]),
    "enable_bt": a[5],
    "dpu_flip": a[6],
    "dpu_scale": a[7],
    "var_apfs": int(a[8]),
    "ufs_write": int(a[17]) if len(a) > 17 else 0,
    "dualboot_menu": int(a[18]) if len(a) > 18 else 0,
    "run_id": a[9],
    "diag": int(a[10]),
    "shader_cache_dir": a[11],
    "cache_stream": a[16],
    "cache_export_secs": int(a[12]),
    "outbox_mb": int(a[13]),
    "run_secs": int(a[14]),
    "mem_size_hex": a[15] if len(a) > 15 else "",
}, sort_keys=True))
PY
)
PACK_RECORD_ARGS=(write --img "$OUT_IMG" --producer pack-darwin26-boot.sh --artifact-dir "$ARTIFACT_DIR" \
	--kernel "$KERNEL_BIN" --loader "$LOADER_BIN" --openduet "$DUET_BIN" --root "$RAMDISK_OUT" \
	--cmdline "$CMDLINE" --repo "$ROOT")
if [ -n "$IDENTITY_BIN" ]; then
	PACK_RECORD_ARGS+=(--identity "$IDENTITY_BIN")
fi
if [ -n "$FW_DIR" ] && [ -d "$FW_DIR" ]; then
	PACK_RECORD_ARGS+=(--fw-dir "$FW_DIR")
fi
if [ -n "$GPU2_DIR" ] && [ -d "$GPU2_DIR" ]; then
	PACK_RECORD_ARGS+=(--gpu2-dir "$GPU2_DIR")
elif [ -n "$ANNIBALE_DIR" ] && [ -d "$ANNIBALE_DIR" ]; then
	PACK_RECORD_ARGS+=(--gpu2-dir "$ANNIBALE_DIR")
fi
if [ -n "$SHADER_CACHE_DIR" ]; then
	PACK_RECORD_ARGS+=(--shader-cache-dir "$SHADER_CACHE_DIR")
fi
if [ -f "$ARTIFACT_MANIFEST" ]; then
	PACK_RECORD_ARGS+=(--manifest "$ARTIFACT_MANIFEST")
fi
if [ "$ALLOW_DIFFERENT_HEAD" -eq 1 ]; then
	PACK_RECORD_ARGS+=(--allow-different-head)
fi
"$PY" "$ROOT/scripts/pack_record.py" "${PACK_RECORD_ARGS[@]}" --pack-args "$PACK_ARGS_JSON"

echo
echo "READY: $OUT_IMG"
echo "boot-args: $CMDLINE"
echo "Boot from RAM (zero flash writes): fastboot boot \"$OUT_IMG\""
