#!/usr/bin/env bash
# Download the macOS CI build artifact (kernel + loader + OpenDuet + OpenLaunchd root.img),
# verify SHA-256 digests, install into upstream/bootloader/out/haotian/EFI, validate, pack boot.img,
# and record boot.img.sha256 + boot.img.build.json (scripts/pack_record.py) next to the image.
# Trust gates: artifact build-manifest.json must exist, its git.head must equal the workflow run's
# headSha and its build.ci_run_id must equal RUN_ID; OpenDuet.bin/launchd/root.img are required.
#
#   scripts/fetch-ci-and-pack.sh [--run-id RUN_ID] [--branch BRANCH] [--keep-config]
#
# Prerequisite on the laptop:
#   - `gh` authenticated to GitHub
#   - `upstream/bootloader/out/haotian/dump` already captured once from the phone (`./opencore dump --root`)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPO="soundmidsummer-cloud/haotian-hakios"
RUN_ID=""
KEEP_CONFIG=0
BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")

while [ $# -gt 0 ]; do
	case "$1" in
		--run-id) [ $# -ge 2 ] || { echo "fetch-ci-and-pack.sh: --run-id requires a value" >&2; exit 2; }; RUN_ID="$2"; shift 2 ;;
		--branch) [ $# -ge 2 ] || { echo "fetch-ci-and-pack.sh: --branch requires a value" >&2; exit 2; }; BRANCH="$2"; shift 2 ;;
		--keep-config) KEEP_CONFIG=1; shift ;;
		*) echo "usage: $0 [--run-id RUN_ID] [--branch BRANCH] [--keep-config]" >&2; exit 2 ;;
	esac
done

command -v gh >/dev/null 2>&1 || { echo "gh CLI is required to download CI artifacts" >&2; exit 1; }
PY=$(command -v python3 || command -v python)
[ -n "$PY" ] || { echo "python3 is required" >&2; exit 1; }

echo "== 1. Syncing pinned upstreams and applying patches =="
bash "$ROOT/scripts/sync-upstream.sh"
bash "$ROOT/scripts/apply-patches.sh"

# Ensure haotian board package is staged inside upstream/kernel/arch/arm64/boot/dts/haotian
STAGE_PKG="$ROOT/work/pkg-stage/haotian"
mkdir -p "$STAGE_PKG"
cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$STAGE_PKG/"
"$PY" "$ROOT/upstream/kernel/tools/device.py" add --from "$ROOT/work/pkg-stage"

if [ -z "$RUN_ID" ]; then
	echo "== 2. Finding latest successful kernel CI run on branch '$BRANCH' =="
	RUN_ID=$(gh run list --repo "$REPO" --workflow kernel-macos.yml --branch "$BRANCH" --status success --limit 1 --json databaseId --jq '.[0].databaseId')
	if [ -z "$RUN_ID" ] || [ "$RUN_ID" = "null" ]; then
		echo "no successful kernel-macos.yml run found on branch '$BRANCH' (pass --run-id ID)" >&2
		exit 1
	fi
fi
echo "   using workflow run: $RUN_ID"

ART_DIR="$ROOT/work/ci-artifact/$RUN_ID"
rm -rf "$ART_DIR"
mkdir -p "$ART_DIR"
gh run download "$RUN_ID" --repo "$REPO" --dir "$ART_DIR"

# kernel-macos.yml also archives per-component artifacts (uefi / xnuloader / xnu); the unified one
# carries build-manifest.json, so locate it instead of assuming the artifact was extracted at ART_DIR root.
ART_MANIFEST=$(find "$ART_DIR" -name build-manifest.json -type f | head -n 1 || true)
if [ -z "$ART_MANIFEST" ] || [ ! -f "$ART_MANIFEST" ]; then
	echo "artifact for run $RUN_ID has no build-manifest.json; refusing an unverifiable CI artifact" >&2
	exit 1
fi
ART_DIR=$(dirname "$ART_MANIFEST")
echo "== 2b. Trusting artifact: build-manifest.json vs workflow run head =="
RUN_HEAD=$(gh run view "$RUN_ID" --repo "$REPO" --json headSha --jq .headSha)
if [ -z "$RUN_HEAD" ] || [ "$RUN_HEAD" = "null" ]; then
	echo "could not read headSha of workflow run $RUN_ID" >&2
	exit 1
