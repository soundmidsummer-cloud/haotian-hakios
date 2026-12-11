/*
 * mkxpc: PID 1 helper for haotian Darwin 26 (iOS 26.6.2 / 23G90) sda35 boot.
 *
 * 1. Registers kern.apfs_synthetic alias for /System/Library/Caches/com.apple.dyld
 *    -> /System/Cryptexes/OS/System/Library/Caches/com.apple.dyld.
 * 2. Copies existing /System/Library/xpc/ files to /private/var/xpc/.
 * 3. If /System/Cryptexes/OS/System/Library/xpc/launchd.plist exists, copies it;
 *    otherwise builds /private/var/xpc/launchd.plist (XML1) directly from sda35's
 *    /System/Library/LaunchDaemons/ plists and /System/Library/LaunchAngels/ plists
 *    (supporting both bplist00 and XML1 inputs), applying Darwin 26 mkjobs rules
 *    (stripping _Conclave/_LimitLoadToDeviceTree, making non-core jobs on-demand,
 *    injecting CA_DISABLE_SECURE_INDICATOR=1 for backboardd & SpringBoard).
 * 4. Bind-mounts /private/var/xpc onto /System/Library/xpc (permitted as PID 1).
 * 5. execve("/sbin/launchd.ios", ...).
 */

#ifdef HOST_TEST
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#else
#include "mini.h"
#endif

/* -------- simple append buffer -------- */
struct obuf {
	char   *data;
	size_t  len;
	size_t  cap;
	int     err;
};

static void
ob_put(struct obuf *o, const void *p, size_t n)
{
	if (o->err || n == 0) {
		return;
	}
	if (o->len + n > o->cap) {
		o->err = 1;
		return;
	}
	memcpy(o->data + o->len, p, n);
	o->len += n;
}

static void
ob_ch(struct obuf *o, char c)
{
	ob_put(o, &c, 1);
}

static void
ob_str(struct obuf *o, const char *s)
{
	ob_put(o, s, strlen(s));
}

static void
ob_u64(struct obuf *o, uint64_t v)
{
	char tmp[32];
	int i = 0;

	if (v == 0) {
		ob_ch(o, '0');
		return;
	}
	while (v > 0) {
		tmp[i++] = (char)('0' + (v % 10));
		v /= 10;
	}
	while (i > 0) {
		ob_ch(o, tmp[--i]);
	}
}

static void
ob_i64(struct obuf *o, int64_t v)
{
	if (v < 0) {
		ob_ch(o, '-');
		ob_u64(o, (uint64_t)(-(v + 1)) + 1ULL);
	} else {
		ob_u64(o, (uint64_t)v);
	}
}

static void
ob_xml_esc(struct obuf *o, const char *s, size_t n)
{
	for (size_t i = 0; i < n; i++) {
		unsigned char c = (unsigned char)s[i];
		if (c == '&') {
			ob_str(o, "&amp;");
		} else if (c == '<') {
			ob_str(o, "&lt;");
		} else if (c == '>') {
			ob_str(o, "&gt;");
		} else if (c == '"') {
			ob_str(o, "&quot;");
		} else if (c == '\'') {
			ob_str(o, "&apos;");
		} else if (c >= 0x20 || c == '\t' || c == '\n' || c == '\r') {
			ob_ch(o, (char)c);
		}
	}
}

static void
ob_b64(struct obuf *o, const uint8_t *p, size_t n)
{
	static const char tbl[] =
	    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	for (size_t i = 0; i < n; i += 3) {
		uint32_t v = ((uint32_t)p[i]) << 16;
		if (i + 1 < n) {
			v |= ((uint32_t)p[i + 1]) << 8;
		}
		if (i + 2 < n) {
			v |= (uint32_t)p[i + 2];
		}
		ob_ch(o, tbl[(v >> 18) & 63]);
		ob_ch(o, tbl[(v >> 12) & 63]);
		ob_ch(o, (i + 1 < n) ? tbl[(v >> 6) & 63] : '=');
		ob_ch(o, (i + 2 < n) ? tbl[v & 63] : '=');
	}
}

static void
ob_real(struct obuf *o, double d)
{
	/* Simple exact-enough decimal formatter without libc snprintf("%g"). */
	union { double d; uint64_t u; } u;
	u.d = d;
	if (((u.u >> 52) & 0x7ff) == 0x7ff) {
		ob_str(o, "0.0");
		return;
	}
	if (d < 0.0) {
		ob_ch(o, '-');
		d = -d;
	}
	if (d > 1e18) {
		ob_str(o, "0.0");
		return;
	}
	uint64_t ip = (uint64_t)d;
	double frac = d - (double)ip;
	ob_u64(o, ip);
	ob_ch(o, '.');
	uint64_t fp = (uint64_t)(frac * 1000000.0 + 0.5);
	if (fp >= 1000000ULL) {
		fp = 999999ULL;
	}
	char buf[6];
	for (int i = 5; i >= 0; i--) {
		buf[i] = (char)('0' + (fp % 10));
		fp /= 10;
	}
	int end = 6;
	while (end > 1 && buf[end - 1] == '0') {
		end--;
	}
	ob_put(o, buf, (size_t)end);
}

/* -------- string helpers -------- */
static int
has_substr(const char *hay, const char *needle)
{
	size_t nlen = strlen(needle);
	if (nlen == 0) {
		return 1;
	}
	for (const char *p = hay; *p; p++) {
		if (strncmp(p, needle, nlen) == 0) {
			return 1;
		}
	}
	return 0;
}

