#!/usr/bin/env bash
# Build-integrity gates for haotian-hakios.
#
#   scripts/verify-build-gates.sh --static         # source tree only: patch series, build lists, CI triggers, boot-args
#   scripts/verify-build-gates.sh --built DIR      # static + post-build artifact/symbol gates on out-artifacts DIR
#   scripts/verify-build-gates.sh --pack DIR       # packed boot.img record gate on DIR (DIR/boot.img plus the
#                                                  #   sidecars DIR/boot.img.sha256 and DIR/boot.img.build.json written
#                                                  #   by scripts/pack_record.py; checks record sha256/inputs/artifact
#                                                  #   manifest consistency and record repo.head == current HEAD)
#
# --static is cheap and runs on every push (check.yml) and before every kernel build.
# --built runs on the macOS runner after the QEMU smoke test and must pass before artifacts are uploaded.
# --pack runs locally after scripts/fetch-ci-and-pack.sh or scripts/pack-darwin26-boot.sh.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODE=static
DIR=""
case "${1:-}" in
	--static) MODE=static ;;
	--built)  MODE=built; DIR=${2:?--built needs the out-artifacts directory}; [ -d "$DIR" ] || { echo "no such directory: $DIR" >&2; exit 1; } ;;
	--pack)   MODE=pack; DIR=${2:?--pack needs the directory holding boot.img}; [ -d "$DIR" ] || { echo "no such directory: $DIR" >&2; exit 1; } ;;
	*) echo "usage: $0 --static | --built DIR | --pack DIR" >&2; exit 2 ;;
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

if [ "$MODE" = "pack" ]; then
	echo "== pack record gate: $DIR (boot.img + boot.img.sha256 + boot.img.build.json) =="
	if ! command -v python3 >/dev/null 2>&1; then
		fail "python3 not found for pack record verification"
	elif [ ! -s "$DIR/boot.img" ]; then
		fail "missing or empty: $DIR/boot.img"
	else
		rc=0
		out=$(python3 "$ROOT/scripts/pack_record.py" verify --img "$DIR/boot.img" --repo "$ROOT" --gates 2>&1) || rc=$?
		while IFS= read -r line; do
			case "$line" in
				"ok "*) ok "${line#ok }" ;;
				"fail "*) fail "${line#fail }" ;;
				"") ;;
				*) fail "pack_record.py: $line" ;;
			esac
		done <<< "$out"
		if [ "$rc" -ne 0 ] && [ "$fails" -eq 0 ]; then
			fail "pack_record.py verify exited $rc"
		fi
	fi
	echo "== build gates (pack): $([ "$fails" -eq 0 ] && echo PASS || echo "$fails FAILED") =="
	[ "$fails" -eq 0 ]
	exit $?
fi

echo "== 1. patch series numbering and lock =="
if command -v python3 >/dev/null 2>&1; then
	if python3 "$ROOT/scripts/build_manifest.py" --repo "$ROOT" --numbering; then :; else fail "patch series numbering"; fi
else
	fail "python3 not found for manifest checks"
fi
need_file "$ROOT/board.dts"; need_file "$ROOT/soc.dtsi"; need_file "$ROOT/upstream.lock"
for f in scripts/apply-patches.sh scripts/pack-darwin26-boot.sh scripts/fetch-ci-and-pack.sh \
         scripts/build-manifest.sh scripts/build_manifest.py scripts/verify-build-gates.sh \
         scripts/pack_record.py scripts/build-annibale-metal.sh scripts/collect-annibale-cache.sh \
         scripts/export-k90-cache.sh scripts/cache_archive.py scripts/export-haotian-cache.sh \
         scripts/test-duet-usb.sh scripts/test-duet-usb-hw.sh \
         scripts/test-boot-interface.py scripts/qemu_boot_test.py scripts/pack_boot_payload.py \
         scripts/make_qemu_chain_image.py \
         boot/xnuloader/build.sh boot/xnuloader/module.json uefi/build.sh uefi/module.json \
         uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch \
         uefi/patches/0002-opendu-hand-ufs-to-the-os.patch \
         tools/mkxpc.c tools/haptic_check.c tools/cache_dump.c tools/duet_usb_selftest.c \
         tools/duet_usb_hw_selftest.c tools/hakios_product_profile.h \
         tools/vt/hakios_iris.h tools/vt/videotoolbox_iris.c \
         tools/vt/videotoolbox_avc.mm tools/vt/videotoolbox_replaykit.mm \
         scripts/test-m1-iris-vt.py \
         product/iphone17promax.json product/README.md scripts/product_profile.py \
         .github/workflows/kernel-macos.yml .github/workflows/gpu2-metal-macos.yml .github/workflows/check.yml \
         .github/workflows/annibale-metal-macos.yml; do
	need_file "$ROOT/$f"
done

echo "== 2. CI triggers: kernel workflow must rebuild on every build input =="
WF="$ROOT/.github/workflows/kernel-macos.yml"
for pat in "'board.dts'" "'soc.dtsi'" "'upstream.lock'" "'patches/*.patch'" "'tools/*.c'" "'tools/*.h'" \
           "'tools/**'" "'scripts/pack-darwin26-boot.sh'" "'scripts/fetch-ci-and-pack.sh'" \
           "'scripts/build-gpu2-metal.sh'" "'scripts/build-manifest.sh'" \
           "'scripts/build_manifest.py'" "'scripts/verify-build-gates.sh'" "'scripts/apply-patches.sh'" \
           "'scripts/test-boot-interface.py'" "'scripts/qemu_boot_test.py'" "'scripts/pack_boot_payload.py'" \
           "'scripts/make_qemu_chain_image.py'" "'boot/**'" "'uefi/build.sh'" "'uefi/module.json'" \
           "'uefi/patches/**'" "'README.md'" "'patches/gpu2/*.patch'"; do
	if LC_ALL=C grep -q -F -- "$pat" "$WF"; then ok "kernel-macos.yml path trigger $pat"; else fail "kernel-macos.yml path trigger missing $pat"; fi
done
for lit in 'HakiosAudio' 'HakiosAudio.plist' 'libhakios26.dylib' 'libhakios-brightness.dylib' 'libhakios-cellular.dylib' 'tools/inject_cellular.m' 'libhakios-bb26.dylib' 'tools/inject_bb26.c' 'libhakios-sms.dylib' 'libhakios-calls.dylib' 'tools/inject_sms.m' 'tools/inject_calls.m' 'libhakios-audiomxd.dylib' 'tools/inject_audiomxd.c' 'libhakios-vt.dylib' 'libhakios-gnss.dylib' 'libhakios-locationd.dylib' 'xtra_fetch' 'nfc_bridge' 'tools/nfc_bridge.c' 'hakios_nfcd' 'tools/hakios_nfcd.m' 'nfc_corenfc_test' 'tools/nfc_corenfc_test.m' 'mkxpc' \
           'verify-build-gates.sh --static' 'verify-build-gates.sh --built' 'build-manifest.json' \
           'tools/haptic_check.c' 'haptic_check' 'pack_boot_payload.py' 'qemu_boot_test.py' \
           'test-boot-interface.py' 'OpenDuet.fd' 'boot/xnuloader/build.sh' 'uefi/build.sh'; do
	if LC_ALL=C grep -q -F -- "$lit" "$WF"; then ok "kernel-macos.yml builds/checks $lit"; else fail "kernel-macos.yml missing $lit"; fi
done
for j in '  uefi:' '  xnuloader:' '  xnu:' '  boot-payload:' 'needs: [uefi, xnuloader, xnu]'; do
	if LC_ALL=C grep -q -F -- "$j" "$WF"; then ok "kernel-macos.yml job $j"; else fail "kernel-macos.yml job missing: $j"; fi
done
G2WF="$ROOT/.github/workflows/gpu2-metal-macos.yml"
for pat in "'patches/gpu2/*.patch'" "'scripts/build-gpu2-metal.sh'"; do
	if LC_ALL=C grep -q -F -- "$pat" "$G2WF"; then ok "gpu2-metal-macos.yml path trigger $pat"; else fail "gpu2-metal-macos.yml path trigger missing $pat"; fi