fi
"$PY" - "$ART_MANIFEST" "$RUN_HEAD" "$RUN_ID" <<'PY'
import hashlib, json, pathlib, sys
mp = pathlib.Path(sys.argv[1])
run_head, run_id = sys.argv[2].strip(), str(sys.argv[3]).strip()
raw = mp.read_bytes()
try:
    m = json.loads(raw.decode("utf-8"))
except Exception as exc:
    sys.exit(f"TRUST FAIL: {mp} is not valid JSON: {exc}")
g = m.get("git") if isinstance(m.get("git"), dict) else {}
b = m.get("build") if isinstance(m.get("build"), dict) else {}
mh = g.get("head") or ""
if not mh:
    sys.exit("TRUST FAIL: build-manifest.json has no git.head")
if mh != run_head:
    sys.exit(f"TRUST FAIL: manifest git.head {mh} != workflow run {run_id} head {run_head} (artifact does not belong to this run/commit)")
if b.get("ok") is not True:
    sys.exit("TRUST FAIL: build-manifest.json build.ok is not true")
if str(b.get("ci_run_id") or "") != run_id:
    sys.exit(f"TRUST FAIL: manifest build.ci_run_id {b.get('ci_run_id')} != workflow run {run_id}")
ps = m.get("patch_series") if isinstance(m.get("patch_series"), dict) else {}
bg = ps.get("by_group") if isinstance(ps.get("by_group"), dict) else {}
counts = " ".join(f"{k}={v.get('count')}" for k, v in sorted(bg.items()) if isinstance(v, dict))
print(f"   manifest sha256={hashlib.sha256(raw).hexdigest()}")
print(f"   manifest head={mh} worktree_clean={g.get('worktree_clean')} ci_run_id={b.get('ci_run_id')} workflow={b.get('ci_workflow')} patches: {counts or 'n/a'}")
PY
MANIFEST_HEAD=$("$PY" -c 'import json, sys; print((json.load(open(sys.argv[1], encoding="utf-8")).get("git") or {}).get("head") or "")' "$ART_MANIFEST")

KERNEL_BIN=$(find "$ART_DIR" -name "mach.development.bcm2837" -type f | head -n 1 || true)
LOADER_BIN=$(find "$ART_DIR" -name "loader.efi" -type f | head -n 1 || true)
DUET_BIN=$(find "$ART_DIR" -name "OpenDuet.bin" -type f | head -n 1 || true)
LAUNCHD_BIN=$(find "$ART_DIR" -name "launchd" -type f | head -n 1 || true)
PAC_CHECK_BIN=$(find "$ART_DIR" -name "pac_check" -type f | head -n 1 || true)
GPU_CHECK_BIN=$(find "$ART_DIR" -name "gpu_check" -type f | head -n 1 || true)
GPU_RENDER_BIN=$(find "$ART_DIR" -name "gpu_render" -type f | head -n 1 || true)
ROOT_IMG=$(find "$ART_DIR" -name "root.img" -type f | head -n 1 || true)
# top-level haptic_check preferred (kernel-macos.yml uploads out-artifacts/haptic_check); fall back to any
HAPTIC_CHECK_BIN=$(find "$ART_DIR" -maxdepth 1 -name "haptic_check" -type f | head -n 1 || true)
if [ -z "$HAPTIC_CHECK_BIN" ]; then
	HAPTIC_CHECK_BIN=$(find "$ART_DIR" -name "haptic_check" -type f | head -n 1 || true)
fi
if [ -z "$HAPTIC_CHECK_BIN" ] && grep -q -F '"haptic_check"' "$ART_MANIFEST"; then
	echo "artifact build-manifest.json lists haptic_check but no haptic_check file was found under $ART_DIR" >&2
	exit 1
fi

if [ ! -f "$KERNEL_BIN" ] || [ ! -f "$LOADER_BIN" ] || [ ! -f "$DUET_BIN" ] || [ ! -f "$LAUNCHD_BIN" ] || [ ! -f "$ROOT_IMG" ]; then
	echo "artifact missing required build outputs (a stale local EFI file must not mask an incomplete artifact):" >&2
	for pair in "kernel:$KERNEL_BIN" "loader.efi:$LOADER_BIN" "OpenDuet.bin:$DUET_BIN" "launchd:$LAUNCHD_BIN" "root.img:$ROOT_IMG"; do
		[ -f "${pair#*:}" ] || echo "  missing ${pair%%:*}" >&2
	done
	exit 1
