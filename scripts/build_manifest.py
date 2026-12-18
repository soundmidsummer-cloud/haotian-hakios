#!/usr/bin/env python3
"""Generate / verify build-manifest.json for haotian-hakios.

Two modes:
  (no flags)        emit the manifest (source state + optional build/artifact facts) to stdout
  --check FILE      verify that FILE's *source* section still describes this checkout
  --numbering       only validate the patch series (contiguous numbers, no duplicates) and exit

Every value comes from the checkout or from explicit --xnu-version/--artifact flags; nothing is
guessed. CI passes the real toolchain strings and artifact paths after the build; locally the
"build" block is null and the manifest only describes the source state.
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

ROOT = pathlib.Path(__file__).resolve().parent.parent
PATCH_NUMBER_RE = re.compile(r'^(kernel|opencore)-(\d{4})-.*\.patch$')
SERIES_DIRS = ('kernel', 'opencore')          # only top-level patches/<group>-NNNN-*.patch are in the series
OUT_OF_SERIES_PREFIXES = ('gpu2/', 'annibale/', 'archived-experiments/', 'legacy-haotian/')
# kernel-0005 (recount_track_cpu_kind UAF, H-91) was merged into upstream hakios-xnu-kernel@0bec4f51 /
# f6255b62 and deliberately removed from the series (DECISIONS.md D-14).  Its number is never reused.
ALLOWED_GAPS = {('kernel', 5)}


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def git(*args, cwd=ROOT, check=False):
    p = subprocess.run(['git', '-C', str(cwd)] + list(args), capture_output=True, text=True,
                       encoding='utf-8', errors='replace')
    if check and p.returncode != 0:
        raise SystemExit(f'git {" ".join(args)} failed: {p.stderr.strip()}')
    return p.stdout.strip() if p.returncode == 0 else None


def parse_lock(path):
    entries, cur = {}, None
    for raw in path.read_text(encoding='utf-8').splitlines():
        line = raw.strip()
        if not line or line.startswith('#'):
            continue
        if line.startswith('[') and line.endswith(']'):
            cur = line[1:-1].strip()
            entries[cur] = {}
        elif '=' in line and cur:
            k, v = line.split('=', 1)
            entries[cur][k.strip()] = v.strip()
    return entries


def patch_series(root):
    pdir = root / 'patches'
    items, problems = [], []
    for group in SERIES_DIRS:
        files = sorted(pdir.glob(f'{group}-*.patch'))
        seen = {}
        for f in files:
            m = PATCH_NUMBER_RE.match(f.name)
            if not m:
                problems.append(f'{f.name}: name does not match {group}-NNNN-<slug>.patch')
                continue
            n = int(m.group(2))
            if n in seen:
                problems.append(f'duplicate {group} patch number {n:04d}: {seen[n]} and {f.name}')
            seen[n] = f.name
            items.append({'file': f'patches/{f.name}', 'group': group, 'number': n,
                          'sha256': sha256_file(f), 'bytes': f.stat().st_size})
        if seen:
            want = set(range(1, max(seen) + 1))
            gaps = sorted(n for n in (want - set(seen)) if (group, n) not in ALLOWED_GAPS)
            if gaps:
                problems.append(f'{group}: missing patch number(s): ' + ', '.join(f'{g:04d}' for g in gaps))
    out_of_series = []
    if pdir.is_dir():
        for sub in sorted(d for d in pdir.iterdir() if d.is_dir()):
            out_of_series.append(f'patches/{sub.name}/')
        allowed = {f'patches/{p}' for p in OUT_OF_SERIES_PREFIXES}
        for d in out_of_series:
            if d not in allowed:
                problems.append(f'{d}: directory not listed as out-of-series in build_manifest.py')
    return items, out_of_series, problems


def git_state(root):
    head = git('rev-parse', 'HEAD', cwd=root)
    branch = git('rev-parse', '--abbrev-ref', 'HEAD', cwd=root)
    status = git('status', '--porcelain', cwd=root) or ''
    sub = git('submodule', 'status', cwd=root) or ''
    return {
        'branch': branch,
        'head': head,
        'head_subject': git('log', '-1', '--format=%s', cwd=root),
        'head_date': git('log', '-1', '--format=%cI', cwd=root),
        'worktree_clean': status == '',
        'worktree_changes': [l for l in status.splitlines() if l] if status else [],
        'submodules': [l for l in sub.splitlines() if l],   # none in this repository as of this schema
    }


def source_state(root):
    lock = root / 'upstream.lock'
    items, out_of_series, problems = patch_series(root)
    by_group = {}
    for it in items:
        by_group.setdefault(it['group'], []).append(it['number'])
    return {
        'git': git_state(root),
        'upstream_lock': {
            'file': 'upstream.lock',
            'sha256': sha256_file(lock) if lock.is_file() else None,
            'entries': parse_lock(lock) if lock.is_file() else {},
        },
        'patch_series': {
            'count': len(items),
            'by_group': {g: {'count': len(v), 'first': min(v), 'last': max(v)} for g, v in by_group.items()},
            'patches': items,
            'out_of_series': out_of_series,
            'problems': problems,
        },
    }


def dir_hashes(path):
    files = {}
    for p in sorted(pathlib.Path(path).rglob('*')):
        if p.is_file():
            files[p.relative_to(path).as_posix()] = {'sha256': sha256_file(p), 'bytes': p.stat().st_size}
    return files


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--repo', default=str(ROOT))
    ap.add_argument('--check', metavar='FILE')
    ap.add_argument('--numbering', action='store_true')
    ap.add_argument('--out', metavar='FILE')
    g = ap.add_argument_group('build facts (CI only)')
    g.add_argument('--xnu-version')
    g.add_argument('--xnu-arch')
    g.add_argument('--compiler')
    g.add_argument('--sdk')
    g.add_argument('--config')
    g.add_argument('--command')
    g.add_argument('--build-ok', choices=('0', '1'))
    g.add_argument('--ci-run-id')
    g.add_argument('--ci-workflow')
    g.add_argument('--artifact', action='append', default=[], metavar='NAME=PATH')
    g.add_argument('--artifacts-dir')
    args = ap.parse_args()
    root = pathlib.Path(args.repo).resolve()

    items, out_of_series, problems = patch_series(root)
    if args.numbering:
        for p in problems:
            print('build-manifest: ' + p, file=sys.stderr)
        if not problems:
            print(f'patch series ok: {len(items)} patches')
        return 1 if problems else 0

    src = source_state(root)
    if args.check:
        old = json.loads(pathlib.Path(args.check).read_text(encoding='utf-8'))
        bad = 0
        for key in ('git', 'upstream_lock', 'patch_series'):
            a, b = old.get(key), src.get(key)
            if key == 'git' and isinstance(a, dict) and isinstance(b, dict):
                # worktree cleanliness may legitimately differ between build time and check time
                a = {k: v for k, v in a.items() if k not in ('worktree_clean', 'worktree_changes')}
                b = {k: v for k, v in b.items() if k not in ('worktree_clean', 'worktree_changes')}
            if a != b:
                print(f'build-manifest: {key} differs from {args.check}', file=sys.stderr)
                bad += 1
        if bad == 0:
            print(f'build-manifest: {args.check} source state matches HEAD {src["git"]["head"][:12]}')
        return 1 if bad else 0

    manifest = {
        'schema': 1,
        'generated_at': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        'tool': 'scripts/build_manifest.py',
    }
    manifest.update(src)

    build = None
    if any([args.xnu_version, args.xnu_arch, args.compiler, args.sdk, args.config,
            args.command, args.build_ok, args.ci_run_id, args.artifact, args.artifacts_dir]):
        build = {
            'ok': None if args.build_ok is None else args.build_ok == '1',
            'ci_run_id': args.ci_run_id,
            'ci_workflow': args.ci_workflow,
            'command': args.command,
            'xnu_version': args.xnu_version,
            'xnu_arch': args.xnu_arch,
            'compiler': args.compiler,
            'sdk': args.sdk,
            'config': args.config,
            'artifacts': {},
            'artifact_file_sha256': {},
            'darwin26_arm64e_sha256': {},
        }
        for spec in args.artifact:
            name, _, path = spec.partition('=')
            p = pathlib.Path(path)
            build['artifacts'][name] = {'path': name, 'sha256': sha256_file(p), 'bytes': p.stat().st_size} if p.is_file() else None
        if args.artifacts_dir:
            adir = pathlib.Path(args.artifacts_dir)
            for p in sorted(adir.rglob('*')):
                if p.is_file():
                    build['artifact_file_sha256'][p.relative_to(adir).as_posix()] = {
                        'sha256': sha256_file(p), 'bytes': p.stat().st_size}
            if (adir / 'darwin26-arm64e').is_dir():
                build['darwin26_arm64e_sha256'] = dir_hashes(adir / 'darwin26-arm64e')
    manifest['build'] = build

    text = json.dumps(manifest, indent=2, ensure_ascii=False) + '\n'
    if args.out:
        pathlib.Path(args.out).write_text(text, encoding='utf-8', newline='\n')
        print(f'build-manifest: wrote {args.out} (patches={len(items)}, clean={manifest["git"]["worktree_clean"]})')
    else:
        sys.stdout.write(text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
