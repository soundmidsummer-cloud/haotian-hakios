#!/usr/bin/env python3
"""Record and verify provenance of a packed boot.img (haotian-hakios).

Commands
--------
  write  --img FILE --producer NAME [--artifact-dir DIR] [--manifest FILE]
         [--kernel FILE] [--loader FILE] [--openduet FILE] [--launchd FILE]
         [--root FILE] [--identity FILE] [--cmdline STR] [--repo DIR]
         [--pack-args JSON] [--allow-different-head] [--now ISO]
         Hashes FILE *after* the packer has fully written it and writes two sidecars
         next to it (temp file + os.replace, never a partial file):
           <img>.sha256      "<64 lowercase hex>  <basename of img>\\n"
                             (run `shasum -a 256 -c boot.img.sha256` / `sha256sum -c` in that dir)
           <img>.build.json  schema 1 provenance record (sorted keys, 2-space indent, trailing LF)
         Refuses (exit 1) when the artifact's build-manifest.json git.head differs from the
         repo HEAD unless --allow-different-head is passed (then the flag is recorded).
         If --manifest is omitted, <artifact-dir>/build-manifest.json is used when present.

  verify --img FILE [--repo DIR] [--gates]
         Checks <img>.sha256, <img>.build.json and the recorded inputs:
           - .sha256: one line, 64 lowercase hex + two spaces + image basename, equals actual;
           - build.json: schema 1, tool, producer, recorded_at, boot_img.{name,sha256,bytes};
           - inputs.*: file still at the recorded path -> sha256/bytes must match; a missing
             input file is reported as a note (not a failure);
           - artifact manifest (when still present): manifest sha256, git.head, ci_run_id and
             build.artifact_file_sha256 must agree with the record for every recorded input
             that lives in the artifact dir (or shares a manifest file name);
           - --repo DIR: recorded repo.head must equal the current `git rev-parse HEAD`
             (a difference means the record is stale for this checkout -> failure).
         --gates prints one `ok <msg>` / `fail <msg>` line per check (for verify-build-gates.sh
         --pack, which re-emits them through its ok/fail helpers). Exit 1 on any failure.

  selftest
         Builds a throwaway fixture under tempfile (fake image + artifact files + manifest +
         temp git repo), runs write/verify positive, then negative cases (corrupt image,
         wrong/missing .sha256, edited manifest, tampered input, new repo commit, write with
         mismatching head without/with --allow-different-head). Exit 0 only if all pass.
"""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

SCHEMA = 1
TOOL = "pack_record.py"
HEX64 = re.compile(r"^[0-9a-f]{64}$")
ISO_UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
# record key -> (argparse dest, CLI flag)
INPUT_FLAGS = (
    ("kernel", "kernel", "--kernel"),
    ("loader", "loader", "--loader"),
    ("open_det", "openduet", "--openduet"),
    ("launchd", "launchd", "--launchd"),
    ("root_img", "root", "--root"),
    ("identity", "identity", "--identity"),
)


class RecordError(Exception):
    pass


def _fail(msg):
    raise RecordError(msg)


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def hash_file(path):
    data = pathlib.Path(path).read_bytes()
    return sha256_bytes(data), len(data)


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write(path, data):
    path = pathlib.Path(path)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_bytes(data)
    os.replace(tmp, path)


def git_out(repo, *args):
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo), *args],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
    except OSError:
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.strip()


def repo_info(repo):
    root = pathlib.Path(repo).resolve()
    head = git_out(root, "rev-parse", "HEAD")
    branch = git_out(root, "rev-parse", "--abbrev-ref", "HEAD")
    status = git_out(root, "status", "--porcelain")
    return {
        "root": str(root),
        "head": head or None,
        "branch": branch or None,
        "worktree_clean": (status == "") if (head and status is not None) else None,
    }


def empty_repo():
    return {"root": None, "head": None, "branch": None, "worktree_clean": None}


def read_manifest(path):
    mp = pathlib.Path(path)
    raw = mp.read_bytes()
    try:
        doc = json.loads(raw.decode("utf-8"))
    except Exception as exc:  # noqa: BLE001 - report any parse error verbatim
        _fail(f"manifest {mp} is not valid JSON: {exc}")
    if not isinstance(doc, dict):
        _fail(f"manifest {mp} is not a JSON object")
    return raw, doc


def manifest_facts(doc):
    git = doc.get("git") if isinstance(doc.get("git"), dict) else {}
    build = doc.get("build") if isinstance(doc.get("build"), dict) else {}
    series = doc.get("patch_series") if isinstance(doc.get("patch_series"), dict) else {}
    head = git.get("head") if isinstance(git.get("head"), str) and git.get("head") else None
    clean = git.get("worktree_clean") if isinstance(git.get("worktree_clean"), bool) else None
    run_id = build.get("ci_run_id")
    run_id = None if run_id in (None, "") else str(run_id)
    workflow = build.get("ci_workflow")
    workflow = workflow if isinstance(workflow, str) and workflow else None
    counts = None
    groups = series.get("by_group") if isinstance(series.get("by_group"), dict) else None
    if groups:
        parsed = {}
        for grp, rec in groups.items():
            if isinstance(rec, dict) and isinstance(rec.get("count"), int):
                parsed[str(grp)] = rec["count"]
        if parsed:
            counts = parsed
    artifact_map = build.get("artifact_file_sha256")
    artifact_map = artifact_map if isinstance(artifact_map, dict) else {}
    return {
        "head": head, "clean": clean, "ci_run_id": run_id, "ci_workflow": workflow,
        "patch_count": counts, "artifact_file_sha256": artifact_map, "build_ok": build.get("ok"),
    }


