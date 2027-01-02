/*
 * libhakios-calls.dylib: Phone / CallKit provider for iOS on Xiaomi 15 Pro (haotian, SM8750, iOS 26 23G90).
 *
 * Ported from ios-hyper's components/calls/inject_calls.m (melvincarroz/ios-hyper, iOS 27).
 * Real iOS's CommCenter is the CallKit provider "com.apple.coretelephony", reporting the modem's
 * calls to callservicesd and taking the Phone app's dial / answer / end actions. No CommCenter
 * runs in this port, so this library registers an in-process CallKit call source and provider
 * with that identifier inside callservicesd, which makes the Phone app's dialer, recents and
 * in-call UI work instead of opening blank.
 *
 * Kernel side: /dev/hakios-voice (driver's Voice service); when that device is absent (VoLTE/IMS
 * voice is not brought up yet on haotian), the CallKit UI still opens and a dial fails cleanly
 * ("call failed") instead of hanging. Voice audio and real calls need the kernel voice/IMS work
 * (see docs/DADA_NETWORK.md); nothing here fakes a successful call.
 *
 * Lines on /dev/console: "hakios-calls: ...". Phone numbers are never logged (digit count only).
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <math.h>
#include <notify.h>
#include <pthread.h>
#include <stdarg.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

/* The active product's UI screen size (generated; see product/README.md). */
#include "hakios_product_profile.h"

/* CallKit's methods, as the library sends them (CallKit is in callservicesd already; nothing is linked) */
@interface NSObject (HKCallKit)
- (id)initWithIdentifier:(NSString *)identifier bundleIdentifier:(NSString *)bundleIdentifier;
- (id)initWithUniqueIdentifier:(NSString *)identifier name:(NSString *)name;
- (id)initWithConfiguration:(id)configuration callSource:(id)source;
- (void)setDelegate:(id)delegate queue:(dispatch_queue_t)queue;
- (void)addCallSource:(id)source;
- (id)callSourceWithIdentifier:(NSString *)identifier;
- (id)provider;
- (void)setProvider:(id)provider;
- (id)initWithLocalizedName:(NSString *)name;
- (void)setSupportsVideo:(BOOL)v;
- (void)setSupportsVoicemail:(BOOL)v;
- (void)setSupportsEmergency:(BOOL)v;
- (void)setSupportsAudioOnly:(BOOL)v;
- (void)setSupportsRinging:(BOOL)v;
- (void)setIncludesCallsInRecents:(BOOL)v;
- (void)setMaximumCallGroups:(NSUInteger)n;
- (void)setMaximumCallsPerCallGroup:(NSUInteger)n;
- (void)setSupportedHandleTypes:(NSSet *)types;
- (id)initWithType:(NSInteger)type value:(NSString *)value;
- (void)setRemoteHandle:(id)handle;
- (void)setHasVideo:(BOOL)v;
- (void)setSupportsHolding:(BOOL)v;
- (void)setSupportsGrouping:(BOOL)v;
- (void)setSupportsUngrouping:(BOOL)v;
- (void)setSupportsDTMF:(BOOL)v;
- (void)reportNewIncomingCallWithUUID:(NSUUID *)uuid update:(id)update completion:(void (^)(NSError *))completion;
- (void)reportCallWithUUID:(NSUUID *)uuid endedAtDate:(NSDate *)date reason:(NSInteger)reason;
- (void)reportOutgoingCallWithUUID:(NSUUID *)uuid startedConnectingAtDate:(NSDate *)date;
- (void)reportOutgoingCallWithUUID:(NSUUID *)uuid connectedAtDate:(NSDate *)date;
- (NSUUID *)callUUID;
- (id)handle;
- (NSString *)value;
- (NSString *)digits;
- (void)fulfill;
- (void)fail;
- (id)delegate;
- (dispatch_queue_t)queue;
@end

#define CX_HANDLE_PHONE_NUMBER  2
#define CX_ENDED_FAILED         1
#define CX_ENDED_REMOTE         2
#define CX_ENDED_UNANSWERED     3

static void
say(const char *format, ...)
{
	static int said;
	char line[600];
	int n = snprintf(line, sizeof(line), "hakios-calls: %s[%d]: ", getprogname(), getpid());
	va_list ap;

	if (said++ > 3000) {
		return;
	}
	va_start(ap, format);
	n += vsnprintf(line + n, sizeof(line) - (size_t)n, format, ap);
	va_end(ap);
	if (n > (int)sizeof(line) - 2) {
		n = sizeof(line) - 2;
	}
	line[n++] = '\n';
	int fd = open("/dev/console", O_WRONLY | O_NOCTTY | O_NONBLOCK);
	if (fd >= 0) {
		write(fd, line, (size_t)n);
		close(fd);
	}
}

/* ---- the calls: the modem's id <-> CallKit's UUID ---------------------------------------------------------------- */

#define MAX_CALLS 8
static struct hk_call {
	bool used;
	unsigned id;                    /* the modem's (1..); 0 = an outgoing one not yet numbered by the modem */
	__strong NSUUID *uuid;
	int state, direction;
	bool connecting_told, connected, ended_by_us;
} calls[MAX_CALLS];

static dispatch_queue_t queue;          /* everything of ours, and the provider's delegate, on this one */
static id manager, source, provider;    /* callservicesd's CXCallSourceManager; our CXInProcessCallSource, CXInProcessProvider */
static int voice = -1;                  /* /dev/hakios-voice */
static id g_ring_player;                /* AVAudioPlayer playing incoming ringtone (callservicesd queue) */

@interface NSObject (HKCallsExtras)
+ (id)defaultWorkspace;
- (BOOL)openApplicationWithBundleID:(NSString *)bundleID;
- (void)setShouldSuppressInCallUI:(BOOL)suppress;
- (BOOL)setCategory:(id)category withOptions:(NSUInteger)options error:(NSError **)error;
- (BOOL)setActive:(BOOL)active error:(NSError **)error;
- (BOOL)setActive:(BOOL)active withOptions:(NSUInteger)options error:(NSError **)error;
- (id)initWithContentsOfURL:(NSURL *)url error:(NSError **)error;
- (id)initWithData:(NSData *)data error:(NSError **)error;
- (void)setNumberOfLoops:(NSInteger)loops;
- (void)setVolume:(float)volume;
- (BOOL)prepareToPlay;
- (BOOL)play;
- (void)stop;
- (BOOL)setVolumeTo:(float)volume forCategory:(NSString *)category;
@end

static void
calls_open_incall_ui(const char *reason)
{
	@try {
		Class ws_cls = objc_getClass("LSApplicationWorkspace");
		id ws = (ws_cls != Nil && [ws_cls respondsToSelector:sel_registerName("defaultWorkspace")]) ?
		    ((id (*)(id, SEL))objc_msgSend)(ws_cls, sel_registerName("defaultWorkspace")) : nil;
		BOOL ok = NO;
		if (ws != nil && [ws respondsToSelector:sel_registerName("openApplicationWithBundleID:")]) {
			ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(ws, sel_registerName("openApplicationWithBundleID:"),
			    @"com.apple.InCallService");
		}
		say("open InCallService (%s) -> %d", reason, ok ? 1 : 0);
	} @catch (NSException *e) {
		say("open InCallService (%s) exception: %s", reason, e.reason.UTF8String ?: "?");
	}
}

static NSInteger
calls_fullscreen_style_ret(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return 1; /* Full Screen */
}

static IMP sbs_pres_mode_was;
static IMP sbs_set_pres_mode_was;

static NSInteger
calls_sbs_pres_mode_fn(id self, SEL _cmd)
{
	static int logged;
	NSInteger orig = sbs_pres_mode_was != NULL ? ((NSInteger (*)(id, SEL))sbs_pres_mode_was)(self, _cmd) : 0;
	if (orig != 2 && logged++ < 4) {
		say("fullscreen: preferredPresentationMode %ld -> 2 (full screen)", (long)orig);
	}
	return 2; /* SBInCallPresentationModeFullScreen */
}

static void
calls_sbs_set_pres_mode_fn(id self, SEL _cmd, NSInteger mode)
{
	static int logged;
	NSInteger next = (mode == 0 || mode == 1) ? 2 : mode;
	if (next != mode && logged++ < 4) {
		say("fullscreen: setPreferredPresentationMode: %ld -> %ld", (long)mode, (long)next);
	}
	if (sbs_set_pres_mode_was != NULL) {
		((void (*)(id, SEL, NSInteger))sbs_set_pres_mode_was)(self, _cmd, next);
	}
}

static void
calls_probe_incall_presentation(const char *cls_name)
{
	Class c = objc_getClass(cls_name);
	if (c == Nil) {
		return;
	}
	unsigned int count = 0;
	Method *methods = class_copyMethodList(c, &count);
	if (methods == NULL) {
		return;
	}
	char buf[512];
	size_t used = 0;
	unsigned hits = 0;
	buf[0] = '\0';
	for (unsigned int i = 0; i < count; i++) {
		const char *name = sel_getName(method_getName(methods[i]));
		if (name == NULL) continue;
		if (strstr(name, "DisplayStyle") != NULL || strstr(name, "PresentationMode") != NULL ||
		    strstr(name, "Banner") != NULL || strstr(name, "FullScreen") != NULL ||
		    strstr(name, "Aperture") != NULL || strstr(name, "IncomingCall") != NULL) {
			hits++;
			if (used + strlen(name) + 2 < sizeof(buf)) {
				used += (size_t)snprintf(buf + used, sizeof(buf) - used, "%s%s", used ? " " : "", name);
			}
		}
	}
	free(methods);
	if (hits > 0) {
		say("probe %s (%u matches): %s", cls_name, hits, buf);
	}
}

static void
calls_prefer_fullscreen_incoming(void)
{
	static bool prefs_done, sbs_get_done, sbs_set_done, pm_probed, cfg_probed;
	static bool style_done[3][4];

	if (!prefs_done) {
		prefs_done = true;
		CFNumberRef one = (__bridge CFNumberRef)@(1);
		static const char *const domains[] = {
			"com.apple.InCallService",
			"com.apple.mobilephone",
			"com.apple.TelephonyUtilities",
			"com.apple.springboard",
		};
		for (size_t i = 0; i < sizeof(domains) / sizeof(domains[0]); i++) {
			CFStringRef dom = CFStringCreateWithCString(NULL, domains[i], kCFStringEncodingUTF8);
			if (dom == NULL) continue;
			CFPreferencesSetAppValue(CFSTR("TUCallDisplayStyle"), one, dom);
			CFPreferencesSetAppValue(CFSTR("incomingCallDisplayStyle"), one, dom);
			CFPreferencesSetAppValue(CFSTR("callDisplayStyle"), one, dom);
			if (strcmp(domains[i], "com.apple.springboard") == 0) {
				CFPreferencesSetAppValue(CFSTR("SBIncomingCallDisplayStyle"), one, dom);
			}
			CFPreferencesAppSynchronize(dom);
			CFRelease(dom);
		}
	}

	static const char *const cls_names[] = {
		"TUUserConfiguration", "ICSPreferences", "TUCallDisplayContext",
	};
	static const char *const sel_names[] = {
		"incomingCallDisplayStyle", "callDisplayStyle",
		"callDisplayStyleForIncomingCalls", "displayStyle",
	};
	for (size_t i = 0; i < sizeof(cls_names) / sizeof(cls_names[0]); i++) {
		Class c = objc_getClass(cls_names[i]);
		if (c == Nil) continue;
		for (size_t j = 0; j < sizeof(sel_names) / sizeof(sel_names[0]); j++) {
			if (style_done[i][j]) continue;
			Method m = class_getInstanceMethod(c, sel_registerName(sel_names[j]));
			const char *enc = m != NULL ? method_getTypeEncoding(m) : NULL;
			if (m != NULL && enc != NULL && (enc[0] == 'q' || enc[0] == 'Q' || enc[0] == 'i' || enc[0] == 'I')) {
				method_setImplementation(m, (IMP)calls_fullscreen_style_ret);
				style_done[i][j] = true;
				say("hooked -[%s %s] -> 1 (full screen, enc=%s)", cls_names[i], sel_names[j], enc);
			}
		}
	}

	Class cfg_cls = objc_getClass("SBSInCallPresentationConfiguration");
	if (cfg_cls != Nil) {
		if (!cfg_probed) {
			cfg_probed = true;
			calls_probe_incall_presentation("SBSInCallPresentationConfiguration");
		}
		if (!sbs_get_done) {
			Method m = class_getInstanceMethod(cfg_cls, sel_registerName("preferredPresentationMode"));
			const char *enc = m != NULL ? method_getTypeEncoding(m) : NULL;
			if (m != NULL && enc != NULL && (enc[0] == 'q' || enc[0] == 'Q' || enc[0] == 'i' || enc[0] == 'I')) {
				sbs_pres_mode_was = method_setImplementation(m, (IMP)calls_sbs_pres_mode_fn);
				sbs_get_done = true;
				say("hooked -[SBSInCallPresentationConfiguration preferredPresentationMode] -> 2 (enc=%s)", enc);
			}
		}
		if (!sbs_set_done) {
			Method m = class_getInstanceMethod(cfg_cls, sel_registerName("setPreferredPresentationMode:"));
			if (m != NULL) {
				sbs_set_pres_mode_was = method_setImplementation(m, (IMP)calls_sbs_set_pres_mode_fn);
				sbs_set_done = true;
				say("hooked -[SBSInCallPresentationConfiguration setPreferredPresentationMode:] -> upgrade 0/1 to 2");
			}
		}
	}
	if (!pm_probed && objc_getClass("SBInCallPresentationManager") != Nil) {
		pm_probed = true;
		calls_probe_incall_presentation("SBInCallPresentationManager");
	}
}

static NSData *
ringtone_make_wav(void)
{
	const uint32_t rate = 48000u;
	const uint32_t total_frames = rate * 3u;     /* 1.0 s ring + 2.0 s silence */
	const uint32_t active_frames = rate;
	const uint32_t fade_frames = rate / 50u;     /* 20 ms fade-in/out */
	const uint32_t data_bytes = total_frames * 2u;
	const uint32_t riff_size = 36u + data_bytes;
	NSMutableData *wav = [NSMutableData dataWithLength:44u + data_bytes];
	uint8_t *b = wav.mutableBytes;

	memcpy(b + 0, "RIFF", 4);
	memcpy(b + 4, &riff_size, 4);
	memcpy(b + 8, "WAVEfmt ", 8);
	const uint32_t fmt_sz = 16u;
	const uint16_t audio_fmt = 1u, ch = 1u, align = 2u, bps = 16u;
	const uint32_t byte_rate = rate * 2u;
	memcpy(b + 16, &fmt_sz, 4);
	memcpy(b + 20, &audio_fmt, 2);
	memcpy(b + 22, &ch, 2);
	memcpy(b + 24, &rate, 4);
	memcpy(b + 28, &byte_rate, 4);
	memcpy(b + 32, &align, 2);
	memcpy(b + 34, &bps, 2);
	memcpy(b + 36, "data", 4);
	memcpy(b + 40, &data_bytes, 4);

	int16_t *pcm = (int16_t *)(b + 44);
	const double two_pi = 6.28318530717958647692;
	for (uint32_t i = 0; i < active_frames; i++) {
		double t = (double)i / (double)rate;
		double env = 1.0;
		if (i < fade_frames) {
			env = (double)i / (double)fade_frames;
		} else if (i > active_frames - fade_frames) {
			env = (double)(active_frames - i) / (double)fade_frames;
		}
		double s = 0.5 * (sin(two_pi * 440.0 * t) + sin(two_pi * 480.0 * t));
		long v = lrint(s * env * 14745.0); /* ~45% full scale */
		pcm[i] = (int16_t)(v < -32768 ? -32768 : v > 32767 ? 32767 : v);
	}
	return wav;
}

static bool
calls_any_incoming_ringing(void)
{
	for (int i = 0; i < MAX_CALLS; i++) {
		if (calls[i].used && calls[i].direction == 2 && !calls[i].connected &&
		    (calls[i].state == 2 || calls[i].state == 7)) {
			return true;
		}
	}
	return false;
}

static BOOL
ringtone_deactivate_session(void)
{
	@try {
		Class sess_cls = objc_getClass("AVAudioSession");
		id sess = (sess_cls != Nil && [sess_cls respondsToSelector:sel_registerName("sharedInstance")]) ?
		    ((id (*)(id, SEL))objc_msgSend)(sess_cls, sel_registerName("sharedInstance")) : nil;
		if (sess == nil) {
			return NO;
		}
		NSError *err = nil;
		BOOL ok = NO;
		if ([sess respondsToSelector:sel_registerName("setActive:withOptions:error:")]) {
			ok = ((BOOL (*)(id, SEL, BOOL, NSUInteger, NSError **))objc_msgSend)(sess,
			    sel_registerName("setActive:withOptions:error:"), NO,
			    (NSUInteger)1 /* AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation */, &err);
		} else if ([sess respondsToSelector:sel_registerName("setActive:error:")]) {
			ok = ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(sess,
			    sel_registerName("setActive:error:"), NO, &err);
		}
		if (!ok && err != nil) {
			say("ringtone: session deactivate failed: %s", err.description.UTF8String ?: "?");
		}
		return ok;
	} @catch (NSException *e) {
		say("ringtone: session deactivate exception: %s", e.reason.UTF8String ?: "?");
		return NO;
	}
}

static void
voice_set_mute(BOOL muted, const char *why)
{
	int v = muted ? 1 : 0;
	int rc = sysctlbyname("kern.hakios.voice_mute", NULL, NULL, &v, sizeof(v));
	say("voice mute -> %d (%s, rc=%d)", v, why ? why : "?", rc);
}

static void
ringtone_stop(void)
{
	if (g_ring_player == nil) {
		return;
	}
	@try {
		((void (*)(id, SEL))objc_msgSend)(g_ring_player, sel_registerName("stop"));
		g_ring_player = nil;
		BOOL deact = ringtone_deactivate_session();
		say("ringtone: STOPPED (session deactivated=%d)", deact ? 1 : 0);
	} @catch (NSException *e) {
		g_ring_player = nil;
		(void)ringtone_deactivate_session();
		say("ringtone: stop exception: %s", e.reason.UTF8String ?: "?");
	}
}

static void
ringtone_start(void)
{
	static bool avf_loaded, vol_raised;
	if (g_ring_player != nil) {
		return;
	}
	if (!avf_loaded) {
		avf_loaded = true;
		dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
	}
	@try {
		if (!vol_raised) {
			vol_raised = true;
			Class avsc = objc_getClass("AVSystemController");
			id ctrl = (avsc != Nil && [avsc respondsToSelector:sel_registerName("sharedAVSystemController")]) ?
			    ((id (*)(id, SEL))objc_msgSend)(avsc, sel_registerName("sharedAVSystemController")) : nil;
			if (ctrl != nil && [ctrl respondsToSelector:sel_registerName("setVolumeTo:forCategory:")]) {
				BOOL vok = ((BOOL (*)(id, SEL, float, id))objc_msgSend)(ctrl,
				    sel_registerName("setVolumeTo:forCategory:"), 0.85f, @"Ringtone");
				say("ringtone: set AVSystemController Ringtone volume=0.85 -> %d", vok ? 1 : 0);
			}
		}
		Class sess_cls = objc_getClass("AVAudioSession");
		id sess = (sess_cls != Nil && [sess_cls respondsToSelector:sel_registerName("sharedInstance")]) ?
		    ((id (*)(id, SEL))objc_msgSend)(sess_cls, sel_registerName("sharedInstance")) : nil;
		if (sess != nil) {
			NSError *err = nil;
			if ([sess respondsToSelector:sel_registerName("setCategory:withOptions:error:")]) {
				((BOOL (*)(id, SEL, id, NSUInteger, NSError **))objc_msgSend)(sess,
				    sel_registerName("setCategory:withOptions:error:"),
				    @"AVAudioSessionCategoryPlayback", (NSUInteger)1 /* MixWithOthers */, &err);
			}
			if ([sess respondsToSelector:sel_registerName("setActive:error:")]) {
				((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(sess,
				    sel_registerName("setActive:error:"), YES, &err);
			}
		}
		Class player_cls = objc_getClass("AVAudioPlayer");
		if (player_cls == Nil) {
			(void)ringtone_deactivate_session();
			say("ringtone: AVAudioPlayer class missing");
			return;
		}
		id player = nil;
		const char *src = "synth-wav";
		static const char *const paths[] = {
			"/Library/Ringtones/Reflection.m4r",
			"/System/Library/Audio/UISounds/nano/Ringtone_UK_Haptic.caf",
		};
		for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]) && player == nil; i++) {
			if (access(paths[i], R_OK) == 0) {
				NSError *err = nil;
				NSURL *url = [NSURL fileURLWithPath:@(paths[i])];
				player = ((id (*)(id, SEL, id, NSError **))objc_msgSend)([player_cls alloc],
				    sel_registerName("initWithContentsOfURL:error:"), url, &err);
				if (player != nil) {
					src = paths[i];
				}
			}
		}
		if (player == nil) {
			NSError *err = nil;
			NSData *wav = ringtone_make_wav();
			player = ((id (*)(id, SEL, id, NSError **))objc_msgSend)([player_cls alloc],
			    sel_registerName("initWithData:error:"), wav, &err);
		}
		if (player == nil) {
			(void)ringtone_deactivate_session();
			say("ringtone: failed to create AVAudioPlayer");
			return;
		}
		((void (*)(id, SEL, NSInteger))objc_msgSend)(player, sel_registerName("setNumberOfLoops:"), (NSInteger)-1);
		((void (*)(id, SEL, float))objc_msgSend)(player, sel_registerName("setVolume:"), 1.0f);
		((BOOL (*)(id, SEL))objc_msgSend)(player, sel_registerName("prepareToPlay"));
		BOOL ok = ((BOOL (*)(id, SEL))objc_msgSend)(player, sel_registerName("play"));
		if (!ok) {
			(void)ringtone_deactivate_session();
			say("ringtone: play failed (%s), session deactivated", src);
			return;
		}
		g_ring_player = player;
		say("ringtone: STARTED (%s, play=1)", src);
	} @catch (NSException *e) {
		(void)ringtone_deactivate_session();
		say("ringtone: start exception: %s", e.reason.UTF8String ?: "?");
	}
}

static struct hk_call *
call_by_id(unsigned id)
{
	for (int i = 0; i < MAX_CALLS; i++) {
		if (calls[i].used && calls[i].id == id) {
			return &calls[i];
		}
	}
	return NULL;
}

static struct hk_call *
call_by_uuid(NSUUID *uuid)
{
	for (int i = 0; i < MAX_CALLS; i++) {
		if (calls[i].used && [calls[i].uuid isEqual:uuid]) {
			return &calls[i];
		}
	}
	return NULL;
}

static struct hk_call *
call_new(unsigned id, NSUUID *uuid, int direction)
{
	for (int i = 0; i < MAX_CALLS; i++) {
		if (!calls[i].used) {
			calls[i] = (struct hk_call){ .used = true, .id = id, .direction = direction };
			calls[i].uuid = uuid;
			return &calls[i];
		}
	}
	return NULL;
}

static void
call_forget(struct hk_call *c)
{
	c->uuid = nil;
	c->used = false;
}

/* a command to the kernel (one line) */
static bool
voice_write(const char *format, ...)
{
	char line[80];
	va_list ap;
	int n;

	va_start(ap, format);
	n = vsnprintf(line, sizeof(line) - 1, format, ap);
	va_end(ap);
	if (voice < 0 || n <= 0) {
		say("command NOT written: /dev/hakios-voice is not open");
		return false;
	}
	line[n++] = '\n';
	if (write(voice, line, (size_t)n) != n) {
		say("command %c NOT taken by the kernel: %s", line[0], strerror(errno));
		return false;
	}
	return true;
}

/* ---- what the modem says ------------------------------------------------------------------------------------------- */

static void
call_line(unsigned cid, int state, int direction, const char *number)
{
	struct hk_call *c = call_by_id(cid);

	if (c == NULL && direction == 1) {
		/* a call we dialed: the oldest outgoing one the modem has not numbered yet */
		for (int i = 0; i < MAX_CALLS && c == NULL; i++) {
			if (calls[i].used && calls[i].id == 0 && calls[i].direction == 1) {
				c = &calls[i];
				c->id = cid;
				say("call %u = the one iOS dialed", cid);
			}
		}
	}
	if (c == NULL && (state == 2 || state == 7) && direction == 2) {
		/* a new incoming call: to iOS, which rings */
		NSUUID *uuid = [NSUUID UUID];
		id update = [[objc_getClass("CXCallUpdate") alloc] init];
		NSString *value = strcmp(number, "-") ? @(number) : @"";

		c = call_new(cid, uuid, 2);
		if (c == NULL) {
			say("call %u: no room (%d calls)", cid, MAX_CALLS);
			return;
		}
		int slot = (cid > 16u) ? 2 : 1;
		NSUUID *sender_uuid = [[NSUUID alloc] initWithUUIDString:(slot == 2 ?
		    @"00000000-0000-0000-0000-000000000002" : @"00000000-0000-0000-0000-000000000001")];
		[update setRemoteHandle:[[objc_getClass("CXHandle") alloc] initWithType:CX_HANDLE_PHONE_NUMBER value:value]];
		if ([update respondsToSelector:sel_registerName("setLocalSenderIdentityUUID:")] && sender_uuid != nil) {
			((void (*)(id, SEL, id))objc_msgSend)(update, sel_registerName("setLocalSenderIdentityUUID:"), sender_uuid);
		}
		[update setHasVideo:NO];
		[update setSupportsHolding:NO];
		[update setSupportsGrouping:NO];
		[update setSupportsUngrouping:NO];
		[update setSupportsDTMF:YES];
		say("call %u (SIM%d): INCOMING (%zu digits): reported to iOS", cid, slot, strlen(number));
		[provider reportNewIncomingCallWithUUID:uuid update:update completion:^(NSError *error) {
			if (error != nil) {
				say("call %u: iOS REFUSED the incoming call: %s", cid, error.description.UTF8String);
				dispatch_async(queue, ^{
					struct hk_call *gone = call_by_id(cid);

					if (gone != NULL) {
						gone->ended_by_us = true;
					}
					voice_write("E %u", cid);
				});
			} else {
				say("call %u: iOS took the incoming call (ringing)", cid);
				dispatch_async(queue, ^{
					struct hk_call *cur = call_by_id(cid);
					if (cur != NULL && cur->used && cur->direction == 2 && !cur->connected &&
					    (cur->state == 2 || cur->state == 7)) {
						ringtone_start();
					}
				});
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
					calls_open_incall_ui("incoming-call");
				});
			}
		}];
	}
	if (c == NULL) {
		if (state != 9) {
			say("call %u: state %d, direction %d: not one of ours", cid, state, direction);
		}
		return;
	}
	c->state = state;
	if (c->direction == 1 && !c->connecting_told && (state == 1 || state == 4 || state == 5 || state == 10)) {
		c->connecting_told = true;
		[provider reportOutgoingCallWithUUID:c->uuid startedConnectingAtDate:[NSDate date]];
		say("call %u: connecting (told iOS)", cid);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
			calls_open_incall_ui("outgoing-connecting");
		});
	}
	if (state == 3 && !c->connected) {
		c->connected = true;
		ringtone_stop();
		if (c->direction == 1) {
			[provider reportOutgoingCallWithUUID:c->uuid connectedAtDate:[NSDate date]];
		}
		say("call %u: CONNECTED", cid);
	}
	if (state == 9) {
		if (!c->ended_by_us) {
			NSInteger reason = c->connected ? CX_ENDED_REMOTE : c->direction == 2 ? CX_ENDED_UNANSWERED : CX_ENDED_FAILED;

			[provider reportCallWithUUID:c->uuid endedAtDate:[NSDate date] reason:reason];
			say("call %u: ENDED by the other side or the network (told iOS, reason %ld)", cid, (long)reason);
		} else {
			say("call %u: ended (as iOS asked)", cid);
		}
		voice_set_mute(NO, "call-end-remote");
		call_forget(c);
		if (!calls_any_incoming_ringing()) {
			ringtone_stop();
		}
	}
}

