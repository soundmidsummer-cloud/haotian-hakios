/*
 * tools/cache_dump.c -- stream the AnnibaleMetal shader caches of the current
 * haotian boot to the loader's bench outbox (/dev/hakios-out, boot-arg
 * out_mb=N, drivers/board/audio.c), for the host to fetch after the run.
 *
 * K90 keeps /private/var on its own persistent partition, so the four cache
 * directories AnnibaleMetal and Mesa write there survive every reboot.  On
 * haotian /private/var is a fresh RAM filesystem every boot (ufs_probe=4 is
 * strictly read-only), so the caches exist only during the boot that wrote
 * them.  This tool exports them from such a boot; scripts/export-haotian-cache.sh
 * runs the resident loader, fetches the outbox ("fastboot oem sound" +
 * "fastboot get_staged"), unpacks the HTCACHE1 stream and feeds
 * scripts/collect-annibale-cache.sh; the next pack then stages the caches back
 * into the image with scripts/pack-darwin26-boot.sh --shader-cache-dir (var.skel
 * f lines materialize them into /private/var/db at every boot).
 *
 * It is the haotian counterpart of K90's kern.annibale.outbox writer: the
 * outbox slot is the loader's loader_sound (oem sound), not a sysctl.
 *
 * Usage: cache_dump [SECS]        (default 90; 0 = collect at once, max 3600)
 *
 * /dev/hakios-out starts with the device's own 8-byte "RWOUT001" magic; after
 * it this program emits, little-endian:
 *
 *   "HTCACHE1"                             8 bytes
 *   { u16 path_len; u32 data_len; path; data } ... repeated
 *   u16 0; u32 0                           terminator
 *
 * path is relative to /private/var/db/, e.g.
 * "annibale-ir3cache/<uuid>/mesa_shader_cache/ab/cd...".  Directories walked:
 * annibale-pipeharvest, annibale-aircache, annibale-ir3cache, annibale-nircache.
 * Only regular files are sent (symlinks, dot names and the cache dirs
 * themselves' non-regular entries are skipped).  The buffer is whatever
 * out_mb= boot-arg allocated; a short device write prints FAIL and exits 3.
 *
 * Built with libmini (init/var_store.c style): static arm64 Mach-O, no libc.
 * Exit codes: 0 ok, 2 open /dev/hakios-out failed, 3 write or read failed
 * (archive incomplete), 4 usage.
 */
#include "mini.h"

#define CACHE_DB        "/private/var/db/"
#define OUTBOX_NODE     "/dev/hakios-out"
#define ARCHIVE_MAGIC   "HTCACHE1"
#define MAX_DEPTH       8
#define MAX_REL         512
#define MAX_NAME        256
#define COPY_CHUNK      (64u * 1024u)
#define MAX_WAIT_SECS   3600u
#define MAX_FILE_BYTES  0x7fffffffu

static const char *const cache_dirs[] = {
	"annibale-pipeharvest", "annibale-aircache", "annibale-ir3cache", "annibale-nircache",
};

static int out_fd = -1;
static unsigned files_sent;
static unsigned long long bytes_sent;
static int failed;

static int
emit(const void *p, size_t n)
{
	const char *q = p;

	while (n > 0) {
		ssize_t w = write(out_fd, q, n);

		if (w <= 0) {
			printf("cache_dump: FAIL write %s: %s\n", OUTBOX_NODE, strerror(errno));
			failed = 1;
			return -1;
		}
		q += (size_t)w;
		n -= (size_t)w;
	}
	return 0;
}

static int
emit_u16(unsigned v)
{
	unsigned char b[2];

	b[0] = (unsigned char)(v & 0xffu);
	b[1] = (unsigned char)((v >> 8) & 0xffu);
	return emit(b, sizeof(b));
}

static int
emit_u32(uint32_t v)
{
	unsigned char b[4];

	b[0] = (unsigned char)(v & 0xffu);
	b[1] = (unsigned char)((v >> 8) & 0xffu);
	b[2] = (unsigned char)((v >> 16) & 0xffu);
	b[3] = (unsigned char)((v >> 24) & 0xffu);
	return emit(b, sizeof(b));
}

