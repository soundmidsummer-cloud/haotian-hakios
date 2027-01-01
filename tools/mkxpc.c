/*
 * mkxpc: PID 1 helper for haotian Darwin 26 (iOS 26.6.2 / 23G90) sda35 boot.
 *
 * 1. Registers kern.apfs_synthetic alias for /System/Library/Caches/com.apple.dyld
 *    -> /System/Cryptexes/OS/System/Library/Caches/com.apple.dyld.
 * 2. Copies existing /System/Library/xpc/ files to /private/var/xpc/.
 * 3. If /System/Cryptexes/OS/System/Library/xpc/launchd.plist exists, copies it;
 *    otherwise builds /private/var/xpc/launchd.plist (XML1) by replacing ONLY
 *    LaunchDaemons with our filtered /System/Library/LaunchDaemons/ and
 *    /System/Library/LaunchAngels/ jobs while preserving all other top-level keys
 *    from Apple's native /System/Library/xpc/launchd.plist (SystemLibraryTreeState,
 *    AppExtensions, Symlinks, XPCServices, etc. — required by launchd to locate
 *    framework XPC services such as MTLCompilerService.xpc and widget .appex).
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
#ifndef EEXIST
#define EEXIST 17
#endif
#endif

/* The active product's screen size and /Library/Audio/Tunings directory names (generated; see product/README.md). */
#include "hakios_product_profile.h"