done
AWF="$ROOT/.github/workflows/annibale-metal-macos.yml"
for pat in "'patches/annibale/*.patch'" "'scripts/build-annibale-metal.sh'"; do
	if LC_ALL=C grep -q -F -- "$pat" "$AWF"; then ok "annibale-metal-macos.yml path trigger $pat"; else fail "annibale-metal-macos.yml path trigger missing $pat"; fi
done
has "$WF" 'xcrun --sdk macosx --find clang++' "power C++ tests use Apple Clang"
has "$WF" 'xcrun --sdk macosx --find clang)' "power C tests use Apple Clang"
has "$WF" 'xcrun --sdk macosx --show-sdk-path' "power tests use macOS headers"
if [ "$(grep -Fc 'bash phone/scripts/ensure-macos-llvm.sh' "$WF")" -eq 3 ]; then
	ok "UEFI, XNULoader and XNU stage LLVM before extracting"
else
	fail "missing checked LLVM setup"
fi
if LC_ALL=C grep -q -F 'shellcheck -S warning scripts/*.sh tools/*.sh' "$ROOT/.github/workflows/check.yml"; then
	ok "check.yml lints scripts with shellcheck -S warning"
else
	fail "check.yml missing shellcheck lint step"
fi
if LC_ALL=C grep -q -F 'bash scripts/apply-patches.sh --check' "$WF"; then ok "CI runs apply-patches --check"; else fail "CI does not run apply-patches --check"; fi
if LC_ALL=C grep -q -F 'verify-build-gates.sh' "$ROOT/.github/workflows/check.yml"; then ok "check.yml runs static gates"; else fail "check.yml does not run verify-build-gates.sh"; fi