fi

echo "== 3. Verifying SHA-256 digests =="
"$PY" - "$ART_DIR" "$KERNEL_BIN" "$LOADER_BIN" <<'PY'
import hashlib, pathlib, sys
art = pathlib.Path(sys.argv[1])
sums_files = [p for p in art.rglob("SHA256SUMS") if p.parent.name != "darwin26-arm64e"]
if not sums_files:
    sys.exit("SHA256SUMS missing from CI artifact")
sums_path = sums_files[0]
base = sums_path.parent
verified = 0
for raw_line in sums_path.read_text(encoding="utf-8").splitlines():
    line = raw_line.strip()
    if not line:
        continue
    parts = line.split(None, 1)
    if len(parts) != 2:
        continue
    expected, name = parts[0], parts[1].lstrip("*")
    target = base / name
    if not target.is_file():
        sys.exit(f"SHA256SUMS entry missing file: {target}")
    actual = hashlib.sha256(target.read_bytes()).hexdigest()
    if actual != expected:
        sys.exit(f"{name} sha256 mismatch: {actual} != {expected}")
    print(f"   ok  {name:28s} {actual}")
    verified += 1
if verified < 2:
    sys.exit("SHA256SUMS had fewer than 2 entries")
for p_str, sha_name in ((sys.argv[2], "kernel.sha256"), (sys.argv[3], "loader.sha256")):
    p = pathlib.Path(p_str)
    actual = hashlib.sha256(p.read_bytes()).hexdigest()
    matches = list(art.rglob(sha_name))
    if matches:
        expected = matches[0].read_text(encoding="utf-8").split()[0].strip()
        if actual != expected:
            sys.exit(f"{p.name} sha256 mismatch against {sha_name}: {actual} != {expected}")
PY

OC_DIR="$ROOT/upstream/bootloader"
DUMP_DIR="$OC_DIR/out/haotian/dump"
EFI_DIR="$OC_DIR/out/haotian/EFI"

if [ ! -d "$DUMP_DIR" ] && [ -d "$OC_DIR/out/mivendor/dump" ]; then
	DUMP_DIR="$OC_DIR/out/mivendor/dump"
fi

if [ ! -d "$DUMP_DIR" ]; then
	echo "NOTE: no phone dump at $OC_DIR/out/haotian/dump yet."
	echo "      With the phone connected in Android (USB debugging + KSU root), run:"
	echo "        cd upstream/bootloader && ./opencore dump --root"
	echo "      Then re-run this script."
	exit 0
fi

# Unless --keep-config is passed, refresh config.plist, startup.sh, and DeviceTree cleanly from repo truth
# while preserving OC/Logs and OC/Darwin untouched.
if [ "$KEEP_CONFIG" -eq 0 ] && [ -d "$EFI_DIR/OC" ]; then
	if [ -f "$EFI_DIR/OC/config.plist" ]; then
		cp "$EFI_DIR/OC/config.plist" "$EFI_DIR/OC/config.plist.prev"
		rm -f "$EFI_DIR/OC/config.plist"
	fi
	rm -f "$EFI_DIR/OC/Tools/startup.sh" "$EFI_DIR/OC/DeviceTree/"*.dts* "$EFI_DIR/OC/DeviceTree/"*.made
fi

echo "== 4. Building / updating EFI folder at $EFI_DIR =="
(
	cd "$OC_DIR"
	"$PY" -m Platform.OpenCore build "$DUMP_DIR" --out "$OC_DIR/out/haotian" \
		--hakios "$ROOT/upstream/kernel" --kernel "$KERNEL_BIN" --loader "$LOADER_BIN"
)

# Force authoritative board.dts & soc.dtsi (with tlmm = 0x0f100000 fix) into EFI/OC/DeviceTree
mkdir -p "$EFI_DIR/OC/DeviceTree"
cp "$ROOT/board.dts" "$ROOT/soc.dtsi" "$ROOT/README.md" "$EFI_DIR/OC/DeviceTree/"
rm -f "$EFI_DIR/OC/DeviceTree/"*.made