#define HAKIOS_TUNINGS_DIR                 "/Library/Audio/Tunings/"
#define HAKIOS_TUNINGS_ACOUSTIC_PATH       HAKIOS_TUNINGS_DIR HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR
#define HAKIOS_TUNINGS_LEGACY_PATH         HAKIOS_TUNINGS_DIR HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER
#define HAKIOS_TUNINGS_STAGE_ROOT          "/private/var/AudioTunings/"
#define HAKIOS_TUNINGS_STAGE_PATH          HAKIOS_TUNINGS_STAGE_ROOT HAKIOS_PRODUCT_TUNINGS_LEGACY_LOWER
#define HAKIOS_TUNINGS_LEGACY_PREFIX_LO    HAKIOS_PRODUCT_TUNINGS_LEGACY_LOWER "_"
#define HAKIOS_TUNINGS_LEGACY_PREFIX_UP    HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER "_"
#define HAKIOS_EVENT_TIMING_DIR            "/System/Library/EventTimingProfiles/"
#define HAKIOS_EVENT_TIMING_DEFAULT_PATH   HAKIOS_EVENT_TIMING_DIR HAKIOS_PRODUCT_EVENT_TIMING_PROFILE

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
	if (n > o->cap - o->len) {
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
	int neg = 0;
	if (d < 0.0) {
		neg = 1;
		d = -d;
	}
	if (d > 1e18) {
		ob_str(o, "0.0");
		return;
	}
	if (neg) {
		ob_ch(o, '-');
	}
	uint64_t ip = (uint64_t)d;
	double frac = d - (double)ip;
	uint64_t fp = (uint64_t)(frac * 1000000.0 + 0.5);
	if (fp >= 1000000ULL) {
		ip++;
		fp = 0;
	}
	ob_u64(o, ip);
	ob_ch(o, '.');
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

static void
ob_dec_pad(struct obuf *o, uint64_t v, int width)
{
	char buf[16];
	for (int i = width - 1; i >= 0; i--) {
		buf[i] = (char)('0' + (v % 10));
		v /= 10;
	}
	ob_put(o, buf, (size_t)width);
}

static void
ob_cf_date(struct obuf *o, double cf_sec)
{
	/* Convert Core Foundation epoch (2001-01-01T00:00:00Z) to ISO-8601 UTC. */
	union { double d; uint64_t u; } u;
	u.d = cf_sec;
	if (((u.u >> 52) & 0x7ff) == 0x7ff || cf_sec < -6.3e10 || cf_sec > 2.5e11) {
		ob_str(o, "2001-01-01T00:00:00Z");
		return;
	}
	int64_t unix_sec = (int64_t)cf_sec + 978307200LL;
	int64_t days = unix_sec / 86400LL;
	int64_t rem = unix_sec % 86400LL;
	if (rem < 0) {
		rem += 86400LL;
		days -= 1LL;
	}
	/* Howard Hinnant civil-from-days algorithm (Gregorian proleptic calendar). */
	int64_t z = days + 719468LL;
	int64_t era = (z >= 0 ? z : z - 146096LL) / 146097LL;
	uint64_t doe = (uint64_t)(z - era * 146097LL);
	uint64_t yoe = (doe - doe / 1460ULL + doe / 36524ULL - doe / 146096ULL) / 365ULL;
	int64_t y = (int64_t)yoe + era * 400LL;
	uint64_t doy = doe - (365ULL * yoe + yoe / 4ULL - yoe / 100ULL);
	uint64_t mp = (5ULL * doy + 2ULL) / 153ULL;
	uint64_t d = doy - (153ULL * mp + 2ULL) / 5ULL + 1ULL;
	uint64_t m = (mp < 10ULL) ? (mp + 3ULL) : (mp - 9ULL);
	if (m <= 2ULL) {
		y += 1LL;
	}
	if (y < 1 || y > 9999) {
		ob_str(o, "2001-01-01T00:00:00Z");
		return;
	}
	uint64_t hh = (uint64_t)(rem / 3600LL);
	uint64_t mm = (uint64_t)((rem % 3600LL) / 60LL);
	uint64_t ss = (uint64_t)(rem % 60LL);
	ob_dec_pad(o, (uint64_t)y, 4);
	ob_ch(o, '-');
	ob_dec_pad(o, m, 2);
	ob_ch(o, '-');
	ob_dec_pad(o, d, 2);
	ob_ch(o, 'T');
	ob_dec_pad(o, hh, 2);
	ob_ch(o, ':');
	ob_dec_pad(o, mm, 2);
	ob_ch(o, ':');
	ob_dec_pad(o, ss, 2);
	ob_ch(o, 'Z');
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
static int g_native_bb;
static int g_native_bt;
/* Opt-in display trials only. Leave permissions, clients and system plists intact. */
static int g_display_nognss;
/* Opt-in compatibility mode: omit incompatible gpsd while keeping locationd active. */
static int g_gpsd_compat;
static unsigned g_omitted_gnss;
static int is_core_job(const char *filename);

#ifndef HOST_TEST
static int
buf_contains(const uint8_t *buf, size_t len, const char *needle)
{
	size_t nlen = strlen(needle);
	if (nlen == 0 || nlen > len) {
		return 0;
	}
	for (size_t i = 0; i + nlen <= len; i++) {
		if (buf[i] == (uint8_t)needle[0] && memcmp(buf + i, needle, nlen) == 0) {
			return 1;
		}
	}
	return 0;
}
#endif

static int
is_denied(const char *filename)
{
	if (g_display_nognss) {
		unsigned bit = strcmp(filename, "com.apple.gpsd.plist") == 0 ? 1u :
		    strcmp(filename, "com.apple.locationd.plist") == 0 ? 2u : 0u;
		if (bit) {
			g_omitted_gnss |= bit;
			return 1;
		}
	}
	if (g_gpsd_compat && strcmp(filename, "com.apple.gpsd.plist") == 0) {
		g_omitted_gnss |= 1u;
		return 1;
	}
	/* Core jobs (such as com.apple.wifid.plist) are always admitted, matching mkjobs.py. */
	if (is_core_job(filename)) {
		return 0;
	}
	static const char *const deny[] = {
		"watchdog", "CommCenter", "softwareupdate", "backupd",
		"nfcd", "biometrickitd", "pearld", "obliterat", "storage_mounter",
		"com.apple.fud", "sepd", "seputil", "camerad", "cameraispd",
		"restore", "jetsamproperties", "usb", "syncdefaultsd", "osanalytics",
		"PerfPowerServices", "ScreenTimeAgent", "thermalmonitord",
		"ReportCrash", "datamigrator", "purplebuddy", "nearbyd",
		"wifi", "WiFi", "nanotimekit", "spaceattributiond",
		"StatusKitAgent", "com.apple.passd",
		"STExtractionService", "StreamingUnzipService",
	};
	if (!g_native_bt && (has_substr(filename, "BTServer") || has_substr(filename, "bluetoothd"))) {
		return 1;
	}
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
		"com.apple.audiomxd.plist",
		"com.apple.audio.hapticd.plist",
		"com.apple.hapticsd.plist",
		"com.apple.coreaudiod.plist",
		"com.apple.mediaserverd.plist",
		"com.apple.audio.AudioComponentRegistrar.plist",
		"com.apple.securityd.plist",
		"com.apple.trustd.plist",
		"com.apple.configd.plist",
		"com.apple.mDNSResponder.plist",
		"com.apple.airplayd.plist",
		"com.apple.wifid.plist",
		"com.apple.wifip2pd.plist",
		"com.apple.tccd.plist",
		"com.apple.mobile.installd.plist",
		"com.apple.mobile.lockdown.plist",
		"com.apple.PosterBoard.plist",
		"com.apple.gpsd.plist",
		"com.apple.locationd.plist",
		"com.hakios.cell.plist",
		"com.hakios.xtra.plist",
		"com.hakios.xpc-sink.plist",
	};
	for (size_t i = 0; i < sizeof(core) / sizeof(core[0]); i++) {
		if (strcmp(filename, core[i]) == 0) {
			return 1;
		}
	}
	if (g_native_bb && (
	    strcmp(filename, "com.apple.CommCenter.plist") == 0 ||
	    strcmp(filename, "com.apple.CommCenterMobileHelper.plist") == 0 ||
	    strcmp(filename, "com.apple.CommCenterRootHelper.plist") == 0 ||
	    strcmp(filename, "com.apple.abm-helper.plist") == 0 ||
	    strcmp(filename, "com.apple.avconferenced.plist") == 0 ||
	    strcmp(filename, "com.apple.nehelper-embedded.plist") == 0)) {
		return 1;
	}
	if (g_native_bt && (
	    strcmp(filename, "com.apple.bluetoothd.plist") == 0 ||
	    strcmp(filename, "com.apple.BTServer.le.plist") == 0 ||
	    strcmp(filename, "com.apple.BTServer.avrcp.plist") == 0 ||
	    strcmp(filename, "com.apple.bluetoothuserd.plist") == 0 ||
	    strcmp(filename, "com.apple.bluetoothaudiod.plist") == 0 ||
	    strcmp(filename, "com.apple.BlueTool.plist") == 0)) {
		return 1;
	}
	if (has_substr(filename, "haptic") || has_substr(filename, "Haptic")) {
		return 1;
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
needs_console_io(const char *filename)
{
	return needs_disable_sil(filename) ||
	       strcmp(filename, "com.apple.audiomxd.plist") == 0 ||
	       strcmp(filename, "com.apple.wifid.plist") == 0 ||
	       strcmp(filename, "com.apple.wifip2pd.plist") == 0 ||
	       strcmp(filename, "com.apple.airplayd.plist") == 0 ||
	       strcmp(filename, "com.apple.replayd.plist") == 0 ||
	       strcmp(filename, "com.apple.mDNSResponder.plist") == 0 ||
	       (g_native_bt && (strcmp(filename, "com.apple.bluetoothd.plist") == 0 ||
	                        strcmp(filename, "com.apple.BTServer.avrcp.plist") == 0 ||
	                        strcmp(filename, "com.apple.BTServer.le.plist") == 0 ||
	                        strcmp(filename, "com.apple.bluetoothaudiod.plist") == 0 ||
	                        strcmp(filename, "com.apple.BlueTool.plist") == 0)) ||
	       (g_native_bb && strcmp(filename, "com.apple.CommCenter.plist") == 0);
}

static int
needs_bt_env(const char *filename)
{
	return g_native_bt && strcmp(filename, "com.apple.bluetoothd.plist") == 0;
}

static int
needs_launch_events(const char *filename)
{
	return strcmp(filename, "com.apple.assetsd.plist") == 0 ||
	       strcmp(filename, "com.apple.cloudphotod.plist") == 0 ||
	       strcmp(filename, "com.apple.mediaanalysisd.plist") == 0;
}

static int
is_fairplayd(const char *filename)
{
	return strncmp(filename, "com.apple.fairplayd.", 20) == 0 ||
	       strcmp(filename, "com.apple.mobileactivationd.plist") == 0;
}

static int
key_eq(const char *k, size_t klen, const char *lit)
{
	return klen == strlen(lit) && memcmp(k, lit, klen) == 0;
}

/* Photos FastPass jobs: retain LaunchEvents so dasd completes the fast-pass chain (matches K90 mkjobs.py). */
static int keep_launch_events_job;
/* Native Bluetooth: inject BT_HCI_TRANSPORT=H4:POSIX and BT_CHIP=ACI BT into bluetoothd (omit OS_ACTIVITY_DT_MODE to avoid ring-buffer spam). */
static int bt_env_job;

static int
should_drop_top_key(const char *k, size_t klen, int core, int fairplay)
{
	/* Always drop _Conclave & _LimitLoadToDeviceTree (launchd rejects untrusted conclaves) */
	if (key_eq(k, klen, "_Conclave") || key_eq(k, klen, "_LimitLoadToDeviceTree")) {
		return 1;
	}
	if (fairplay && (key_eq(k, klen, "KeepAlive") || key_eq(k, klen, "ThrottleInterval"))) {
		return 1;
	}
	if (core) {
		return 0;
	}
	if (keep_launch_events_job && key_eq(k, klen, "LaunchEvents")) {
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
	if ((m & 0xf0) != 0x50 && (m & 0xf0) != 0x70) {
		return 0;
	}
	uint64_t n;
	if (!bp_read_len(bp, &off, m & 0x0f, &n) || n > bp->off_tbl - off) {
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

/* -------- FeatureFlags (System/Library/FeatureFlags/Domain) -------- */
#define FF_MAX_ENTRIES 8192
#define FF_ARENA_CAP   (512 * 1024)
#define BP_OMIT        ((uint64_t)-1)

struct ff_entry {
	uint32_t off;
	uint16_t len;
	uint8_t  enabled;
};

static struct ff_entry g_ff_entries[FF_MAX_ENTRIES];
static char            g_ff_arena[FF_ARENA_CAP];
static size_t          g_ff_count;
static size_t          g_ff_arena_used;

static int
ff_lookup(const char *key, size_t klen)
{
	for (size_t i = 0; i < g_ff_count; i++) {
		if (g_ff_entries[i].len == klen &&
		    memcmp(g_ff_arena + g_ff_entries[i].off, key, klen) == 0) {
			return g_ff_entries[i].enabled ? 1 : 0;
		}
	}
	return 0;
}

static void
ff_set(const char *domain, size_t dlen, const char *feat, size_t flen, int enabled)
{
	size_t total = dlen + 1 + flen;
	if (dlen == 0 || flen == 0 || total > 65535) {
		return;
	}
	for (size_t i = 0; i < g_ff_count; i++) {
		if (g_ff_entries[i].len == total &&
		    memcmp(g_ff_arena + g_ff_entries[i].off, domain, dlen) == 0 &&
		    g_ff_arena[g_ff_entries[i].off + dlen] == '/' &&
		    memcmp(g_ff_arena + g_ff_entries[i].off + dlen + 1, feat, flen) == 0) {
			g_ff_entries[i].enabled = enabled ? 1 : 0;
			return;
		}
	}
	if (g_ff_count >= FF_MAX_ENTRIES || g_ff_arena_used + total > FF_ARENA_CAP) {
		return;
	}
	uint32_t off = (uint32_t)g_ff_arena_used;
	memcpy(g_ff_arena + off, domain, dlen);
	g_ff_arena[off + dlen] = '/';
	memcpy(g_ff_arena + off + dlen + 1, feat, flen);
	g_ff_arena_used += total;
	g_ff_entries[g_ff_count].off = off;
	g_ff_entries[g_ff_count].len = (uint16_t)total;
	g_ff_entries[g_ff_count].enabled = enabled ? 1 : 0;
	g_ff_count++;
}

static int
bp_is_bool(const struct bp *bp, uint64_t idx, int *val_out)
{
	size_t off;
	if (!bp_obj_off(bp, idx, &off)) {
		return 0;
	}
	uint8_t m = bp->buf[off];
	if (m == 0x08) {
		*val_out = 0;
		return 1;
	}
	if (m == 0x09) {
		*val_out = 1;
		return 1;
	}
	return 0;
}

static void
ff_parse_bplist(const char *domain, size_t dlen, const uint8_t *buf, size_t len)
{
	struct bp bp;
	if (!bp_init(&bp, buf, len)) {
		return;
	}
	size_t off;
	if (!bp_obj_off(&bp, bp.top_obj, &off) || (bp.buf[off] & 0xf0) != 0xd0) {
		return;
	}
	uint8_t lo = bp.buf[off++] & 0x0f;
	uint64_t n;
	if (!bp_read_len(&bp, &off, lo, &n) || n > (bp.off_tbl - off) / (2 * bp.ref_sz)) {
		return;
	}
	for (uint64_t i = 0; i < n; i++) {
		uint64_t kr = be_u(bp.buf + off + i * bp.ref_sz, bp.ref_sz);
		uint64_t vr = be_u(bp.buf + off + (n + i) * bp.ref_sz, bp.ref_sz);
		const char *feat = NULL;
		size_t flen = 0;
		if (!bp_get_ascii_str(&bp, kr, &feat, &flen)) {
			continue;
		}
		int bval = 0;
		if (bp_is_bool(&bp, vr, &bval)) {
			ff_set(domain, dlen, feat, flen, bval);
			continue;
		}
		size_t voff;
		if (!bp_obj_off(&bp, vr, &voff) || (bp.buf[voff] & 0xf0) != 0xd0) {
			ff_set(domain, dlen, feat, flen, 0);
			continue;
		}
		uint8_t vlo = bp.buf[voff++] & 0x0f;
		uint64_t vn;
		if (!bp_read_len(&bp, &voff, vlo, &vn) || vn > (bp.off_tbl - voff) / (2 * bp.ref_sz)) {
			continue;
		}
		int has_enabled = 0, enabled = 0, is_fc = 0;
		for (uint64_t j = 0; j < vn; j++) {
			uint64_t ekr = be_u(bp.buf + voff + j * bp.ref_sz, bp.ref_sz);
			uint64_t evr = be_u(bp.buf + voff + (vn + j) * bp.ref_sz, bp.ref_sz);
			const char *ek = NULL;
			size_t eklen = 0;
			if (!bp_get_ascii_str(&bp, ekr, &ek, &eklen)) {
				continue;
			}
			if (key_eq(ek, eklen, "Enabled")) {
				int eb = 0;
				if (bp_is_bool(&bp, evr, &eb)) {
					has_enabled = 1;
					enabled = eb;
				}
			} else if (key_eq(ek, eklen, "DevelopmentPhase")) {
				const char *ps = NULL;
				size_t plen = 0;
				if (bp_get_ascii_str(&bp, evr, &ps, &plen) &&
				    key_eq(ps, plen, "FeatureComplete")) {
					is_fc = 1;
				}
			}
		}
		ff_set(domain, dlen, feat, flen, has_enabled ? enabled : is_fc);
	}
}

static void
ff_parse_xml(const char *domain, size_t dlen, const char *s, size_t len)
{
	int dict_depth = 0;
	int array_depth = 0;
	const char *feat = NULL;
	size_t flen = 0;
	const char *subk = NULL;
	size_t subklen = 0;
	int has_enabled = 0, enabled = 0, is_fc = 0;

	size_t i = 0;
	while (i < len) {
		if (s[i] != '<') {
			i++;
			continue;
		}
		if (i + 4 <= len && memcmp(s + i, "<!--", 4) == 0) {
			i += 4;
			while (i + 3 <= len && memcmp(s + i, "-->", 3) != 0) {
				i++;
			}
			if (i + 3 <= len) {
				i += 3;
			}
			continue;
		}
		size_t tstart = i + 1;
		size_t tend = tstart;
		while (tend < len && s[tend] != '>') {
			tend++;
		}
		if (tend >= len) {
			break;
		}
		const char *tag = s + tstart;
		size_t tlen = tend - tstart;
		i = tend + 1;
		if (tlen == 0 || tag[0] == '?' || tag[0] == '!') {
			continue;
		}
		int self_close = (tlen > 0 && tag[tlen - 1] == '/');
		int is_close = (tag[0] == '/');
		size_t nstart = is_close ? 1 : 0;
		size_t nend = nstart;
		while (nend < tlen && tag[nend] != ' ' && tag[nend] != '\t' &&
		       tag[nend] != '\r' && tag[nend] != '\n' && tag[nend] != '/') {
			nend++;
		}
		const char *tname = tag + nstart;
		size_t tnlen = nend - nstart;

		if (key_eq(tname, tnlen, "dict")) {
			if (self_close) {
				if (dict_depth == 1 && array_depth == 0 && feat) {
					ff_set(domain, dlen, feat, flen, 0);
					feat = NULL;
					flen = 0;
				}
				subk = NULL;
				subklen = 0;
			} else if (!is_close) {
				dict_depth++;
				if (dict_depth == 2 && array_depth == 0) {
					has_enabled = 0;
					enabled = 0;
					is_fc = 0;
					subk = NULL;
					subklen = 0;
				}
			} else {
				if (dict_depth == 2 && array_depth == 0 && feat) {
					ff_set(domain, dlen, feat, flen, has_enabled ? enabled : is_fc);
					feat = NULL;
					flen = 0;
				}
				if (dict_depth > 0) {
					dict_depth--;
				}
				subk = NULL;
				subklen = 0;
			}
			continue;
		}
		if (key_eq(tname, tnlen, "array")) {
			if (!self_close) {
				if (!is_close) {
					array_depth++;
				} else if (array_depth > 0) {
					array_depth--;
				}
			}
			subk = NULL;
			subklen = 0;
			continue;
		}
		if (key_eq(tname, tnlen, "key") && !is_close && !self_close) {
			size_t cstart = i;
			size_t cend = cstart;
			while (cend + 6 <= len && memcmp(s + cend, "</key>", 6) != 0) {
				cend++;
			}
			if (cend + 6 <= len) {
				if (array_depth == 0 && dict_depth == 1) {
					feat = s + cstart;
					flen = cend - cstart;
				} else if (array_depth == 0 && dict_depth == 2) {
					subk = s + cstart;
					subklen = cend - cstart;
				}
				i = cend + 6;
			}
			continue;
		}
		if ((key_eq(tname, tnlen, "true") || key_eq(tname, tnlen, "false")) && !is_close) {
			int bval = key_eq(tname, tnlen, "true") ? 1 : 0;
			if (array_depth == 0 && dict_depth == 1 && feat) {
				ff_set(domain, dlen, feat, flen, bval);
				feat = NULL;
				flen = 0;
			} else if (array_depth == 0 && dict_depth == 2 && subk) {
				if (key_eq(subk, subklen, "Enabled")) {
					has_enabled = 1;
					enabled = bval;
				}
				subk = NULL;
				subklen = 0;
			}
			continue;
		}
		if (key_eq(tname, tnlen, "string") && !is_close && !self_close) {
			size_t cstart = i;
			size_t cend = cstart;
			while (cend + 9 <= len && memcmp(s + cend, "</string>", 9) != 0) {
				cend++;
			}
			if (cend + 9 <= len) {
				if (array_depth == 0 && dict_depth == 2 && subk &&
				    key_eq(subk, subklen, "DevelopmentPhase") &&
				    key_eq(s + cstart, cend - cstart, "FeatureComplete")) {
					is_fc = 1;
				}
				subk = NULL;
				subklen = 0;
				i = cend + 9;
			}
			continue;
		}
		if (!is_close && array_depth == 0 && dict_depth == 2) {
			subk = NULL;
			subklen = 0;
		}
	}
}

static void
ff_parse_file(const char *filename, const uint8_t *buf, size_t len)
{
	if (!ends_with(filename, ".plist") || len == 0) {
		return;
	}
	size_t dlen = strlen(filename) - 6;
	if (dlen == 0) {
		return;
	}
	if (len >= 40 && memcmp(buf, "bplist00", 8) == 0) {
		ff_parse_bplist(filename, dlen, buf, len);
	} else {
		ff_parse_xml(filename, dlen, (const char *)buf, len);
	}
}

static int
load_feature_flags_dir(const char *dir_slash, uint8_t *ibuf, size_t ibuf_sz)
{
	int loaded_files = 0;
#ifdef HOST_TEST
	DIR *dir = opendir(dir_slash);
	if (!dir) {
		return 0;
	}
	struct dirent *de;
	while ((de = readdir(dir)) != NULL) {
		if (de->d_name[0] == '.' || !ends_with(de->d_name, ".plist")) {
			continue;
		}
		char full[512];
		size_t dl = strlen(dir_slash), nl = strlen(de->d_name);
		if (dl + nl + 2 > sizeof(full)) {
			continue;
		}
		memcpy(full, dir_slash, dl);
		if (dl > 0 && full[dl - 1] != '/') {
			full[dl++] = '/';
		}
		memcpy(full + dl, de->d_name, nl + 1);
		int fd = open(full, O_RDONLY);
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
			ff_parse_file(de->d_name, ibuf, got);
			loaded_files++;
		}
	}
	closedir(dir);
#else
	int dfd = open(dir_slash, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	static char fdbuf[16384];
	off_t pos = 0;
	ssize_t n;
	while ((n = getdirentries(dfd, fdbuf, sizeof(fdbuf), &pos)) > 0) {
		for (ssize_t off = 0; off < n;) {
			struct dirent *de = (struct dirent *)(fdbuf + off);
			if (de->d_reclen == 0) {
				break;
			}
			off += de->d_reclen;
			if (de->d_name[0] == '.' || !ends_with(de->d_name, ".plist")) {
				continue;
			}
			char full[512];
			size_t dl = strlen(dir_slash), nl = strlen(de->d_name);
			if (dl + nl + 2 > sizeof(full)) {
				continue;
			}
			memcpy(full, dir_slash, dl);
			if (dl > 0 && full[dl - 1] != '/') {
				full[dl++] = '/';
			}
			memcpy(full + dl, de->d_name, nl + 1);
			int fd = open(full, O_RDONLY, 0);
			if (fd < 0) {
				continue;
			}
			size_t got = 0;
			ssize_t r = 0;
			while (got < ibuf_sz && (r = read(fd, ibuf + got, ibuf_sz - got)) > 0) {
				got += (size_t)r;
			}
			close(fd);
			if (r == 0 && got > 0 && got < ibuf_sz) {
				ff_parse_file(de->d_name, ibuf, got);
				loaded_files++;
			}
		}
	}
	close(dfd);
#endif
	return loaded_files;
}

/* Recursively evaluate #IfFeatureFlagEnabled / #IfFeatureFlagDisabled (#Then / #Else). */
static uint64_t
bp_resolve_ff(const struct bp *bp, uint64_t idx, int depth)
{
	if (idx == BP_OMIT || depth > 32) {
		return idx;
	}
	size_t off;
	if (!bp_obj_off(bp, idx, &off) || (bp->buf[off] & 0xf0) != 0xd0) {
		return idx;
	}
	uint8_t lo = bp->buf[off++] & 0x0f;
	uint64_t n;
	if (!bp_read_len(bp, &off, lo, &n) || n > (bp->off_tbl - off) / (2 * bp->ref_sz)) {
		return idx;
	}
	int has_en = 0, has_dis = 0, has_then = 0, has_else = 0;
	uint64_t flag_ref = 0, then_ref = 0, else_ref = 0;
	for (uint64_t i = 0; i < n; i++) {
		uint64_t kr = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
		uint64_t vr = be_u(bp->buf + off + (n + i) * bp->ref_sz, bp->ref_sz);
		const char *ks = NULL;
		size_t klen = 0;
		if (!bp_get_ascii_str(bp, kr, &ks, &klen)) {
			continue;
		}
		if (key_eq(ks, klen, "#IfFeatureFlagEnabled")) {
			has_en = 1;
			flag_ref = vr;
		} else if (key_eq(ks, klen, "#IfFeatureFlagDisabled")) {
			has_dis = 1;
			flag_ref = vr;
		} else if (key_eq(ks, klen, "#Then")) {
			has_then = 1;
			then_ref = vr;
		} else if (key_eq(ks, klen, "#Else")) {
			has_else = 1;
			else_ref = vr;
		}
	}
	if (!has_en && !has_dis) {
		return idx;
	}
	const char *fs = NULL;
	size_t flen = 0;
	int flag_on = bp_get_ascii_str(bp, flag_ref, &fs, &flen) ? ff_lookup(fs, flen) : 0;
	int cond = has_en ? flag_on : !flag_on;
	if (cond) {
		return has_then ? bp_resolve_ff(bp, then_ref, depth + 1) : BP_OMIT;
	}
	return has_else ? bp_resolve_ff(bp, else_ref, depth + 1) : BP_OMIT;
}

static int
bp_is_non_ios_variant_str(const char *s, size_t len)
{
	return key_eq(s, len, "IsDarwinOS") || key_eq(s, len, "HasFactoryContent");
}

static int
bp_job_should_skip(const struct bp *bp, int core, int *ms_count_out)
{
	if (ms_count_out) {
		*ms_count_out = 0;
	}
	uint64_t top = bp_resolve_ff(bp, bp->top_obj, 0);
	if (top == BP_OMIT) {
		return 1;
	}
	size_t off;
	if (!bp_obj_off(bp, top, &off) || (bp->buf[off] & 0xf0) != 0xd0) {
		return 1;
	}
	uint8_t lo = bp->buf[off++] & 0x0f;
	uint64_t n;
	if (!bp_read_len(bp, &off, lo, &n) || n > (bp->off_tbl - off) / (2 * bp->ref_sz)) {
		return 1;
	}
	int active_ms = 0;
	for (uint64_t i = 0; i < n; i++) {
		uint64_t kr = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
		uint64_t vr = be_u(bp->buf + off + (n + i) * bp->ref_sz, bp->ref_sz);
		const char *ks = NULL;
		size_t klen = 0;
		if (!bp_get_ascii_str(bp, kr, &ks, &klen)) {
			continue;
		}
		if (!core && key_eq(ks, klen, "Disabled")) {
			uint64_t rv = bp_resolve_ff(bp, vr, 0);
			int bval = 0;
			if (rv != BP_OMIT && bp_is_bool(bp, rv, &bval) && bval) {
				return 1;
			}
		} else if (!core && key_eq(ks, klen, "_LimitLoadToVariant")) {
			uint64_t rv = bp_resolve_ff(bp, vr, 0);
			if (rv != BP_OMIT) {
				const char *vs = NULL;
				size_t vlen = 0;
				if (bp_get_ascii_str(bp, rv, &vs, &vlen)) {
					if (bp_is_non_ios_variant_str(vs, vlen)) {
						return 1;
					}
				} else {
					size_t aoff;
					if (bp_obj_off(bp, rv, &aoff) && (bp->buf[aoff] & 0xf0) == 0xa0) {
						uint8_t alo = bp->buf[aoff++] & 0x0f;
						uint64_t an;
						if (bp_read_len(bp, &aoff, alo, &an) &&
						    an <= (bp->off_tbl - aoff) / bp->ref_sz) {
							for (uint64_t j = 0; j < an; j++) {
								uint64_t er = be_u(bp->buf + aoff + j * bp->ref_sz, bp->ref_sz);
								er = bp_resolve_ff(bp, er, 0);
								if (er != BP_OMIT && bp_get_ascii_str(bp, er, &vs, &vlen) &&
								    bp_is_non_ios_variant_str(vs, vlen)) {
									return 1;
								}
							}
						}
					}
				}
			}
		} else if (key_eq(ks, klen, "MachServices")) {
			uint64_t rv = bp_resolve_ff(bp, vr, 0);
			size_t moff;
			if (rv != BP_OMIT && bp_obj_off(bp, rv, &moff) && (bp->buf[moff] & 0xf0) == 0xd0) {
				uint8_t mlo = bp->buf[moff++] & 0x0f;
				uint64_t mn;
				if (bp_read_len(bp, &moff, mlo, &mn) &&
				    mn <= (bp->off_tbl - moff) / (2 * bp->ref_sz)) {
					for (uint64_t j = 0; j < mn; j++) {
						uint64_t mvr = be_u(bp->buf + moff + (mn + j) * bp->ref_sz, bp->ref_sz);
						mvr = bp_resolve_ff(bp, mvr, 0);
						int bval = 1;
						if (mvr == BP_OMIT) {
							continue;
						}
						if (bp_is_bool(bp, mvr, &bval) && !bval) {
							continue;
						}
						active_ms++;
					}
				}
			}
		}
	}
	if (ms_count_out) {
		*ms_count_out = active_ms;
	}
	if (!core && active_ms == 0) {
		return 1;
	}
	return 0;
}

/* com.apple.configd: kept alive (KeepAlive true, EnablePressuredExit dropped) so its en1 network service survives */
static int keepalive_job;

static int
bp_emit(const struct bp *bp, uint64_t idx, struct obuf *o, int depth,
    int is_top, int core, int disable_sil, int fairplay, int console_io,
    int resolve_ff, int in_mach_services)
{
	if (depth > 64 || o->err) {
		return 0;
	}
	if (resolve_ff) {
		idx = bp_resolve_ff(bp, idx, 0);
		if (idx == BP_OMIT) {
			return 1;
		}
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
		if (nb > 16 || nb > bp->off_tbl - off) {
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
		if ((nb != 4 && nb != 8) || nb > bp->off_tbl - off) {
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
		if (8 > bp->off_tbl - off) {
			return 0;
		}
		union { uint64_t u; double d; } u;
		u.u = be_u(bp->buf + off, 8);
		ob_str(o, "<date>");
		ob_cf_date(o, u.d);
		ob_str(o, "</date>");
		return 1;
	}
	if (hi == 0x40) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || n > bp->off_tbl - off) {
			return 0;
		}
		ob_str(o, "<data>");
		ob_b64(o, bp->buf + off, (size_t)n);
		ob_str(o, "</data>");
		return 1;
	}
	if (hi == 0x50 || hi == 0x70) {
		uint64_t n;
		if (!bp_read_len(bp, &off, lo, &n) || n > bp->off_tbl - off) {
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
			if (resolve_ff) {
				r = bp_resolve_ff(bp, r, 0);
				if (r == BP_OMIT) {
					continue;
				}
			}
			if (!bp_emit(bp, r, o, depth + 1, 0, 0, 0, 0, 0, resolve_ff, 0)) {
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
		if (is_top && keepalive_job) {
			ob_str(o, "<key>KeepAlive</key><true/>");
		}
		int saw_env = 0, saw_stdout = 0, saw_stderr = 0;
		for (uint64_t i = 0; i < n; i++) {
			uint64_t kr = be_u(bp->buf + off + i * bp->ref_sz, bp->ref_sz);
			uint64_t vr = be_u(bp->buf + off + (n + i) * bp->ref_sz, bp->ref_sz);
			if (resolve_ff) {
				vr = bp_resolve_ff(bp, vr, 0);
				if (vr == BP_OMIT) {
					continue;
				}
				if (in_mach_services) {
					int bval = 1;
					if (bp_is_bool(bp, vr, &bval) && !bval) {
						continue;
					}
				}
			}
			int child_ms = 0;
			const char *ks = NULL;
			size_t klen = 0;
			if (bp_get_ascii_str(bp, kr, &ks, &klen)) {
				if (is_top && should_drop_top_key(ks, klen, core, fairplay)) {
					continue;
				}
				if (is_top && keepalive_job &&
				    (key_eq(ks, klen, "KeepAlive") || key_eq(ks, klen, "EnablePressuredExit"))) {
					continue;
				}
				if (is_top && key_eq(ks, klen, "MachServices")) {
					child_ms = 1;
				}
				if (is_top && klen == 15 && memcmp(ks, "StandardOutPath", 15) == 0) {
					saw_stdout = 1;
				}
				if (is_top && klen == 17 && memcmp(ks, "StandardErrorPath", 17) == 0) {
					saw_stderr = 1;
				}
				if (is_top && (disable_sil || bt_env_job) && klen == 20 && memcmp(ks, "EnvironmentVariables", 20) == 0) {
					/* Emit EnvironmentVariables dict with required overrides appended */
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
								if (resolve_ff) {
									evr = bp_resolve_ff(bp, evr, 0);
									if (evr == BP_OMIT) {
										continue;
									}
								}
								const char *eks = NULL;
								size_t eklen = 0;
								if (bp_get_ascii_str(bp, ekr, &eks, &eklen)) {
									if (disable_sil && eklen == 27 && memcmp(eks, "CA_DISABLE_SECURE_INDICATOR", 27) == 0) {
										continue;
									}
									if (bt_env_job && (
									    key_eq(eks, eklen, "BT_HCI_TRANSPORT") ||
									    key_eq(eks, eklen, "BT_CHIP") ||
									    key_eq(eks, eklen, "OS_ACTIVITY_DT_MODE"))) {
										continue;
									}
									ob_str(o, "<key>");
									ob_xml_esc(o, eks, eklen);
									ob_str(o, "</key>");
									if (!bp_emit(bp, evr, o, depth + 2, 0, 0, 0, 0, 0, resolve_ff, 0)) {
										return 0;
									}
								}
							}
							if (disable_sil) {
								ob_str(o, "<key>CA_DISABLE_SECURE_INDICATOR</key><string>1</string>");
							}
							if (bt_env_job) {
								ob_str(o, "<key>BT_HCI_TRANSPORT</key><string>H4:POSIX</string>"
								          "<key>BT_CHIP</key><string>ACI BT</string>");
							}
							ob_str(o, "</dict>");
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
			if (!bp_emit(bp, vr, o, depth + 1, 0, 0, 0, 0, 0, resolve_ff, child_ms)) {
				return 0;
			}
		}
		if (is_top && (disable_sil || bt_env_job) && !saw_env) {
			ob_str(o, "<key>EnvironmentVariables</key><dict>");
			if (disable_sil) {
				ob_str(o, "<key>CA_DISABLE_SECURE_INDICATOR</key><string>1</string>");
			}
			if (bt_env_job) {
				ob_str(o, "<key>BT_HCI_TRANSPORT</key><string>H4:POSIX</string>"
				          "<key>BT_CHIP</key><string>ACI BT</string>");
			}
			ob_str(o, "</dict>");
		}
		if (is_top && fairplay) {
			ob_str(o, "<key>KeepAlive</key><false/><key>ThrottleInterval</key><integer>600</integer>");
		}
		if (is_top && console_io) {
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

static int g_last_job_ms_count;

/* Emit a single plist (bplist00 or XML1) as a <dict>...</dict> into o. Returns 1 if emitted. */
static int
emit_job_plist(const uint8_t *in, size_t in_len, const char *filename,
    const char *dir_prefix, struct obuf *o)
{
	int core = is_core_job(filename);
	int dis_sil = needs_disable_sil(filename);
	int con_io = needs_console_io(filename);
	int fp = is_fairplayd(filename);
	g_last_job_ms_count = -1;

	if (in_len >= 40 && memcmp(in, "bplist00", 8) == 0) {
		struct bp bp;
		if (!bp_init(&bp, in, in_len)) {
			return 0;
		}
		int active_ms = 0;
		if (bp_job_should_skip(&bp, core, &active_ms)) {
			return 0;
		}
		g_last_job_ms_count = active_ms;
		size_t mark = o->len;
		ob_str(o, "<key>");
		ob_xml_esc(o, dir_prefix, strlen(dir_prefix));
		ob_xml_esc(o, filename, strlen(filename));
		ob_str(o, "</key>\n");
		keepalive_job = strcmp(filename, "com.apple.configd.plist") == 0;
		keep_launch_events_job = needs_launch_events(filename);
		bt_env_job = needs_bt_env(filename);
		int emitted = bp_emit(&bp, bp.top_obj, o, 0, 1, core, dis_sil, fp, con_io, 1, 0);
		keepalive_job = 0;
		keep_launch_events_job = 0;
		bt_env_job = 0;
		if (!emitted || o->err) {
			o->len = mark;
			return 0;
		}
		ob_ch(o, '\n');
		if (o->err) {
			o->len = mark;
			return 0;
		}
		return 1;
	}

	/* XML plist fallback: extract outermost <dict>...</dict> (skip non-core jobs without MachServices) */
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
	size_t dlen = (size_t)(end - start);
	if (!core) {
		static const char ms_tag[] = "<key>MachServices</key>";
		size_t tlen = sizeof(ms_tag) - 1;
		int has_ms = 0;
		for (size_t i = 0; i + tlen <= dlen; i++) {
			if (memcmp(start + i, ms_tag, tlen) == 0) {
				has_ms = 1;
				break;
			}
		}
		if (!has_ms) {
			return 0;
		}
	}
	size_t mark = o->len;
	ob_str(o, "<key>");
	ob_xml_esc(o, dir_prefix, strlen(dir_prefix));
	ob_xml_esc(o, filename, strlen(filename));
	ob_str(o, "</key>\n");
	ob_put(o, start, dlen);
	ob_ch(o, '\n');
	if (o->err) {
		o->len = mark;
		return 0;
	}
	return 1;
}

/*
 * Emit all top-level keys from Apple's native bplist00 launchd.plist EXCEPT
 * "LaunchDaemons" (matching K90 mkcache.py: preserve AppExtensions, Symlinks,
 * SystemLibraryTreeState, LaunchAgents, etc. verbatim so launchd discovers
 * framework XPCServices like MTLCompilerService.xpc and widget .appex).
 * Returns the number of preserved keys (>= 0), or -1 on parse/emit failure.
 */
static int
emit_native_other_keys(const uint8_t *buf, size_t len, struct obuf *o,
    int *saw_launch_agents_out, char *keys_log, size_t keys_log_cap)
{
	if (saw_launch_agents_out) {
		*saw_launch_agents_out = 0;
	}
	if (keys_log && keys_log_cap > 0) {
		keys_log[0] = '\0';
	}
	struct bp bp;
	if (!bp_init(&bp, buf, len)) {
		return -1;
	}
	size_t off;
	if (!bp_obj_off(&bp, bp.top_obj, &off)) {
		return -1;
	}
	uint8_t m = bp.buf[off++];
	if ((m & 0xf0) != 0xd0) {
		return -1;
	}
	uint64_t n;
	if (!bp_read_len(&bp, &off, m & 0x0f, &n) || n > (bp.off_tbl - off) / (2 * bp.ref_sz)) {
		return -1;
	}
	size_t mark = o->len;
	size_t log_pos = 0;
	int preserved = 0;
	for (uint64_t i = 0; i < n; i++) {
		uint64_t kr = be_u(bp.buf + off + i * bp.ref_sz, bp.ref_sz);
		uint64_t vr = be_u(bp.buf + off + (n + i) * bp.ref_sz, bp.ref_sz);
		const char *ks = NULL;
		size_t klen = 0;
		if (!bp_get_ascii_str(&bp, kr, &ks, &klen)) {
			o->len = mark;
			return -1;
		}
		if (key_eq(ks, klen, "LaunchDaemons")) {
			continue;
		}
		if (saw_launch_agents_out && key_eq(ks, klen, "LaunchAgents")) {
			*saw_launch_agents_out = 1;
		}
		ob_str(o, "<key>");
		ob_xml_esc(o, ks, klen);
		ob_str(o, "</key>\n");
		if (!bp_emit(&bp, vr, o, 1, 0, 0, 0, 0, 0, 0, 0) || o->err) {
			o->len = mark;
			return -1;
		}
		ob_ch(o, '\n');
		if (o->err) {
			o->len = mark;
			return -1;
		}
		preserved++;
		if (keys_log && keys_log_cap > 0) {
			size_t need = (log_pos > 0 ? 1 : 0) + klen;
			if (log_pos + need < keys_log_cap - 1) {
				if (log_pos > 0) {
					keys_log[log_pos++] = ' ';
				}
				memcpy(keys_log + log_pos, ks, klen);
				log_pos += klen;
				keys_log[log_pos] = '\0';
			}
		}
	}
	return preserved;
}

#ifdef HOST_TEST
int
main(int argc, char **argv)
{
	if (argc < 2) {
		return 2;
	}
	const char *native_path = NULL;
	const char *ff_dir = NULL;
	int first_job = 1;
	while (first_job < argc) {
		if (first_job + 1 < argc && strcmp(argv[first_job], "--native") == 0) {
			native_path = argv[first_job + 1];
			first_job += 2;
		} else if (first_job + 1 < argc && strcmp(argv[first_job], "--feature-flags") == 0) {
			ff_dir = argv[first_job + 1];
			first_job += 2;
		} else if (strcmp(argv[first_job], "--bt") == 0) {
			g_native_bt = 1;
			first_job += 1;
		} else if (strcmp(argv[first_job], "--bb") == 0) {
			g_native_bb = 1;
			first_job += 1;
		} else if (strcmp(argv[first_job], "--display-nognss") == 0) {
			g_display_nognss = 1;
			first_job += 1;
		} else if (strcmp(argv[first_job], "--gpsd-compat") == 0) {
			g_gpsd_compat = 1;
			first_job += 1;
		} else {
			break;
		}
	}
	static uint8_t ibuf[1024 * 1024];
	if (ff_dir) {
		load_feature_flags_dir(ff_dir, ibuf, sizeof(ibuf));
	}
	static char outbuf[16 * 1024 * 1024];
	struct obuf o = { outbuf, 0, sizeof(outbuf), 0 };
	ob_str(&o, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
	           "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
	           "<plist version=\"1.0\">\n<dict>\n<key>LaunchDaemons</key>\n<dict>\n");
	for (int i = first_job; i < argc; i++) {
		int fd = open(argv[i], O_RDONLY);
		if (fd < 0) continue;
		ssize_t n = read(fd, ibuf, sizeof(ibuf));
		close(fd);
		if (n <= 0) continue;
		const char *base = strrchr(argv[i], '/');
		base = base ? base + 1 : argv[i];
		if (is_denied(base)) continue;
		emit_job_plist(ibuf, (size_t)n, base, "/System/Library/LaunchDaemons/", &o);
	}
	ob_str(&o, "</dict>\n");
	int saw_agents = 0;
	if (native_path) {
		struct stat nst;
		int nfd = open(native_path, O_RDONLY);
		if (nfd < 0 || fstat(nfd, &nst) != 0 || nst.st_size <= 0) {
			if (nfd >= 0) close(nfd);
			return 3;
		}
		uint8_t *nbuf = malloc((size_t)nst.st_size);
		if (!nbuf) {
			close(nfd);
			return 4;
		}
		size_t got = 0;
		while (got < (size_t)nst.st_size) {
			ssize_t r = read(nfd, nbuf + got, (size_t)nst.st_size - got);
			if (r <= 0) break;
			got += (size_t)r;
		}
		close(nfd);
		char klog[512];
		int np = (got == (size_t)nst.st_size)
		    ? emit_native_other_keys(nbuf, got, &o, &saw_agents, klog, sizeof(klog))
		    : -1;
		free(nbuf);
		if (np < 0) return 5;
	}
	if (!saw_agents) {
		ob_str(&o, "<key>LaunchAgents</key>\n<dict/>\n");
	}
	ob_str(&o, "</dict>\n</plist>\n");
	if (o.err) return 1;
	if (write(1, o.data, o.len) < 0) return 1;
	return 0;
}
#else

static int
path_join(char *dst, size_t cap, const char *a, const char *b)
{
	size_t la = strlen(a), lb = strlen(b);
	if (la + lb + 1 > cap) {
		dst[0] = 0;
		return 0;
	}
	memcpy(dst, a, la);
	memcpy(dst + la, b, lb + 1);
	return 1;
}

static int
copy_file_mode(const char *src, const char *dst, int mode, uint8_t *tmp, size_t tmp_sz)
{
	int sfd = open(src, O_RDONLY, 0);
	if (sfd < 0) {
		return -1;
	}
	struct stat sst;
	if (fstat(sfd, &sst) != 0 || (sst.st_mode & S_IFMT) != S_IFREG) {
		close(sfd);
		return -1;
	}
	int dfd = open(dst, O_WRONLY | O_CREAT | O_TRUNC, mode);
	if (dfd < 0) {
		close(sfd);
		return -1;
	}
	ssize_t n;
	int total = 0;
	int is_macho = 0;
	while ((n = read(sfd, tmp, tmp_sz)) > 0) {
		if (total == 0 && n >= 4 &&
		    tmp[0] == 0xcf && tmp[1] == 0xfa && tmp[2] == 0xed && tmp[3] == 0xfe) {
			is_macho = 1;
		}
		ssize_t off = 0;
		while (off < n) {
			ssize_t w = write(dfd, tmp + off, (size_t)(n - off));
			if (w <= 0) {
				close(sfd);
				close(dfd);
				unlink(dst);
				return -1;
			}
			off += w;
			total += (int)w;
		}
	}
	close(sfd);
	close(dfd);
	if (n < 0) {
		unlink(dst);
		return -1;
	}
	chmod(dst, is_macho ? 0755 : mode);
	return total;
}

static int
copy_file_raw(const char *src, const char *dst, uint8_t *tmp, size_t tmp_sz)
{
	return copy_file_mode(src, dst, 0644, tmp, tmp_sz);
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
			if (!path_join(sp, sizeof(sp), src_dir, de->d_name) ||
			    !path_join(dp, sizeof(dp), dst_dir, de->d_name)) {
				continue;
			}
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
copy_bundle_tree(const char *src_dir, const char *dst_dir, uint8_t *tmp, size_t tmp_sz, int depth)
{
	if (depth > 4) {
		return 0;
	}
	int dfd = open(src_dir, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	mkdir(dst_dir, 0755);
	chmod(dst_dir, 0755);
	char dbuf[4096];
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
			char sp[512], dp[512];
			if (!path_join(sp, sizeof(sp), src_dir, de->d_name) ||
			    !path_join(dp, sizeof(dp), dst_dir, de->d_name)) {
				continue;
			}
			struct stat lst;
			if (lstat(sp, &lst) != 0) {
				continue;
			}
			if ((lst.st_mode & S_IFMT) == S_IFLNK) {
				char target[384];
				ssize_t rl = readlink(sp, target, sizeof(target) - 1);
				if (rl > 0) {
					target[rl] = '\0';
					unlink(dp);
					if (symlink(target, dp) == 0) {
						copied++;
					}
				}
				continue;
			}
			if ((lst.st_mode & S_IFMT) == S_IFDIR) {
				char sp_sl[516], dp_sl[516];
				if (path_join(sp_sl, sizeof(sp_sl), sp, "/") &&
				    path_join(dp_sl, sizeof(dp_sl), dp, "/")) {
					copied += copy_bundle_tree(sp_sl, dp_sl, tmp, tmp_sz, depth + 1);
				}
				continue;
			}
			if ((lst.st_mode & S_IFMT) != S_IFREG || lst.st_size > 4 * 1024 * 1024) {
				continue;
			}
			int mode = (lst.st_mode & 0111) ? 0755 : 0644;
			if (copy_file_mode(sp, dp, mode, tmp, tmp_sz) >= 0) {
				copied++;
			}
		}
	}
	close(dfd);
	return copied;
}

static int
copy_tunings_tree(const char *src_dir, const char *dst_dir,
    const char *board_lo, const char *board_hi, uint8_t *tmp, size_t tmp_sz, int depth)
{
	if (depth > 3) {
		return 0;
	}
	int dfd = open(src_dir, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	mkdir(dst_dir, 0755);
	chmod(dst_dir, 0755);
	char dbuf[4096];
	off_t pos = 0;
	ssize_t n;
	int copied = 0;
	size_t blo_len = strlen(board_lo);
	size_t bhi_len = strlen(board_hi);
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
			size_t nl = strlen(de->d_name);
			if (nl >= 9 && memcmp(de->d_name + nl - 9, ".mlmodelc", 9) == 0) {
				continue;
			}
			char sp[512], dp[512];
			if (!path_join(sp, sizeof(sp), src_dir, de->d_name) ||
			    !path_join(dp, sizeof(dp), dst_dir, de->d_name)) {
				continue;
			}
			struct stat est;
			if (stat(sp, &est) != 0) {
				continue;
			}
			if ((est.st_mode & S_IFMT) == S_IFDIR) {
				char sp_sl[516], dp_sl[516];
				if (path_join(sp_sl, sizeof(sp_sl), sp, "/") &&
				    path_join(dp_sl, sizeof(dp_sl), dp, "/")) {
					copied += copy_tunings_tree(sp_sl, dp_sl, board_lo, board_hi, tmp, tmp_sz, depth + 1);
				}
				continue;
			}
			if ((est.st_mode & S_IFMT) != S_IFREG || est.st_size > 4 * 1024 * 1024) {
				continue;
			}
			if (copy_file_raw(sp, dp, tmp, tmp_sz) >= 0) {
				copied++;
			}
			/*
			 * Mirror <board>_<rest> (e.g. d93_actuator_general) to BOTH the legacy lower/upper names
			 * plus <rest> (actuator_general for the acoustic-id dir), and mirror unprefixed VAD strips
			 * (actuator_general) to the legacy name, so VirtualAudio always finds its strips under both
			 * the acoustic-id directory and the legacy directory. The two names are profile macros
			 * (HAKIOS_PRODUCT_TUNINGS_LEGACY_LOWER / _UPPER).
			 */
			if (blo_len > 0 && strncmp(de->d_name, board_lo, blo_len) == 0 && de->d_name[blo_len] == '_') {
				char alt_name[256], ap[512], bare_p[512];
				if (path_join(alt_name, sizeof(alt_name), HAKIOS_PRODUCT_TUNINGS_LEGACY_LOWER, de->d_name + blo_len) &&
				    path_join(ap, sizeof(ap), dst_dir, alt_name) &&
				    copy_file_raw(sp, ap, tmp, tmp_sz) >= 0) {
					copied++;
				}
				if (de->d_name[blo_len + 1] != '\0' &&
				    path_join(bare_p, sizeof(bare_p), dst_dir, de->d_name + blo_len + 1) &&
				    copy_file_raw(sp, bare_p, tmp, tmp_sz) >= 0) {
					copied++;
				}
			} else if (bhi_len > 0 && strncmp(de->d_name, board_hi, bhi_len) == 0 && de->d_name[bhi_len] == '_') {
				char alt_name[256], ap[512], bare_p[512];
				if (path_join(alt_name, sizeof(alt_name), HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER, de->d_name + bhi_len) &&
				    path_join(ap, sizeof(ap), dst_dir, alt_name) &&
				    copy_file_raw(sp, ap, tmp, tmp_sz) >= 0) {
					copied++;
				}
				if (de->d_name[bhi_len + 1] != '\0' &&
				    path_join(bare_p, sizeof(bare_p), dst_dir, de->d_name + bhi_len + 1) &&
				    copy_file_raw(sp, bare_p, tmp, tmp_sz) >= 0) {
					copied++;
				}
			} else if (strncmp(de->d_name, HAKIOS_TUNINGS_LEGACY_PREFIX_LO, sizeof(HAKIOS_TUNINGS_LEGACY_PREFIX_LO) - 1) != 0 &&
			    strncmp(de->d_name, HAKIOS_TUNINGS_LEGACY_PREFIX_UP, sizeof(HAKIOS_TUNINGS_LEGACY_PREFIX_UP) - 1) != 0 &&
			    !has_substr(de->d_name, ".")) {
				char alt_name[256], ap[512];
				if (path_join(alt_name, sizeof(alt_name), HAKIOS_TUNINGS_LEGACY_PREFIX_LO, de->d_name) &&
				    path_join(ap, sizeof(ap), dst_dir, alt_name) &&
				    copy_file_raw(sp, ap, tmp, tmp_sz) >= 0) {
					copied++;
				}
			}
		}
	}
	close(dfd);
	return copied;
}

static int
has_space_char(const char *s)
{
	for (; *s != '\0'; s++) {
		if (*s == ' ' || *s == '\t' || *s == ';' || *s == '\n') {
			return 1;
		}
	}
	return 0;
}

static int
word_in_space_list(const char *list, size_t list_len, const char *word)
{
	size_t wlen = strlen(word);
	if (wlen == 0) {
		return 1;
	}
	size_t i = 0;
	while (i < list_len) {
		while (i < list_len && list[i] == ' ') {
			i++;
		}
		size_t start = i;
		while (i < list_len && list[i] != ' ') {
			i++;
		}
		if (i - start == wlen && memcmp(list + start, word, wlen) == 0) {
			return 1;
		}
	}
	return 0;
}

static int
find_app_exec_name(const char *app_dir_slash, const char *stem, char *out, size_t out_sz)
{
	char cand[512];
	struct stat est;
	if (!has_space_char(stem) && path_join(cand, sizeof(cand), app_dir_slash, stem) &&
	    stat(cand, &est) == 0 && (est.st_mode & S_IFMT) == S_IFREG) {
		size_t sl = strlen(stem);
		if (sl > 0 && sl < out_sz) {
			memcpy(out, stem, sl + 1);
			return 1;
		}
	}
	int dfd = open(app_dir_slash, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	char dbuf[4096];
	off_t pos = 0;
	ssize_t n;
	int found = 0;
	while (!found && (n = getdirentries(dfd, dbuf, sizeof(dbuf), &pos)) > 0) {
		for (ssize_t off = 0; off < n && !found;) {
			struct dirent *de = (struct dirent *)(dbuf + off);
			if (de->d_reclen == 0) {
				break;
			}
			off += de->d_reclen;
			if (de->d_name[0] == '.' || has_space_char(de->d_name)) {
				continue;
			}
			if (!path_join(cand, sizeof(cand), app_dir_slash, de->d_name) ||
			    stat(cand, &est) != 0 || (est.st_mode & S_IFMT) != S_IFREG || est.st_size < 16384) {
				continue;
			}
			int fd = open(cand, O_RDONLY, 0);
			if (fd >= 0) {
				uint8_t hdr[4];
				ssize_t rn = read(fd, hdr, 4);
				close(fd);
				if (rn == 4 && hdr[0] == 0xcf && hdr[1] == 0xfa && hdr[2] == 0xed && hdr[3] == 0xfe) {
					size_t dl = strlen(de->d_name);
					if (dl > 0 && dl < out_sz) {
						memcpy(out, de->d_name, dl + 1);
						found = 1;
					}
				}
			}
		}
	}
	close(dfd);
	return found;
}

static int scan_job_dir_as(const char *dir_slash, const char *key_prefix, struct obuf *o, uint8_t *ibuf, size_t ibuf_sz,
    int *seen_out, int *denied_out);

static int
scan_job_dir(const char *dir_slash, struct obuf *o, uint8_t *ibuf, size_t ibuf_sz,
    int *seen_out, int *denied_out)
{
	/* the job's key: its path in launchd's own LaunchDaemons place (launchd wants jobs there) */
	return scan_job_dir_as(dir_slash, "/System/Library/LaunchDaemons/", o, ibuf, ibuf_sz, seen_out, denied_out);
}

static int
scan_job_dir_as(const char *dir_slash, const char *key_prefix, struct obuf *o, uint8_t *ibuf, size_t ibuf_sz,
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
			int is_bb_job = g_native_bb && (
			    has_substr(de->d_name, "CommCenter") ||
			    has_substr(de->d_name, "abm") ||
			    has_substr(de->d_name, "ABM"));
			if (is_denied(de->d_name)) {
				if (is_bb_job) {
					printf("mkxpc: bb-job DENIED %s%s\n", key_prefix, de->d_name);
				}
				(*denied_out)++;
				continue;
			}
			char full[512];
			if (!path_join(full, sizeof(full), dir_slash, de->d_name)) {
				continue;
			}
			int fd = open(full, O_RDONLY, 0);
			if (fd < 0) {
				continue;
			}
			size_t got = 0;
			ssize_t r = 0;
			while (got < ibuf_sz && (r = read(fd, ibuf + got, ibuf_sz - got)) > 0) {
				got += (size_t)r;
			}
			close(fd);
			if (r == 0 && got > 0 && got < ibuf_sz) {
				if (is_bb_job) {
					printf("mkxpc: bb-job %s%s (core=%d len=%zu bp=%d ms=%d lt=%d lf=%d)\n",
					    key_prefix, de->d_name, is_core_job(de->d_name), got,
					    (got >= 8 && memcmp(ibuf, "bplist00", 8) == 0) ? 1 : 0,
					    buf_contains(ibuf, got, "MachServices"),
					    buf_contains(ibuf, got, "_LimitLoadToDeviceTree"),
					    buf_contains(ibuf, got, "_LimitLoadFromDeviceTree"));
				}
				if (g_native_bb && has_substr(de->d_name, "CommCenter") &&
				    buf_contains(ibuf, got, "_LimitLoadFromDeviceTree")) {
					printf("mkxpc: skipping %s (_LimitLoadFromDeviceTree)\n", de->d_name);
					(*denied_out)++;
					continue;
				}
				if (emit_job_plist(ibuf, got, de->d_name, key_prefix, o)) {
					if (has_substr(de->d_name, "haptic") || has_substr(de->d_name, "Haptic") ||
					    has_substr(de->d_name, "audio") || strcmp(de->d_name, "com.apple.wifid.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.wifip2pd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.sharingd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.bluetoothd.plist") == 0 ||
					    strncmp(de->d_name, "com.apple.BTServer.", 19) == 0 ||
					    strcmp(de->d_name, "com.apple.bluetoothuserd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.BlueTool.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.airplayd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.replayd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.mDNSResponder.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.mediaserverd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.mediaplaybackd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.videocodecd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.assetsd.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.cloudphotod.plist") == 0 ||
					    strcmp(de->d_name, "com.apple.mediaanalysisd.plist") == 0 ||
					    has_substr(de->d_name, "gpsd") || has_substr(de->d_name, "locationd") ||
					    strncmp(de->d_name, "com.hakios.", 11) == 0) {
						printf("mkxpc: daemon job %s%s (core=%d ms=%d)\n",
						    key_prefix, de->d_name, is_core_job(de->d_name), g_last_job_ms_count);
					}
					added++;
				} else if (is_bb_job) {
					printf("mkxpc: bb-job EMIT-FAILED %s%s\n", key_prefix, de->d_name);
				}
			}
		}
	}
	close(dfd);
	return added;
}

/* Whitespace-delimited token check against kern.bootargs (avoids substring false positives). */
static int
bootarg_has(const char *s, const char *tok)
{
	size_t n = strlen(tok);
	if (n == 0) {
		return 0;
	}
	const char *p = s;
	while (*p != '\0') {
		while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') {
			p++;
		}
		if (*p == '\0') {
			break;
		}
		const char *start = p;
		while (*p != '\0' && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') {
			p++;
		}
		if ((size_t)(p - start) == n && memcmp(start, tok, n) == 0) {
			return 1;
		}
	}
	return 0;
}

static int
read_bootargs(char *buf, size_t cap)
{
	if (cap == 0) {
		return 0;
	}
	buf[0] = '\0';
	size_t n = cap - 1;
	if (sysctlbyname("kern.bootargs", buf, &n, NULL, 0) != 0) {
		buf[0] = '\0';
		return 0;
	}
	if (n >= cap) {
		n = cap - 1;
	}
	buf[n] = '\0';
	return 1;
}

static void
exec_launchd(char **envp)
{
	char *largv[] = { "/sbin/launchd.ios", NULL };
	execve("/sbin/launchd.ios", largv, envp);
	printf("mkxpc: execve /sbin/launchd.ios failed errno=%d, trying /sbin/launchd.darwin\n", errno);
	largv[0] = "/sbin/launchd.darwin";
	execve("/sbin/launchd.darwin", largv, envp);
	printf("mkxpc: execve /sbin/launchd.darwin failed errno=%d, trying /sbin/launchd\n", errno);
	largv[0] = "/sbin/launchd";
	execve("/sbin/launchd", largv, envp);
	printf("mkxpc: execve /sbin/launchd failed errno=%d\n", errno);
}

static int
alias_cryptex_dir_depth(const char *dst_dir_slash, const char *src_dir_slash, int depth)
{
	int dfd = open(src_dir_slash, O_RDONLY | O_DIRECTORY, 0);
	if (dfd < 0) {
		return 0;
	}
	char dbuf[4096];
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
			if (de->d_name[0] == '.' &&
			    (de->d_name[1] == '\0' || (de->d_name[1] == '.' && de->d_name[2] == '\0'))) {
				continue;
			}
			char dst_path[512], src_path[512], rule[1024];
			if (!path_join(dst_path, sizeof(dst_path), dst_dir_slash, de->d_name) ||
			    !path_join(src_path, sizeof(src_path), src_dir_slash, de->d_name)) {
				continue;
			}
			struct stat est;
			if (stat(dst_path, &est) == 0) {
				if (depth > 0 && (est.st_mode & S_IFMT) == S_IFDIR && ends_with(de->d_name, ".framework")) {
					char dst_sub[520], src_sub[520];
					size_t dl = strlen(dst_path), sl = strlen(src_path);
					if (dl + 2 < sizeof(dst_sub) && sl + 2 < sizeof(src_sub)) {
						memcpy(dst_sub, dst_path, dl);
						dst_sub[dl] = '/';
						dst_sub[dl + 1] = '\0';
						memcpy(src_sub, src_path, sl);
						src_sub[sl] = '/';
						src_sub[sl + 1] = '\0';
						added += alias_cryptex_dir_depth(dst_sub, src_sub, depth - 1);
					}
				}
				continue;
			}
			size_t dlen = strlen(dst_path), slen = strlen(src_path);
			if (dlen + 1 + slen >= sizeof(rule)) {
				continue;
			}
			memcpy(rule, dst_path, dlen);
			rule[dlen] = '=';
			memcpy(rule + dlen + 1, src_path, slen + 1);
			if (sysctlbyname("kern.apfs_synthetic", NULL, NULL, rule, dlen + 1 + slen) == 0) {
				added++;
			}
		}
	}
	close(dfd);
	return added;
}

static int
alias_cryptex_dir(const char *dst_dir_slash, const char *src_dir_slash)
{
	return alias_cryptex_dir_depth(dst_dir_slash, src_dir_slash, 1);
}

int
main(int argc, char **argv, char **envp)
{
	(void)argc;
	(void)argv;

	char ba[1024];
	int have_ba = read_bootargs(ba, sizeof(ba));
	g_native_bb = have_ba && bootarg_has(ba, "bb=1");
	g_native_bt = have_ba && (bootarg_has(ba, "bt=1") || bootarg_has(ba, "bt=2"));
	g_display_nognss = have_ba && bootarg_has(ba, "display_nognss=1") &&
	    bootarg_has(ba, "root_apfs=ufs_darwin2") && !g_native_bb &&
	    !bootarg_has(ba, "gnss_live=1") && !bootarg_has(ba, "gnss_probe=1") &&
	    !bootarg_has(ba, "mkxpc_native=1");
	g_gpsd_compat = have_ba && bootarg_has(ba, "gpsd_compat=1") &&
	    !g_display_nognss && !bootarg_has(ba, "gnss_live=1") &&
	    !bootarg_has(ba, "mkxpc_native=1");

	printf("mkxpc: pid=%d preparing dyld synthetic alias and /System/Library/xpc/launchd.plist (bb=%d bt=%d gpsd_compat=%d)\n",
	    getpid(), g_native_bb, g_native_bt, g_gpsd_compat);

	/* 1. Map /System/Library/Caches/com.apple.dyld -> OS Cryptex */
	static const char dyld_alias[] =
	    "/System/Library/Caches/com.apple.dyld=/System/Cryptexes/OS/System/Library/Caches/com.apple.dyld";
	if (sysctlbyname("kern.apfs_synthetic", NULL, NULL, dyld_alias, sizeof(dyld_alias) - 1) == 0) {
		printf("mkxpc: kern.apfs_synthetic dyld alias ok\n");
	} else {
		printf("mkxpc: kern.apfs_synthetic dyld alias errno=%d\n", errno);
	}

	/* 1b. Expose OS/App Cryptex /usr/lib (esp. libobjc-trampolines.dylib) & Frameworks on root APFS */
	int n_lib = alias_cryptex_dir("/usr/lib/", "/System/Cryptexes/OS/usr/lib/");
	n_lib += alias_cryptex_dir("/usr/lib/", "/System/Cryptexes/App/usr/lib/");
	int n_fw = alias_cryptex_dir("/System/Library/Frameworks/", "/System/Cryptexes/OS/System/Library/Frameworks/");
	n_fw += alias_cryptex_dir("/System/Library/Frameworks/", "/System/Cryptexes/App/System/Library/Frameworks/");
	int n_pfw = alias_cryptex_dir("/System/Library/PrivateFrameworks/", "/System/Cryptexes/OS/System/Library/PrivateFrameworks/");
	n_pfw += alias_cryptex_dir("/System/Library/PrivateFrameworks/", "/System/Cryptexes/App/System/Library/PrivateFrameworks/");
	struct stat tst, pst_pkd;
	int pkd_ok = (stat("/System/Library/PrivateFrameworks/PlugInKitDaemon.framework/PlugInKitDaemon", &pst_pkd) == 0);
	if (stat("/usr/lib/libobjc-trampolines.dylib", &tst) == 0) {
		printf("mkxpc: cryptex aliases lib=%d fw=%d pfw=%d | libobjc-trampolines.dylib READY (%lld B) | PlugInKitDaemon=%s\n",
		    n_lib, n_fw, n_pfw, (long long)tst.st_size, pkd_ok ? "READY" : "MISSING");
	} else {
		printf("mkxpc: cryptex aliases lib=%d fw=%d pfw=%d | libobjc-trampolines.dylib MISSING (errno=%d) | PlugInKitDaemon=%s\n",
		    n_lib, n_fw, n_pfw, errno, pkd_ok ? "READY" : "MISSING");
	}

	/* 2. Allocate scratch buffers (64 MiB demand-paged output for merged native launchd.plist) */
	size_t out_cap = 64 * 1024 * 1024;
	size_t in_cap = 1024 * 1024;
	char *out_mem = mmap(NULL, out_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	uint8_t *in_mem = mmap(NULL, in_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (out_mem == MAP_FAILED || in_mem == MAP_FAILED) {
		printf("mkxpc: mmap failed errno=%d\n", errno);
		if (out_mem != MAP_FAILED) {
			munmap(out_mem, out_cap);
		}
		if (in_mem != MAP_FAILED) {
			munmap(in_mem, in_cap);
		}
		goto run_launchd;
	}

	/* 3. Prepare /private/var/xpc and copy existing /System/Library/xpc/ files */
	mkdir("/private/var/xpc", 0755);
	int xpc_copied = copy_dir_files("/System/Library/xpc/", "/private/var/xpc/", in_mem, in_cap);
	printf("mkxpc: copied %d existing files from /System/Library/xpc/\n", xpc_copied);
	struct stat nst;
	int had_native = stat("/private/var/xpc/launchd.plist", &nst) == 0 && nst.st_size > 0;
	if (had_native) {
		printf("mkxpc: the volume has its own launchd.plist (%lld bytes)\n", (long long)nst.st_size);
	}

	/* 4. Populate /private/var/xpc/launchd.plist atomically (never clobbering native on error) */
	struct stat st;
	int plist_ready = had_native && !g_display_nognss && !g_gpsd_compat;
	int display_filter_ready = 0;
	{
		struct obuf o = { out_mem, 0, out_cap, 0 };
		int want_native = have_ba && bootarg_has(ba, "mkxpc_native=1");
		int from_cryptex = 0;

		if (had_native && want_native) {
			printf("mkxpc: keeping the volume's own launchd.plist (mkxpc_native=1)\n");
		} else {
			if (!g_display_nognss && !g_gpsd_compat && stat("/System/Cryptexes/OS/System/Library/xpc/launchd.plist", &st) == 0 && st.st_size > 0) {
				int sz = copy_file_raw("/System/Cryptexes/OS/System/Library/xpc/launchd.plist",
				    "/private/var/xpc/launchd.plist.tmp", in_mem, in_cap);
				if (sz > 0 && rename("/private/var/xpc/launchd.plist.tmp", "/private/var/xpc/launchd.plist") == 0) {
					printf("mkxpc: launchd.plist taken from the OS cryptex (%d bytes)\n", sz);
					from_cryptex = 1;
					plist_ready = 1;
				} else {
					unlink("/private/var/xpc/launchd.plist.tmp");
					printf("mkxpc: failed to stage OS cryptex launchd.plist (sz=%d errno=%d)\n", sz, errno);
				}
			}

			if (!from_cryptex) {
				int ff_files = load_feature_flags_dir("/System/Library/FeatureFlags/Domain/", in_mem, in_cap);
				ff_files += load_feature_flags_dir("/System/Cryptexes/OS/System/Library/FeatureFlags/Domain/", in_mem, in_cap);
				size_t ff_enabled = 0;
				for (size_t fi = 0; fi < g_ff_count; fi++) {
					if (g_ff_entries[fi].enabled) {
						ff_enabled++;
					}
				}
				printf("mkxpc: loaded %zu feature flags (%zu enabled) from %d domain plist(s); AirPlay/airplayd=%d AirPlay/ugl=%d\n",
				    g_ff_count, ff_enabled, ff_files,
				    ff_lookup("AirPlay/airplayd", 16), ff_lookup("AirPlay/ugl", 11));

				ob_str(&o, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
				           "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
				           "<plist version=\"1.0\">\n<dict>\n<key>LaunchDaemons</key>\n<dict>\n");
				int seen = 0, denied = 0;
				int n_daemons = scan_job_dir("/System/Library/LaunchDaemons/", &o, in_mem, in_cap, &seen, &denied);
				n_daemons += scan_job_dir("/System/Cryptexes/OS/System/Library/LaunchDaemons/", &o, in_mem, in_cap, &seen, &denied);
				int n_angels = scan_job_dir("/System/Library/LaunchAngels/", &o, in_mem, in_cap, &seen, &denied);
				n_angels += scan_job_dir("/System/Cryptexes/OS/System/Library/LaunchAngels/", &o, in_mem, in_cap, &seen, &denied);
				/* our own jobs, staged by the ramdisk (com.hakios.cell: net_test cell, en1's DHCP through configd) */
				int n_ours = scan_job_dir_as("/hakios/etc/launchd/", "/System/Library/LaunchDaemons/", &o, in_mem,
				    in_cap, &seen, &denied);
				if (n_ours > 0) {
					printf("mkxpc: %d job(s) of ours in /hakios/etc/launchd\n", n_ours);
				}
				ob_str(&o, "</dict>\n");

				/*
				 * Preserve all non-LaunchDaemons top-level keys from Apple's pristine
				 * /System/Library/xpc/launchd.plist (SystemLibraryTreeState, AppExtensions,
				 * Symlinks, XPCServices, etc.) just like K90's mkcache.py. Without these,
				 * launchd cannot resolve framework XPC services such as MTLCompilerService.xpc
				 * (breaking AnnibaleMetal CoreAnimation shader specialization) or widget .appex.
				 */
				int saw_agents = 0;
				int preserved_keys = 0;
				char preserved_names[512];
				preserved_names[0] = '\0';
				struct stat orig_st;
				if (stat("/System/Library/xpc/launchd.plist", &orig_st) == 0 &&
				    orig_st.st_size > 40 && orig_st.st_size <= 32 * 1024 * 1024) {
					size_t nsz = (size_t)orig_st.st_size;
					uint8_t *nmem = mmap(NULL, nsz, PROT_READ | PROT_WRITE,
					    MAP_PRIVATE | MAP_ANON, -1, 0);
					if (nmem != MAP_FAILED) {
						int nfd = open("/System/Library/xpc/launchd.plist", O_RDONLY, 0);
						size_t ngot = 0;
						if (nfd >= 0) {
							ssize_t nr;
							while (ngot < nsz && (nr = read(nfd, nmem + ngot, nsz - ngot)) > 0) {
								ngot += (size_t)nr;
							}
							close(nfd);
						}
						if (ngot == nsz) {
							size_t before = o.len;
							int np = emit_native_other_keys(nmem, ngot, &o,
							    &saw_agents, preserved_names, sizeof(preserved_names));
							if (np >= 0) {
								preserved_keys = np;
								printf("mkxpc: preserved %d native keys [%s] (+%zu bytes)\n",
								    np, preserved_names, o.len - before);
							} else {
								printf("mkxpc: WARNING: failed to merge native launchd.plist (%zu bytes, err=%d)\n",
								    nsz, o.err);
							}
						} else {
							printf("mkxpc: WARNING: short read native launchd.plist (%zu/%zu)\n",
							    ngot, nsz);
						}
						munmap(nmem, nsz);
					} else {
						printf("mkxpc: WARNING: mmap native launchd.plist (%zu B) failed errno=%d\n",
						    nsz, errno);
					}
				}
				if (!saw_agents) {
					ob_str(&o, "<key>LaunchAgents</key>\n<dict/>\n");
				}
				ob_str(&o, "</dict>\n</plist>\n");
				printf("mkxpc: scanned %d plists (denied %d) -> emitted %d daemons + %d angels + %d native keys (%zu bytes, err=%d)\n",
				    seen, denied, n_daemons, n_angels, preserved_keys, o.len, o.err);

				if (had_native && (n_daemons + n_angels == 0 || o.err)) {
					printf("mkxpc: no valid generated table, keeping the volume's own launchd.plist\n");
				} else if (!o.err && o.len > 0) {
					int fd = open("/private/var/xpc/launchd.plist.tmp", O_WRONLY | O_CREAT | O_TRUNC, 0644);
					if (fd >= 0) {
						size_t off = 0;
						int werr = 0;
						while (off < o.len) {
							ssize_t w = write(fd, o.data + off, o.len - off);
							if (w <= 0) {
								werr = errno ? errno : 5;
								printf("mkxpc: write launchd.plist failed errno=%d\n", werr);
								break;
							}
							off += (size_t)w;
						}
						close(fd);
						if (!werr && off == o.len &&
						    rename("/private/var/xpc/launchd.plist.tmp", "/private/var/xpc/launchd.plist") == 0) {
							chmod("/private/var/xpc/launchd.plist", 0644);
							plist_ready = 1;
						} else {
							unlink("/private/var/xpc/launchd.plist.tmp");
						}
					} else {
						printf("mkxpc: open /private/var/xpc/launchd.plist.tmp failed errno=%d\n", errno);
					}
				}
			}
		}
	}

	/* 5. Bind /private/var/xpc onto /System/Library/xpc (only if a valid launchd.plist is ready) */
	if (plist_ready) {
		if (mount("bindfs", "/System/Library/xpc", MNT_RDONLY, (void *)"/private/var/xpc") == 0) {
			if (stat("/System/Library/xpc/launchd.plist", &st) == 0) {
				printf("mkxpc: /System/Library/xpc/launchd.plist READY (%lld bytes)\n",
				    (long long)st.st_size);
				display_filter_ready = g_display_nognss && st.st_size > 0 && g_omitted_gnss == 3u;
			} else {
				printf("mkxpc: bindfs ok, but stat launchd.plist failed errno=%d\n", errno);
			}
		} else {
			printf("mkxpc: bindfs /private/var/xpc -> /System/Library/xpc FAILED errno=%d\n", errno);
		}
	} else {
		printf("mkxpc: skipping bindfs: no valid /private/var/xpc/launchd.plist\n");
	}
	if (g_display_nognss) {
		printf("mkxpc: display isolation gpsd=%u locationd=%u ready=%d\n",
		    g_omitted_gnss & 1u, (g_omitted_gnss >> 1) & 1u, display_filter_ready);
		if (!display_filter_ready) {
			/* Do not start a different job set on an isolation failure. */
			for (;;) usleep(1000000);
		}
	} else if (g_gpsd_compat) {
		printf("mkxpc: gpsd_compat=1 active (omitted gpsd=%u, locationd kept)\n",
		    g_omitted_gnss & 1u);
	}

	/* 5b. Mount HakiosMetal.bundle onto /System/Library/Extensions if init.c did not already bind it */
	{
		const char *metal_src = NULL;
		if (stat("/private/preboot/lib/HakiosMetal.bundle/HakiosMetal", &st) == 0) {
			metal_src = "/private/preboot/lib/HakiosMetal.bundle";
		} else if (stat("/hakios/lib/HakiosMetal.bundle/HakiosMetal", &st) == 0) {
			metal_src = "/hakios/lib/HakiosMetal.bundle";
		}
		if (metal_src != NULL &&
		    stat("/System/Library/Extensions/HakiosMetal.bundle/HakiosMetal", &st) != 0) {
			if (stat("/System/Library/Extensions", &st) != 0) {
				static const char ext_dir[] = "/System/Library/Extensions";
				(void)sysctlbyname("kern.apfs_synthetic", NULL, NULL, ext_dir, sizeof(ext_dir) - 1);
			}
			if (stat("/System/Library/Extensions/HakiosMetal.bundle", &st) != 0) {
				static const char bdir[] = "/System/Library/Extensions/HakiosMetal.bundle";
				(void)sysctlbyname("kern.apfs_synthetic", NULL, NULL, bdir, sizeof(bdir) - 1);
			}
			if (mount("bindfs", "/System/Library/Extensions/HakiosMetal.bundle", MNT_RDONLY,
			    (void *)metal_src) == 0 &&
			    stat("/System/Library/Extensions/HakiosMetal.bundle/HakiosMetal", &st) == 0) {
				printf("mkxpc: /System/Library/Extensions/HakiosMetal.bundle READY (%lld B, src=%s)\n",
				    (long long)st.st_size, metal_src);
			} else {
				printf("mkxpc: bindfs %s -> /System/Library/Extensions/HakiosMetal.bundle FAILED errno=%d\n",
				    metal_src, errno);
			}
		} else if (stat("/System/Library/Extensions/HakiosMetal.bundle/HakiosMetal", &st) == 0) {
			printf("mkxpc: /System/Library/Extensions/HakiosMetal.bundle already mounted (%lld B)\n",
			    (long long)st.st_size);
		}
	}

	/* 5c. Ensure EventTimingProfiles/<product>.Default.plist exists (suppresses UIKit Misconfigured Device alert) */
	if (stat(HAKIOS_EVENT_TIMING_DEFAULT_PATH, &st) != 0) {
		if (stat("/System/Library/EventTimingProfiles", &st) != 0) {
			static const char etp_dir[] = "/System/Library/EventTimingProfiles";
			(void)sysctlbyname("kern.apfs_synthetic", NULL, NULL, etp_dir, sizeof(etp_dir) - 1);
		}
		int etp_ok = 0;
		int edfd = open("/System/Library/EventTimingProfiles", O_RDONLY | O_DIRECTORY, 0);
		if (edfd >= 0) {
			char dbuf[4096];
			off_t pos = 0;
			ssize_t dn;
			while (!etp_ok && (dn = getdirentries(edfd, dbuf, sizeof(dbuf), &pos)) > 0) {
				for (ssize_t off = 0; off < dn && !etp_ok;) {
					struct dirent *de = (struct dirent *)(dbuf + off);
					if (de->d_reclen == 0) {
						break;
					}
					off += de->d_reclen;
					size_t nl = strlen(de->d_name);
					if (nl > 14 && memcmp(de->d_name + nl - 14, ".Default.plist", 14) == 0) {
						char src_path[512], rule[768];
						static const char dst_path[] = HAKIOS_EVENT_TIMING_DEFAULT_PATH;
						if (path_join(src_path, sizeof(src_path), "/System/Library/EventTimingProfiles/", de->d_name)) {
							size_t dl = sizeof(dst_path) - 1;
							size_t sl = strlen(src_path);
							if (dl + 1 + sl < sizeof(rule)) {
								memcpy(rule, dst_path, dl);
								rule[dl] = '=';
								memcpy(rule + dl + 1, src_path, sl + 1);
								if (sysctlbyname("kern.apfs_synthetic", NULL, NULL, rule, dl + 1 + sl) == 0 &&
								    stat(dst_path, &st) == 0) {
									printf("mkxpc: " HAKIOS_PRODUCT_EVENT_TIMING_PROFILE " aliased -> %s (%lld B)\n",
									    de->d_name, (long long)st.st_size);
									etp_ok = 1;
								}
							}
						}
					}
				}
			}
			close(edfd);
		}
		if (!etp_ok) {
			mkdir("/private/var/EventTimingProfiles", 0755);
			(void)copy_dir_files("/System/Library/EventTimingProfiles/", "/private/var/EventTimingProfiles/",
			    in_mem, in_cap);
			int efd = open("/private/var/EventTimingProfiles/" HAKIOS_PRODUCT_EVENT_TIMING_PROFILE,
			    O_WRONLY | O_CREAT | O_TRUNC, 0644);
			if (efd >= 0) {
				static const char empty_plist[] =
				    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
				    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
				    "<plist version=\"1.0\">\n<dict/>\n</plist>\n";
				(void)write(efd, empty_plist, sizeof(empty_plist) - 1);
				close(efd);
				chmod("/private/var/EventTimingProfiles/" HAKIOS_PRODUCT_EVENT_TIMING_PROFILE, 0644);
			}
			if (mount("bindfs", "/System/Library/EventTimingProfiles", MNT_RDONLY,
			    (void *)"/private/var/EventTimingProfiles") == 0 &&
			    stat(HAKIOS_EVENT_TIMING_DEFAULT_PATH, &st) == 0) {
				printf("mkxpc: " HAKIOS_EVENT_TIMING_DEFAULT_PATH " READY (bindfs, %lld B)\n",
				    (long long)st.st_size);
			} else {
				printf("mkxpc: EventTimingProfiles " HAKIOS_PRODUCT_EVENT_TIMING_PROFILE " setup FAILED errno=%d\n", errno);
			}
		}
	}

	/* 5d-1. Build unified /System/Library/Audio/Plug-Ins/HAL without child mountpoints (getattrlistbulk-safe) */
	if (stat("/hakios/lib/HakiosAudio.driver/HakiosAudio", &st) == 0 &&
	    stat("/System/Library/Audio/Plug-Ins/HAL", &st) == 0) {
		mkdir("/private/var/AudioHAL", 0755);
		chmod("/private/var/AudioHAL", 0755);
		int hfd = open("/System/Library/Audio/Plug-Ins/HAL", O_RDONLY | O_DIRECTORY, 0);
		int hal_files = 0, stock_drivers = 0, skipped_drivers = 0;
		if (hfd >= 0) {
			char dbuf[4096];
			off_t pos = 0;
			ssize_t dn;
			printf("mkxpc: /System/Library/Audio/Plug-Ins/HAL:");
			while ((dn = getdirentries(hfd, dbuf, sizeof(dbuf), &pos)) > 0) {
				for (ssize_t off = 0; off < dn;) {
					struct dirent *de = (struct dirent *)(dbuf + off);
					if (de->d_reclen == 0) {
						break;
					}
					off += de->d_reclen;
					if (de->d_name[0] == '.') {
						continue;
					}
					printf(" %s", de->d_name);
					if (strcmp(de->d_name, "HakiosAudio.driver") == 0) {
						continue;
					}
					if ((!g_native_bt && strcmp(de->d_name, "BTAudioHALPlugin.driver") == 0) ||
					    strcmp(de->d_name, "usbaudiodxpc.driver") == 0 ||
					    strcmp(de->d_name, "CarPlay.driver") == 0 ||
					    strcmp(de->d_name, "CarPlayHalogen.driver") == 0 ||
					    (g_native_bb && strcmp(de->d_name, "BasebandVoice.driver") == 0)) {
						skipped_drivers++;
						continue;
					}
					char sp[384], dp[384], sp_sl[388], dp_sl[388];
					struct stat dst_st;
					if (path_join(sp, sizeof(sp), "/System/Library/Audio/Plug-Ins/HAL/", de->d_name) &&
					    stat(sp, &dst_st) == 0 && (dst_st.st_mode & S_IFMT) == S_IFDIR &&
					    path_join(dp, sizeof(dp), "/private/var/AudioHAL/", de->d_name) &&
					    path_join(sp_sl, sizeof(sp_sl), sp, "/") &&
					    path_join(dp_sl, sizeof(dp_sl), dp, "/")) {
						hal_files += copy_bundle_tree(sp_sl, dp_sl, in_mem, in_cap, 0);
						stock_drivers++;
					}
				}
			}
			printf("\n");
			close(hfd);
		}
		hal_files += copy_bundle_tree("/hakios/lib/HakiosAudio.driver/",
		    "/private/var/AudioHAL/HakiosAudio.driver/", in_mem, in_cap, 0);
		chmod("/private/var/AudioHAL/HakiosAudio.driver/HakiosAudio", 0755);
		if (mount("bindfs", "/System/Library/Audio/Plug-Ins/HAL", MNT_RDONLY,
		    (void *)"/private/var/AudioHAL") == 0) {
			printf("mkxpc: /System/Library/Audio/Plug-Ins/HAL unified READY (HakiosAudio + %d stock drivers, skipped %d, %d files)\n",
			    stock_drivers, skipped_drivers, hal_files);
			if (g_native_bt) {
				struct stat btst;
				if (stat("/System/Library/Audio/Plug-Ins/HAL/BTAudioHALPlugin.driver/BTAudioHALPlugin", &btst) == 0) {
					printf("mkxpc: BTAudioHALPlugin.driver READY (%lld B, mode=0x%x)\n",
					    (long long)btst.st_size, (unsigned)(btst.st_mode & 0777));
				} else {
					printf("mkxpc: BTAudioHALPlugin.driver MISSING after HAL bindfs (errno=%d)\n", errno);
				}
			}
		} else {
			printf("mkxpc: /System/Library/Audio/Plug-Ins/HAL bindfs FAILED errno=%d\n", errno);
		}
	}

	/*
	 * 5d-2. Ensure BOTH the acoustic-id directory (HAKIOS_TUNINGS_ACOUSTIC_PATH) AND the legacy
	 * directory (HAKIOS_TUNINGS_LEGACY_PATH) exist with the acoustic strips (VAD/*) AND the board's
	 * Haptics configuration (hapticengineconfig.plist). On a stock iOS 26 IPSW the VAD strips live
	 * under an AID* folder while Haptics lives under the board folder, so merging both ensures
	 * VirtualAudio AND AudioToolbox's HapticServerManager find every tuning file. The two directory
	 * names come from the active product profile (tools/hakios_product_profile.h), not from here.
	 */
	{
		char src_aid[64], src_board[64];
		src_aid[0] = '\0';
		src_board[0] = '\0';
		int tfd = open("/Library/Audio/Tunings", O_RDONLY | O_DIRECTORY, 0);
		if (tfd >= 0) {
			char dbuf[4096];
			off_t pos = 0;
			ssize_t dn;
			printf("mkxpc: /Library/Audio/Tunings:");
			while ((dn = getdirentries(tfd, dbuf, sizeof(dbuf), &pos)) > 0) {
				for (ssize_t off = 0; off < dn;) {
					struct dirent *de = (struct dirent *)(dbuf + off);
					if (de->d_reclen == 0) {
						break;
					}
					off += de->d_reclen;
					if (de->d_name[0] == '.') {
						continue;
					}
					printf(" %s", de->d_name);
					if (strcmp(de->d_name, HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR) == 0) {
						memcpy(src_aid, HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR,
						    sizeof(HAKIOS_PRODUCT_TUNINGS_ACOUSTIC_DIR));
					} else if (src_aid[0] == '\0' && strncmp(de->d_name, "AID", 3) == 0) {
						size_t nl = strlen(de->d_name);
						if (nl < sizeof(src_aid)) {
							memcpy(src_aid, de->d_name, nl + 1);
						}
					} else if (src_board[0] == '\0' && strcmp(de->d_name, "Generic") != 0 &&
					    strcmp(de->d_name, "VirtualAudio") != 0 && strcmp(de->d_name, HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER) != 0 &&
					    strncmp(de->d_name, "AID", 3) != 0) {
						char probe_dir[512], probe_sub[512];
						struct stat pst;
						if (path_join(probe_dir, sizeof(probe_dir), "/Library/Audio/Tunings/", de->d_name) &&
						    ((path_join(probe_sub, sizeof(probe_sub), probe_dir, "/Haptics") &&
						      stat(probe_sub, &pst) == 0) ||
						     (path_join(probe_sub, sizeof(probe_sub), probe_dir, "/VAD") &&
						      stat(probe_sub, &pst) == 0))) {
							size_t nl = strlen(de->d_name);
							if (nl < sizeof(src_board)) {
								memcpy(src_board, de->d_name, nl + 1);
							}
						}
					}
				}
			}
			printf("\n");
			close(tfd);
		}
		int need_aid = (stat(HAKIOS_TUNINGS_ACOUSTIC_PATH, &st) != 0);
		int need_v57 = (stat(HAKIOS_TUNINGS_LEGACY_PATH, &st) != 0);
		if ((src_aid[0] != '\0' || src_board[0] != '\0') && (need_aid || need_v57)) {
			mkdir("/private/var/AudioTunings", 0755);
			mkdir(HAKIOS_TUNINGS_STAGE_PATH, 0755);
			int ncopy = 0;
			const char *srcs[2] = { src_aid, src_board };
			for (int si = 0; si < 2; si++) {
				if (srcs[si][0] == '\0') {
					continue;
				}
				char src_root[256], src_sl[260], blo[64], bhi[64];
				size_t bl = strlen(srcs[si]);
				for (size_t i = 0; i < bl; i++) {
					char c = srcs[si][i];
					blo[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
					bhi[i] = (c >= 'a' && c <= 'z') ? (char)(c - 32) : c;
				}
				blo[bl] = '\0';
				bhi[bl] = '\0';
				if (path_join(src_root, sizeof(src_root), "/Library/Audio/Tunings/", srcs[si]) &&
				    path_join(src_sl, sizeof(src_sl), src_root, "/")) {
					ncopy += copy_tunings_tree(src_sl, HAKIOS_TUNINGS_STAGE_PATH "/",
					    blo, bhi, in_mem, in_cap, 0);
				}
			}
			if (need_aid) {
				static const char aid_dir[] = HAKIOS_TUNINGS_ACOUSTIC_PATH;
				(void)sysctlbyname("kern.apfs_synthetic", NULL, NULL, aid_dir, sizeof(aid_dir) - 1);
				if (mount("bindfs", aid_dir, MNT_RDONLY, (void *)HAKIOS_TUNINGS_STAGE_PATH) == 0) {
					printf("mkxpc: " HAKIOS_TUNINGS_ACOUSTIC_PATH " READY from %s+%s (%d files)\n",
					    src_aid[0] ? src_aid : "-", src_board[0] ? src_board : "-", ncopy);
				} else {
					printf("mkxpc: " HAKIOS_TUNINGS_ACOUSTIC_PATH " bindfs FAILED errno=%d\n", errno);
				}
			}
			if (need_v57) {
				static const char v57_dir[] = HAKIOS_TUNINGS_LEGACY_PATH;
				(void)sysctlbyname("kern.apfs_synthetic", NULL, NULL, v57_dir, sizeof(v57_dir) - 1);
				if (mount("bindfs", v57_dir, MNT_RDONLY, (void *)HAKIOS_TUNINGS_STAGE_PATH) == 0) {
					printf("mkxpc: " HAKIOS_TUNINGS_LEGACY_PATH " READY from %s+%s (%d files)\n",
					    src_aid[0] ? src_aid : "-", src_board[0] ? src_board : "-", ncopy);
				} else {
					printf("mkxpc: " HAKIOS_TUNINGS_LEGACY_PATH " bindfs FAILED errno=%d\n", errno);
				}
			}
			if (stat(HAKIOS_TUNINGS_LEGACY_PATH "/Haptics/hapticengineconfig.plist", &st) == 0) {
				printf("mkxpc: " HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER "/Haptics/hapticengineconfig.plist READY (%lld B)\n",
				    (long long)st.st_size);
			} else {
				printf("mkxpc: WARNING: " HAKIOS_PRODUCT_TUNINGS_LEGACY_UPPER "/Haptics/hapticengineconfig.plist MISSING (errno=%d)\n", errno);
			}
		}
	}

	/* 5e. Alias Cryptex App bundles (e.g. MobileSafari.app) into /Applications and report inventory */
	{
		int cfd = open("/System/Cryptexes/App/System/Applications", O_RDONLY | O_DIRECTORY, 0);
		int cryptex_bound = 0;
		if (cfd >= 0) {
			char dbuf[4096];
			off_t pos = 0;
			ssize_t dn;
			while ((dn = getdirentries(cfd, dbuf, sizeof(dbuf), &pos)) > 0) {
				for (ssize_t off = 0; off < dn;) {
					struct dirent *de = (struct dirent *)(dbuf + off);
					if (de->d_reclen == 0) {
						break;
					}
					off += de->d_reclen;
					size_t nl = strlen(de->d_name);
					if (nl < 5 || memcmp(de->d_name + nl - 4, ".app", 4) != 0) {
						continue;
					}
					char dst_p[320], src_p[384], rule[768];
					if (path_join(dst_p, sizeof(dst_p), "/Applications/", de->d_name) &&
					    stat(dst_p, &st) != 0 &&
					    path_join(src_p, sizeof(src_p), "/System/Cryptexes/App/System/Applications/", de->d_name)) {
						size_t dl = strlen(dst_p), sl = strlen(src_p);
						if (dl + 1 + sl < sizeof(rule)) {
							memcpy(rule, dst_p, dl);
							rule[dl] = '=';
							memcpy(rule + dl + 1, src_p, sl + 1);
							if (sysctlbyname("kern.apfs_synthetic", NULL, NULL, rule, dl + 1 + sl) == 0) {
								cryptex_bound++;
							}
						}
					}
				}
			}
			close(cfd);
		}
		int afd = open("/Applications", O_RDONLY | O_DIRECTORY, 0);
		int app_cnt = 0;
		if (afd >= 0) {
			char dbuf[4096];
			off_t pos = 0;
			ssize_t dn;
			printf("mkxpc: /Applications (cryptex+%d):", cryptex_bound);
			while ((dn = getdirentries(afd, dbuf, sizeof(dbuf), &pos)) > 0) {
				for (ssize_t off = 0; off < dn;) {
					struct dirent *de = (struct dirent *)(dbuf + off);
					if (de->d_reclen == 0) {
						break;
					}
					off += de->d_reclen;
					size_t nl = strlen(de->d_name);
					if (nl >= 5 && memcmp(de->d_name + nl - 4, ".app", 4) == 0) {
						if (app_cnt < 10) {
							printf(" %s", de->d_name);
						}
						app_cnt++;
					}
				}
			}
			printf(" (total=%d)\n", app_cnt);
			close(afd);
		}
	}

	/* 5f. Expand @apps placeholder in kern.exec_inject so Preferences & all apps receive cb_barrier.c/uncaught.c */
	{
		static char cur_inj[4096];
		static char apps_list[2800];
		static char new_inj[4096];
		size_t cur_len = sizeof(cur_inj) - 1;
		if (sysctlbyname("kern.exec_inject", cur_inj, &cur_len, NULL, 0) == 0 && cur_len > 0) {
			cur_inj[cur_len] = '\0';
			while (cur_len > 0 && cur_inj[cur_len - 1] == '\0') {
				cur_len--;
			}
			if (has_substr(cur_inj, "@apps")) {
				size_t alen = 0;
				int exec_cnt = 0;
				static const char *const seed_apps[] = {
					"Compass", "Measure", "Maps", "Weather", "Camera",
					"MobileTimer", "MobileCal", "VoiceMemos", "MobileNotes",
					"Preferences", "MobilePhone", "MobileSafari", "Photos",
					"SharingUIService", "SharingViewService", "AirDrop"
				};
				/* Locate the @apps line slice in cur_inj so already-listed names are not duplicated */
				const char *tok_at = NULL;
				for (size_t ci = 0; ci + 5 <= cur_len; ci++) {
					if (memcmp(cur_inj + ci, "@apps", 5) == 0 &&
					    (ci == 0 || cur_inj[ci - 1] == ' ') &&
					    (ci + 5 == cur_len || cur_inj[ci + 5] == ' ' || cur_inj[ci + 5] == ';')) {
						tok_at = cur_inj + ci;
						break;
					}
				}
				const char *line_start = tok_at;
				const char *line_end = tok_at;
				if (tok_at != NULL) {
					while (line_start > cur_inj && line_start[-1] != ';') {
						line_start--;
					}
					while (*line_end != '\0' && *line_end != ';') {
						line_end++;
					}
				}
				size_t line_len = tok_at != NULL ? (size_t)(line_end - line_start) : 0;
				for (size_t si = 0; si < sizeof(seed_apps) / sizeof(seed_apps[0]); si++) {
					if (tok_at != NULL && word_in_space_list(line_start, line_len, seed_apps[si])) {
						continue;
					}
					if (word_in_space_list(apps_list, alen, seed_apps[si])) {
						continue;
					}
					size_t wl = strlen(seed_apps[si]);
					if (alen + 1 + wl < sizeof(apps_list)) {
						if (alen > 0) {
							apps_list[alen++] = ' ';
						}
						memcpy(apps_list + alen, seed_apps[si], wl);
						alen += wl;
						apps_list[alen] = '\0';
						exec_cnt++;
					}
				}
				int afd = open("/Applications", O_RDONLY | O_DIRECTORY, 0);
				if (afd >= 0) {
					char dbuf[4096];
					off_t pos = 0;
					ssize_t dn;
					while ((dn = getdirentries(afd, dbuf, sizeof(dbuf), &pos)) > 0) {
						for (ssize_t off = 0; off < dn;) {
							struct dirent *de = (struct dirent *)(dbuf + off);
							if (de->d_reclen == 0) {
								break;
							}
							off += de->d_reclen;
							size_t nl = strlen(de->d_name);
							if (nl < 5 || nl >= 128 || memcmp(de->d_name + nl - 4, ".app", 4) != 0 ||
							    strcmp(de->d_name, "Setup.app") == 0) {
								continue;
							}
							char stem[128], app_dir[384], app_sl[388], exec_name[128];
							memcpy(stem, de->d_name, nl - 4);
							stem[nl - 4] = '\0';
							if (!path_join(app_dir, sizeof(app_dir), "/Applications/", de->d_name) ||
							    !path_join(app_sl, sizeof(app_sl), app_dir, "/") ||
							    !find_app_exec_name(app_sl, stem, exec_name, sizeof(exec_name))) {
								continue;
							}
							if ((tok_at != NULL && word_in_space_list(line_start, line_len, exec_name)) ||
							    word_in_space_list(apps_list, alen, exec_name)) {
								continue;
							}
							size_t wl = strlen(exec_name);
							if (alen + 1 + wl + 1 >= sizeof(apps_list)) {
								break;
							}
							apps_list[alen++] = ' ';
							memcpy(apps_list + alen, exec_name, wl);
							alen += wl;
							apps_list[alen] = '\0';
							exec_cnt++;
						}
					}
					close(afd);
				}
				/* Budget available room for @apps expansion so new_inj strictly fits < 4096 */
				size_t base_no_tok = cur_len >= 5 ? cur_len - 5 : cur_len;
				while (alen > 0 && base_no_tok + alen >= sizeof(new_inj) - 1) {
					while (alen > 0 && apps_list[alen - 1] != ' ') {
						alen--;
					}
					while (alen > 0 && apps_list[alen - 1] == ' ') {
						alen--;
					}
					apps_list[alen] = '\0';
				}
				size_t out_pos = 0;
				for (size_t ci = 0; ci < cur_len;) {
					if (ci + 5 <= cur_len && memcmp(cur_inj + ci, "@apps", 5) == 0 &&
					    (ci == 0 || cur_inj[ci - 1] == ' ') &&
					    (ci + 5 == cur_len || cur_inj[ci + 5] == ' ' || cur_inj[ci + 5] == ';')) {
						if (out_pos + alen < sizeof(new_inj) - 1) {
							memcpy(new_inj + out_pos, apps_list, alen);
							out_pos += alen;
						}
						ci += 5;
					} else {
						if (out_pos + 1 < sizeof(new_inj) - 1) {
							new_inj[out_pos++] = cur_inj[ci];
						}
						ci++;
					}
				}
				new_inj[out_pos] = '\0';
				if (sysctlbyname("kern.exec_inject", NULL, NULL, new_inj, out_pos) == 0) {
					printf("mkxpc: expanded @apps -> %d app executables (%u B) in kern.exec_inject\n",
					    exec_cnt, (unsigned)out_pos);
				} else {
					printf("mkxpc: kern.exec_inject update FAILED errno=%d\n", errno);
				}
			}
		}
	}

	munmap(out_mem, out_cap);
	munmap(in_mem, in_cap);

	/* Diagnostics & optional boot_log / hold / child modes */
	{
		struct stat pst;

		if (have_ba) {
			printf("mkxpc: kern.bootargs = %s\n", ba);
		} else {
			printf("mkxpc: kern.bootargs: sysctlbyname failed\n");
		}
		if (stat("/private/var/keybags/persona.kb", &pst) == 0) {
			printf("mkxpc: persona.kb present (%lld bytes)\n", (long long)pst.st_size);
		} else {
			printf("mkxpc: persona.kb MISSING at /private/var/keybags -- usermanagerd will abort\n");
		}
		if (have_ba && bootarg_has(ba, "mkxpc_hold=1")) {
			int console = open("/dev/console", O_WRONLY, 0);
			if (console >= 0) {
				dup2(console, 1);
				dup2(console, 2);
				if (console > 2) {
					close(console);
				}
			}
			printf("mkxpc: holding (mkxpc_hold=1); launchd is not started\n");
			for (;;) {
				usleep(1000000);
			}
		}
		/*
		 * boot_log_dump=1 MUST run before boot_log=1 (which truncates the log) so both flags can
		 * coexist safely, and uses /private/var/log/hakios-boot.log (matching init.c, outside /private/var/xpc).
		 */
		if (have_ba && bootarg_has(ba, "boot_log_dump=1")) {
			static char log[32768];
			int console = open("/dev/console", O_WRONLY, 0);
			if (console >= 0) {
				dup2(console, 1);
				dup2(console, 2);
				if (console > 2) {
					close(console);
				}
			}
			const char *lpath = "/private/var/log/hakios-boot.log";
			int fd = open(lpath, O_RDONLY, 0);
			if (fd < 0) {
				lpath = "/private/var/xpc/hakios-boot.log";
				fd = open(lpath, O_RDONLY, 0);
			}
			printf("\n=== boot log from the last boot (%s) ===\n", lpath);
			if (fd >= 0) {
				ssize_t rn = read(fd, log, sizeof(log) - 1);
				int rerr = (rn < 0) ? errno : 0;
				close(fd);
				if (rn > 0) {
					log[rn] = 0;
					printf("%s\n=== end of boot log (%ld bytes) ===\n", log, (long)rn);
				} else if (rn == 0) {
					printf("  (empty, 0 bytes)\n");
				} else {
					printf("  (read error, errno=%d)\n", rerr);
				}
			} else {
				printf("  open boot log failed errno=%d\n", errno);
			}
			for (;;) {
				usleep(1000000);
			}
		}
		if (have_ba && bootarg_has(ba, "boot_log=1")) {
			if (mkdir("/private/var/log", 0755) != 0 && errno != EEXIST) {
				printf("mkxpc: boot_log: mkdir /private/var/log errno=%d\n", errno);
			}
			/* Append if init.c already opened /private/var/log/hakios-boot.log, otherwise create it. */
			int fd = open("/private/var/log/hakios-boot.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
			if (fd >= 0) {
				dup2(fd, 1);
				dup2(fd, 2);
				if (fd > 2) {
					close(fd);
				}
				printf("=== mkxpc boot log: launchd and the jobs it starts ===\n");
			} else {
				printf("mkxpc: boot_log open /private/var/log/hakios-boot.log errno=%d\n", errno);
			}
		}
		if (have_ba && bootarg_has(ba, "mkxpc_child=1")) {
			pid_t p = fork();
			if (p < 0) {
				printf("mkxpc: fork failed errno=%d (mkxpc_child=1)\n", errno);
			} else if (p == 0) {
				exec_launchd(envp);
				_exit(127);
			} else {
				int wst = 0;
				printf("mkxpc: launchd started as pid %d (mkxpc_child=1); this process holds pid 1\n",
				    (int)p);
				pid_t w = wait4(p, &wst, 0, NULL);
				if (w == p) {
					if (WIFEXITED(wst)) {
						printf("mkxpc: child pid %d exited with code %d\n", (int)p, WEXITSTATUS(wst));
					} else {
						printf("mkxpc: child pid %d terminated by signal %d\n", (int)p, WTERMSIG(wst));
					}
				}
			}
			for (;;) {
				usleep(1000000);
			}
		}
	}

run_launchd:
	exec_launchd(envp);
	return 1;
}
#endif
