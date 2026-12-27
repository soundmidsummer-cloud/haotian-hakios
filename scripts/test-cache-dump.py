#!/usr/bin/env python3
"""Run the device cache walker with a POSIX-to-libmini directory adapter."""
from pathlib import Path
import os
import subprocess
import tempfile

from cache_archive import parse, TOP_DIRS

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'tools/cache_dump.c').read_text()
mini = (ROOT / 'upstream/kernel/lib/libmini/mini.h').read_text()
header = r"""
#define _DEFAULT_SOURCE
#include <sys/stat.h>
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#define dirent mini_entry
""" + mini[mini.index("struct dirent {"):mini.index("};", mini.index("struct dirent {"))+2] + r"""
#undef dirent
static ssize_t batch(int fd, char *out, size_t room, off_t *pos) {
    int copy = dup(fd);
    DIR *d = fdopendir(copy);
    if (!d) return -1;
    rewinddir(d);
    for (int i=0; i<*pos; i++) if (!readdir(d)) break;
    size_t used=0;
    for (int i=0; i<12 && room-used >= sizeof(struct mini_entry); i++) {
        struct dirent *e = readdir(d);
        if (!e) break;
        struct mini_entry a = {0};
        a.d_namlen = strlen(e->d_name);
        a.d_reclen = (__builtin_offsetof(struct mini_entry,d_name)+a.d_namlen+8) & ~7;
        strcpy(a.d_name,e->d_name);
        memcpy(out+used,&a,a.d_reclen);
        used += a.d_reclen;
        (*pos)++;
    }
    closedir(d);
    return used;
}
#define dirent mini_entry
#define getdirentries batch
"""
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    src = base / 'walker.c'
    binary = base / 'walker'
    src.write_text(source.replace('#include "mini.h"', header)
                   .replace('"/private/var/db/"', '"./"').replace('"/dev/hakios-out"', '"outbox"'))
    subprocess.run([os.getenv("CC", "cc"), "-std=c11", "-Wall", "-Werror", "-O2",
                    src, "-o", binary], check=True)
    expected = {}
    for top in TOP_DIRS:
        for n in range(128):
            path = base / top / 'uuid' / 'cache' / f'{n:02x}' / 'binary'
            path.parent.mkdir(parents=True)
            data = (top + str(n)).encode()
            expected[str(path.relative_to(base))] = data
            path.write_bytes(data)
        (base/top/'.hidden').write_bytes(b'hidden')
        (base/top/'link').symlink_to(path)
    (base/'outbox').touch()
    subprocess.run([binary, "0"], check=True, cwd=base)
    assert dict(parse((base/'outbox').read_bytes())) == expected
    print("PASS 512 nested cache files, sibling directories, multi-batch traversal, links and dot names")