static void
answer_line(unsigned message, unsigned result, unsigned error, const char *id_text)
{
	say("the modem answers %#x: result %u, error %u, call %s", message, result, error, id_text);
	if (message == 0x20 && result == 0 && id_text != NULL && id_text[0] >= '1' && id_text[0] <= '9') {
		unsigned cid = (unsigned)strtoul(id_text, NULL, 10);
		for (int i = 0; i < MAX_CALLS; i++) {
			if (calls[i].used && calls[i].id == 0 && calls[i].direction == 1) {
				calls[i].id = cid;
				say("assigned call id %u from 0x20 dial response", cid);
				break;
			}
		}
	}
	if (message == 0x20 && result != 0) {
		/* the dial was refused: the outgoing call the modem never numbered fails */
		for (int i = 0; i < MAX_CALLS; i++) {
			if (calls[i].used && calls[i].id == 0 && calls[i].direction == 1) {
				[provider reportCallWithUUID:calls[i].uuid endedAtDate:[NSDate date] reason:CX_ENDED_FAILED];
				say("the dial FAILED (error %u): told iOS", error);
				call_forget(&calls[i]);
				break;
			}
		}
	}
}

static void
voice_poll(void)
{
	static char pending[2048];
	static size_t have;
	ssize_t n;

	if (voice < 0) {
		voice = open("/dev/hakios-voice", O_RDWR | O_NONBLOCK);
		if (voice < 0) {
			static int told;

			if (!told++) {
				say("/dev/hakios-voice cannot be opened (%s): no modem calls (needs ims=1 and a kernel with it at 0666)",
				    strerror(errno));
			}
			return;
		}
		say("/dev/hakios-voice open");
		voice_write("Q");       /* the calls there are now */
	}
	while ((n = read(voice, pending + have, sizeof(pending) - 1 - have)) > 0) {
		char *line, *end;

		have += (size_t)n;
		pending[have] = 0;
		line = pending;
		while ((end = strchr(line, '\n')) != NULL) {
			unsigned id, state, direction, type, mode, message, result, error;
			char number[64], id_text[16];

			*end = 0;
			if (sscanf(line, "C %u %u %u %u %u %63s", &id, &state, &direction, &type, &mode, number) == 6) {
				call_line(id, (int)state, (int)direction, number);
			} else if (sscanf(line, "R %x %u %u %15s", &message, &result, &error, id_text) == 4) {
				answer_line(message, result, error, id_text);
			}
			line = end + 1;
		}
		have = strlen(line);
		memmove(pending, line, have + 1);
		if (have >= sizeof(pending) - 1) {
			have = 0;
		}
	}
}

/* ---- what iOS asks (the provider's delegate) ----------------------------------------------------------------------- */

@interface HKCallsDelegate : NSObject
@end

@implementation HKCallsDelegate

- (void)providerDidReset:(id)p
{
	say("iOS reset the provider: every call forgotten");
	ringtone_stop();
	for (int i = 0; i < MAX_CALLS; i++) {
		if (calls[i].used && calls[i].id != 0) {
			voice_write("E %u", calls[i].id);
		}
		call_forget(&calls[i]);
	}
}

- (void)providerDidBegin:(id)p
{
	say("the provider has begun");
}

static int
calls_sysctl_int(const char *name, int fallback)
{
	int v = fallback;
	size_t n = sizeof(v);
	return sysctlbyname(name, &v, &n, NULL, 0) == 0 ? v : fallback;
}

static int
calls_pick_dial_slot(id action)
{
	int sim_mask = calls_sysctl_int("kern.hakios.cellular_sim_mask", 3) & 3;
	int slot = calls_sysctl_int("kern.hakios.cellular_voice_slot", 1);
	if (slot != 2) {
		slot = 1;
	}
	@try {
		static const char *const sels[] = { "localSenderIdentityUUID", "senderIdentityUUID" };
		for (size_t i = 0; i < sizeof(sels) / sizeof(sels[0]); i++) {
			SEL sel = sel_registerName(sels[i]);
			if ([action respondsToSelector:sel]) {
				id u = ((id (*)(id, SEL))objc_msgSend)(action, sel);
				NSString *s = [u respondsToSelector:@selector(UUIDString)] ? [u UUIDString] : [u description];
				if (s != nil && [s rangeOfString:@"000000000002"].location != NSNotFound) {
					slot = 2;
					break;
				}
				if (s != nil && [s rangeOfString:@"000000000001"].location != NSNotFound) {
					slot = 1;
					break;
				}
			}
		}
	} @catch (NSException *e) {
		(void)e;
	}
	if (sim_mask == 0) {
		return 0;
	}
	if ((sim_mask & (1 << (slot - 1))) == 0) {
		slot = (sim_mask & 1) ? 1 : 2;
	}
	return slot;
}

- (void)provider:(id)p performStartCallAction:(id)action
{
	NSString *value = [[action handle] value];
	char number[49];
	size_t n = 0;
	int slot = calls_pick_dial_slot(action);

	for (NSUInteger i = 0; i < value.length && n < sizeof(number) - 1; i++) {
		unichar ch = [value characterAtIndex:i];

		if ((ch >= '0' && ch <= '9') || ch == '+' || ch == '*' || ch == '#') {
			number[n++] = (char)ch;
		}
	}
	number[n] = 0;
	if (slot == 0) {
		say("iOS DIALS refused: all SIM lines disabled");
		[action fail];
		return;
	}
	voice_set_mute(NO, "call-start");
	say("iOS DIALS on SIM slot %d (%zu digits)", slot, n);
	if (n == 0 || call_new(0, [action callUUID], 1) == NULL || !voice_write("D%d %s", slot, number)) {
		struct hk_call *c = call_by_uuid([action callUUID]);

		if (c != NULL) {
			call_forget(c);
		}
		[action fail];
		return;
	}
	[action fulfill];
}

- (void)provider:(id)p performAnswerCallAction:(id)action
{
	struct hk_call *c = call_by_uuid([action callUUID]);

	ringtone_stop();
	if (c == NULL || c->id == 0 || !voice_write("A %u", c->id)) {
		say("iOS answers a call that is not there");
		[action fail];
		return;
	}
	voice_set_mute(NO, "call-answer");
	say("iOS ANSWERS call %u", c->id);
	[action fulfill];
}

- (void)provider:(id)p performEndCallAction:(id)action
{
	struct hk_call *c = call_by_uuid([action callUUID]);

	ringtone_stop();
	voice_set_mute(NO, "call-end");
	if (c == NULL) {
		say("iOS ends a call that is not there");
		[action fulfill];
		return;
	}
	c->ended_by_us = true;
	if (c->id != 0) {
		say("iOS ENDS call %u (%s)", c->id, c->direction == 2 && !c->connected ? "declined" : "hung up");
		voice_write("E %u", c->id);
	} else {
		say("iOS ends the call it is dialing before the modem numbered it");
		call_forget(c);
	}
	[action fulfill];
}

- (void)provider:(id)p performSetHeldCallAction:(id)action
{
	say("iOS asks to hold a call: not yet");
	[action fail];
}

- (void)provider:(id)p performSetMutedCallAction:(id)action
{
	BOOL muted = [action respondsToSelector:@selector(isMuted)]
	    ? ((BOOL (*)(id, SEL))objc_msgSend)(action, @selector(isMuted))
	    : NO;
	voice_set_mute(muted, "CXSetMutedCallAction");
	[action fulfill];
}

- (void)provider:(id)p performPlayDTMFCallAction:(id)action
{
	struct hk_call *c = call_by_uuid([action callUUID]);
	NSString *digits = [action digits];

	if (c == NULL || c->id == 0) {
		[action fail];
		return;
	}
	for (NSUInteger i = 0; i < digits.length; i++) {
		unichar ch = [digits characterAtIndex:i];

		if ((ch >= '0' && ch <= '9') || ch == '*' || ch == '#') {
			unsigned id = c->id;

			voice_write("T %u %c", id, (char)ch);
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 + 200 * i) * NSEC_PER_MSEC), queue, ^{
				voice_write("U %u", id);
			});
		}
	}
	[action fulfill];
}

- (void)provider:(id)p timedOutPerformingAction:(id)action
{
	say("iOS: an action timed out: %s", NSStringFromClass([action class]).UTF8String);
}

- (void)provider:(id)p didActivateAudioSession:(id)session
{
	say("iOS activated the call's audio session");
}

- (void)provider:(id)p didDeactivateAudioSession:(id)session
{
	say("iOS deactivated the call's audio session");
}

@end

static HKCallsDelegate *calls_delegate;

/*
 * ---- trace of callservicesd's way from "answer" to the provider (12-11, all286) ---------------------------------------
 * all285's first incoming call rang on iOS, but the answer tap never reached performAnswerCallAction (nothing logged, the
 * modem never asked). Each step of the way says what it got: class names only (a request or a call can carry the number).
 */
static const char *
trace_what(id a)
{
	static char text[300];

	if (a == nil) {
		return "nil";
	}
	if ([a respondsToSelector:@selector(actions)]) {
		NSMutableArray *names = [NSMutableArray array];

		for (id action in [a performSelector:@selector(actions)]) {
			[names addObject:NSStringFromClass([action class])];
		}
		snprintf(text, sizeof(text), "%s [%s]", object_getClassName(a), [names componentsJoinedByString:@","].UTF8String);
		return text;
	}
	if ([a respondsToSelector:@selector(identifier)] && [a isKindOfClass:objc_getClass("CXCallSource")]) {
		snprintf(text, sizeof(text), "%s \"%s\" connected %d%s", object_getClassName(a),
		    [[a performSelector:@selector(identifier)] description].UTF8String,
		    (int)((BOOL (*)(id, SEL))objc_msgSend)(a, sel_registerName("isConnected")), a == source ? " (OURS)" : "");
		return text;
	}
	if ([a isKindOfClass:[NSString class]]) {
		snprintf(text, sizeof(text), "\"%s\"", [(NSString *)a UTF8String]);
		return text;
	}
	return object_getClassName(a);
}

#define TRACE0(tag, cls, sel)                                                                                             \
	static IMP tag##_was;                                                                                             \
	static void tag##_fn(id self, SEL _cmd)                                                                           \
	{                                                                                                                 \
		say("trace: -[%s %s]", cls, sel);                                                                         \
		((void (*)(id, SEL))tag##_was)(self, _cmd);                                                               \
	}
#define TRACE1(tag, cls, sel)                                                                                             \
	static IMP tag##_was;                                                                                             \
	static void tag##_fn(id self, SEL _cmd, id a)                                                                     \
	{                                                                                                                 \
		say("trace: -[%s %s] self %s, arg %s", cls, sel, object_getClassName(self), trace_what(a));               \
		((void (*)(id, SEL, id))tag##_was)(self, _cmd, a);                                                        \
	}
#define TRACE2(tag, cls, sel)                                                                                             \
	static IMP tag##_was;                                                                                             \
	static void tag##_fn(id self, SEL _cmd, id a, id b)                                                               \
	{                                                                                                                 \
		char first[300];                                                                                          \
		strlcpy(first, trace_what(a), sizeof(first));                                                             \
		say("trace: -[%s %s] %s / %s", cls, sel, first, trace_what(b));                                           \
		((void (*)(id, SEL, id, id))tag##_was)(self, _cmd, a, b);                                                 \
	}
#define TRACE3(tag, cls, sel)                                                                                             \
	static IMP tag##_was;                                                                                             \
	static void tag##_fn(id self, SEL _cmd, id a, id b, id c)                                                         \
	{                                                                                                                 \
		char first[300];                                                                                          \
		strlcpy(first, trace_what(a), sizeof(first));                                                             \
		say("trace: -[%s %s] %s / %s", cls, sel, first, trace_what(b));                                           \
		((void (*)(id, SEL, id, id, id))tag##_was)(self, _cmd, a, b, c);                                          \
	}
#define TRACE4(tag, cls, sel)                                                                                             \
	static IMP tag##_was;                                                                                             \
	static void tag##_fn(id self, SEL _cmd, id a, id b, id c, id d)                                                   \
	{                                                                                                                 \
		char first[300];                                                                                          \
		strlcpy(first, trace_what(a), sizeof(first));                                                             \
		say("trace: -[%s %s] %s / %s", cls, sel, first, trace_what(b));                                           \
		((void (*)(id, SEL, id, id, id, id))tag##_was)(self, _cmd, a, b, c, d);                                   \
	}

TRACE1(t_csc_answer, "CSDCallStateController", "answerCallWithRequest:")
TRACE1(t_call_answer, "CSDProviderCall", "answerWithRequest:")
TRACE4(t_pds_answer, "CSDProviderCallDataSource", "answerCall:withRequest:whileDisconnectingCalls:andHoldingCalls:")
TRACE2(t_pds_perform, "CSDProviderCallDataSource", "_performRequestedTransaction:onCallSource:")
TRACE3(t_pds_process, "CSDProviderCallDataSource", "_processRequestedTransaction:fromCallSource:completion:")
TRACE2(t_m_add, "CXCallSourceManager", "addAction:toUncommittedTransactionForCallSourceWithIdentifier:")
TRACE0(t_m_commit, "CXCallSourceManager", "commitUncommittedTransactions")
TRACE1(t_src_commit, "CXCallSource", "commitTransaction:")
TRACE1(t_ipsrc_commit, "CXInProcessCallSource", "commitTransaction:")
TRACE1(t_prov_commit, "CXProvider", "commitTransaction:")
/*
 * (12-11, all287) all286: the answer reached -[CXProvider performAction:] on OUR provider, but our delegate's
 * performAnswerCallAction never ran. Here: what delegate the provider has, whether it answers to the selector, and -- for
 * our provider -- if the action is still not done 500 ms later, our delegate is given it directly.
 */
static IMP t_prov_perform_was;
static void
t_prov_perform_fn(id self, SEL _cmd, id action)
{
	id delegate = [self respondsToSelector:@selector(delegate)] ? [self valueForKey:@"delegate"] : nil;
	const char *name = object_getClassName(action);
	SEL wanted = NULL;

	if (strcmp(name, "CXAnswerCallAction") == 0) {
		wanted = sel_registerName("provider:performAnswerCallAction:");
	} else if (strcmp(name, "CXEndCallAction") == 0) {
		wanted = sel_registerName("provider:performEndCallAction:");
	} else if (strcmp(name, "CXStartCallAction") == 0) {
		wanted = sel_registerName("provider:performStartCallAction:");
	} else if (strcmp(name, "CXPlayDTMFCallAction") == 0) {
		wanted = sel_registerName("provider:performPlayDTMFCallAction:");
	} else if (strcmp(name, "CXSetMutedCallAction") == 0) {
		wanted = sel_registerName("provider:performSetMutedCallAction:");
	} else if (strcmp(name, "CXSetHeldCallAction") == 0) {
		wanted = sel_registerName("provider:performSetHeldCallAction:");
	}
	if (self == provider) {
		say("iOS asks %s (CallKit sees delegate %s)", name, delegate ? object_getClassName(delegate) : "nil");
	}
	((void (*)(id, SEL, id))t_prov_perform_was)(self, _cmd, action);
	/*
	 * (all288) all287 proved it: CallKit's performAction: finds NO delegate on our in-process provider (nil, though
	 * providerDidBegin reached ours), so the action is never performed; given to our delegate, answer and dial work
	 * (owner 12-11 ~03:37: incoming answered, outgoing from the Phone app, hang-up both ways). No wait any more: at once,
	 * on our queue, if CallKit's own has not completed it.
	 */
	if (self == provider && wanted != NULL) {
		dispatch_async(queue, ^{
			if (((BOOL (*)(id, SEL))objc_msgSend)(action, sel_registerName("isComplete"))) {
				return;
			}
			((void (*)(id, SEL, id, id))objc_msgSend)(calls_delegate, wanted, self, action);
		});
	}
}
TRACE3(t_m_timeout, "CXCallSourceManager", "transactionManager:actionTimedOut:forCallSource:")

/*
 * ---- the speaker button (12-11, all290 + kernel sip9) -----------------------------------------------------------------
 * all288: answer and dial work, but the speaker button did nothing (the kernel kept the earpiece). The in-call screen's
 * audio button picks a route in callservicesd: -[CSDRouteController pickRouteWithUniqueIdentifier:...]. The picked route
 * (TURoute) is the loudspeaker (isSpeaker) or the receiver (isReceiver): told to the kernel, "S 1" / "S 0", which switches
 * the top amplifier's output. Any other route (Bluetooth, ...): the earpiece, said in the log. What iOS's own audio session
 * reports as its route is only logged (AVAudioSessionRouteChangeNotification), to compare.
 */
static IMP route_pick_was;

static void
route_pick_fn(id self, SEL _cmd, id identifier, BOOL wait, long long provenance)
{
	id route = nil;
	BOOL speaker = NO, receiver = NO;

	/*
	 * (all291) the in-call screen's pick comes over XPC to -[CSDCallStateController pickLocalRouteWithUniqueIdentifier:...]
	 * (all290 hooked CSDRouteController's pick: a Swift class called from Swift, never through objc_msgSend -- not one line)
	 */
	@try {
		route = [[[self valueForKey:@"localRouteController"] valueForKey:@"routesByUniqueIdentifier"] objectForKey:identifier];
	} @catch (NSException *e) {
		say("the route list could not be read: %s", e.reason.UTF8String ?: "?");
		route = nil;
	}
	if (route != nil && [route respondsToSelector:sel_registerName("isSpeaker")]) {
		speaker = ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isSpeaker"));
	}
	if (route != nil && [route respondsToSelector:sel_registerName("isReceiver")]) {
		receiver = ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isReceiver"));
	}
	say("iOS picks the audio route \"%s\" (%s, provenance %lld)", [[identifier description] UTF8String],
	    route == nil ? "not in the route list" : speaker ? "THE LOUDSPEAKER" : receiver ? "the receiver" : "another route",
	    provenance);
	if (route == nil && [identifier isKindOfClass:[NSString class]]) {
		/* (all291) not in the list (read failed): by its name, as the log shows it */
		speaker = [(NSString *)identifier rangeOfString:@"speaker" options:NSCaseInsensitiveSearch].location != NSNotFound;
		route = identifier;
	}
	if (route != nil) {
		BOOL on = speaker;

		dispatch_async(queue, ^{
			voice_write("S %d", on ? 1 : 0);
		});
	}
	((void (*)(id, SEL, id, BOOL, long long))route_pick_was)(self, _cmd, identifier, wait, provenance);
}

/* (all292, on our queue) the route iOS's audio system has picked: told to the kernel when it changes */
static int route_last = -1;     /* what the kernel was last told (-1: nothing this call; each call begins on the earpiece) */

static void
route_follow(bool say_it)
{
	int last = route_last;
	static int asked;
	Class avsc = objc_getClass("AVSystemController");
	id controller, picked;
	NSString *text;
	int speaker;

	if (avsc == Nil) {
		if (asked++ == 0) {
			say("no AVSystemController here: the speaker cannot be followed");
		}
		return;
	}
	controller = [avsc performSelector:sel_registerName("sharedAVSystemController")];
	picked = [controller respondsToSelector:sel_registerName("attributeForKey:")] ?
	    [controller performSelector:sel_registerName("attributeForKey:") withObject:@"AVSystemController_PickedRouteAttribute"] : nil;
	text = picked == nil ? @"" : [picked description];
	speaker = [text rangeOfString:@"Speaker" options:NSCaseInsensitiveSearch].location != NSNotFound ? 1 :
	    [text rangeOfString:@"Receiver" options:NSCaseInsensitiveSearch].location != NSNotFound ? 0 : -1;
	if (say_it || speaker != last) {
		NSString *flat = [[text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
		    componentsJoinedByString:@" "];

		say("iOS's picked route: %s -> %s", flat.length > 300 ? [[flat substringToIndex:300] UTF8String] : flat.UTF8String,
		    speaker == 1 ? "THE LOUDSPEAKER" : speaker == 0 ? "the earpiece" : "neither (left as it is)");
	}
	if (speaker >= 0 && speaker != last) {
		route_last = speaker;
		voice_write("S %d", speaker);
	}
}

/* (all292) every second: while one of our calls is there, iOS's picked route followed; between calls forgotten */
static void
route_tick(void)
{
	static bool told_this_call;
	bool any = false;

	for (int i = 0; i < MAX_CALLS; i++) {
		any = any || calls[i].used;
	}
	if (!any) {
		if (told_this_call) {
			notify_post("org.hakios.calls.idle");   /* (all294: the in-call screen's own routes back to the earpiece) */
		}
		route_last = -1;
		told_this_call = false;
		return;
	}
	/*
	 * (all295 cleanup) the audio system's PickedRoute answered nothing in every call of all292-294 (it offers calls no
	 * routes here): no longer asked. The speaker comes from the in-call screen's picks (speaker_notes).
	 */
	told_this_call = true;
}

static void
route_watch(void)
{
	Class class = objc_getClass("CSDCallStateController");
	Method m = class ? class_getInstanceMethod(class,
	    sel_registerName("pickLocalRouteWithUniqueIdentifier:shouldWaitUntilAvailable:routeSelectionProvenance:")) : NULL;

	if (m == NULL) {
		say("no -[CSDCallStateController pickLocalRouteWithUniqueIdentifier:...]: the speaker button stays without effect");
	} else {
		route_pick_was = method_setImplementation(m, (IMP)route_pick_fn);
	}
	/*
	 * (all292) all291: not one pick reached callservicesd either -- the in-call screen picks its route with iOS's audio
	 * system itself (MediaExperience). So the picked route is ASKED: AVSystemController's PickedRoute attribute, every
	 * second while a call has audio and at each route notification; "Speaker" -> "S 1", "Receiver" -> "S 0".
	 */
	static const char *const route_notes[] = { "AVSystemController_ActiveAudioRouteDidChangeNotification",
		"AVSystemController_PickableRoutesDidChangeNotification", "AVSystemController_PickedRouteDidChangeNotification" };

	for (unsigned i = 0; i < sizeof(route_notes) / sizeof(route_notes[0]); i++) {
		const char *name = route_notes[i];

		[[NSNotificationCenter defaultCenter] addObserverForName:@(name) object:nil queue:nil usingBlock:^(NSNotification *note) {
			say("iOS's audio system: %s", name + 19);
			dispatch_async(queue, ^{
				route_tick();
			});
		}];
	}
	[[NSNotificationCenter defaultCenter] addObserverForName:@"AVAudioSessionRouteChangeNotification" object:nil queue:nil
	    usingBlock:^(NSNotification *note) {
		id session = [objc_getClass("AVAudioSession") performSelector:sel_registerName("sharedInstance")];
		id outputs = [[session valueForKey:@"currentRoute"] valueForKey:@"outputs"];
		NSArray *types = [outputs valueForKey:@"portType"];

		say("iOS's audio session: route now %s (reason %s)", [[types componentsJoinedByString:@","] UTF8String],
		    [[[note.userInfo objectForKey:@"AVAudioSessionRouteChangeReasonKey"] description] UTF8String]);
	}];
}

static void
trace_one(const char *cls, const char *sel, IMP fn, IMP *was)
{
	Class class = objc_getClass(cls);
	Method m = class ? class_getInstanceMethod(class, sel_registerName(sel)) : NULL;

	/* only a method the class itself has (a subclass hook must not replace its superclass's method) */
	if (m != NULL) {
		unsigned count = 0;
		Method *own = class_copyMethodList(class, &count);
		bool mine = false;

		for (unsigned i = 0; i < count; i++) {
			if (own[i] == m) {
				mine = true;
			}
		}
		free(own);
		if (!mine) {
			say("trace: %s has no %s of its own", cls, sel);
			return;
		}
		*was = method_setImplementation(m, fn);
	} else {
		say("trace: NO -[%s %s]", cls, sel);
	}
}

static void
trace_install(void)
{
#define T(tag, cls, sel) trace_one(cls, sel, (IMP)tag##_fn, &tag##_was)
	/* (all288) the action hand-over is needed always; the step-by-step trace only with /hakios/etc/calls-trace present */
	T(t_prov_perform, "CXProvider", "performAction:");
	if (access("/hakios/etc/calls-trace", F_OK) != 0) {
		return;
	}
	T(t_csc_answer, "CSDCallStateController", "answerCallWithRequest:");
	T(t_call_answer, "CSDProviderCall", "answerWithRequest:");
	T(t_pds_answer, "CSDProviderCallDataSource", "answerCall:withRequest:whileDisconnectingCalls:andHoldingCalls:");
	T(t_pds_perform, "CSDProviderCallDataSource", "_performRequestedTransaction:onCallSource:");
	T(t_pds_process, "CSDProviderCallDataSource", "_processRequestedTransaction:fromCallSource:completion:");
	T(t_m_add, "CXCallSourceManager", "addAction:toUncommittedTransactionForCallSourceWithIdentifier:");
	T(t_m_commit, "CXCallSourceManager", "commitUncommittedTransactions");
	T(t_src_commit, "CXCallSource", "commitTransaction:");
	T(t_ipsrc_commit, "CXInProcessCallSource", "commitTransaction:");
	T(t_prov_commit, "CXProvider", "commitTransaction:");
	T(t_m_timeout, "CXCallSourceManager", "transactionManager:actionTimedOut:forCallSource:");
#undef T
}

/* ---- our call source, in callservicesd's manager ------------------------------------------------------------------- */

static void
calls_start_unsafe(void)
{
	Class source_class = objc_getClass("CXInProcessCallSource"), provider_class = objc_getClass("CXInProcessProvider");
	id configuration;

	if (source_class == Nil || provider_class == Nil || objc_getClass("CXProviderConfiguration") == Nil) {
		say("no in-process CallKit classes: nothing done");
		return;
	}
	if (![source_class instancesRespondToSelector:sel_registerName("initWithIdentifier:bundleIdentifier:")] ||
	    ![provider_class instancesRespondToSelector:sel_registerName("initWithConfiguration:callSource:")]) {
		say("in-process CallKit initializers missing on this system: nothing done");
		return;
	}
	if ([manager callSourceWithIdentifier:@"com.apple.coretelephony"] != nil) {
		say("a com.apple.coretelephony call source is there already (CommCenter?): ours not added");
		return;
	}
	configuration = [[objc_getClass("CXProviderConfiguration") alloc] initWithLocalizedName:@"Phone"];
	[configuration setSupportsVideo:NO];
	[configuration setSupportsVoicemail:YES];
	[configuration setSupportsEmergency:YES];
	[configuration setSupportsAudioOnly:YES];
	[configuration setSupportsRinging:YES];
	[configuration setIncludesCallsInRecents:YES];
	[configuration setMaximumCallGroups:2];
	[configuration setMaximumCallsPerCallGroup:1];
	[configuration setSupportedHandleTypes:[NSSet setWithObject:@(CX_HANDLE_PHONE_NUMBER)]];
	source = [[source_class alloc] initWithIdentifier:@"com.apple.coretelephony" bundleIdentifier:@"com.apple.CommCenter"];
	if ([source valueForKey:@"queue"] == nil && [manager valueForKey:@"queue"] != nil) {
		[source setValue:[manager valueForKey:@"queue"] forKey:@"queue"];
	}
	[manager addCallSource:source];
	provider = [[provider_class alloc] initWithConfiguration:configuration callSource:source];
	if ([source provider] == nil) {
		[source setProvider:provider];
	}
	calls_delegate = [[HKCallsDelegate alloc] init];
	[provider setDelegate:calls_delegate queue:queue];
	/*
	 * (12-11, all286) "connected", as an XPC source is once its app has come (callSourceConnectionStarted:); all285's
	 * answer never reached us. callservicesd's own FaceTime source is said next to ours, to compare.
	 */
	{
		id owner = [manager valueForKey:@"delegate"];
		id facetime = [owner respondsToSelector:sel_registerName("faceTimeCallSource")] ?
		    [owner valueForKey:@"faceTimeCallSource"] : nil;
		char ours[300];

		strlcpy(ours, trace_what(source), sizeof(ours));
		say("before: ours %s; FaceTime's %s", ours, trace_what(facetime));
		((void (*)(id, SEL, BOOL))objc_msgSend)(source, sel_registerName("setConnected:"), YES);
		say("now: ours %s", trace_what(source));
	}
	say("our call source \"com.apple.coretelephony\" is in callservicesd's manager (%s): sources now %s",
	    [manager callSourceWithIdentifier:@"com.apple.coretelephony"] == source ? "found again" : "NOT FOUND AGAIN",
	    [[[manager valueForKey:@"callSources"] valueForKey:@"identifier"] description].UTF8String);
	dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
	dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), 150 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
	dispatch_source_set_event_handler(timer, ^{
		voice_poll();
	});
	dispatch_resume(timer);
	objc_setAssociatedObject(provider, "hk-timer", timer, OBJC_ASSOCIATION_RETAIN);
	/* (all292) iOS's picked route (speaker / earpiece), once a second during a call */
	dispatch_source_t route_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
	dispatch_source_set_timer(route_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
	dispatch_source_set_event_handler(route_timer, ^{
		@autoreleasepool {
			route_tick();
		}
	});
	dispatch_resume(route_timer);
	objc_setAssociatedObject(provider, "hk-route-timer", route_timer, OBJC_ASSOCIATION_RETAIN);
}

static void
calls_start(void)
{
	@try {
		calls_start_unsafe();
	} @catch (NSException *e) {
		say("calls_start FAILED: %s: %s (Phone UI stays up)", e.name.UTF8String, e.reason.UTF8String);
	}
}

static void speaker_notes(void);

/* ---- ApplePushService (APSConnection) bypass for callservicesd ---------------------------------------------------
 * apsd does not run on hackios; callservicesd instantiating APSConnection deadlocks on xpc_send_with_reply_sync
 * before CXCallSourceManager initializes. Return a lightweight no-op APSConnection stand-in. */
@interface HKCallsFakeAPSConnection : NSObject
@property (weak) id delegate;
@property (copy) NSArray *enabledTopics;
@property (copy) NSArray *ignoredTopics;
@property (copy) NSArray *opportunisticTopics;
@property (copy) NSArray *nonWakingTopics;
@end

@implementation HKCallsFakeAPSConnection
- (BOOL)isKindOfClass:(Class)aClass
{
	Class aps = objc_getClass("APSConnection");
	return (aps != Nil && aClass == aps) ? YES : [super isKindOfClass:aClass];
}
- (NSData *)publicToken { return nil; }
- (BOOL)isConnected { return NO; }
- (NSUInteger)messageSize { return 4096; }
- (NSUInteger)largeMessageSize { return 4096; }
- (BOOL)usesAppLaunchStats { return NO; }
- (void)shutdown {}
- (void)scheduleInRunLoop:(NSRunLoop *)runLoop { (void)runLoop; }
- (void)removeFromRunLoop {}
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i { self.enabledTopics = e; self.ignoredTopics = i; }
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i opportunisticTopics:(NSArray *)o
{
	self.enabledTopics = e; self.ignoredTopics = i; self.opportunisticTopics = o;
}
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i opportunisticTopics:(NSArray *)o nonWakingTopics:(NSArray *)n
{
	self.enabledTopics = e; self.ignoredTopics = i; self.opportunisticTopics = o; self.nonWakingTopics = n;
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel
{
	NSMethodSignature *sig = [super methodSignatureForSelector:sel];
	if (sig != nil) return sig;
	Class aps = objc_getClass("APSConnection");
	return aps != Nil ? [aps instanceMethodSignatureForSelector:sel] : nil;
}
- (void)forwardInvocation:(NSInvocation *)inv
{
	const char *rt = inv.methodSignature.methodReturnType;
	if (rt != NULL && rt[0] != 'v') {
		NSUInteger len = inv.methodSignature.methodReturnLength;
		if (len > 0 && len <= 64) {
			uint8_t zero[64] = { 0 };
			[inv setReturnValue:zero];
		}
	}
}
@end

static id __attribute__((ns_returns_retained))
calls_aps_init5(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id port, BOOL sleepPush, id q)
{
	(void)self; (void)_cmd; (void)port; (void)sleepPush; (void)q;
	say("APSConnection init bypassed (env=%s)", [env isKindOfClass:[NSString class]] ? ((NSString *)env).UTF8String : "?");
	return [[HKCallsFakeAPSConnection alloc] init];
}
static id __attribute__((ns_returns_retained))
calls_aps_init4(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id port, id q)
{
	return calls_aps_init5(self, _cmd, env, port, NO, q);
}
static id __attribute__((ns_returns_retained))
calls_aps_init2(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id a2)
{
	return calls_aps_init5(self, _cmd, env, a2, NO, nil);
}
static id __attribute__((ns_returns_retained))
calls_aps_init1(__attribute__((ns_consumed)) id self, SEL _cmd, id env)
{
	return calls_aps_init5(self, _cmd, env, nil, NO, nil);
}

static bool
calls_replace_sel(Class c, const char *sel, IMP fn, IMP *was)
{
	Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
	if (m == NULL) return false;
	IMP old = method_setImplementation(m, fn);
	if (was != NULL) *was = old;
	return true;
}

static void
calls_install_aps_bypass(void)
{
	dlopen("/System/Library/PrivateFrameworks/ApplePushService.framework/ApplePushService", RTLD_NOW);
	Class aps = objc_getClass("APSConnection");
	if (aps == Nil) return;
	bool a = calls_replace_sel(aps, "initWithEnvironmentName:namedDelegatePort:enablePushDuringSleep:queue:", (IMP)calls_aps_init5, NULL);
	bool b = calls_replace_sel(aps, "initWithEnvironmentName:namedDelegatePort:queue:", (IMP)calls_aps_init4, NULL);
	bool c = calls_replace_sel(aps, "initWithEnvironmentName:queue:", (IMP)calls_aps_init2, NULL);
	bool d = calls_replace_sel(aps, "initWithEnvironmentName:namedDelegatePort:", (IMP)calls_aps_init2, NULL);
	bool e = calls_replace_sel(aps, "initWithEnvironmentName:", (IMP)calls_aps_init1, NULL);
	say("APSConnection bypass installed (5=%d 4=%d 2q=%d 2p=%d 1=%d)", a, b, c, d, e);
}

/* ---- apsd sync-XPC guard for callservicesd (belt-and-suspenders) ---- */

typedef void *(*calls_xpc_send_sync_fn)(void *conn, void *msg);
typedef const char *(*calls_xpc_get_name_fn)(void *conn);
typedef const char *(*calls_xpc_dict_get_str_fn)(void *dict, const char *key);
typedef void *(*calls_xpc_dict_create_fn)(const char *const *keys, const void *const *vals, size_t count);

static calls_xpc_send_sync_fn calls_orig_xpc_send_sync;
static calls_xpc_get_name_fn calls_real_xpc_get_name;
static calls_xpc_dict_get_str_fn calls_real_xpc_dict_get_str;
static void *calls_real_xpc_err_invalid;
static calls_xpc_dict_create_fn calls_real_xpc_dict_create;
static bool calls_xpc_block_activitykit;
static bool calls_xpc_log_pass;
static int calls_apsd_blocked_logs;
static int calls_vm_pass_logs;
static int calls_xpc_inline_ok;

static bool
calls_str_matches_blocked(const char *s, bool include_activity)
{
	if (s == NULL) {
		return false;
	}
	if (strstr(s, "apsd") != NULL) {
		return true;
	}
	if (include_activity) {
		if (strstr(s, "com.apple.chrono") != NULL ||
		    strstr(s, "chronod") != NULL ||
		    strstr(s, "chronoservices") != NULL ||
		    strstr(s, "activitykit") != NULL ||
		    strstr(s, "ActivityKit") != NULL ||
		    strstr(s, "liveactivit") != NULL ||
		    strstr(s, "sessionkit") != NULL ||
		    strstr(s, "SessionKit") != NULL ||
		    strstr(s, "sessionservices") != NULL ||
		    strstr(s, "ACActivity") != NULL ||
		    strstr(s, "passd") != NULL ||
		    strstr(s, "StatusKit") != NULL) {
			return true;
		}
	}
	return false;
}

static void *
calls_our_xpc_send_sync(void *conn, void *msg)
{
	const char *name = (conn != NULL && calls_real_xpc_get_name != NULL) ? calls_real_xpc_get_name(conn) : NULL;
	const char *bsx = NULL;

	if (calls_xpc_block_activitykit && msg != NULL && calls_real_xpc_dict_get_str != NULL) {
		bsx = calls_real_xpc_dict_get_str(msg, "bsx_service");
		if (bsx == NULL) {
			bsx = calls_real_xpc_dict_get_str(msg, "BSService");
		}
	}
	if (calls_str_matches_blocked(name, calls_xpc_block_activitykit) ||
	    (calls_xpc_block_activitykit && calls_str_matches_blocked(bsx, true))) {
		if (__atomic_fetch_add(&calls_apsd_blocked_logs, 1, __ATOMIC_RELAXED) < 16) {
			say("blocked sync XPC (name=%s bsx=%s) -> XPC_ERROR_CONNECTION_INVALID",
			    name ?: "?", bsx ?: "-");
		}
		if (calls_real_xpc_err_invalid != NULL) {
			return calls_real_xpc_err_invalid;
		}
		return calls_real_xpc_dict_create != NULL ? calls_real_xpc_dict_create(NULL, NULL, 0) : NULL;
	}
	if (calls_xpc_log_pass &&
	    __atomic_fetch_add(&calls_vm_pass_logs, 1, __ATOMIC_RELAXED) < 24) {
		say("sync XPC pass: name=%s bsx=%s", name ?: "(anon)", bsx ?: "-");
	}
	return calls_orig_xpc_send_sync != NULL ? calls_orig_xpc_send_sync(conn, msg) : NULL;
}

static bool
calls_word_relocatable(uint32_t w)
{
	if ((w & 0x7c000000u) == 0x14000000u) return false;
	if ((w & 0xff000010u) == 0x54000000u) return false;
	if ((w & 0x7e000000u) == 0x34000000u) return false;
	if ((w & 0x7e000000u) == 0x36000000u) return false;
	if ((w & 0x1f000000u) == 0x10000000u) return false;
	if ((w & 0x3b000000u) == 0x18000000u) return false;
	if ((w & 0xfe000000u) == 0xd6000000u) return false;
	return true;
}

static bool
calls_hook_xpc_inline(void)
{
	void *at = dlsym(RTLD_DEFAULT, "xpc_connection_send_message_with_reply_sync");
	if (at == NULL) return false;
#if __has_feature(ptrauth_calls)
	uint64_t where = (uint64_t)(uintptr_t)ptrauth_strip(at, ptrauth_key_function_pointer);
	uint64_t target = (uint64_t)(uintptr_t)ptrauth_strip((const void *)calls_our_xpc_send_sync, ptrauth_key_function_pointer);
#else
	uint64_t where = (uint64_t)(uintptr_t)at;
	uint64_t target = (uint64_t)(uintptr_t)(const void *)calls_our_xpc_send_sync;
#endif
	Dl_info d0 = { 0 }, d1 = { 0 };
	int ok0 = dladdr((const void *)(uintptr_t)where, &d0);
	int ok1 = dladdr((const void *)(uintptr_t)(where + 15u), &d1);
	void *s0 = (ok0 && d0.dli_saddr != NULL) ?
#if __has_feature(ptrauth_calls)
	    ptrauth_strip(d0.dli_saddr, ptrauth_key_function_pointer)
#else
	    d0.dli_saddr
#endif
	    : NULL;
	void *s1 = (ok1 && d1.dli_saddr != NULL) ?
#if __has_feature(ptrauth_calls)
	    ptrauth_strip(d1.dli_saddr, ptrauth_key_function_pointer)
#else
	    d1.dli_saddr
#endif
	    : NULL;
	if (!ok0 || !ok1 || s0 == NULL || s0 != (void *)(uintptr_t)where || s1 != s0) {
		return false;
	}
	uint32_t orig[4];
	memcpy(orig, (const void *)(uintptr_t)where, sizeof(orig));
	for (int i = 0; i < 4; i++) {
		if (!calls_word_relocatable(orig[i])) return false;
	}
	vm_address_t tramp = 0;
	if (vm_allocate(mach_task_self(), &tramp, vm_page_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) return false;
	uint64_t resume = where + 16u;
	uint32_t stub[8] = {
		orig[0], orig[1], orig[2], orig[3],
		0x58000050u, 0xd61f0200u, (uint32_t)resume, (uint32_t)(resume >> 32)
	};
	memcpy((void *)(uintptr_t)tramp, stub, sizeof(stub));
	if (vm_protect(mach_task_self(), tramp, vm_page_size, 0, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
		vm_deallocate(mach_task_self(), tramp, vm_page_size);
		return false;
	}
	sys_icache_invalidate((void *)(uintptr_t)tramp, sizeof(stub));
#if __has_feature(ptrauth_calls)
	calls_orig_xpc_send_sync = (calls_xpc_send_sync_fn)ptrauth_sign_unauthenticated(
	    (void *)(uintptr_t)tramp, ptrauth_key_function_pointer, 0);
#else
	calls_orig_xpc_send_sync = (calls_xpc_send_sync_fn)(uintptr_t)tramp;
#endif
	uint32_t jump[4] = { 0x58000050u, 0xd61f0200u, (uint32_t)target, (uint32_t)(target >> 32) };
	vm_address_t page = (vm_address_t)(where & ~(uint64_t)(vm_page_size - 1));
	vm_size_t len = (vm_size_t)(((where + sizeof(jump) + vm_page_size - 1) & ~(uint64_t)(vm_page_size - 1)) - page);
	if (vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
		calls_orig_xpc_send_sync = NULL;
		vm_deallocate(mach_task_self(), tramp, vm_page_size);
		return false;
	}
	memcpy((void *)(uintptr_t)where, jump, sizeof(jump));
	vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_EXECUTE);
	sys_icache_invalidate((void *)(uintptr_t)where, sizeof(jump));
	return true;
}

static unsigned
calls_rebind_xpc_image(const struct mach_header_64 *h, intptr_t slide)
{
	const struct load_command *lc = (const void *)(h + 1);
	const struct segment_command_64 *linkedit = NULL;
	const struct symtab_command *symtab = NULL;
	const struct dysymtab_command *dysymtab = NULL;
	unsigned rebound = 0;

	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT)) {
			linkedit = (const void *)lc;
		} else if (lc->cmd == LC_SYMTAB) {
			symtab = (const void *)lc;
		} else if (lc->cmd == LC_DYSYMTAB) {
			dysymtab = (const void *)lc;
		}
	}
	if (!linkedit || !symtab || !dysymtab) return 0;
	const uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
	const struct nlist_64 *syms = (const void *)(base + symtab->symoff);
	const char *strs = (const char *)(base + symtab->stroff);
	const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);
	const size_t ps = (size_t)getpagesize();

	lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_SEGMENT_64) continue;
		const struct segment_command_64 *seg = (const void *)lc;
		const struct section_64 *sect = (const void *)(seg + 1);
		for (uint32_t s = 0; s < seg->nsects; ++s, ++sect) {
			const uint32_t type = sect->flags & SECTION_TYPE;
			if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
			const bool is_auth_got = strcmp(sect->sectname, "__auth_got") == 0;
			void **slots = (void **)((uintptr_t)slide + (uintptr_t)sect->addr);
			for (uint64_t k = 0; k < sect->size / sizeof(void *); ++k) {
				const uint32_t idx = indirect[sect->reserved1 + k];
				if (idx & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
				const char *sym = strs + syms[idx].n_un.n_strx;
				if (strcmp(sym, "_xpc_connection_send_message_with_reply_sync") != 0) continue;
#if __has_feature(ptrauth_calls)
				void *signed_hook = is_auth_got
				    ? ptrauth_auth_and_resign((void *)calls_our_xpc_send_sync, ptrauth_key_function_pointer, 0,
				        ptrauth_key_asia, &slots[k])
				    : (void *)calls_our_xpc_send_sync;
#else
				void *signed_hook = (void *)calls_our_xpc_send_sync;
#endif
				if (slots[k] == signed_hook) continue;
				const uintptr_t page = (uintptr_t)&slots[k] & ~(uintptr_t)(ps - 1);
				if (mprotect((void *)page, ps, PROT_READ | PROT_WRITE) != 0 &&
				    vm_protect(mach_task_self(), page, (vm_size_t)ps, false,
				        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
					continue;
				}
				if (calls_orig_xpc_send_sync == NULL) {
#if __has_feature(ptrauth_calls)
					calls_orig_xpc_send_sync = (calls_xpc_send_sync_fn)(is_auth_got
					    ? ptrauth_auth_and_resign(slots[k], ptrauth_key_asia, &slots[k],
					        ptrauth_key_function_pointer, 0)
					    : slots[k]);
#else
					calls_orig_xpc_send_sync = (calls_xpc_send_sync_fn)slots[k];
#endif
				}
				slots[k] = signed_hook;
				rebound++;
			}
		}
	}
	return rebound;
}

static void
calls_xpc_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;
	if (calls_xpc_inline_ok || h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "ApplePushService") != NULL ||
	    strstr(info.dli_fname, "IDSFoundation") != NULL ||
	    (calls_xpc_block_activitykit &&
	     (strstr(info.dli_fname, "BoardServices") != NULL ||
	      strstr(info.dli_fname, "ActivityKit") != NULL ||
	      strstr(info.dli_fname, "ChronoServices") != NULL))) {
		unsigned n = calls_rebind_xpc_image((const struct mach_header_64 *)h, slide);
		if (n > 0) {
			say("sync-XPC GOT rebound %u slot(s) in %s", n, info.dli_fname);
		}
	}
}

static void
calls_install_xpc_guard(bool block_activity, bool log_pass)
{
	calls_xpc_block_activitykit = block_activity;
	calls_xpc_log_pass = log_pass;
	calls_real_xpc_get_name = (calls_xpc_get_name_fn)dlsym(RTLD_DEFAULT, "xpc_connection_get_name");
	calls_real_xpc_dict_get_str = (calls_xpc_dict_get_str_fn)dlsym(RTLD_DEFAULT, "xpc_dictionary_get_string");
	calls_real_xpc_err_invalid = dlsym(RTLD_DEFAULT, "_xpc_error_connection_invalid");
	calls_real_xpc_dict_create = (calls_xpc_dict_create_fn)dlsym(RTLD_DEFAULT, "xpc_dictionary_create");
	calls_xpc_inline_ok = calls_hook_xpc_inline() ? 1 : 0;
	if (!calls_xpc_inline_ok) {
		_dyld_register_func_for_add_image(calls_xpc_image_added);
	}
	say("sync-XPC guard installed (inline=%d got_watch=%d err_sym=%d activity=%d)",
	    calls_xpc_inline_ok, !calls_xpc_inline_ok, calls_real_xpc_err_invalid != NULL,
	    block_activity ? 1 : 0);
}

/* callservicesd's CXCallSourceManager, caught as it is made (its delegate: CSDProviderCallDataSource) */
static IMP manager_init_was;
static IMP manager_init3_was;
static IMP manager_init4_was;

static void
manager_capture(id made, id delegate, dispatch_queue_t q)
{
	say("a call source manager is made (delegate %s)", delegate ? object_getClassName(delegate) : "none");
	if (made != nil && manager == nil) {
		manager = made;
		trace_install();
		/* (all295 cleanup) route_watch() not any more: its CSDCallStateController pick and AVSystemController notes never fired */
		speaker_notes();
		/* (once callservicesd has set up the rest: its own sources are added right after) */
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), q ? q : dispatch_get_main_queue(), ^{
			calls_start();
		});
	}
}