lock_get() { # lock_get <section> <key> <lockfile> (same parsing as scripts/sync-upstream.sh)
	awk -v sec="[$1]" -v key="$2" '
		$0 == sec { insec = 1; next }
		/^\[/     { insec = 0 }
		insec && $0 ~ "^" key "[ \t]*=" {
			sub("^" key "[ \t]*=[ \t]*", ""); gsub(/[ \t\r]+$/, ""); print; exit
		}' "$3"
}
env_get() { # env_get <KEY> <workflow>
	awk -v key="$1" '
		$0 ~ "^[ \t]+" key ":" {
			sub("^[ \t]+" key ":[ \t]*", ""); gsub(/["\r]/, ""); gsub(/[ \t]+$/, ""); print; exit
		}' "$2"
}
for pair in KERNEL_SHA:kernel BOOTLOADER_SHA:bootloader UEFI_SHA:uefi; do
	key=${pair%%:*}; sec=${pair#*:}
	want=$(lock_get "$sec" sha "$ROOT/upstream.lock")
	for wf in "$ROOT/.github/workflows/kernel-macos.yml" "$ROOT/.github/workflows/check.yml"; do
		got=$(env_get "$key" "$wf")
		if [ -n "$want" ] && [ "$got" = "$want" ]; then
			ok "${wf#$ROOT/} $key matches upstream.lock [$sec] (${want:0:10})"
		else
			fail "${wf#$ROOT/} $key '$got' != upstream.lock [$sec] sha '$want'"
		fi
	done
done
if [ "$(lock_get xnuloader sha "$ROOT/upstream.lock")" = "$(lock_get kernel sha "$ROOT/upstream.lock")" ] && \
   [ "$(lock_get xnuloader path "$ROOT/upstream.lock")" = "arch/arm64/boot" ]; then
	ok "upstream.lock [xnuloader] aliases [kernel] at arch/arm64/boot"
else
	fail "upstream.lock [xnuloader] does not alias [kernel] at arch/arm64/boot"
fi

echo "== 3. kernel build list and driver sources (after patches) =="
if [ -f "$K/kernel/patches/0001-build.patch" ]; then
	BL="$K/kernel/patches/0001-build.patch"
	for src in 'bsd/dev/board/cs35l43.c' 'bsd/dev/board/dpu_sm8750.c' 'bsd/dev/board/ufs.c' 'bsd/dev/board/ufshc.c' \
	           'bsd/dev/board/synaptics.c' 'bsd/dev/board/bt_uart.c' 'bsd/dev/board/adreno_gen8.c' \
	           'bsd/dev/board/backlight.c' 'bsd/dev/board/buttons.c' 'bsd/dev/board/scmi_perf.c' \
	           'bsd/dev/board/thermal.c' 'bsd/dev/board/haptic.c' 'bsd/dev/board/modem_sm8750.c' \
	           'bsd/dev/board/iris_sm8750.c' 'bsd/dev/board/iris_sm8750_hw.c' 'bsd/dev/board/iris_sm8750_hfi.c' \
	           'iokit/Kernel/BoardHaptics.cpp' 'iokit/Kernel/MiniM2Scaler.cpp'; do
		if LC_ALL=C grep -q -F -- "+$src" "$BL"; then ok "build list has $src"; else fail "build list misses $src"; fi
	done
	if [ -f "$K/drivers/board/cs35l43.c" ]; then
		for lit in 'HakiosHapticsReady();' 'cs40l26: LIVE Darwin haptics active' \
		           'cs40l26: /dev/hakios-haptic opened by userland' 'first non-zero actuator waveform' \
		           'cs40l26: tap write failed (dur=%u mbox=%u)' \
		           'cs40l26: vibration write failed (dur=%u mbox=%u)' \
		           'cs40l26: actuator waveform below threshold (peak=%u), not played' \
		           'ENXIO'; do
			has "$K/drivers/board/cs35l43.c" "$lit" "cs35l43.c contains '$lit'"
		done
		has "$K/drivers/iokit/BoardHaptics.cpp" 'AHSFirmwareReadyNotifier' "BoardHaptics.cpp defines AHSFirmwareReadyNotifier"
		has "$K/components/audio/audio_plugin.c" 'hakios: audio: the actuator plays:' "audio plugin reports Actuator I/O"
		has "$K/components/audio/audio_plugin.c" 'actuator opened /dev/hakios-haptic' "audio plugin logs actuator-open result (kernel-0073)"
		has "$K/components/audio/audio_plugin.c" 'sink_open(void)' "audio plugin has sink_open() retry helper (kernel-0075)"
		has "$K/components/audio/audio_plugin.c" 'hakios: audio: actuator write failed (errno %d)' "audio plugin logs actuator write failure (kernel-0076)"
		has "$K/drivers/board/adreno_gen8.c" 'adreno8_smmu_cb_sync(g_a8.smmu, g_a8.cb0_off, GPU_CONTEXT)' "adreno_gen8.c syncs CB0 TLB on map/unmap (kernel-0077)"
		has "$K/drivers/iokit/MiniIOMobileFramebuffer.cpp" 'hakios_display_reveal_console(void)' "MiniIOMobileFramebuffer defines hakios_display_reveal_console (kernel-0077)"
		has "$K/drivers/iokit/BoardGPU.cpp" 'hakios_display_reveal_console();' "BoardGPU reveals console on fatal GPU hang (kernel-0077)"
		has "$K/userland/userland/src/inject26.c" 'QOS_CLASS_USER_INTERACTIVE' "inject26.c runs HID callbacks at USER_INTERACTIVE QoS (kernel-0078)"
		has "$K/userland/userland/src/inject26.c" 'touch_watchdog_thread' "inject26.c includes TouchDetectionMode digitizer self-heal (kernel-0078)"
		has "$K/drivers/board/scmi_perf.c" 'scmi_gov_thread' "scmi_perf.c includes dynamic SCMI CPU governor (kernel-0079)"
		has "$K/drivers/board/adreno_gen8.c" 'GPU OOB released for IFPC inter-frame GX collapse' "adreno_gen8.c releases OOB_GPU for IFPC (kernel-0079)"
		has "$K/init/init.c" 'AnnibaleMetal.bundle on sda35 /System/Library/Extensions' "init.c bind-mounts AnnibaleMetal.bundle (kernel-0080)"
		has "$K/drivers/board/adreno_gen8.c" 'adreno8_smmu_cb_sync_range(' "adreno_gen8.c uses per-range TLBIVA unmap sync (kernel-0080)"
		has "$K/drivers/board/adreno_gen8.c" 'uint32_t ifpc = 0u;' "adreno_gen8.c defaults adreno8_ifpc to 0 (kernel-0080)"
		has "$K/drivers/iokit/BoardGPU.cpp" '#define GPU_KEPT                512' "BoardGPU expands GPU_KEPT pool to 512 (kernel-0080)"
		has "$K/drivers/board/thermal.c" 'th_boot_grace' "thermal.c has boot thermal grace (kernel-0081)"
		has "$K/drivers/board/thermal.c" 'diag: t=' "thermal.c has the diag=1 sampler line (kernel-0081)"
		has "$K/drivers/board/thermal_core.h" 'th_boot_policy' "thermal_core.h defines th_boot_policy (kernel-0081)"
		has "$K/drivers/board/scmi_perf.c" 'hakios_scmi_perf_status' "scmi_perf.c exports governor status for diag (kernel-0081)"
		has "$K/drivers/iokit/MiniIOMobileFramebuffer.cpp" 'hakios_fb_swaps_shown' "MiniIOMobileFramebuffer exports the swap counter (kernel-0081)"
		has "$K/init/init.c" '/private/var/db/annibale-pipeharvest' "init.c creates the Annibale harvest/nir cache dirs (kernel-0081)"
	else
		fail "upstream kernel not patched: $K/drivers/board/cs35l43.c missing"
	fi
	if [ -f "$K/arch/arm64/boot/src/run.c" ]; then
		has "$K/arch/arm64/boot/src/run.c" 'acoustic_id = 8023' "loader emits MobileGestalt acoustic-id 8023"
	fi
else
	skip "upstream/kernel not staged (run scripts/sync-upstream.sh and scripts/apply-patches.sh); kernel source gates skipped"
fi

echo "== 3b. SM8750 modem bring-up, phase 1 (kernel-0090) =="
MP="$K/drivers/board/modem_sm8750.c"
if [ -f "$MP" ]; then
	has "$MP" 'SMEM_PHYS                 0x81d00000u' 'modem_sm8750 uses haotian SMEM 0x81d00000'
	has "$MP" 'IPCC_PHYS                 0x00406000u' 'modem_sm8750 uses haotian IPCC 0x406000'
	has "$MP" 'PAS_MODEM_DTB             38u' 'modem_sm8750 loads modem_dtb with PAS 38'
	has "$MP" 'PAS_MODEM                 4u' 'modem_sm8750 loads modem with PAS 4'
	has "$MP" 'DSM1_PHYS                 0x84a00000ULL' 'modem_sm8750 assigns haotian DSM1 0x84a00000'
	has "$MP" 'DSM2_PHYS                 0x89300000ULL' 'modem_sm8750 assigns haotian DSM2 0x89300000'
	has "$MP" 'hakios_ufs_modem_fw_stream' 'modem_sm8750 streams firmware read-only from UFS LUN4'
	has "$MP" 'ITEM_SMP2P_OURS           428u' 'modem_sm8750 uses MPSS SMP2P items 428/435'
	has "$MP" 'GLINK_CHANNEL_NAME      "IPCRTR"' 'modem_sm8750 opens GLINK channel IPCRTR'
	has "$MP" 'modem_sm8750=' 'modem_sm8750 documents its boot-arg'
	has "$K/drivers/board/drivers.c" 'hakios_modem_sm8750_init();' 'drivers.c starts the SM8750 modem driver'
	has "$ROOT/patches/kernel-0090-modem-sm8750-mpss-bringup.patch" 'modem_sm8750.c' 'kernel-0090 carries modem_sm8750.c'
	has "$ROOT/patches/kernel-0090-modem-sm8750-mpss-bringup.patch" 'hakios_modem_sm8750_init();' 'kernel-0090 wires drivers.c'
	has "$ROOT/patches/kernel-0090-modem-sm8750-mpss-bringup.patch" 'bsd/dev/board/modem_sm8750.c' 'kernel-0090 adds the driver to the build list'
	has "$MP" 'RMTFS_SERVICE           14u' 'modem_sm8750 offers RMTFS service 14'
	has "$MP" 'RMTFS_BUFFER_PA         0x9d400000ULL' 'modem_sm8750 puts the RMTFS buffer in reserved cdsp_region (0x9d400000)'
	has "$MP" 'RMTFS_BUFFER_SIZE       0x400000u' 'modem_sm8750 RMTFS buffer is 4 MiB'
	has "$MP" 'QMI_SVC_UIM                     0x0bu' 'modem_sm8750 speaks QMI UIM (0x0b)'
	has "$MP" 'hakios_nas_client_open(&nas_client, &modem_qrtr_ops' 'modem_sm8750 opens the transport-independent NAS client'
	has "$MP" 'hakios_cellular_publish(nas_client.connected' 'modem_sm8750 publishes cellular state to the sysctls'
	has "$MP" 'hakios_cellular_publish_sim' 'modem_sm8750 publishes SIM state'
	has "$MP" 'modem_sm8750_normtfs' 'modem_sm8750 RMTFS can be turned off with modem_sm8750_normtfs=1'
	has "$K/drivers/board/ufs.c" 'ufs_lun5_read_partition' 'ufs.c reads modemst1/2/fsg/fsc from UFS LUN 5'
	has "$K/drivers/board/ufs.c" 'lun != 5u' 'ufs.c read-only executor admits LUN 5 (no write op)'
	has "$K/include/board/nas.h" 'hakios_cellular_publish' 'nas.h declares the cellular publish hooks'
	has "$ROOT/patches/kernel-0091-modem-sm8750-rmtfs-qmi-phase2.patch" 'RMTFS_SERVICE' 'kernel-0091 carries phase 2 (RMTFS/QMI)'
	has "$ROOT/patches/kernel-0091-modem-sm8750-rmtfs-qmi-phase2.patch" 'ufs_lun5_read_partition' 'kernel-0091 carries LUN 5 modemst read'
	has "$ROOT/patches/kernel-0091-modem-sm8750-rmtfs-qmi-phase2.patch" 'hakios_cellular_publish' 'kernel-0091 publishes cellular state'
	echo "== 3c. SM8750 text messages / SMS (kernel-0096, WMS + /dev/hakios-sms) =="
	has "$MP" 'QMI_WMS_SVC             0x05u' 'modem_sm8750 speaks QMI WMS (service 5)'
	has "$MP" 'WMS_RAW_SEND            0x0020u' 'modem_sm8750 sends SMS-SUBMIT by WMS Raw Send'
	has "$MP" 'WMS_RAW_READ            0x0022u' 'modem_sm8750 reads received TPDUs by WMS Raw Read'
	has "$MP" 'WMS_SEND_ACK            0x0037u' 'modem_sm8750 acknowledges delivered texts'
	has "$MP" 'hakios-sms' 'modem_sm8750 offers /dev/hakios-sms'
	has "$MP" 'SYSCTL_UINT(_kern_hakios, OID_AUTO, sms_received' 'modem_sm8750 publishes sms_received sysctl'
	has "$MP" 'SYSCTL_UINT(_kern_hakios, OID_AUTO, sms_sent' 'modem_sm8750 publishes sms_sent sysctl'
	has "$MP" 'modem_sms_off' 'modem_sm8750 documents modem_sms_off boot-arg'
	has "$K/workbench/modem_sm8750_test.c" 'wms_scenario' 'workbench tests QMI WMS + /dev/hakios-sms'
	has "$ROOT/patches/kernel-0096-modem-sms-wms.patch" 'QMI_WMS_SVC' 'kernel-0096 carries the QMI WMS SMS driver'
	has "$ROOT/tools/inject_sms.m" '/dev/hakios-sms' 'libhakios-sms reads and writes /dev/hakios-sms'
	has "$ROOT/tools/inject_sms.m" 'MessagesBlastDoorService' 'libhakios-sms handles MessagesBlastDoorService'
	has "$ROOT/tools/inject_sms.m" 'MobileSMS' 'libhakios-sms fixes the MobileSMS launch crash'
	has "$ROOT/tools/inject_sms.m" 'modem_sm8750=1' 'libhakios-sms checks the haotian modem boot-arg'
	has "$ROOT/tools/inject_calls.m" 'com.apple.coretelephony' 'libhakios-calls registers the Phone CallKit call source'
	has "$ROOT/tools/inject_calls.m" '/dev/hakios-voice' 'libhakios-calls reads kernel call state from /dev/hakios-voice'
	pack="$ROOT/scripts/pack-darwin26-boot.sh"
	if defaults=$(bash "$pack" --print-radio-args) && [ -z "$defaults" ] &&
	    ! grep -E 'CMDLINE=.*(wifi_sm8750|modem_sm8750)=' "$pack"; then
		ok "Wi-Fi and modem stay opt-in"
	else
		fail "unexpected radio defaults or broken argument parser"
	fi
	if [ "$(bash "$pack" --print-radio-args --cellular register)" = "modem_sm8750=1 modem_sm8750_noipa=1" ] &&
	    [ "$(bash "$pack" --print-radio-args --cellular data --wifi-stage 4)" = "wifi_sm8750=4 modem_sm8750=1" ] &&
	    ! bash "$pack" --print-radio-args --cellular data --extra-args modem_sm8750=0 >/dev/null 2>&1; then
		ok "registration, IPA/WDS, Wi-Fi and explicit argument conflicts"
	else
		fail "radio mode resolution"
	fi
else
	fail "upstream kernel not patched: $MP missing"
fi

echo "== 4. pack script defaults and boot-args =="
PK="$ROOT/scripts/pack-darwin26-boot.sh"
has "$PK" 'ENABLE_HAPTICS=1' 'haptics enabled by default in pack script'
has "$PK" 'cs35l43=5' 'cs35l43=5 boot-arg emitted when enabled'
has "$PK" '--no-haptics' 'explicit --no-haptics opt-out documented'
has "$PK" 'adreno8_preempt=0' 'adreno8_preempt=0 default in pack script (K90 HWSCHED stability)'
has "$PK" 'adreno8_dcvs_drain=1' 'adreno8_dcvs_drain=1 default in pack script (K90 HFI 30 drain)'
has "$PK" '--annibale-dir' 'pack script supports --annibale-dir for K90 AnnibaleMetal (--metal 2)'
has "$ROOT/scripts/build-annibale-metal.sh" 'libannibaleair.dylib' 'build-annibale-metal.sh builds K90 libannibaleair.dylib'
if LC_ALL=C grep -q -F 'libhakios-brightness.dylib SpringBoard backboardd' "$PK"; then
	fail "pack script still injects libhakios-brightness.dylib into backboardd (breaks HakiOS touch screen)"
else
	ok "pack script does not inject libhakios-brightness.dylib into backboardd"
fi
has "$ROOT/tools/inject_cellular.m" 'PSCapabilityManager' 'cellular UI library hooks PSCapabilityManager'
has "$ROOT/tools/inject_cellular.m" 'cellular-data' 'cellular UI library answers the cellular-data capability'
has "$ROOT/tools/inject_cellular.m" 'kern.hakios.cellular_sim' 'cellular UI library reads the kernel cellular state'
has "$PK" 'libhakios-cellular.dylib' 'pack script requires/stages libhakios-cellular.dylib'
has "$PK" '/hakios/lib/libhakios-cellular.dylib Preferences' 'pack script injects libhakios-cellular into Preferences'
has "$WF" 'tools/inject_cellular.m' 'kernel-macos.yml builds tools/inject_cellular.m'
has "$PK" 'libhakios-sms.dylib imagent' 'pack script injects libhakios-sms into imagent / BlastDoor / MobileSMS'
has "$PK" 'libhakios-calls.dylib callservicesd' 'pack script injects libhakios-calls into callservicesd / InCallService'
has "$WF" 'tools/inject_sms.m' 'kernel-macos.yml builds tools/inject_sms.m'
has "$WF" 'tools/inject_calls.m' 'kernel-macos.yml builds tools/inject_calls.m'
has "$ROOT/patches/kernel-0096-modem-sms-wms.patch" 'wms_scenario' 'kernel-0096 carries the WMS host test scenario'
has "$ROOT/patches/kernel-0141-nfc-sm8750-st21nfc.patch" 'nfc_sm8750.c' 'kernel-0141 carries nfc_sm8750.c'
has "$ROOT/patches/kernel-0141-nfc-sm8750-st21nfc.patch" 'hakios_nfc_sm8750_init()' 'kernel-0141 wires hakios_nfc_sm8750_init() in drivers.c'
has "$ROOT/patches/kernel-0226-nfc-sm8750-quiesce-reset-and-ro-probe.patch" 'hakios_nfc_sm8750_quiesce();' 'kernel-0226 wires hakios_nfc_sm8750_quiesce() in loader_return.c'
has "$ROOT/patches/kernel-0226-nfc-sm8750-quiesce-reset-and-ro-probe.patch" 'nfc8750: ro_probe ' 'kernel-0226 adds read-only nfc_probe=1 boot diagnostic'
has "$ROOT/patches/kernel-0227-nfc-sm8750-hakios-say-telemetry.patch" 'hakios_say("nfc8750: ro_probe ' 'kernel-0227 routes NFC telemetry through hakios_say()'
if LC_ALL=C grep -q -F '0002-adrenometal-binary-archive-opens-empty.patch' "$ROOT/scripts/build-gpu2-metal.sh" && \
   LC_ALL=C grep -E '^[[:space:]]*git[[:space:]].*0002-adrenometal-binary-archive-opens-empty\.patch' "$ROOT/scripts/build-gpu2-metal.sh" >/dev/null; then
	fail "build-gpu2-metal.sh still applies retired gpu2/0002 patch"
else
	ok "build-gpu2-metal.sh does not apply retired gpu2/0002 patch"
fi
has "$ROOT/scripts/build-gpu2-metal.sh" '0004-nativemetal-automatic-heap-headroom-and-quiet-fallback.patch' 'build-gpu2-metal.sh applies gpu2/0004 automatic heap headroom'
if LC_ALL=C grep -q -l -F 'fb_console_keep=1' "$ROOT"/patches/kernel-*.patch 2>/dev/null; then ok "kernel patch provides fb_console_keep diagnostic tunable"; else fail "fb_console_keep diagnostic patch missing"; fi
if LC_ALL=C grep -q -F 'metal=$METAL_MODE' "$PK"; then ok "metal mode passed through to boot-args"; else fail "metal mode not in boot-args"; fi
if LC_ALL=C grep -q -F 'out-artifacts' "$WF"; then ok "kernel workflow uses out-artifacts"; else fail "kernel workflow missing out-artifacts"; fi
has "$PK" 'pack_record.py' 'pack script records boot.img build record via pack_record.py'
has "$PK" '--fb-console-keep' 'pack script documents --fb-console-keep'
has "$PK" '--rc-pre-cmd' 'pack script documents --rc-pre-cmd (background rc command for on-device tests)'
has "$PK" 'fb_console_keep=1' 'pack script emits fb_console_keep=1 when enabled'
has "$PK" 'haptic_check' 'pack script stages darwin26 haptic_check'
has "$PK" '--allow-different-head' 'pack script documents --allow-different-head'
has "$PK" 'build-manifest.json' 'pack script checks artifact build-manifest.json'
has "$PK" 'rm -f "$OUT_IMG" "${OUT_IMG}.sha256" "${OUT_IMG}.build.json"' 'pack script removes stale image+sidecars before packing'
has "$PK" 'os.replace(tmp_img, out_img)' 'pack script writes boot.img atomically (tmp + os.replace)'
has "$ROOT/scripts/fetch-ci-and-pack.sh" 'pack_record.py' 'fetch script records boot.img build record via pack_record.py'
has "$ROOT/scripts/fetch-ci-and-pack.sh" 'RUN_HEAD' 'fetch script checks manifest head vs workflow run head'
has "$ROOT/scripts/fetch-ci-and-pack.sh" 'haptic_check' 'fetch script stages haptic_check into rebuilt root.img'
has "$ROOT/scripts/boot-now.sh" 'pack_record.py' 'boot-now verifies the build record via pack_record.py'
has "$ROOT/scripts/boot-now.sh" '--allow-unrecorded' 'boot-now refuses unrecorded images (override --allow-unrecorded)'
has "$ROOT/scripts/pack_record.py" '.build.json' 'pack_record.py writes the <img>.build.json sidecar'
has "$ROOT/scripts/pack_record.py" '.sha256' 'pack_record.py writes the <img>.sha256 sidecar'
has "$ROOT/scripts/pack_record.py" 'selftest' 'pack_record.py has a selftest command'
has "$ROOT/tools/haptic_check.c" '/dev/hakios-haptic' 'haptic_check targets /dev/hakios-haptic'
has "$ROOT/tools/haptic_check.c" 'haptic_check: PASS' 'haptic_check prints its PASS marker'
has "$PK" '--shader-cache-dir' 'pack script supports --shader-cache-dir (a12.8)'
has "$PK" 'varcache.skel' 'pack script materializes the shader cache through var.skel f lines (a12.8)'
has "$PK" 'annibale-pipeharvest' 'pack script stages the Annibale cache directories (a12.8)'
has "$PK" 'diag=1 diag_sec=300 diag_period_ms=5000' 'pack script --diag emits the 5-minute sampler boot-args (a12.8)'
has "$PK" 'tl_console=1' 'pack script --diag enables tl_console lines (a12.8)'
has "$ROOT/scripts/pack_record.py" 'shader_cache' 'pack_record.py records/verifies the shader cache (a12.8)'
has "$ROOT/scripts/collect-annibale-cache.sh" 'ANNHARV' 'collect-annibale-cache.sh validates harvest magic (a12.8)'
has "$ROOT/scripts/export-k90-cache.sh" '--k90auto' 'export-k90-cache.sh supports the K90 k90auto harness (a12.8)'
has "$ROOT/scripts/export-k90-cache.sh" 'rsh.py' 'export-k90-cache.sh enumerates caches with K90 rsh.py'
has "$ROOT/scripts/export-k90-cache.sh" 'fetch.py' 'export-k90-cache.sh fetches cache files with K90 fetch.py'
has "$ROOT/scripts/export-k90-cache.sh" '--adb' 'export-k90-cache.sh supports an adb-readable device'
has "$ROOT/tools/cache_dump.c" '/dev/hakios-out' 'cache_dump streams to /dev/hakios-out (A-13.8)'
has "$ROOT/tools/cache_dump.c" 'HTCACHE1' 'cache_dump writes the HTCACHE1 stream (A-13.8)'
has "$ROOT/tools/cache_dump.c" 'annibale-pipeharvest' 'cache_dump walks the Annibale cache directories (A-13.8)'
has "$PK" '--cache-export' 'pack script supports --cache-export (A-13.8)'
has "$PK" '--emit-run-files' 'pack script emits resident-loader run files (A-13.8)'
has "$PK" '/hakios/bin/cache_dump' 'pack script runs cache_dump from /etc/rc (A-13.8)'
has "$PK" 'out_mb=$OUTBOX_MB' 'pack script emits out_mb= for /dev/hakios-out (A-13.8)'
has "$ROOT/scripts/export-haotian-cache.sh" '--cache-export' 'export-haotian-cache.sh drives pack --cache-export (A-13.8)'
has "$ROOT/scripts/export-haotian-cache.sh" 'oem sound' 'export-haotian-cache.sh fetches the outbox with oem sound (A-13.8)'
has "$ROOT/scripts/export-haotian-cache.sh" 'get_staged' 'export-haotian-cache.sh fetches staged bytes with get_staged (A-13.8)'
has "$ROOT/scripts/cache_archive.py" 'HTCACHE1' 'cache_archive.py parses HTCACHE1 archives (A-13.8)'
has "$ROOT/scripts/build-annibale-metal.sh" 'patches/annibale' 'build-annibale-metal.sh applies patches/annibale (a12.8)'
has "$ROOT/scripts/build-annibale-metal.sh" 'QOS_CLASS_BACKGROUND' 'build-annibale-metal.sh verifies the background-QoS patches (a12.8)'
has "$ROOT/scripts/build-annibale-metal.sh" '"-Dgallium-drivers=softpipe,freedreno"' 'build-annibale-metal.sh quotes the comma array element (shellcheck SC2054)'

echo "== 4b. OpenDuet USB device stack (opencore-0008) =="
OD="$ROOT/upstream/bootloader/Platform/OpenDuet"
need_file "$ROOT/patches/opencore-0008-opendu-usb-device-stack.patch"
if [ -f "$OD/DuetUsbHw.c" ] && [ -f "$OD/DuetUsbGadget.c" ]; then
	has "$OD/DuetUsbHw.c" 'usb_repeater_init' 'DuetUsbHw.c brings the PMIC eUSB2 repeater up over SPMI (opencore-0008)'
	has "$OD/DuetUsbHw.c" 'USB_SPMI_CHNLS' 'DuetUsbHw.c uses the SPMI v7 write channels (opencore-0008)'
	has "$OD/DuetUsbHw.c" 'M31_XCFGI_71_64' 'DuetUsbHw.c programs the M31 eUSB2 PHY (opencore-0008)'
	has "$OD/DuetUsbHw.c" 'DWC3_GEVNTADRLO' 'DuetUsbHw.c resets DWC3 in device mode and sets up the event ring (opencore-0008)'
	has "$OD/DuetUsbHw.c" '#define USB_OVERRIDE_MAX 32' 'DuetUsbHw.c holds haotian 24-u32 param-override-seq (H-147)'
	has "$OD/DuetUsbHw.c" 'usb_override_capacity_check' 'DuetUsbHw.c asserts the override capacity at compile time (H-147)'
	has "$OD/DuetUsbHw.c" 'i < USB_OVERRIDE_MAX' 'DuetUsbHw.c writes every override pair (H-147)'
	has "$OD/DuetUsbHw.c" 'DUET_USB_HW_TEST' 'DuetUsbHw.c can be hosted by the hardware selftest (H-147)'
	has "$OD/DuetUsbGadget.c" 'usb_duet_start_ex' 'DuetUsbGadget.c implements the HakiOS USB device protocol (opencore-0008)'
	has "$OD/DuetUsbGadget.c" '0x0ebd8a1f' 'DuetUsbGadget.c publishes HAKIOS_USB_DEVICE_GUID (opencore-0008)'
	has "$OD/DuetUsbGadget.c" 'usb_ep0_inspect_setup' 'DuetUsbGadget.c answers control requests from the loader descriptors (opencore-0008)'
	has "$OD/OpenDuet.c" 'usb_duet_register();' 'OpenDuet publishes the USB protocol before starting the loader (opencore-0008)'
	has "$OD/OpenDuet.c" 'publish_protocol' 'OpenDuet has a UEFI protocol registry (opencore-0008)'
else
	fail "upstream bootloader not patched: $OD/DuetUsbHw.c or DuetUsbGadget.c missing (run scripts/apply-patches.sh)"
fi
if LC_ALL=C grep -q -F 'scripts/test-duet-usb.sh' "$ROOT/.github/workflows/check.yml"; then
	ok "check.yml runs the OpenDuet USB gadget host selftest"
else
	fail "check.yml missing the OpenDuet USB gadget host selftest step"
fi
if LC_ALL=C grep -q -F 'scripts/test-duet-usb-hw.sh' "$ROOT/.github/workflows/check.yml"; then
	ok "check.yml runs the OpenDuet USB hardware/repeater host selftest"
else
	fail "check.yml missing the OpenDuet USB hardware/repeater host selftest step"
fi
has "$ROOT/tools/duet_usb_selftest.c" 'getvar:board' 'duet_usb_selftest.c drives a fastboot-style bulk transfer'
has "$ROOT/tools/duet_usb_hw_selftest.c" 'haotian_override' 'duet_usb_hw_selftest.c checks haotian 12-pair override seq (H-147)'
has "$ROOT/patches/opencore-0008-opendu-usb-device-stack.patch" 'USB_OVERRIDE_MAX' 'opencore-0008 carries the H-147 override fix in the patch itself'
has "$OD/DuetUsbGadget.c" 'Only enable events and start the controller' 'usb_dwc3_run() never clears RUN_STOP after EP0 setup TRB is armed (H-149)'
has "$OD/DuetUsbHw.c" 'Keep the bus quiet after CSftRst' 'usb_dwc3_core_init() keeps the bus quiet before EP0 is armed (H-149)'
has "$ROOT/tools/duet_usb_selftest.c" 'RUN_STOP not cleared after EP0 setup TRB' 'gadget selftest asserts the H-149 connect ordering'
has "$ROOT/patches/opencore-0008-opendu-usb-device-stack.patch" 'Only enable events and start the controller' 'opencore-0008 carries the H-149 connect-order fix in the patch itself'
has "$OD/DuetUsbHw.c" 'CSftRst *and* clears RUN_STOP' 'usb_dwc3_core_init() clears RUN_STOP during CSftRst (H-151)'
has "$OD/DuetUsbGadget.c" 'KEEP_CONNECT on 1.94a+' 'usb_dwc3_run() clears KEEP_CONNECT on connect (H-151)'
has "$ROOT/tools/duet_usb_selftest.c" 'RUN_STOP 0->1 soft-connect edge' 'gadget selftest asserts the H-151 soft-connect edge'
has "$ROOT/tools/duet_usb_hw_selftest.c" 'CSftRst clears RUN_STOP left set by ABL' 'hardware selftest asserts CSftRst clears RUN_STOP (H-151)'
has "$ROOT/patches/opencore-0008-opendu-usb-device-stack.patch" 'CSftRst *and* clears RUN_STOP' 'opencore-0008 carries the H-151 connect-edge fix in the patch itself'

echo "== 4c. unified boot chain modules (uefi + xnuloader + payload) =="
has "$ROOT/boot/xnuloader/build.sh" '-DPAYLOAD_BASE=0xB9000000ULL' 'XNULoader adapter enforces haotian PAYLOAD_BASE=0xB9000000'
has "$ROOT/boot/xnuloader/build.sh" '-DPAYLOAD_MAX_SIZE=0x04000000ULL' 'XNULoader adapter enforces haotian PAYLOAD_MAX_SIZE=0x04000000'
has "$ROOT/boot/xnuloader/build.sh" 'platform_haotian' 'XNULoader adapter verifies generated platform_haotian'
has "$ROOT/boot/xnuloader/build.sh" 'annibale' 'XNULoader adapter rejects K90/annibale table'
has "$ROOT/boot/xnuloader/module.json" 'arch/arm64/boot' 'XNULoader module tracks upstream arch/arm64/boot'
has "$ROOT/boot/xnuloader/module.json" 'APSL-2.0' 'XNULoader module records APSL-2.0'
has "$ROOT/uefi/build.sh" 'OcDuetLib.build' 'UEFI adapter invokes provided xnu-uefi OcDuetLib.build (no rewrite)'
has "$ROOT/uefi/build.sh" '--upstream' 'UEFI adapter supports pinned upstream + uefi/patches build'
has "$ROOT/uefi/module.json" '34f62f9b00028eab92c50f7224890354f31160e0' 'UEFI module records xnu-uefi v0.8.0 pin'
has "$ROOT/uefi/patches/0002-opendu-hand-ufs-to-the-os.patch" 'if (payload == NULL)' 'UFS handoff patch skips OpenDuet ufs_start with a payload'
has "$ROOT/uefi/module.json" '0002-opendu-hand-ufs-to-the-os.patch' 'UEFI module records the UFS handoff patch'
has "$ROOT/uefi/module.json" 'e034f7da19079c54bdbea2a6c5887e229cd00d1fa463268c8b03e6172ababbf2' 'UEFI module records device-verified OpenDuet_rpmh.fd hash'
has "$ROOT/scripts/test-boot-interface.py" 'ExitBootServices' 'interface tests assert the ExitBootServices contract'
has "$ROOT/scripts/test-boot-interface.py" 'platform_haotian' 'interface tests assert haotian platform values'
has "$ROOT/scripts/qemu_boot_test.py" 'OC: Handing over to the shell' 'QEMU feasibility test asserts OpenLaunchd shell'
has "$ROOT/scripts/pack_boot_payload.py" 'haotian-unified.xnup' 'unified payload packer writes haotian-unified.xnup + SHA256SUMS'
has "$ROOT/scripts/make_qemu_chain_image.py" 'PAYLOAD_BASE = 0xB9000000' 'QEMU chain image assembler uses haotian payload base'
if LC_ALL=C grep -q -F 'test-boot-interface.py' "$ROOT/.github/workflows/check.yml"; then
	ok "check.yml runs the boot interface contract tests"
else
	fail "check.yml missing the boot interface contract tests"
fi
if LC_ALL=C grep -q -F 'pack_boot_payload.py --selftest' "$ROOT/.github/workflows/check.yml"; then
	ok "check.yml runs the unified payload packer selftest"
else
	fail "check.yml missing pack_boot_payload.py selftest"
fi

if [ "$MODE" = "static" ]; then
	echo "== 4d. product profile (six layers: iPhone 17 Pro Max target on real haotian hardware) =="
	if command -v python3 >/dev/null 2>&1; then
		pp_rc=0
		pp_out=$(python3 "$ROOT/scripts/product_profile.py" check --upstream-kernel "$K" 2>&1) || pp_rc=$?
		while IFS= read -r line; do
			case "$line" in
				"ok "*)   ok "${line#ok }" ;;
				"fail "*) fail "${line#fail }" ;;
				"skip "*) skip "${line#skip }" ;;
				"product profile: "*) ok "${line}" ;;
				"") ;;
				*) fail "product_profile.py: $line" ;;
			esac
		done <<< "$pp_out"
		if [ "$pp_rc" -ne 0 ] && [ "$fails" -eq 0 ]; then
			fail "product_profile.py check exited $pp_rc"
		fi
		if python3 "$ROOT/scripts/product_profile.py" selftest >/dev/null 2>&1; then
			ok "product_profile.py selftest passes"
		else
			fail "product_profile.py selftest failed"
		fi
	else
		fail "python3 not found for the product profile checks"
	fi
	has "$ROOT/tools/hakios_product_profile.h" 'HAKIOS_PRODUCT_UI_WIDTH' 'generated product profile header carries the UI screen size'
	has "$ROOT/tools/hakios_product_profile.h" 'HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR' 'generated product profile header carries the audio-tunings directory names'
	has "$ROOT/tools/mkxpc.c" 'hakios_product_profile.h' 'mkxpc.c reads the generated product profile header'
	has "$ROOT/tools/inject_calls.m" 'hakios_product_profile.h' 'inject_calls.m reads the generated product profile header'
	has "$ROOT/patches/kernel-0149-product-identity-bootargs.patch" 'product_model_number' 'kernel-0149 lets a payload name the loader product strings'
	has "$ROOT/patches/kernel-0150-bootstrap-page-tables-40-for-window.patch" 'ARM_PGBYTES * 40' 'kernel-0150 raises the bootstrap page tables to 40 pages (18 GiB window)'
	has "$ROOT/patches/kernel-0151-loader-memsize-window-cap.patch" 'MAX_MEM_SIZE_LIMIT' 'kernel-0151 adds the loader memsize window cap'
	has "$ROOT/scripts/pack-darwin26-boot.sh" 'loader-args' 'pack script emits the product profile loader args'
	has "$ROOT/scripts/pack-darwin26-boot.sh" '--mem-window' 'pack script has the --mem-window switch'
	has "$ROOT/scripts/pack_boot_payload.py" '--mem-window' 'pack_boot_payload.py has the --mem-window switch'
	has "$ROOT/patches/kernel-0152-gpu-address-reclaim-retry-and-no-range.patch" 'gpu_reclaim' 'kernel-0152 adds GPU address reclaim retry + NO_RANGE diagnostic'
	has "$ROOT/patches/kernel-0153-gpu-ib256-dynamic-submit.patch" 'gpu_ib256' 'kernel-0153 adds the gpu_ib256 switch (128 -> 256 IBs, dynamic arrays)'
	has "$ROOT/patches/annibale/0003-air-cache-key-chip-abi-features.patch" 'annibale-air-v3-chip-abi-features' 'annibale/0003 hardens the AIR cache key (chip id, bundle UUID, feature bits)'
	has "$ROOT/scripts/build-annibale-metal.sh" 'annibale-air-v3-chip-abi-features' 'build-annibale-metal.sh verifies the 0003 AIR cache key patch applied'
	has "$ROOT/patches/kernel-0154-reclaim-units-and-scmi-cap-serialization.patch" 'absolutetime_to_nanoseconds(mach_absolute_time() - waitBegan' 'kernel-0154 converts reclaim wait ticks'
	has "$ROOT/patches/kernel-0155-opt-in-scene-thermal-dcvs-and-idle.patch" 'ht_classify' 'kernel-0155 provides scene selection'
	has "$ROOT/patches/kernel-0172-opt-in-wide-qseed-pair.patch" 'dpu_wide_layout' 'kernel-0172 shares the native display buffers'
	has "$ROOT/patches/kernel-0173-resident-window-guards.patch" 'requested & ~(BASE_ALIGN - 1)' 'kernel-0173 guards resident window alignment and duplicates'
	has "$ROOT/patches/kernel-0174-sm8750-120hz-te-scan-and-dcs-switch.patch" 'hakios_dpu_sm8750_scan' 'kernel-0174 wires SM8750 INTF1 TE scan and opt-in dpu_hz switch'
	has "$ROOT/patches/annibale/0004-air-identity-and-quiet-heartbeat.patch" 'metal_quiet=1' 'annibale/0004 heartbeat control'
	has "$ROOT/scripts/build-annibale-metal.sh" '0004-*)' 'Annibale 0004 routed to pinned source'
	has "$ROOT/.github/workflows/check.yml" 'test-port-boundaries.py' 'check runs packer and capture tests'
	for workflow in kernel-macos annibale-metal-macos; do
		has "$ROOT/.github/workflows/$workflow.yml" 'scripts/power-kit.py' "$workflow watches kit changes"
	done
	if LC_ALL=C grep -q -F 'test-gpu-phase4.py' "$ROOT/.github/workflows/check.yml"; then
		ok "check.yml runs the GPU Phase 4 host tests"
	else
		fail "check.yml missing the GPU Phase 4 host tests"
	fi
	if LC_ALL=C grep -q -F 'product_profile.py' "$ROOT/.github/workflows/check.yml"; then
		ok "check.yml runs the product profile check"
	else
		fail "check.yml missing the product profile check"
	fi
	if LC_ALL=C grep -q -F 'test-memory-window.py' "$ROOT/.github/workflows/check.yml"; then
		ok "check.yml runs the memory window host tests"
	else
		fail "check.yml missing the memory window host tests"
	fi

	need_file "$ROOT/scripts/test-board-models.sh"
	for compiler in gcc clang; do
		has "$ROOT/.github/workflows/check.yml" "CC=$compiler bash scripts/test-board-models.sh" "board models with $compiler"
	done
	python3 "$ROOT/scripts/test-session.py" --static || fail "session and injection contracts"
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
         darwin26-arm64e/libhakios-cellular.dylib darwin26-arm64e/libhakios-bb26.dylib darwin26-arm64e/libhakios-sms.dylib \
         darwin26-arm64e/libhakios-calls.dylib darwin26-arm64e/libhakios-audiomxd.dylib darwin26-arm64e/libhakios-chrono.dylib \
         darwin26-arm64e/libhakios-vt.dylib \
         darwin26-arm64e/libhakios-gnss.dylib darwin26-arm64e/libhakios-locationd.dylib \
         darwin26-arm64e/xtra_fetch darwin26-arm64e/nfc_bridge \
         darwin26-arm64e/hakios_nfcd darwin26-arm64e/nfc_corenfc_test \
         darwin26-arm64e/libhakios-console.dylib darwin26-arm64e/libhakios-mad.dylib \
         darwin26-arm64e/libhakios-sb.dylib darwin26-arm64e/liblocationd-silo.dylib \
         darwin26-arm64e/mkxpc darwin26-arm64e/rwtouch darwin26-arm64e/init \
         darwin26-arm64e/child darwin26-arm64e/var_store darwin26-arm64e/haptic_check \
         darwin26-arm64e/cache_dump darwin26-arm64e/SHA256SUMS; do
	need_file "$DIR/$a"
