#!/usr/bin/env python3
"""Host contract tests for Milestone M1 (SM8750 Iris VPU35, MiniM2Scaler, VideoToolbox)."""

from __future__ import annotations

import math
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

REPO = pathlib.Path(__file__).resolve().parent.parent
PATCH_0184 = REPO / "patches/kernel-0184-sm8750-iris-vpu35-driver.patch"
PATCH_0185 = REPO / "patches/kernel-0185-minim2scaler-iosurface-csc.patch"
PATCH_0186 = REPO / "patches/kernel-0186-wifi-tx-throughput-and-m2-airdrop.patch"
PATCH_0187 = REPO / "patches/kernel-0187-m2-airdrop-bt-state-and-awdl.patch"
PATCH_0188 = REPO / "patches/kernel-0188-m2-bt-h4posix-and-awdl-weak.patch"
PATCH_0189 = REPO / "patches/kernel-0189-m2-bt-aci-vsc-reply.patch"
PATCH_0190 = REPO / "patches/kernel-0190-m2-bt-power-ibs-and-awdl-diag.patch"
VT_DIR = REPO / "tools/vt"
PACK_SH = REPO / "scripts/pack-darwin26-boot.sh"


def fail(msg: str) -> None:
    print(f"FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def ok(msg: str) -> None:
    print(f"  ok   {msg}")


def test_patch_cleanliness() -> None:
    for p in (PATCH_0184, PATCH_0185, PATCH_0186, PATCH_0187, PATCH_0188, PATCH_0189):
        data = p.read_bytes()
        if b"\r" in data:
            fail(f"{p.name} contains CR bytes (must be pure LF)")
        text = data.decode("utf-8")
        # Ensure no unresolved external annibale_ references remain outside comments,
        # macros, or local static inline stubs inside iris_sm8750_private.h.
        for lineno, line in enumerate(text.splitlines(), 1):
            if not line.startswith("+"):
                continue
            code = line[1:]
            stripped = code.strip()
            if stripped.startswith(("/*", "*", "//")) or stripped.startswith("#define ANNIBALE_"):
                continue
            if "annibale_busy(" in code or "annibale_camera_smmu_bank_retained(" in code:
                continue
            # Strip inline /* ... */ comments before checking
            code_no_comment = re.sub(r"/\*.*?\*/", "", code)
            if re.search(r"\bannibale_[a-z0-9_]+", code_no_comment):
                fail(f"{p.name}:{lineno}: unexpected annibale_ symbol in code: {code_no_comment.strip()}")
    ok("kernel-0184, kernel-0185, kernel-0186, and kernel-0187 are pure LF with zero external annibale_* calls")


def test_iris_abi_parity() -> None:
    vt_hdr = VT_DIR / "hakios_iris.h"
    if not vt_hdr.is_file():
        fail(f"missing {vt_hdr}")
    vt_text = vt_hdr.read_text(encoding="utf-8")
    kern_hdr = REPO / "upstream/kernel/include/board/iris_sm8750.h"
    if kern_hdr.is_file():
        kern_text = kern_hdr.read_text(encoding="utf-8")
        if vt_text != kern_text:
            fail("tools/vt/hakios_iris.h diverges from upstream/kernel/include/board/iris_sm8750.h")
        ok("tools/vt/hakios_iris.h matches patched upstream/kernel/include/board/iris_sm8750.h byte-for-byte")
    else:
        ok("upstream/kernel not patched yet; skipped byte-for-byte header comparison")

    # Verify ioctl ABI struct sizes and constants with host C compiler (if available).
    cc = os.environ.get("CC") or shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
    if not cc:
        ok("no host C compiler available; skipped C ABI compile test")
        return
    with tempfile.TemporaryDirectory(prefix="m1-iris-abi-") as td:
        td_path = pathlib.Path(td)
        # Linux glibc uses <sys/ioctl.h> rather than BSD <sys/ioccom.h>; provide a minimal shim.
        shim = td_path / "sys"
        shim.mkdir()
        (shim / "ioccom.h").write_text(
            "#pragma once\n"
            "#include <sys/ioctl.h>\n"
            "#ifndef _IOC\n"
            "#error missing _IOC\n"
            "#endif\n",
            encoding="utf-8",
        )
        src = td_path / "abi_check.c"
        src.write_text(
            '#include <assert.h>\n'
            '#include <stddef.h>\n'
            '#include <stdio.h>\n'
            '#include "hakios_iris.h"\n'
            'int main(void) {\n'
            '    assert(IRIS_ABI_VERSION == 1u);\n'
            '    assert(IRIS_CODEC_H264 == 1u && IRIS_CODEC_HEVC == 2u);\n'
            '    assert(IRIS_CODEC_VP9 == 3u && IRIS_CODEC_AV1 == 4u);\n'
            '    assert(sizeof(struct iris_device_info) == 24);\n'
            '    assert(sizeof(struct iris_session_params) == 16);\n'
            '    assert(sizeof(struct iris_decode_frame) == 56);\n'
            '    assert(sizeof(struct iris_encoder_params) == 28);\n'
            '    assert(sizeof(struct iris_encode_frame) == 48);\n'
            '    assert(IRIS_IOC_OPEN_SESSION != IRIS_IOC_DECODE_FRAME);\n'
            '    assert(IRIS_IOC_OPEN_ENCODER != IRIS_IOC_ENCODE_FRAME);\n'
            '    assert(IRIS_IOC_GET_INFO != IRIS_IOC_FLUSH_SESSION);\n'
            '    puts("ABI_OK");\n'
            '    return 0;\n'
            '}\n',
            encoding="utf-8",
        )
        exe = td_path / "abi_check"
        cmd = [cc, "-Wall", "-Wextra", "-Werror", f"-I{td_path}", f"-I{VT_DIR}", str(src), "-o", str(exe)]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            fail(f"iris ABI compile check failed:\n{res.stderr}")
        run = subprocess.run([str(exe)], capture_output=True, text=True)
        if run.returncode != 0 or "ABI_OK" not in run.stdout:
            fail(f"iris ABI runtime check failed: {run.stdout} {run.stderr}")
    ok(f"iris_sm8750 ioctl ABI struct sizes verified via {pathlib.Path(cc).name}")


def test_minim2scaler_contract() -> None:
    m2_path = REPO / "upstream/kernel/drivers/iokit/MiniM2Scaler.cpp"
    text = m2_path.read_text(encoding="utf-8") if m2_path.is_file() else PATCH_0185.read_text(encoding="utf-8")
    for token in (
        "AppleM2ScalerCSCDriver",
        "m2IsBiplanarYUV",
        "MiniIOSurfaceWaitSharedEvent",
        "MiniIOSurfaceSignalSharedEvent",
        "#define IOLog(...) hakios_tl(__VA_ARGS__)",
        "ret == kIOReturnSuccess && req->callback != 0",
    ):
        if token not in text:
            fail(f"MiniM2Scaler / kernel-0185 missing required symbol: {token}")
    # Also ensure MiniIOSurface declares copyEventForTask and eventTell under public:
    patch_text = PATCH_0185.read_text(encoding="utf-8")
    for token in ("static MiniSharedEvent * copyEventForTask", "eventTell", "copyObjectForPortNameInTask"):
        if token not in patch_text:
            fail(f"kernel-0185 missing MiniIOSurface contract token: {token}")
    # Ensure no floating-point math slipped into kernel MiniM2Scaler.cpp (-mgeneral-regs-only)
    code_only = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    for line in code_only.splitlines():
        clean = line[1:] if not m2_path.is_file() and line.startswith("+") else line
        if not m2_path.is_file() and not line.startswith("+"):
            continue
        stripped = re.sub(r"//.*", "", clean).strip()
        if stripped.startswith(("*", "/*")):
            continue
        if re.search(r"\b(double|float|sqrtf?|floorf?|ceilf?)\b", stripped):
            fail(f"MiniM2Scaler contains forbidden floating-point token: {stripped}")
    ok("MiniM2Scaler integer-only CSC & MiniIOSurface shared-event contract verified")


def replaykit_scaled_size(width: float, height: float) -> tuple[int, int]:
    max_dim = 1920.0
    max_pixels = 1920.0 * 1080.0
    if max(width, height) <= max_dim and width * height <= max_pixels:
        return int(width), int(height)
    dim_scale = max_dim / max(width, height)
    pixel_scale = math.sqrt(max_pixels / (width * height))
    scale = min(1.0, dim_scale, pixel_scale)
    out_w = max(2.0, math.floor((width * scale + 0.00001) / 2.0) * 2.0)
    out_h = max(2.0, math.floor((height * scale + 0.00001) / 2.0) * 2.0)
    return int(out_w), int(out_h)


def test_replaykit_scaling() -> None:
    rk_text = (VT_DIR / "videotoolbox_replaykit.mm").read_text(encoding="utf-8")
    for token in (
        "kMaxIrisEncoderDimension = 1920.0",
        "kMaxIrisEncoderPixels = 1920.0 * 1080.0",
        "org.hackios.avc.iris",
        'strcmp(getprogname(), "replayd")',
        "RPMovieWriter",
        "isKindOfClass:[NSError class]",
        "showAlertFailedSaveToPhotosWithError:",
        "schedule_post_export_stat",
    ):
        if token not in rk_text:
            fail(f"videotoolbox_replaykit.mm missing: {token}")
    for forbidden in ("WrapCtx", "ErrorCompletionHandler", "_Block_copy"):
        if forbidden in rk_text:
            fail(f"videotoolbox_replaykit.mm must not wrap private completion blocks ({forbidden})")
    # Haotian native portrait resolution 1320x2868 -> 882x1920 (even, fits 1920x1080 budget)
    w, h = replaykit_scaled_size(1320, 2868)
    if (w, h) != (882, 1920):
        fail(f"expected 1320x2868 -> 882x1920, got {w}x{h}")
    if w % 2 != 0 or h % 2 != 0 or max(w, h) > 1920 or w * h > 1920 * 1080:
        fail(f"scaled dimensions violate Iris encoder limits: {w}x{h}")
    if replaykit_scaled_size(1920, 1080) != (1920, 1080):
        fail("1920x1080 should pass through unchanged")
    if replaykit_scaled_size(1080, 1920) != (1080, 1920):
        fail("1080x1920 should pass through unchanged")
    ok("ReplayKit SDR scaler math verified (1320x2868 -> 882x1920, 1920x1080 unchanged)")


def test_vt_and_pack_contracts() -> None:
    for path in sorted(VT_DIR.iterdir()):
        if not path.is_file():
            continue
        data = path.read_bytes()
        if b"\r" in data:
            fail(f"{path.name} contains CR bytes")
        text = data.decode("utf-8")
        if "/dev/annibale-iris" in text:
            fail(f"{path.name} still references /dev/annibale-iris")
    iris_c = (VT_DIR / "videotoolbox_iris.c").read_text(encoding="utf-8")
    if '"/dev/hakios-iris"' not in iris_c:
        fail("videotoolbox_iris.c missing /dev/hakios-iris")
    for proc in ("videocodecd", "mediaserverd", "mediaplaybackd", "replayd", "airplayd"):
        if f'"{proc}"' not in iris_c:
            fail(f"videotoolbox_iris.c missing constructor scope for {proc}")

    avc_mm = (VT_DIR / "videotoolbox_avc.mm").read_text(encoding="utf-8")
    for token in (
        '"/dev/hakios-iris"',
        "org.hackios.avc.iris",
        "kVTProfileLevel_H264_High_AutoLevel",
        "ANNIBALE_AVC_PROFILE_IDC 100",
        "wirelessdisplay_encoder_codec_type",
        "avc1",
        "AVConferenceBasedScreenMirroring",
        "en0_ipv4_addr",
        "en0 ipv4 up",
        "kVTCompressionPropertyKey_DataRateLimits",
        "is_airplay",
    ):
        if token not in avc_mm:
            fail(f"videotoolbox_avc.mm missing: {token}")

    for p_rel in ("tools/ath12k-station.patch", "tools/ath12k-station-test.patch"):
        p_path = REPO / p_rel
        p_bytes = p_path.read_bytes()
        if b"\r" in p_bytes:
            fail(f"{p_rel} contains CR bytes (must be pure LF)")
    sta_patch = (REPO / "tools/ath12k-station.patch").read_text(encoding="utf-8")
    for token in (
        "FIF_ALLMULTI",
        "configure_filter",
        "rsn_group_cipher_of",
        "WLAN_CIPHER_SUITE_TKIP",
        "en0 mDNS tx",
        "en0 mDNS rx",
    ):
        if token not in sta_patch:
            fail(f"tools/ath12k-station.patch missing multicast/mDNS token: {token}")

    pack_text = PACK_SH.read_text(encoding="utf-8")
    if "wirelessdisplay_max_count" in pack_text:
        fail("pack-darwin26-boot.sh still hardcodes wirelessdisplay_max_count")
    if "com.apple.coremedia.plist" in pack_text:
        fail("pack-darwin26-boot.sh still references removed com.apple.coremedia.plist")
    if "/hakios/lib/libhakios-vt.dylib videocodecd mediaserverd mediaplaybackd replayd airplayd assetsd" not in pack_text:
        fail("pack-darwin26-boot.sh missing libhakios-vt.dylib inject.conf line")
    if pack_text.count("/hakios/lib/libhakios-audiomxd.dylib audiomxd") != 1:
        fail("pack-darwin26-boot.sh must inject libhakios-audiomxd.dylib ONLY in the non-VT fallback else branch")
    if "/private/var/mobile/Library/ReplayKit" not in pack_text:
        fail("pack-darwin26-boot.sh missing /private/var/mobile/Library/ReplayKit in var.skel")
    for req_dir in (
        "/private/var/db/TCC",
        "/private/var/mobile/Library/TCC",
        "/private/var/mobile/Media/PhotoData/OutgoingTemp",
        "/private/var/mobile/Library/Caches/com.apple.ReplayKit",
    ):
        if req_dir not in pack_text:
            fail(f"pack-darwin26-boot.sh missing {req_dir} in var.skel")
    rk_mm = (VT_DIR / "videotoolbox_replaykit.mm").read_text(encoding="utf-8")
    for token in (
        "setupFigCaptureForIOSWithCaptureType:windowSize:contextIDs:systemCapture:",
        "PHPhotoLibrary",
        "performChanges:completionHandler:",
        "creationRequestForAssetFromVideoAtFileURL:",
        "PHAssetCreationRequest",
        "addResourceWithType:fileURL:options:",
        "AVURLAsset",
        "UIVideoAtPathIsCompatibleWithSavedPhotosAlbum",
    ):
        if token not in rk_mm:
            fail(f"videotoolbox_replaykit.mm missing: {token}")
    p184_text = PATCH_0184.read_text(encoding="utf-8")
    for token in (
        "if (kbps == 0) {",
        "return true;",
        '{ "ACV", 0xc, 0, 0 }',
        "if (mxc_vlvl < ANNIBALE_RPMPD_LEVEL_NOM) mxc_vlvl = ANNIBALE_RPMPD_LEVEL_NOM;",
        "if (mmcx_vlvl < ANNIBALE_RPMPD_LEVEL_NOM) mmcx_vlvl = ANNIBALE_RPMPD_LEVEL_NOM;",
    ):
        if token not in p184_text:
            fail(f"kernel-0184 missing RPMh shared-rail floor guard: {token}")
    for forbidden in ('iris_rpmh_arc_request("mmcx.lvl", 0)', 'iris_rpmh_arc_request("mxc.lvl", 0)'):
        if forbidden in p184_text:
            fail(f"kernel-0184 must not zero shared RPMh rail: {forbidden}")
    if 'vpu35_4v.mbn' not in pack_text or '$TREE/fw-gpu/' not in pack_text:
        fail("pack-darwin26-boot.sh missing optional vpu35_4v.mbn staging into $TREE/fw-gpu/")

    wf_text = (REPO / ".github/workflows/kernel-macos.yml").read_text(encoding="utf-8")
    if "libhakios-vt.dylib" not in wf_text:
        fail("kernel-macos.yml missing libhakios-vt.dylib build")
    # Guard against accidentally adding -fobjc-arc to MRR videotoolbox_avc.mm compile command
    for line in wf_text.splitlines():
        if "videotoolbox_avc.mm" in line or "videotoolbox_avc.o" in line:
            if "-fobjc-arc" in line:
                fail("kernel-macos.yml must NOT pass -fobjc-arc to MRR videotoolbox_avc.mm")
    if "'feat/**'" not in wf_text:
        fail("kernel-macos.yml missing 'feat/**' branch trigger")
    ok("tools/vt, pack-darwin26-boot.sh, and kernel-macos.yml contracts verified")


def test_mkxpc_feature_flags() -> None:
    mkxpc_src = REPO / "tools/mkxpc.c"
    mkxpc_text = mkxpc_src.read_text(encoding="utf-8")
    for token in (
        "load_feature_flags_dir",
        "#IfFeatureFlagEnabled",
        "#IfFeatureFlagDisabled",
        "com.apple.assetsd.plist",
    ):
        if token not in mkxpc_text:
            fail(f"tools/mkxpc.c missing FeatureFlags/assetsd token: {token}")

    cc = shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
    if not cc or os.name == "nt":
        ok("tools/mkxpc.c static FeatureFlags contract verified (no POSIX host cc)")
        return

    with tempfile.TemporaryDirectory(prefix="mkxpc-ff-test-") as td:
        root = pathlib.Path(td)
        exe = root / "mkxpc_host"
        subprocess.run(
            [cc, "-DHOST_TEST", "-Wall", "-Wextra", "-O2", "-I", str(REPO / "tools"), str(mkxpc_src), "-o", str(exe)],
            check=True,
        )
        ff_dir = root / "FeatureFlags"
        ff_dir.mkdir()
        # Test BOTH XML1 (how iOS 26 ships many FeatureFlags plists) and bplist00
        (ff_dir / "AirPlay.plist").write_bytes(
            plistlib.dumps(
                {
                    "airplayd": {"DevelopmentPhase": "FeatureComplete"},
                    "ugl": {"DevelopmentPhase": "FeatureComplete"},
                },
                fmt=plistlib.FMT_XML,
            )
        )
        (ff_dir / "CameraCapture.plist").write_bytes(
            plistlib.dumps(
                {"cameracaptured": {"DevelopmentPhase": "FeatureComplete"}},
                fmt=plistlib.FMT_BINARY,
            )
        )
        (ff_dir / "TextComposer.plist").write_bytes(
            plistlib.dumps(
                {"TextComposerDaemon": {"Enabled": True}},
                fmt=plistlib.FMT_XML,
            )
        )

        jobs_dir = root / "jobs"
        jobs_dir.mkdir()
        job_specs = {
            "com.apple.airplayd.plist": {
                "Label": "com.apple.airplayd",
                "Program": "/usr/libexec/airplayd",
                "MachServices": {
                    "com.apple.coremedia.endpointmanager.xpc": {
                        "#IfFeatureFlagEnabled": "AirPlay/airplayd",
                        "#Then": True,
                    },
                    "com.apple.airplay.receiver.mediaremote.services": {
                        "#IfFeatureFlagEnabled": "AirPlay/airplayd",
                        "#Then": {"#IfFeatureFlagEnabled": "AirPlay/ugl", "#Then": True},
                    },
                },
            },
            "com.apple.audiomxd.plist": {
                "Label": "com.apple.audiomxd",
                "Program": "/usr/sbin/audiomxd",
                "MachServices": {
                    "com.apple.audio.audiomxd": True,
                    "com.apple.coremedia.endpointmanager.xpc": {
                        "#IfFeatureFlagDisabled": "AirPlay/airplayd",
                        "#Then": True,
                    },
                },
            },
            "com.apple.cameracaptured.plist": {
                "Label": "com.apple.cameracaptured",
                "Program": "/usr/libexec/cameracaptured",
                "MachServices": {
                    "#IfFeatureFlagEnabled": "CameraCapture/cameracaptured",
                    "#Then": {"com.apple.coremedia.capturesource": True},
                },
            },
            "com.example.genexp.plist": {
                "Label": "com.example.genexp",
                "Program": "/usr/libexec/genexp",
                "MachServices": {
                    "com.example.genexp.session": True,
                    "com.example.textcomp": {
                        "#IfFeatureFlagDisabled": "TextComposer/TextComposerDaemon",
                        "#Then": True,
                        "#Else": False,
                    },
                },
            },
            "com.example.disabled.plist": {
                "Label": "com.example.disabled",
                "Program": "/usr/libexec/disabled_job",
                "Disabled": {"#IfFeatureFlagDisabled": "Missing/Flag", "#Then": True},
                "MachServices": {"com.example.disabled": True},
            },
            "com.example.darwinos.plist": {
                "Label": "com.example.darwinos",
                "Program": "/usr/libexec/darwinos_job",
                "_LimitLoadToVariant": "IsDarwinOS",
                "MachServices": {"com.example.darwinos": True},
            },
            "com.apple.assetsd.plist": {
                "Label": "com.apple.assetsd",
                "Program": "/System/Library/Frameworks/AssetsLibrary.framework/Support/assetsd",
                "RunAtLoad": True,
                "LaunchEvents": {"com.apple.bg.system.task": {"fastpass": {"Priority": "Utility"}}},
                "MachServices": {"com.apple.assetsd.changehub": True},
            },
            "com.apple.wifip2pd.plist": {
                "Label": "com.apple.wifip2pd",
                "Program": "/usr/libexec/wifip2pd",
                "MachServices": {"com.apple.wifip2pd": True},
            },
            "com.apple.bluetoothd.plist": {
                "Label": "com.apple.bluetoothd",
                "Program": "/usr/sbin/bluetoothd",
                "MachServices": {"com.apple.bluetooth.xpc": True},
            },
            "com.apple.BTServer.le.plist": {
                "Label": "com.apple.BTServer.le",
                "Program": "/usr/sbin/BTServer.le",
                "MachServices": {"com.apple.BTServer.le": True},
            },
            "com.apple.BTServer.avrcp.plist": {
                "Label": "com.apple.BTServer.avrcp",
                "Program": "/usr/sbin/BTAvrcp",
                "MachServices": {"com.apple.BTServer.avrcp": True},
            },
            "com.apple.gpsd.plist": {
                "Label": "com.apple.gpsd",
                "Program": "/usr/libexec/gpsd",
                "MachServices": {"com.apple.gpsd": True},
            },
            "com.apple.locationd.plist": {
                "Label": "com.apple.locationd",
                "Program": "/usr/libexec/locationd",
                "MachServices": {"com.apple.locationd.registration": True},
            },
        }
        job_paths = []
        for name, spec in job_specs.items():
            p = jobs_dir / name
            p.write_bytes(plistlib.dumps(spec, fmt=plistlib.FMT_BINARY))
            job_paths.append(str(p))

        proc = subprocess.run(
            [str(exe), "--feature-flags", str(ff_dir), *job_paths],
            check=True,
            capture_output=True,
        )
        parsed = plistlib.loads(proc.stdout)
        ld = parsed["LaunchDaemons"]

        ap = ld["/System/Library/LaunchDaemons/com.apple.airplayd.plist"]
        if ap["MachServices"] != {
            "com.apple.coremedia.endpointmanager.xpc": True,
            "com.apple.airplay.receiver.mediaremote.services": True,
        }:
            fail(f"airplayd MachServices mismatch: {ap['MachServices']!r}")

        am = ld["/System/Library/LaunchDaemons/com.apple.audiomxd.plist"]
        if am["MachServices"] != {"com.apple.audio.audiomxd": True}:
            fail(f"audiomxd MachServices conflict (must NOT claim endpointmanager): {am['MachServices']!r}")

        cc_job = ld["/System/Library/LaunchDaemons/com.apple.cameracaptured.plist"]
        if cc_job["MachServices"] != {"com.apple.coremedia.capturesource": True}:
            fail(f"cameracaptured MachServices mismatch: {cc_job['MachServices']!r}")

        ge = ld["/System/Library/LaunchDaemons/com.example.genexp.plist"]
        if ge["MachServices"] != {"com.example.genexp.session": True}:
            fail(f"genexp MachServices false-pruning mismatch: {ge['MachServices']!r}")

        if "/System/Library/LaunchDaemons/com.example.disabled.plist" in ld:
            fail("Disabled job was not skipped by mkxpc")
        if "/System/Library/LaunchDaemons/com.example.darwinos.plist" in ld:
            fail("IsDarwinOS variant job was not skipped by mkxpc")

        ad = ld["/System/Library/LaunchDaemons/com.apple.assetsd.plist"]
        if "LaunchEvents" not in ad or "RunAtLoad" in ad:
            fail(f"assetsd LaunchEvents/RunAtLoad mismatch: {ad!r}")
        if "/System/Library/LaunchDaemons/com.apple.wifip2pd.plist" not in ld:
            fail("com.apple.wifip2pd.plist must be admitted as core job")
        if "/System/Library/LaunchDaemons/com.apple.bluetoothd.plist" in ld:
            fail("com.apple.bluetoothd.plist must stay denied without --bt")
        if "/System/Library/LaunchDaemons/com.apple.BTServer.le.plist" in ld:
            fail("com.apple.BTServer.le.plist must stay denied without --bt")
        if "/System/Library/LaunchDaemons/com.apple.BTServer.avrcp.plist" in ld:
            fail("com.apple.BTServer.avrcp.plist must stay denied without --bt")
        if "/System/Library/LaunchDaemons/com.apple.gpsd.plist" not in ld:
            fail("com.apple.gpsd.plist must stay admitted by default")
        if "/System/Library/LaunchDaemons/com.apple.locationd.plist" not in ld:
            fail("com.apple.locationd.plist must stay admitted by default")

        proc_gc = subprocess.run(
            [str(exe), "--gpsd-compat", "--feature-flags", str(ff_dir), *job_paths],
            check=True,
            capture_output=True,
        )
        ld_gc = plistlib.loads(proc_gc.stdout)["LaunchDaemons"]
        if "/System/Library/LaunchDaemons/com.apple.gpsd.plist" in ld_gc:
            fail("com.apple.gpsd.plist must be omitted under --gpsd-compat")
        if "/System/Library/LaunchDaemons/com.apple.locationd.plist" not in ld_gc:
            fail("com.apple.locationd.plist must stay admitted under --gpsd-compat")

        proc_dn = subprocess.run(
            [str(exe), "--display-nognss", "--feature-flags", str(ff_dir), *job_paths],
            check=True,
            capture_output=True,
        )
        ld_dn = plistlib.loads(proc_dn.stdout)["LaunchDaemons"]
        if "/System/Library/LaunchDaemons/com.apple.gpsd.plist" in ld_dn or \
           "/System/Library/LaunchDaemons/com.apple.locationd.plist" in ld_dn:
            fail("gpsd and locationd must both be omitted under --display-nognss")

        proc_bt = subprocess.run(
            [str(exe), "--bt", "--gpsd-compat", "--feature-flags", str(ff_dir), *job_paths],
            check=True,
            capture_output=True,
        )
        ld_bt = plistlib.loads(proc_bt.stdout)["LaunchDaemons"]
        for bt_job in ("com.apple.bluetoothd.plist", "com.apple.BTServer.le.plist", "com.apple.BTServer.avrcp.plist", "com.apple.wifip2pd.plist", "com.apple.locationd.plist"):
            if f"/System/Library/LaunchDaemons/{bt_job}" not in ld_bt:
                fail(f"{bt_job} must be admitted under --bt --gpsd-compat")
        if "/System/Library/LaunchDaemons/com.apple.gpsd.plist" in ld_bt:
            fail("com.apple.gpsd.plist must stay omitted under --bt --gpsd-compat")
        bt_env = ld_bt["/System/Library/LaunchDaemons/com.apple.bluetoothd.plist"].get("EnvironmentVariables", {})
        if bt_env.get("BT_HCI_TRANSPORT") != "H4:POSIX" or bt_env.get("BT_CHIP") != "ACI BT" or "OS_ACTIVITY_DT_MODE" in bt_env:
            fail(f"com.apple.bluetoothd.plist unexpected BT env under --bt: {bt_env!r}")

    avc_text = (VT_DIR / "videotoolbox_avc.mm").read_text(encoding="utf-8")
    for key in ("wirelessdisplay_writeback_pixel_format", "wirelessdisplay_encoder_input_pixel_format"):
        if key not in avc_text:
            fail(f"tools/vt/videotoolbox_avc.mm missing {key} default")
    pack_text = PACK_SH.read_text(encoding="utf-8")
    if "<string>com.apple.wifip2pd</string>" in pack_text or "<key>com.apple.wifip2pd</key>" in pack_text:
        fail("scripts/pack-darwin26-boot.sh must not sink com.apple.wifip2pd")
    if "--bt-fw-dir" not in pack_text:
        fail("scripts/pack-darwin26-boot.sh missing --bt-fw-dir option")

    ok("mkxpc -DHOST_TEST FeatureFlags + wifip2pd/BT gating + AirPlay 420v defaults passed")


def test_m2_airdrop_contracts() -> None:
    p187 = PATCH_0187.read_text(encoding="utf-8")
    for token in (
        "hakios_bt_set_state(",
        "mac-address-bluetooth0",
        "BluetoothTransport",
        "IO80211P2PInterface",
        "HakiosAwdlClient",
        "com.apple.wifi_awdl.event_monitor",
        "IFEF_AWDL_MASK",
        "hakios_apple80211_ioctl_if",
        "wifi_awdl_listen",
        "haotian_awdl_requested",
        "haotian_awdl_take_diag_freq",
        "hakios_awdl_services.h",
    ):
        if token not in p187:
            fail(f"kernel-0187 missing required M2-A/M2-B token: {token}")

    for rel in ("tools/nw_awdl_haotian.c", "tools/mk-ath12k-haotian.sh", "tools/mkxpc.c"):
        raw = (REPO / rel).read_bytes()
        if b"\r" in raw:
            fail(f"{rel} contains CR bytes (must be pure LF)")

    awdl_c = (REPO / "tools/nw_awdl_haotian.c").read_text(encoding="utf-8")
    for token in (
        "nw_awdl_run",
        "nw_awdl_receive",
        "nw_awdl_quiesce",
        "nw_awdl_reset",
        "lx_ath12k_awdl_filter",
        "next_social_freq",
        "5220u",
        "85000u",
        "idle_since_us",
        "5000000u",
        "NW_AWDL_IPV6_FRAG_CHUNK",
        "NW_AWDL_MAX_FRAG_ETH",
        "send_eth_packet",
        "IPPROTO_FRAGMENT",
    ):
        if token not in awdl_c:
            fail(f"tools/nw_awdl_haotian.c missing: {token}")

    mk_sh = (REPO / "tools/mk-ath12k-haotian.sh").read_text(encoding="utf-8")
    for token in (
        "1846d2db2bc0adba9ce5a3de7283a958544ef94c",
        "b26a394aa2b3f209b13911eb93d5e63148d413d7485cdf57605749b5b22e0c73",
        "rxdma_rx_filter",
        "ATH12K_HW_QCC2072_HW10",
        "lx_ath12k_awdl_filter",
        "lx_ath12k_awdl_monitor_prepare",
        "WMI_OFFCHAN_DATA_TX_SEND_CMDID",
        "WMI_VDEV_PARAM_FRAGMENTATION_THRESHOLD",
        "ath12k_wifi7_dp_rx_mon_dest_drain",
        "nw_awdl_haotian.c",
        "haotian_awdl_requested",
    ):
        if token not in mk_sh:
            fail(f"tools/mk-ath12k-haotian.sh missing M2-B token: {token}")

    mkxpc_c = (REPO / "tools/mkxpc.c").read_text(encoding="utf-8")
    for token in (
        '"com.apple.wifip2pd.plist"',
        '"com.apple.bluetoothd.plist"',
        '"com.apple.BlueTool.plist"',
        "BT_HCI_TRANSPORT",
        "H4:POSIX",
        "BT_CHIP",
        "ACI BT",
        '"Photos"',
        '"SharingUIService"',
    ):
        if token not in mkxpc_c:
            fail(f"tools/mkxpc.c missing M2 token: {token}")

    p188 = PATCH_0188.read_text(encoding="utf-8")
    for token in (
        '"BSD Name", "uart.bluetooth"',
        "encoding = 1",
        '"uart.bluetooth", "cu.bluetooth"',
        "0x5412u",
        '"manufacturer", 15',
        "SharingUIService",
        "hakios_awdl_requested",
        "read_random",
    ):
        if token not in p188:
            fail(f"kernel-0188 missing required M2-A/CI token: {token}")

    p189 = PATCH_0189.read_text(encoding="utf-8")
    for token in ("BT_Q_ACI_VSC", "vlen < 9u", "first = n >= 5 ? (int)sub : 0"):
        if token not in p189:
            fail(f"kernel-0189 missing required ACI VSC token: {token}")

    p190 = PATCH_0190.read_text(encoding="utf-8")
    if b"\r" in PATCH_0190.read_bytes():
        fail("kernel-0190 contains CR bytes (must be pure LF)")
    for token in (
        "ibs_stash_push",
        "attempting TX anyway",
        "active_channel",
        "session_reset_pending",
        "0x800c5414u",
        "chip refused cmd",
        "awdl_said",
        "awdl0 services remove=",
        "nw_wifi_where",
    ):
        if token not in p190:
            fail(f"kernel-0190 missing required BT/AWDL fix token: {token}")

    pack_text = PACK_SH.read_text(encoding="utf-8")
    for token in ("SharingUIService", "Photos SharingUIService SharingViewService AirDrop @apps", "/private/var/Keychains", "/private/var/mobile/Library/Bluetooth"):
        if token not in pack_text:
            fail(f"scripts/pack-darwin26-boot.sh missing M2 Share/BT/Keychain token: {token}")

    ok("M2-A Bluetooth H4:POSIX + Share hang fix + M2-B AWDL contracts verified")


def main() -> int:
    print("== M1/M2 SM8750 Iris VPU35 / MiniM2Scaler / VideoToolbox / AirDrop host tests ==")
    test_patch_cleanliness()
    test_iris_abi_parity()
    test_minim2scaler_contract()
    test_replaykit_scaling()
    test_vt_and_pack_contracts()
    test_mkxpc_feature_flags()
    test_m2_airdrop_contracts()
    print("== M1/M2 host tests: PASS ==")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