# Install CI-built OpenDuet and OpenLaunchd/root.img (so Windows hosts without ld64.lld still get 0755 binaries!).
# All three are required and were checked above: no conditional copy can leave a stale local EFI file behind.
cp "$DUET_BIN" "$EFI_DIR/OC/UEFI/OpenDuet.bin"
mkdir -p "$EFI_DIR/OC/RamDisk"
cp "$LAUNCHD_BIN" "$EFI_DIR/OC/RamDisk/launchd"
chmod 755 "$EFI_DIR/OC/RamDisk/launchd" 2>/dev/null || true
cp "$ROOT_IMG" "$EFI_DIR/OC/RamDisk/root.img"

# Rebuild root.img cleanly via mkapfs.py with LF 0100755 manifest, preserving CI tools
# (launchd, pac_check, gpu_check, gpu_render, haptic_check), /etc/opencore/*, and local firmware if staged.
(
	cd "$OC_DIR"
	"$PY" - "$EFI_DIR" "$ROOT/upstream/kernel" "$ROOT/work/fw" "$LAUNCHD_BIN" "$PAC_CHECK_BIN" "$GPU_CHECK_BIN" "$GPU_RENDER_BIN" "$HAPTIC_CHECK_BIN" <<'PY'
import os, pathlib, shutil, subprocess, sys, tempfile
efi = pathlib.Path(sys.argv[1])
hakios = pathlib.Path(sys.argv[2])
work_fw = pathlib.Path(sys.argv[3])
bins = {
    "launchd": sys.argv[4],
    "pac_check": sys.argv[5],
    "gpu_check": sys.argv[6],
    "gpu_render": sys.argv[7],
    "haptic_check": sys.argv[8],
}
from Library import OcConfigurationLib as C, OcRamDiskLib

cfg = C.load(efi)
out_cfg = cfg["UEFI"]["Output"]
scale = C.scale_of(cfg["NVRAM"]["Add"].get("boot-args", ""))
screen = OcRamDiskLib.screen_of(out_cfg.get("Width"), out_cfg.get("Height"), scale)
picker_cfg = cfg["Misc"]["Boot"]
picker = (picker_cfg.get("ShowPicker", True), picker_cfg.get("Timeout", 5), picker_cfg.get("HideAuxiliary", False))
startup_file = efi / C.STARTUP
startup = startup_file.read_text(encoding="utf-8") if startup_file.is_file() else OcRamDiskLib.STARTUP

launchd_src = pathlib.Path(bins["launchd"]) if bins["launchd"] else (efi / "OC/RamDisk/launchd")
if not launchd_src.is_file():
    sys.exit(f"missing launchd binary at {launchd_src}")
mkapfs = hakios / "tools/apfs/mkapfs.py"

with tempfile.TemporaryDirectory() as td:
    root = pathlib.Path(td) / "root"
    manifest = pathlib.Path(td) / "manifest"
    for d in ("sbin", "dev", "etc", "etc/opencore", "mnt", "tmp"):
        (root / d).mkdir(parents=True, exist_ok=True)
    shutil.copy2(launchd_src, root / "sbin/launchd")
    for name in ("pac_check", "gpu_check", "gpu_render"):
        if bins[name] and pathlib.Path(bins[name]).is_file():
            shutil.copy2(bins[name], root / "sbin" / name)
    # haptic_check: /sbin/haptic_check in the repacked root.img (optional for older artifacts: warn only;
    # hard error when the artifact carries it but it cannot be staged)
    if not bins["haptic_check"]:
        print("   WARNING: artifact has no haptic_check; repacked root.img will not carry /sbin/haptic_check")
    else:
        haptic_src = pathlib.Path(bins["haptic_check"])
        haptic_dst = root / "sbin/haptic_check"
        try:
            shutil.copy2(haptic_src, haptic_dst)
            haptic_dst.chmod(0o755)
        except OSError as exc:
            sys.exit(f"artifact haptic_check present at {haptic_src} but could not be staged into root.img: {exc}")
        print(f"   haptic_check staged into root.img: {haptic_src} ({haptic_src.stat().st_size} B)")
    (root / "etc/motd").write_text("HakiOS OpenCore: the small root. help lists the commands.\n", newline="\n")
    (root / "etc/opencore/picker").write_text(f"{int(bool(picker[0]))} {max(0, int(picker[1]))} {int(not picker[2])}\n", newline="\n")
    (root / "etc/opencore/version").write_text(OcRamDiskLib.__version__ + "\n", newline="\n")
    if screen:
        (root / "etc/opencore/screen").write_text(f"{screen[0]} {screen[1]}\n", newline="\n")
    (root / "etc/opencore/startup").write_text(startup.replace("\r\n", "\n"), newline="\n")

    plain_args = []
    fw_gpu_src = efi / "OC/Firmware/fw-gpu"
    if fw_gpu_src.is_dir() and any(fw_gpu_src.iterdir()):
        shutil.copytree(fw_gpu_src, root / "fw-gpu")
        plain_args += ["--plain", "fw-gpu"]
    # board.dts bluetooth { } names no firmware = "fw-bt": bt_uart.c looks in /fw (its default), so
    # both the local work/fw dump and the staged OC/Firmware/fw-bt set are merged into one root/fw.
    fw_srcs = [p for p in (work_fw, efi / "OC/Firmware/fw-bt") if p.is_dir() and any(p.iterdir())]
    if fw_srcs:
        fw_dst = root / "fw"
        fw_dst.mkdir(parents=True, exist_ok=True)
        for src in fw_srcs:
            shutil.copytree(src, fw_dst, dirs_exist_ok=True)
        plain_args += ["--plain", "fw"]
        print(f"   root/fw   staged from: {', '.join(str(s) for s in fw_srcs)}")

    lines = []
    for cur, dirs, files in os.walk(root):
        dirs.sort()
        files.sort()
        rel_cur = pathlib.Path(cur).relative_to(root)
        if str(rel_cur) != ".":
            lines.append(f"040755\t0\t0\t{rel_cur.as_posix()}")
        for fn in files:
            rel = (pathlib.Path(cur) / fn).relative_to(root).as_posix()
            mode = "0100755" if rel.startswith("sbin/") else "0100644"
            lines.append(f"{mode}\t0\t0\t{rel}")
    manifest.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))

    out_img = efi / "OC/RamDisk/root.img"
    if out_img.exists():
        out_img.unlink()
    subprocess.run([sys.executable, str(mkapfs), *plain_args, "-o", str(out_img), f"Root={root},manifest={manifest}"], check=True)