done
[ -f "$DIR/pac_check" ] && ok "pac_check present" || fail "pac_check missing"
[ -f "$DIR/gpu_check" ] && ok "gpu_check present" || fail "gpu_check missing"
[ -f "$DIR/gpu_render" ] && ok "gpu_render present" || fail "gpu_render missing"
[ -f "$DIR/haptic_check" ] && ok "haptic_check present" || fail "haptic_check missing"

python3 - "$DIR" <<'PY' || fails=$((fails + 1))
import os, pathlib, sys
d = pathlib.Path(sys.argv[1]); ci = os.environ.get('GITHUB_ACTIONS') == 'true'
def err(msg):
    print(msg); ci and print('::error title=build-gate::' + msg.strip())
want = {'mach.development.bcm2837': 'macho', 'loader.efi': 'pe', 'OpenDuet.bin': 'armd',
        'launchd': 'macho', 'root.img': 'any', 'pac_check': 'macho', 'gpu_check': 'macho', 'gpu_render': 'macho',
        'haptic_check': 'macho', 'darwin26-arm64e/cache_dump': 'macho'}
bad = 0
for name, kind in want.items():
    p = d / name
    if not p.is_file() or p.stat().st_size == 0:
        err(f'  FAIL artifact empty/missing: {name}'); bad += 1; continue
    size = p.stat().st_size
    head = p.read_bytes()[:4]
    if kind == 'macho' and head not in (b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf'):
        err(f'  FAIL {name}: not a 64-bit Mach-O (magic {head.hex()})'); bad += 1
    elif kind == 'pe' and head[:2] != b'MZ':
        err(f'  FAIL {name}: not a PE/COFF image (magic {head.hex()})'); bad += 1
    elif kind == 'armd' and p.read_bytes()[56:60] != b'ARMd':
        err(f'  FAIL {name}: not a flat OpenDuet image (no ARMd header at offset 56)'); bad += 1
    elif kind == 'armd' and size % 4096 != 0:
        err(f'  FAIL {name}: flat OpenDuet image size {size} is not a multiple of 4096'); bad += 1
    else:
        print(f'  ok   {name}: {kind} magic, {size} bytes')
sys.exit(1 if bad else 0)
PY

echo "== 6. linked driver symbols in built kernel =="
KERN="$DIR/mach.development.bcm2837"
for lit in 'cs40l26: LIVE Darwin haptics active' 'AHSFirmwareReadyNotifier registered' 'cs40l26: /dev/hakios-haptic opened by userland' \
           'first non-zero actuator waveform' 'cs40l26: tap write failed' \
           'cs40l26: vibration write failed' 'cs40l26: actuator waveform below threshold' \
           '=== HakiOS: GPU fault - text console revealed ===' \
           'scmi-gov: dynamic CPU governor active' \
           'GPU OOB released for IFPC inter-frame GX collapse' \
           'thermal: boot grace' \
           'diag: t=' \
           'TLB range sync timed out' \
           'BV hw_fault=' \
           'HakiosGPU' 'AnnibaleGPU' 'HakiosMetal' 'AnnibaleMetal' 'synaptics: ' 'WCN7861' \
           'cs35l43' 'dpu_sm8750' 'wide pair latched 1320x2868' 'BoardBluetooth' 'HakiosHaptics' 'modem8750: SUMMARY' 'SM8750 MPSS bring-up' \
           'rmtfs: the modem opens' 'QMI DMS: THE MODEM IS ONLINE' 'QMI UIM: SIM STATE' 'rmtfs: service %u'; do
	has "$KERN" "$lit" "kernel contains '$lit'"
done
if [ -f "$DIR/darwin26-arm64e/init" ]; then
	has "$DIR/darwin26-arm64e/init" 'AnnibaleMetal.bundle on sda35 /System/Library/Extensions' 'darwin26 init contains kernel-0080 AnnibaleMetal.bundle mount'
	has "$DIR/darwin26-arm64e/init" '/private/var/db/annibale-pipeharvest' 'darwin26 init creates annibale-pipeharvest/nircache dirs (kernel-0081)'
fi
has "$DIR/darwin26-arm64e/HakiosAudio" 'hakios: audio: the actuator plays:' "HakiosAudio plugin contains actuator I/O marker"
has "$DIR/darwin26-arm64e/HakiosAudio" 'actuator opened /dev/hakios-haptic' "HakiosAudio contains kernel-0073 actuator-open marker"
has "$DIR/darwin26-arm64e/HakiosAudio" 'actuator write failed' "HakiosAudio contains kernel-0076 actuator write-failure marker"
has "$DIR/darwin26-arm64e/libhakios26.dylib" 're-registering touch screen' "libhakios26.dylib contains kernel-0078 digitizer self-heal marker"
has "$DIR/darwin26-arm64e/cache_dump" 'cache_dump: %s %u files' 'per-cache export audit'
has "$DIR/darwin26-arm64e/libhakios-cellular.dylib" 'getInternetDataStatusBasicSync:' 'cellular status query'
has "$DIR/darwin26-arm64e/init" 'cache_seed' 'RAM cache reader'
has "$DIR/darwin26-arm64e/libhakios-gnss.dylib" 'pvtm-submit-gps' 'gpsd live callback'
has "$DIR/darwin26-arm64e/libhakios-locationd.dylib" 'hklocd: pid=' 'locationd image attribution'
has "$DIR/darwin26-arm64e/libhakios-locationd.dylib" '#hklocd,accuracy,23G90' 'locationd 23G90 accuracy bundle probe (kernel-0224)'
has "$DIR/darwin26-arm64e/mkxpc" 'gpsd_compat=1' 'mkxpc includes opt-in gpsd_compat=1 mode'
has "$DIR/darwin26-arm64e/hakios_nfcd" 'com.apple.nfcd.service.corenfc' 'hakios_nfcd serves com.apple.nfcd.service.corenfc'
has "$DIR/darwin26-arm64e/nfc_corenfc_test" 'NFCTagReaderSession' 'nfc_corenfc_test exercises CoreNFC NFCTagReaderSession'
has "$KERN" 'MCA type 50, holding fallback until stable' 'kernel includes MCA type 50 recovery debounce (kernel-0223)'
has "$KERN" 'nfc8750: ro_probe ' 'kernel includes read-only nfc_probe=1 diagnostic (kernel-0226)'
for arg in dpu_clean fb_match th_guard scmi_pace dpu_sync fb_latch fb_cadence fb_fence_wait fb_step fb_direct fb_still touch_rate gnss_live gnss_probe vm_usercopy; do
	has "$DIR/mach.development.bcm2837" "$arg" "kernel includes opt-in $arg"
done
has "$DIR/darwin26-arm64e/libhakios-cellular.dylib" 'PSCapabilityManager' "libhakios-cellular.dylib hooks Settings capabilities"
has "$DIR/darwin26-arm64e/libhakios-cellular.dylib" 'hakios-cell:' "libhakios-cellular.dylib carries its console log prefix"
has "$DIR/darwin26-arm64e/libhakios-sms.dylib" 'hakios-sms:' "libhakios-sms.dylib carries its console log prefix"
has "$DIR/darwin26-arm64e/libhakios-sms.dylib" '/dev/hakios-sms' "libhakios-sms.dylib targets /dev/hakios-sms"
has "$DIR/darwin26-arm64e/libhakios-calls.dylib" 'hakios-calls:' "libhakios-calls.dylib carries its console log prefix"
has "$DIR/darwin26-arm64e/libhakios-calls.dylib" 'com.apple.coretelephony' "libhakios-calls.dylib registers the Phone call source"
has "$KERN" 'hakios-iris' "kernel registers /dev/hakios-iris (M1)"
has "$KERN" 'AppleM2ScalerCSCDriver' "kernel registers AppleM2ScalerCSCDriver (M1)"
has "$DIR/darwin26-arm64e/libhakios-vt.dylib" 'org.hackios.avc.iris' "libhakios-vt.dylib registers org.hackios.avc.iris encoder (M1)"
has "$DIR/darwin26-arm64e/haptic_check" '/dev/hakios-haptic' "haptic_check (darwin26-arm64e) targets /dev/hakios-haptic"
has "$DIR/darwin26-arm64e/cache_dump" '/dev/hakios-out' "cache_dump (darwin26-arm64e) targets /dev/hakios-out"
has "$DIR/darwin26-arm64e/cache_dump" 'HTCACHE1' "cache_dump contains the HTCACHE1 archive magic"
has "$DIR/darwin26-arm64e/cache_dump" 'annibale-ir3cache' "cache_dump lists the Annibale cache directories"
has "$DIR/haptic_check" '/dev/hakios-haptic' "haptic_check (top-level artifact) targets /dev/hakios-haptic"
has "$DIR/darwin26-arm64e/HakiosAudio.plist" 'HakiosAudio' "HakiosAudio.plist names its factory"
has "$DIR/loader.efi" 'product/audio: acoustic-id' "loader contains product/audio acoustic-id print"

echo "== 7. manifest matches artifacts on disk =="
python3 - "$DIR" "$ROOT" <<'PY' || fails=$((fails + 1))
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
d26 = d / 'darwin26-arm64e'
if (d26 / 'SHA256SUMS').is_file():
    for line in (d26 / 'SHA256SUMS').read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if not line:
            continue
        h, _, name = line.partition('  ')
        p = d26 / name
        if not p.is_file() or hashlib.sha256(p.read_bytes()).hexdigest() != h:
            err(f'  FAIL darwin26-arm64e/SHA256SUMS mismatch: {name}'); bad += 1
else:
    err('  FAIL missing darwin26-arm64e/SHA256SUMS'); bad += 1
d26map = b.get('darwin26_arm64e_sha256') or {}
if not d26map:
    err('  FAIL manifest has no build.darwin26_arm64e_sha256'); bad += 1
for name, rec in d26map.items():
    p = d26 / name
    if not p.is_file():
        err(f'  FAIL manifest darwin26 entry missing on disk: {name}'); bad += 1; continue
    data = p.read_bytes()
    if hashlib.sha256(data).hexdigest() != rec.get('sha256') or len(data) != rec.get('bytes'):
        err(f'  FAIL darwin26-arm64e/{name}: sha256/bytes differ from manifest'); bad += 1
print('  ok   manifest and SHA256SUMS agree with artifacts' if bad == 0 else f'  FAIL {bad} artifact mismatches')
sys.exit(1 if bad else 0)
PY

echo "== 8. source state matches manifest built from =="
if python3 "$ROOT/scripts/build_manifest.py" --repo "$ROOT" --check "$DIR/build-manifest.json" 2>/dev/null; then
	ok "source state unchanged since build"
else
	echo "  note: manifest source state differs from current checkout (expected when checking an older artifact; not a failure in --built)"
fi

echo "== build gates (built): $([ "$fails" -eq 0 ] && echo PASS || echo "$fails FAILED") =="
[ "$fails" -eq 0 ]
