#!/usr/bin/env bash
set -euo pipefail
dest=$PWD
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R build/. "$stage/"
cp -R "$1/kernel" "$1/metal" "$stage/"
cd "$stage"
sha256sum -c inputs.sha256
python3 scripts/device-test/assemble.py "$dest"