static int
ends_with(const char *s, const char *suf)
{
	size_t sl = strlen(s), fl = strlen(suf);
	return sl >= fl && strcmp(s + sl - fl, suf) == 0;
}

/* -------- Darwin 26 job policy (matches mkjobs.py & root26-darwin.sh) -------- */
static int
is_denied(const char *filename)
{
	static const char *const deny[] = {
		"watchdog", "CommCenter", "BTServer", "softwareupdate", "backupd",
		"nfcd", "biometrickitd", "pearld", "obliterat", "storage_mounter",
		"com.apple.fud", "sepd", "seputil", "camerad", "cameraispd",
		"restore", "jetsamproperties", "usb", "syncdefaultsd", "osanalytics",
		"PerfPowerServices", "ScreenTimeAgent", "thermalmonitord",
	};
	for (size_t i = 0; i < sizeof(deny) / sizeof(deny[0]); i++) {
		if (has_substr(filename, deny[i])) {
			return 1;
		}
	}
	return 0;
}

static int
is_core_job(const char *filename)
{
	static const char *const core[] = {
		"com.apple.notifyd.plist",
		"com.apple.cfprefsd.xpc.daemon.plist",
		"com.apple.cfprefsd.xpc.daemon.system.plist",
		"com.apple.logd.plist",
		"com.apple.syslogd.plist",
		"com.apple.distnoted.xpc.daemon.plist",
		"com.apple.diagnosticd.plist",
		"com.apple.fseventsd.plist",
		"com.apple.containermanagerd.plist",
		"com.apple.containermanagerd.system.plist",
		"com.apple.runningboardd.plist",
		"com.apple.backboardd.plist",
		"com.apple.mobile.usermanagerd.plist",
		"com.apple.mobilegestalt.xpc.plist",
		"com.apple.lsd.plist",
		"com.apple.powerd.plist",
		"com.apple.analyticsd.plist",
		"com.apple.logd_helper.plist",
		"com.apple.iconservices.iconservicesagent.plist",
		"com.apple.pluginkit.pkd.plist",
		"com.apple.SpringBoard.plist",
		"com.apple.wifid.plist",
		"com.apple.mobile.lockdown.plist",
		"com.apple.audiomxd.plist",
		"com.apple.bluetoothd.plist",
		"com.apple.securityd.plist",
		"com.apple.trustd.plist",
		"com.apple.configd.plist",
		"com.apple.mDNSResponder.plist",
		"com.apple.tccd.plist",
		"com.apple.mobile.installd.plist",
		"com.apple.PosterBoard.plist",
	};
	for (size_t i = 0; i < sizeof(core) / sizeof(core[0]); i++) {
		if (strcmp(filename, core[i]) == 0) {
			return 1;
		}
	}
	return 0;
}

static int
needs_disable_sil(const char *filename)
{
	return strcmp(filename, "com.apple.backboardd.plist") == 0 ||
	       strcmp(filename, "com.apple.SpringBoard.plist") == 0;
}

static int
is_fairplayd(const char *filename)
{
	return strncmp(filename, "com.apple.fairplayd.", 20) == 0;
}

static int
key_eq(const char *k, size_t klen, const char *lit)
{
	return klen == strlen(lit) && memcmp(k, lit, klen) == 0;
}

static int
should_drop_top_key(const char *k, size_t klen, int core, int fairplay)
{
	/* Always drop _Conclave & _LimitLoadToDeviceTree (launchd rejects untrusted conclaves) */
	if (key_eq(k, klen, "_Conclave") || key_eq(k, klen, "_LimitLoadToDeviceTree")) {
		return 1;
	}
	if (fairplay && key_eq(k, klen, "KeepAlive")) {
		return 1;
	}
	if (core) {
		return 0;
	}
	static const char *const rest_drop[] = {
		"RunAtLoad", "KeepAlive", "StartInterval", "StartCalendarInterval",
		"WatchPaths", "QueueDirectories", "StartOnMount", "LaunchEvents",
	};
	for (size_t i = 0; i < sizeof(rest_drop) / sizeof(rest_drop[0]); i++) {
		if (strlen(rest_drop[i]) == klen && memcmp(k, rest_drop[i], klen) == 0) {
			return 1;
		}
	}
	return 0;
}

/* -------- bplist00 decoder -> XML1 emitter -------- */
struct bp {
	const uint8_t *buf;
	size_t         len;
	uint8_t        off_sz;
	uint8_t        ref_sz;
	uint64_t       num_obj;
	uint64_t       top_obj;
	uint64_t       off_tbl;
};

static uint64_t
be_u(const uint8_t *p, size_t n)
{
	uint64_t v = 0;
	for (size_t i = 0; i < n; i++) {
		v = (v << 8) | p[i];
	}
	return v;
}

static int
bp_init(struct bp *bp, const uint8_t *buf, size_t len)
{
	if (len < 40 || memcmp(buf, "bplist00", 8) != 0) {
		return 0;
	}
	const uint8_t *t = buf + len - 32;
	bp->buf = buf;
	bp->len = len;
	bp->off_sz = t[6];
	bp->ref_sz = t[7];
	bp->num_obj = be_u(t + 8, 8);
	bp->top_obj = be_u(t + 16, 8);
	bp->off_tbl = be_u(t + 24, 8);
	if (bp->off_sz == 0 || bp->off_sz > 8 || bp->ref_sz == 0 || bp->ref_sz > 8) {
		return 0;
	}
	if (bp->num_obj == 0 || bp->top_obj >= bp->num_obj) {
		return 0;
	}
	if (bp->off_tbl >= len - 32) {
		return 0;
	}
	if (bp->num_obj > (len - 32 - bp->off_tbl) / bp->off_sz) {
		return 0;
	}
	return 1;
}