def cmd_write(args):
    img = pathlib.Path(args.img)
    if not img.is_file():
        _fail(f"--img file not found: {img}")
    if img.stat().st_size == 0:
        _fail(f"--img file is empty: {img}")
    producer = (args.producer or "").strip()
    if not producer:
        _fail("--producer must be a non-empty name")

    recorded_at = args.now if args.now is not None else utc_now()
    if not ISO_UTC.match(recorded_at):
        _fail(f"--now must look like 2026-12-16T00:00:00Z, got: {recorded_at!r}")

    pack_args = {}
    if args.pack_args is not None:
        try:
            pack_args = json.loads(args.pack_args)
        except Exception as exc:  # noqa: BLE001
            _fail(f"--pack-args is not valid JSON: {exc}")
        if not isinstance(pack_args, dict):
            _fail("--pack-args must be a JSON object")

    repo = repo_info(args.repo) if args.repo else empty_repo()
    if args.repo and not repo["head"]:
        _fail(f"--repo {args.repo}: not a git worktree with a HEAD commit")

    artifact_dir = None
    if args.artifact_dir is not None:
        ad = pathlib.Path(args.artifact_dir)
        if not ad.is_dir():
            _fail(f"--artifact-dir not found: {ad}")
        artifact_dir = str(ad.resolve())

    manifest_path = None
    if args.manifest is not None:
        manifest_path = pathlib.Path(args.manifest)
        if not manifest_path.is_file():
            _fail(f"--manifest file not found: {manifest_path}")
    elif artifact_dir is not None:
        cand = pathlib.Path(artifact_dir) / "build-manifest.json"
        if cand.is_file():
            manifest_path = cand

    artifact = {
        "dir": artifact_dir,
        "manifest_path": None,
        "manifest_sha256": None,
        "manifest_head": None,
        "manifest_head_clean": None,
        "ci_run_id": None,
        "ci_workflow": None,
        "patch_count": None,
        "head_matches_repo": None,
        "allow_different_head": bool(args.allow_different_head),
    }
    if manifest_path is not None:
        raw, doc = read_manifest(manifest_path)
        facts = manifest_facts(doc)
        artifact["manifest_path"] = str(manifest_path.resolve())
        artifact["manifest_sha256"] = sha256_bytes(raw)
        artifact["manifest_head"] = facts["head"]
        artifact["manifest_head_clean"] = facts["clean"]
        artifact["ci_run_id"] = facts["ci_run_id"]
        artifact["ci_workflow"] = facts["ci_workflow"]
        artifact["patch_count"] = facts["patch_count"]
        if facts["head"] and repo["head"]:
            artifact["head_matches_repo"] = facts["head"] == repo["head"]
            if facts["head"] != repo["head"] and not args.allow_different_head:
                _fail(
                    "artifact build-manifest.json git.head "
                    f"{facts['head']} != repo HEAD {repo['head']}; refusing to record a pack "
                    "from an artifact built at a different commit (pass --allow-different-head "
                    "to acknowledge and record it)"
                )

    inputs = {}
    for key, dest, flag in INPUT_FLAGS:
        value = getattr(args, dest, None)
        if value is None:
            continue
        p = pathlib.Path(value)
        if not p.is_file():
            _fail(f"{flag} file not found: {p}")
        digest, size = hash_file(p)
        inputs[key] = {"path": str(p.resolve()), "sha256": digest, "bytes": size}

    firmware = None
    fw_dir_arg = getattr(args, "fw_dir", None)
    if fw_dir_arg is not None:
        fwd = pathlib.Path(fw_dir_arg)
        if not fwd.is_dir():
            _fail(f"--fw-dir not found: {fwd}")
        fw_files = {}
        for p in sorted(fwd.iterdir(), key=lambda x: x.name):
            if not p.is_file():
                continue
            if p.name.startswith(".") or p.name == "SHA256SUMS" or p.name.startswith("SHA256SUMS.") or p.name.endswith(".json"):
                continue
            digest, size = hash_file(p)
            fw_files[p.name] = {"path": str(p.resolve()), "sha256": digest, "bytes": size}
        if not fw_files:
            _fail(f"--fw-dir {fwd}: no firmware files found")
        firmware = {"dir": str(fwd.resolve()), "files": fw_files}

    gpu2 = None
    gpu2_dir_arg = getattr(args, "gpu2_dir", None)
    if gpu2_dir_arg is not None:
        g2d = pathlib.Path(gpu2_dir_arg)
        if not g2d.is_dir():
            _fail(f"--gpu2-dir not found: {g2d}")
        g2_files = {}
        for rel in (
            "HakiosMetal.bundle/HakiosMetal",
            "HakiosMetal.bundle/libvulkan_freedreno.dylib",
            "HakiosMetal.bundle/Info.plist",
            "AnnibaleMetal.bundle/AnnibaleMetal",
            "AnnibaleMetal.bundle/Info.plist",
            "libannibaleair.dylib",
        ):
            p = g2d / rel
            if p.is_file():
                digest, size = hash_file(p)
                g2_files[rel] = {"path": str(p.resolve()), "sha256": digest, "bytes": size}
        if not g2_files:
            _fail(f"--gpu2-dir {g2d}: Metal bundle files not found")
        gpu2 = {"dir": str(g2d.resolve()), "files": g2_files}

    shader_cache = None
    sc_dir_arg = getattr(args, "shader_cache_dir", None)
    if sc_dir_arg is not None:
        scd = pathlib.Path(sc_dir_arg)
        if not scd.is_dir():
            _fail(f"--shader-cache-dir not found: {scd}")
        sc_files = {}
        sc_total = 0
        for p in sorted(scd.rglob("*"), key=lambda x: x.relative_to(scd).as_posix()):
            if not p.is_file():
                continue
            rel = p.relative_to(scd).as_posix()
            if any(part.startswith(".") for part in p.relative_to(scd).parts):
                continue
            digest, size = hash_file(p)
            sc_files[rel] = {"path": str(p.resolve()), "sha256": digest, "bytes": size}
            sc_total += size
        if not sc_files:
            _fail(f"--shader-cache-dir {scd}: no cache files found")
        shader_cache = {"dir": str(scd.resolve()), "files": sc_files, "total_bytes": sc_total}

    img_sha, img_bytes = hash_file(img)
    record = {
        "schema": SCHEMA,
        "tool": TOOL,
        "recorded_at": recorded_at,
        "producer": producer,
        "boot_img": {
            "path": str(img.resolve()),
            "name": img.name,
            "sha256": img_sha,
            "bytes": img_bytes,
        },
        "inputs": inputs,
        "artifact": artifact,
        "repo": repo,
        "cmdline": args.cmdline,
        "pack_args": pack_args,
    }
    if firmware is not None:
        record["firmware"] = firmware
    if gpu2 is not None:
        record["gpu2"] = gpu2
    if shader_cache is not None:
        record["shader_cache"] = shader_cache
    sha_path = pathlib.Path(str(img) + ".sha256")
    rec_path = pathlib.Path(str(img) + ".build.json")
    body = (json.dumps(record, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
    atomic_write(sha_path, f"{img_sha}  {img.name}\n".encode("ascii"))
    atomic_write(rec_path, body)

    print(f"boot.img sha256: {img_sha}")
    print(f"boot.img bytes : {img_bytes}")
    print(f"build record   : {rec_path}")
    print(f"checksum file  : {sha_path}")
    if artifact["manifest_head"]:
        print(
            "manifest head  : "
            f"{artifact['manifest_head']} (ci_run_id={artifact['ci_run_id']}, "
            f"head_matches_repo={artifact['head_matches_repo']}, "
            f"allow_different_head={artifact['allow_different_head']})"
        )
    elif artifact_dir is not None:
        print("manifest head  : n/a (no build-manifest.json in artifact dir)")
    if firmware is not None:
        print(f"firmware files : {len(firmware['files'])} ({', '.join(sorted(firmware['files']))})")
    if gpu2 is not None:
        print(f"gpu2 files     : {len(gpu2['files'])} ({', '.join(sorted(gpu2['files']))})")
    if shader_cache is not None:
        print(f"shader cache   : {len(shader_cache['files'])} files, {shader_cache['total_bytes']} bytes")
    return 0


def verify_record(img_path, repo=None):
    """Return (checks, notes); checks is a list of (ok, message)."""
    checks = []
    notes = []

    def chk(cond, msg):
        ok = bool(cond)
        checks.append((ok, msg))
        return ok

    img = pathlib.Path(img_path)
    if not img.is_file():
        chk(False, f"image missing: {img}")
        return checks, notes
    actual, n = hash_file(img)
    chk(n > 0, f"boot.img sha256: {actual} ({n} bytes)")
    if n == 0:
        chk(False, "image is empty")

    # ---- <img>.sha256 -------------------------------------------------------
    sha_file = pathlib.Path(str(img) + ".sha256")
    if not sha_file.is_file():
        chk(False, f"missing {sha_file.name}")
    else:
        try:
            text = sha_file.read_bytes().decode("ascii")
        except UnicodeDecodeError:
            text = None
        parts = text.split("\n") if text is not None else []
        if text is None or not text.endswith("\n") or len(parts) != 2 or parts[1] != "":
            chk(False, f"{sha_file.name}: expected exactly one line '<64 lowercase hex>  {img.name}\\n'")
        else:
            m = re.match(r"^([0-9a-f]{64})  (.+)$", parts[0])
            if not m:
                chk(False, f"{sha_file.name}: not '<64 lowercase hex><2 spaces><name>'")
            elif m.group(2) != img.name:
                chk(False, f"{sha_file.name}: names {m.group(2)!r}, expected {img.name!r}")
            elif m.group(1) != actual:
                chk(False, f"{sha_file.name}: recorded {m.group(1)} != actual {actual}")
            else:
                chk(True, f"{sha_file.name} matches image ({m.group(1)[:16]}...)")

    # ---- <img>.build.json ---------------------------------------------------
    rec_file = pathlib.Path(str(img) + ".build.json")
    rec = None
    if not rec_file.is_file():
        chk(False, f"missing {rec_file.name}")
    else:
        try:
            rec = json.loads(rec_file.read_text(encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            chk(False, f"{rec_file.name}: invalid JSON ({exc})")
            rec = None
        if rec is not None and not isinstance(rec, dict):
            chk(False, f"{rec_file.name}: not a JSON object")
            rec = None

    if rec is not None:
        chk(rec.get("schema") == SCHEMA, "build.json schema == 1")
        chk(rec.get("tool") == TOOL, "build.json tool == pack_record.py")
        producer = rec.get("producer")
        chk(isinstance(producer, str) and bool(producer.strip()),
            f"build.json producer is set ({producer})")
        recorded_at = rec.get("recorded_at")
        chk(isinstance(recorded_at, str) and bool(ISO_UTC.match(recorded_at)),
            f"build.json recorded_at is UTC ISO ({recorded_at})")

        boot = rec.get("boot_img") if isinstance(rec.get("boot_img"), dict) else {}
        chk(isinstance(rec.get("boot_img"), dict), "build.json boot_img is an object")
        chk(boot.get("name") == img.name, f"build.json boot_img.name == {img.name}")
        chk(boot.get("sha256") == actual, "build.json boot_img.sha256 == image sha256")
        chk(boot.get("bytes") == n, "build.json boot_img.bytes == image bytes")
        if isinstance(boot.get("path"), str) and boot["path"]:
            if pathlib.Path(boot["path"]) != img.resolve():
                notes.append(f"boot_img.path in record is {boot['path']} (image now at {img.resolve()})")

        inputs = rec.get("inputs") if isinstance(rec.get("inputs"), dict) else {}
        chk(isinstance(rec.get("inputs"), dict), "build.json inputs is an object")
        for key, _dest, _flag in INPUT_FLAGS:
            if key not in inputs:
                continue
            ent = inputs[key]
            if (not isinstance(ent, dict) or not isinstance(ent.get("path"), str)
                    or not HEX64.match(str(ent.get("sha256", "")))
                    or not isinstance(ent.get("bytes"), int)):
                chk(False, f"inputs.{key}: malformed record entry")
                continue
            ip = pathlib.Path(ent["path"])
            if not ip.is_file():
                notes.append(f"inputs.{key}: {ip} not present (skipped)")
                continue
            isha, inb = hash_file(ip)
            chk(isha == ent["sha256"] and inb == ent["bytes"],
                f"inputs.{key} matches recorded sha256 ({ip.name})")

        for section in ("firmware", "gpu2", "shader_cache"):
            if section not in rec or rec[section] is None:
                continue
            sec = rec[section]
            files_map = sec.get("files") if isinstance(sec, dict) else None
            if not isinstance(sec, dict) or not isinstance(files_map, dict) or not files_map:
                chk(False, f"build.json {section}: malformed or empty section")
                continue
            for name, ent in sorted(files_map.items()):
                if (not isinstance(ent, dict) or not isinstance(ent.get("path"), str)
                        or not HEX64.match(str(ent.get("sha256", "")))
                        or not isinstance(ent.get("bytes"), int)):
                    chk(False, f"{section}.{name}: malformed record entry")
                    continue
                fp = pathlib.Path(ent["path"])
                if not fp.is_file():
                    notes.append(f"{section}.{name}: {fp} not present (skipped)")
                    continue
                fsha, fnb = hash_file(fp)
                chk(fsha == ent["sha256"] and fnb == ent["bytes"],
                    f"{section}.{name} matches recorded sha256 ({fp.name})")
            if section == "shader_cache" and isinstance(sec.get("total_bytes"), int):
                want_total = sum(e.get("bytes", 0) for e in files_map.values() if isinstance(e, dict))
                chk(sec["total_bytes"] == want_total, "shader_cache.total_bytes matches file bytes")

        # ---- artifact manifest cross-checks ---------------------------------
        art = rec.get("artifact") if isinstance(rec.get("artifact"), dict) else {}
        chk(isinstance(rec.get("artifact"), dict), "build.json artifact is an object")
        adir = art.get("dir") if isinstance(art.get("dir"), str) else None
        mpath = art.get("manifest_path") if isinstance(art.get("manifest_path"), str) else None
        msq = art.get("manifest_sha256")
        mhead = art.get("manifest_head")
        mp = None
        if mpath:
            mp = pathlib.Path(mpath)
            if not mp.is_file() and adir and (pathlib.Path(adir) / "build-manifest.json").is_file():
                mp = pathlib.Path(adir) / "build-manifest.json"
                notes.append(f"artifact manifest found at {mp} (recorded path {mpath} is gone)")
            if not mp.is_file():
                notes.append(f"artifact manifest not present at {mpath} (manifest cross-checks skipped)")
                mp = None
        if mp is not None:
            if msq is None:
                notes.append("manifest exists now but record has no manifest_sha256 (cross-checks skipped)")
            else:
                mraw = mp.read_bytes()
                msha = sha256_bytes(mraw)
                chk(msha == msq, "artifact manifest sha256 matches record")
                try:
                    mdoc = json.loads(mraw.decode("utf-8"))
                except Exception:  # noqa: BLE001
                    mdoc = {}
                    chk(False, "artifact build-manifest.json is not valid JSON")
                if isinstance(mdoc, dict) and mdoc:
                    facts = manifest_facts(mdoc)
                    if mhead:
                        chk(facts["head"] == mhead,
                            "artifact manifest git.head matches record manifest_head")
                    if art.get("ci_run_id"):
                        chk(facts["ci_run_id"] == str(art["ci_run_id"]),
                            "artifact manifest ci_run_id matches record")
                    amap = facts["artifact_file_sha256"]
                    adir_res = None
                    if adir:
                        try:
                            adir_res = pathlib.Path(adir).resolve()
                        except OSError:
                            adir_res = None
                    for key, _dest, _flag in INPUT_FLAGS:
                        ent = inputs.get(key)
                        if not isinstance(ent, dict) or not isinstance(ent.get("path"), str):
                            continue
                        ip = pathlib.Path(ent["path"])
                        rel = None
                        if adir_res is not None:
                            try:
                                cand = ip.resolve().relative_to(adir_res).as_posix()
                                if cand in amap:
                                    rel = cand
                            except (ValueError, OSError):
                                pass
                        if rel is None:
                            for k in amap:
                                if pathlib.PurePosixPath(k).name == ip.name:
                                    rel = k
                                    break
                        if rel is None:
                            continue  # local-only input (e.g. generated ramdisk), not an artifact file
                        ent_want = (amap.get(rel) or {}).get("sha256") if isinstance(amap.get(rel), dict) else None
                        chk(ent_want == ent.get("sha256"),
                            f"inputs.{key} matches artifact manifest '{rel}' sha256")
        elif not mpath:
            notes.append("record was written without artifact manifest (provenance = inputs/sha only)")

        # ---- repo head freshness --------------------------------------------
        rep = rec.get("repo") if isinstance(rec.get("repo"), dict) else {}
        chk(isinstance(rec.get("repo"), dict), "build.json repo is an object")
        if repo is not None:
            cur = repo_info(repo)
            if not cur["head"]:
                chk(False, f"--repo {repo}: not a git worktree with a HEAD commit")
            elif not rep.get("head"):
                notes.append("record has no repo.head (written without --repo); --repo check skipped")
            elif cur["head"] != rep["head"]:
                chk(False,
                    f"repo HEAD matches record (record {str(rep['head'])[:12]} != current {cur['head'][:12]}; record is stale)")
            else:
                chk(True, f"repo HEAD matches record ({rep['head'][:12]})")
    return checks, notes


def emit(checks, notes, gates):
    failed = sum(1 for ok, _msg in checks if not ok)
    if gates:
        for ok, msg in checks:
            print(("ok " if ok else "fail ") + msg)
    else:
        for ok, msg in checks:
            print(("  ok   " if ok else "  FAIL ") + msg)
        for note in notes:
            print("  note " + note)
        print(f"== pack record: {'PASS' if failed == 0 else f'{failed} FAILED'} ==")
    return 1 if failed else 0


def cmd_verify(args):
    checks, notes = verify_record(args.img, args.repo)
    return emit(checks, notes, getattr(args, "gates", False))


# --------------------------------------------------------------------------- selftest
def cmd_selftest():
    passed = 0
    failed = 0

    def expect(label, cond):
        nonlocal passed, failed
        if cond:
            passed += 1
            print(f"  PASS {label}")
        else:
            failed += 1
            print(f"  FAIL {label}")

    def all_ok(checks):
        return bool(checks) and all(ok for ok, _ in checks)

    def fail_msg(checks):
        return "; ".join(msg for ok, msg in checks if not ok)

    def copy_img(dst, src):
        dst.mkdir(parents=True, exist_ok=True)
        for suffix in ("", ".sha256", ".build.json"):
            s = pathlib.Path(str(src) + suffix)
            (dst / (src.name + suffix)).write_bytes(s.read_bytes())
        return dst / src.name

    with tempfile.TemporaryDirectory(prefix="pack_record_selftest_") as td:
        root = pathlib.Path(td)

        # --- git repo for head checks ---
        repo = root / "repo"
        repo.mkdir()
        have_git = True
        try:
            subprocess.run(["git", "init", "-q", str(repo)], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=selftest",
                            "-c", "user.email=selftest@local", "commit", "-q", "--allow-empty",
                            "-m", "one"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            head = git_out(repo, "rev-parse", "HEAD")
            if not head:
                raise RuntimeError("no HEAD")
        except Exception as exc:  # noqa: BLE001
            have_git = False
            head = "0" * 40
            print(f"  SKIP git-based cases (git unavailable: {exc})")

        # --- fixture artifact + manifest ---
        art = root / "artifact"
        (art / "darwin26-arm64e").mkdir(parents=True)
        files = {
            "mach.development.bcm2837": b"FAKEKERNEL" * 64 + bytes(range(256)),
            "loader.efi": b"MZ" + b"L" * 300,
            "OpenDuet.bin": b"D" * 4096,
            "launchd": b"\xcf\xfa\xed\xfe" + b"LAUNCHD" * 8,
            "root.img": b"R" * 8192,
        }
        for name, data in files.items():
            (art / name).write_bytes(data)
        amap = {name: {"sha256": sha256_bytes(data), "bytes": len(data)}
                for name, data in files.items()}
        manifest = {
            "schema": 1,
            "generated_at": "2026-12-16T00:00:00Z",
            "tool": "scripts/build_manifest.py",
            "git": {"head": head, "worktree_clean": True},
            "patch_series": {"by_group": {"kernel": {"count": 74}, "opencore": {"count": 7}}},
            "build": {"ok": True, "ci_run_id": "123456", "ci_workflow": "kernel",
                      "artifact_file_sha256": amap, "artifacts": {}},
        }
        manifest_path = art / "build-manifest.json"
        manifest_bytes = (json.dumps(manifest, indent=1) + "\n").encode("utf-8")
        manifest_path.write_bytes(manifest_bytes)

        img = root / "out" / "boot.img"
        img.parent.mkdir()
        img.write_bytes(b"FAKEBOOTIMG" * 512)
        identity = root / "identity.bin"
        identity.write_bytes(b"IDNT" * 64)

        def write_args(**over):
            base = dict(
                img=str(img), producer="selftest", artifact_dir=str(art),
                manifest=str(manifest_path), kernel=str(art / "mach.development.bcm2837"),
                loader=str(art / "loader.efi"), openduet=str(art / "OpenDuet.bin"),
                launchd=str(art / "launchd"), root=str(art / "root.img"),
                identity=str(identity), cmdline="metal=0 cs35l43=5", repo=str(repo) if have_git else None,
                pack_args='{"metal_mode": 0, "fb_console_keep": 0}', allow_different_head=False,
                now="2026-12-16T00:00:00Z",
            )
            base.update(over)
            return argparse.Namespace(**base)

        # 1. positive write
        try:
            rc = cmd_write(write_args())
            expect("write returns 0", rc == 0)
        except RecordError as exc:
            expect(f"write returns 0 (got error: {exc})", False)
        sha_text = (root / "out" / "boot.img.sha256").read_text(encoding="ascii") if (root / "out" / "boot.img.sha256").is_file() else ""
        expect("boot.img.sha256 has '<64hex>  boot.img\\n'",
               sha_text == f"{sha256_bytes(img.read_bytes())}  boot.img\n")
        rec = {}
        if (root / "out" / "boot.img.build.json").is_file():
            rec = json.loads((root / "out" / "boot.img.build.json").read_text(encoding="utf-8"))
        expect("build.json schema/tool/producer",
               rec.get("schema") == 1 and rec.get("tool") == "pack_record.py" and rec.get("producer") == "selftest")
        expect("boot_img sha256/bytes/name recorded",
               rec.get("boot_img", {}).get("sha256") == sha256_bytes(img.read_bytes())
               and rec.get("boot_img", {}).get("bytes") == img.stat().st_size
               and rec.get("boot_img", {}).get("name") == "boot.img")
        expect("all six inputs recorded",
               sorted(rec.get("inputs", {}).keys()) == ["identity", "kernel", "launchd", "loader", "open_det", "root_img"])
        art_rec = rec.get("artifact", {})
        expect("artifact manifest facts recorded",
               art_rec.get("manifest_sha256") == sha256_bytes(manifest_bytes)
               and art_rec.get("manifest_head") == head
               and art_rec.get("manifest_head_clean") is True
               and art_rec.get("ci_run_id") == "123456"
               and art_rec.get("ci_workflow") == "kernel"
               and art_rec.get("patch_count") == {"kernel": 74, "opencore": 7}
               and art_rec.get("allow_different_head") is False)
        if have_git:
            expect("head_matches_repo is True on clean tree", art_rec.get("head_matches_repo") is True)
            expect("repo head/branch/worktree_clean recorded",
                   rec.get("repo", {}).get("head") == head
                   and rec.get("repo", {}).get("worktree_clean") is True)
        expect("deterministic JSON (sorted keys, trailing LF)",
               (root / "out" / "boot.img.build.json").read_bytes()
               == (json.dumps(rec, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8"))

        # 2. positive verify
        checks, _notes = verify_record(str(img), str(repo) if have_git else None)
        expect("verify passes on clean record", all_ok(checks))

        # 3. negative: corrupt image byte
        d = root / "neg_corrupt"
        cimg = copy_img(d, img)
        raw = bytearray(cimg.read_bytes())
        raw[-1] ^= 0xFF
        cimg.write_bytes(bytes(raw))
        checks, _ = verify_record(str(cimg), None)
        expect("verify fails on corrupted image byte", not all_ok(checks) and "sha256" in fail_msg(checks))
        # 4. negative: missing .sha256
        d = root / "neg_nosha"
        cimg = copy_img(d, img)
        (d / "boot.img.sha256").unlink()
        checks, _ = verify_record(str(cimg), None)
        expect("verify fails on missing .sha256", not all_ok(checks) and "missing boot.img.sha256" in fail_msg(checks))
        # 5. negative: wrong .sha256
        d = root / "neg_badsha"
        cimg = copy_img(d, img)
        (d / "boot.img.sha256").write_text(f"{'0' * 64}  boot.img\n", encoding="ascii")
        checks, _ = verify_record(str(cimg), None)
        expect("verify fails on wrong .sha256", not all_ok(checks) and "boot.img.sha256:" in fail_msg(checks))
        # 6. negative: .sha256 naming another file
        d = root / "neg_sha_name"
        cimg = copy_img(d, img)
        (d / "boot.img.sha256").write_text(f"{sha256_bytes(cimg.read_bytes())}  other.img\n", encoding="ascii")
        checks, _ = verify_record(str(cimg), None)
        expect("verify fails when .sha256 names another file", not all_ok(checks))
        # 7. negative: edited manifest artifact hash
        saved_manifest = manifest_path.read_bytes()
        tampered = json.loads(saved_manifest.decode("utf-8"))
        tampered["build"]["artifact_file_sha256"]["mach.development.bcm2837"]["sha256"] = "0" * 64
        manifest_path.write_bytes((json.dumps(tampered, indent=1) + "\n").encode("utf-8"))
        checks, _ = verify_record(str(img), None)
        expect("verify fails on edited manifest artifact hash",
               not all_ok(checks) and "manifest sha256" in fail_msg(checks)
               and "matches artifact manifest" in fail_msg(checks))
        manifest_path.write_bytes(saved_manifest)
        # 7b. edited manifest whose new sha256 was patched into the record -> input cross-check must fail
        d = root / "neg_manifest_cross"
        cimg = copy_img(d, img)
        manifest_path.write_bytes((json.dumps(tampered, indent=1) + "\n").encode("utf-8"))
        crec_path = d / "boot.img.build.json"
        crec = json.loads(crec_path.read_text(encoding="utf-8"))
        crec["artifact"]["manifest_sha256"] = sha256_bytes(manifest_path.read_bytes())
        crec["artifact"]["manifest_path"] = str(manifest_path)
        crec_path.write_text(json.dumps(crec, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        checks, _ = verify_record(str(cimg), None)
        expect("verify fails when record input disagrees with manifest hash",
               not all_ok(checks) and "matches artifact manifest" in fail_msg(checks))
        manifest_path.write_bytes(saved_manifest)
        # 8. negative: tampered artifact input file
        kpath = art / "mach.development.bcm2837"
        kdata = kpath.read_bytes()
        kpath.write_bytes(kdata + b"X")
        checks, _ = verify_record(str(img), None)
        expect("verify fails on tampered input file",
               not all_ok(checks) and "inputs.kernel" in fail_msg(checks))
        kpath.write_bytes(kdata)
        # 9. negative: missing input file is only a note
        kpath.unlink()
        checks, notes = verify_record(str(img), None)
        expect("missing input file is a note, not a failure",
               all_ok(checks) and any("inputs.kernel" in n for n in notes))
        kpath.write_bytes(kdata)
        # 10. negative: stale repo head
        if have_git:
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=selftest",
                            "-c", "user.email=selftest@local", "commit", "-q", "--allow-empty",
                            "-m", "two"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            checks, _ = verify_record(str(img), str(repo))
            expect("verify fails when repo HEAD moved past record", not all_ok(checks) and "repo HEAD" in fail_msg(checks))
            # 11. write with mismatching head: refused by default, allowed with the flag
            img2 = root / "out" / "boot2.img"
            img2.write_bytes(b"SECONDIMG" * 256)
            refused = False
            try:
                cmd_write(write_args(img=str(img2)))
            except RecordError as exc:
                refused = "allow-different-head" in str(exc)
            expect("write refuses manifest head != repo HEAD without --allow-different-head", refused)
            ok_write = True
            try:
                cmd_write(write_args(img=str(img2), allow_different_head=True))
            except RecordError:
                ok_write = False
            r2 = json.loads((root / "out" / "boot2.img.build.json").read_text(encoding="utf-8")) if ok_write else {}
            expect("write records head mismatch when --allow-different-head is passed",
                   ok_write and r2.get("artifact", {}).get("head_matches_repo") is False
                   and r2.get("artifact", {}).get("allow_different_head") is True)
            checks, _ = verify_record(str(img2), str(repo))
            expect("verify accepts record whose repo.head == current HEAD", all_ok(checks))
        else:
            print("  SKIP repo-head negative cases (no git)")

        # 12. firmware & gpu2 provenance recording and verification
        fw_dir = root / "fw"
        fw_dir.mkdir()
        (fw_dir / "gen80000_zap.mbn").write_bytes(b"\x7fELF\x01\x01" + b"\x00" * 4096)
        (fw_dir / "gen80000_gmu.bin").write_bytes(b"\x00\x00\x00\x00" + b"G" * 4096)
        (fw_dir / "SHA256SUMS").write_text("# ignored metadata\n", encoding="utf-8")
        g2_dir = root / "gpu2"
        (g2_dir / "HakiosMetal.bundle").mkdir(parents=True)
        (g2_dir / "HakiosMetal.bundle" / "HakiosMetal").write_bytes(b"\xcf\xfa\xed\xfe" + b"M" * 64)
        img3 = root / "out" / "boot3.img"
        img3.write_bytes(b"THIRDIMG" * 256)
        rc3 = cmd_write(write_args(img=str(img3), allow_different_head=True, fw_dir=str(fw_dir), gpu2_dir=str(g2_dir)))
        r3 = json.loads((root / "out" / "boot3.img.build.json").read_text(encoding="utf-8")) if rc3 == 0 else {}
        expect("firmware & gpu2 recorded (excluding SHA256SUMS)",
               rc3 == 0 and sorted((r3.get("firmware") or {}).get("files", {}).keys()) == ["gen80000_gmu.bin", "gen80000_zap.mbn"]
               and "HakiosMetal.bundle/HakiosMetal" in (r3.get("gpu2") or {}).get("files", {}))
        checks, _ = verify_record(str(img3), str(repo) if have_git else None)
        expect("verify passes with firmware & gpu2 present", all_ok(checks))
        (fw_dir / "gen80000_zap.mbn").write_bytes(b"TAMPERED")
        checks, _ = verify_record(str(img3), str(repo) if have_git else None)
        expect("verify fails on tampered firmware file", not all_ok(checks) and "firmware.gen80000_zap.mbn" in fail_msg(checks))
        (fw_dir / "gen80000_zap.mbn").unlink()
        checks, notes = verify_record(str(img3), str(repo) if have_git else None)
        expect("cleaned temp firmware is a note, not a failure",
               all_ok(checks) and any("firmware.gen80000_zap.mbn" in n for n in notes))

        # 13. AnnibaleMetal shader cache provenance (nested dirs, total_bytes, tamper)
        sc_dir = root / "shader-cache"
        (sc_dir / "annibale-pipeharvest").mkdir(parents=True)
        harvest = sc_dir / "annibale-pipeharvest" / "backboardd.harvest"
        harvest.write_bytes(b"ANNHARV1" + b"\x00" * 64)
        (sc_dir / "annibale-ir3cache" / "UUID").mkdir(parents=True)
        (sc_dir / "annibale-ir3cache" / "UUID" / "index").write_bytes(b"INDEX")
        img4 = root / "out" / "boot4.img"
        img4.write_bytes(b"FOURTHIMG" * 256)
        rc4 = cmd_write(write_args(img=str(img4), allow_different_head=True, shader_cache_dir=str(sc_dir)))
        r4 = json.loads((root / "out" / "boot4.img.build.json").read_text(encoding="utf-8")) if rc4 == 0 else {}
        expect("shader cache recorded (nested files, total_bytes)",
               rc4 == 0
               and sorted((r4.get("shader_cache") or {}).get("files", {}).keys())
               == ["annibale-ir3cache/UUID/index", "annibale-pipeharvest/backboardd.harvest"]
               and (r4.get("shader_cache") or {}).get("total_bytes") == 77)
        checks, _ = verify_record(str(img4), str(repo) if have_git else None)
        expect("verify passes with shader cache present", all_ok(checks))
        harvest.write_bytes(b"TAMPERED")
        checks, _ = verify_record(str(img4), str(repo) if have_git else None)
        expect("verify fails on tampered shader cache file",
               not all_ok(checks) and "shader_cache.annibale-pipeharvest/backboardd.harvest" in fail_msg(checks))
        harvest.unlink()
        checks, notes = verify_record(str(img4), str(repo) if have_git else None)
        expect("missing shader cache file is a note, not a failure",
               all_ok(checks) and any("shader_cache.annibale-pipeharvest/backboardd.harvest" in n for n in notes))

    print(f"== pack_record.py selftest: {passed} passed, {failed} failed ==")
    return 0 if failed == 0 else 1


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="pack_record.py",
        description="Record / verify boot.img provenance sidecars (<img>.sha256, <img>.build.json).",
    )
    sub = ap.add_subparsers(dest="cmd", required=True)

    w = sub.add_parser("write", help="write <img>.sha256 and <img>.build.json next to the packed image")
    w.add_argument("--img", required=True, help="packed boot.img file")
    w.add_argument("--producer", required=True, help="script that produced the image (e.g. pack-darwin26-boot.sh)")
    w.add_argument("--artifact-dir", default=None, help="CI artifact directory the inputs came from")
    w.add_argument("--manifest", default=None, help="build-manifest.json (default: <artifact-dir>/build-manifest.json if present)")
    w.add_argument("--kernel", default=None, help="kernel image (mach.development.bcm2837)")
    w.add_argument("--loader", default=None, help="loader.efi")
    w.add_argument("--openduet", default=None, help="OpenDuet.bin")
    w.add_argument("--launchd", default=None, help="OpenLaunchd launchd binary")
    w.add_argument("--root", default=None, help="ramdisk image (root.img or the generated darwin26 ramdisk)")
    w.add_argument("--identity", default=None, help="target product's IDNT identity blob (from its own IPSW)")
    w.add_argument("--fw-dir", default=None, help="firmware directory staged into /fw and /fw-gpu (records file hashes)")
    w.add_argument("--gpu2-dir", default=None, help="GPU2 bundle directory staged via --gpu2-dir (records bundle hashes)")
    w.add_argument("--shader-cache-dir", default=None,
                   help="AnnibaleMetal shader cache directory staged into the image (records file hashes)")
    w.add_argument("--cmdline", default=None, help="kernel cmdline baked into the image")
    w.add_argument("--repo", default=None, help="git worktree the pack was made from")
    w.add_argument("--pack-args", default=None, help="JSON object of packer options")
    w.add_argument("--allow-different-head", action="store_true",
                   help="acknowledge manifest git.head != repo HEAD and record it")
    w.add_argument("--now", default=None, help="override recorded_at (UTC ISO, e.g. 2026-12-16T00:00:00Z)")

    v = sub.add_parser("verify", help="verify <img>.sha256, <img>.build.json and recorded inputs")
    v.add_argument("--img", required=True, help="boot.img file")
    v.add_argument("--repo", default=None, help="git worktree that must still be at the recorded HEAD")
    v.add_argument("--gates", action="store_true", help="print 'ok <msg>' / 'fail <msg>' lines for verify-build-gates.sh")

    sub.add_parser("selftest", help="run positive/negative self-test in a temp directory")

    args = ap.parse_args(argv)
    try:
        if args.cmd == "write":
            return cmd_write(args)
        if args.cmd == "verify":
            return cmd_verify(args)
        if args.cmd == "selftest":
            return cmd_selftest()
    except RecordError as exc:
        print(f"pack_record.py: {exc}", file=sys.stderr)
        return 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
