"""Exercise the patched 23G90 locationd UUID match and accuracy-bundle probe on host."""
import os
from pathlib import Path
import subprocess
import tempfile


def run():
    source = (Path(__file__).resolve().parents[1] / "upstream/kernel/components/location/inject_locationd_gnss.c").read_text()

    start = source.index("static uintptr_t accuracy_url_return;")
    end = source.index("__attribute__((noinline)) static CFURLRef\nhk_file_url(", start)
    snippet = source[start:end]

    program = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define MH_MAGIC_64 0xfeedfacfu
#define MH_EXECUTE 2u
#define LC_UUID 0x1bu

struct mach_header_64 {
    uint32_t magic;
    int32_t cputype;
    int32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
    uint32_t reserved;
};

struct load_command {
    uint32_t cmd;
    uint32_t cmdsize;
};

struct uuid_command {
    uint32_t cmd;
    uint32_t cmdsize;
    uint8_t uuid[16];
};

typedef const void *CFAllocatorRef;
typedef const void *CFStringRef;
typedef long CFURLPathStyle;
typedef unsigned char Boolean;
typedef struct mock_obj *CFURLRef;
typedef struct mock_obj *CFBundleRef;

#define kCFURLPOSIXPathStyle ((CFURLPathStyle)0)

struct mock_obj {
    int kind;       /* 1 = url, 2 = bundle */
    Boolean dir;
    int refs;
};

static struct mock_obj url_slots[8];
static struct mock_obj bundle_slots[8];
static unsigned url_allocs, url_releases, bundle_allocs, bundle_releases;
static bool fail_first_url, fail_dir_url;
static bool bundle_ok_file, bundle_ok_dir;
static unsigned note_count;
static char last_note[128];

static void reset_mocks(void) {
    memset(url_slots, 0, sizeof(url_slots));
    memset(bundle_slots, 0, sizeof(bundle_slots));
    url_allocs = url_releases = bundle_allocs = bundle_releases = 0;
    fail_first_url = fail_dir_url = false;
    bundle_ok_file = bundle_ok_dir = false;
    note_count = 0;
    last_note[0] = '\0';
}

static int getpid(void) { return 48; }

static void note(const char *fmt, int a, int b) {
    snprintf(last_note, sizeof(last_note), fmt, a, b);
    note_count++;
}

static CFURLRef CFURLCreateWithFileSystemPath(CFAllocatorRef alloc, CFStringRef path,
    CFURLPathStyle style, Boolean directory) {
    (void)alloc; (void)path; (void)style;
    if (!directory && fail_first_url) return NULL;
    if (directory && fail_dir_url) return NULL;
    assert(url_allocs < 8);
    struct mock_obj *u = &url_slots[url_allocs++];
    u->kind = 1;
    u->dir = directory;
    u->refs = 1;
    return u;
}

static CFBundleRef mock_unique_bundle(CFAllocatorRef alloc, CFURLRef url) {
    (void)alloc;
    assert(url && url->kind == 1 && url->refs == 1);
    bool ok = url->dir ? bundle_ok_dir : bundle_ok_file;
    if (!ok) return NULL;
    assert(bundle_allocs < 8);
    struct mock_obj *b = &bundle_slots[bundle_allocs++];
    b->kind = 2;
    b->dir = url->dir;
    b->refs = 1;
    return b;
}