static int
bp_obj_off(const struct bp *bp, uint64_t idx, size_t *out_off)
{
	if (idx >= bp->num_obj) {
		return 0;
	}
	uint64_t off = be_u(bp->buf + bp->off_tbl + idx * bp->off_sz, bp->off_sz);
	if (off < 8 || off >= bp->off_tbl) {
		return 0;
	}
	*out_off = (size_t)off;
	return 1;
}

static int
bp_read_len(const struct bp *bp, size_t *pos, uint8_t info, uint64_t *out_n)
{
	if (info != 0x0f) {
		*out_n = info;
		return 1;
	}
	if (*pos >= bp->off_tbl) {
		return 0;
	}
	uint8_t m = bp->buf[(*pos)++];
	if ((m & 0xf0) != 0x10) {
		return 0;
	}
	size_t nb = 1u << (m & 0x0f);
	if (nb > 8 || *pos + nb > bp->off_tbl) {
		return 0;
	}
	*out_n = be_u(bp->buf + *pos, nb);
	*pos += nb;
	return 1;
}

static int
bp_get_ascii_str(const struct bp *bp, uint64_t idx, const char **sp, size_t *slen)
{
	size_t off;
	if (!bp_obj_off(bp, idx, &off)) {
		return 0;
	}
	uint8_t m = bp->buf[off++];
	if ((m & 0xf0) != 0x50) {
		return 0;
	}
	uint64_t n;
	if (!bp_read_len(bp, &off, m & 0x0f, &n) || off + n > bp->off_tbl) {
		return 0;
	}
	*sp = (const char *)(bp->buf + off);
	*slen = (size_t)n;
	return 1;
}

