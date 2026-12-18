#!/usr/bin/env bash
# Collect AnnibaleMetal shader caches from a pulled /private/var/db (K90 or haotian) into
# work/haotian-shader-cache, for pack-darwin26-boot.sh --shader-cache-dir (a12.8).
#
#   scripts/collect-annibale-cache.sh --from /path/to/private/var/db [--out DIR]
#
# The four cache directories K90 keeps there (userland/var.skel.extra):
#   annibale-pipeharvest  per-process *.harvest pipeline inputs (prewarm replay)
#   annibale-aircache     *.air bitcode of specialised functions
#   annibale-ir3cache     <lib UUID>/mesa_shader_cache (Mesa ir3 disk cache)
#   annibale-nircache     NIR cache
# Only the directories that exist are copied. .harvest files must start with the ANNHARV
# magic and .air files must be non-empty. A SHA256SUMS file is written next to the output
# directory (not inside it, so the image staging does not hash it as a cache file).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
FROM=""
OUT="$ROOT/work/haotian-shader-cache"

usage() {
	cat <<'EOF'
Usage: scripts/collect-annibale-cache.sh --from DIR [--out DIR]

  --from DIR   A directory holding annibale-pipeharvest/, annibale-aircache/,
               annibale-ir3cache/ and/or annibale-nircache/ (e.g. a pulled /private/var/db)
  --out DIR    Output directory (default: work/haotian-shader-cache; must be absent or empty)
  -h, --help   Show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--from) [ $# -ge 2 ] || { echo "collect-annibale-cache.sh: --from requires a value" >&2; exit 2; }; FROM="$2"; shift 2 ;;
		--out) [ $# -ge 2 ] || { echo "collect-annibale-cache.sh: --out requires a value" >&2; exit 2; }; OUT="$2"; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "collect-annibale-cache.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

[ -n "$FROM" ] || { echo "collect-annibale-cache.sh: --from DIR is required" >&2; usage >&2; exit 2; }
[ -d "$FROM" ] || { echo "collect-annibale-cache.sh: --from directory not found: $FROM" >&2; exit 2; }
PY=$(command -v python3 || command -v python || true)
[ -n "$PY" ] || { echo "collect-annibale-cache.sh: python3 is required" >&2; exit 1; }

"$PY" - "$FROM" "$OUT" <<'PY'
import hashlib, os, pathlib, shutil, sys

src = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2])
names = ("annibale-pipeharvest", "annibale-aircache", "annibale-ir3cache", "annibale-nircache")
found = [n for n in names if (src / n).is_dir()]
if not found:
    sys.exit("collect-annibale-cache.sh: %s has none of %s" % (src, ", ".join(names)))
if out.exists() and any(out.iterdir()):
    sys.exit("collect-annibale-cache.sh: %s exists and is not empty; remove it first" % out)
out.mkdir(parents=True, exist_ok=True)

manifest = []
total = 0
for n in found:
    sd = src / n
    for cur, dnames, fnames in os.walk(sd):
        dnames.sort()
        fnames.sort()
        rel_cur = pathlib.Path(cur).relative_to(sd)
        for f in fnames:
            if f.startswith("."):
                continue
            p = pathlib.Path(cur) / f
            if not p.is_file() or p.is_symlink():
                continue
            head = p.open("rb").read(8)
            if f.endswith(".harvest") and not head.startswith(b"ANNHARV"):
                sys.exit("collect-annibale-cache.sh: %s is not a harvest file (magic %r)" % (p, head))
            if f.endswith(".air") and p.stat().st_size == 0:
                sys.exit("collect-annibale-cache.sh: empty AIR cache file %s" % p)
            rel = (rel_cur / f).as_posix() if str(rel_cur) != "." else f
            dst = out / n / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(p, dst)
            digest = hashlib.sha256(dst.read_bytes()).hexdigest()
            manifest.append("%s  %s/%s" % (digest, n, rel))
            total += dst.stat().st_size

if not manifest:
    sys.exit("collect-annibale-cache.sh: no cache files under %s" % ", ".join(found))
sums = out.parent / (out.name + ".SHA256SUMS")
sums.write_text("\n".join(manifest) + "\n", encoding="utf-8")
print("collected %d files, %d bytes from %s into %s" % (len(manifest), total, ", ".join(found), out))
print("manifest: %s" % sums)
PY