static id
manager_init(id self, SEL _cmd, id delegate, dispatch_queue_t q)
{
	id made = ((id (*)(id, SEL, id, dispatch_queue_t))manager_init_was)(self, _cmd, delegate, q);
	manager_capture(made, delegate, q);
	return made;
}

static id
manager_init3(id self, SEL _cmd, id delegate, dispatch_queue_t q, id a3)
{
	id made = ((id (*)(id, SEL, id, dispatch_queue_t, id))manager_init3_was)(self, _cmd, delegate, q, a3);
	manager_capture(made, delegate, q);
	return made;
}

static id
manager_init4(id self, SEL _cmd, id delegate, dispatch_queue_t q, id a3, id a4)
{
	id made = ((id (*)(id, SEL, id, dispatch_queue_t, id, id))manager_init4_was)(self, _cmd, delegate, q, a3, a4);
	manager_capture(made, delegate, q);
	return made;
}

/*
 * ---- the speaker button, in the in-call screen (12-11, all293) --------------------------------------------------------
 * all290-292: no pick ever reached callservicesd and iOS's audio system never named a picked route there. So the library
 * is also in InCallService (etc/inject.conf): the screen's TURouteController picks are logged with the routes it offers,
 * and a pick of the speaker / receiver is posted as a notification ("org.hakios.calls.speaker.1" / ".0") that callservicesd
 * turns into "S 1" / "S 0" for the kernel (a notification passes the in-call screen's sandbox; the device might not).
 */
#define SPEAKER_ON_NOTE  "org.hakios.calls.speaker.1"
#define SPEAKER_OFF_NOTE "org.hakios.calls.speaker.0"
static bool ics_speaker;        /* (the in-call screen: the loudspeaker is picked) */

static void
ics_route_text(id route, char *text, size_t size)
{
	BOOL speaker = [route respondsToSelector:sel_registerName("isSpeaker")] &&
	    ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isSpeaker"));
	BOOL receiver = [route respondsToSelector:sel_registerName("isReceiver")] &&
	    ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isReceiver"));
	NSString *ident = [route respondsToSelector:sel_registerName("uniqueIdentifier")] ? [route valueForKey:@"uniqueIdentifier"] : nil;

	snprintf(text, size, "\"%s\"%s%s", ident ? ident.UTF8String : "?", speaker ? " SPEAKER" : "", receiver ? " RECEIVER" : "");
}

static void
ics_pick(id controller, id route, const char *how)
{
	char text[200];

	if (route == nil) {
		say("the screen picks %s: NO ROUTE", how);
		return;
	}
	ics_route_text(route, text, sizeof(text));
	say("the screen picks %s: %s", how, text);
	if ([route respondsToSelector:sel_registerName("isSpeaker")] &&
	    ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isSpeaker"))) {
		ics_speaker = true;
		notify_post(SPEAKER_ON_NOTE);
	} else if ([route respondsToSelector:sel_registerName("isReceiver")] &&
	    ((BOOL (*)(id, SEL))objc_msgSend)(route, sel_registerName("isReceiver"))) {
		ics_speaker = false;
		notify_post(SPEAKER_OFF_NOTE);
	}
}

static void
ics_routes(id controller)
{
	static int told;
	NSMutableArray *names = [NSMutableArray array];

	if (told++ >= 12) {
		return;
	}
	@try {
		for (id route in [controller valueForKey:@"routes"]) {
			char text[200];

			ics_route_text(route, text, sizeof(text));
			[names addObject:@(text)];
		}
	} @catch (NSException *e) {
		[names addObject:@"(unreadable)"];
	}
	say("the screen's routes: %s", [[names componentsJoinedByString:@", "] UTF8String]);
}

static IMP ics_pick1_was, ics_pick2_was, ics_pick3_was, ics_pick4_was;

/*
 * (all294) all293 found it: the screen's TURouteController has NO routes ("Forcing speaker/audioRoute button to be selected=1
 * due to 0 audio routes" in InCallService): iOS's audio system offers none here, so the button shows on and does nothing.
 * When its list is empty, the screen is given two: "hakios.receiver" (the earpiece) and "hakios.speaker"; a pick of one of
 * them is ours (the state, the screen told through handleRoutesByUniqueIdentifierUpdated:, callservicesd -> the kernel).
 * Every call begins on the earpiece (callservicesd posts org.hakios.calls.idle between calls).
 */
#define CALLS_IDLE_NOTE "org.hakios.calls.idle"
static IMP ics_rbu_was, ics_routes_was, ics_picked_was, ics_spk_was, ics_rcv_was, ics_handle_was;
static __weak id ics_controller;

static id
ics_route(bool speaker)
{
	Class class = objc_getClass("TURoute");
	id route = [[class alloc] initWithUniqueIdentifier:speaker ? @"hakios.speaker" : @"hakios.receiver"
	    name:speaker ? @"Speaker" : @"iPhone"];

	((void (*)(id, SEL, BOOL))objc_msgSend)(route, sel_registerName(speaker ? "setSpeaker:" : "setReceiver:"), YES);
	((void (*)(id, SEL, BOOL))objc_msgSend)(route, sel_registerName("setCurrentlyPicked:"), speaker == ics_speaker);
	if (!speaker) {
		((void (*)(id, SEL, BOOL))objc_msgSend)(route, sel_registerName("setDefaultRoute:"), YES);
	}
	return route;
}

/*
 * (all296) all295's first call: speaker on, then NOT back. audiomxd crashed right after the switch (FigUserCrashWithMessage,
 * CoreMedia +0x10c; also on calls10/11, never on all294's good call); once it was back, the screen's list was evidently no
 * longer empty, so all294/295 (ours only for an EMPTY list) gave the screen the real list -- no earpiece to go back to.
 * Now the screen ALWAYS has ours: real built-in speaker/receiver routes are replaced by ours, any other real route (Bluetooth,
 * AirPods, car, wired) is kept and then ours are not picked if it is. The real routes are said the first times they differ.
 */
static bool
ics_flag(id route, const char *what)
{
	SEL sel = sel_registerName(what);

	return [route respondsToSelector:sel] && ((BOOL (*)(id, SEL))objc_msgSend)(route, sel);
}

static bool
ics_builtin(id route)
{
	NSString *ident = [route respondsToSelector:sel_registerName("uniqueIdentifier")] ? [route valueForKey:@"uniqueIdentifier"] : nil;

	return ics_flag(route, "isSpeaker") || ics_flag(route, "isReceiver") ||
	    ([ident isKindOfClass:[NSString class]] && [ident hasPrefix:@"hakios."]);
}

static void
ics_tell_real(id real)
{
	static int told;
	static NSUInteger last_count = ~0ul;
	NSUInteger count = [real respondsToSelector:@selector(count)] ? [real count] : 0;
	NSMutableArray *names = [NSMutableArray array];

	if (count == last_count || told >= 8) {
		return;
	}
	last_count = count;
	told++;
	for (id route in ([real isKindOfClass:[NSDictionary class]] ? [real allValues] : real)) {
		char text[200];

		ics_route_text(route, text, sizeof(text));
		[names addObject:@(text)];
	}
	say("the screen's REAL routes now (%lu): %s", (unsigned long)count, [[names componentsJoinedByString:@", "] UTF8String]);
}

/* the real routes as a list: ours instead of the built-in ones; *other_picked = a kept (other) route is the picked one */
static NSArray *
ics_merged_list(id real, bool *other_picked)
{
	NSMutableArray *list = [NSMutableArray array];
	bool other = false;

	if (real != nil && [real respondsToSelector:@selector(count)] && [real count] != 0) {
		ics_tell_real(real);
		for (id route in ([real isKindOfClass:[NSDictionary class]] ? [real allValues] : real)) {
			if (ics_builtin(route)) {
				continue;
			}
			[list addObject:route];
			other = other || ics_flag(route, "isCurrentlyPicked");
		}
	}
	if (other_picked != NULL) {
		*other_picked = other;
	}
	return list;
}

static id
ics_route_picked(bool speaker, bool other_picked)
{
	id route = ics_route(speaker);

	if (other_picked) {
		((void (*)(id, SEL, BOOL))objc_msgSend)(route, sel_registerName("setCurrentlyPicked:"), NO);
	}
	return route;
}

static NSArray *
ics_merge_array(id real)
{
	bool other;
	NSMutableArray *list = [ics_merged_list(real, &other) mutableCopy];

	[list insertObject:ics_route_picked(true, other) atIndex:0];
	[list insertObject:ics_route_picked(false, other) atIndex:0];
	return list;
}

static NSDictionary *
ics_merge_dict(id real)
{
	bool other;
	NSMutableDictionary *dict = [NSMutableDictionary dictionary];

	for (id route in ics_merged_list(real, &other)) {
		id ident = [route valueForKey:@"uniqueIdentifier"];

		if (ident != nil) {
			dict[ident] = route;
		}
	}
	dict[@"hakios.receiver"] = ics_route_picked(false, other);
	dict[@"hakios.speaker"] = ics_route_picked(true, other);
	return dict;
}

static id
ics_rbu_fn(id self, SEL _cmd)
{
	id real = ((id (*)(id, SEL))ics_rbu_was)(self, _cmd);

	ics_controller = self;
	return ics_merge_dict(real);
}

static id
ics_routes_fn(id self, SEL _cmd)
{
	id real = ((id (*)(id, SEL))ics_routes_was)(self, _cmd);

	ics_controller = self;
	return ics_merge_array(real);
}

static id
ics_picked_fn(id self, SEL _cmd)
{
	id real = ((id (*)(id, SEL))ics_picked_was)(self, _cmd);

	/* a picked Bluetooth/car/wired route stays; a real built-in one (or none) = ours */
	return real != nil && !ics_builtin(real) ? real : ics_route(ics_speaker);
}

static id
ics_spk_fn(id self, SEL _cmd)
{
	(void)((id (*)(id, SEL))ics_spk_was)(self, _cmd);
	return ics_route(true);
}