/* dst = base "/" name (base has no trailing slash); 0 ok, -1 would not fit */
static int
path_add(char *dst, size_t cap, const char *base, const char *name)
{
	size_t lb = strlen(base), ln = strlen(name);

	if (lb == 0 || lb + 1 + ln + 1 > cap) {
		return -1;
	}
	memcpy(dst, base, lb);
	dst[lb] = '/';
	memcpy(dst + lb + 1, name, ln);
	dst[lb + 1 + ln] = 0;
	return 0;
}

static int
dump_file(const char *full, const char *rel)
{
	static char buf[COPY_CHUNK];
	struct stat st;
	uint32_t len, done = 0;
	size_t plen;
	int fd;

	fd = open(full, O_RDONLY, 0);
	if (fd < 0) {
		printf("cache_dump: skip %s: %s\n", rel, strerror(errno));
		return 0;
	}
	if (fstat(fd, &st) != 0 || (st.st_mode & S_IFMT) != S_IFREG || st.st_size < 0 ||
	    (unsigned long long)st.st_size > MAX_FILE_BYTES) {
		close(fd);
		return 0;
	}
	len = (uint32_t)st.st_size;
	plen = strlen(rel);
	if (plen == 0 || plen >= MAX_REL) {
		close(fd);
		return 0;
	}
	if (emit_u16((unsigned)plen) != 0 || emit_u32(len) != 0 || emit(rel, plen) != 0) {
		close(fd);
		return -1;
	}
	while (done < len) {
		size_t want = (size_t)(len - done);
		ssize_t n;

		if (want > sizeof(buf)) {
			want = sizeof(buf);
		}
		n = read(fd, buf, want);
		if (n <= 0) {
			printf("cache_dump: FAIL short read %s at %u/%u (%s)\n", rel, done, len,
			    n < 0 ? strerror(errno) : "unexpected EOF");
			failed = 1;
			close(fd);
			return -1;
		}
		if (emit(buf, (size_t)n) != 0) {
			close(fd);
			return -1;
		}
		done += (uint32_t)n;
	}
	close(fd);
	files_sent++;
	bytes_sent += len;
	return 0;
}

static int
walk(const char *base_rel, const char *full_dir, int depth)
{
	/* A child getdirentries must not overwrite the parent's unread siblings.
	 * BSS, not 16 KiB of libmini stack per level. Single-threaded walker. */
	static uint64_t pages[MAX_DEPTH + 1][16384 / sizeof(uint64_t)];
	char name[MAX_NAME], full[768], rel[MAX_REL];
	char *dent_base;
	off_t pos = 0;
	ssize_t n;
	int fd;

	if (depth > MAX_DEPTH) {
		printf("cache_dump: FAIL %s: deeper than %d levels\n", base_rel, MAX_DEPTH);
		return -1;
	}
	dent_base = (char *)pages[depth];
	fd = open(full_dir, O_RDONLY | O_DIRECTORY, 0);
	if (fd < 0) {
		printf("cache_dump: cannot open %s: %s\n", full_dir, strerror(errno));
		return depth == 0 ? 0 : -1;
	}
	for (;;) {
		char *p;

		n = getdirentries(fd, dent_base, sizeof(pages[depth]), &pos);
		if (n < 0) {
			printf("cache_dump: getdirentries %s: %s\n", full_dir, strerror(errno));
			close(fd);
			return -1;
		}
		if (n == 0) {
			break;
		}
		for (p = dent_base; p < dent_base + n;) {
			struct dirent *de = (struct dirent *)(void *)p;
			const size_t header = __builtin_offsetof(struct dirent, d_name);
			const size_t left = (size_t)(dent_base + n - p);
			uint16_t nlen;
			struct stat st;

			if (left < header || de->d_reclen > left ||
			    de->d_reclen <= header + de->d_namlen || de->d_reclen % 8) {
				printf("cache_dump: malformed entry in %s\n", base_rel);
				close(fd);
				return -1;
			}
			nlen = de->d_namlen;
			p += de->d_reclen;
			if (nlen == 0 || nlen >= sizeof(name)) {
				continue;
			}
			memcpy(name, de->d_name, nlen);
			name[nlen] = 0;
			if (name[0] == '.') {
				continue;       /* . .. and dot files */
			}
			if (path_add(full, sizeof(full), full_dir, name) != 0 ||
			    path_add(rel, sizeof(rel), base_rel, name) != 0) {
				continue;
			}
			if (lstat(full, &st) != 0) {
				continue;
			}
			if ((st.st_mode & S_IFMT) == S_IFDIR) {
				if (walk(rel, full, depth + 1) != 0) {
					close(fd);
					return -1;
				}
			} else if ((st.st_mode & S_IFMT) == S_IFREG) {
				if (dump_file(full, rel) != 0) {
					close(fd);
					return -1;
				}
			}
		}
	}
	close(fd);
	return 0;
}