static void
ob_utf16be_xml(struct obuf *o, const uint8_t *p, size_t nchars)
{
	for (size_t i = 0; i < nchars; i++) {
		uint32_t cp = ((uint32_t)p[i * 2] << 8) | p[i * 2 + 1];
		if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < nchars) {
			uint32_t lo = ((uint32_t)p[(i + 1) * 2] << 8) | p[(i + 1) * 2 + 1];
			if (lo >= 0xdc00 && lo <= 0xdfff) {
				cp = 0x10000 + (((cp - 0xd800) << 10) | (lo - 0xdc00));
				i++;
			}
		}
		if (cp < 0x80) {
			char c = (char)cp;
			ob_xml_esc(o, &c, 1);
		} else if (cp < 0x800) {
			char u[2];
			u[0] = (char)(0xc0 | (cp >> 6));
			u[1] = (char)(0x80 | (cp & 0x3f));
			ob_put(o, u, 2);
		} else if (cp < 0x10000) {
			char u[3];
			u[0] = (char)(0xe0 | (cp >> 12));
			u[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
			u[2] = (char)(0x80 | (cp & 0x3f));
			ob_put(o, u, 3);
		} else {
			char u[4];
			u[0] = (char)(0xf0 | (cp >> 18));
			u[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
			u[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
			u[3] = (char)(0x80 | (cp & 0x3f));
			ob_put(o, u, 4);
		}
	}
}

static int
bp_emit(const struct bp *bp, uint64_t idx, struct obuf *o, int depth,
    int is_top, int core, int disable_sil, int fairplay)
{
	if (depth > 32 || o->err) {
		return 0;
	}
	size_t off;
	if (!bp_obj_off(bp, idx, &off)) {
		return 0;
	}
	uint8_t m = bp->buf[off++];
	uint8_t hi = m & 0xf0;
	uint8_t lo = m & 0x0f;

	if (m == 0x08) {
		ob_str(o, "<false/>");
		return 1;
	}
	if (m == 0x09) {
		ob_str(o, "<true/>");
		return 1;
	}
	if (hi == 0x00) {
		ob_str(o, "<string/>");
		return 1;
	}
	if (hi == 0x10) {
		size_t nb = 1u << lo;
		if (nb > 16 || off + nb > bp->off_tbl) {
			return 0;
		}
		ob_str(o, "<integer>");
		if (nb == 8) {
			int64_t sv = (int64_t)be_u(bp->buf + off, 8);
			ob_i64(o, sv);
		} else if (nb == 16) {
			/* 128-bit signed integer: take low 64 bits */
			int64_t sv = (int64_t)be_u(bp->buf + off + 8, 8);
			ob_i64(o, sv);
		} else {
			ob_u64(o, be_u(bp->buf + off, nb));
		}
		ob_str(o, "</integer>");
		return 1;
	}
	if (hi == 0x20) {
		size_t nb = 1u << lo;
		if ((nb != 4 && nb != 8) || off + nb > bp->off_tbl) {
			return 0;
		}
		double dv = 0.0;
		if (nb == 4) {
			union { uint32_t u; float f; } u;
			u.u = (uint32_t)be_u(bp->buf + off, 4);
			dv = (double)u.f;
		} else {
			union { uint64_t u; double d; } u;
			u.u = be_u(bp->buf + off, 8);
			dv = u.d;
		}
		ob_str(o, "<real>");
		ob_real(o, dv);
		ob_str(o, "</real>");
		return 1;
	}
	if (m == 0x33) {
		if (off + 8 > bp->off_tbl) {
			return 0;
		}
		ob_str(o, "<date>2001-01-01T00:00:00Z</date>");
		return 1;
	}
	if (hi == 0x40) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || off + n > bp->off_tbl) {
			return 0;
		}
		ob_str(o, "<data>");
		ob_b64(o, bp->buf + off, (size_t)n);
		ob_str(o, "</data>");
		return 1;
	}
	if (hi == 0x50) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || off + n > bp->off_tbl) {
			return 0;
		}
		ob_str(o, "<string>");
		ob_xml_esc(o, (const char *)(bp->buf + off), (size_t)n);
		ob_str(o, "</string>");
		return 1;
	}
	if (hi == 0x60) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || n > (bp->off_tbl - off) / 2) {
			return 0;
		}
		ob_str(o, "<string>");
		ob_utf16be_xml(o, bp->buf + off, (size_t)n);
		ob_str(o, "</string>");
		return 1;
	}
	if (hi == 0x80) {
		size_t nb = (size_t)lo + 1;
		if (nb > 8 || off + nb > bp->off_tbl) {
			return 0;
		}
		ob_str(o, "<dict><key>CF$UID</key><integer>");
		ob_u64(o, be_u(bp->buf + off, nb));
		ob_str(o, "</integer></dict>");
		return 1;
	}
	if (hi == 0xa0 || hi == 0xc0) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || n > (bp->off_tbl - off) / bp->ref_sz) {
			return 0;
		}
		ob_str(o, "<array>");
		for (uint64_t i = 0; i < n; i++) {
			uint64_t r = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
			if (!bp_emit(bp, r, o, depth + 1, 0, 0, 0, 0)) {
				return 0;
			}
		}
		ob_str(o, "</array>");
		return 1;
	}
	if (hi == 0xd0) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || n > (bp->off_tbl - off) / (2 * bp->ref_sz)) {
			return 0;
		}
		ob_str(o, "<dict>");
		int saw_env = 0, saw_stdout = 0, saw_stderr = 0;
		for (uint64_t i = 0; i < n; i++) {
			uint64_t kr = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
			uint64_t vr = be_u(bp->buf + off + (n + i) * bp->ref_sz, bp->ref_sz);
			const char *ks = NULL;
			size_t klen = 0;
			if (bp_get_ascii_str(bp, kr, &ks, &klen)) {
				if (is_top && should_drop_top_key(ks, klen, core, fairplay)) {
					continue;
				}
				if (is_top && klen == 15 && memcmp(ks, "StandardOutPath", 15) == 0) {
					saw_stdout = 1;
				}
				if (is_top && klen == 17 && memcmp(ks, "StandardErrorPath", 17) == 0) {
					saw_stderr = 1;
				}
				if (is_top && disable_sil && klen == 20 && memcmp(ks, "EnvironmentVariables", 20) == 0) {
					/* Emit EnvironmentVariables dict with CA_DISABLE_SECURE_INDICATOR=1 appended */
					size_t voff;
					if (bp_obj_off(bp, vr, &voff) && (bp->buf[voff] & 0xf0) == 0xd0) {
						uint8_t vlo = bp->buf[voff++] & 0x0f;
						uint64_t vn;
						if (bp_read_len(bp, &voff, vlo, &vn) && vn <= (bp->off_tbl - voff) / (2 * bp->ref_sz)) {
							saw_env = 1;
							ob_str(o, "<key>EnvironmentVariables</key><dict>");
							for (uint64_t j = 0; j < vn; j++) {
								uint64_t ekr = be_u(bp->buf + voff + j * bp->ref_sz, bp->ref_sz);
								uint64_t evr = be_u(bp->buf + voff + (vn + j) * bp->ref_sz, bp->ref_sz);
								const char *eks = NULL;
								size_t eklen = 0;
								if (bp_get_ascii_str(bp, ekr, &eks, &eklen)) {
									if (eklen == 27 && memcmp(eks, "CA_DISABLE_SECURE_INDICATOR", 27) == 0) {
										continue;
									}
									ob_str(o, "<key>");
									ob_xml_esc(o, eks, eklen);
									ob_str(o, "</key>");
									if (!bp_emit(bp, evr, o, depth + 2, 0, 0, 0, 0)) {
										return 0;
									}
								}
							}
							ob_str(o, "<key>CA_DISABLE_SECURE_INDICATOR</key><string>1</string></dict>");
							continue;
						}
					}
				}
				ob_str(o, "<key>");
				ob_xml_esc(o, ks, klen);
				ob_str(o, "</key>");
			} else {
				/* Non-ASCII key: emit as key via UTF-16BE */
				size_t koff;
				if (!bp_obj_off(bp, kr, &koff)) {
					return 0;
				}
				uint8_t km = bp->buf[koff++];
				if ((km & 0xf0) != 0x60) {
					return 0;
				}
				uint64_t kn;
				if (!bp_read_len(bp, &koff, km & 0x0f, &kn) || kn > (bp->off_tbl - koff) / 2) {
					return 0;
				}
				ob_str(o, "<key>");
				ob_utf16be_xml(o, bp->buf + koff, (size_t)kn);
				ob_str(o, "</key>");
			}
			if (!bp_emit(bp, vr, o, depth + 1, 0, 0, 0, 0)) {
				return 0;
			}
		}
		if (is_top && disable_sil && !saw_env) {
			ob_str(o, "<key>EnvironmentVariables</key><dict><key>CA_DISABLE_SECURE_INDICATOR</key><string>1</string></dict>");
		}
		if (is_top && fairplay) {
			ob_str(o, "<key>KeepAlive</key><false/><key>ThrottleInterval</key><integer>600</integer>");
		}
		if (is_top && disable_sil) {
			if (!saw_stdout) {
				ob_str(o, "<key>StandardOutPath</key><string>/dev/console</string>");
			}
			if (!saw_stderr) {
				ob_str(o, "<key>StandardErrorPath</key><string>/dev/console</string>");
			}
		}
		ob_str(o, "</dict>");
		return 1;
	}
	return 0;
}