static id
ics_rcv_fn(id self, SEL _cmd)
{
	(void)((id (*)(id, SEL))ics_rcv_was)(self, _cmd);
	return ics_route(false);
}

static void
ics_handle_fn(id self, SEL _cmd, id updated)
{
	ics_controller = self;
	((void (*)(id, SEL, id))ics_handle_was)(self, _cmd, ics_merge_dict(updated));
}

/* a pick of one of our two routes: true when it was ours (the real pick is then not made: callservicesd has no such route) */
static bool
ics_pick_ours(id controller, id route)
{
	NSString *ident = [route respondsToSelector:sel_registerName("uniqueIdentifier")] ? [route valueForKey:@"uniqueIdentifier"] : nil;

	if (![ident isKindOfClass:[NSString class]] || ![ident hasPrefix:@"hakios."]) {
		return false;
	}
	ics_speaker = [ident isEqualToString:@"hakios.speaker"];
	say("the screen picks OUR route %s", ics_speaker ? "THE LOUDSPEAKER" : "the earpiece");
	notify_post(ics_speaker ? SPEAKER_ON_NOTE : SPEAKER_OFF_NOTE);
	if (ics_handle_was != NULL) {
		id real = ics_rbu_was != NULL ? ((id (*)(id, SEL))ics_rbu_was)(controller, sel_registerName("routesByUniqueIdentifier")) : nil;

		((void (*)(id, SEL, id))ics_handle_was)(controller, sel_registerName("handleRoutesByUniqueIdentifierUpdated:"),
		    ics_merge_dict(real));
	}
	return true;
}

static void
ics_pick1_fn(id self, SEL _cmd, id route)
{
	ics_routes(self);
	if (ics_pick_ours(self, route)) {
		return;
	}
	ics_pick(self, route, "pickRoute:");
	((void (*)(id, SEL, id))ics_pick1_was)(self, _cmd, route);
}

static void
ics_pick2_fn(id self, SEL _cmd, id route, long long provenance)
{
	ics_routes(self);
	if (ics_pick_ours(self, route)) {
		return;
	}
	ics_pick(self, route, "pickRoute:routeSelectionProvenance:");
	((void (*)(id, SEL, id, long long))ics_pick2_was)(self, _cmd, route, provenance);
}

static void
ics_pick3_fn(id self, SEL _cmd, id identifier)
{
	id route = nil;

	@try {
		route = [[self valueForKey:@"routesByUniqueIdentifier"] objectForKey:identifier];
	} @catch (NSException *e) {
	}
	ics_routes(self);
	if (ics_pick_ours(self, route)) {
		return;
	}
	ics_pick(self, route, "pickRouteWithUniqueIdentifier:");
	((void (*)(id, SEL, id))ics_pick3_was)(self, _cmd, identifier);
}

static void
ics_pick4_fn(id self, SEL _cmd, id identifier, long long provenance)
{
	id route = nil;

	@try {
		route = [[self valueForKey:@"routesByUniqueIdentifier"] objectForKey:identifier];
	} @catch (NSException *e) {
	}
	ics_routes(self);
	if (ics_pick_ours(self, route)) {
		return;
	}
	ics_pick(self, route, "pickRouteWithUniqueIdentifier:routeSelectionProvenance:");
	((void (*)(id, SEL, id, long long))ics_pick4_was)(self, _cmd, identifier, provenance);
}

static void
ics_init(void)
{
	Class class = objc_getClass("TURouteController");
	struct {
		const char *sel;
		IMP fn;
		IMP *was;
	} hooks[] = {
		{ "pickRoute:", (IMP)ics_pick1_fn, &ics_pick1_was },
		{ "pickRoute:routeSelectionProvenance:", (IMP)ics_pick2_fn, &ics_pick2_was },
		{ "pickRouteWithUniqueIdentifier:", (IMP)ics_pick3_fn, &ics_pick3_was },
		{ "pickRouteWithUniqueIdentifier:routeSelectionProvenance:", (IMP)ics_pick4_fn, &ics_pick4_was },
	};
	unsigned done = 0;

	for (unsigned i = 0; class != Nil && i < sizeof(hooks) / sizeof(hooks[0]); i++) {
		Method m = class_getInstanceMethod(class, sel_registerName(hooks[i].sel));

		if (m != NULL) {
			*hooks[i].was = method_setImplementation(m, hooks[i].fn);
			done++;
		}
	}
	say("in the in-call screen: %u of 4 TURouteController picks watched", done);
	{
		struct {
			const char *sel;
			IMP fn;
			IMP *was;
		} lists[] = {
			{ "routesByUniqueIdentifier", (IMP)ics_rbu_fn, &ics_rbu_was },
			{ "routes", (IMP)ics_routes_fn, &ics_routes_was },
			{ "pickedRoute", (IMP)ics_picked_fn, &ics_picked_was },
			{ "speakerRoute", (IMP)ics_spk_fn, &ics_spk_was },
			{ "receiverRoute", (IMP)ics_rcv_fn, &ics_rcv_was },
			{ "handleRoutesByUniqueIdentifierUpdated:", (IMP)ics_handle_fn, &ics_handle_was },
		};
		unsigned got = 0;

		for (unsigned i = 0; class != Nil && i < sizeof(lists) / sizeof(lists[0]); i++) {
			Method m = class_getInstanceMethod(class, sel_registerName(lists[i].sel));

			if (m != NULL) {
				*lists[i].was = method_setImplementation(m, lists[i].fn);
				got++;
			}
		}
		/* ics_picked_fn needs the real list: without it, no own routes at all */
		if (ics_rbu_was == NULL) {
			say("in the in-call screen: no routesByUniqueIdentifier: no own routes");
		}
		say("in the in-call screen: %u of 6 route list methods given our earpiece + speaker when empty", got);
	}
	{
		int token;

		notify_register_dispatch(CALLS_IDLE_NOTE, &token, dispatch_get_main_queue(), ^(int t) {
			id controller = ics_controller;

			if (!ics_speaker) {
				return;
			}
			ics_speaker = false;        /* (the next call begins on the earpiece, as the kernel's) */
			if (controller != nil && ics_handle_was != NULL && ics_rbu_was != NULL) {
				id real = ((id (*)(id, SEL))ics_rbu_was)(controller, sel_registerName("routesByUniqueIdentifier"));

				((void (*)(id, SEL, id))ics_handle_was)(controller, sel_registerName("handleRoutesByUniqueIdentifierUpdated:"),
				    ics_merge_dict(real));
			}
		});
	}
}

/* (callservicesd) the in-call screen's speaker picks, for the kernel */
static void
speaker_notes(void)
{
	int token;

	notify_register_dispatch(SPEAKER_ON_NOTE, &token, queue, ^(int t) {
		say("the in-call screen picked THE LOUDSPEAKER");
		route_last = 1;
		voice_write("S 1");
	});
	notify_register_dispatch(SPEAKER_OFF_NOTE, &token, queue, ^(int t) {
		say("the in-call screen picked the receiver");
		route_last = 0;
		voice_write("S 0");
	});
}

static void
dump_cls_methods(const char *name)
{
	Class c = objc_getClass(name);
	if (c == Nil) {
		say("probe: class %s absent", name);
		return;
	}
	unsigned n = 0;
	Method *ms = class_copyMethodList(c, &n);
	say("probe: class %s has %u instance methods", name, n);
	for (unsigned i = 0; ms != NULL && i < n && i < 60; i++) {
		say("probe:  -[%s %s] %s", name, sel_getName(method_getName(ms[i])), method_getTypeEncoding(ms[i]) ?: "?");
	}
	free(ms);
}

static void
hk_say_pc(const char *tag, unsigned t, const char *what, uintptr_t pc)
{
	Dl_info dl;

	pc &= 0x0000007fffffffffUL;
	if (pc != 0 && dladdr((void *)pc, &dl) && dl.dli_fname != NULL) {
		const char *img = strrchr(dl.dli_fname, '/') ? strrchr(dl.dli_fname, '/') + 1 : dl.dli_fname;
		say("sample %s t%u %s %s`%s+%#lx", tag, t, what, img, dl.dli_sname ?: "?",
		    (unsigned long)(pc - (uintptr_t)(dl.dli_saddr ?: dl.dli_fbase)));
	} else {
		say("sample %s t%u %s %#lx", tag, t, what, (unsigned long)pc);
	}
}

static void
hk_sample_threads(const char *tag)
{
	thread_act_array_t threads;
	mach_msg_type_number_t count = 0;
	thread_t self = mach_thread_self();
	uintptr_t pcs[14];

	if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) {
		return;
	}
	say("sample %s: %u threads", tag, count);
	for (unsigned t = 0; t < count && t < 16; t++) {
		arm_thread_state64_t st;
		mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
		char tname[64] = "";
		pthread_t pt = pthread_from_mach_thread_np(threads[t]);
		uintptr_t lo = 0, hi = 0;
		unsigned got = 0;

		if (threads[t] == self) {
			continue;
		}
		if (pt != NULL) {
			pthread_getname_np(pt, tname, sizeof(tname));
			hi = (uintptr_t)pthread_get_stackaddr_np(pt);
			lo = hi - pthread_get_stacksize_np(pt);
		}
		if (thread_suspend(threads[t]) != KERN_SUCCESS) {
			continue;
		}
		if (thread_get_state(threads[t], ARM_THREAD_STATE64, (thread_state_t)&st, &n) == KERN_SUCCESS) {
			uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(st);

			pcs[got++] = (uintptr_t)__darwin_arm_thread_state64_get_pc(st);
			pcs[got++] = (uintptr_t)__darwin_arm_thread_state64_get_lr(st);
			while (got < 14 && fp >= lo && fp + 16 <= hi && (fp & 7) == 0) {
				uintptr_t *frame = (uintptr_t *)fp;
				pcs[got++] = frame[1];
				if (frame[0] <= fp) {
					break;
				}
				fp = frame[0];
			}
		}
		thread_resume(threads[t]);
		say("sample %s t%u '%s' (%u frames)", tag, t, tname, got);
		for (unsigned i = 0; i < got; i++) {
			hk_say_pc(tag, t, i == 0 ? "pc" : i == 1 ? "lr" : "fr", pcs[i]);
		}
	}
	for (unsigned t = 0; t < count; t++) {
		mach_port_deallocate(mach_task_self(), threads[t]);
	}
	vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(threads[0]));
	mach_port_deallocate(mach_task_self(), self);
}

static volatile int phone_main_ticked;

static void *
watchdog_thread(void *arg)
{
	const char *who = (const char *)arg;

	sleep(6);
	if (strcmp(who, "MobilePhone") == 0 || strcmp(who, "ScreenshotServicesService") == 0) {
		if (!phone_main_ticked) {
			char tag[64];
			snprintf(tag, sizeof(tag), "%s-6s", who);
			say("%s main queue STILL BLOCKED after 6s!", who);
			hk_sample_threads(tag);
		} else {
			say("%s main queue alive after 6s", who);
		}
	} else if (manager == nil) {
		say("callservicesd manager still nil after 6s; sampling threads");
		dump_cls_methods("CXCallSourceManager");
		hk_sample_threads("callservicesd-6s");
	}
	return NULL;
}

static void
try_hook_manager(void)
{
	Class c;
	Method m;

	if (manager_init_was != NULL || manager_init3_was != NULL || manager_init4_was != NULL) {
		return;
	}
	c = objc_getClass("CXCallSourceManager");
	if (c == Nil) {
		return;
	}
	unsigned hooked = 0;
	m = class_getInstanceMethod(c, sel_registerName("initWithDelegate:queue:"));
	if (m != NULL) {
		manager_init_was = method_setImplementation(m, (IMP)manager_init);
		hooked++;
	}
	static const char *const init3s[] = {
		"initWithDelegate:queue:featureFlags:",
		"initWithDelegate:queue:delegateQueue:",
		"initWithDelegate:queue:transactionManager:",
	};
	for (unsigned i = 0; i < sizeof(init3s) / sizeof(init3s[0]) && manager_init3_was == NULL; i++) {
		m = class_getInstanceMethod(c, sel_registerName(init3s[i]));
		if (m != NULL) {
			manager_init3_was = method_setImplementation(m, (IMP)manager_init3);
			hooked++;
			say("hooked -[%s %s]", "CXCallSourceManager", init3s[i]);
		}
	}
	static const char *const init4s[] = {
		"initWithDelegate:queue:featureFlags:transactionManager:",
		"initWithDelegate:queue:delegateQueue:featureFlags:",
	};
	for (unsigned i = 0; i < sizeof(init4s) / sizeof(init4s[0]) && manager_init4_was == NULL; i++) {
		m = class_getInstanceMethod(c, sel_registerName(init4s[i]));
		if (m != NULL) {
			manager_init4_was = method_setImplementation(m, (IMP)manager_init4);
			hooked++;
			say("hooked -[%s %s]", "CXCallSourceManager", init4s[i]);
		}
	}
	if (hooked == 0) {
		return;
	}
	say("loaded: waiting for callservicesd's call source manager (%u init hooks)", hooked);
}

static void
calls_image_added(const struct mach_header *mh, intptr_t slide)
{
	(void)mh;
	(void)slide;
	if (manager_init_was == NULL) {
		try_hook_manager();
	}
}

static BOOL
tu_cap_yes(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return YES;
}

static int
tu_cap_direct(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return 2; /* TUCallCapabilitiesSupportDirect */
}

static IMP tu_dial1_was, tu_dial2_was, tu_launch_was, ui_openurl_was, csd_dial1_was, csd_dial2_was;
static id
tu_dial1_fn(id self, SEL _cmd, id req)
{
	say("TUCallCenter dialWithRequest: %s", req ? object_getClassName(req) : "nil");
	return ((id (*)(id, SEL, id))tu_dial1_was)(self, _cmd, req);
}
static void
tu_dial2_fn(id self, SEL _cmd, id req, id comp)
{
	say("TUCallCenter dialWithRequest:completion: %s", req ? object_getClassName(req) : "nil");
	((void (*)(id, SEL, id, id))tu_dial2_was)(self, _cmd, req, comp);
}
static void
tu_launch_fn(id self, SEL _cmd, id req, id comp)
{
	say("TUCallCenter launchAppForDialRequest:completion: %s", req ? object_getClassName(req) : "nil");
	if (req != nil && strcmp(getprogname(), "MobilePhone") == 0) {
		@try {
			if ([req respondsToSelector:sel_registerName("setShowUIPrompt:")]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(req, sel_registerName("setShowUIPrompt:"), NO);
			}
			if ([req respondsToSelector:sel_registerName("setShouldSuppressInCallUI:")]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(req, sel_registerName("setShouldSuppressInCallUI:"), NO);
			}
			id c = nil;
			if (tu_dial1_was != NULL) {
				c = ((id (*)(id, SEL, id))tu_dial1_was)(self, sel_registerName("dialWithRequest:"), req);
			} else if ([self respondsToSelector:sel_registerName("dialWithRequest:")]) {
				c = ((id (*)(id, SEL, id))objc_msgSend)(self, sel_registerName("dialWithRequest:"), req);
			}
			say("MobilePhone Recents direct-dial returned call=%s", c ? object_getClassName(c) : "nil");
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
				calls_open_incall_ui("recents-dial");
			});
			if (comp != nil) {
				((void (^)(NSError *))comp)(nil);
			}
			return;
		} @catch (NSException *e) {
			say("MobilePhone Recents direct-dial exception: %s", e.reason.UTF8String ?: "?");
		}
	}
	((void (*)(id, SEL, id, id))tu_launch_was)(self, _cmd, req, comp);
}
static void
ui_openurl_fn(id self, SEL _cmd, id url, id opts, id comp)
{
	NSString *scheme = [url respondsToSelector:@selector(scheme)] ? [url performSelector:@selector(scheme)] : nil;
	say("UIApplication openURL scheme=%s", scheme ? scheme.UTF8String : "?");
	if (scheme != nil && ([scheme caseInsensitiveCompare:@"tel"] == NSOrderedSame ||
	    [scheme caseInsensitiveCompare:@"telprompt"] == NSOrderedSame)) {
		@try {
			Class dr_cls = objc_getClass("TUDialRequest");
			Class cc_cls = objc_getClass("TUCallCenter");
			id req = nil;
			if (dr_cls != Nil && [dr_cls instancesRespondToSelector:sel_registerName("initWithURL:")]) {
				req = ((id (*)(id, SEL, id))objc_msgSend)([dr_cls alloc], sel_registerName("initWithURL:"), url);
			}
			if (req == nil && dr_cls != Nil) {
				Class pm_cls = objc_getClass("TUCallProviderManager");
				Class h_cls = objc_getClass("TUHandle");
				id pm = pm_cls != Nil ? [[pm_cls alloc] init] : nil;
				id tp = (pm != nil && [pm respondsToSelector:sel_registerName("telephonyProvider")]) ?
				    ((id (*)(id, SEL))objc_msgSend)(pm, sel_registerName("telephonyProvider")) : nil;
				NSString *raw = [url respondsToSelector:@selector(resourceSpecifier)] ?
				    [url performSelector:@selector(resourceSpecifier)] : nil;
				if (tp != nil && raw != nil) {
					req = ((id (*)(id, SEL, id))objc_msgSend)([dr_cls alloc], sel_registerName("initWithProvider:"), tp);
					if (req != nil && h_cls != Nil) {
						id h = ((id (*)(id, SEL, NSInteger, id))objc_msgSend)([h_cls alloc],
						    sel_registerName("initWithType:value:"), (NSInteger)2, raw);
						if ([req respondsToSelector:sel_registerName("setHandle:")]) {
							((void (*)(id, SEL, id))objc_msgSend)(req, sel_registerName("setHandle:"), h);
						}
					}
				}
			}
			if (req != nil && cc_cls != Nil && [cc_cls respondsToSelector:sel_registerName("sharedInstance")]) {
				if ([req respondsToSelector:sel_registerName("setShowUIPrompt:")]) {
					((void (*)(id, SEL, BOOL))objc_msgSend)(req, sel_registerName("setShowUIPrompt:"), NO);
				}
				if ([req respondsToSelector:sel_registerName("setShouldSuppressInCallUI:")]) {
					((void (*)(id, SEL, BOOL))objc_msgSend)(req, sel_registerName("setShouldSuppressInCallUI:"), NO);
				}
				id cc = ((id (*)(id, SEL))objc_msgSend)(cc_cls, sel_registerName("sharedInstance"));
				say("MobilePhone direct-dialing via TUCallCenter (req=%s valid=%d desc=%s)",
				    object_getClassName(req),
				    [req respondsToSelector:sel_registerName("isValid")] ?
				        (int)((BOOL (*)(id, SEL))objc_msgSend)(req, sel_registerName("isValid")) : -1,
				    [req description].UTF8String ?: "?");
				if ([cc respondsToSelector:sel_registerName("dialWithRequest:")]) {
					id c = ((id (*)(id, SEL, id))objc_msgSend)(cc, sel_registerName("dialWithRequest:"), req);
					say("MobilePhone direct-dial returned call=%s", c ? object_getClassName(c) : "nil");
				} else if ([cc respondsToSelector:sel_registerName("dialWithRequest:completion:")]) {
					((void (*)(id, SEL, id, id))objc_msgSend)(cc, sel_registerName("dialWithRequest:completion:"), req, nil);
					say("MobilePhone direct-dial sent with nil completion");
				}
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
					calls_open_incall_ui("mobilephone-dial");
				});
				if (comp != nil) {
					void (^cblk)(BOOL) = comp;
					cblk(YES);
				}
				return;
			}
		} @catch (NSException *e) {
			say("MobilePhone direct-dial exception: %s", e.reason.UTF8String ?: "?");
		}
	}
	((void (*)(id, SEL, id, id, id))ui_openurl_was)(self, _cmd, url, opts, comp);
}
static id
csd_dial1_fn(id self, SEL _cmd, id req)
{
	say("CSDCallStateController dialWithRequest: %s", req ? object_getClassName(req) : "nil");
	return ((id (*)(id, SEL, id))csd_dial1_was)(self, _cmd, req);
}
static void
csd_dial2_fn(id self, SEL _cmd, id req, id comp)
{
	say("CSDCallStateController dialWithRequest:completion: %s", req ? object_getClassName(req) : "nil");
	((void (*)(id, SEL, id, id))csd_dial2_was)(self, _cmd, req, comp);
}

static void
calls_enable_tu_capabilities(void)
{
	Class tc = objc_getClass("TUCallCapabilities");
	if (tc != Nil) {
		static const char *const cls_sels[] = {
			"supportsTelephonyCalls",
			"supportsPrimaryCalling",
			"isDirectTelephonyCallingCurrentlyAvailable",
			"canAttemptTelephonyCallsWithoutBringingUpAirplaneMode",
			"supportsDisplayingTelephonyCalls",
			"areCTCapabilitiesValid",
			"supportsCellularData",
		};
		unsigned ok = 0;
		for (unsigned i = 0; i < sizeof(cls_sels) / sizeof(cls_sels[0]); i++) {
			Method m = class_getClassMethod(tc, sel_registerName(cls_sels[i]));
			if (m != NULL) {
				method_setImplementation(m, (IMP)tu_cap_yes);
				ok++;
			}
		}
		Method md = class_getClassMethod(tc, sel_registerName("telephonyCallSupport"));
		if (md != NULL) {
			method_setImplementation(md, (IMP)tu_cap_direct);
			ok++;
		}
		say("TUCallCapabilities hooked %u class capability getters", ok);
	}
	Class tcs = objc_getClass("TUCallCapabilitiesState");
	if (tcs != Nil) {
		static const char *const inst_sels[] = {
			"supportsPrimaryCalling",
			"supportsTelephonyCalls",
			"isCTCapabilitiesValid",
			"areCTCapabilitiesValid",
			"isDirectTelephonyCallingCurrentlyAvailable",
			"canAttemptTelephonyCallsWithoutBringingUpAirplaneMode",
			"supportsDisplayingTelephonyCalls",
			"supportsCellularData",
			"supportsRelayCalling",
		};
		unsigned ok = 0;
		for (unsigned i = 0; i < sizeof(inst_sels) / sizeof(inst_sels[0]); i++) {
			Method m = class_getInstanceMethod(tcs, sel_registerName(inst_sels[i]));
			if (m != NULL) {
				method_setImplementation(m, (IMP)tu_cap_yes);
				ok++;
			}
		}
		Method md = class_getInstanceMethod(tcs, sel_registerName("telephonyCallSupport"));
		if (md != NULL) {
			method_setImplementation(md, (IMP)tu_cap_direct);
			ok++;
		}
		say("TUCallCapabilitiesState hooked %u instance getters", ok);
	}
	Class cc = objc_getClass("TUCallCenter");
	if (cc != Nil) {
		Method m1 = class_getInstanceMethod(cc, sel_registerName("dialWithRequest:"));
		if (m1 != NULL && tu_dial1_was == NULL) {
			tu_dial1_was = method_setImplementation(m1, (IMP)tu_dial1_fn);
			say("hooked -[TUCallCenter dialWithRequest:] (%s)", method_getTypeEncoding(m1) ?: "?");
		}
		Method m2 = class_getInstanceMethod(cc, sel_registerName("dialWithRequest:completion:"));
		if (m2 != NULL && tu_dial2_was == NULL) {
			tu_dial2_was = method_setImplementation(m2, (IMP)tu_dial2_fn);
			say("hooked -[TUCallCenter dialWithRequest:completion:] (%s)", method_getTypeEncoding(m2) ?: "?");
		}
		Method m3 = class_getInstanceMethod(cc, sel_registerName("launchAppForDialRequest:completion:"));
		if (m3 != NULL && tu_launch_was == NULL) {
			tu_launch_was = method_setImplementation(m3, (IMP)tu_launch_fn);
			say("hooked -[TUCallCenter launchAppForDialRequest:completion:]");
		}
	}
	Class ua = objc_getClass("UIApplication");
	if (ua != Nil && ui_openurl_was == NULL) {
		Method mu = class_getInstanceMethod(ua, sel_registerName("openURL:options:completionHandler:"));
		if (mu != NULL) {
			ui_openurl_was = method_setImplementation(mu, (IMP)ui_openurl_fn);
			say("hooked -[UIApplication openURL:options:completionHandler:]");
		}
	}
	Class csd = objc_getClass("CSDCallStateController");
	if (csd != Nil) {
		Method m1 = class_getInstanceMethod(csd, sel_registerName("dialWithRequest:"));
		if (m1 != NULL && csd_dial1_was == NULL) {
			csd_dial1_was = method_setImplementation(m1, (IMP)csd_dial1_fn);
			say("hooked -[CSDCallStateController dialWithRequest:]");
		}
		Method m2 = class_getInstanceMethod(csd, sel_registerName("dialWithRequest:completion:"));
		if (m2 != NULL && csd_dial2_was == NULL) {
			csd_dial2_was = method_setImplementation(m2, (IMP)csd_dial2_fn);
			say("hooked -[CSDCallStateController dialWithRequest:completion:]");
		}
	}
}

static void
calls_dump_phone_state(void)
{
	@try {
		Class pm_cls = objc_getClass("TUCallProviderManager");
		if (pm_cls != Nil) {
			id pm = [[pm_cls alloc] init];
			id tp = [pm respondsToSelector:sel_registerName("telephonyProvider")] ?
			    ((id (*)(id, SEL))objc_msgSend)(pm, sel_registerName("telephonyProvider")) : nil;
			say("MobilePhone probe: telephonyProvider=%s", tp ? [tp description].UTF8String : "nil");
		}
		Class cc = objc_getClass("TUCallCenter");
		if (cc != Nil) {
			unsigned n = 0, shown = 0;
			Method *ms = class_copyMethodList(cc, &n);
			for (unsigned i = 0; ms != NULL && i < n && shown < 20; i++) {
				const char *sn = sel_getName(method_getName(ms[i]));
				if (strstr(sn, "dial") != NULL || strstr(sn, "Dial") != NULL || strstr(sn, "Call") != NULL) {
					say("MobilePhone TUCallCenter sel: %s", sn);
					shown++;
				}
			}
			free(ms);
		}
	} @catch (NSException *e) {
		say("MobilePhone probe exception: %s", e.reason.UTF8String ?: "?");
	}
}

static NSUInteger
vm_rec_perm_granted(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return 1735552628u; /* 'gran' = AVAudioSessionRecordPermissionGranted */
}

static void
vm_req_rec_perm(id self, SEL _cmd, void (^resp)(BOOL))
{
	(void)self;
	(void)_cmd;
	say("VoiceMemos requestRecordPermission -> YES");
	if (resp != nil) {
		resp(YES);
	}
}

static long
vm_avcap_auth(id self, SEL _cmd, id mediaType)
{
	(void)self;
	(void)_cmd;
	(void)mediaType;
	return 3; /* AVAuthorizationStatusAuthorized */
}

static IMP vm_setcat_was, vm_setcat2_was, vm_setcat3_was, vm_setcat_pol_was, vm_setmode_was;
static IMP vm_setact_was, vm_setact2_was, vm_rec_was, vm_rec_init_was, vm_eng_was;
static IMP vm_cap_start_was, vm_aw_start_was, vm_aw_cancel_was, vm_aw_finish_was;
static IMP vm_pref_ch_was, vm_pref_sr_was, vm_pref_ds_was, vm_pref_in_was, vm_ov_port_was;

#define HK_AV_OPT_ALLOW_BT          ((NSUInteger)0x4)
#define HK_AV_OPT_ALLOW_BT_A2DP     ((NSUInteger)0x20)
#define HK_AV_OPT_ALLOW_BT_HQ_REC   ((NSUInteger)0x80000)

static bool
vm_is_record_category(id cat)
{
	if (cat == nil) {
		return false;
	}
	const char *s = [cat description].UTF8String;
	return s != NULL && (strstr(s, "PlayAndRecord") != NULL || strstr(s, "CategoryRecord") != NULL);
}

static NSUInteger
vm_sanitize_options(id cat, NSUInteger opts)
{
	if (!vm_is_record_category(cat)) {
		return opts;
	}
	const char *s = [cat description].UTF8String;
	bool play_and_record = (s != NULL && strstr(s, "PlayAndRecord") != NULL);
	NSUInteger out = opts & ~(HK_AV_OPT_ALLOW_BT | HK_AV_OPT_ALLOW_BT_HQ_REC);
	if (play_and_record) {
		out |= HK_AV_OPT_ALLOW_BT_A2DP;
	}
	if (out != opts) {
		say("VoiceMemos: rewriting options %#lx -> %#lx (built-in mic fallback, keep A2DP)",
		    (unsigned long)opts, (unsigned long)out);
	}
	return out;
}

