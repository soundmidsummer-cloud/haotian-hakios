"""Make a single APFS-compressible HTCACHE1 for RAM-only cache A/B trials."""
from pathlib import Path
import os
import struct
import sys

from cache_archive import ARCHIVE_MAGIC, TOP_DIRS, validate_path

MAX_STREAM = 64 << 20
MAX_RECORDS = 8192


def make_seed(src, output, mode):
    if mode not in ("leaf", "full") or src.is_symlink():
        raise ValueError("invalid cache source or mode")
    counts = {}
    with output.open("xb") as stream:
        stream.write(ARCHIVE_MAGIC)
        for name in TOP_DIRS:
            if mode == "leaf" and name == "annibale-pipeharvest":
                continue
            base = src / name
            if base.is_symlink() or not base.is_dir():
                raise ValueError("missing or linked " + name)
            counts[name] = 0
            for root, dirs, files in os.walk(base, onerror=raise_error):
                dirs.sort()
                for part in dirs:
                    if (Path(root) / part).is_symlink():
                        raise ValueError("linked cache directory")
                for file in sorted(files):
                    if file.startswith("."):
                        continue
                    path = Path(root) / file
                    if path.is_symlink() or not path.is_file():
                        raise ValueError("not a regular cache file")
                    rel = path.relative_to(src).as_posix()
                    validate_path(rel)
                    key = rel.encode()
                    size = path.stat().st_size
                    if len(key) > 512 or any(c < 32 or c == 127 for c in key):
                        raise ValueError("invalid cache name")
                    if sum(counts.values()) >= MAX_RECORDS or stream.tell()+12+len(key)+size > MAX_STREAM:
                        raise ValueError("cache seed exceeds 8192 files or 64 MiB, including headers")
                    data = path.read_bytes()
                    if len(data) != size or (file.endswith(".air") and not size) or (
                            file.endswith(".harvest") and not data.startswith(b"ANNHARV")):
                        raise ValueError("invalid cache record")
                    stream.write(struct.pack("<HI", len(key), size))
                    stream.write(key)
                    stream.write(data)
                    counts[name] += 1
            if not counts[name]:
                raise ValueError("empty " + name)
        stream.write(bytes(6))
    return counts


def raise_error(error):
    raise error


if __name__ == "__main__":
    print("RAM cache seed", make_seed(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]))