static void CFRelease(const void *cf) {
    struct mock_obj *o = (struct mock_obj *)cf;
    assert(o != NULL && o->refs == 1);
    o->refs = 0;
    if (o->kind == 1) url_releases++;
    else if (o->kind == 2) bundle_releases++;
    else assert(0);
}
""" + snippet + r"""
static void test_uuid_match(void) {
    struct {
        struct mach_header_64 hdr;
        struct load_command dummy;
        uint32_t pad[2];
        struct uuid_command uuid;
    } img;
    memset(&img, 0, sizeof(img));
    img.hdr.magic = MH_MAGIC_64;
    img.hdr.filetype = MH_EXECUTE;
    img.hdr.ncmds = 2;
    img.hdr.sizeofcmds = sizeof(img.dummy) + sizeof(img.pad) + sizeof(img.uuid);
    img.dummy.cmd = 0x19;
    img.dummy.cmdsize = sizeof(img.dummy) + sizeof(img.pad);
    img.uuid.cmd = LC_UUID;
    img.uuid.cmdsize = sizeof(img.uuid);
    static const uint8_t want[16] = {
        0x2f, 0x14, 0xe1, 0x60, 0x88, 0x04, 0x3e, 0xa2,
        0xae, 0x9b, 0xea, 0x79, 0xa2, 0x2a, 0xcb, 0xfe };
    memcpy(img.uuid.uuid, want, 16);
    assert(is_23g90_locationd(&img.hdr));

    /* Wrong UUID byte */
    img.uuid.uuid[15] ^= 1;
    assert(!is_23g90_locationd(&img.hdr));
    img.uuid.uuid[15] ^= 1;

    /* Wrong filetype / magic */
    img.hdr.filetype = 6; /* MH_DYLIB */
    assert(!is_23g90_locationd(&img.hdr));
    img.hdr.filetype = MH_EXECUTE;
    img.hdr.magic = 0xfeedfaceu;
    assert(!is_23g90_locationd(&img.hdr));
    img.hdr.magic = MH_MAGIC_64;

    /* Malformed command sizes / truncated sizeofcmds */
    img.hdr.sizeofcmds -= 4;
    assert(!is_23g90_locationd(&img.hdr));
    img.hdr.sizeofcmds += 4;
    img.dummy.cmdsize = 12; /* not 8-byte aligned */
    assert(!is_23g90_locationd(&img.hdr));
    img.dummy.cmdsize = 4; /* smaller than load_command */
    assert(!is_23g90_locationd(&img.hdr));
    img.dummy.cmdsize = sizeof(img.dummy) + sizeof(img.pad);
    img.hdr.ncmds = 1; /* no LC_UUID reached */
    assert(!is_23g90_locationd(&img.hdr));
}

static void test_accuracy_probe(void) {
    const uintptr_t site = 0x1010a7e4cu;

    /* Unarmed (non-23G90 or dlsym failed): pass through untouched. */
    reset_mocks();
    accuracy_url_return = 0;
    accuracy_bundle = NULL;
    CFURLRef u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u != NULL && !u->dir && url_allocs == 1 && url_releases == 0 && bundle_allocs == 0 && note_count == 0);

    /* Armed for 23G90. */
    accuracy_url_return = site;
    accuracy_bundle = mock_unique_bundle;

    /* Different caller, different style, or already directory=true: untouched. */
    reset_mocks();
    u = checked_accuracy_url(site + 4, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u != NULL && url_allocs == 1 && url_releases == 0 && bundle_allocs == 0 && note_count == 0);

    reset_mocks();
    u = checked_accuracy_url(site, NULL, NULL, (CFURLPathStyle)2, false);
    assert(u != NULL && url_allocs == 1 && url_releases == 0 && bundle_allocs == 0 && note_count == 0);

    reset_mocks();
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, true);
    assert(u != NULL && u->dir && url_allocs == 1 && url_releases == 0 && bundle_allocs == 0 && note_count == 0);

    /* Target call site: readable normal bundle -> keep original URL, release probe bundle. */
    reset_mocks();
    bundle_ok_file = true;
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u != NULL && !u->dir && u->refs == 1);
    assert(url_allocs == 1 && url_releases == 0 && bundle_allocs == 1 && bundle_releases == 1 && note_count == 0);

    /* Target call site: synthetic .app succeeds only with directory=true URL. */
    reset_mocks();
    bundle_ok_dir = true;
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u != NULL && u->dir && u->refs == 1);
    assert(url_allocs == 2 && url_releases == 1 && bundle_allocs == 1 && bundle_releases == 1);
    assert(note_count == 1 && strcmp(last_note, "#hklocd,accuracy,directory,pid,48,1") == 0);

    /* Target call site: unreadable bundle -> release both URLs and return NULL (avoid assert). */
    reset_mocks();
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u == NULL);
    assert(url_allocs == 2 && url_releases == 2 && bundle_allocs == 0 && bundle_releases == 0);
    assert(note_count == 1 && strcmp(last_note, "#hklocd,accuracy,no-bundle,pid,48,0") == 0);

    /* Target call site: initial URL creation failed -> return NULL cleanly. */
    reset_mocks();
    fail_first_url = true;
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u == NULL && url_allocs == 0 && url_releases == 0 && note_count == 0);

    /* Target call site: directory retry URL creation failed -> release initial URL, return NULL. */
    reset_mocks();
    fail_dir_url = true;
    u = checked_accuracy_url(site, NULL, NULL, kCFURLPOSIXPathStyle, false);
    assert(u == NULL && url_allocs == 1 && url_releases == 1 && note_count == 1);
    assert(strcmp(last_note, "#hklocd,accuracy,no-bundle,pid,48,0") == 0);
}

int main(void) {
    test_uuid_match();
    test_accuracy_probe();
    puts("PASS 23G90 locationd UUID match, call-site gating, directory fallback and no-bundle NULL guard");
    return 0;
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "loc_bundle.c"
        path.write_text(program)
        binary = path.with_suffix("")
        subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
                        str(path), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    run()