static bool
vm_is_bluetooth_port(id port)
{
	if (port == nil) {
		return false;
	}
	@try {
		if ([port respondsToSelector:sel_registerName("portType")]) {
			id pt = ((id (*)(id, SEL))objc_msgSend)(port, sel_registerName("portType"));
			const char *s = pt ? [pt description].UTF8String : NULL;
			if (s != NULL && strstr(s, "Bluetooth") != NULL) {
				return true;
			}
		}
		const char *desc = [port description].UTF8String;
		return desc != NULL && strstr(desc, "Bluetooth") != NULL;
	} @catch (NSException *e) {
		(void)e;
		return false;
	}
}

static id
vm_find_builtin_mic(id session)
{
	if (session == nil) {
		return nil;
	}
	@try {
		if (![session respondsToSelector:sel_registerName("availableInputs")]) {
			return nil;
		}
		NSArray *inputs = ((id (*)(id, SEL))objc_msgSend)(session, sel_registerName("availableInputs"));
		if (![inputs isKindOfClass:[NSArray class]]) {
			return nil;
		}
		for (id port in inputs) {
			if (![port respondsToSelector:sel_registerName("portType")]) {
				continue;
			}
			id pt = ((id (*)(id, SEL))objc_msgSend)(port, sel_registerName("portType"));
			const char *s = pt ? [pt description].UTF8String : NULL;
			if (s != NULL && strcmp(s, "MicrophoneBuiltIn") == 0) {
				return port;
			}
		}
	} @catch (NSException *e) {
		say("VoiceMemos: availableInputs scan exception: %s", e.reason.UTF8String ?: "?");
	}
	return nil;
}

static void
vm_pin_builtin_mic(id session, const char *why)
{
	id builtin = vm_find_builtin_mic(session);
	if (builtin == nil || vm_pref_in_was == NULL) {
		return;
	}
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))vm_pref_in_was)(
	    session, sel_registerName("setPreferredInput:error:"), builtin, &local);
	say("VoiceMemos: pinned built-in mic (%s) -> %d err=%s",
	    why ? why : "?", ok ? 1 : 0, local ? local.description.UTF8String : "nil");
}

static id
vm_sanitize_mode(id mode)
{
	if (mode != nil) {
		const char *s = [mode description].UTF8String;
		if (s != NULL && strstr(s, "Spatial") != NULL) {
			say("VoiceMemos: rewriting mode %s -> AVAudioSessionModeDefault", s);
			return @"AVAudioSessionModeDefault";
		}
	}
	return mode;
}

static BOOL
vm_pref_ch_fn(id self, SEL _cmd, NSInteger ch, NSError **err)
{
	NSError *local = nil;
	NSInteger use_ch = ch;
	if (use_ch > 2) {
		say("VoiceMemos: clamping preferredInputNumberOfChannels %ld -> 1", (long)ch);
		use_ch = 1;
	}
	BOOL ok = ((BOOL (*)(id, SEL, NSInteger, NSError **))vm_pref_ch_was)(self, _cmd, use_ch, &local);
	say("VoiceMemos setPreferredInputNumberOfChannels=%ld (req=%ld) -> %d err=%s",
	    (long)use_ch, (long)ch, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_setmode_fn(id self, SEL _cmd, id mode, NSError **err)
{
	NSError *local = nil;
	id use_mode = vm_sanitize_mode(mode);
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))vm_setmode_was)(self, _cmd, use_mode, &local);
	say("VoiceMemos AVAudioSession setMode=%s (req=%s) -> %d err=%s",
	    use_mode ? [use_mode description].UTF8String : "nil",
	    mode ? [mode description].UTF8String : "nil",
	    ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_setcat_pol_fn(id self, SEL _cmd, id cat, id mode, NSUInteger policy, NSUInteger opts, NSError **err)
{
	NSError *local = nil;
	id use_mode = vm_sanitize_mode(mode);
	NSUInteger use_opts = vm_sanitize_options(cat, opts);
	BOOL ok = ((BOOL (*)(id, SEL, id, id, NSUInteger, NSUInteger, NSError **))vm_setcat_pol_was)(
	    self, _cmd, cat, use_mode, policy, use_opts, &local);
	say("VoiceMemos AVAudioSession setCategory=%s mode=%s (req=%s) policy=%lu opts=%#lx (req=%#lx) -> %d err=%s",
	    cat ? [cat description].UTF8String : "nil",
	    use_mode ? [use_mode description].UTF8String : "nil",
	    mode ? [mode description].UTF8String : "nil",
	    (unsigned long)policy, (unsigned long)use_opts, (unsigned long)opts,
	    ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (ok && vm_is_record_category(cat)) {
		vm_pin_builtin_mic(self, "setCategoryPol");
	}
	if (err) *err = local;
	return ok;
}

static BOOL
vm_pref_sr_fn(id self, SEL _cmd, double sr, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, double, NSError **))vm_pref_sr_was)(self, _cmd, sr, &local);
	say("VoiceMemos setPreferredSampleRate=%.0f -> %d err=%s",
	    sr, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_pref_ds_fn(id self, SEL _cmd, id ds, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))vm_pref_ds_was)(self, _cmd, ds, &local);
	say("VoiceMemos setPreferredDataSource=%s -> %d err=%s",
	    ds ? [ds description].UTF8String : "nil", ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_pref_in_fn(id self, SEL _cmd, id inp, NSError **err)
{
	NSError *local = nil;
	id use_in = inp;
	if (vm_is_bluetooth_port(inp)) {
		id builtin = vm_find_builtin_mic(self);
		if (builtin != nil) {
			say("VoiceMemos: overriding Bluetooth preferredInput -> MicrophoneBuiltIn");
			use_in = builtin;
		}
	}
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))vm_pref_in_was)(self, _cmd, use_in, &local);
	say("VoiceMemos setPreferredInput=%s (req=%s) -> %d err=%s",
	    use_in ? [use_in description].UTF8String : "nil",
	    inp ? [inp description].UTF8String : "nil",
	    ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_ov_port_fn(id self, SEL _cmd, NSUInteger port, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, NSUInteger, NSError **))vm_ov_port_was)(self, _cmd, port, &local);
	say("VoiceMemos overrideOutputAudioPort=%#lx -> %d err=%s",
	    (unsigned long)port, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static void __attribute__((unused))
vm_scan_rc_classes(void)
{
	unsigned int ncls = 0, shown = 0;
	Class *cls = objc_copyClassList(&ncls);
	if (cls == NULL) return;
	for (unsigned int i = 0; i < ncls && shown < 24; i++) {
		const char *cn = class_getName(cls[i]);
		if (cn == NULL || strncmp(cn, "_TtG", 4) == 0 || strstr(cn, "KeyPath") != NULL ||
		    strstr(cn, "Combine") != NULL) {
			continue;
		}
		if (strstr(cn, "RCRecord") == NULL && strstr(cn, "RCCapture") == NULL &&
		    strstr(cn, "RCAudio") == NULL && strstr(cn, "RCAsset") == NULL &&
		    strstr(cn, "RCSavedRecording") == NULL && strstr(cn, "VMRecord") == NULL) {
			continue;
		}
		unsigned int nm = 0, mshown = 0;
		Method *ms = class_copyMethodList(cls[i], &nm);
		char buf[420];
		size_t off = (size_t)snprintf(buf, sizeof(buf), "VoiceMemos cls %s (%u):", cn, nm);
		for (unsigned int j = 0; ms != NULL && j < nm && mshown < 8; j++) {
			const char *sn = sel_getName(method_getName(ms[j]));
			if (sn == NULL) continue;
			if (strstr(sn, "start") != NULL || strstr(sn, "Start") != NULL ||
			    strstr(sn, "stop") != NULL || strstr(sn, "Stop") != NULL ||
			    strstr(sn, "fail") != NULL || strstr(sn, "Fail") != NULL ||
			    strstr(sn, "error") != NULL || strstr(sn, "Error") != NULL ||
			    strstr(sn, "record") != NULL || strstr(sn, "Record") != NULL ||
			    strstr(sn, "input") != NULL || strstr(sn, "Input") != NULL ||
			    strstr(sn, "begin") != NULL || strstr(sn, "Begin") != NULL) {
				off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s", sn);
				mshown++;
				if (off + 40 >= sizeof(buf)) break;
			}
		}
		free(ms);
		say("%s", buf);
		shown++;
	}
	free(cls);
}

static NSInteger
vm_avapp_rec_perm(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return 1735552628; /* 'grnt' = AVAudioApplicationRecordPermissionGranted */
}

static void
vm_avapp_req_perm(id self, SEL _cmd, void (^resp)(BOOL))
{
	(void)self;
	(void)_cmd;
	say("VoiceMemos AVAudioApplication requestRecordPermission -> YES");
	if (resp != nil) {
		resp(YES);
	}
}

static IMP vm_avfile_w1_was, vm_avfile_w2_was;

static id
vm_avfile_w1_fn(id self, SEL _cmd, id url, id settings, NSError **err)
{
	NSError *local = nil;
	id r = ((id (*)(id, SEL, id, id, NSError **))vm_avfile_w1_was)(self, _cmd, url, settings, &local);
	say("VoiceMemos AVAudioFile initForWriting url=%s -> %p err=%s",
	    url ? [url description].UTF8String : "nil", r, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return r;
}

static id
vm_avfile_w2_fn(id self, SEL _cmd, id url, id settings, NSUInteger fmt, BOOL interleaved, NSError **err)
{
	NSError *local = nil;
	id r = ((id (*)(id, SEL, id, id, NSUInteger, BOOL, NSError **))vm_avfile_w2_was)(
	    self, _cmd, url, settings, fmt, interleaved, &local);
	say("VoiceMemos AVAudioFile initForWriting2 url=%s fmt=%lu ilv=%d -> %p err=%s",
	    url ? [url description].UTF8String : "nil", (unsigned long)fmt, interleaved ? 1 : 0,
	    r, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return r;
}

static void
vm_cap_start_fn(id self, SEL _cmd)
{
	say("VoiceMemos AVCaptureSession startRunning");
	((void (*)(id, SEL))vm_cap_start_was)(self, _cmd);
}

static volatile int vm_engine_entered;
static volatile int vm_writer_done;

static BOOL
vm_aw_start_fn(id self, SEL _cmd)
{
	__atomic_store_n(&vm_engine_entered, 0, __ATOMIC_RELEASE);
	__atomic_store_n(&vm_writer_done, 0, __ATOMIC_RELEASE);
	BOOL ok = ((BOOL (*)(id, SEL))vm_aw_start_was)(self, _cmd);
	id err = [self respondsToSelector:sel_registerName("error")] ?
	    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("error")) : nil;
	say("VoiceMemos AVAssetWriter startWriting -> %d err=%s", ok ? 1 : 0, err ? [err description].UTF8String : "nil");
	if (ok) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC),
		    dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			if (!__atomic_load_n(&vm_engine_entered, __ATOMIC_ACQUIRE) &&
			    !__atomic_load_n(&vm_writer_done, __ATOMIC_ACQUIRE)) {
				say("VoiceMemos: AVAudioEngine NOT entered 4s after startWriting; sampling threads");
				hk_sample_threads("VoiceMemos-4s");
			}
		});
	}
	return ok;
}

static void
vm_aw_cancel_fn(id self, SEL _cmd)
{
	__atomic_store_n(&vm_writer_done, 1, __ATOMIC_RELEASE);
	long st = [self respondsToSelector:sel_registerName("status")] ?
	    ((long (*)(id, SEL))objc_msgSend)(self, sel_registerName("status")) : -1;
	id err = [self respondsToSelector:sel_registerName("error")] ?
	    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("error")) : nil;
	say("VoiceMemos AVAssetWriter cancelWriting (status=%ld err=%s)", st, err ? [err description].UTF8String : "nil");
	((void (*)(id, SEL))vm_aw_cancel_was)(self, _cmd);
}

static void
vm_aw_finish_fn(id self, SEL _cmd, void (^handler)(void))
{
	__atomic_store_n(&vm_writer_done, 1, __ATOMIC_RELEASE);
	long st = [self respondsToSelector:sel_registerName("status")] ?
	    ((long (*)(id, SEL))objc_msgSend)(self, sel_registerName("status")) : -1;
	id err = [self respondsToSelector:sel_registerName("error")] ?
	    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("error")) : nil;
	say("VoiceMemos AVAssetWriter finishWritingWithCompletionHandler: (status=%ld err=%s)",
	    st, err ? [err description].UTF8String : "nil");
	((void (*)(id, SEL, void (^)(void)))vm_aw_finish_was)(self, _cmd, handler);
}

static BOOL
vm_setcat2_fn(id self, SEL _cmd, id cat, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))vm_setcat2_was)(self, _cmd, cat, &local);
	say("VoiceMemos AVAudioSession setCategory2=%s -> %d err=%s",
	    cat ? [cat description].UTF8String : "nil", ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (ok && vm_is_record_category(cat)) {
		vm_pin_builtin_mic(self, "setCategory2");
	}
	if (err) *err = local;
	return ok;
}

static BOOL
vm_setcat3_fn(id self, SEL _cmd, id cat, NSUInteger opts, NSError **err)
{
	NSError *local = nil;
	NSUInteger use_opts = vm_sanitize_options(cat, opts);
	BOOL ok = ((BOOL (*)(id, SEL, id, NSUInteger, NSError **))vm_setcat3_was)(self, _cmd, cat, use_opts, &local);
	say("VoiceMemos AVAudioSession setCategory3=%s opts=%#lx (req=%#lx) -> %d err=%s",
	    cat ? [cat description].UTF8String : "nil",
	    (unsigned long)use_opts, (unsigned long)opts,
	    ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (ok && vm_is_record_category(cat)) {
		vm_pin_builtin_mic(self, "setCategory3");
	}
	if (err) *err = local;
	return ok;
}

static BOOL
vm_setact2_fn(id self, SEL _cmd, BOOL active, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, BOOL, NSError **))vm_setact2_was)(self, _cmd, active, &local);
	say("VoiceMemos AVAudioSession setActive2=%d -> %d err=%s",
	    active ? 1 : 0, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static id
vm_rec_init_fn(id self, SEL _cmd, id url, id settings, NSError **err)
{
	NSError *local = nil;
	id r = ((id (*)(id, SEL, id, id, NSError **))vm_rec_init_was)(self, _cmd, url, settings, &local);
	say("VoiceMemos AVAudioRecorder initWithURL=%s -> %p err=%s",
	    url ? [url description].UTF8String : "nil", r, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return r;
}

static BOOL
vm_setcat_fn(id self, SEL _cmd, id cat, id mode, NSUInteger opts, NSError **err)
{
	NSError *local = nil;
	id use_mode = vm_sanitize_mode(mode);
	NSUInteger use_opts = vm_sanitize_options(cat, opts);
	BOOL ok = ((BOOL (*)(id, SEL, id, id, NSUInteger, NSError **))vm_setcat_was)(
	    self, _cmd, cat, use_mode, use_opts, &local);
	say("VoiceMemos AVAudioSession setCategory=%s mode=%s (req=%s) opts=%#lx (req=%#lx) -> %d err=%s",
	    cat ? [cat description].UTF8String : "nil",
	    use_mode ? [use_mode description].UTF8String : "nil",
	    mode ? [mode description].UTF8String : "nil",
	    (unsigned long)use_opts, (unsigned long)opts, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (ok && vm_is_record_category(cat)) {
		vm_pin_builtin_mic(self, "setCategory");
	}
	if (err) *err = local;
	return ok;
}

static BOOL
vm_setact_fn(id self, SEL _cmd, BOOL active, NSUInteger opts, NSError **err)
{
	NSError *local = nil;
	BOOL ok = ((BOOL (*)(id, SEL, BOOL, NSUInteger, NSError **))vm_setact_was)(self, _cmd, active, opts, &local);
	say("VoiceMemos AVAudioSession setActive=%d opts=%#lx -> %d err=%s",
	    active ? 1 : 0, (unsigned long)opts, ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static BOOL
vm_rec_fn(id self, SEL _cmd)
{
	BOOL ok = ((BOOL (*)(id, SEL))vm_rec_was)(self, _cmd);
	say("VoiceMemos AVAudioRecorder record -> %d", ok ? 1 : 0);
	return ok;
}

static BOOL
vm_eng_fn(id self, SEL _cmd, NSError **err)
{
	NSError *local = nil;
	__atomic_store_n(&vm_engine_entered, 1, __ATOMIC_RELEASE);
	say("VoiceMemos AVAudioEngine startAndReturnError ENTER");
	BOOL ok = ((BOOL (*)(id, SEL, NSError **))vm_eng_was)(self, _cmd, &local);
	say("VoiceMemos AVAudioEngine startAndReturnError -> %d err=%s",
	    ok ? 1 : 0, local ? local.description.UTF8String : "nil");
	if (err) *err = local;
	return ok;
}

static void
voicememos_install_hooks(void)
{
	unsigned hooked = 0;
	Class s = objc_getClass("AVAudioSession");
	if (s != Nil) {
		Method m;
		if ((m = class_getInstanceMethod(s, sel_registerName("recordPermission"))) != NULL) {
			method_setImplementation(m, (IMP)vm_rec_perm_granted);
			hooked++;
		}
		if ((m = class_getInstanceMethod(s, sel_registerName("requestRecordPermission:"))) != NULL) {
			method_setImplementation(m, (IMP)vm_req_rec_perm);
			hooked++;
		}
		if (vm_setcat_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setCategory:mode:options:error:"))) != NULL) {
			vm_setcat_was = method_setImplementation(m, (IMP)vm_setcat_fn);
			hooked++;
		}
		if (vm_setcat_pol_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setCategory:mode:routeSharingPolicy:options:error:"))) != NULL) {
			vm_setcat_pol_was = method_setImplementation(m, (IMP)vm_setcat_pol_fn);
			hooked++;
		}
		if (vm_setmode_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setMode:error:"))) != NULL) {
			vm_setmode_was = method_setImplementation(m, (IMP)vm_setmode_fn);
			hooked++;
		}
		if (vm_setcat2_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setCategory:error:"))) != NULL) {
			vm_setcat2_was = method_setImplementation(m, (IMP)vm_setcat2_fn);
			hooked++;
		}
		if (vm_setcat3_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setCategory:withOptions:error:"))) != NULL) {
			vm_setcat3_was = method_setImplementation(m, (IMP)vm_setcat3_fn);
			hooked++;
		}
		if (vm_setact_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setActive:withOptions:error:"))) != NULL) {
			vm_setact_was = method_setImplementation(m, (IMP)vm_setact_fn);
			hooked++;
		}
		if (vm_setact2_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setActive:error:"))) != NULL) {
			vm_setact2_was = method_setImplementation(m, (IMP)vm_setact2_fn);
			hooked++;
		}
		if (vm_pref_ch_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setPreferredInputNumberOfChannels:error:"))) != NULL) {
			vm_pref_ch_was = method_setImplementation(m, (IMP)vm_pref_ch_fn);
			hooked++;
		}
		if (vm_pref_sr_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setPreferredSampleRate:error:"))) != NULL) {
			vm_pref_sr_was = method_setImplementation(m, (IMP)vm_pref_sr_fn);
			hooked++;
		}
		if (vm_pref_ds_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setPreferredDataSource:error:"))) != NULL) {
			vm_pref_ds_was = method_setImplementation(m, (IMP)vm_pref_ds_fn);
			hooked++;
		}
		if (vm_pref_in_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("setPreferredInput:error:"))) != NULL) {
			vm_pref_in_was = method_setImplementation(m, (IMP)vm_pref_in_fn);
			hooked++;
		}
		if (vm_ov_port_was == NULL &&
		    (m = class_getInstanceMethod(s, sel_registerName("overrideOutputAudioPort:error:"))) != NULL) {
			vm_ov_port_was = method_setImplementation(m, (IMP)vm_ov_port_fn);
			hooked++;
		}
	}
	Class avapp = objc_getClass("AVAudioApplication");
	if (avapp != Nil) {
		Method m = class_getInstanceMethod(avapp, sel_registerName("recordPermission"));
		if (m != NULL) {
			method_setImplementation(m, (IMP)vm_avapp_rec_perm);
			hooked++;
		}
		m = class_getClassMethod(avapp, sel_registerName("requestRecordPermissionWithCompletionHandler:"));
		if (m != NULL) {
			method_setImplementation(m, (IMP)vm_avapp_req_perm);
			hooked++;
		}
	}
	Class af = objc_getClass("AVAudioFile");
	if (af != Nil) {
		Method m;
		if (vm_avfile_w1_was == NULL &&
		    (m = class_getInstanceMethod(af, sel_registerName("initForWriting:settings:error:"))) != NULL) {
			vm_avfile_w1_was = method_setImplementation(m, (IMP)vm_avfile_w1_fn);
			hooked++;
		}
		if (vm_avfile_w2_was == NULL &&
		    (m = class_getInstanceMethod(af, sel_registerName("initForWriting:settings:commonFormat:interleaved:error:"))) != NULL) {
			vm_avfile_w2_was = method_setImplementation(m, (IMP)vm_avfile_w2_fn);
			hooked++;
		}
	}
	Class ac = objc_getClass("AVCaptureDevice");
	if (ac != Nil) {
		Method m = class_getClassMethod(ac, sel_registerName("authorizationStatusForMediaType:"));
		if (m != NULL) {
			method_setImplementation(m, (IMP)vm_avcap_auth);
			hooked++;
		}
	}
	Class ar = objc_getClass("AVAudioRecorder");
	if (ar != Nil) {
		Method m;
		if (vm_rec_init_was == NULL &&
		    (m = class_getInstanceMethod(ar, sel_registerName("initWithURL:settings:error:"))) != NULL) {
			vm_rec_init_was = method_setImplementation(m, (IMP)vm_rec_init_fn);
			hooked++;
		}
		if (vm_rec_was == NULL && (m = class_getInstanceMethod(ar, sel_registerName("record"))) != NULL) {
			vm_rec_was = method_setImplementation(m, (IMP)vm_rec_fn);
			hooked++;
		}
	}
	Class ae = objc_getClass("AVAudioEngine");
	if (ae != Nil && vm_eng_was == NULL) {
		Method m = class_getInstanceMethod(ae, sel_registerName("startAndReturnError:"));
		if (m != NULL) {
			vm_eng_was = method_setImplementation(m, (IMP)vm_eng_fn);
			hooked++;
		}
	}
	Class cs = objc_getClass("AVCaptureSession");
	if (cs != Nil && vm_cap_start_was == NULL) {
		Method m = class_getInstanceMethod(cs, sel_registerName("startRunning"));
		if (m != NULL) {
			vm_cap_start_was = method_setImplementation(m, (IMP)vm_cap_start_fn);
			hooked++;
		}
	}
	Class aw = objc_getClass("AVAssetWriter");
	if (aw != Nil) {
		Method m;
		if (vm_aw_start_was == NULL &&
		    (m = class_getInstanceMethod(aw, sel_registerName("startWriting"))) != NULL) {
			vm_aw_start_was = method_setImplementation(m, (IMP)vm_aw_start_fn);
			hooked++;
		}
		if (vm_aw_cancel_was == NULL &&
		    (m = class_getInstanceMethod(aw, sel_registerName("cancelWriting"))) != NULL) {
			vm_aw_cancel_was = method_setImplementation(m, (IMP)vm_aw_cancel_fn);
			hooked++;
		}
		if (vm_aw_finish_was == NULL &&
		    (m = class_getInstanceMethod(aw, sel_registerName("finishWritingWithCompletionHandler:"))) != NULL) {
			vm_aw_finish_was = method_setImplementation(m, (IMP)vm_aw_finish_fn);
			hooked++;
		}
	}
	say("VoiceMemos audio/permission hooks installed (%u)", hooked);
}

/* ---- audiomxd / VoiceMemos MobileGestalt Exclaves mic disable (no hardcoded OS offsets) ---- */

typedef CFTypeRef (*calls_mg_copy_fn)(CFStringRef, void *);
typedef CFTypeRef (*calls_mg_copy_err_fn)(CFStringRef, void *, int *);
typedef Boolean (*calls_mg_bool_fn)(CFStringRef);
typedef int32_t (*calls_mg_s32_fn)(CFStringRef, int32_t);
typedef Boolean (*calls_mg_valid_fn)(CFStringRef);

static calls_mg_copy_err_fn calls_mg_orig_copy_err;
static calls_mg_copy_fn calls_mg_got_copy;
static calls_mg_copy_err_fn calls_mg_got_copy_err;
static calls_mg_bool_fn calls_mg_got_bool;
static calls_mg_s32_fn calls_mg_got_s32;
static calls_mg_valid_fn calls_mg_got_valid;
static unsigned calls_mg_logged;
static const char *calls_mg_tag = "audiomxd";

static bool
calls_mg_key_eq(CFStringRef key, CFStringRef want)
{
	return key != NULL && CFGetTypeID(key) == CFStringGetTypeID() && CFEqual(key, want);
}

static bool
calls_mg_is_false_key(CFStringRef key, unsigned *bit_out)
{
	if (calls_mg_key_eq(key, CFSTR("AudioExclaveMicInputCapability"))) { *bit_out = 1u << 0; return true; }
	if (calls_mg_key_eq(key, CFSTR("ExclaveCapability"))) { *bit_out = 1u << 1; return true; }
	if (calls_mg_key_eq(key, CFSTR("DeviceSupportsAOP"))) { *bit_out = 1u << 2; return true; }
	if (calls_mg_key_eq(key, CFSTR("IsVirtualDevice"))) { *bit_out = 1u << 3; return true; }
	return false;
}

static void
calls_mg_log_once(unsigned bit, const char *what)
{
	if ((__atomic_fetch_or(&calls_mg_logged, bit, __ATOMIC_RELAXED) & bit) == 0) {
		say("%s: MG %s", calls_mg_tag, what);
	}
}

static CFTypeRef
calls_mg_patch_cf(CFStringRef key, CFTypeRef res, int *err)
{
	unsigned bit = 0;

	if (calls_mg_is_false_key(key, &bit)) {
		calls_mg_log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		if (res != NULL) CFRelease(res);
		if (err != NULL) *err = 0;
		return CFRetain(kCFBooleanFalse);
	}
	if (calls_mg_key_eq(key, CFSTR("MicrophoneCount"))) {
		int32_t cur = 0;
		if (res == NULL || CFGetTypeID(res) != CFNumberGetTypeID() ||
		    !CFNumberGetValue((CFNumberRef)res, kCFNumberSInt32Type, &cur) || cur <= 0) {
			const int32_t v = 4;
			calls_mg_log_once(1u << 4, "MicrophoneCount -> 4");
			if (res != NULL) CFRelease(res);
			if (err != NULL) *err = 0;
			return CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &v);
		}
	}
	return res;
}

static Boolean
calls_mg_bool_tramp(CFStringRef key)
{
	unsigned bit = 0;

	if (calls_mg_is_false_key(key, &bit)) {
		calls_mg_log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		return 0;
	}
	CFTypeRef res = calls_mg_orig_copy_err ? calls_mg_orig_copy_err(key, NULL, NULL) : NULL;
	Boolean yes = (res != NULL && res == kCFBooleanTrue);
	if (res != NULL) CFRelease(res);
	return yes;
}

static CFTypeRef
calls_mg_got_copy_fn(CFStringRef key, void *arg1)
{
	CFTypeRef res = calls_mg_got_copy ? calls_mg_got_copy(key, arg1) : NULL;
	return calls_mg_patch_cf(key, res, NULL);
}

static CFTypeRef
calls_mg_got_copy_err_fn(CFStringRef key, void *arg1, int *err)
{
	CFTypeRef res = calls_mg_got_copy_err ? calls_mg_got_copy_err(key, arg1, err) : NULL;
	return calls_mg_patch_cf(key, res, err);
}

static Boolean
calls_mg_got_bool_fn(CFStringRef key)
{
	unsigned bit = 0;

	if (calls_mg_is_false_key(key, &bit)) {
		calls_mg_log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		return 0;
	}
	return calls_mg_got_bool ? calls_mg_got_bool(key) : 0;
}

static int32_t
calls_mg_got_s32_fn(CFStringRef key, int32_t def)
{
	int32_t res = calls_mg_got_s32 ? calls_mg_got_s32(key, def) : def;
	if (calls_mg_key_eq(key, CFSTR("MicrophoneCount")) && res <= 0) {
		calls_mg_log_once(1u << 4, "MicrophoneCount -> 4");
		return 4;
	}
	return res;
}

static Boolean
calls_mg_got_valid_fn(CFStringRef key)
{
	unsigned bit = 0;

	if (calls_mg_is_false_key(key, &bit) || calls_mg_key_eq(key, CFSTR("MicrophoneCount"))) {
		return 1;
	}
	return calls_mg_got_valid ? calls_mg_got_valid(key) : 0;
}

static bool
calls_mg_branch(const char *name, const void *to)
{
	void *at = dlsym(RTLD_DEFAULT, name);
	uint64_t where, target;
	uint32_t words[4];
	vm_address_t page;
	vm_size_t len;

	if (at == NULL) return false;
#if __has_feature(ptrauth_calls)
	where = (uint64_t)(uintptr_t)ptrauth_strip(at, ptrauth_key_function_pointer);
	target = (uint64_t)(uintptr_t)ptrauth_strip(to, ptrauth_key_function_pointer);
#else
	where = (uint64_t)(uintptr_t)at;
	target = (uint64_t)(uintptr_t)to;
#endif
	if (((const volatile uint32_t *)(uintptr_t)where)[0] == 0x58000050u &&
	    ((const volatile uint32_t *)(uintptr_t)where)[1] == 0xd61f0200u) {
		return true;
	}
	{
		Dl_info i0, i1;
		if (dladdr((void *)(uintptr_t)where, &i0) && dladdr((void *)(uintptr_t)(where + 12u), &i1) &&
		    i0.dli_saddr != i1.dli_saddr) {
			say("%s: MG skip %s (<16 bytes, overlaps %s)", calls_mg_tag, name,
			    i1.dli_sname ? i1.dli_sname : "?");
			return false;
		}
	}
	words[0] = 0x58000050u;
	words[1] = 0xd61f0200u;
	words[2] = (uint32_t)target;
	words[3] = (uint32_t)(target >> 32);
	page = (vm_address_t)(where & ~(uint64_t)(vm_page_size - 1));
	len = (vm_size_t)(((where + sizeof(words) + vm_page_size - 1) & ~(uint64_t)(vm_page_size - 1)) - page);
	if (vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
		return false;
	}
	memcpy((void *)(uintptr_t)where, words, sizeof(words));
	vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_EXECUTE);
	sys_icache_invalidate((void *)(uintptr_t)where, sizeof(words));
	return true;
}

static unsigned
calls_mg_rebind_image(const struct mach_header_64 *h, intptr_t slide)
{
	const struct load_command *lc = (const void *)(h + 1);
	const struct segment_command_64 *linkedit = NULL;
	const struct symtab_command *symtab = NULL;
	const struct dysymtab_command *dysymtab = NULL;
	unsigned rebound = 0;

	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT)) {
			linkedit = (const void *)lc;
		} else if (lc->cmd == LC_SYMTAB) {
			symtab = (const void *)lc;
		} else if (lc->cmd == LC_DYSYMTAB) {
			dysymtab = (const void *)lc;
		}
	}
	if (!linkedit || !symtab || !dysymtab) return 0;

	const uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
	const struct nlist_64 *syms = (const void *)(base + symtab->symoff);
	const char *strs = (const char *)(base + symtab->stroff);
	const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);
	static const char *const names[5] = {
		"_MGCopyAnswer", "_MGCopyAnswerWithError", "_MGGetBoolAnswer",
		"_MGGetSInt32Answer", "_MGIsQuestionValid",
	};
	void *const hooks[5] = {
		(void *)calls_mg_got_copy_fn, (void *)calls_mg_got_copy_err_fn, (void *)calls_mg_got_bool_fn,
		(void *)calls_mg_got_s32_fn, (void *)calls_mg_got_valid_fn,
	};
	void **const reals[5] = {
		(void **)&calls_mg_got_copy, (void **)&calls_mg_got_copy_err, (void **)&calls_mg_got_bool,
		(void **)&calls_mg_got_s32, (void **)&calls_mg_got_valid,
	};
	const size_t ps = (size_t)getpagesize();

	lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_SEGMENT_64) continue;
		const struct segment_command_64 *seg = (const void *)lc;
		const struct section_64 *sect = (const void *)(seg + 1);
		for (uint32_t s = 0; s < seg->nsects; ++s, ++sect) {
			const uint32_t type = sect->flags & SECTION_TYPE;
			if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
			const bool is_auth_got = strcmp(sect->sectname, "__auth_got") == 0;
			void **slots = (void **)((uintptr_t)slide + (uintptr_t)sect->addr);
			for (uint64_t k = 0; k < sect->size / sizeof(void *); ++k) {
				const uint32_t idx = indirect[sect->reserved1 + k];
				if (idx & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
				const char *sym = strs + syms[idx].n_un.n_strx;
				for (unsigned n = 0; n < 5; ++n) {
					if (strcmp(sym, names[n]) != 0) continue;
#if __has_feature(ptrauth_calls)
					void *signed_hook = is_auth_got
					    ? ptrauth_auth_and_resign(hooks[n], ptrauth_key_function_pointer, 0,
					        ptrauth_key_asia, &slots[k])
					    : hooks[n];
#else
					void *signed_hook = hooks[n];
#endif
					if (slots[k] == signed_hook) continue;
					const uintptr_t page = (uintptr_t)&slots[k] & ~(uintptr_t)(ps - 1);
					if (mprotect((void *)page, ps, PROT_READ | PROT_WRITE) != 0 &&
					    vm_protect(mach_task_self(), page, (vm_size_t)ps, false,
					        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
						continue;
					}
					if (*reals[n] == NULL) {
#if __has_feature(ptrauth_calls)
						*reals[n] = is_auth_got
						    ? ptrauth_auth_and_resign(slots[k], ptrauth_key_asia, &slots[k],
						        ptrauth_key_function_pointer, 0)
						    : slots[k];
#else
						*reals[n] = slots[k];
#endif
					}
					slots[k] = signed_hook;
					rebound++;
				}
			}
		}
	}
	return rebound;
}

