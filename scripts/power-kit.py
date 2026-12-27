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
SWITCHES = (*POLICIES, "dpu_wide")
DIAG = "diag=1 diag_sec=1800 diag_period_ms=1000 cputop=10"
# scripts/device-test/assemble.py (23G90 d93ap). No Apple inputs in the repository.
IDNT = "52b8a19b5910b7f5632eb6cdf4adc294a5baba57e196288c5506cf4e93c920e4"
LOADER = "4471bb6e3c058e9a96633ce048c72351ebd9a6a1dd0cc05ef9ea6289ff78e8b2"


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
        if kind == "check":
            continue
        prefix = "haotian-kernel-" if kind == "kernel" else "haotian-annibale-metal-arm64e-"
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


def adb_payload(loader, kernel, disk, usb, identity, command):
    tokens = command.split()
    require(tokens.count("cpus=8") == 1, "unexpected CPU configuration")
    tokens[tokens.index("cpus=8")] = "cpus=7"
    command = " ".join(tokens)
    require(len(command.encode()) < 880 and "fb_console_keep=1" not in tokens,
            "resident loader command length or console")
    entries = [("loader.efi", loader), ("kernel", kernel), ("ramdisk", disk),
               ("usb-driver", usb), ("identity", identity)]
    data = xnup_pack(entries, command)
    require(len(data) <= 0x3fff000 and
            xnup_parse(data) == entries + [("cmdline", command.encode() + b"\0")], "XNUP bounds")
    return data, command


def profile_args(display_test, enable, wifi):
    if display_test:
        require(not enable, "display test isolates dpu_wide, omit --enable")
        enable = ["dpu_wide"]
    if enable is None:
        enable = POLICIES
    require(len(set(enable)) == len(enable), "duplicate policy")
    common = DIAG + (" wifi_coex=0 wifi_credits=2 wifi_settle=250" if wifi else "")
    if display_test:
        common += " fbwidth=1320 fbheight=2868"
    return common, [key + "=1" for key in enable]


def pack(out, args, loader, usb):
    require(args.identity.is_file() and sha(args.identity) == IDNT, "expected the baseline 23G90 d93ap identity")
    require((ROOT / "upstream/kernel/tools/apfs/mkapfs.py").is_file() and
            (ROOT / "upstream/bootloader/Library").is_dir(), "sync and apply locked sources first")
    cmd = ["bash", "scripts/pack-darwin26-boot.sh", "--no-sync", "--artifact-dir", out / "kernel",
           "--annibale-dir", out / "metal", "--metal", "2", "--mem-window", "off",
           "--fw-dir", args.fw_dir.resolve(), "--identity", args.identity.resolve(),
           "--fb-console-keep", "0"]
    cmd += ["--wifi-stage", "4" if args.wifi else "0", "--cellular", "off"]
    for name in ("gen80000_zap.mbn", "gen80000_gmu.bin", "gen80000_sqe.fw", "gen80000_aqe.fw"):
        path = args.fw_dir / name
        require(path.is_file() and path.stat().st_size, f"missing or empty {name}")
    common, flags = profile_args(args.display_test, args.enable, args.wifi)
    kernel = (out / "kernel/mach.development.bcm2837").read_bytes()
    baseline = None
    for profile in ("baseline", "experiment"):
        image = out / (profile + ".img")
        extra = common if profile == "baseline" else " ".join([common, *flags])
        subprocess.run(cmd + ["--out", image, "--extra-args", extra], cwd=ROOT, check=True)
        require(sha(image) == Path(str(image) + ".sha256").read_text().split()[0], "boot digest")
        record = json.loads(Path(str(image) + ".build.json").read_text())
        line = record["cmdline"]
        if profile == "baseline":
            baseline = line.split()
            require(not any(t.split("=")[0] in SWITCHES for t in baseline), "baseline has policies")
        else:
            require(line.split() == baseline + flags, "A/B command drift")
        disk = (ROOT / "work/darwin26/darwin26-root.apfs").read_bytes()
        require(disk[32:36] == b"NXSB", "ramdisk")
        payload, line = adb_payload(loader, kernel, disk, usb, args.identity.read_bytes(), line)
        (out / (profile + ".xnup")).write_bytes(payload)
        (out / (profile + ".cmdline")).write_text(line + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archives", type=Path, help="use local kernel.zip and metal.zip with GitHub digest checks")
    parser.add_argument("--offline", action="store_true", help="use ci.json in a trusted, verified archive directory")
    parser.add_argument("--loader", type=Path, default=ROOT / "work/xuefi-loader-out/loader.efi")
    parser.add_argument("--identity", type=Path)
    parser.add_argument("--fw-dir", type=Path)
    parser.add_argument("--wifi", action="store_true", help="enable matching Wi-Fi stage 4 in both profiles")
    policy = parser.add_mutually_exclusive_group()
    policy.add_argument("--enable", nargs="+", choices=SWITCHES, help="default: six power policies, no display override")
    policy.add_argument("--display-test", action="store_true",
                        help="request 1320x2868 on both profiles, enable only dpu_wide on experiment")
    parser.add_argument("--out", type=Path, required=True, help="fresh local directory")
    args = parser.parse_args()
    os.umask(0o077)
    require(bool(args.identity) == bool(args.fw_dir), "provide both --identity and --fw-dir or neither")
    profile_args(args.display_test, args.enable, args.wifi)
    require(args.loader.is_file() and sha(args.loader) == LOADER, "use the verified LLVM 19 ADB loader")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if args.offline:
        require(args.archives, "--offline needs --archives")
        evidence = json.loads((args.archives / "ci.json").read_text())
        require(evidence["head"] == head and evidence["repo"] == REPO and evidence["branch"] == BRANCH
                and set(evidence["runs"]) == set(WORKFLOWS)
                and set(evidence["archives"]) == {"kernel", "metal"}, "wrong offline manifest")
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
    loader, usb = args.loader.read_bytes(), haotian_usb_recipe()
    resident(out, loader, usb)
    if args.identity:
        pack(out, args, loader, usb)
    files = sorted(p for p in out.iterdir() if p.is_file() and p.suffix != ".zip")
    (out / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in files))
    print("A/B ready" if args.identity else "CI and resident only (no private inputs)", out)


if __name__ == "__main__":
    main()