static int
bp_has_mach_services(const struct bp *bp)
{
	size_t off;
	if (!bp_obj_off(bp, bp->top_obj, &off)) {
		return 0;
	}
	uint8_t m = bp->buf[off++];
	if ((m & 0xf0) != 0xd0) {
		return 0;
	}
	uint64_t n;
	if (!bp_read_len(bp, &off, m & 0x0f, &n) || n > (bp->off_tbl - off) / (2 * bp->ref_sz)) {
		return 0;
	}
	for (uint64_t i = 0; i < n; i++) {
		uint64_t kr = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
		const char *ks = NULL;
		size_t klen = 0;
		if (bp_get_ascii_str(bp, kr, &ks, &klen) &&
		    klen == 12 && memcmp(ks, "MachServices", 12) == 0) {
			return 1;
		}
	}
	return 0;
}

/* Emit a single plist (bplist00 or XML1) as a <dict>...</dict> into o. Returns 1 if emitted. */
static int
emit_job_plist(const uint8_t *in, size_t in_len, const char *filename,
    const char *dir_prefix, struct obuf *o)
{
	int core = is_core_job(filename);
	int dis_sil = needs_disable_sil(filename);
	int fp = is_fairplayd(filename);

	if (in_len >= 40 && memcmp(in, "bplist00", 8) == 0) {
		struct bp bp;
		if (!bp_init(&bp, in, in_len)) {
			return 0;
		}
		if (!core && !bp_has_mach_services(&bp)) {
			return 0;
		}
		size_t mark = o->len;
		ob_str(o, "<key>");
		ob_xml_esc(o, dir_prefix, strlen(dir_prefix));
		ob_xml_esc(o, filename, strlen(filename));
		ob_str(o, "</key>\n");
		if (!bp_emit(&bp, bp.top_obj, o, 0, 1, core, dis_sil, fp)) {
			o->len = mark;
			return 0;
		}
		ob_ch(o, '\n');
		return 1;
	}

	/* XML plist fallback: extract outermost <dict>...</dict> */
	const char *s = (const char *)in;
	const char *start = NULL, *end = NULL;
	for (size_t i = 0; i + 6 <= in_len; i++) {
		if (memcmp(s + i, "<dict>", 6) == 0) {
			start = s + i;
			break;
		}
	}
	if (!start) {
		return 0;
	}
	for (size_t i = in_len; i >= 7; i--) {
		if (memcmp(s + i - 7, "</dict>", 7) == 0) {
			end = s + i;
			break;
		}
	}
	if (!end || end <= start) {
		return 0;
	}
	ob_str(o, "<key>");
	ob_xml_esc(o, dir_prefix, strlen(dir_prefix));
	ob_xml_esc(o, filename, strlen(filename));
	ob_str(o, "</key>\n");
	ob_put(o, start, (size_t)(end - start));
	ob_ch(o, '\n');
	return 1;
}

#ifdef HOST_TEST
int
main(int argc, char **argv)
{
	if (argc < 2) {
		return 2;
	}
	static char outbuf[4 * 1024 * 1024];
	struct obuf o = { outbuf, 0, sizeof(outbuf), 0 };
	ob_str(&o, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
	           "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
	           "<plist version=\"1.0\">\n<dict>\n<key>LaunchDaemons</key>\n<dict>\n");
	for (int i = 1; i < argc; i++) {
		int fd = open(argv[i], O_RDONLY);
		if (fd < 0) continue;
		static uint8_t ibuf[1024 * 1024];
		ssize_t n = read(fd, ibuf, sizeof(ibuf));
		close(fd);
		if (n <= 0) continue;
		const char *base = strrchr(argv[i], '/');
		base = base ? base + 1 : argv[i];
		emit_job_plist(ibuf, (size_t)n, base, "/System/Library/LaunchDaemons/", &o);
	}
	ob_str(&o, "</dict>\n<key>LaunchAgents</key>\n<dict/>\n</dict>\n</plist>\n");
	if (o.err) return 1;
	if (write(1, o.data, o.len) < 0) return 1;
	return 0;
}
#else

static void
path_join(char *dst, size_t cap, const char *a, const char *b)
{
	size_t la = strlen(a), lb = strlen(b);
	if (la + lb + 1 > cap) {
		dst[0] = 0;
		return;
	}
	memcpy(dst, a, la);
	memcpy(dst + la, b, lb + 1);
}

static int
copy_file_raw(const char *src, const char *dst, uint8_t *tmp, size_t tmp_sz)
{
	int sfd = open(src, O_RDONLY, 0);
	if (sfd < 0) {
		return -1;
	}
	int dfd = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (dfd < 0) {
		close(sfd);
		return -1;
	}
	ssize_t n;
	int total = 0;
	while ((n = read(sfd, tmp, tmp_sz)) > 0) {
		ssize_t off = 0;
		while (off < n) {
			ssize_t w = write(dfd, tmp + off, (size_t)(n - off));
			if (w <= 0) {
				close(sfd);
				close(dfd);
				return -1;
			}
			off += w;
			total += (int)w;
		}
	}
	close(sfd);
	close(dfd);
	chmod(dst, 0644);
	return total;
}