static void
calls_mg_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;

	if (h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "VirtualAudio.plugin/") != NULL ||
	    strstr(info.dli_fname, "MediaExperience.framework/") != NULL ||
	    strstr(info.dli_fname, "AudioSession") != NULL) {
		unsigned n = calls_mg_rebind_image((const struct mach_header_64 *)h, slide);
		if (n > 0) {
			say("%s: MG GOT rebound %u slot(s) in %s", calls_mg_tag, n, info.dli_fname);
		}
	}
}

static void
install_exclaves_mg_hooks(const char *tag)
{
	calls_mg_tag = tag;
	calls_mg_orig_copy_err = (calls_mg_copy_err_fn)dlsym(RTLD_DEFAULT, "MGCopyAnswerWithError");
	if (calls_mg_orig_copy_err != NULL) {
		bool b = calls_mg_branch("MGGetBoolAnswer", (const void *)calls_mg_bool_tramp);
		say("%s: MG Exclaves mic disable active (bool=%d)", tag, b ? 1 : 0);
	}
	_dyld_register_func_for_add_image(calls_mg_image_added);
}

/* ---- VoiceMemos-only C-level AudioQueue/AudioUnit/ExtAudioFile GOT diagnostics ---- */

typedef int32_t (*vm_aq_new_fn)(const void *, void *, void *, void *, void *, uint32_t, void *);
typedef int32_t (*vm_aq_start_fn)(void *, const void *);
typedef int32_t (*vm_au_init_fn)(void *);
typedef int32_t (*vm_au_start_fn)(void *);
typedef int32_t (*vm_ext_create_fn)(const void *, uint32_t, const void *, const void *, uint32_t, void *);

static vm_aq_new_fn vm_orig_aq_new;
static vm_aq_start_fn vm_orig_aq_start;
static vm_au_init_fn vm_orig_au_init;
static vm_au_start_fn vm_orig_au_start;
static vm_ext_create_fn vm_orig_ext_create;
static unsigned vm_cnt_aq_new, vm_cnt_aq_start, vm_cnt_au_init, vm_cnt_au_start, vm_cnt_ext_create;

static int32_t
vm_got_aq_new(const void *fmt, void *cb, void *ud, void *rl, void *rlm, uint32_t flags, void *out)
{
	int32_t rc = vm_orig_aq_new ? vm_orig_aq_new(fmt, cb, ud, rl, rlm, flags, out) : -1;
	unsigned n = __atomic_fetch_add(&vm_cnt_aq_new, 1u, __ATOMIC_RELAXED);
	if (n < 16u) {
		say("VoiceMemos AudioQueueNewInput #%u flags=%#x -> %d", n + 1u, flags, rc);
	}
	return rc;
}

static int32_t
vm_got_aq_start(void *aq, const void *ts)
{
	int32_t rc = vm_orig_aq_start ? vm_orig_aq_start(aq, ts) : -1;
	unsigned n = __atomic_fetch_add(&vm_cnt_aq_start, 1u, __ATOMIC_RELAXED);
	if (n < 16u) {
		say("VoiceMemos AudioQueueStart #%u -> %d", n + 1u, rc);
	}
	return rc;
}

static int32_t
vm_got_au_init(void *au)
{
	int32_t rc = vm_orig_au_init ? vm_orig_au_init(au) : -1;
	unsigned n = __atomic_fetch_add(&vm_cnt_au_init, 1u, __ATOMIC_RELAXED);
	if (n < 16u) {
		say("VoiceMemos AudioUnitInitialize #%u -> %d", n + 1u, rc);
	}
	return rc;
}

static int32_t
vm_got_au_start(void *au)
{
	int32_t rc = vm_orig_au_start ? vm_orig_au_start(au) : -1;
	unsigned n = __atomic_fetch_add(&vm_cnt_au_start, 1u, __ATOMIC_RELAXED);
	if (n < 16u) {
		say("VoiceMemos AudioOutputUnitStart #%u -> %d", n + 1u, rc);
	}
	return rc;
}

static int32_t
vm_got_ext_create(const void *url, uint32_t ftype, const void *sdesc, const void *clayout, uint32_t flags, void *out)
{
	int32_t rc = vm_orig_ext_create ? vm_orig_ext_create(url, ftype, sdesc, clayout, flags, out) : -1;
	unsigned n = __atomic_fetch_add(&vm_cnt_ext_create, 1u, __ATOMIC_RELAXED);
	if (n < 16u) {
		say("VoiceMemos ExtAudioFileCreateWithURL #%u type=%#x flags=%#x -> %d", n + 1u, ftype, flags, rc);
	}
	return rc;
}

static unsigned
vm_cap_rebind_image(const struct mach_header_64 *h, intptr_t slide)
{
	const struct load_command *lc = (const void *)(h + 1);
	const struct segment_command_64 *linkedit = NULL;
	const struct symtab_command *symtab = NULL;
	const struct dysymtab_command *dysymtab = NULL;
	unsigned rebound = 0;

	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT)) {
			linkedit = (const void *)lc;
		} else if (lc->cmd == LC_SYMTAB) {
			symtab = (const void *)lc;
		} else if (lc->cmd == LC_DYSYMTAB) {
			dysymtab = (const void *)lc;
		}
	}
	if (!linkedit || !symtab || !dysymtab) return 0;

	const uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
	const struct nlist_64 *syms = (const void *)(base + symtab->symoff);
	const char *strs = (const char *)(base + symtab->stroff);
	const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);
	static const char *const names[5] = {
		"_AudioQueueNewInput", "_AudioQueueStart", "_AudioUnitInitialize",
		"_AudioOutputUnitStart", "_ExtAudioFileCreateWithURL",
	};
	void *const hooks[5] = {
		(void *)vm_got_aq_new, (void *)vm_got_aq_start, (void *)vm_got_au_init,
		(void *)vm_got_au_start, (void *)vm_got_ext_create,
	};
	void **const reals[5] = {
		(void **)&vm_orig_aq_new, (void **)&vm_orig_aq_start, (void **)&vm_orig_au_init,
		(void **)&vm_orig_au_start, (void **)&vm_orig_ext_create,
	};
	const size_t ps = (size_t)getpagesize();

	lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_SEGMENT_64) continue;
		const struct segment_command_64 *seg = (const void *)lc;
		const struct section_64 *sect = (const void *)(seg + 1);
		for (uint32_t s = 0; s < seg->nsects; ++s, ++sect) {
			const uint32_t type = sect->flags & SECTION_TYPE;
			if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
			const bool is_auth_got = strcmp(sect->sectname, "__auth_got") == 0;
			void **slots = (void **)((uintptr_t)slide + (uintptr_t)sect->addr);
			for (uint64_t k = 0; k < sect->size / sizeof(void *); ++k) {
				const uint32_t idx = indirect[sect->reserved1 + k];
				if (idx & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
				const char *sym = strs + syms[idx].n_un.n_strx;
				for (unsigned n = 0; n < 5; ++n) {
					if (strcmp(sym, names[n]) != 0) continue;
#if __has_feature(ptrauth_calls)
					void *signed_hook = is_auth_got
					    ? ptrauth_auth_and_resign(hooks[n], ptrauth_key_function_pointer, 0,
					        ptrauth_key_asia, &slots[k])
					    : hooks[n];
#else
					void *signed_hook = hooks[n];
#endif
					if (slots[k] == signed_hook) continue;
					const uintptr_t page = (uintptr_t)&slots[k] & ~(uintptr_t)(ps - 1);
					if (mprotect((void *)page, ps, PROT_READ | PROT_WRITE) != 0 &&
					    vm_protect(mach_task_self(), page, (vm_size_t)ps, false,
					        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
						continue;
					}
					if (*reals[n] == NULL) {
#if __has_feature(ptrauth_calls)
						*reals[n] = is_auth_got
						    ? ptrauth_auth_and_resign(slots[k], ptrauth_key_asia, &slots[k],
						        ptrauth_key_function_pointer, 0)
						    : slots[k];
#else
						*reals[n] = slots[k];
#endif
					}
					slots[k] = signed_hook;
					rebound++;
				}
			}
		}
	}
	return rebound;
}

static BOOL
vm_activity_no(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return NO;
}

static BOOL
vm_activity_no1(id self, SEL _cmd, id arg)
{
	(void)self;
	(void)_cmd;
	if ([arg isKindOfClass:[NSString class]]) {
		const char *bid = ((NSString *)arg).UTF8String;
		if (bid != NULL &&
		    (strstr(bid, "AirDrop") != NULL ||
		     strstr(bid, "Sharing") != NULL ||
		     strstr(bid, "sharingd") != NULL ||
		     strstr(bid, "ClockAngel") != NULL ||
		     strstr(bid, "mobiletimer") != NULL ||
		     strstr(bid, "MobileTimer") != NULL ||
		     strstr(bid, "Alarm") != NULL ||
		     strstr(bid, "alarm") != NULL)) {
			static int airdrop_act_logs;
			if (__atomic_fetch_add(&airdrop_act_logs, 1, __ATOMIC_RELAXED) < 16) {
				say("allowing ActivityKit for bundleId=%s", bid);
			}
			return YES;
		}
	}
	return NO;
}

static IMP vm_bs_conn1_was, vm_bs_conn2_was;
static int vm_bs_block_logs, vm_bs_pass_logs, vm_sb_act_allow_logs;

static bool
vm_springboard_allows_activity_endpoint(const char *s_svc, const char *s_tgt, const char *s_desc)
{
	const char *parts[3] = { s_svc, s_tgt, s_desc };
	bool is_push_only = false;
	bool is_activity_ui = false;
	for (int i = 0; i < 3; i++) {
		const char *p = parts[i];
		if (p == NULL) continue;
		if (strstr(p, "activity-push-token") != NULL ||
		    strstr(p, "activity-frequent-updates-observation") != NULL ||
		    strstr(p, "remote-subscription-preferences-observation") != NULL) {
			is_push_only = true;
		}
		if (strstr(p, "com.apple.activitykit.alert") != NULL ||
		    strstr(p, "com.apple.activitykit.output") != NULL ||
		    strstr(p, "com.apple.activitykit.input") != NULL ||
		    strstr(p, "com.apple.activitykit.activity-authorization") != NULL ||
		    strstr(p, "com.apple.activitykit.activity-presentation-observation") != NULL ||
		    strstr(p, "com.apple.activitykit.activity-prominence-observation") != NULL ||
		    strstr(p, "com.apple.activitykit.activity-qos-observation") != NULL) {
			is_activity_ui = true;
		}
	}
	return is_activity_ui && !is_push_only;
}

static bool
vm_endpoint_is_activity(id ep, char *desc_out, size_t cap)
{
	if (desc_out != NULL && cap > 0) {
		desc_out[0] = '\0';
	}
	if (ep == nil) {
		return false;
	}
	bool blocked = false;
	@try {
		NSString *svc = [ep respondsToSelector:sel_registerName("service")] ?
		    ((id (*)(id, SEL))objc_msgSend)(ep, sel_registerName("service")) : nil;
		NSString *tgt = [ep respondsToSelector:sel_registerName("targetDescription")] ?
		    ((id (*)(id, SEL))objc_msgSend)(ep, sel_registerName("targetDescription")) : nil;
		NSString *desc = [ep description];
		const char *s_svc = [svc isKindOfClass:[NSString class]] ? svc.UTF8String : "";
		const char *s_tgt = [tgt isKindOfClass:[NSString class]] ? tgt.UTF8String : "";
		const char *s_desc = [desc isKindOfClass:[NSString class]] ? desc.UTF8String : "";
		if (desc_out != NULL && cap > 0) {
			snprintf(desc_out, cap, "svc=%s tgt=%s desc=%.120s",
			    s_svc ?: "", s_tgt ?: "", s_desc ?: "");
		}
		const char *parts[3] = { s_svc, s_tgt, s_desc };
		/* Allow SpringBoard -> chronod for iOS 26 Control Center ControlKit extensions,
		 * and allow SpringBoard -> liveactivitiesd (com.apple.sessionservices) alert/output/input
		 * so iOS 26 AlarmKit/ClockAngel alarm popups and Live Activities present normally. */
		bool is_springboard = (strcmp(getprogname(), "SpringBoard") == 0);
		if (is_springboard && vm_springboard_allows_activity_endpoint(s_svc, s_tgt, s_desc)) {
			if (__atomic_fetch_add(&vm_sb_act_allow_logs, 1, __ATOMIC_RELAXED) < 12) {
				say("SpringBoard allowing ActivityKit endpoint=%s", desc_out ? desc_out : (s_svc ?: "?"));
			}
			return false;
		}
		for (int i = 0; i < 3; i++) {
			const char *p = parts[i];
			if (p == NULL) continue;
			if ((!is_springboard &&
			     (strstr(p, "com.apple.chrono") != NULL ||
			      strstr(p, "chronod") != NULL ||
			      strstr(p, "chronoservices") != NULL)) ||
			    strstr(p, "activitykit") != NULL ||
			    strstr(p, "ActivityKit") != NULL ||
			    strstr(p, "liveactivit") != NULL ||
			    strstr(p, "SessionKit") != NULL ||
			    strstr(p, "sessionservices") != NULL ||
			    strstr(p, "ACActivity") != NULL) {
				blocked = true;
				break;
			}
		}
	} @catch (NSException *e) {
		if (desc_out != NULL && cap > 0) {
			snprintf(desc_out, cap, "exc=%s", e.name.UTF8String ?: "?");
		}
	}
	return blocked;
}

static id
vm_bs_conn1_fn(id self, SEL _cmd, id ep)
{
	char desc[240];
	if (vm_endpoint_is_activity(ep, desc, sizeof(desc))) {
		if (__atomic_fetch_add(&vm_bs_block_logs, 1, __ATOMIC_RELAXED) < 16) {
			say("blocked BSServiceConnection endpoint=%s", desc);
		}
		return nil;
	}
	if (calls_xpc_log_pass && __atomic_fetch_add(&vm_bs_pass_logs, 1, __ATOMIC_RELAXED) < 12) {
		say("BSServiceConnection pass endpoint=%s", desc);
	}
	return ((id (*)(id, SEL, id))vm_bs_conn1_was)(self, _cmd, ep);
}

static id
vm_bs_conn2_fn(id self, SEL _cmd, id ep, id builder)
{
	char desc[240];
	if (vm_endpoint_is_activity(ep, desc, sizeof(desc))) {
		if (__atomic_fetch_add(&vm_bs_block_logs, 1, __ATOMIC_RELAXED) < 16) {
			say("blocked BSServiceConnection endpoint=%s", desc);
		}
		return nil;
	}
	if (calls_xpc_log_pass && __atomic_fetch_add(&vm_bs_pass_logs, 1, __ATOMIC_RELAXED) < 12) {
		say("BSServiceConnection pass endpoint=%s", desc);
	}
	return ((id (*)(id, SEL, id, id))vm_bs_conn2_was)(self, _cmd, ep, builder);
}

static void
vm_install_activity_hooks(void)
{
	static int ac_auth_mask;
	static bool ac_center_hooked;
	unsigned hooked = 0;
	bool is_springboard = (strcmp(getprogname(), "SpringBoard") == 0);

	/* SpringBoard must keep ActivityKit authorization enabled so AlarmKit/ClockAngel
	 * alarm popups and Live Activities present normally; only install selective BSServiceConnection
	 * push-endpoint filtering in SpringBoard. */
	if (!is_springboard) {
		Class auth_cls = objc_getClass("ACActivityAuthorization");
		if (auth_cls != Nil) {
			static const struct { const char *sel; IMP fn; int bit; } auth_hooks[] = {
				{ "areActivitiesEnabled", (IMP)vm_activity_no, 1 << 0 },
				{ "areActivitiesEnabledForBundleId:", (IMP)vm_activity_no1, 1 << 1 },
				{ "areFrequentPushesEnabled", (IMP)vm_activity_no, 1 << 2 },
				{ "areFrequentPushesEnabledForBundleId:", (IMP)vm_activity_no1, 1 << 3 },
			};
			for (size_t i = 0; i < sizeof(auth_hooks) / sizeof(auth_hooks[0]); i++) {
				if ((ac_auth_mask & auth_hooks[i].bit) != 0) continue;
				Method m = class_getInstanceMethod(auth_cls, sel_registerName(auth_hooks[i].sel));
				if (m != NULL) {
					method_setImplementation(m, auth_hooks[i].fn);
					ac_auth_mask |= auth_hooks[i].bit;
					hooked++;
				}
			}
		}
		Class center_cls = objc_getClass("ACActivityCenter");
		if (center_cls != Nil && !ac_center_hooked) {
			Method m = class_getInstanceMethod(center_cls, sel_registerName("areActivitiesEnabled"));
			if (m != NULL) {
				method_setImplementation(m, (IMP)vm_activity_no);
				ac_center_hooked = true;
				hooked++;
			}
		}
	}
	Class bs_cls = objc_getClass("BSServiceConnection");
	if (bs_cls != Nil) {
		Method m1 = class_getClassMethod(bs_cls, sel_registerName("connectionWithEndpoint:"));
		if (m1 != NULL && vm_bs_conn1_was == NULL) {
			vm_bs_conn1_was = method_setImplementation(m1, (IMP)vm_bs_conn1_fn);
			hooked++;
		}
		Method m2 = class_getClassMethod(bs_cls, sel_registerName("connectionWithEndpoint:clientContextBuilder:"));
		if (m2 != NULL && vm_bs_conn2_was == NULL) {
			vm_bs_conn2_was = method_setImplementation(m2, (IMP)vm_bs_conn2_fn);
			hooked++;
		}
	}
	if (hooked > 0) {
		say("VoiceMemos: ActivityKit/BoardServices hooks installed (%u)", hooked);
	}
}

/* ---- ScreenshotServicesService diagnostic hooks ---- */

static IMP ss_ph_changes_was;
static IMP ss_ph_changes_wait_was;
static IMP ss_create_shot_was;
static IMP ss_reg_persist_was;
static IMP ss_vc_preheat_was;
static IMP ss_vc_reg_alert_was;
static bool ss_diag_dumped;
static bool ss_extra_probed;

static void
ss_vc_preheat_fn(id self, SEL _cmd, NSUInteger mode)
{
	say("SSSViewControllerManager preheatWithPresentationMode:%lu", (unsigned long)mode);
	if (ss_vc_preheat_was != NULL) {
		((void (*)(id, SEL, NSUInteger))ss_vc_preheat_was)(self, _cmd, mode);
	}
}

static void
ss_vc_reg_alert_fn(id self, SEL _cmd, id vc)
{
	say("SSSViewControllerManager registerRemoteAlertViewController:%s",
	    vc != nil ? object_getClassName(vc) : "nil");
	if (ss_vc_reg_alert_was != NULL) {
		((void (*)(id, SEL, id))ss_vc_reg_alert_was)(self, _cmd, vc);
	}
}

static void
ss_probe_cls(const char *cname, const char *const *keys, size_t nkeys)
{
	Class cls = objc_getClass(cname);
	if (cls == Nil) {
		say("ss-probe %s: absent", cname);
		return;
	}
	unsigned nm = 0;
	Method *ms = class_copyMethodList(cls, &nm);
	char buf[420];
	size_t off = (size_t)snprintf(buf, sizeof(buf), "ss-probe %s (%u):", cname, nm);
	for (unsigned i = 0; ms != NULL && i < nm; i++) {
		const char *sn = sel_getName(method_getName(ms[i]));
		if (sn == NULL) continue;
		bool match = false;
		for (size_t k = 0; k < nkeys; k++) {
			if (strstr(sn, keys[k]) != NULL) {
				match = true;
				break;
			}
		}
		if (!match) continue;
		const char *enc = method_getTypeEncoding(ms[i]) ?: "?";
		int need = snprintf(NULL, 0, " %s(%s)", sn, enc);
		if (off + (size_t)need + 2 >= sizeof(buf)) {
			break;
		}
		off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s(%s)", sn, enc);
	}
	free(ms);
	say("%s", buf);
}

static void
ss_log_env_desc(const char *who, id env)
{
	if (env == nil) {
		say("%s: envDesc=nil", who);
		return;
	}
	@try {
		id surf = [env respondsToSelector:sel_registerName("imageSurface")] ?
		    ((id (*)(id, SEL))objc_msgSend)(env, sel_registerName("imageSurface")) : nil;
		id ident = [env respondsToSelector:sel_registerName("identifier")] ?
		    ((id (*)(id, SEL))objc_msgSend)(env, sel_registerName("identifier")) : nil;
		id scale_v = nil;
		id size_v = nil;
		@try { scale_v = [env valueForKey:@"imageScale"]; } @catch (NSException *e) { (void)e; }
		@try { size_v = [env valueForKey:@"imagePixelSize"]; } @catch (NSException *e) { (void)e; }
		say("%s: envDesc=%s id=%s surface=%s scale=%s pixelSize=%s",
		    who, object_getClassName(env),
		    [ident description].UTF8String ?: "(nil)",
		    surf != nil ? "non-nil" : "NIL",
		    [scale_v description].UTF8String ?: "?",
		    [size_v description].UTF8String ?: "?");
	} @catch (NSException *e) {
		say("%s: envDesc inspect EXCEPTION: %s", who, e.name.UTF8String ?: "?");
	}
}

static id
ss_create_shot_fn(id self, SEL _cmd, id envDesc)
{
	ss_log_env_desc("SSSScreenshotManager createScreenshot", envDesc);
	static bool ss_shot_dumped;
	if (!ss_shot_dumped) {
		ss_shot_dumped = true;
		static const char *const keys[] = {
			"save", "Save", "persist", "Persist", "photo", "Photo",
			"register", "Register", "image", "Image"
		};
		ss_probe_cls("SSSScreenshotAssetManager", keys, sizeof(keys) / sizeof(keys[0]));
		ss_probe_cls("SSSScreenshot", keys, sizeof(keys) / sizeof(keys[0]));
	}
	id res = ss_create_shot_was != NULL ?
	    ((id (*)(id, SEL, id))ss_create_shot_was)(self, _cmd, envDesc) : nil;
	say("SSSScreenshotManager createScreenshot -> %s",
	    res != nil ? object_getClassName(res) : "NIL");
	return res;
}

static void
ss_reg_persist_fn(id self, SEL _cmd, id persistable, id opts, void (^regBlock)(id, id, NSError *))
{
	say("SSSScreenshotAssetManager registerImageForPersistable: persist=%s opts=%s",
	    persistable != nil ? object_getClassName(persistable) : "nil",
	    opts != nil ? object_getClassName(opts) : "nil");
	void (^wrapped)(id, id, NSError *) = ^(id a, id b, NSError *err) {
		say("SSSScreenshotAssetManager regBlock -> a=%s b=%s err=%s",
		    a != nil ? object_getClassName(a) : "nil",
		    b != nil ? object_getClassName(b) : "nil",
		    err != nil ? [[err description] UTF8String] : "nil");
		if (regBlock != nil) {
			regBlock(a, b, err);
		}
	};
	((void (*)(id, SEL, id, id, id))ss_reg_persist_was)(self, _cmd, persistable, opts, wrapped);
}

