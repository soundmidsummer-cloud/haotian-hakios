#!/usr/bin/env python3
"""Fetch same-commit Actions archives and build private A/B images. No device I/O."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import zipfile

from pack_boot_payload import haotian_usb_recipe, xnup_pack, xnup_parse

ROOT = Path(__file__).resolve().parents[1]
REPO = "soundmidsummer-cloud/haotian-hakios"
BRANCH = "port/iphone17promax"
WORKFLOWS = {"check": "check.yml", "kernel": "kernel-macos.yml",
             "metal": "annibale-metal-macos.yml"}
POLICIES = ("scmi_scene", "th_ladder", "adreno8_early", "net_idle", "wifi_quiet", "metal_quiet")
SWITCHES = (*POLICIES, "vm_usercopy", "gnss_live", "gnss_probe", "fb_step", "maps_quiet", "dpu_wide", "dpu_clean", "fb_match", "scmi_pace", "th_guard")
FULL_TRIAL = ("scmi_scene", "th_ladder", "scmi_pace", "th_guard", "dpu_clean", "adreno8_early")
FULL_BASE = " th_trip=750 th_clear=650 mic_sm8750=1 mic_swr=1 mic_adc=3"
DIAG = "diag=1 diag_sec=1800 diag_period_ms=1000 cputop=10"


def require(ok, reason):
    if not ok:
        raise SystemExit("STOP: " + reason)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/actions/{path}"]))


def resolve(head):
    evidence = {"repo": REPO, "branch": BRANCH, "head": head, "runs": {}, "archives": {}}
    for kind, workflow in WORKFLOWS.items():
        runs = api(f"workflows/{workflow}/runs?head_sha={head}&per_page=100")["workflow_runs"]
        run = next((r for r in runs if r["head_branch"] == BRANCH and r["head_sha"] == head
                    and r["event"] in ("push", "workflow_dispatch")), None)
        require(run and run["conclusion"] == "success", f"{workflow} not green on {head}")
        evidence["runs"][kind] = run["id"]
        prefix = {"check": "haotian-uefi-loader-", "kernel": "haotian-kernel-",
                  "metal": "haotian-annibale-metal-arm64e-"}[kind]
        items = api(f"runs/{run['id']}/artifacts")["artifacts"]
        matches = [a for a in items if not a["expired"] and a["name"] == prefix + head]
        require(len(matches) == 1, f"{kind} missing, expired or ambiguous")
        item = matches[0]
        evidence["archives"][kind] = {k: item[k] for k in ("name", "id", "digest", "size_in_bytes")}
    return evidence


def extract(archive, dest, meta):
    require(archive.stat().st_size == meta["size_in_bytes"] and
            "sha256:" + sha(archive) == meta["digest"], f"wrong archive: {archive}")
    with zipfile.ZipFile(archive) as bundle:
        for entry in bundle.namelist():
            require((dest / entry).resolve().is_relative_to(dest.resolve()), "invalid archive path")
        bundle.extractall(dest)


def verify(out, evidence):
    adb = out / "check"
    meta = json.loads((adb / "loader.build.json").read_text())
    require(meta["patch"]["sha256"] == sha(ROOT / "boot/uefi-loader/haotian-multicore.patch") and
            meta["output"]["sha256"] == sha(adb / "loader.efi") and
            b"invalid or duplicate payload memsize" in (adb / "loader.efi").read_bytes() and
            b"hakios,panel" in (adb / "loader.efi").read_bytes(),
            "wrong resident loader or no memory window support")
    kernel = out / "kernel"
    manifest = json.loads((kernel / "build-manifest.json").read_text())
    build = manifest["build"]
    require(manifest["git"]["head"] == evidence["head"] and build["ok"] is True and
            str(build["ci_run_id"]) == str(evidence["runs"]["kernel"]), "kernel provenance")
    for f in [kernel / "mach.development.bcm2837", kernel / "OpenDuet.fd", kernel / "loader.efi",
              kernel / "OpenDuet.bin", *(kernel / "darwin26-arm64e").rglob("*")]:
        if not f.is_dir():
            rec = build["artifact_file_sha256"][f.relative_to(kernel).as_posix()]
            require(sha(f) == rec["sha256"], str(f))
    require(b"wide pair latched 1320x2868" in (kernel / "mach.development.bcm2837").read_bytes(),
            "missing wide QSEED path")
    blob = (kernel / "mach.development.bcm2837").read_bytes()
    require(all(tag in blob for tag in (b"dpu_clean", b"fb_match", b"th_guard", b"scmi_pace",
                                        b"modem_sm8750", b"dpu_sync", b"fb_latch", b"fb_step", b"vm_usercopy", b"gnss_live", b"gnss_probe")), "missing display, power or modem support")
    user = kernel / "darwin26-arm64e"
    require(b"cache_dump: %s %u files" in (user / "cache_dump").read_bytes() and
            b"getInternetDataStatusBasicSync:" in (user / "libhakios-cellular.dylib").read_bytes(),
            "old cache_dump or cellular helper")
    require(b"cache_seed" in (user / "init").read_bytes() and
            b"pvtm-submit-gps" in (user / "libhakios-gnss.dylib").read_bytes() and
            b"hklocd: pid=" in (user / "libhakios-locationd.dylib").read_bytes(), "missing trial userland")
    metal = out / "metal"
    sums = {name: digest for digest, name in
            (line.split() for line in (metal / "SHA256SUMS.txt").read_text().splitlines())}
    require(b"metal_quiet=1" in (metal / "AnnibaleMetal.bundle/AnnibaleMetal").read_bytes(),
            "missing Metal 0004")
    for name in ("libannibaleair.dylib", "AnnibaleMetal.bundle/AnnibaleMetal",
                 "AnnibaleMetal.bundle/Info.plist"):
        require(sha(metal / name) == sums[name], name)


def resident(out, loader, usb):
    from Library import OcAvbLib, OcBootImageLib, OcDuetLib
    cfg = plistlib.loads((ROOT / "uefi/logs/install_run/EFI/OC/config.plist").read_bytes())
    fast = cfg["Booter"]["Fastboot"]
    avb = fast["Avb"]
    entries = [("loader.efi", loader), ("usb-driver", usb)]
    duet = (out / "kernel/OpenDuet.fd").read_bytes()
    # Use haotian v4 and the B9000000 loader contract, not the snapshot's generic defaults.
    base = 0xB9000000
    image = OcDuetLib.boot_image(duet, xnup_pack(entries), b"", (0xFC800000, 1440, 3200, 1440),
                                 4, base, fast["OsVersion"], fast["Cmdline"], 4096)
    image = OcAvbLib.hash_footer(image, avb["PartitionSize"], avb["Properties"], avb["KernelCmdline"])
    blob = gzip.decompress(OcBootImageLib.parts_of(image).kernel)
    config = OcDuetLib.CONFIG.unpack_from(blob, OcDuetLib.CONFIG_AT)
    require(config[2:5] == (len(duet), base, 0x04000000) and
            xnup_parse(blob[len(duet):]) == entries, "resident image round trip")
    (out / "boot-p8-adb.img").write_bytes(image)


def require_full(command):
    tokens = command.split()
    for target in ("wifi_sm8750=4", "modem_sm8750=1", "mic_sm8750=1", "mic_swr=1", "mic_adc=3"):
        key = target.split("=")[0]
        require([t for t in tokens if t.split("=")[0] == key] == [target], "Full needs " + target)
    require(not any(t.split("=")[0] == "modem_sm8750_noipa" for t in tokens), "Full needs data")


def adb_payload(loader, kernel, disk, usb, identity, command, memory="off"):
    tokens = command.split()
    require(tokens.count("cpus=8") == 1, "unexpected CPU configuration")
    tokens[tokens.index("cpus=8")] = "cpus=7"
    command = " ".join(tokens)
    require(len(command.encode()) < 880 and "fb_console_keep=1" not in tokens,
            "resident loader command length or console")
    entries = [("loader.efi", loader), ("kernel", kernel), ("ramdisk", disk),
               ("usb-driver", usb), ("identity", identity)]
    if memory != "off":
        size = subprocess.check_output(["python3", ROOT / "scripts/product_profile.py", "mem-window", memory]).strip()
        require(size, "missing memory size")
        entries.append(("memsize", size + b"\0"))
    data = xnup_pack(entries, command)
    require(len(data) <= 0x3fff000 and
            xnup_parse(data) == entries + [("cmdline", command.encode() + b"\0")], "XNUP bounds")
    return data, command


def profile_args(display_test, enable, wifi, full=False, panel=False, sync=False, cache=None,
                 panel_only=False, present_sync=False, display_trace=False, cadence=False, display_nognss=False, fence_wait=False, display_ladder=False):
    if display_test:
        require(not enable, "display test isolates dpu_wide, omit --enable")
        enable = ["dpu_wide"]
    if enable is None:
        enable = FULL_TRIAL if full else POLICIES
    require(len(set(enable)) == len(enable), "duplicate policy")
    common = DIAG + (" wifi_coex=0 wifi_credits=2 wifi_settle=250" if wifi or full else "")
    if full:
        common += FULL_BASE
    if display_nognss:
        require(present_sync or panel_only or sync, "--display-nognss needs a staged display trial")
        common += " display_nognss=1"
    if cadence:
        require((present_sync or sync) and not display_trace,
                "--cadence needs --present-sync or --panel-sync without --display-trace")
    metrics = ["fb_cadence=1"] if cadence else []
    if display_ladder:
        require(sync and cadence and not (full or fence_wait),
                "--display-ladder needs --panel-sync --cadence without --full or --fence-wait")
        metrics.append("th_ladder=1")
    if fence_wait:
        require(present_sync or sync, "--fence-wait needs --present-sync or --panel-sync")
        metrics.append("fb_fence_wait=1")
    if display_trace:
        require(present_sync or sync, "--display-trace needs --present-sync or --panel-sync")
        common += " touch_lat=1 tl_console=0"
    if cache:
        return common, ["cache_seed=1"]
    if present_sync:
        return common, ["fb_match=1", "fb_hz=60", "fb_latch=1", *metrics]
    if panel_only:
        return common, ["fb_match=1", "fb_hz=60", "dpu_hz=120", "dpu_sync=1"]
    if sync:
        return common, ["fb_match=1", "fb_hz=120", "dpu_hz=120", "fb_step=1", "fb_latch=1", "dpu_sync=1", *metrics]
    if panel:
        return common, ["fb_match=1", "fb_hz=120", "dpu_hz=120"]
    require("fb_step" not in enable or "fb_match" in enable, "fb_step needs fb_match")
    require(full or not {"gnss_live", "gnss_probe"}.intersection(enable), "GNSS needs --full")
    require("scmi_pace" not in enable or "scmi_scene" in enable, "scmi_pace needs scmi_scene")
    require("th_guard" not in enable or "th_ladder" in enable, "th_guard needs th_ladder")
    if display_test:
        common += " fbwidth=1320 fbheight=2868"
    return common, [key + "=1" for key in enable]


def pack(out, args, loader, usb):
    # Same parser and allowlist as the standalone packer, including the active V57AP profile.
    subprocess.run(["python3", ROOT / "scripts/product_profile.py", "verify-pack", args.identity], check=True)
    identity = args.identity.read_bytes()
    require((ROOT / "upstream/kernel/tools/apfs/mkapfs.py").is_file() and
            (ROOT / "upstream/bootloader/Library").is_dir(), "sync and apply locked sources first")
    cmd = ["bash", "scripts/pack-darwin26-boot.sh", "--no-sync", "--artifact-dir", out / "kernel",
           "--annibale-dir", out / "metal", "--metal", "2", "--mem-window", args.mem_window,
           "--fw-dir", args.fw_dir.resolve(), "--identity", args.identity.resolve(),
           "--fb-console-keep", "0"]
    cmd += ["--wifi-stage", "4" if args.wifi or args.full else "0", "--cellular", "data" if args.full else "off"]
    if args.cache_trial:
        require(args.shader_cache_dir and args.cache_export is None, "cache trial needs --shader-cache-dir and no export")
        cmd += ["--cache-stream", args.cache_trial]
    if args.shader_cache_dir:
        cmd += ["--shader-cache-dir", args.shader_cache_dir.resolve()]
    if args.cache_export is not None:
        cmd += ["--cache-export", str(args.cache_export), "--run-secs", "3600"]
    for name in ("gen80000_zap.mbn", "gen80000_gmu.bin", "gen80000_sqe.fw", "gen80000_aqe.fw"):
        path = args.fw_dir / name
        require(path.is_file() and path.stat().st_size, f"missing or empty {name}")
    common, flags = profile_args(args.display_test, args.enable, args.wifi, args.full, args.panel_probe,
                                 args.panel_sync, args.cache_trial, args.panel_only, args.present_sync, args.display_trace, args.cadence, args.display_nognss, args.fence_wait, args.display_ladder)
    kernel = (out / "kernel/mach.development.bcm2837").read_bytes()
    if args.display_ladder:
        require(b"th_ladder" in kernel, "kernel lacks thermal ladder")
    if args.fence_wait:
        require(b"fb_fence_wait" in kernel, "kernel lacks GPU surface write wakeup")
    if args.cadence:
        require(b"fb_cadence" in kernel, "kernel lacks cadence instrumentation")
    (out / "session.json").write_text(json.dumps({"full": args.full, "mem_window": args.mem_window,
                                                "panel_probe": args.panel_probe, "panel_sync": args.panel_sync,
                                                "panel_only": args.panel_only, "present_sync": args.present_sync,
                                                "display_ladder": args.display_ladder,
                                                "display_trace": args.display_trace, "cadence": args.cadence,
                                                "display_nognss": args.display_nognss, "fence_wait": args.fence_wait,
                                                "cache_trial": args.cache_trial}, indent=2) + "\n")
    baseline = None
    for profile in ("baseline", "experiment"):
        image = out / (profile + ".img")
        extra = common if profile == "baseline" else " ".join([common, *flags])
        subprocess.run(cmd + ["--out", image, "--extra-args", extra], cwd=ROOT, check=True)
        require(sha(image) == Path(str(image) + ".sha256").read_text().split()[0], "boot digest")
        record = json.loads(Path(str(image) + ".build.json").read_text())
        line = record["cmdline"]
        if args.full:
            require_full(line)
            subprocess.run(["python3", ROOT / "scripts/device-test/check.py",
                            str(image) + ".build.json", json.loads((out / "ci.json").read_text())["head"]],
                           check=True)
        if profile == "baseline":
            baseline = line.split()
            require(not any(t.split("=")[0] in SWITCHES for t in baseline), "baseline has policies")
        else:
            require(line.split() == baseline + flags, "A/B command drift")
        disk = (ROOT / "work/darwin26/darwin26-root.apfs").read_bytes()
        require(disk[32:36] == b"NXSB", "ramdisk")
        require(identity == args.identity.read_bytes(), "identity changed during packing")
        payload, line = adb_payload(loader, kernel, disk, usb, identity, line, args.mem_window)
        (out / (profile + ".xnup")).write_bytes(payload)
        (out / (profile + ".cmdline")).write_text(line + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archives", type=Path, help="use local check.zip, kernel.zip and metal.zip with GitHub digest checks")
    parser.add_argument("--offline", action="store_true", help="use ci.json in a trusted, verified archive directory")
    parser.add_argument("--loader", type=Path, help="optional byte-for-byte check against CI loader")
    parser.add_argument("--full", action="store_true", help="dual network, microphone and 75/65 C haotian test profile")
    parser.add_argument("--mem-window", choices=("off", "12gb", "16gb"), default="off")
    parser.add_argument("--shader-cache-dir", type=Path)
    parser.add_argument("--cache-export", type=int, help="seconds before cache_dump to RAM outbox")
    parser.add_argument("--identity", type=Path)
    parser.add_argument("--fw-dir", type=Path)
    parser.add_argument("--wifi", action="store_true", help="enable matching Wi-Fi stage 4 in both profiles")
    parser.add_argument("--display-trace", action="store_true", help="short per-swap diagnostics on both profiles")
    parser.add_argument("--fence-wait", action="store_true", help="sleep until GPU write submission in sync trial")
    parser.add_argument("--display-ladder", action="store_true", help="compare existing thermal ladder with unchanged O2 thresholds")
    parser.add_argument("--cadence", action="store_true", help="per-second latch counts on the sync experiment only")
    parser.add_argument("--display-nognss", action="store_true", help="isolate GNSS on both display trial profiles")
    policy = parser.add_mutually_exclusive_group()
    policy.add_argument("--enable", nargs="+", choices=SWITCHES, help="default: six power policies, no display override")
    policy.add_argument("--present-sync", action="store_true", help="60 Hz latch, SwapWait and FrameInfo, no DCS switch")
    policy.add_argument("--panel-only", action="store_true", help="test physical O2 120 Hz with CA capped at 60")
    policy.add_argument("--panel-sync", action="store_true", help="O2 120 Hz with measured scan, SwapWait and FrameInfo")
    policy.add_argument("--cache-trial", choices=("leaf", "full"), help="restore RAM shader archive in experiment only")
    policy.add_argument("--panel-probe", action="store_true", help="isolated DCS 120 probe, match refresh to scan")
    policy.add_argument("--display-test", action="store_true",
                        help="request 1320x2868 on both profiles, enable only dpu_wide on experiment")
    parser.add_argument("--out", type=Path, required=True, help="fresh local directory")
    args = parser.parse_args()
    os.umask(0o077)
    require(bool(args.identity) == bool(args.fw_dir), "provide both --identity and --fw-dir or neither")
    profile_args(args.display_test, args.enable, args.wifi, args.full, args.panel_probe,
                 args.panel_sync, args.cache_trial, args.panel_only, args.present_sync, args.display_trace, args.cadence, args.display_nognss, args.fence_wait, args.display_ladder)
    if args.cache_export is not None:
        require(1 <= args.cache_export < 3600, "cache export delay")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if args.offline:
        require(args.archives, "--offline needs --archives")
        evidence = json.loads((args.archives / "ci.json").read_text())
        require(evidence["head"] == head and evidence["repo"] == REPO and evidence["branch"] == BRANCH
                and set(evidence["runs"]) == set(WORKFLOWS)
                and set(evidence["archives"]) == set(WORKFLOWS), "wrong offline manifest")
    else:
        evidence = resolve(head)
    out = args.out.resolve()
    out.mkdir(mode=0o700, parents=True, exist_ok=False)
    for kind, meta in evidence["archives"].items():
        archive = (args.archives or out) / (kind + ".zip")
        if not args.archives:
            with archive.open("xb") as f:
                subprocess.run(["gh", "api", f"repos/{REPO}/actions/artifacts/{meta['id']}/zip"],
                               stdout=f, check=True)
        extract(archive, out / kind, meta)
    verify(out, evidence)
    (out / "ci.json").write_text(json.dumps(evidence, indent=2) + "\n")
    loader, usb = (out / "check/loader.efi").read_bytes(), haotian_usb_recipe()
    require(not args.loader or loader == args.loader.read_bytes(), "resident differs from CI loader")
    resident(out, loader, usb)
    if args.identity:
        pack(out, args, loader, usb)
    files = sorted(p for p in out.iterdir() if p.is_file() and p.suffix != ".zip")
    (out / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in files))
    print("A/B ready" if args.identity else "CI and resident only (no private inputs)", out)


if __name__ == "__main__":
    main()