C.refresh_files(efi)
PY
	"$PY" -m Platform.OpenCore validate "$EFI_DIR"
	"$PY" -m Platform.OpenCore pack "$EFI_DIR"
	"$PY" -m Platform.OpenCore info "$OC_DIR/out/haotian/boot.img"
	REPO_HEAD=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)
	REC_ARGS=(write --img out/haotian/boot.img --producer fetch-ci-and-pack.sh --artifact-dir "$ART_DIR" --manifest "$ART_MANIFEST" \
		--kernel "$KERNEL_BIN" --loader "$LOADER_BIN" --openduet "$DUET_BIN" --launchd "$LAUNCHD_BIN" --root "$ROOT_IMG" \
		--repo "$ROOT" --pack-args "{\"ci_run_id\":\"$RUN_ID\",\"pack\":\"Platform.OpenCore pack\"}")
	if [ -n "$REPO_HEAD" ] && [ -n "$MANIFEST_HEAD" ] && [ "$REPO_HEAD" != "$MANIFEST_HEAD" ]; then
		echo "   note: repo HEAD $REPO_HEAD differs from artifact build head $MANIFEST_HEAD (commits after the build); manifest was verified against workflow run $RUN_ID"
		REC_ARGS+=(--allow-different-head)
	fi
	"$PY" "$ROOT/scripts/pack_record.py" "${REC_ARGS[@]}"
)

BOOT_SHA=$(cut -d' ' -f1 "$OC_DIR/out/haotian/boot.img.sha256")
echo
echo "READY: $OC_DIR/out/haotian/boot.img"
echo "boot.img sha256: $BOOT_SHA"
echo "manifest head: $MANIFEST_HEAD (workflow run $RUN_ID)"
echo "build record: $OC_DIR/out/haotian/boot.img.build.json"
echo "Boot from RAM (zero flash writes): bash scripts/boot-now.sh"