static void
ss_ph_changes_fn(id self, SEL _cmd, void (^changeBlock)(void), void (^completion)(BOOL, NSError *))
{
	void (^wrapped)(BOOL, NSError *) = ^(BOOL ok, NSError *err) {
		say("PHPhotoLibrary performChanges -> ok=%d err=%s",
		    ok ? 1 : 0, err != nil ? [[err description] UTF8String] : "nil");
		if (completion != nil) {
			completion(ok, err);
		}
	};
	((void (*)(id, SEL, id, id))ss_ph_changes_was)(self, _cmd, changeBlock, wrapped);
}

static BOOL
ss_ph_changes_wait_fn(id self, SEL _cmd, void (^changeBlock)(void), NSError * __autoreleasing *error)
{
	NSError * __autoreleasing localErr = nil;
	NSError * __autoreleasing *errPtr = (error != NULL) ? error : &localErr;
	BOOL ok = ((BOOL (*)(id, SEL, id, NSError * __autoreleasing *))ss_ph_changes_wait_was)(self, _cmd, changeBlock,
	    errPtr);
	NSError *reported = *errPtr;
	say("PHPhotoLibrary performChangesAndWait -> ok=%d err=%s",
	    ok ? 1 : 0, reported != nil ? [[reported description] UTF8String] : "nil");
	return ok;
}

static void
screenshot_install_diag_hooks(void)
{
	Class ph = objc_getClass("PHPhotoLibrary");
	if (ph != Nil) {
		Method m1 = class_getInstanceMethod(ph, sel_registerName("performChanges:completionHandler:"));
		const char *e1 = m1 != NULL ? method_getTypeEncoding(m1) : NULL;
		if (m1 != NULL && ss_ph_changes_was == NULL && e1 != NULL && strcmp(e1, "v32@0:8@?16@?24") == 0) {
			ss_ph_changes_was = method_setImplementation(m1, (IMP)ss_ph_changes_fn);
			say("hooked -[PHPhotoLibrary performChanges:completionHandler:]");
		}
		Method m2 = class_getInstanceMethod(ph, sel_registerName("performChangesAndWait:error:"));
		const char *e2 = m2 != NULL ? method_getTypeEncoding(m2) : NULL;
		if (m2 != NULL && ss_ph_changes_wait_was == NULL && e2 != NULL && strcmp(e2, "B32@0:8@?16^@24") == 0) {
			ss_ph_changes_wait_was = method_setImplementation(m2, (IMP)ss_ph_changes_wait_fn);
			say("hooked -[PHPhotoLibrary performChangesAndWait:error:]");
		}
	}
	Class sm = objc_getClass("SSSScreenshotManager");
	if (sm != Nil) {
		Method mc = class_getInstanceMethod(sm, sel_registerName("createScreenshotWithEnvironmentDescription:"));
		const char *ec = mc != NULL ? method_getTypeEncoding(mc) : NULL;
		if (mc != NULL && ss_create_shot_was == NULL && ec != NULL && strcmp(ec, "@24@0:8@16") == 0) {
			ss_create_shot_was = method_setImplementation(mc, (IMP)ss_create_shot_fn);
			say("hooked -[SSSScreenshotManager createScreenshotWithEnvironmentDescription:]");
		}
		if (!ss_diag_dumped) {
			ss_diag_dumped = true;
			static const char *const keys[] = {
				"save", "Save", "persist", "Persist", "export", "Export", "screenshot", "Screenshot"
			};
			ss_probe_cls("SSSScreenshotManager", keys, sizeof(keys) / sizeof(keys[0]));
		}
	}
	Class am = objc_getClass("SSSScreenshotAssetManager");
	if (am != Nil && ss_reg_persist_was == NULL) {
		Method mr = class_getInstanceMethod(am,
		    sel_registerName("registerImageForPersistable:options:withRegistrationBlock:"));
		const char *er = mr != NULL ? method_getTypeEncoding(mr) : NULL;
		if (mr != NULL && er != NULL && strcmp(er, "v40@0:8@16@24@?32") == 0) {
			ss_reg_persist_was = method_setImplementation(mr, (IMP)ss_reg_persist_fn);
			say("hooked -[SSSScreenshotAssetManager registerImageForPersistable:options:withRegistrationBlock:]");
		}
	}
	Class vm = objc_getClass("SSSViewControllerManager");
	if (vm != Nil) {
		Method mp = class_getInstanceMethod(vm, sel_registerName("preheatWithPresentationMode:"));
		const char *ep = mp != NULL ? method_getTypeEncoding(mp) : NULL;
		if (mp != NULL && ss_vc_preheat_was == NULL && ep != NULL && strcmp(ep, "v24@0:8Q16") == 0) {
			ss_vc_preheat_was = method_setImplementation(mp, (IMP)ss_vc_preheat_fn);
			say("hooked -[SSSViewControllerManager preheatWithPresentationMode:]");
		}
		Method ma = class_getInstanceMethod(vm, sel_registerName("registerRemoteAlertViewController:"));
		const char *ea = ma != NULL ? method_getTypeEncoding(ma) : NULL;
		if (ma != NULL && ss_vc_reg_alert_was == NULL && ea != NULL && strcmp(ea, "v24@0:8@16") == 0) {
			ss_vc_reg_alert_was = method_setImplementation(ma, (IMP)ss_vc_reg_alert_fn);
			say("hooked -[SSSViewControllerManager registerRemoteAlertViewController:]");
		}
	}
	if (!ss_extra_probed) {
		ss_extra_probed = true;
		static const char *const keys[] = {
			"screenshot", "Screenshot", "save", "Save", "persist", "Persist",
			"present", "Present", "show", "Show", "image", "Image", "register", "Register"
		};
		ss_probe_cls("SSSScreenshotAssetManager", keys, sizeof(keys) / sizeof(keys[0]));
		ss_probe_cls("SSSViewControllerManager", keys, sizeof(keys) / sizeof(keys[0]));
		ss_probe_cls("SSScreenshotsViewController", keys, sizeof(keys) / sizeof(keys[0]));
	}
}

/* ---- SpringBoard long-press combo (Volume Up/Down + Power) -> Slide-to-Power-Off GUI ---- */

static int sb_lock_down;
static int sb_vol_up_down;
static int sb_vol_down_down;
static uint64_t sb_combo_gen;
static bool sb_combo_armed;
static bool sb_powerdown_fired;
static bool sb_pd_probed;

static IMP sb_claw_note_was;
static IMP sb_lock_down_was;
static IMP sb_lock_up_was;
static IMP sb_lock_cancel_was;
static IMP sb_vol_inc_was;
static IMP sb_vol_dec_was;
static int sb_claw_code_is_int;
static __weak id sb_lock_btn_inst;

static bool
sb_lock_notify_released(void)
{
	static int tok = NOTIFY_TOKEN_INVALID;
	uint64_t state = 0;
	if (tok == NOTIFY_TOKEN_INVALID && notify_register_check("com.hakios.button.lock", &tok) != NOTIFY_STATUS_OK) {
		tok = NOTIFY_TOKEN_INVALID;
		return false;
	}
	return notify_get_state(tok, &state) == NOTIFY_STATUS_OK && state == 1;
}

static void
sb_present_powerdown_gui(void)
{
	const char *how = NULL;
	@try {
		Class mw_cls = objc_getClass("SBMainWorkspace");
		SEL sel_shared = sel_registerName("sharedInstance");
		SEL sel_present = sel_registerName("presentPowerDownTransientOverlay");
		if (mw_cls != Nil && [mw_cls respondsToSelector:sel_shared]) {
			id mw = ((id (*)(id, SEL))objc_msgSend)(mw_cls, sel_shared);
			if (mw != nil && [mw respondsToSelector:sel_present]) {
				((void (*)(id, SEL))objc_msgSend)(mw, sel_present);
				how = "-[SBMainWorkspace presentPowerDownTransientOverlay]";
			}
		}
		if (how == NULL) {
			Class sb_cls = objc_getClass("SpringBoard");
			SEL sel_app = sel_registerName("sharedApplication");
			if (sb_cls != Nil && [sb_cls respondsToSelector:sel_app]) {
				id app = ((id (*)(id, SEL))objc_msgSend)(sb_cls, sel_app);
				if (app != nil && [app respondsToSelector:sel_present]) {
					((void (*)(id, SEL))objc_msgSend)(app, sel_present);
					how = "-[SpringBoard presentPowerDownTransientOverlay]";
				}
			}
		}
		if (how == NULL) {
			id acts = nil;
			id lb = sb_lock_btn_inst;
			SEL sel_acts = sel_registerName("buttonActions");
			SEL sel_show = sel_registerName("performShowPowerDownTransientOverlayAction");
			if (lb != nil && [lb respondsToSelector:sel_acts]) {
				acts = ((id (*)(id, SEL))objc_msgSend)(lb, sel_acts);
			}
			if (acts == nil) {
				Class ac_cls = objc_getClass("SBLockHardwareButtonActions");
				if (ac_cls != Nil && [ac_cls respondsToSelector:sel_shared]) {
					acts = ((id (*)(id, SEL))objc_msgSend)(ac_cls, sel_shared);
				}
			}
			if (acts != nil && [acts respondsToSelector:sel_show]) {
				((void (*)(id, SEL))objc_msgSend)(acts, sel_show);
				how = "-[SBLockHardwareButtonActions performShowPowerDownTransientOverlayAction]";
			}
		}
		if (how == NULL) {
			Class ws_cls = objc_getClass("SBWorkspace");
			Class pd_cls = objc_getClass("SBPowerDownViewController");
			SEL sel_main = sel_registerName("mainWorkspace");
			SEL sel_topm = sel_registerName("transientOverlayPresentationManager");
			SEL sel_pvc = sel_registerName("presentViewController:animated:completion:");
			if (ws_cls != Nil && pd_cls != Nil && [ws_cls respondsToSelector:sel_main]) {
				id ws = ((id (*)(id, SEL))objc_msgSend)(ws_cls, sel_main);
				id mgr = (ws != nil && [ws respondsToSelector:sel_topm]) ?
				    ((id (*)(id, SEL))objc_msgSend)(ws, sel_topm) : nil;
				if (mgr != nil && [mgr respondsToSelector:sel_pvc]) {
					id vc = [[pd_cls alloc] init];
					if (vc != nil) {
						((void (*)(id, SEL, id, BOOL, id))objc_msgSend)(mgr, sel_pvc, vc, YES, nil);
						how = "SBWorkspace transientOverlayPresentationManager -> SBPowerDownViewController";
					}
				}
			}
		}
		say("SpringBoard: Vol+Power held 1.25s -> presenting native power-down GUI via %s",
		    how != NULL ? how : "NONE (no presenter matched)");
	} @catch (NSException *e) {
		say("SpringBoard: power-down GUI EXCEPTION: %s (%s)",
		    e.name.UTF8String ?: "?", e.reason.UTF8String ?: "?");
	}
}

static void
sb_update_combo_main(const char *src)
{
	if (sb_lock_down && (sb_vol_up_down || sb_vol_down_down)) {
		if (sb_combo_armed || sb_powerdown_fired) {
			return;
		}
		sb_combo_armed = true;
		uint64_t gen = ++sb_combo_gen;
		say("SpringBoard: combo armed (%s: lock=%d volUp=%d volDown=%d)",
		    src, sb_lock_down, sb_vol_up_down, sb_vol_down_down);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1250ull * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
			if (gen != sb_combo_gen) {
				return;
			}
			if (sb_lock_notify_released()) {
				say("SpringBoard: combo cancelled at 1.25s (com.hakios.button.lock reports released)");
				sb_lock_down = 0;
				sb_combo_armed = false;
				return;
			}
			if (sb_lock_down && (sb_vol_up_down || sb_vol_down_down)) {
				sb_powerdown_fired = true;
				sb_combo_armed = false;
				sb_present_powerdown_gui();
			} else {
				sb_combo_armed = false;
			}
		});
	} else {
		if (sb_combo_armed || sb_powerdown_fired) {
			say("SpringBoard: combo released (%s: lock=%d volUp=%d volDown=%d)",
			    src, sb_lock_down, sb_vol_up_down, sb_vol_down_down);
		}
		sb_combo_gen++;
		sb_combo_armed = false;
		sb_powerdown_fired = false;
	}
}

static void
sb_update_combo(const char *src)
{
	if ([NSThread isMainThread]) {
		sb_update_combo_main(src);
	} else {
		dispatch_async(dispatch_get_main_queue(), ^{
			sb_update_combo_main(src);
		});
	}
}

static void
sb_claw_note_q(id self, SEL _cmd, long button, BOOL isDown)
{
	if (sb_claw_note_was != NULL) {
		((void (*)(id, SEL, long, BOOL))sb_claw_note_was)(self, _cmd, button, isDown);
	}
	int d = isDown ? 1 : 0;
	if (button == 102) {
		sb_vol_up_down = d;
		sb_update_combo("claw-volUp");
	} else if (button == 103) {
		sb_vol_down_down = d;
		sb_update_combo("claw-volDown");
	} else if (button == 104) {
		sb_lock_down = d;
		sb_update_combo("claw-lock");
	}
}

static void
sb_claw_note_i(id self, SEL _cmd, int button, BOOL isDown)
{
	if (sb_claw_note_was != NULL) {
		((void (*)(id, SEL, int, BOOL))sb_claw_note_was)(self, _cmd, button, isDown);
	}
	int d = isDown ? 1 : 0;
	if (button == 102) {
		sb_vol_up_down = d;
		sb_update_combo("claw-volUp");
	} else if (button == 103) {
		sb_vol_down_down = d;
		sb_update_combo("claw-volDown");
	} else if (button == 104) {
		sb_lock_down = d;
		sb_update_combo("claw-lock");
	}
}

static void
sb_lock_down_fn(id self, SEL _cmd, id rec)
{
	sb_lock_btn_inst = self;
	if (sb_lock_down_was != NULL) {
		((void (*)(id, SEL, id))sb_lock_down_was)(self, _cmd, rec);
	}
	sb_lock_down = 1;
	sb_update_combo("lock-down");
}

static void
sb_lock_up_fn(id self, SEL _cmd, id rec)
{
	sb_lock_btn_inst = self;
	if (sb_lock_up_was != NULL) {
		((void (*)(id, SEL, id))sb_lock_up_was)(self, _cmd, rec);
	}
	sb_lock_down = 0;
	sb_update_combo("lock-up");
}

static void
sb_lock_cancel_fn(id self, SEL _cmd)
{
	sb_lock_btn_inst = self;
	if (sb_lock_cancel_was != NULL) {
		((void (*)(id, SEL))sb_lock_cancel_was)(self, _cmd);
	}
	sb_lock_down = 0;
	sb_update_combo("lock-cancel");
}

static int
sb_rec_is_down(id rec)
{
	if (rec == nil || ![rec respondsToSelector:sel_registerName("state")]) {
		return -1;
	}
	long st = ((long (*)(id, SEL))objc_msgSend)(rec, sel_registerName("state"));
	if (st == 1 || st == 2) return 1;
	if (st >= 3) return 0;
	return -1;
}

static void
sb_vol_inc_fn(id self, SEL _cmd, id rec)
{
	if (sb_vol_inc_was != NULL) {
		((void (*)(id, SEL, id))sb_vol_inc_was)(self, _cmd, rec);
	}
	int d = sb_rec_is_down(rec);
	if (d >= 0) {
		sb_vol_up_down = d;
		sb_update_combo("volUp-rec");
	}
}

static void
sb_vol_dec_fn(id self, SEL _cmd, id rec)
{
	if (sb_vol_dec_was != NULL) {
		((void (*)(id, SEL, id))sb_vol_dec_was)(self, _cmd, rec);
	}
	int d = sb_rec_is_down(rec);
	if (d >= 0) {
		sb_vol_down_down = d;
		sb_update_combo("volDown-rec");
	}
}

static void
sb_probe_pd_class(const char *cname)
{
	Class cls = objc_getClass(cname);
	if (cls == Nil) {
		say("pd-probe %s: absent", cname);
		return;
	}
	unsigned nm = 0;
	Method *ms = class_copyMethodList(cls, &nm);
	char buf[420];
	size_t off = (size_t)snprintf(buf, sizeof(buf), "pd-probe %s (%u):", cname, nm);
	for (unsigned i = 0; ms != NULL && i < nm; i++) {
		const char *sn = sel_getName(method_getName(ms[i]));
		if (sn == NULL) continue;
		if (strstr(sn, "powerDown") == NULL && strstr(sn, "PowerDown") == NULL &&
		    strstr(sn, "Claw") == NULL && strstr(sn, "buttonDown") == NULL &&
		    strstr(sn, "volumeIncrease") == NULL && strstr(sn, "volumeDecrease") == NULL &&
		    strstr(sn, "longPress") == NULL && strstr(sn, "noteButton") == NULL) {
			continue;
		}
		const char *enc = method_getTypeEncoding(ms[i]) ?: "?";
		int need = snprintf(NULL, 0, " %s(%s)", sn, enc);
		if (off + (size_t)need + 2 >= sizeof(buf)) {
			break;
		}
		off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s(%s)", sn, enc);
	}
	free(ms);
	say("%s", buf);
}

static IMP sb_cap_send_was;
static IMP sb_cap_take_was;
static IMP sb_cap_send_env_was;
static IMP sb_snap_take_was;
static bool sb_ss_probed;

static id
sb_capture_fb_uiimage(void)
{
	typedef void *(*fn_IOServiceMatching)(const char *);
	typedef uint32_t (*fn_IOServiceGetMatchingService)(uint32_t, void *);
	typedef int (*fn_IOServiceOpen)(uint32_t, uint32_t, uint32_t, uint32_t *);
	typedef int (*fn_IOConnectCallScalarMethod)(uint32_t, uint32_t, const uint64_t *, uint32_t, uint64_t *, uint32_t *);
	typedef int (*fn_IOServiceClose)(uint32_t);
	typedef int (*fn_IOObjectRelease)(uint32_t);
	typedef void *(*fn_IOSurfaceLookupFromMachPort)(mach_port_t);
	typedef void *(*fn_IOSurfaceLookup)(uint32_t);
	typedef int (*fn_IOSurfaceLock)(void *, uint32_t, uint32_t *);
	typedef int (*fn_IOSurfaceUnlock)(void *, uint32_t, uint32_t *);
	typedef size_t (*fn_IOSurfaceGetDim)(void *);
	typedef void *(*fn_IOSurfaceGetBaseAddress)(void *);
	typedef uint32_t (*fn_IOSurfaceGetPixelFormat)(void *);
	typedef uint32_t (*fn_IOSurfaceGetSeed)(void *);
	typedef void *(*fn_CGColorSpaceCreateDeviceRGB)(void);
	typedef void (*fn_CGColorSpaceRelease)(void *);
	typedef void *(*fn_CGDataProviderCreateWithCFData)(CFDataRef);
	typedef void (*fn_CGDataProviderRelease)(void *);
	typedef void *(*fn_CGImageCreate)(size_t, size_t, size_t, size_t, size_t, void *, uint32_t, void *, const double *, bool, int);
	typedef void (*fn_CGImageRelease)(void *);

	static bool resolved;
	static fn_IOServiceMatching pIOServiceMatching;
	static fn_IOServiceGetMatchingService pIOServiceGetMatchingService;
	static fn_IOServiceOpen pIOServiceOpen;
	static fn_IOConnectCallScalarMethod pIOConnectCallScalarMethod;
	static fn_IOServiceClose pIOServiceClose;
	static fn_IOObjectRelease pIOObjectRelease;
	static fn_IOSurfaceLookupFromMachPort pIOSurfaceLookupFromMachPort;
	static fn_IOSurfaceLookup pIOSurfaceLookup;
	static fn_IOSurfaceLock pIOSurfaceLock;
	static fn_IOSurfaceUnlock pIOSurfaceUnlock;
	static fn_IOSurfaceGetDim pIOSurfaceGetWidth;
	static fn_IOSurfaceGetDim pIOSurfaceGetHeight;
	static fn_IOSurfaceGetDim pIOSurfaceGetBytesPerRow;
	static fn_IOSurfaceGetBaseAddress pIOSurfaceGetBaseAddress;
	static fn_IOSurfaceGetPixelFormat pIOSurfaceGetPixelFormat;
	static fn_IOSurfaceGetSeed pIOSurfaceGetSeed;
	static fn_CGColorSpaceCreateDeviceRGB pCGColorSpaceCreateDeviceRGB;
	static fn_CGColorSpaceRelease pCGColorSpaceRelease;
	static fn_CGDataProviderCreateWithCFData pCGDataProviderCreateWithCFData;
	static fn_CGDataProviderRelease pCGDataProviderRelease;
	static fn_CGImageCreate pCGImageCreate;
	static fn_CGImageRelease pCGImageRelease;

	if (!resolved) {
		resolved = true;
		void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_NOLOAD);
		if (iokit == NULL) iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
		void *iosurf = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_LAZY | RTLD_NOLOAD);
		if (iosurf == NULL) iosurf = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_LAZY);
		void *cglib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_NOLOAD);
		if (cglib == NULL) cglib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
		if (iokit != NULL) {
			pIOServiceMatching = (fn_IOServiceMatching)dlsym(iokit, "IOServiceMatching");
			pIOServiceGetMatchingService = (fn_IOServiceGetMatchingService)dlsym(iokit, "IOServiceGetMatchingService");
			pIOServiceOpen = (fn_IOServiceOpen)dlsym(iokit, "IOServiceOpen");
			pIOConnectCallScalarMethod = (fn_IOConnectCallScalarMethod)dlsym(iokit, "IOConnectCallScalarMethod");
			pIOServiceClose = (fn_IOServiceClose)dlsym(iokit, "IOServiceClose");
			pIOObjectRelease = (fn_IOObjectRelease)dlsym(iokit, "IOObjectRelease");
		}
		if (iosurf != NULL) {
			pIOSurfaceLookupFromMachPort = (fn_IOSurfaceLookupFromMachPort)dlsym(iosurf, "IOSurfaceLookupFromMachPort");
			pIOSurfaceLookup = (fn_IOSurfaceLookup)dlsym(iosurf, "IOSurfaceLookup");
			pIOSurfaceLock = (fn_IOSurfaceLock)dlsym(iosurf, "IOSurfaceLock");
			pIOSurfaceUnlock = (fn_IOSurfaceUnlock)dlsym(iosurf, "IOSurfaceUnlock");
			pIOSurfaceGetWidth = (fn_IOSurfaceGetDim)dlsym(iosurf, "IOSurfaceGetWidth");
			pIOSurfaceGetHeight = (fn_IOSurfaceGetDim)dlsym(iosurf, "IOSurfaceGetHeight");
			pIOSurfaceGetBytesPerRow = (fn_IOSurfaceGetDim)dlsym(iosurf, "IOSurfaceGetBytesPerRow");
			pIOSurfaceGetBaseAddress = (fn_IOSurfaceGetBaseAddress)dlsym(iosurf, "IOSurfaceGetBaseAddress");
			pIOSurfaceGetPixelFormat = (fn_IOSurfaceGetPixelFormat)dlsym(iosurf, "IOSurfaceGetPixelFormat");
			pIOSurfaceGetSeed = (fn_IOSurfaceGetSeed)dlsym(iosurf, "IOSurfaceGetSeed");
		}
		if (cglib != NULL) {
			pCGColorSpaceCreateDeviceRGB = (fn_CGColorSpaceCreateDeviceRGB)dlsym(cglib, "CGColorSpaceCreateDeviceRGB");
			pCGColorSpaceRelease = (fn_CGColorSpaceRelease)dlsym(cglib, "CGColorSpaceRelease");
			pCGDataProviderCreateWithCFData = (fn_CGDataProviderCreateWithCFData)dlsym(cglib, "CGDataProviderCreateWithCFData");
			pCGDataProviderRelease = (fn_CGDataProviderRelease)dlsym(cglib, "CGDataProviderRelease");
			pCGImageCreate = (fn_CGImageCreate)dlsym(cglib, "CGImageCreate");
			pCGImageRelease = (fn_CGImageRelease)dlsym(cglib, "CGImageRelease");
		}
	}

	if (pIOServiceMatching == NULL || pIOServiceGetMatchingService == NULL ||
	    pIOServiceOpen == NULL || pIOConnectCallScalarMethod == NULL ||
	    pIOServiceClose == NULL || pIOObjectRelease == NULL ||
	    pIOSurfaceLookup == NULL || pIOSurfaceLock == NULL ||
	    pIOSurfaceUnlock == NULL || pIOSurfaceGetWidth == NULL ||
	    pIOSurfaceGetHeight == NULL || pIOSurfaceGetBytesPerRow == NULL ||
	    pIOSurfaceGetBaseAddress == NULL || pIOSurfaceGetPixelFormat == NULL ||
	    pCGColorSpaceCreateDeviceRGB == NULL || pCGColorSpaceRelease == NULL ||
	    pCGDataProviderCreateWithCFData == NULL || pCGDataProviderRelease == NULL ||
	    pCGImageCreate == NULL || pCGImageRelease == NULL) {
		say("SpringBoard: FB snapshot missing symbols");
		return nil;
	}

	(void)pIOSurfaceLookupFromMachPort;
	/* Fallback when kFBMethodGetDisplaySize cannot be asked: the active product's UI screen, not a literal. */
	size_t dispW = HAKIOS_PRODUCT_UI_WIDTH, dispH = HAKIOS_PRODUCT_UI_HEIGHT;
	void *match = pIOServiceMatching("IOMobileFramebuffer");
	uint32_t svc = match != NULL ? pIOServiceGetMatchingService(0, match) : 0;
	if (svc != 0) {
		uint32_t conn = 0;
		int kr = pIOServiceOpen(svc, mach_task_self(), 0, &conn);
		if (kr == 0 && conn != 0) {
			uint64_t dims[2] = { 0, 0 };
			uint32_t cnt = 2;
			kr = pIOConnectCallScalarMethod(conn, 8 /* kFBMethodGetDisplaySize */,
			    NULL, 0, dims, &cnt);
			if (kr == 0 && cnt >= 2 && dims[0] > 0 && dims[1] > 0 && dims[0] <= 8192 && dims[1] <= 8192) {
				dispW = (size_t)dims[0];
				dispH = (size_t)dims[1];
			}
			pIOServiceClose(conn);
		}
		pIOObjectRelease(svc);
	}

	NSData *bestCopy = nil;
	uint32_t bestSid = 0, bestFmt = 0, bestSeed = 0;
	size_t bestW = 0, bestH = 0, bestBpr = 0;
	unsigned bestNz = 0, matched = 0;

	for (uint32_t sid = 1; sid <= 512; sid++) {
		void *surf = pIOSurfaceLookup(sid);
		if (surf == NULL) {
			continue;
		}
		size_t w = pIOSurfaceGetWidth(surf);
		size_t h = pIOSurfaceGetHeight(surf);
		size_t bpr = pIOSurfaceGetBytesPerRow(surf);
		uint32_t fmt = pIOSurfaceGetPixelFormat(surf);
		if (w != dispW || h != dispH || fmt != 0x42475241u || bpr < w * 4 || bpr > 65536) {
			CFRelease((CFTypeRef)surf);
			continue;
		}
		matched++;
		if (pIOSurfaceLock(surf, 1 /* kIOSurfaceLockReadOnly */, NULL) != 0) {
			CFRelease((CFTypeRef)surf);
			continue;
		}
		void *base = pIOSurfaceGetBaseAddress(surf);
		uint32_t seed = pIOSurfaceGetSeed != NULL ? pIOSurfaceGetSeed(surf) : 0;
		unsigned nz = 0;
		if (base != NULL) {
			const uint32_t *px = (const uint32_t *)base;
			size_t stride_px = bpr / 4;
			for (unsigned r = 0; r < 8; r++) {
				size_t sy = (h * (r + 1)) / 9;
				for (unsigned c = 0; c < 8; c++) {
					size_t sx = (w * (c + 1)) / 9;
					if ((px[sy * stride_px + sx] & 0x00ffffffu) != 0) {
						nz++;
					}
				}
			}
			say("SpringBoard: FB cand sid=%u %zux%zu bpr=%zu seed=%u nz=%u/64", sid, w, h, bpr, seed, nz);
			if (nz > 0 && (bestCopy == nil || seed > bestSeed || (seed == bestSeed && nz > bestNz))) {
				bestCopy = [NSData dataWithBytes:base length:bpr * h];
				bestSid = sid;
				bestW = w;
				bestH = h;
				bestBpr = bpr;
				bestFmt = fmt;
				bestSeed = seed;
				bestNz = nz;
			}
		}
		pIOSurfaceUnlock(surf, 1, NULL);
		CFRelease((CFTypeRef)surf);
		if (matched >= 3 && bestCopy != nil && sid >= 256) {
			break;
		}
	}

	if (bestCopy == nil) {
		say("SpringBoard: FB snapshot no non-zero %zux%zu BGRA surface found (matched=%u)", dispW, dispH, matched);
		return nil;
	}

	void *cs = pCGColorSpaceCreateDeviceRGB();
	void *prov = cs != NULL ? pCGDataProviderCreateWithCFData((__bridge CFDataRef)bestCopy) : NULL;
	uint32_t bitmapInfo = (2u << 12) | 6u; /* kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst ('BGRA') */
	void *cg = (cs != NULL && prov != NULL) ?
	    pCGImageCreate(bestW, bestH, 8, 32, bestBpr, cs, bitmapInfo, prov, NULL, false, 0) : NULL;
	if (prov != NULL) pCGDataProviderRelease(prov);
	if (cs != NULL) pCGColorSpaceRelease(cs);
	if (cg == NULL) {
		say("SpringBoard: FB snapshot CGImageCreate failed (%zux%zu)", bestW, bestH);
		return nil;
	}

	double scale = 3.0;
	Class scr_cls = objc_getClass("UIScreen");
	if (scr_cls != Nil) {
		id scr = ((id (*)(id, SEL))objc_msgSend)(scr_cls, sel_registerName("mainScreen"));
		if (scr != nil) {
			double s = ((double (*)(id, SEL))objc_msgSend)(scr, sel_registerName("scale"));
			if (s > 0.0 && s <= 4.0) {
				scale = s;
			}
		}
	}
	Class uiImg = objc_getClass("UIImage");
	id img = uiImg != Nil ?
	    ((id (*)(id, SEL, void *, double, long))objc_msgSend)(uiImg,
	        sel_registerName("imageWithCGImage:scale:orientation:"), cg, scale, 0L) : nil;
	pCGImageRelease(cg);
	say("SpringBoard: FB snapshot picked sid=%u %zux%zu bpr=%zu fmt=0x%08x seed=%u nz=%u/64 scale=%.1f -> %s",
	    bestSid, bestW, bestH, bestBpr, bestFmt, bestSeed, bestNz, scale, img != nil ? object_getClassName(img) : "NIL");
	return img;
}

