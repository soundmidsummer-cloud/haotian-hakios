#!/usr/bin/env bash
# Thin wrapper around scripts/build_manifest.py (finds a python3 on Linux / macOS / Git-Bash).
#   scripts/build-manifest.sh                       # source-state manifest to stdout
#   scripts/build-manifest.sh --out build-manifest.json
#   scripts/build-manifest.sh --check build-manifest.json
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
for py in python3 python; do
	if command -v "$py" >/dev/null 2>&1 && "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>/dev/null; then
		exec "$py" "$ROOT/scripts/build_manifest.py" --repo "$ROOT" "$@"
	fi
done
echo "build-manifest.sh: no python3 (>=3.8) found" >&2
exit 1