static int
copy_dir_files(const char *src_dir, const char *dst_dir, uint8_t *tmp, size_t tmp_sz)
{
	int dfd = open(src_dir, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	static char dbuf[8192];
	off_t pos = 0;
	ssize_t n;
	int copied = 0;
	while ((n = getdirentries(dfd, dbuf, sizeof(dbuf), &pos)) > 0) {
		for (ssize_t off = 0; off < n;) {
			struct dirent *de = (struct dirent *)(dbuf + off);
			if (de->d_reclen == 0) {
				break;
			}
			off += de->d_reclen;
			if (de->d_name[0] == '.') {
				continue;
			}
			if (de->d_type == DT_DIR) {
				continue;
			}
			char sp[512], dp[512];
			path_join(sp, sizeof(sp), src_dir, de->d_name);
			path_join(dp, sizeof(dp), dst_dir, de->d_name);
			int sz = copy_file_raw(sp, dp, tmp, tmp_sz);
			if (sz >= 0) {
				copied++;
			}
		}
	}
	close(dfd);
	return copied;
}

static int
scan_job_dir(const char *dir_slash, struct obuf *o, uint8_t *ibuf, size_t ibuf_sz,
    int *seen_out, int *denied_out)
{
	int dfd = open(dir_slash, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	static char dbuf[16384];
	off_t pos = 0;
	ssize_t n;
	int added = 0;
	while ((n = getdirentries(dfd, dbuf, sizeof(dbuf), &pos)) > 0) {
		for (ssize_t off = 0; off < n;) {
			struct dirent *de = (struct dirent *)(dbuf + off);
			if (de->d_reclen == 0) {
				break;
			}
			off += de->d_reclen;
			if (de->d_name[0] == '.' || !ends_with(de->d_name, ".plist")) {
				continue;
			}
			(*seen_out)++;
			if (is_denied(de->d_name)) {
				(*denied_out)++;
				continue;
			}
			char full[512];
			path_join(full, sizeof(full), dir_slash, de->d_name);
			int fd = open(full, O_RDONLY, 0);
			if (fd < 0) {
				continue;
			}
			size_t got = 0;
			ssize_t r;
			while (got < ibuf_sz && (r = read(fd, ibuf + got, ibuf_sz - got)) > 0) {
				got += (size_t)r;
			}
			close(fd);
			if (got > 0 && got < ibuf_sz) {
				if (emit_job_plist(ibuf, got, de->d_name, dir_slash, o)) {
					added++;
				}
			}
		}
	}
	close(dfd);
	return added;
}

/*
 * "mkxpc_hold=1" anywhere in the boot arguments: libmini carries no strstr, and this is all its
 * users need of one.
 */
static int
holds(const char *s, const char *w)
{
	size_t n = strlen(w);

	for (; *s != '\0'; s++) {
		if (strncmp(s, w, n) == 0) {
			return 1;
		}
	}
	return 0;
}

int
main(int argc, char **argv, char **envp)
{
	(void)argc;
	(void)argv;

	printf("mkxpc: pid=%d preparing dyld synthetic alias and /System/Library/xpc/launchd.plist\n",
	    getpid());

	/* 1. Map /System/Library/Caches/com.apple.dyld -> OS Cryptex */
	static const char dyld_alias[] =
	    "/System/Library/Caches/com.apple.dyld=/System/Cryptexes/OS/System/Library/Caches/com.apple.dyld";
	if (sysctlbyname("kern.apfs_synthetic", NULL, NULL, dyld_alias, sizeof(dyld_alias) - 1) == 0) {
		printf("mkxpc: kern.apfs_synthetic dyld alias ok\n");
	} else {
		printf("mkxpc: kern.apfs_synthetic dyld alias errno=%d\n", errno);
	}

	/* 2. Allocate scratch buffers */
	size_t out_cap = 16 * 1024 * 1024;
	size_t in_cap = 1024 * 1024;
	char *out_mem = mmap(NULL, out_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	uint8_t *in_mem = mmap(NULL, in_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (out_mem == MAP_FAILED || in_mem == MAP_FAILED) {
		printf("mkxpc: mmap failed errno=%d\n", errno);
		goto run_launchd;
	}

	/* 3. Prepare /private/var/xpc and copy existing /System/Library/xpc/ files */
	mkdir("/private/var/xpc", 0755);
	int copied = copy_dir_files("/System/Library/xpc/", "/private/var/xpc/", in_mem, in_cap);
	printf("mkxpc: copied %d existing files from /System/Library/xpc/\n", copied);
	/*
	 * The volume's own launchd.plist came along with them, if it has one. It is worth more than
	 * an empty table built from nothing, so it is kept when the scan below finds no job at all.
	 */
	struct stat nst;
	int had_native = stat("/private/var/xpc/launchd.plist", &nst) == 0 && nst.st_size > 0;
	if (had_native) {
		printf("mkxpc: the volume has its own launchd.plist (%lld bytes)\n", (long long)nst.st_size);
	}

	/*
	 * 4. /private/var/xpc/launchd.plist.
	 *
	 * On iOS 26 the system volume keeps a stub /System/Library/LaunchDaemons -- 8 plists on this
	 * phone -- and the jobs that matter are the cryptex's own launchd.plist, under
	 * /System/Cryptexes/OS. Taking the stub list because it is not empty is how a boot ends up with
	 * nothing to start: launchd finished its early boot and had no daemon to run. The cryptex's
	 * file wins whenever it is there; the scan is only the fallback.
	 */
	struct stat st;
	{
		struct obuf o = { out_mem, 0, out_cap, 0 };
		int copied = 0;

		if (stat("/System/Cryptexes/OS/System/Library/xpc/launchd.plist", &st) == 0 && st.st_size > 0) {
			int sz = copy_file_raw("/System/Cryptexes/OS/System/Library/xpc/launchd.plist",
			    "/private/var/xpc/launchd.plist", in_mem, in_cap);
			printf("mkxpc: launchd.plist taken from the OS cryptex (%d bytes)\n", sz);
			copied = sz > 0;
		}

		ob_str(&o, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		           "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
		           "<plist version=\"1.0\">\n<dict>\n<key>LaunchDaemons</key>\n<dict>\n");
		int seen = 0, denied = 0;
		int n_daemons = 0, n_angels = 0;

		if (!copied) {
			n_daemons = scan_job_dir("/System/Library/LaunchDaemons/", &o, in_mem, in_cap, &seen, &denied);
			n_daemons += scan_job_dir("/System/Cryptexes/OS/System/Library/LaunchDaemons/", &o, in_mem, in_cap, &seen, &denied);
			n_angels = scan_job_dir("/System/Library/LaunchAngels/", &o, in_mem, in_cap, &seen, &denied);
			n_angels += scan_job_dir("/System/Cryptexes/OS/System/Library/LaunchAngels/", &o, in_mem, in_cap, &seen, &denied);
			ob_str(&o, "</dict>\n<key>LaunchAgents</key>\n<dict/>\n</dict>\n</plist>\n");
			printf("mkxpc: scanned %d plists (denied %d) -> emitted %d daemons + %d angels (%zu bytes, err=%d)\n",
			    seen, denied, n_daemons, n_angels, o.len, o.err);
		}

		int keep_native = had_native && !copied && n_daemons + n_angels == 0;

		/*
		 * mkxpc_native=1: keep the volume's own launchd.plist even when the scan found jobs. A
		 * whole iOS volume carries Apple's own table -- 2,279,863 bytes on this one, every job with
		 * the keys it was written with -- while the scan re-emits each job through bp_emit(), which
		 * keeps what the pruned image needed and not necessarily the rest. The scan is the fallback
		 * for a volume without a table of its own; where there is one, it should win.
		 */
		char nba[1024];
		size_t nn = sizeof(nba);
		int want_native = sysctlbyname("kern.bootargs", nba, &nn, NULL, 0) == 0 &&
		    holds(nba, "mkxpc_native=1");

		if (had_native && !copied && want_native) {
			keep_native = 1;
			printf("mkxpc: keeping the volume's own launchd.plist (mkxpc_native=1)\n");
		}
		if (keep_native) {
			printf("mkxpc: no job to add, keeping the volume's own launchd.plist\n");
		}
		if (!keep_native && !copied && !o.err && o.len > 0) {
			int fd = open("/private/var/xpc/launchd.plist", O_WRONLY | O_CREAT | O_TRUNC, 0644);
			if (fd >= 0) {
				size_t off = 0;
				while (off < o.len) {
					ssize_t w = write(fd, o.data + off, o.len - off);
					if (w <= 0) {
						printf("mkxpc: write launchd.plist failed errno=%d\n", errno);
						break;
					}
					off += (size_t)w;
				}
				close(fd);
				chmod("/private/var/xpc/launchd.plist", 0644);
			} else {
				printf("mkxpc: open /private/var/xpc/launchd.plist failed errno=%d\n", errno);
			}
		}
	}

	munmap(out_mem, out_cap);
	munmap(in_mem, in_cap);

	/* 5. Bind /private/var/xpc onto /System/Library/xpc (PID 1 allowed in bindfs_mount) */
	if (mount("bindfs", "/System/Library/xpc", MNT_RDONLY, (void *)"/private/var/xpc") == 0) {
		if (stat("/System/Library/xpc/launchd.plist", &st) == 0) {
			printf("mkxpc: /System/Library/xpc/launchd.plist READY (%lld bytes)\n",
			    (long long)st.st_size);
		} else {
			printf("mkxpc: bindfs ok, but stat launchd.plist failed errno=%d\n", errno);
		}
	} else {
		printf("mkxpc: bindfs /private/var/xpc -> /System/Library/xpc FAILED errno=%d\n", errno);
	}

#ifndef HOST_TEST
	/*
	 * Two lines for the next boot's log, both about why the desktop may never come up:
	 *
	 *  - kern.bootargs as user space sees it. Darwin 26's launchd takes "rd=mdN" there for the
	 *    restore environment and then runs only the restore boot tasks (no keybagd --init, no
	 *    usermanagerd --init, so no personas); the kernel is supposed to blank the word out
	 *    (kernel/patches/0006). If it is still here, that is the reason and nothing else matters.
	 *  - the persona manifest. usermanagerd aborts without it and runningboardd, backboardd and
	 *    SpringBoard wait behind it. /private/var is a fresh memory filesystem every boot, so this
	 *    also checks that init applied the var.skel entry.
	 */
	{
		char ba[1024];
		size_t n = sizeof(ba);
		struct stat pst;

		if (sysctlbyname("kern.bootargs", ba, &n, NULL, 0) == 0) {
			printf("mkxpc: kern.bootargs = %s\n", ba);
		} else {
			printf("mkxpc: kern.bootargs: sysctlbyname errno=%d\n", errno);
		}
		if (stat("/private/var/keybags/persona.kb", &pst) == 0) {
			printf("mkxpc: persona.kb present (%lld bytes)\n", (long long)pst.st_size);
		} else {
			printf("mkxpc: persona.kb MISSING at /private/var/keybags -- usermanagerd will abort\n");
		}
		/*
		 * Which /private/var this is: init mounts the phone own data volume with var_apfs=1, and a
		 * memory filesystem without it. launchd keeps its database where only the flash volume has it.
		 */
		if (stat("/private/var/db/com.apple.xpc.launchd", &pst) == 0) {
			printf("mkxpc: /private/var is the volume on the flash (var_apfs took)\n");
		} else {
			printf("mkxpc: /private/var is a memory filesystem (var_apfs not in effect)\n");
		}
		/*
		 * mkxpc_hold=1: stop here, so what is on the console can be read off the screen instead of
		 * being lost to the reboot that follows a user space that does not come up.
		 */
		if (holds(ba, "mkxpc_hold=1")) {
			printf("mkxpc: holding (mkxpc_hold=1); launchd is not started\n");
			for (;;) {
				usleep(1000000);
			}
		}
		/*
		 * boot_log=1: from here on, everything launchd and the jobs it starts say goes into a file on
		 * the data volume instead of the console. This runs after init mounted the phone's own volume
		 * on /private/var (the line above either way), which is the first point where the file can be
		 * created at all: at init's own stage /private/var is still the memory filesystem, and the open
		 * there came back ENOENT, which the dump below then reported.
		 */
		if (holds(ba, "boot_log=1")) {
			int fd;

			{
				struct stat st;
				int r;

				r = stat("/private/var/xpc", &st);
				printf("mkxpc: boot_log: stat /private/var/xpc = %d errno=%d\n", r, errno);
				r = mkdir("/private/var/log", 0755);
				printf("mkxpc: boot_log: mkdir /private/var/log = %d errno=%d\n", r, errno);
			}
			fd = open("/private/var/xpc/hakios-boot.log", O_WRONLY | O_CREAT | O_TRUNC, 0644);
			printf("mkxpc: boot_log: open = %d errno=%d\n", fd, errno);
			if (fd >= 0) {
				dup2(fd, 1);
				dup2(fd, 2);
				if (fd > 2) {
					close(fd);
				}
				printf("=== hakios boot log: launchd and the jobs it starts ===\n");
			} else {
				printf("mkxpc: boot_log open /private/var/xpc/hakios-boot.log errno=%d\n", errno);
			}
		}
		/* boot_log_dump=1: print it back, here, where the file is reachable. */
		if (holds(ba, "boot_log_dump=1")) {
			static char log[32768];
			ssize_t n;
			int fd, console;

			/*
			 * boot_log=1 and boot_log_dump=1 together: the redirect above sent stdout to the file, so
			 * the console has to be taken back or the log would be printed into itself.
			 */
			console = open("/dev/console", O_WRONLY, 0);
			if (console >= 0) {
				dup2(console, 1);
				dup2(console, 2);
				if (console > 2) {
					close(console);
				}
			}
			fd = open("/private/var/xpc/hakios-boot.log", O_RDONLY, 0);

			printf("\n=== boot log from the last boot ===\n");
			if (fd >= 0) {
				n = read(fd, log, sizeof(log) - 1);
				close(fd);
				if (n > 0) {
					log[n] = 0;
					printf("%s\n=== end of boot log (%ld bytes) ===\n", log, (long)n);
				} else {
					printf("  (empty, errno=%d)\n", errno);
				}
			} else {
				printf("  open /private/var/xpc/hakios-boot.log errno=%d\n", errno);
			}
			for (;;) {
				usleep(1000000);
			}
		}
		/*
		 * mkxpc_child=1: launchd as a child of this process instead of this process becoming it.
		 *
		 * A daemon that dies takes pid 1 with it when pid 1 *is* launchd: the kernel panics, the
		 * phone reboots, and the lines launchd printed on the way down go with it. Here this process
		 * stays pid 1 and sleeps, so whatever launchd says -- and it says a great deal on the way to
		 * a desktop -- stays on the glass to be read.
		 */
		if (holds(ba, "mkxpc_child=1")) {
			pid_t p = fork();

			if (p == 0) {
				char *largv[] = { "/sbin/launchd", NULL };

				execve("/sbin/launchd", largv, envp);
				printf("mkxpc: child execve /sbin/launchd errno=%d\n", errno);
				_exit(127);
			}
			printf("mkxpc: launchd started as pid %d (mkxpc_child=1); this process holds pid 1\n",
			    (int)p);
			for (;;) {
				usleep(1000000);
			}
		}
	}
#endif

run_launchd:
	{
		char *largv[] = { "/sbin/launchd.ios", NULL };
		execve("/sbin/launchd.ios", largv, envp);
		printf("mkxpc: execve /sbin/launchd.ios failed errno=%d, trying /sbin/launchd.darwin\n", errno);
		largv[0] = "/sbin/launchd.darwin";
		execve("/sbin/launchd.darwin", largv, envp);
		printf("mkxpc: execve /sbin/launchd.darwin failed errno=%d, trying /sbin/launchd\n", errno);
		/*
		 * The volume that is a whole iOS install has Apple's launchd under its own name and neither
		 * of the two above: it is the image on the phone's flash rather than one mkimage26.py built.
		 */
		largv[0] = "/sbin/launchd";
		execve("/sbin/launchd", largv, envp);
		printf("mkxpc: execve failed errno=%d\n", errno);
	}
	return 1;
}
#endif