@interface HakiosPhotoSaveTarget : NSObject
- (void)image:(id)image didFinishSavingWithError:(NSError *)error contextInfo:(void *)contextInfo;
@end

@implementation HakiosPhotoSaveTarget
- (void)image:(id)image didFinishSavingWithError:(NSError *)error contextInfo:(void *)contextInfo
{
	(void)image;
	(void)contextInfo;
	say("SpringBoard: UIImageWriteToSavedPhotosAlbum -> ok=%d err=%s",
	    error == nil ? 1 : 0, error != nil ? [[error description] UTF8String] : "nil");
}
@end

static HakiosPhotoSaveTarget *g_photo_save_target;

static void
sb_fallback_uiimage_write(id img)
{
	typedef void (*ui_write_fn)(id, id, SEL, void *);
	static ui_write_fn pWrite;
	if (pWrite == NULL) {
		pWrite = (ui_write_fn)dlsym(RTLD_DEFAULT, "UIImageWriteToSavedPhotosAlbum");
	}
	if (pWrite == NULL) {
		say("SpringBoard: UIImageWriteToSavedPhotosAlbum symbol missing");
		return;
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		if (g_photo_save_target == nil) {
			g_photo_save_target = [[HakiosPhotoSaveTarget alloc] init];
		}
		pWrite(img, g_photo_save_target,
		    @selector(image:didFinishSavingWithError:contextInfo:), NULL);
	});
}

static void
sb_save_screenshot_to_photos(id img)
{
	if (img == nil) {
		return;
	}
	id kept = img;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC),
	    dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		(void)dlopen("/System/Library/Frameworks/Photos.framework/Photos", RTLD_LAZY);
		Class phLibCls = objc_getClass("PHPhotoLibrary");
		Class reqCls = objc_getClass("PHAssetChangeRequest");
		if (phLibCls != Nil && reqCls != Nil &&
		    [phLibCls respondsToSelector:sel_registerName("sharedPhotoLibrary")]) {
			@try {
				id lib = ((id (*)(id, SEL))objc_msgSend)(phLibCls, sel_registerName("sharedPhotoLibrary"));
				SEL selPerf = sel_registerName("performChanges:completionHandler:");
				if (lib != nil && [lib respondsToSelector:selPerf]) {
					void (^chg)(void) = ^{
						SEL selReq = sel_registerName("creationRequestForAssetFromImage:");
						if ([reqCls respondsToSelector:selReq]) {
							((id (*)(id, SEL, id))objc_msgSend)(reqCls, selReq, kept);
						}
					};
					void (^done)(BOOL, NSError *) = ^(BOOL ok, NSError *err) {
						say("SpringBoard: direct PHPhotoLibrary save -> ok=%d err=%s",
						    ok ? 1 : 0, err != nil ? [[err description] UTF8String] : "nil");
						if (!ok) {
							sb_fallback_uiimage_write(kept);
						}
					};
					((void (*)(id, SEL, id, id))objc_msgSend)(lib, selPerf, chg, done);
					return;
				}
			} @catch (NSException *e) {
				say("SpringBoard: direct PHPhotoLibrary save EXCEPTION: %s (%s)",
				    e.name.UTF8String ?: "?", e.reason.UTF8String ?: "?");
			}
		}
		sb_fallback_uiimage_write(kept);
	});
}

static id
sb_snap_take_fn(id self, SEL _cmd)
{
	id res = sb_snap_take_was != NULL ? ((id (*)(id, SEL))sb_snap_take_was)(self, _cmd) : nil;
	if (res == nil) {
		res = sb_capture_fb_uiimage();
		if (res != nil) {
			sb_save_screenshot_to_photos(res);
		}
	}
	id sz = nil;
	if (res != nil) {
		@try { sz = [res valueForKey:@"size"]; } @catch (NSException *e) { (void)e; }
	}
	say("SpringBoard: -[SSMainScreenSnapshotter takeScreenshot] -> %s size=%s",
	    res != nil ? object_getClassName(res) : "NIL",
	    [sz description].UTF8String ?: "?");
	return res;
}

static void
sb_cap_send_env_fn(id self, SEL _cmd, id envDesc, id savingObj, void (^completion)(void))
{
	ss_log_env_desc("SpringBoard _sendEnvironmentDescription", envDesc);
	id sz = nil;
	if (savingObj != nil) {
		@try { sz = [savingObj valueForKey:@"size"]; } @catch (NSException *e) { (void)e; }
	}
	say("SpringBoard: _sendEnvironmentDescription savingImageToPhotos=%s size=%s",
	    savingObj != nil ? object_getClassName(savingObj) : "nil",
	    [sz description].UTF8String ?: "?");
	void (^wrapped)(void) = ^{
		say("SpringBoard: _sendEnvironmentDescription completion fired");
		if (completion != nil) {
			completion();
		}
	};
	if (sb_cap_send_env_was != NULL) {
		((void (*)(id, SEL, id, id, id))sb_cap_send_env_was)(self, _cmd, envDesc, savingObj, wrapped);
	}
}

static void
sb_cap_send_fn(id self, SEL _cmd, id opts)
{
	say("SpringBoard: -[SSScreenCapturer _sendEnvironmentDescriptionsWithPresentationOptions:] opts=%s",
	    opts != nil ? object_getClassName(opts) : "nil");
	if (sb_cap_send_was != NULL) {
		((void (*)(id, SEL, id))sb_cap_send_was)(self, _cmd, opts);
	}
}

static void
sb_cap_take_fn(id self, SEL _cmd, id optsColl, id presOpts)
{
	say("SpringBoard: -[SSScreenCapturer takeScreenshotWithOptionsCollection:presentationOptions:] opts=%s pres=%s",
	    optsColl != nil ? object_getClassName(optsColl) : "nil",
	    presOpts != nil ? object_getClassName(presOpts) : "nil");
	if (sb_cap_take_was != NULL) {
		((void (*)(id, SEL, id, id))sb_cap_take_was)(self, _cmd, optsColl, presOpts);
	}
}

static void
sb_install_screenshot_trace_hooks(void)
{
	if (!sb_ss_probed) {
		sb_ss_probed = true;
		static const char *const keys[] = {
			"screenshot", "Screenshot", "capture", "Capture", "snapshot", "Snapshot",
			"surface", "Surface", "environment", "Environment"
		};
		ss_probe_cls("SSScreenCapturer", keys, sizeof(keys) / sizeof(keys[0]));
		ss_probe_cls("SSMainScreenSnapshotter", keys, sizeof(keys) / sizeof(keys[0]));
		ss_probe_cls("SBScreenshotManager", keys, sizeof(keys) / sizeof(keys[0]));
	}
	Class cap = objc_getClass("SSScreenCapturer");
	if (cap != Nil) {
		Method m1 = class_getInstanceMethod(cap,
		    sel_registerName("_sendEnvironmentDescriptionsWithPresentationOptions:"));
		const char *e1 = m1 != NULL ? method_getTypeEncoding(m1) : NULL;
		if (m1 != NULL && sb_cap_send_was == NULL && e1 != NULL && strcmp(e1, "v24@0:8@16") == 0) {
			sb_cap_send_was = method_setImplementation(m1, (IMP)sb_cap_send_fn);
			say("SpringBoard: hooked -[SSScreenCapturer _sendEnvironmentDescriptionsWithPresentationOptions:]");
		}
		Method m2 = class_getInstanceMethod(cap,
		    sel_registerName("takeScreenshotWithOptionsCollection:presentationOptions:"));
		const char *e2 = m2 != NULL ? method_getTypeEncoding(m2) : NULL;
		if (m2 != NULL && sb_cap_take_was == NULL && e2 != NULL && strcmp(e2, "v32@0:8@16@24") == 0) {
			sb_cap_take_was = method_setImplementation(m2, (IMP)sb_cap_take_fn);
			say("SpringBoard: hooked -[SSScreenCapturer takeScreenshotWithOptionsCollection:presentationOptions:]");
		}
		Method m3 = class_getInstanceMethod(cap,
		    sel_registerName("_sendEnvironmentDescription:savingImageToPhotos:withCompletion:"));
		const char *e3 = m3 != NULL ? method_getTypeEncoding(m3) : NULL;
		if (m3 != NULL && sb_cap_send_env_was == NULL && e3 != NULL && strcmp(e3, "v40@0:8@16@24@?32") == 0) {
			sb_cap_send_env_was = method_setImplementation(m3, (IMP)sb_cap_send_env_fn);
			say("SpringBoard: hooked -[SSScreenCapturer _sendEnvironmentDescription:savingImageToPhotos:withCompletion:]");
		}
	}
	Class snap = objc_getClass("SSMainScreenSnapshotter");
	if (snap != Nil && sb_snap_take_was == NULL) {
		Method ms = class_getInstanceMethod(snap, sel_registerName("takeScreenshot"));
		const char *es = ms != NULL ? method_getTypeEncoding(ms) : NULL;
		if (ms != NULL && es != NULL && strcmp(es, "@16@0:8") == 0) {
			sb_snap_take_was = method_setImplementation(ms, (IMP)sb_snap_take_fn);
			say("SpringBoard: hooked -[SSMainScreenSnapshotter takeScreenshot]");
		}
	}
}

static void
sb_install_powerdown_hooks(void)
{
	sb_install_screenshot_trace_hooks();
	unsigned hooked = 0;
	if (!sb_pd_probed) {
		sb_pd_probed = true;
		static const char *const classes[] = {
			"SBMainWorkspace",
			"SBLockHardwareButton",
			"SBLockHardwareButtonActions",
			"SBVolumeHardwareButton",
			"SBSOSClawGestureObserver",
			"SBPowerDownViewController",
			"SpringBoard",
		};
		for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
			sb_probe_pd_class(classes[i]);
		}
	}
	Class claw = objc_getClass("SBSOSClawGestureObserver");
	if (claw != Nil && sb_claw_note_was == NULL) {
		Method m = class_getInstanceMethod(claw, sel_registerName("noteButtonPress:isDown:"));
		const char *enc = m != NULL ? method_getTypeEncoding(m) : NULL;
		if (m != NULL && enc != NULL) {
			if (strcmp(enc, "v28@0:8q16B24") == 0) {
				sb_claw_code_is_int = 0;
				sb_claw_note_was = method_setImplementation(m, (IMP)sb_claw_note_q);
				hooked++;
			} else if (strcmp(enc, "v24@0:8i16B20") == 0 || strcmp(enc, "v28@0:8i16B24") == 0) {
				sb_claw_code_is_int = 1;
				sb_claw_note_was = method_setImplementation(m, (IMP)sb_claw_note_i);
				hooked++;
			} else {
				say("SpringBoard: noteButtonPress:isDown: unexpected enc=%s (skipped)", enc);
			}
		}
	}
	Class lb = objc_getClass("SBLockHardwareButton");
	if (lb != Nil) {
		Method m;
		const char *enc;
		if (sb_lock_down_was == NULL &&
		    (m = class_getInstanceMethod(lb, sel_registerName("buttonDown:"))) != NULL &&
		    (enc = method_getTypeEncoding(m)) != NULL && strcmp(enc, "v24@0:8@16") == 0) {
			sb_lock_down_was = method_setImplementation(m, (IMP)sb_lock_down_fn);
			hooked++;
		}
		if (sb_lock_up_was == NULL &&
		    (m = class_getInstanceMethod(lb, sel_registerName("singlePressUp:"))) != NULL &&
		    (enc = method_getTypeEncoding(m)) != NULL && strcmp(enc, "v24@0:8@16") == 0) {
			sb_lock_up_was = method_setImplementation(m, (IMP)sb_lock_up_fn);
			hooked++;
		}
		if (sb_lock_cancel_was == NULL &&
		    (m = class_getInstanceMethod(lb, sel_registerName("cancelLongPress"))) != NULL &&
		    (enc = method_getTypeEncoding(m)) != NULL && strcmp(enc, "v16@0:8") == 0) {
			sb_lock_cancel_was = method_setImplementation(m, (IMP)sb_lock_cancel_fn);
			hooked++;
		}
	}
	Class vb = objc_getClass("SBVolumeHardwareButton");
	if (vb != Nil) {
		Method m;
		const char *enc;
		if (sb_vol_inc_was == NULL &&
		    (m = class_getInstanceMethod(vb, sel_registerName("volumeIncreasePress:"))) != NULL &&
		    (enc = method_getTypeEncoding(m)) != NULL && strcmp(enc, "v24@0:8@16") == 0) {
			sb_vol_inc_was = method_setImplementation(m, (IMP)sb_vol_inc_fn);
			hooked++;
		}
		if (sb_vol_dec_was == NULL &&
		    (m = class_getInstanceMethod(vb, sel_registerName("volumeDecreasePress:"))) != NULL &&
		    (enc = method_getTypeEncoding(m)) != NULL && strcmp(enc, "v24@0:8@16") == 0) {
			sb_vol_dec_was = method_setImplementation(m, (IMP)sb_vol_dec_fn);
			hooked++;
		}
	}
	if (hooked > 0) {
		say("SpringBoard: power-down combo hooks installed (%u, claw_int=%d)", hooked, sb_claw_code_is_int);
	}
}

static bool
calls_bb_native_enabled(void)
{
	char ba[1024];
	size_t len = sizeof(ba) - 1;
	if (sysctlbyname("kern.bootargs", ba, &len, NULL, 0) != 0) {
		return false;
	}
	ba[len < sizeof(ba) ? len : sizeof(ba) - 1] = '\0';
	const char *p = ba;
	while (*p != '\0') {
		while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
		const char *s = p;
		while (*p != '\0' && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') p++;
		if ((size_t)(p - s) == 4 && memcmp(s, "bb=1", 4) == 0) {
			return true;
		}
	}
	return false;
}

static void
calls_activity_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;
	(void)slide;

	if (h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "ActivityKit") != NULL ||
	    strstr(info.dli_fname, "BoardServices") != NULL ||
	    strstr(info.dli_fname, "ChronoServices") != NULL) {
		vm_install_activity_hooks();
	}
	if (strcmp(getprogname(), "ScreenshotServicesService") == 0 &&
	    (strstr(info.dli_fname, "Photos") != NULL ||
	     strstr(info.dli_fname, "ScreenshotServices") != NULL)) {
		screenshot_install_diag_hooks();
	}
	if (!calls_bb_native_enabled() &&
	    (strcmp(getprogname(), "SpringBoard") == 0 || strcmp(getprogname(), "InCallService") == 0) &&
	    (strstr(info.dli_fname, "TelephonyUtilities") != NULL ||
	     strstr(info.dli_fname, "SpringBoardServices") != NULL ||
	     strstr(info.dli_fname, "SpringBoard") != NULL ||
	     strstr(info.dli_fname, "InCallService") != NULL)) {
		calls_prefer_fullscreen_incoming();
	}
}

static void
vm_cap_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;

	if (h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "ActivityKit") != NULL ||
	    strstr(info.dli_fname, "BoardServices") != NULL ||
	    strstr(info.dli_fname, "ChronoServices") != NULL) {
		vm_install_activity_hooks();
	}
	if (strstr(info.dli_fname, "VoiceMemos") != NULL ||
	    strstr(info.dli_fname, "AVFAudio") != NULL ||
	    strstr(info.dli_fname, "AudioToolbox") != NULL ||
	    strstr(info.dli_fname, "AVFCapture") != NULL) {
		unsigned n = vm_cap_rebind_image((const struct mach_header_64 *)h, slide);
		if (n > 0) {
			say("VoiceMemos: capture GOT rebound %u slot(s) in %s", n, info.dli_fname);
		}
	}
}

/* ---- cameracaptured: defer re-entrant AudioRemixSubscriber completion (iOS 26.6.2 VoiceMemos) ---- */

static int camcap_hooked;
static __thread int camcap_in_activate;
static uintptr_t (*camcap_orig_activate)(id, SEL);
static uintptr_t (*camcap_orig_handle)(id, SEL, uintptr_t);
static int camcap_arg_is_obj;
static char camcap_handle_enc[64];
static int camcap_defer_logs;

static uintptr_t
camcap_hook_activate(id self, SEL _cmd)
{
	camcap_in_activate++;
	uintptr_t r = camcap_orig_activate(self, _cmd);
	camcap_in_activate--;
	return r;
}

static uintptr_t
camcap_hook_handle(id self, SEL _cmd, uintptr_t arg)
{
	if (camcap_in_activate == 0) {
		return camcap_orig_handle(self, _cmd, arg);
	}
	if (__atomic_fetch_add(&camcap_defer_logs, 1, __ATOMIC_RELAXED) < 8) {
		say("cameracaptured: deferring re-entrant -[AudioRemixSubscriber handleReceiveCompletion:] (enc=%s)",
		    camcap_handle_enc);
	}
	__strong id strongSelf = self;
	__strong id strongArg = (camcap_arg_is_obj && arg != 0) ? (__bridge id)(void *)arg : nil;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		uintptr_t a = camcap_arg_is_obj ? (uintptr_t)(__bridge void *)strongArg : arg;
		camcap_orig_handle(strongSelf, _cmd, a);
	});
	return 0;
}

static void
camcap_try_install(void)
{
	if (__atomic_load_n(&camcap_hooked, __ATOMIC_ACQUIRE)) {
		return;
	}
	Class cls = objc_getClass("AudioRemixSubscriber");
	if (cls == Nil) {
		return;
	}
	if (__atomic_exchange_n(&camcap_hooked, 1, __ATOMIC_ACQ_REL)) {
		return;
	}
	SEL selAct = sel_registerName("activate");
	SEL selHandle = sel_registerName("handleReceiveCompletion:");
	Method mAct = class_getInstanceMethod(cls, selAct);
	Method mHandle = class_getInstanceMethod(cls, selHandle);
	const char *actEnc = mAct ? method_getTypeEncoding(mAct) : "none";
	const char *hEnc = mHandle ? method_getTypeEncoding(mHandle) : "none";
	snprintf(camcap_handle_enc, sizeof(camcap_handle_enc), "%s", hEnc ? hEnc : "none");
	if (mHandle != NULL) {
		char argType[32] = "";
		method_getArgumentType(mHandle, 2, argType, sizeof(argType));
		camcap_arg_is_obj = (argType[0] == '@') ? 1 : 0;
	}
	if (mAct != NULL && mHandle != NULL) {
		camcap_orig_activate = (uintptr_t (*)(id, SEL))method_setImplementation(mAct, (IMP)camcap_hook_activate);
		camcap_orig_handle = (uintptr_t (*)(id, SEL, uintptr_t))method_setImplementation(mHandle, (IMP)camcap_hook_handle);
	}
	say("cameracaptured: hooked AudioRemixSubscriber (act=%s, handle=%s, arg_obj=%d)",
	    actEnc ? actEnc : "none", camcap_handle_enc, camcap_arg_is_obj);
}

static void
camcap_image_added(const struct mach_header *mh, intptr_t slide)
{
	(void)mh;
	(void)slide;
	if (!__atomic_load_n(&camcap_hooked, __ATOMIC_ACQUIRE)) {
		camcap_try_install();
	}
}

static bool
calls_any_used(void)
{
	for (int i = 0; i < MAX_CALLS; i++) {
		if (calls[i].used) {
			return true;
		}
	}
	return false;
}

static void
calls_install_volume_sync(bool is_callservicesd, bool is_incall)
{
	static bool installed;
	if (installed) {
		return;
	}
	installed = true;
	[[NSNotificationCenter defaultCenter]
	    addObserverForName:@"AVSystemController_SystemVolumeDidChangeNotification"
	                object:nil
	                 queue:nil
	            usingBlock:^(NSNotification *note) {
		NSDictionary *info = note.userInfo;
		id cat_obj = info[@"AVSystemController_AudioCategoryNotificationParameter"];
		NSString *cat = [cat_obj isKindOfClass:[NSString class]] ? (NSString *)cat_obj : @"";
		bool phone_cat = [cat rangeOfString:@"PhoneCall" options:NSCaseInsensitiveSearch].location != NSNotFound ||
		    [cat rangeOfString:@"VoiceCommand" options:NSCaseInsensitiveSearch].location != NSNotFound;
		bool call_active = is_incall || (is_callservicesd && calls_any_used());
		if (!phone_cat && !call_active) {
			return;
		}
		id vol_obj = info[@"AVSystemController_AudioVolumeNotificationParameter"];
		if (![vol_obj respondsToSelector:@selector(floatValue)]) {
			return;
		}
		float vol = [vol_obj floatValue];
		if (!isfinite(vol)) {
			return;
		}
		if (vol < 0.0f) vol = 0.0f;
		if (vol > 1.0f) vol = 1.0f;
		int pct = (int)lrintf(vol * 100.0f);
		if (sysctlbyname("kern.hakios.voice_volume", NULL, NULL, &pct, sizeof(pct)) == 0) {
			say("voice volume sync: cat=%s vol=%.3f -> %d%%", cat.UTF8String ?: "-", vol, pct);
		}
	}];
}

__attribute__((constructor)) static void
calls_init(void)
{
	if (strcmp(getprogname(), "cameracaptured") == 0) {
		camcap_try_install();
		if (!__atomic_load_n(&camcap_hooked, __ATOMIC_ACQUIRE)) {
			_dyld_register_func_for_add_image(camcap_image_added);
		}
		return;
	}
	if (strcmp(getprogname(), "audiomxd") == 0) {
		install_exclaves_mg_hooks("audiomxd");
		return;
	}
	if (strcmp(getprogname(), "VoiceMemos") == 0) {
		install_exclaves_mg_hooks("VoiceMemos");
		calls_install_xpc_guard(true, true);
		_dyld_register_func_for_add_image(vm_cap_image_added);
		vm_install_activity_hooks();
		voicememos_install_hooks();
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			vm_install_activity_hooks();
			voicememos_install_hooks();
		});
		return;
	}
	if (strcmp(getprogname(), "ScreenshotServicesService") == 0) {
		pthread_t th;

		calls_install_xpc_guard(true, true);
		vm_install_activity_hooks();
		_dyld_register_func_for_add_image(calls_activity_image_added);
		screenshot_install_diag_hooks();
		say("ScreenshotServicesService loaded (sync-XPC guard + ActivityKit hooks + PHPhotoLibrary diag)");
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			phone_main_ticked = 1;
			vm_install_activity_hooks();
			screenshot_install_diag_hooks();
			say("ScreenshotServicesService main queue ticked at 1s!");
		});
		if (pthread_create(&th, NULL, watchdog_thread, (void *)"ScreenshotServicesService") == 0) {
			pthread_detach(th);
		}
		return;
	}
	if (strcmp(getprogname(), "assetsd") == 0) {
		calls_install_xpc_guard(true, false);
		say("assetsd loaded (sync-XPC guard active)");
		return;
	}
	if (strcmp(getprogname(), "liveactivitiesd") == 0) {
		calls_install_aps_bypass();
		calls_install_xpc_guard(false, false);
		say("liveactivitiesd loaded (apsd bypass + apsd-only sync-XPC guard active)");
		return;
	}
	if (strcmp(getprogname(), "SpringBoard") == 0) {
		bool bb_native = calls_bb_native_enabled();
		calls_install_xpc_guard(false, false);
		vm_install_activity_hooks();
		_dyld_register_func_for_add_image(calls_activity_image_added);
		if (!bb_native) {
			calls_enable_tu_capabilities();
			calls_prefer_fullscreen_incoming();
			calls_install_volume_sync(false, false);
		}
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			vm_install_activity_hooks();
			if (!bb_native) {
				calls_enable_tu_capabilities();
				calls_prefer_fullscreen_incoming();
			}
			sb_install_powerdown_hooks();
		});
		return;
	}
	if (calls_bb_native_enabled()) {
		return;
	}
	if (strcmp(getprogname(), "InCallService") == 0) {
		calls_install_xpc_guard(true, false);
		vm_install_activity_hooks();
		_dyld_register_func_for_add_image(calls_activity_image_added);
		ics_init();
		calls_prefer_fullscreen_incoming();
		calls_install_volume_sync(false, true);
		return;
	}
	if (strcmp(getprogname(), "MobilePhone") == 0) {
		pthread_t th;

		calls_install_xpc_guard(true, false);
		vm_install_activity_hooks();
		_dyld_register_func_for_add_image(calls_activity_image_added);
		say("MobilePhone loaded (installing main-queue heartbeat + TUCallCapabilities + 6s hang sampler)");
		calls_enable_tu_capabilities();
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			phone_main_ticked = 1;
			calls_enable_tu_capabilities();
			calls_dump_phone_state();
			say("MobilePhone main queue ticked at 1s!");
		});
		if (pthread_create(&th, NULL, watchdog_thread, (void *)"MobilePhone") == 0) {
			pthread_detach(th);
		}
		return;
	}

	if (strcmp(getprogname(), "callservicesd") != 0) {
		return;
	}
	calls_install_aps_bypass();
	calls_install_xpc_guard(false, false);
	calls_enable_tu_capabilities();
	calls_install_volume_sync(true, false);
	queue = dispatch_queue_create("hakios.calls", DISPATCH_QUEUE_SERIAL);
	{
		pthread_t th;
		if (pthread_create(&th, NULL, watchdog_thread, (void *)"callservicesd") == 0) {
			pthread_detach(th);
		}
	}
	_dyld_register_func_for_add_image(calls_image_added);
	try_hook_manager();
	if (manager_init_was != NULL) {
		return;
	}
	/* CallKit may not be mapped yet when dyld inserts us: try again for the first ten seconds */
	dispatch_source_t find = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
	__block int tries = 0;

	dispatch_source_set_timer(find, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), 50 * NSEC_PER_MSEC, 10 * NSEC_PER_MSEC);
	dispatch_source_set_event_handler(find, ^{
		try_hook_manager();
		if (manager_init_was != NULL || ++tries > 200) {
			dispatch_source_cancel(find);
		}
	});
	dispatch_resume(find);
}