int
main(int argc, char **argv, char **envp)
{
	unsigned secs = 90, i;

	(void)envp;
	if (argc > 2) {
		printf("usage: cache_dump [SECS]\n");
		return 4;
	}
	if (argc == 2) {
		const char *a = argv[1];

		if (*a == 0) {
			printf("usage: cache_dump [SECS]\n");
			return 4;
		}
		secs = 0;
		for (; *a != 0; a++) {
			if (*a < '0' || *a > '9') {
				printf("cache_dump: not a number of seconds: %s\n", argv[1]);
				return 4;
			}
			secs = secs * 10u + (unsigned)(*a - '0');
			if (secs > MAX_WAIT_SECS) {
				printf("cache_dump: waiting longer than %u s is refused\n", MAX_WAIT_SECS);
				return 4;
			}
		}
	}
	printf("cache_dump: waiting %u s before collecting the AnnibaleMetal caches\n", secs);
	for (i = 0; i < secs; i++) {
		usleep(1000000u);
	}
	out_fd = open(OUTBOX_NODE, O_WRONLY, 0);
	if (out_fd < 0) {
		printf("cache_dump: FAIL open %s: %s (out_mb boot-arg must be set and rec_sound clear)\n",
		    OUTBOX_NODE, strerror(errno));
		return 2;
	}
	printf("cache_dump: streaming %sannibale-* to %s\n", CACHE_DB, OUTBOX_NODE);
	if (emit(ARCHIVE_MAGIC, 8) != 0) {
		close(out_fd);
		return 3;
	}
	for (i = 0; i < (unsigned)(sizeof(cache_dirs) / sizeof(cache_dirs[0])); i++) {
		char full[256], rel[64];
		size_t lr = strlen(cache_dirs[i]);
		static const char db[] = CACHE_DB;

		if (lr >= sizeof(rel) || sizeof(db) + lr > sizeof(full)) {
			continue;
		}
		memcpy(rel, cache_dirs[i], lr + 1);
		memcpy(full, db, sizeof(db) - 1);
		memcpy(full + sizeof(db) - 1, cache_dirs[i], lr + 1);
		unsigned before = files_sent;
		if (walk(rel, full, 0) != 0) {
			close(out_fd);
			printf("cache_dump: FAIL %u files, %llu bytes before the error\n", files_sent, bytes_sent);
			return 3;
		}
		printf("cache_dump: %s %u files\n", rel, files_sent - before);
	}
	if (failed || emit_u16(0) != 0 || emit_u32(0) != 0) {
		close(out_fd);
		printf("cache_dump: FAIL %u files, %llu bytes before the error\n", files_sent, bytes_sent);
		return 3;
	}
	close(out_fd);
	printf("cache_dump: PASS %u files, %llu bytes written to %s\n", files_sent, bytes_sent, OUTBOX_NODE);
	return 0;
}
