#!/usr/bin/env python3
"""Download and verify one kernel-macos.yml build. No checkout, packing or device access."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

REPO = "soundmidsummer-cloud/haotian-hakios"
API = f"repos/{REPO}/actions"
LIMIT = 512 * 1024 * 1024
REQUIRED = {
    "mach.development.bcm2837", "loader.efi", "OpenDuet.bin", "launchd", "root.img",
    "pac_check", "gpu_check", "gpu_render", "haptic_check",
}
LOGS = {
    "logs/hwsched.log", "logs/phase8.log", "logs/kernel.log", "logs/qemu.log", "logs/tools.log",
    "logs/apfs.log",
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def github(path):
    req = urllib.request.Request(f"https://api.github.com/{API}/{path}")
    token = os.getenv("GH_TOKEN") or os.getenv("GITHUB_TOKEN")
    if token:
        # GitHub redirects downloads to signed blob URLs. Never forward the API token.
        req.add_unredirected_header("Authorization", f"Bearer {token}")
    return urllib.request.urlopen(req, timeout=90)


def metadata(path):
    with github(path) as response:
        return json.load(response)


def select_artifact(run, sha, arch, legacy):
    info = metadata(f"runs/{run}")
    require(info["path"] == ".github/workflows/kernel-macos.yml" and
            info["head_repository"]["full_name"] == REPO and
            info["event"] in ("push", "workflow_dispatch") and
            info["conclusion"] == "success" and info["head_sha"] == sha,
            "expected a successful kernel push or dispatch for the supplied SHA")
    name = f"haotian-kernel-{sha}" if legacy else f"haotian-kernel-{arch}-{sha}"
    items = metadata(f"runs/{run}/artifacts?per_page=100")["artifacts"]
    matches = [item for item in items if item["name"] == name and not item["expired"]]
    require(len(matches) == 1, f"expected one unexpired artifact named {name}")
    record = matches[0]
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", record.get("digest") or ""),
            "missing GitHub SHA256 digest")
    require(0 < record["size_in_bytes"] <= LIMIT, "unexpected ZIP size")
    return record


def download(record, path):
    endpoint = f"artifacts/{int(record['id'])}/zip"
    with path.open("xb") as dest:
        if shutil.which("gh") and not (os.getenv("GH_TOKEN") or os.getenv("GITHUB_TOKEN")):
            subprocess.run(["gh", "api", "--hostname", "github.com", f"{API}/{endpoint}"],
                           check=True, stdout=dest)
        else:
            with github(endpoint) as response:
                shutil.copyfileobj(response, dest)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_zip(path, digest, run, sha, arch, legacy, dest):
    require(path.stat().st_size <= LIMIT and "sha256:" + sha256(path) == digest,
            "ZIP checksum or size mismatch")
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        require(len(entries) <= 512 and sum(z.file_size for z in entries) <= LIMIT,
                "unexpected uncompressed size or file count")
        files = set()
        for entry in entries:
            if entry.is_dir():
                continue
            # Accept only the workflow's flat output and its two known subdirectories.
            name = entry.filename
            require(re.fullmatch(r"(?:(?:darwin26-arm64e|logs)/)?[a-zA-Z0-9_][a-zA-Z0-9_.-]*", name)
                    and not name.endswith(".") and not stat.S_ISLNK(entry.external_attr >> 16)
                    and not re.fullmatch(r"CON|PRN|AUX|NUL|COM\d|LPT\d",
                                         Path(name).name.split(".")[0], re.I),
                    "unsafe ZIP member")
            require(name not in files, "duplicate ZIP member")
            files.add(name)
            target = dest / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as src, target.open("xb") as dst:
                shutil.copyfileobj(src, dst)
    manifest = json.loads((dest / "build-manifest.json").read_text(encoding="utf-8"))
    build = manifest["build"]
    require(manifest["git"]["head"] == sha and build["ok"] is True
            and build["ci_run_id"] == str(run) and build["xnu_arch"] == arch,
            "manifest run, architecture, status or SHA mismatch")
    hashes = build["artifact_file_sha256"]
    required = REQUIRED | {"SHA256SUMS", "darwin26-arm64e/init", "darwin26-arm64e/SHA256SUMS"}
    if not legacy:
        required |= LOGS
    require(required <= hashes.keys() and files == hashes.keys() | {"build-manifest.json"},
            "archive inventory does not match the complete build manifest")
    for name, expected in hashes.items():
        file = dest / name
        require(file.stat().st_size == expected["bytes"] and sha256(file) == expected["sha256"],
                f"content mismatch: {name}")
    for prefix in ("", "darwin26-arm64e/"):
        lines = (dest / (prefix + "SHA256SUMS")).read_text(encoding="ascii").splitlines()
        verified = set()
        for line in lines:
            digest, _, name = line.partition("  ")
            require(hashes[prefix + name]["sha256"] == digest, f"inconsistent SHA256SUMS: {name}")
            verified.add(prefix + name)
        expected = {n for n in hashes if n.startswith(prefix)} - {prefix + "SHA256SUMS"} if prefix else REQUIRED
        require(expected <= verified, f"incomplete {prefix}SHA256SUMS")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--run", required=True, type=int)
    cli.add_argument("--sha", required=True, help="full 40-character commit SHA")
    cli.add_argument("--arch", choices=("arm64e", "arm64"), default="arm64e")
    cli.add_argument("--legacy", action="store_true", help="old pre-architecture artifact names")
    cli.add_argument("--zip", type=Path, help="verify an existing ZIP against GitHub metadata")
    cli.add_argument("--digest", help="with --zip, trust this known SHA256 and skip network access")
    cli.add_argument("--verify-only", action="store_true", help="check without installing files")
    args = cli.parse_args()
    require(re.fullmatch("[a-f0-9]{40}", args.sha) and args.run > 0, "invalid SHA or run ID")
    root = Path(__file__).resolve().parents[1] / "work" / "verified-artifacts"
    final = root / f"{args.run}-{args.arch}-{args.sha}"
    if not args.verify_only:
        require(not final.exists() and not final.is_symlink(), f"refusing to overwrite {final}")
    if args.digest is not None:
        require(args.zip is not None, "--digest requires --zip")
        digest = "sha256:" + args.digest.lower().removeprefix("sha256:")
        require(re.fullmatch(r"sha256:[0-9a-f]{64}", digest), "invalid SHA256")
        print(f"Offline check against caller-supplied {digest}", flush=True)
    else:
        record = select_artifact(args.run, args.sha, args.arch, args.legacy)
        digest = record["digest"]
        print(f"GitHub artifact {record['id']} expected {digest}", flush=True)
    if not args.verify_only:
        root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=None if args.verify_only else root) as tmp:
        path = args.zip or Path(tmp) / "artifact.zip"
        if args.zip is None:
            download(record, path)
        dest = Path(tmp) / "verified"
        verify_zip(path, digest, args.run, args.sha, args.arch, args.legacy, dest)
        if args.verify_only:
            print(f"Verified {args.run} {args.arch} {args.sha}")
            return
        dest.rename(final)
    print(f"Verified {final}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError,
            zipfile.BadZipFile) as exc:
        sys.exit(f"Artifact rejected: {exc}")
