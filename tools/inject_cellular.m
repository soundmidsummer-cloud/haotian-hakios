/*
 * libhakios-cellular.dylib: makes the cellular settings of iOS visible and working on haotian, where the
 * baseband stack is this kernel's SM8750 modem driver (drivers/board/modem_sm8750.c) and not
 * Apple's CommCenter + AppleBaseband.
 *
 * iOS's Settings app (Preferences) builds its list from PreferencesUI.framework/Settings.plist.
 * The "Cellular" row there carries requiredCapabilities ["cellular-data"], and Preferences.framework
 * asks PSCapabilityManager about every such key:
 *     -capabilityBoolAnswer:   (BOOL)
 *     -capabilityAnswer:       (id / NSNumber)
 *     -hasCapabilities:        (NSArray of keys or dictionaries)
 * With no Apple modem in the device tree (MobileGestalt says nothing), those answers are NO and
 * the row is never shown. This library answers YES for "cellular-data" only (and only those keys:
 * every other key is handed to the original method), so Settings shows its own Cellular pane.
 *
 * The pane itself asks CoreTelephony (CommCenter, which does not run here) for the SIM's
 * subscription and status; without an answer it is empty. CoreTelephonyClient's proxies are
 * wrapped and those requests answered here: one subscription in slot 1, SIM present and good,
 * Ready. The pane's Cellular Data switch (PSCellularDataSettingsDetail, PSCellularDataSpecifier /
 * PSUICellularDataSpecifier, PSListController / PSSpecifier) is answered from the kernel's
 * kern.hakios.cellular_mode and its flips write that sysctl: bit 0 mobile data off, bit 1 airplane
 * mode (drivers/board/modem_sm8750.c stops / restarts the WDS data session, puts the modem in low
 * power for airplane mode). The kernel publishes its state as kern.hakios.cellular_* (sim, up,
 * registered, bars, dbm, radio, operator, data, mode, mode_applied).
 *
 * Everything it does is logged to /dev/console as "hakios-cell: ...".
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <net/if.h>
#include <sys/ioctl.h>
#include <sys/sockio.h>
#include <sys/socket.h>
#include <notify.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <ptrauth.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

static int cell_fd = -1;
static int cell_logs;

static void
cell_log(const char *format, ...)
{
	char line[512];
	int n;

	if (cell_fd < 0 || cell_logs > 12000) {
		return;
	}
	cell_logs++;
	n = snprintf(line, sizeof(line), "hakios-cell: %s[%d]: ", getprogname(), getpid());
	if (n < 0 || (size_t)n >= sizeof(line) - 2) {
		return;
	}
	va_list ap;

	va_start(ap, format);
	vsnprintf(line + n, sizeof(line) - (size_t)n - 2, format, ap);
	va_end(ap);
	size_t len = strlen(line);

	if (len == 0 || line[len - 1] != '\n') {
		line[len++] = '\n';
		line[len] = '\0';
	}
	if (write(cell_fd, line, len) < 0 && errno == EBADF) {
		int fd = open("/dev/console", O_WRONLY | O_NOCTTY);
		if (fd >= 0) {
			cell_fd = fd;
			(void)write(cell_fd, line, len);
		}
	}
}

/* ---- the rows: PSCapabilityManager ------------------------------------------------------------- */

/* The capabilities this phone has but MobileGestalt does not tell Settings. */
static const char *const cell_capabilities[] = {
	"cellular-data",
	"telephony",
	"CellularTelephonyCapability",
	"any-telephony",
	"HasBaseband",
	"AJFQheZDyUbvI6RmBMT9Cg", /* obfuscated HasBaseband */
	"Supports5G",
	"cellular-plan",
	"green-tea",
	"sms",
	"mms",
	"voip",
	"DeviceSupportsCellularData",
	"CellularData",
	"baseband",
};

static CFTypeRef (*orig_MGCopyAnswerWithError)(CFStringRef key, void *opts, int *error);
static CFTypeRef (*orig_MGCopyAnswer)(CFStringRef key, void *opts);
static bool (*orig_MGGetBoolAnswer)(CFStringRef key);

static NSMutableSet *mg_seen;
static int mg_log_count;
static BOOL mg_log_all;

static BOOL
mg_key_is_ours(CFStringRef key, char *buf, size_t cap)
{
	if (key == NULL || CFGetTypeID(key) != CFStringGetTypeID()) {
		return NO;
	}
	if (!CFStringGetCString(key, buf, (CFIndex)cap, kCFStringEncodingUTF8)) {
		buf[0] = '\0';
		return NO;
	}
	for (size_t i = 0; i < sizeof(cell_capabilities) / sizeof(cell_capabilities[0]); i++) {
		if (strcmp(buf, cell_capabilities[i]) == 0) {
			return YES;
		}
	}
	return NO;
}

static void
mg_note(const char *fn, const char *key, BOOL ours, CFTypeRef ans)
{
	if (!mg_log_all && !ours) {
		return;
	}
	if (key[0] == '\0' || mg_seen == nil) {
		return;
	}
	if (!ours && mg_log_count >= 180) {
		return;
	}
	@synchronized (mg_seen) {
		NSString *k = [NSString stringWithUTF8String:key];
		if (k == nil || [mg_seen containsObject:k]) {
			return;
		}
		[mg_seen addObject:k];
		mg_log_count++;
	}
	const char *val = "nil";
	if (ours) {
		val = "YES (ours)";
	} else if (ans == kCFBooleanTrue) {
		val = "TRUE";
	} else if (ans == kCFBooleanFalse) {
		val = "FALSE";
	} else if (ans != NULL) {
		val = "non-nil";
	}
	cell_log("MG %s(\"%s\") -> %s", fn, key, val);
}

static NSString *
baseband_version_string(void)
{
	char bb[128] = "";
	size_t blen = sizeof(bb) - 1;
	if (sysctlbyname("kern.hakios.cellular_baseband", bb, &blen, NULL, 0) == 0 && bb[0] != '\0') {
		BOOL clean = YES;
		for (size_t i = 0; bb[i] != '\0' && i < sizeof(bb) - 1; i++) {
			unsigned char c = (unsigned char)bb[i];
			if (c < 0x20 || c == 0x7f) {
				clean = NO;
				break;
			}
		}
		if (clean) {
			NSString *s = [NSString stringWithUTF8String:bb];
			if (s != nil && s.length > 0) {
				return s;
			}
		}
	}
	return nil;
}

static BOOL
mg_key_is_baseband_ver(const char *buf)
{
	return strcmp(buf, "BasebandVersion") == 0 ||
	    strcmp(buf, "BasebandFirmwareVersion") == 0 ||
	    strcmp(buf, "TKCGjYZ469LPAKBt0pYAfA") == 0 || /* obfuscated BasebandVersion */
	    strcmp(buf, "PQzmRjKVMistuIVsqs6QXA") == 0;   /* obfuscated BasebandFirmwareVersion */
}

static CFTypeRef
our_MGCopyAnswerWithError(CFStringRef key, void *opts, int *error)
{
	char buf[128];

	if (mg_key_is_ours(key, buf, sizeof(buf))) {
		if (error != NULL) {
			*error = 0;
		}
		mg_note("CopyWithError", buf, YES, kCFBooleanTrue);
		return kCFBooleanTrue;
	}
	CFTypeRef ans = orig_MGCopyAnswerWithError != NULL ? orig_MGCopyAnswerWithError(key, opts, error) : NULL;
	if (ans == NULL && mg_key_is_baseband_ver(buf)) {
		NSString *ver = baseband_version_string();
		if (ver != nil) {
			CFStringRef copy = CFStringCreateCopy(kCFAllocatorDefault, (CFStringRef)ver);
			if (copy != NULL) {
				if (error != NULL) {
					*error = 0;
				}
				mg_note("CopyWithError", buf, YES, copy);
				return copy;
			}
		}
	}
	mg_note("CopyWithError", buf, NO, ans);
	return ans;
}

static bool
our_MGGetBoolAnswer(CFStringRef key)
{
	char buf[128];

	if (mg_key_is_ours(key, buf, sizeof(buf))) {
		mg_note("GetBool", buf, YES, kCFBooleanTrue);
		return true;
	}
	bool yes = orig_MGGetBoolAnswer != NULL ? orig_MGGetBoolAnswer(key) : false;
	mg_note("GetBool", buf, NO, yes ? kCFBooleanTrue : kCFBooleanFalse);
	return yes;
}

static CFTypeRef
our_MGCopyAnswer(CFStringRef key, void *opts)
{
	char buf[128];

	if (mg_key_is_ours(key, buf, sizeof(buf))) {
		mg_note("Copy", buf, YES, kCFBooleanTrue);
		return kCFBooleanTrue;
	}
	CFTypeRef ans = orig_MGCopyAnswer != NULL ? orig_MGCopyAnswer(key, opts) : NULL;
	if (ans == NULL && mg_key_is_baseband_ver(buf)) {
		NSString *ver = baseband_version_string();
		if (ver != nil) {
			CFStringRef copy = CFStringCreateCopy(kCFAllocatorDefault, (CFStringRef)ver);
			if (copy != NULL) {
				mg_note("Copy", buf, YES, copy);
				return copy;
			}
		}
	}
	mg_note("Copy", buf, NO, ans);
	return ans;
}

/* Reject PC-relative instructions and control-flow instructions when relocating a 4-word prologue. */
static BOOL
mg_word_relocatable(uint32_t w)
{
	if ((w & 0x7c000000u) == 0x14000000u) return NO; /* b / bl */
	if ((w & 0xff000010u) == 0x54000000u) return NO; /* b.cond */
	if ((w & 0x7e000000u) == 0x34000000u) return NO; /* cbz / cbnz */
	if ((w & 0x7e000000u) == 0x36000000u) return NO; /* tbz / tbnz */
	if ((w & 0x1f000000u) == 0x10000000u) return NO; /* adr / adrp */
	if ((w & 0x3b000000u) == 0x18000000u) return NO; /* ldr (literal) */
	if ((w & 0xfe000000u) == 0xd6000000u) return NO; /* br / blr / ret / retaa / retab */
	return YES;
}

static BOOL
mg_probe_16(const char *name, BOOL need_reloc, uint64_t *where_out, uint32_t orig_out[4])
{
	void *at = dlsym(RTLD_DEFAULT, name);
	if (at == NULL) {
		cell_log("MG: %s missing", name);
		return NO;
	}
	uint64_t where = (uint64_t)(uintptr_t)ptrauth_strip(at, ptrauth_key_function_pointer);
	Dl_info d0 = { 0 }, d1 = { 0 };
	int ok0 = dladdr((const void *)(uintptr_t)where, &d0);
	int ok1 = dladdr((const void *)(uintptr_t)(where + 15), &d1);
	uint32_t w[4];
	memcpy(w, (const void *)(uintptr_t)where, sizeof(w));
	cell_log("MG: probe %s @%#llx w=[%08x %08x %08x %08x] sym=%s/%s", name,
	    (unsigned long long)where, w[0], w[1], w[2], w[3],
	    (ok0 && d0.dli_sname) ? d0.dli_sname : "?",
	    (ok1 && d1.dli_sname) ? d1.dli_sname : "?");
	void *s0 = ok0 && d0.dli_saddr != NULL ? ptrauth_strip(d0.dli_saddr, ptrauth_key_function_pointer) : NULL;
	void *s1 = ok1 && d1.dli_saddr != NULL ? ptrauth_strip(d1.dli_saddr, ptrauth_key_function_pointer) : NULL;
	if (!ok0 || !ok1 || s0 == NULL || s0 != (void *)(uintptr_t)where || s1 != s0) {
		cell_log("MG: %s < 16 bytes (overlaps next symbol %s), skipping patch", name,
		    (ok1 && d1.dli_sname) ? d1.dli_sname : "?");
		return NO;
	}
	if (need_reloc) {
		for (int i = 0; i < 4; i++) {
			if (!mg_word_relocatable(w[i])) {
				cell_log("MG: %s word[%d]=%08x not relocatable, skipping patch", name, i, w[i]);
				return NO;
			}
		}
	} else {
		for (int i = 0; i < 3; i++) {
			if ((w[i] & 0xfc000000u) == 0x14000000u || (w[i] & 0xfe000000u) == 0xd6000000u) {
				cell_log("MG: %s ends early at word[%d]=%08x, skipping patch", name, i, w[i]);
				return NO;
			}
		}
	}
	*where_out = where;
	memcpy(orig_out, w, sizeof(w));
	return YES;
}

static BOOL
mg_patch_jump16(const char *name, uint64_t where, uint64_t target)
{
	uint32_t words[4] = { 0x58000050u, 0xd61f0200u, (uint32_t)target, (uint32_t)(target >> 32) };
	vm_address_t page = (vm_address_t)(where & ~(uint64_t)(vm_page_size - 1));
	vm_size_t len = (vm_size_t)(((where + sizeof(words) + vm_page_size - 1) & ~(uint64_t)(vm_page_size - 1)) - page);
	if (vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
		cell_log("MG: %s vm_protect RW|COPY failed", name);
		return NO;
	}
	memcpy((void *)(uintptr_t)where, words, sizeof(words));
	vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_EXECUTE);
	sys_icache_invalidate((void *)(uintptr_t)where, sizeof(words));
	return YES;
}

static BOOL
mg_branch(const char *name, const void *to)
{
	uint64_t where = 0;
	uint32_t orig[4];
	if (!mg_probe_16(name, NO, &where, orig)) {
		return NO;
	}
	uint64_t target = (uint64_t)(uintptr_t)ptrauth_strip(to, ptrauth_key_function_pointer);
	return mg_patch_jump16(name, where, target);
}

static BOOL
mg_hook_trampoline(const char *name, const void *to, void **orig_fn_out)
{
	uint64_t where = 0;
	uint32_t orig[4];
	if (!mg_probe_16(name, YES, &where, orig)) {
		return NO;
	}
	vm_address_t tramp = 0;
	if (vm_allocate(mach_task_self(), &tramp, vm_page_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
		cell_log("MG: %s trampoline vm_allocate failed", name);
		return NO;
	}
	uint64_t resume = where + 16;
	uint32_t stub[8] = {
		orig[0], orig[1], orig[2], orig[3],
		0x58000050u, 0xd61f0200u, (uint32_t)resume, (uint32_t)(resume >> 32)
	};
	memcpy((void *)(uintptr_t)tramp, stub, sizeof(stub));
	if (vm_protect(mach_task_self(), tramp, vm_page_size, 0, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
		cell_log("MG: %s trampoline vm_protect RX failed", name);
		vm_deallocate(mach_task_self(), tramp, vm_page_size);
		return NO;
	}
	sys_icache_invalidate((void *)(uintptr_t)tramp, sizeof(stub));
	*orig_fn_out = ptrauth_sign_unauthenticated((void *)(uintptr_t)tramp, ptrauth_key_function_pointer, 0);
	uint64_t target = (uint64_t)(uintptr_t)ptrauth_strip(to, ptrauth_key_function_pointer);
	if (!mg_patch_jump16(name, where, target)) {
		*orig_fn_out = NULL;
		return NO;
	}
	return YES;
}

static CFStringRef
our_IDSCopyLocalDeviceUniqueID(void)
{
	static int told;
	if (!told++) {
		cell_log("IDS: IDSCopyLocalDeviceUniqueID() -> local UUID (unblocking identityservicesd)");
	}
	return (CFStringRef)CFRetain(CFSTR("00000000-0000-4000-8000-000000000001"));
}

static void
ids_noop(id self, SEL _cmd)
{
	static int told;
	if (told++ < 4) {
		cell_log("IDS: -[%s %s] bypassed (no identityservicesd deadlock)", object_getClassName(self), sel_getName(_cmd));
	}
}

static BOOL
ids_ret_no(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return NO;
}

static BOOL
ids_ret_no4(id self, SEL _cmd, BOOL a, id b, id c, unsigned int d)
{
	static int told;
	(void)a;
	(void)b;
	(void)c;
	(void)d;
	if (told++ < 4) {
		cell_log("IDS: -[%s %s] -> NO (bypassed)", object_getClassName(self), sel_getName(_cmd));
	}
	return NO;
}

static void
install_ids_unblock(void)
{
	static BOOL done_fn, done_cls;

	if (!done_fn) {
		void *sym = dlsym(RTLD_DEFAULT, "IDSCopyLocalDeviceUniqueID");
		if (sym != NULL && mg_branch("IDSCopyLocalDeviceUniqueID", (const void *)our_IDSCopyLocalDeviceUniqueID)) {
			done_fn = YES;
			cell_log("IDS: inline hook IDSCopyLocalDeviceUniqueID installed");
		}
	}
	if (!done_cls) {
		Class cls = objc_getClass("IDSDaemonController");
		if (cls != Nil) {
			done_cls = YES;
			Method m;
			if ((m = class_getInstanceMethod(cls, sel_registerName("blockUntilConnected"))) != NULL) {
				method_setImplementation(m, (IMP)ids_noop);
				cell_log("IDS: -[IDSDaemonController blockUntilConnected] bypassed");
			}
			if ((m = class_getInstanceMethod(cls, sel_registerName("_blockUntilSendQueueIsEmpty"))) != NULL) {
				method_setImplementation(m, (IMP)ids_noop);
				cell_log("IDS: -[IDSDaemonController _blockUntilSendQueueIsEmpty] bypassed");
			}
			if ((m = class_getInstanceMethod(cls, sel_registerName("connectToDaemonWithLaunch:services:commands:capabilities:"))) != NULL) {
				method_setImplementation(m, (IMP)ids_ret_no4);
				cell_log("IDS: -[IDSDaemonController connectToDaemonWithLaunch:...] bypassed");
			}
			if ((m = class_getInstanceMethod(cls, sel_registerName("connectToDaemon"))) != NULL) {
				method_setImplementation(m, (IMP)ids_ret_no);
				cell_log("IDS: -[IDSDaemonController connectToDaemon] bypassed");
			}
		}
	}
}

static void
install_mg_hooks(BOOL log_all)
{
	mg_log_all = log_all;
	mg_seen = [[NSMutableSet alloc] init];
	BOOL ok_err = mg_hook_trampoline("MGCopyAnswerWithError", (const void *)our_MGCopyAnswerWithError,
	    (void **)&orig_MGCopyAnswerWithError);
	BOOL ok_copy = mg_hook_trampoline("MGCopyAnswer", (const void *)our_MGCopyAnswer,
	    (void **)&orig_MGCopyAnswer);
	BOOL ok_bool = mg_hook_trampoline("MGGetBoolAnswer", (const void *)our_MGGetBoolAnswer,
	    (void **)&orig_MGGetBoolAnswer);
	cell_log("MG: trampoline hooks CopyWithError=%d Copy=%d GetBool=%d (log_all=%d)",
	    ok_err ? 1 : 0, ok_copy ? 1 : 0, ok_bool ? 1 : 0, log_all ? 1 : 0);
}

static BOOL
cell_ours(id key)
{
	if (![key isKindOfClass:[NSString class]]) {
		return NO;
	}
	const char *s = [(NSString *)key UTF8String];

	if (s == NULL) {
		return NO;
	}
	for (size_t i = 0; i < sizeof(cell_capabilities) / sizeof(cell_capabilities[0]); i++) {
		if (strcmp(s, cell_capabilities[i]) == 0) {
			return YES;
		}
	}
	return NO;
}

static NSMutableSet *cell_asked;

static void
cell_note(id key, const char *how, BOOL answer)
{
	if (![key isKindOfClass:[NSString class]]) {
		return;
	}
	@synchronized (cell_asked) {
		if ([cell_asked containsObject:key]) {
			return;
		}
		[cell_asked addObject:key];
	}
	cell_log("capability %s %s -> %s%s", [(NSString *)key UTF8String], how, answer ? "YES" : "NO",
	    cell_ours(key) ? " (ours)" : "");
}

static BOOL (*orig_bool_answer)(id, SEL, id);
static id (*orig_answer)(id, SEL, id);
static BOOL (*orig_has_caps)(id, SEL, id);

static BOOL
cell_bool_answer(id self, SEL cmd, id key)
{
	if (cell_ours(key)) {
		cell_note(key, "bool", YES);
		return YES;
	}
	BOOL answer = orig_bool_answer != NULL ? orig_bool_answer(self, cmd, key) : NO;

	cell_note(key, "bool", answer);
	return answer;
}

static id
cell_answer(id self, SEL cmd, id key)
{
	if (cell_ours(key)) {
		cell_note(key, "answer", YES);
		return [NSNumber numberWithBool:YES];
	}
	id answer = orig_answer != NULL ? orig_answer(self, cmd, key) : nil;
	BOOL yes = answer != nil && (![answer respondsToSelector:@selector(boolValue)] || [answer boolValue]);

	cell_note(key, "answer", yes);
	return answer;
}

static BOOL
cell_has_caps(id self, SEL cmd, id caps)
{
	if (![caps isKindOfClass:[NSArray class]]) {
		return orig_has_caps != NULL ? orig_has_caps(self, cmd, caps) : NO;
	}
	NSMutableArray *rest = [NSMutableArray array];
	BOOL dropped = NO;

	for (id c in (NSArray *)caps) {
		if (cell_ours(c)) {
			dropped = YES;
		} else {
			[rest addObject:c];
		}
	}
	if (!dropped) {
		return orig_has_caps != NULL ? orig_has_caps(self, cmd, caps) : NO;
	}
	BOOL answer = rest.count == 0 ? YES : (orig_has_caps != NULL ? orig_has_caps(self, cmd, rest) : NO);

	cell_log("hasCapabilities: %s -> %s", [[caps description] UTF8String], answer ? "YES" : "NO");
	return answer;
}

/* Hook an instance method: only when the method exists and its type encoding is the expected one. */
static void
cell_hook(Class cls, const char *name, const char *want, IMP mine, IMP *orig)
{
	if (cls == Nil) {
		return;
	}
	SEL sel = sel_registerName(name);
	Method m = class_getInstanceMethod(cls, sel);
	const char *types = m != NULL ? method_getTypeEncoding(m) : NULL;

	if (m == NULL) {
		cell_log("-[%s %s] missing", class_getName(cls), name);
		return;
	}
	if (types == NULL || strcmp(types, want) != 0) {
		cell_log("-[%s %s] is %s, not %s: left alone", class_getName(cls), name, types != NULL ? types : "?", want);
		return;
	}
	if (orig != NULL) {
		*orig = method_getImplementation(m);
	}
	class_replaceMethod(cls, sel, mine, types);
	cell_log("-[%s %s] hooked (%s)", class_getName(cls), name, types);
}

/* Hook a class method (the method lives on the metaclass). */
static void
cell_hook_meta(Class cls, const char *name, const char *want, IMP mine, IMP *orig)
{
	if (cls == Nil) {
		return;
	}
	SEL sel = sel_registerName(name);
	Method m = class_getInstanceMethod(object_getClass(cls), sel);
	const char *types = m != NULL ? method_getTypeEncoding(m) : NULL;

	if (m == NULL) {
		cell_log("+[%s %s] missing", class_getName(cls), name);
		return;
	}
	if (types == NULL || strcmp(types, want) != 0) {
		cell_log("+[%s %s] is %s, not %s: left alone", class_getName(cls), name, types != NULL ? types : "?", want);
		return;
	}
	if (orig != NULL) {
		*orig = method_getImplementation(m);
	}
	class_replaceMethod(object_getClass(cls), sel, mine, types);
	cell_log("+[%s %s] hooked (%s)", class_getName(cls), name, types);
}

/* ---- kern.hakios.cellular_mode: the cellular data switch --------------------------------------- */

#define MODE_DATA_OFF   1
#define MODE_AIRPLANE   2

static int
kernel_int(const char *name)
{
	int v = 0;
	size_t n = sizeof(v);

	return sysctlbyname(name, &v, &n, NULL, 0) == 0 ? v : 0;
}

static int
kernel_mode(void)
{
	return kernel_int("kern.hakios.cellular_mode");
}

/* What the Cellular Data switches show: the setting (on unless mobile data was turned off or airplane mode is on). */
static BOOL
data_switch_on(void)
{
	int mask = kernel_int("kern.hakios.cellular_sim_mask");
	int present = (kernel_int("kern.hakios.cellular_sim1") > 0 ? 1 : 0) |
	    (kernel_int("kern.hakios.cellular_sim2") > 0 ? 2 : 0);
	return (mask & present) && (kernel_mode() & (MODE_DATA_OFF | MODE_AIRPLANE)) == 0;
}

static void
data_switch_set(BOOL on, const char *how)
{
	int was = kernel_mode();
	int now = on ? (was & ~MODE_DATA_OFF) : (was | MODE_DATA_OFF);

	if (now == was) {
		cell_log("%s: cellular_mode stays %d", how, was);
		return;
	}
	if (sysctlbyname("kern.hakios.cellular_mode", NULL, NULL, &now, sizeof(now)) != 0) {
		cell_log("%s: cellular_mode %d -> %d NOT SET (%s)", how, was, now, strerror(errno));
	} else {
		notify_post("com.hakios.cellular.prefs.changed");
		cell_log("%s: cellular_mode %d -> %d (mobile data %s, airplane mode %s)", how, was, now,
		    (now & MODE_DATA_OFF) ? "off" : "on", (now & MODE_AIRPLANE) ? "on" : "off");
	}
}

/* ---- a stand-in for CommCenter inside CoreTelephonyClient --------------------------------------- */

static id the_context;       /* CTXPCServiceSubscriptionContext, slot 1 */
static id the_context2;      /* CTXPCServiceSubscriptionContext, slot 2 */
static id the_info;          /* CTXPCServiceSubscriptionInfo holding slot 1 (+ slot 2) */
static id the_active;        /* CTXPCContexts holding slot 1 (+ slot 2) */
static NSMutableSet *ct_seen;
static BOOL ct_hooked;

static BOOL
has_sim2(void)
{
	return kernel_int("kern.hakios.cellular_sim2") >= 1;
}

static void
kvc_try(id obj, NSString *key, id value)
{
	@try {
		[obj setValue:value forKey:key];
	} @catch (NSException *e) {
		cell_log("  %s.%s: %s", object_getClassName(obj), key.UTF8String, e.name.UTF8String);
	}
}

static void
set_typed(id obj, const char *ivar_name, NSString *key, id value)
{
	Ivar iv = class_getInstanceVariable(object_getClass(obj), ivar_name);
	const char *type = iv != NULL ? ivar_getTypeEncoding(iv) : NULL;
	const char *want = [value isKindOfClass:[NSUUID class]] ? "NSUUID" : [value isKindOfClass:[NSArray class]] ? "NSArray" :
	    object_getClassName(value);

	if (type == NULL || strstr(type, want) == NULL) {
		cell_log("  %s.%s is %s, not %s: left out", object_getClassName(obj), ivar_name, type ?: "missing", want);
		return;
	}
	kvc_try(obj, key, value);
}

static BOOL pref_is_zh(void);
static void notify_cell_controllers(void);
static NSString *spec_id_str(id sp);
static NSString *spec_name_str(id sp);
static long spec_cell_type(id sp);
static int slot_from_plan_ref(id ref);
static BOOL g_sim_enabled[2] = { YES, YES };
static int g_data_slot = 1;  /* 1 = Primary, 2 = Secondary */
static int g_voice_slot = 1; /* 1 = Primary, 2 = Secondary */
/* Attach the slot to each row. Both carriers can have the same display name. */
static char plan_slot_key;
static int known_plan_slot(id obj);
static BOOL g_roaming_on;
static BOOL g_low_data_on;

#define HAKIOS_CELL_PREFS_PATH "/tmp/hakios-cellular-prefs.dat"
#define HAKIOS_CELL_PREFS_NOTIFY "com.hakios.cellular.prefs.changed"

static void
prefs_load(void)
{
	int fd = open(HAKIOS_CELL_PREFS_PATH, O_RDONLY);
	if (fd < 0) {
		return;
	}
	char buf[128];
	ssize_t n = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (n <= 0) {
		return;
	}
	buf[n] = '\0';
	int ds = 1, vs = 1, s1 = 1, s2 = 1, rm = 0, ld = 0;
	if (sscanf(buf, "data=%d voice=%d s1=%d s2=%d roam=%d low=%d",
	    &ds, &vs, &s1, &s2, &rm, &ld) == 6) {
		g_data_slot = (ds == 2) ? 2 : 1;
		g_voice_slot = (vs == 2) ? 2 : 1;
		g_sim_enabled[0] = (s1 != 0);
		g_sim_enabled[1] = (s2 != 0);
		g_roaming_on = (rm != 0);
		g_low_data_on = (ld != 0);
	}
}

static void
normalize_defaults(void)
{
	if (g_sim_enabled[0] && (!has_sim2() || !g_sim_enabled[1])) {
		g_data_slot = g_voice_slot = 1;
	} else if (!g_sim_enabled[0] && has_sim2() && g_sim_enabled[1]) {
		g_data_slot = g_voice_slot = 2;
	}
}

static void
prefs_save(void)
{
	normalize_defaults();
	char buf[128];
	int len = snprintf(buf, sizeof(buf), "data=%d voice=%d s1=%d s2=%d roam=%d low=%d\n",
	    g_data_slot == 2 ? 2 : 1,
	    g_voice_slot == 2 ? 2 : 1,
	    g_sim_enabled[0] ? 1 : 0,
	    g_sim_enabled[1] ? 1 : 0,
	    g_roaming_on ? 1 : 0,
	    g_low_data_on ? 1 : 0);
	if (len <= 0 || (size_t)len >= sizeof(buf)) {
		return;
	}
	int fd = open(HAKIOS_CELL_PREFS_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0666);
	if (fd < 0) {
		return;
	}
	(void)fchmod(fd, 0666);
	(void)write(fd, buf, (size_t)len);
	close(fd);
	notify_post(HAKIOS_CELL_PREFS_NOTIFY);
}

static void make_subscription(void);
static void set_data_slot(int slot, const char *how);
static void set_voice_slot(int slot, const char *how);

static void
sync_dsds_sysctls(const char *how)
{
	int mask = (g_sim_enabled[0] ? 1 : 0) | ((has_sim2() && g_sim_enabled[1]) ? 2 : 0);
	int dslot = (g_data_slot == 2 && has_sim2()) ? 2 : 1;
	int vslot = (g_voice_slot == 2 && has_sim2()) ? 2 : 1;
	int r1 = sysctlbyname("kern.hakios.cellular_sim_mask", NULL, NULL, &mask, sizeof(mask));
	int r2 = sysctlbyname("kern.hakios.cellular_data_slot", NULL, NULL, &dslot, sizeof(dslot));
	int r3 = sysctlbyname("kern.hakios.cellular_voice_slot", NULL, NULL, &vslot, sizeof(vslot));
	cell_log("dsds sysctl sync (%s): mask=%#x(rc=%d) data=%d(rc=%d) voice=%d(rc=%d)",
	    how ?: "?", mask, r1 == 0 ? 0 : errno, dslot, r2 == 0 ? 0 : errno, vslot, r3 == 0 ? 0 : errno);
}

static id
context_for_slot(int slot)
{
	make_subscription();
	return (slot == 2 && the_context2 != nil) ? the_context2 : the_context;
}

static void
set_plan_bool_ivar(id item, const char *ivar_name, BOOL val)
{
	if (item == nil) {
		return;
	}
	Ivar iv = class_getInstanceVariable(object_getClass(item), ivar_name);
	if (iv != NULL) {
		const char *enc = ivar_getTypeEncoding(iv);
		if (enc != NULL && (enc[0] == 'B' || enc[0] == 'c')) {
			*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = val;
		}
	}
}

static int
slot_from_any(id obj)
{
	if (obj == nil) {
		return 1;
	}
	if (the_context2 != nil && obj == the_context2) {
		return 2;
	}
	if ([obj respondsToSelector:@selector(slotID)]) {
		long sid = ((long (*)(id, SEL))objc_msgSend)(obj, @selector(slotID));
		if (sid == 2) return 2;
		if (sid == 1) return 1;
	}
	return slot_from_plan_ref(obj);
}

static void
set_plan_selected_ivar(id item, BOOL on)
{
	if (item == nil) {
		return;
	}
	Ivar iv = class_getInstanceVariable(object_getClass(item), "_isSelectedOverride");
	if (iv != NULL) {
		const char *enc = ivar_getTypeEncoding(iv);
		if (enc != NULL && enc[0] == '@') {
			id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
			id val_n = on ? @YES : @NO;
			if (*optr != val_n) {
				[*optr release];
				*optr = [val_n retain];
			}
		}
	}
}

static NSArray *
enabled_subscriptions(id first, id second)
{
	NSMutableArray *items = [NSMutableArray arrayWithCapacity:2];
	if (first && g_sim_enabled[0] && kernel_int("kern.hakios.cellular_sim1") > 0) [items addObject:first];
	if (second && g_sim_enabled[1] && has_sim2()) [items addObject:second];
	return [NSArray arrayWithArray:items];
}

static void
make_active_contexts(void)
{
	Class cx = objc_getClass("CTXPCContexts"), ci = objc_getClass("CTXPCContextInfo");
	SEL init3 = sel_registerName("initWithUUID:andAccountID:andSlot:");
	BOOL zh = pref_is_zh();
	NSString *p_lbl = zh ? @"主号" : @"Primary";
	NSString *s_lbl = zh ? @"副号" : @"Secondary";

	if (the_active != nil || cx == Nil || ci == Nil || the_context == nil) {
		return;
	}
	id uuid1 = [the_context respondsToSelector:@selector(uuid)] ? [the_context performSelector:@selector(uuid)] : nil;
	if (![uuid1 isKindOfClass:[NSUUID class]] || ![ci instancesRespondToSelector:init3]) {
		cell_log("active contexts: no UUID or no initializer: not answered");
		return;
	}
	id info1 = [((id (*)(id, SEL, id, id, long))objc_msgSend)([ci alloc], init3, uuid1, @"hakios-sim-1", 1) autorelease];
	if (info1 == nil) {
		return;
	}
	if ([info1 respondsToSelector:@selector(setLabelID:)]) {
		kvc_try(info1, @"labelID", @"hakios-sim-1");
	}
	if ([info1 respondsToSelector:@selector(setLabel:)]) {
		kvc_try(info1, @"label", p_lbl);
	}
	id info2 = nil;
	if (the_context2 != nil) {
		id uuid2 = [the_context2 respondsToSelector:@selector(uuid)] ? [the_context2 performSelector:@selector(uuid)] : nil;
		if ([uuid2 isKindOfClass:[NSUUID class]]) {
			info2 = [((id (*)(id, SEL, id, id, long))objc_msgSend)([ci alloc], init3, uuid2, @"hakios-sim-2", 2) autorelease];
			if (info2 != nil) {
				if ([info2 respondsToSelector:@selector(setLabelID:)]) {
					kvc_try(info2, @"labelID", @"hakios-sim-2");
				}
				if ([info2 respondsToSelector:@selector(setLabel:)]) {
					kvc_try(info2, @"label", s_lbl);
				}
			}
		}
	}
	NSArray *arr = kernel_int("kern.hakios.cellular_sim1") > 0 ?
	    (info2 ? @[ info1, info2 ] : @[ info1 ]) : (info2 ? @[ info2 ] : @[]);
	id v_ctx = context_for_slot(g_voice_slot);
	id d_ctx = context_for_slot(g_data_slot);
	id v_uuid = (v_ctx != nil && [v_ctx respondsToSelector:@selector(uuid)]) ? [v_ctx performSelector:@selector(uuid)] : uuid1;
	id d_uuid = (d_ctx != nil && [d_ctx respondsToSelector:@selector(uuid)]) ? [d_ctx performSelector:@selector(uuid)] : uuid1;
	the_active = [[cx alloc] init];
	set_typed(the_active, "_subscriptions", @"subscriptions", enabled_subscriptions(info1, info2));
	set_typed(the_active, "_existingUserSubscriptions", @"existingUserSubscriptions", arr);
	set_typed(the_active, "_voicePreferred", @"voicePreferred", v_uuid ?: uuid1);
	set_typed(the_active, "_dataPreferred", @"dataPreferred", d_uuid ?: uuid1);
	cell_log("active contexts: made (%lu slot(s), data=%d voice=%d)",
	    (unsigned long)arr.count, g_data_slot, g_voice_slot);
}

static void
make_subscription(void)
{
	Class ctx_cls = objc_getClass("CTXPCServiceSubscriptionContext");
	Class info_cls = objc_getClass("CTXPCServiceSubscriptionInfo");

	if (ctx_cls == Nil || info_cls == Nil) {
		return;
	}
	static BOOL prefs_inited;
	if (!prefs_inited) {
		prefs_inited = YES;
		prefs_load();
	}
	int uim1 = kernel_int("kern.hakios.cellular_sim1");
	int uim2 = kernel_int("kern.hakios.cellular_sim2");
	BOOL want_sim2 = uim2 > 0;
	static int prior1 = -1, prior2 = -1;
	if (prior1 != uim1 || prior2 != uim2) {
		[the_context release]; the_context = nil;
		[the_context2 release]; the_context2 = nil;
		[the_info release]; the_info = nil;
		[the_active release]; the_active = nil;
		prior1 = uim1;
		prior2 = uim2;
	}
	if (want_sim2 && uim1 <= 0) {
		g_data_slot = g_voice_slot = 2;
	} else if (!want_sim2) {
		g_data_slot = 1;
		g_voice_slot = 1;
	}
	if (the_info != nil && (the_context2 != nil || !want_sim2)) {
		return;
	}
	if (![ctx_cls respondsToSelector:@selector(contextWithSlot:)]) {
		cell_log("no +[CTXPCServiceSubscriptionContext contextWithSlot:]");
		return;
	}
	if (the_context == nil) {
		the_context = [((id (*)(id, SEL, long))objc_msgSend)(ctx_cls, @selector(contextWithSlot:), 1) retain];
		if ([the_context respondsToSelector:@selector(setIsSimPresent:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context, @selector(setIsSimPresent:), uim1 > 0);
		}
		if ([the_context respondsToSelector:@selector(setIsSimGood:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context, @selector(setIsSimGood:), uim1 == 2);
		}
		if ([the_context respondsToSelector:@selector(setLabelID:)]) {
			kvc_try(the_context, @"labelID", @"hakios-sim-1");
		}
		if ([the_context respondsToSelector:@selector(setUserDataPreferred:)]) {
			kvc_try(the_context, @"userDataPreferred", @(g_data_slot == 1));
		}
		if ([the_context respondsToSelector:@selector(setUserDefaultVoice:)]) {
			kvc_try(the_context, @"userDefaultVoice", @(g_voice_slot == 1));
		}
		if ([the_context respondsToSelector:@selector(setLabel:)]) {
			kvc_try(the_context, @"label", pref_is_zh() ? @"主号" : @"Primary");
		}
	}
	if (the_context2 == nil && want_sim2) {
		the_context2 = [((id (*)(id, SEL, long))objc_msgSend)(ctx_cls, @selector(contextWithSlot:), 2) retain];
		if (the_context2 != nil) {
			if ([the_context2 respondsToSelector:@selector(setIsSimPresent:)]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(the_context2, @selector(setIsSimPresent:), YES);
			}
			if ([the_context2 respondsToSelector:@selector(setIsSimGood:)]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(the_context2, @selector(setIsSimGood:), uim2 == 2);
			}
			if ([the_context2 respondsToSelector:@selector(setLabelID:)]) {
				kvc_try(the_context2, @"labelID", @"hakios-sim-2");
			}
			if ([the_context2 respondsToSelector:@selector(setUserDataPreferred:)]) {
				kvc_try(the_context2, @"userDataPreferred", @(g_data_slot == 2));
			}
			if ([the_context2 respondsToSelector:@selector(setUserDefaultVoice:)]) {
				kvc_try(the_context2, @"userDefaultVoice", @(g_voice_slot == 2));
			}
			if ([the_context2 respondsToSelector:@selector(setLabel:)]) {
				kvc_try(the_context2, @"label", pref_is_zh() ? @"副号" : @"Secondary");
			}
		}
	}
	if (!the_context || (want_sim2 && !the_context2)) return;
	NSArray *subs = uim1 > 0 ? (the_context2 ? @[ the_context, the_context2 ] : @[ the_context ])
	    : (the_context2 ? @[ the_context2 ] : @[]);
	[the_info release];
	the_info = [[info_cls alloc] init];
	kvc_try(the_info, @"subscriptions", subs);
	kvc_try(the_info, @"subscriptionsInUse", enabled_subscriptions(the_context, the_context2));
	kvc_try(the_info, @"subscriptionsValid", subs);
	[the_active release];
	the_active = nil;
	cell_log("subscription: %lu slot(s) context and info made (sim2=%d)", (unsigned long)subs.count, want_sim2 ? 1 : 0);
	make_active_contexts();
}

/* The last argument is a completion block taking (value, NSError *): call it with (value, nil). */
static BOOL
answer_with(NSInvocation *inv, id value, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (value == nil || last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(id, id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(value, nil);
	} else {
		void (^later)(id, id) = [done copy];
		id kept = [value retain];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(kept, nil);
			[later release];
			[kept release];
		});
	}
	return YES;
}

/* Answer a 3-arg completion block taking (BOOL, id, NSError *). */
static BOOL
answer_bool_obj_err(NSInvocation *inv, BOOL flag, id value, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(BOOL, id, id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(flag, value, nil);
	} else {
		void (^later)(BOOL, id, id) = [done copy];
		id kept = [value retain];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(flag, kept, nil);
			[later release];
			[kept release];
		});
	}
	return YES;
}

/* Answer a 1-arg completion block taking (BOOL). */
static BOOL
answer_bool(NSInvocation *inv, BOOL flag, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(BOOL) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(flag);
	} else {
		void (^later)(BOOL) = [done copy];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(flag);
			[later release];
		});
	}
	return YES;
}

/* Answer a 2-arg completion block taking (BOOL, NSError *). */
static BOOL
answer_bool_err(NSInvocation *inv, BOOL flag, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(BOOL, id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(flag, nil);
	} else {
		void (^later)(BOOL, id) = [done copy];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(flag, nil);
			[later release];
		});
	}
	return YES;
}

/* Answer a 3-arg completion block taking (BOOL, BOOL, NSError *). */
static BOOL
answer_bool_bool_err(NSInvocation *inv, BOOL a, BOOL b, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(BOOL, BOOL, id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(a, b, nil);
	} else {
		void (^later)(BOOL, BOOL, id) = [done copy];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(a, b, nil);
			[later release];
		});
	}
	return YES;
}

/* Answer a 1-arg completion block taking (NSError *). */
static BOOL
answer_only_err(NSInvocation *inv, NSError *err, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(err);
	} else {
		void (^later)(id) = [done copy];
		NSError *kept = [err retain];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(kept);
			[later release];
			[kept release];
		});
	}
	return YES;
}

static id the_data_status;

/* Complete a 2-arg completion block (value, NSError *) with an explicit error so sync callers never deadlock. */
static BOOL
answer_err(NSInvocation *inv, NSError *err, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;

	if (last < 2 || strncmp([sig getArgumentTypeAtIndex:last], "@?", 2) != 0) {
		return NO;
	}
	void (^done)(id, id) = nil;
	[inv getArgument:&done atIndex:(NSInteger)last];
	if (done == nil) {
		return YES;
	}
	if (sync) {
		done(nil, err);
	} else {
		void (^later)(id, id) = [done copy];
		NSError *kept = [err retain];
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			later(nil, kept);
			[later release];
			[kept release];
		});
	}
	return YES;
}

static NSString *
valid_operator_name_for_slot(int slot)
{
	static NSString *s_cached_op[2];
	int idx = (slot == 2) ? 1 : 0;
	const char *op_key = (slot == 2) ? "kern.hakios.cellular_operator2" : "kern.hakios.cellular_operator";
	const char *reg_key = (slot == 2) ? "kern.hakios.cellular_registered2" : "kern.hakios.cellular_registered";
	char op[64] = "";
	size_t on = sizeof(op) - 1;
	if (sysctlbyname(op_key, op, &on, NULL, 0) == 0 && op[0] != '\0') {
		BOOL clean = YES;
		for (size_t i = 0; op[i] != '\0' && i < sizeof(op) - 1; i++) {
			unsigned char c = (unsigned char)op[i];
			if (c < 0x20 || c == 0x7f) {
				clean = NO;
				break;
			}
		}
		if (clean) {
			NSString *s = [NSString stringWithUTF8String:op];
			if (s != nil && s.length >= 2) {
				if (![s_cached_op[idx] isEqualToString:s]) {
					[s_cached_op[idx] release];
					s_cached_op[idx] = [s copy];
				}
				return s;
			}
		}
	}
	if (s_cached_op[idx] != nil && s_cached_op[idx].length >= 2) {
		return s_cached_op[idx];
	}
	if (kernel_int(reg_key) > 0) {
		return pref_is_zh() ? @"运营商" : @"Carrier";
	}
	return (slot == 2) ? (pref_is_zh() ? @"副号" : @"Secondary") :
	    (pref_is_zh() ? @"无服务" : @"No Service");
}

static NSString *
valid_operator_name(void)
{
	return valid_operator_name_for_slot(1);
}

static void
derive_mcc_mnc(NSString **mcc_out, NSString **mnc_out)
{
	char mcc_buf[16] = "", mnc_buf[16] = "";
	size_t mn = sizeof(mcc_buf) - 1;
	NSString *mcc = nil, *mnc = nil;
	if (sysctlbyname("kern.hakios.cellular_mcc", mcc_buf, &mn, NULL, 0) == 0 && mcc_buf[0] != '\0') {
		mcc = [NSString stringWithUTF8String:mcc_buf];
	}
	mn = sizeof(mnc_buf) - 1;
	if (sysctlbyname("kern.hakios.cellular_mnc", mnc_buf, &mn, NULL, 0) == 0 && mnc_buf[0] != '\0') {
		mnc = [NSString stringWithUTF8String:mnc_buf];
	}
	if (mcc == nil) mcc = @"";
	if (mnc == nil) mnc = @"";
	if (mcc_out != NULL) *mcc_out = mcc;
	if (mnc_out != NULL) *mnc_out = mnc;
}

static NSString *
sim_status_for_slot(long slot)
{
	int p = kernel_int(slot == 2 ? "kern.hakios.cellular_sim2" : "kern.hakios.cellular_sim1");
	if (p < 1) return @"kCTSIMSupportSIMStatusNotInserted";
	if (!g_sim_enabled[slot == 2 ? 1 : 0]) return @"kCTSIMSupportSIMStatusNotReady";
	return p >= 2 ? @"kCTSIMSupportSIMStatusReady" : @"kCTSIMSupportSIMStatusNotReady";
}

static int
data_line(void)
{
	int slot = kernel_int("kern.hakios.cellular_data_slot");
	return slot == 2 ? 2 : 1;
}

static BOOL
line_registered(int slot)
{
	if (slot != 1 && slot != 2) return NO;
	int mask = kernel_int("kern.hakios.cellular_sim_mask");
	if (!(mask & (1 << (slot - 1))) || (kernel_mode() & MODE_AIRPLANE)) return NO;
	if (slot == 2 && kernel_int("kern.hakios.cellular_registered2") > 0) return YES;
	return kernel_int("kern.hakios.cellular_nas_slot") == slot && kernel_int("kern.hakios.cellular_registered") > 0;
}

static NSString *
registration_status_string(int slot)
{
	if (!line_registered(slot)) {
		return @"kCTRegistrationStatusNotRegistered";
	}
	return @"kCTRegistrationStatusRegisteredHome";
}

static int
data_status_radio_code(void)
{
	int slot = data_line();
	int r = slot == 2 ? kernel_int("kern.hakios.cellular_radio2") : 0;
	if (!r && kernel_int("kern.hakios.cellular_nas_slot") == slot)
		r = kernel_int("kern.hakios.cellular_radio");
	return (r == 12) ? 10 : (r == 8) ? 7 : (r == 5) ? 4 : 0;
}

static id
make_string_xpc_resp(Class rc, NSString *val)
{
	if (rc == Nil || val == nil) {
		return nil;
	}
	id obj = nil;
	@try {
		static const char *const inits[] = {
			"initWithResult:", "initWithMcc:", "initWithStatus:",
			"initWithSimStatus:", "initWithSIMStatus:", "initWithString:",
		};
		for (size_t i = 0; i < sizeof(inits) / sizeof(inits[0]); i++) {
			SEL s = sel_registerName(inits[i]);
			if ([rc instancesRespondToSelector:s]) {
				obj = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], s, val) autorelease];
				if (obj != nil) return obj;
			}
		}
		SEL initDict = sel_registerName("initWithMessageBody:");
		if ([rc instancesRespondToSelector:initDict]) {
			NSDictionary *body = @{
				@"kCTSimStatus": val,
				@"simStatus": val,
				@"status": val,
				@"result": val,
			};
			obj = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], initDict, body) autorelease];
			if (obj != nil) return obj;
		}
		obj = [[[rc alloc] init] autorelease];
		if (obj != nil) {
			if ([obj respondsToSelector:sel_registerName("setStatus:")]) kvc_try(obj, @"status", val);
			if ([obj respondsToSelector:sel_registerName("setSimStatus:")]) kvc_try(obj, @"simStatus", val);
			if ([obj respondsToSelector:sel_registerName("setResult:")]) kvc_try(obj, @"result", val);
		}
	} @catch (NSException *e) {
		cell_log("CommCenter build %s exception: %s", class_getName(rc), e.name.UTF8String);
		obj = nil;
	}
	return obj;
}

/* Build a CoreTelephony CTXPCResponseMessage subclass for known sendRequest: classes, or nil on unknown.
 * Uses direct objc_getClass() lookups (never objc_copyClassList(), which stalls Preferences/imagent 20-60s). */
static id
build_xpc_response(id req, const char *rcls)
{
	(void)req;
	if (strcmp(rcls, "CTXPCSimStatusRequest") == 0) {
		Class rc = objc_getClass("CTXPCSimCommonResultResponse") ?:
		    objc_getClass("CTXPCResponseMessage");
		long slot = 1;
		if (req != nil && [req respondsToSelector:@selector(context)]) {
			slot = slot_from_any([req performSelector:@selector(context)]);
		}
		id obj = make_string_xpc_resp(rc, sim_status_for_slot(slot));
		if (obj != nil) {
			return obj;
		}
	} else if (strcmp(rcls, "CTXPCMobileSubscriberCountryCodeRequest") == 0) {
		Class rc = objc_getClass("CTXPCGetMobileCountryCodeResponse") ?:
		    objc_getClass("CTXPCSimCommonResultResponse") ?:
		    objc_getClass("CTXPCResponseMessage");
		NSString *mcc = nil;
		derive_mcc_mnc(&mcc, NULL);
		id obj = make_string_xpc_resp(rc, mcc);
		if (obj != nil) {
			return obj;
		}
	} else if (strstr(rcls, "CellularData") != NULL || strstr(rcls, "DataStatus") != NULL) {
		static int xpc_cd_logs;
		if (xpc_cd_logs++ < 6) {
			cell_log("CommCenter XPC data req=%s (unhandled; inspect class)", rcls);
		}
	} else if (strcmp(rcls, "CTXPCMobileEquipmentInfoRequest") == 0) {
		@try {
			Class resp_cls = objc_getClass("CTXPCMobileEquipmentInfoResponse");
			Class list_cls = objc_getClass("CTMobileEquipmentInfoList");
			Class info_cls = objc_getClass("CTMobileEquipmentInfo");
			static BOOL mei_dumped;
			if (!mei_dumped) {
				mei_dumped = YES;
				Class dump_classes[3] = { resp_cls, list_cls, info_cls };
				const char *dump_names[3] = {
					"CTXPCMobileEquipmentInfoResponse",
					"CTMobileEquipmentInfoList",
					"CTMobileEquipmentInfo",
				};
				for (int ci = 0; ci < 3; ci++) {
					if (dump_classes[ci] == Nil) {
						cell_log("MEI probe: %s absent", dump_names[ci]);
						continue;
					}
					unsigned cnt = 0;
					Method *ms = class_copyMethodList(dump_classes[ci], &cnt);
					NSMutableArray *names = [NSMutableArray array];
					for (unsigned i = 0; ms != NULL && i < cnt && i < 40; i++) {
						[names addObject:@(sel_getName(method_getName(ms[i])))];
					}
					free(ms);
					cell_log("MEI probe: %s (%u): %s", dump_names[ci], cnt,
					    [[names componentsJoinedByString:@" "] UTF8String]);
				}
			}
			NSString *bb = baseband_version_string();
			int sim1 = 0, sim2 = 0;
			size_t slen = sizeof(sim1);
			(void)sysctlbyname("kern.hakios.cellular_sim1", &sim1, &slen, NULL, 0);
			slen = sizeof(sim2);
			(void)sysctlbyname("kern.hakios.cellular_sim2", &sim2, &slen, NULL, 0);
			if (info_cls != Nil && list_cls != Nil && resp_cls != Nil) {
				NSMutableArray *items = [NSMutableArray array];
				int slots[2] = { 1, 2 };
				BOOL include[2] = { (sim1 >= 1), (sim2 >= 1) };
				for (int si = 0; si < 2; si++) {
					if (!include[si]) continue;
					id mi = [[[info_cls alloc] init] autorelease];
					if (mi == nil) continue;
					SEL sSlot = sel_registerName("setSlotId:");
					if ([mi respondsToSelector:sSlot]) {
						((void (*)(id, SEL, NSInteger))objc_msgSend)(mi, sSlot, (NSInteger)slots[si]);
					} else {
						kvc_try(mi, @"slotId", @(slots[si]));
					}
					if (bb != nil) {
						SEL sBB = sel_registerName("setBaseVersion:");
						if ([mi respondsToSelector:sBB]) {
							((void (*)(id, SEL, id))objc_msgSend)(mi, sBB, bb);
						} else {
							kvc_try(mi, @"baseVersion", bb);
						}
					}
					[items addObject:mi];
				}
				id list = [[[list_cls alloc] init] autorelease];
				if (list != nil) {
					SEL sList = sel_registerName("setMeInfoList:");
					if ([list respondsToSelector:sList]) {
						((void (*)(id, SEL, id))objc_msgSend)(list, sList, items);
					} else {
						kvc_try(list, @"meInfoList", items);
					}
					id resp = nil;
					SEL i1 = sel_registerName("initWithEquipmentInfoList:");
					SEL i2 = sel_registerName("initWithMeInfoList:");
					SEL i3 = sel_registerName("initWithMessageBody:");
					if ([resp_cls instancesRespondToSelector:i1]) {
						resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], i1, list) autorelease];
					} else if ([resp_cls instancesRespondToSelector:i2]) {
						resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], i2, list) autorelease];
					} else if ([resp_cls instancesRespondToSelector:i3]) {
						NSDictionary *body = @{
							@"equipment-info-list": list,
							@"meInfoList": list,
							@"kCTMobileEquipmentInfoList": list,
						};
						resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], i3, body) autorelease];
					} else {
						resp = [[[resp_cls alloc] init] autorelease];
						if (resp != nil) {
							if ([resp respondsToSelector:sel_registerName("setMeInfoList:")]) {
								kvc_try(resp, @"meInfoList", list);
							} else if ([resp respondsToSelector:sel_registerName("setEquipmentInfoList:")]) {
								kvc_try(resp, @"equipmentInfoList", list);
							}
						}
					}
					if (resp != nil) {
						return resp;
					}
				}
			}
		} @catch (NSException *e) {
			cell_log("MEI build exception: %s", e.name.UTF8String);
		}
	} else if (strcmp(rcls, "CTXPCSimHardwareInfoRequest") == 0) {
		@try {
			Class resp_cls = objc_getClass("CTXPCSimHardwareInfoResponse") ?:
			    objc_getClass("CTXPCGetSimHardwareInfoResponse");
			Class hw_cls = objc_getClass("CTSimHardwareInfo");
			static BOOL shw_dumped;
			if (!shw_dumped) {
				shw_dumped = YES;
				Class dump_classes[2] = { resp_cls, hw_cls };
				const char *dump_names[2] = {
					"CTXPCSimHardwareInfoResponse",
					"CTSimHardwareInfo",
				};
				for (int ci = 0; ci < 2; ci++) {
					if (dump_classes[ci] == Nil) {
						cell_log("SHW probe: %s absent", dump_names[ci]);
						continue;
					}
					unsigned cnt = 0;
					Method *ms = class_copyMethodList(dump_classes[ci], &cnt);
					NSMutableArray *names = [NSMutableArray array];
					for (unsigned i = 0; ms != NULL && i < cnt && i < 40; i++) {
						[names addObject:@(sel_getName(method_getName(ms[i])))];
					}
					free(ms);
					cell_log("SHW probe: %s (%u): %s", dump_names[ci], cnt,
					    [[names componentsJoinedByString:@" "] UTF8String]);
				}
			}
			long slot = 1;
			if (req != nil && [req respondsToSelector:@selector(context)]) {
				id ctx = [req performSelector:@selector(context)];
				if (ctx != nil && [ctx respondsToSelector:@selector(slotID)]) {
					slot = ((long (*)(id, SEL))objc_msgSend)(ctx, @selector(slotID));
				}
			}
			NSInteger sim_loc = (slot == 2) ? 2 : 1;
			id hw = nil;
			if (hw_cls != Nil) {
				SEL iHW = sel_registerName("initWithHardwareInfo:simLocation:");
				SEL iHW2 = sel_registerName("initWithHardwareType:simLocation:");
				if ([hw_cls instancesRespondToSelector:iHW]) {
					hw = [((id (*)(id, SEL, NSInteger, NSInteger))objc_msgSend)([hw_cls alloc], iHW, (NSInteger)1, sim_loc) autorelease];
				} else if ([hw_cls instancesRespondToSelector:iHW2]) {
					hw = [((id (*)(id, SEL, NSInteger, NSInteger))objc_msgSend)([hw_cls alloc], iHW2, (NSInteger)1, sim_loc) autorelease];
				} else {
					hw = [[[hw_cls alloc] init] autorelease];
					if (hw != nil) {
						SEL sType = sel_registerName("setHardwareType:");
						if ([hw respondsToSelector:sType]) {
							((void (*)(id, SEL, NSInteger))objc_msgSend)(hw, sType, (NSInteger)1);
						} else {
							kvc_try(hw, @"hardwareType", @1);
						}
						SEL sLoc = sel_registerName("setSimLocation:");
						if ([hw respondsToSelector:sLoc]) {
							((void (*)(id, SEL, NSInteger))objc_msgSend)(hw, sLoc, sim_loc);
						} else {
							kvc_try(hw, @"simLocation", @(sim_loc));
						}
					}
				}
			}
			if (resp_cls != Nil && hw != nil) {
				id resp = nil;
				SEL r1 = sel_registerName("initWithHardwareInfo:");
				SEL r2 = sel_registerName("initWithSimHardwareInfo:");
				SEL r3 = sel_registerName("initWithMessageBody:");
				if ([resp_cls instancesRespondToSelector:r1]) {
					resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], r1, hw) autorelease];
				} else if ([resp_cls instancesRespondToSelector:r2]) {
					resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], r2, hw) autorelease];
				} else if ([resp_cls instancesRespondToSelector:r3]) {
					NSDictionary *body = @{
						@"hardware-info": hw,
						@"simHardwareInfo": hw,
						@"hardwareInfo": hw,
					};
					resp = [((id (*)(id, SEL, id))objc_msgSend)([resp_cls alloc], r3, body) autorelease];
				} else {
					resp = [[[resp_cls alloc] init] autorelease];
					if (resp != nil) {
						if ([resp respondsToSelector:sel_registerName("setHardwareInfo:")]) {
							kvc_try(resp, @"hardwareInfo", hw);
						} else if ([resp respondsToSelector:sel_registerName("setSimHardwareInfo:")]) {
							kvc_try(resp, @"simHardwareInfo", hw);
						}
					}
				}
				if (resp != nil) {
					return resp;
				}
			}
		} @catch (NSException *e) {
			cell_log("SHW build exception: %s", e.name.UTF8String);
		}
	} else if (strcmp(rcls, "CTXPCGetOperatorNameRequest") == 0) {
		@try {
			Class rc = objc_getClass("CTXPCGetOperatorNameResponse") ?:
			    objc_getClass("CTXPCSimCommonResultResponse") ?:
			    objc_getClass("CTXPCResponseMessage");
			static BOOL opn_dumped;
			if (!opn_dumped) {
				opn_dumped = YES;
				if (rc != Nil) {
					unsigned cnt = 0;
					Method *ms = class_copyMethodList(rc, &cnt);
					NSMutableArray *names = [NSMutableArray array];
					for (unsigned i = 0; ms != NULL && i < cnt && i < 40; i++) {
						[names addObject:@(sel_getName(method_getName(ms[i])))];
					}
					free(ms);
					cell_log("OPN probe: %s (%u): %s", class_getName(rc), cnt,
					    [[names componentsJoinedByString:@" "] UTF8String]);
				} else {
					cell_log("OPN probe: CTXPCGetOperatorNameResponse absent");
				}
			}
			int slot = [req respondsToSelector:@selector(context)] ?
			    known_plan_slot([req performSelector:@selector(context)]) : 0;
			if (!slot) slot = data_line();
			NSString *op = line_registered(slot) ? valid_operator_name_for_slot(slot) : @"";
			id resp = nil;
			if (rc != Nil && op != nil) {
				SEL iOp = sel_registerName("initWithOperatorName:");
				SEL iBody = sel_registerName("initWithMessageBody:");
				if ([rc instancesRespondToSelector:iOp]) {
					resp = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], iOp, op) autorelease];
				} else if ([rc instancesRespondToSelector:iBody]) {
					NSDictionary *body = @{
						@"operator-name": op,
						@"operatorName": op,
						@"name": op,
						@"result": op,
					};
					resp = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], iBody, body) autorelease];
				} else {
					resp = make_string_xpc_resp(rc, op);
					if (resp != nil && [resp respondsToSelector:sel_registerName("setOperatorName:")]) {
						kvc_try(resp, @"operatorName", op);
					}
				}
			}
			if (resp != nil) {
				return resp;
			}
		} @catch (NSException *e) {
			cell_log("OPNAME build exception: %s", e.name.UTF8String);
		}
	} else if (strcmp(rcls, "CTXPCSubscriptionNameRequest") == 0) {
		int slot = [req respondsToSelector:@selector(context)] ?
		    known_plan_slot([req performSelector:@selector(context)]) : 0;
		if (!slot) return nil;
		NSString *label = pref_is_zh() ? (slot == 2 ? @"副号" : @"主号") :
		    (slot == 2 ? @"Secondary" : @"Primary");
		Class rc = objc_getClass("CTXPCSubscriptionNameResponse");
		SEL init = sel_registerName("initWithSubscriptionName:");
		if ([rc instancesRespondToSelector:init]) {
			return [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], init, label) autorelease];
		}
		return make_string_xpc_resp(rc ?: objc_getClass("CTXPCSimCommonResultResponse"), label);
	} else if (strcmp(rcls, "CTXPCShortLabelRequest") == 0) {
		@try {
			Class rc = objc_getClass("CTXPCShortLabelResponse") ?:
			    objc_getClass("CTXPCSimCommonResultResponse") ?:
			    objc_getClass("CTXPCResponseMessage");
			static BOOL shl_dumped;
			if (!shl_dumped) {
				shl_dumped = YES;
				if (rc != Nil) {
					unsigned cnt = 0;
					Method *ms = class_copyMethodList(rc, &cnt);
					NSMutableArray *names = [NSMutableArray array];
					for (unsigned i = 0; ms != NULL && i < cnt && i < 40; i++) {
						[names addObject:@(sel_getName(method_getName(ms[i])))];
					}
					free(ms);
					cell_log("SHL probe: %s (%u): %s", class_getName(rc), cnt,
					    [[names componentsJoinedByString:@" "] UTF8String]);
				} else {
					cell_log("SHL probe: CTXPCShortLabelResponse absent");
				}
			}
			long slot = 1;
			if (req != nil && [req respondsToSelector:@selector(context)]) {
				id ctx = [req performSelector:@selector(context)];
				if (ctx != nil && [ctx respondsToSelector:@selector(slotID)]) {
					slot = ((long (*)(id, SEL))objc_msgSend)(ctx, @selector(slotID));
				}
			}
			BOOL zh = pref_is_zh();
			NSString *sl = (slot == 2) ? (zh ? @"副" : @"S") : (zh ? @"主" : @"P");
			id resp = nil;
			if (rc != Nil && sl != nil) {
				SEL iSL = sel_registerName("initWithShortLabel:");
				SEL iRes = sel_registerName("initWithResult:");
				if ([rc instancesRespondToSelector:iSL]) {
					resp = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], iSL, sl) autorelease];
				} else if ([rc instancesRespondToSelector:iRes]) {
					resp = [((id (*)(id, SEL, id))objc_msgSend)([rc alloc], iRes, sl) autorelease];
				} else {
					resp = make_string_xpc_resp(rc, sl);
				}
			}
			if (resp != nil) {
				return resp;
			}
		} @catch (NSException *e) {
			cell_log("SHL build exception: %s", e.name.UTF8String);
		}
	}
	return nil;
}

@interface HakiosFakeCommCenter : NSProxy {
@public
	id real;
	BOOL sync;           /* from a synchronous proxy getter: the caller waits for the completion inline */
}
@end

static NSMutableDictionary *g_cap_state;

static NSString *
cap_state_key(id ctx, id cap, long *slot_out, NSString **cap_out)
{
	long slot = 1;
	if (ctx != nil && [ctx respondsToSelector:@selector(slotID)]) {
		slot = ((long (*)(id, SEL))objc_msgSend)(ctx, @selector(slotID));
	}
	NSString *capStr = cap != nil ? [cap description] : @"(nil)";
	if (slot_out != NULL) *slot_out = slot;
	if (cap_out != NULL) *cap_out = capStr;
	return [NSString stringWithFormat:@"%ld:%@", slot, capStr];
}

static BOOL
cap_is_disable_cellular(NSString *capStr)
{
	if (capStr == nil) return NO;
	return [capStr rangeOfString:@"Disable" options:NSCaseInsensitiveSearch].location != NSNotFound ||
	    [capStr rangeOfString:@"TurnOff" options:NSCaseInsensitiveSearch].location != NSNotFound ||
	    [capStr rangeOfString:@"Off" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static id make_data_status(void);

/* Keep this allowlist identical for both forwarding gates. */
static BOOL
is_status_query(const char *name)
{
	static const char *const queries[] = {
		"getDataStatus:completion:", "getDataStatus:error:", "getDataStatusSync:error:",
		"getInternetDataStatusBasicSync:", "getInternetDataStatusSync:",
		"getInternetDataStatus:", "getInternetDataStatusBasic:",
		"getDataStatusBasic:completion:", "getDataStatusBasic:error:"
	};
	for (size_t i = 0; i < sizeof(queries) / sizeof(queries[0]); ++i) {
		if (!strcmp(name, queries[i])) return YES;
	}
	return NO;
}

static BOOL
answer_status(NSInvocation *inv, id status, BOOL sync)
{
	NSMethodSignature *sig = inv.methodSignature;
	NSUInteger last = sig.numberOfArguments - 1;
	if (!status || last < 2) return NO;
	const char *arg = [sig getArgumentTypeAtIndex:last];
	if (!strcmp(sig.methodReturnType, "v") && !strncmp(arg, "@?", 2))
		return answer_with(inv, status, sync);
	/* Synchronous object return and NSError **. Never interpret the latter as a block. */
	if (sig.methodReturnType[0] != '@' || sig.methodReturnLength != sizeof(id)) return NO;
	if (arg[0] == 'o') ++arg;
	if (strncmp(arg, "^@", 2)) return NO;
	id *error = NULL;
	[inv getArgument:&error atIndex:(NSInteger)last];
	if (error) *error = nil;
	[inv setReturnValue:&status];
	return YES;
}

@implementation HakiosFakeCommCenter

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel
{
	return [real methodSignatureForSelector:sel];
}

- (void)forwardInvocation:(NSInvocation *)inv
{
	const char *name = sel_getName(inv.selector);
	BOOL answered = NO;

	/* In the Control Center host, serve only the subscription and data queries.
	 * Do not replace unrelated SpringBoard telephony requests. */
	if (strcmp(getprogname(), "SpringBoard") == 0 &&
	    strcmp(name, "getActiveContexts:") && strcmp(name, "getSubscriptionInfo:") &&
	    strcmp(name, "getCurrentDataSubscriptionContext:") &&
	    strcmp(name, "getPreferredDataSubscriptionContext:") && strcmp(name, "getDualSimCapability:") &&
	    strcmp(name, "isDataEnabled:") && strcmp(name, "getCellularDataIsEnabled:") &&
	    strcmp(name, "isDataEnabled:completion:") && strcmp(name, "getCellularDataIsEnabled:completion:") &&
	    strcmp(name, "setCellularDataEnabled:completion:") && strcmp(name, "setCellularDataIsEnabled:completion:") &&
	    strcmp(name, "setDataEnabled:completion:") &&
	    !is_status_query(name) &&
	    strcmp(name, "getCurrentDataServiceDescriptor:") && strcmp(name, "getCurrentDataServiceDescriptorSync:") &&
	    strcmp(name, "getSIMStatus:completion:") &&
	    strcmp(name, "copyOperatorName:completion:") && strcmp(name, "copyLocalizedOperatorName:completion:") &&
	    strcmp(name, "sendRequest:completionHandler:")) {
		[inv invokeWithTarget:real];
		return;
	}
	make_subscription();
	if (strcmp(name, "getSubscriptionInfo:") == 0) {
		answered = answer_with(inv, the_info, sync);
	} else if (strcmp(name, "getCurrentDataSubscriptionContext:") == 0 ||
	    strcmp(name, "getPreferredDataSubscriptionContext:") == 0) {
		answered = answer_with(inv, context_for_slot(g_data_slot), sync);
	} else if (strcmp(name, "getUserDefaultVoiceSubscriptionContext:") == 0 ||
	    strcmp(name, "getPreferredVoiceSubscriptionContext:") == 0) {
		answered = answer_with(inv, context_for_slot(g_voice_slot), sync);
	} else if (strcmp(name, "setDefaultVoice:completion:") == 0 ||
	    strcmp(name, "setUserDefaultVoice:completion:") == 0 ||
	    strcmp(name, "setPreferredVoiceSubscriptionContext:completion:") == 0) {
		id ctx_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) {
			[inv getArgument:&ctx_arg atIndex:2];
		}
		set_voice_slot(known_plan_slot(ctx_arg), name);
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "setActiveUserDataSelection:completion:") == 0 ||
	    strcmp(name, "setPreferredDataSubscriptionContext:completion:") == 0 ||
	    strcmp(name, "setDataPreferred:completion:") == 0) {
		id ctx_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) {
			[inv getArgument:&ctx_arg atIndex:2];
		}
		set_data_slot(known_plan_slot(ctx_arg), name);
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "getActiveContexts:") == 0) {
		answered = the_active != nil && answer_with(inv, the_active, sync);
	} else if (strcmp(name, "getSIMStatus:completion:") == 0) {
		id ctx_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) {
			[inv getArgument:&ctx_arg atIndex:2];
		}
		answered = answer_with(inv, sim_status_for_slot(slot_from_any(ctx_arg)), sync);
	} else if (strcmp(name, "getSupports5G:completion:") == 0 ||
	    strcmp(name, "getDualSimCapability:") == 0) {
		answered = answer_with(inv, [NSNumber numberWithBool:YES], sync);
	} else if (strcmp(name, "isDataEnabled:") == 0 ||
	    strcmp(name, "getCellularDataIsEnabled:") == 0 ||
	    strcmp(name, "isDataEnabled:completion:") == 0 ||
	    strcmp(name, "getCellularDataIsEnabled:completion:") == 0) {
		answered = answer_bool_err(inv, data_switch_on(), sync);
	} else if (is_status_query(name)) {
		answered = answer_status(inv, make_data_status(), sync);
	} else if (strcmp(name, "getCurrentDataServiceDescriptor:") == 0 ||
	    strcmp(name, "getCurrentDataServiceDescriptorSync:") == 0) {
		id ctx = context_for_slot(g_data_slot);
		Class sd_cls = objc_getClass("CTServiceDescriptor");
		id desc = nil;
		if (sd_cls != Nil && ctx != nil && [sd_cls respondsToSelector:sel_registerName("descriptorWithSubscriptionContext:")]) {
			desc = ((id (*)(id, SEL, id))objc_msgSend)(sd_cls, sel_registerName("descriptorWithSubscriptionContext:"), ctx);
		}
		if (desc != nil) {
			answered = answer_with(inv, desc, sync);
		}
	} else if (strcmp(name, "copyMobileSubscriberCountryCode:completion:") == 0 ||
	    strcmp(name, "getLastKnownMobileCountryCode:completion:") == 0) {
		NSString *mcc = nil;
		derive_mcc_mnc(&mcc, NULL);
		answered = answer_with(inv, mcc, sync);
	} else if (strcmp(name, "copyMobileSubscriberNetworkCode:completion:") == 0) {
		NSString *mnc = nil;
		derive_mcc_mnc(NULL, &mnc);
		answered = answer_with(inv, mnc, sync);
	} else if (strcmp(name, "copyRegistrationStatus:completion:") == 0 ||
	    strcmp(name, "getRegistrationStatus:completion:") == 0) {
		id ctx = nil;
		[inv getArgument:&ctx atIndex:2];
		int slot = known_plan_slot(ctx);
		answered = answer_with(inv, slot && !g_sim_enabled[slot - 1] ?
		    @"kCTRegistrationStatusNotRegistered" : registration_status_string(slot ? slot : data_line()), sync);
	} else if (strcmp(name, "copyCarrierName:completion:") == 0 ||
	    strcmp(name, "copyLocalizedOperatorName:completion:") == 0) {
		id ctx = nil;
		[inv getArgument:&ctx atIndex:2];
		int slot = known_plan_slot(ctx);
		answered = answer_with(inv, slot && !g_sim_enabled[slot - 1] ? @"" : valid_operator_name_for_slot(slot ? slot : 1), sync);
	} else if (strcmp(name, "copyCarrierBundleValue:key:bundleType:error:") == 0 ||
	    strcmp(name, "copyCarrierBundleValue:keyHierarchy:bundleType:error:") == 0) {
		id key_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) {
			[inv getArgument:&key_arg atIndex:3];
		}
		NSString *kstr = nil;
		if ([key_arg isKindOfClass:[NSString class]]) {
			kstr = (NSString *)key_arg;
		} else if ([key_arg isKindOfClass:[NSArray class]] && [(NSArray *)key_arg count] > 0) {
			id last_k = [(NSArray *)key_arg lastObject];
			if ([last_k isKindOfClass:[NSString class]]) {
				kstr = (NSString *)last_k;
			}
		}
		id val = nil;
		if (kstr != nil && [kstr isEqualToString:@"CarrierName"]) {
			val = valid_operator_name();
		} else if (kstr != nil && [kstr isEqualToString:@"CFBundleShortVersionString"]) {
			val = @"64.0";
		}
		if (val != nil) {
			answered = answer_with(inv, val, sync);
		} else {
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
	} else if (strcmp(name, "getPhoneServicesDeviceInfo:") == 0) {
		answered = answer_with(inv, [NSDictionary dictionary], sync);
	} else if (strcmp(name, "getCallCapabilities:completion:") == 0) {
		Class cc = objc_getClass("CTCallCapabilities");
		id obj = nil;
		if (cc != Nil) {
			static BOOL cc_dumped;
			if (!cc_dumped) {
				cc_dumped = YES;
				unsigned cnt = 0;
				Method *ms = class_copyMethodList(cc, &cnt);
				NSMutableArray *names = [NSMutableArray array];
				for (unsigned i = 0; ms != NULL && i < cnt && i < 24; i++) {
					[names addObject:@(sel_getName(method_getName(ms[i])))];
				}
				free(ms);
				cell_log("CTCallCapabilities methods (%u): %s", cnt, [[names componentsJoinedByString:@" "] UTF8String]);
			}
			@try {
				obj = [[[cc alloc] init] autorelease];
				if (obj != nil) {
					id ctx = nil;
					[inv getArgument:&ctx atIndex:2];
					int slot = known_plan_slot(ctx);
					BOOL cs_avail = line_registered(slot ?: g_voice_slot);
					BOOL volte_avail = (kernel_int("kern.hakios.ims_registered") == 2 &&
					    kernel_int("kern.hakios.ims_voice") >= 1);
					const struct { const char *sel; BOOL val; } setters[] = {
						{ "setIsCSCallingAvailable:", cs_avail },
						{ "setCSCallingAvailable:", cs_avail },
						{ "setIsVoLTECallingAvailable:", volte_avail },
						{ "setVoLTECallingAvailable:", volte_avail },
						{ "setIsWifiCallingAvailable:", NO },
						{ "setWifiCallingAvailable:", NO },
						{ "setIsEmergencyCallingOnWifiAllowed:", NO },
						{ "setEmergencyCallingOnWifiAllowed:", NO },
						{ "setIsCarrierSupportsEmergencyCallOnWifiNoLimit:", NO },
						{ "setCarrierSupportsEmergencyCallOnWifiNoLimit:", NO },
					};
					for (size_t i = 0; i < sizeof(setters) / sizeof(setters[0]); i++) {
						SEL s = sel_registerName(setters[i].sel);
						if ([obj respondsToSelector:s]) {
							((void (*)(id, SEL, BOOL))objc_msgSend)(obj, s, setters[i].val);
						}
					}
				}
			} @catch (NSException *e) {
				obj = nil;
			}
		}
		if (obj != nil) {
			answered = answer_with(inv, obj, sync);
		} else {
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
	} else if (strcmp(name, "context:getSystemCapabilities:") == 0) {
		answered = answer_with(inv, [NSDictionary dictionary], sync);
	} else if (strcmp(name, "context:getCapability:completion:") == 0) {
		id ctx_arg = nil, cap_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) [inv getArgument:&ctx_arg atIndex:2];
		if (inv.methodSignature.numberOfArguments >= 5) [inv getArgument:&cap_arg atIndex:3];
		long slot = 1;
		NSString *capStr = nil;
		NSString *key = cap_state_key(ctx_arg, cap_arg, &slot, &capStr);
		BOOL val;
		if (cap_is_disable_cellular(capStr)) {
			val = NO;
		} else {
			NSNumber *stored = g_cap_state != nil ? [g_cap_state objectForKey:key] : nil;
			val = stored != nil ? [stored boolValue] : YES;
		}
		static int gc_logs;
		if (gc_logs++ < 16) {
			cell_log("CommCenter getCapability slot=%ld cap=%s -> %d",
			    slot, capStr.UTF8String ?: "(nil)", val ? 1 : 0);
		}
		answered = answer_bool_obj_err(inv, val, [NSDictionary dictionary], sync);
	} else if (strcmp(name, "context:canSetCapability:completion:") == 0) {
		id ctx_arg = nil, cap_arg = nil;
		if (inv.methodSignature.numberOfArguments >= 4) [inv getArgument:&ctx_arg atIndex:2];
		if (inv.methodSignature.numberOfArguments >= 5) [inv getArgument:&cap_arg atIndex:3];
		long slot = 1;
		NSString *capStr = nil;
		(void)cap_state_key(ctx_arg, cap_arg, &slot, &capStr);
		BOOL canSet = !cap_is_disable_cellular(capStr);
		static int csc_logs;
		if (csc_logs++ < 16) {
			cell_log("CommCenter canSetCapability slot=%ld cap=%s -> %d",
			    slot, capStr.UTF8String ?: "(nil)", canSet ? 1 : 0);
		}
		answered = answer_bool_obj_err(inv, canSet, [NSDictionary dictionary], sync);
	} else if (strcmp(name, "context:setCapability:enabled:info:completion:") == 0) {
		id ctx_arg = nil, cap_arg = nil;
		BOOL en = NO;
		if (inv.methodSignature.numberOfArguments >= 4) [inv getArgument:&ctx_arg atIndex:2];
		if (inv.methodSignature.numberOfArguments >= 5) [inv getArgument:&cap_arg atIndex:3];
		if (inv.methodSignature.numberOfArguments >= 6) [inv getArgument:&en atIndex:4];
		long slot = 1;
		NSString *capStr = nil;
		NSString *key = cap_state_key(ctx_arg, cap_arg, &slot, &capStr);
		if (g_cap_state == nil) {
			g_cap_state = [[NSMutableDictionary alloc] init];
		}
		[g_cap_state setObject:@(en) forKey:key];
		cell_log("CommCenter setCapability slot=%ld cap=%s enabled=%d",
		    slot, capStr.UTF8String ?: "(nil)", en ? 1 : 0);
		if (cap_is_disable_cellular(capStr)) {
			data_switch_set(!en, en ? "Settings SIM Turn Off Cellular: off" : "Settings SIM Turn Off Cellular: on");
			notify_cell_controllers();
		}
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "isHighDataModeSupported:completion:") == 0) {
		answered = answer_bool(inv, YES, sync);
	} else if (strcmp(name, "getSupportDynamicDataSimSwitch:") == 0) {
		answered = answer_bool_err(inv, YES, sync);
	} else if (strcmp(name, "privacyProxy:completion:") == 0) {
		answered = answer_bool_bool_err(inv, NO, NO, sync);
	} else if (strcmp(name, "getSupportsTARandomization:completion:") == 0 ||
	    strcmp(name, "usageCollectionEnabled:") == 0) {
		answered = answer_with(inv, @NO, sync);
	} else if (strcmp(name, "getInternationalDataAccess:completion:") == 0) {
		answered = answer_bool_err(inv, g_roaming_on, sync);
	} else if (strcmp(name, "setInternationalDataAccess:status:completion:") == 0 ||
	    strcmp(name, "setInternationalDataAccessStatus:status:completion:") == 0) {
		if (inv.methodSignature.numberOfArguments >= 5) {
			BOOL st = NO;
			[inv getArgument:&st atIndex:3];
			g_roaming_on = st;
			prefs_save();
			if (the_data_status != nil && [the_data_status respondsToSelector:sel_registerName("setRoamAllowed:")]) {
				kvc_try(the_data_status, @"roamAllowed", @(g_roaming_on));
			}
		}
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "lowDataMode:completion:") == 0) {
		answered = answer_bool_err(inv, g_low_data_on, sync);
	} else if (strcmp(name, "interfaceCostExpensive:completion:") == 0) {
		answered = answer_bool_err(inv, NO, sync);
	} else if (strcmp(name, "setLowDataMode:enable:completion:") == 0) {
		if (inv.methodSignature.numberOfArguments >= 5) {
			BOOL en = NO;
			[inv getArgument:&en atIndex:3];
			g_low_data_on = en;
			prefs_save();
		}
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "setCellularDataEnabled:completion:") == 0 ||
	    strcmp(name, "setCellularDataIsEnabled:completion:") == 0 ||
	    strcmp(name, "setDataEnabled:completion:") == 0) {
		if (inv.methodSignature.numberOfArguments >= 4) {
			BOOL on = NO;
			[inv getArgument:&on atIndex:2];
			data_switch_set(on, name);
		}
		answered = answer_only_err(inv, nil, sync);
	} else if (strcmp(name, "getPrivateNetworkCapabilitiesForContext:completion:") == 0 ||
	    strcmp(name, "getSIMToolkitMenuForContext:completion:") == 0 ||
	    strcmp(name, "getCellularUsageWorkspaceInfo:") == 0) {
		answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
	} else if (strcmp(name, "getPNRSupportStatus:completion:") == 0) {
		Class pnr = objc_getClass("CTPNRSupportStatus");
		id obj = nil;
		if (pnr != Nil) {
			@try {
				obj = [[[pnr alloc] init] autorelease];
			} @catch (NSException *e) {
				obj = nil;
			}
		}
		if (obj != nil) {
			answered = answer_with(inv, obj, sync);
		} else {
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
	} else if (strcmp(name, "dataUsageForLastPeriods:completion:") == 0) {
		Class du = objc_getClass("CTDeviceDataUsage");
		id obj = nil;
		if (du != Nil) {
			@try {
				obj = [[[du alloc] init] autorelease];
			} @catch (NSException *e) {
				obj = nil;
			}
		}
		if (obj != nil) {
			answered = answer_with(inv, obj, sync);
		} else {
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
	} else if (strcmp(name, "checkCellularDiagnosticsStatus:") == 0) {
		NSMethodSignature *msig = inv.methodSignature;
		NSUInteger last = msig.numberOfArguments - 1;
		if (last >= 2 && strncmp([msig getArgumentTypeAtIndex:last], "@?", 2) == 0) {
			void (^done)(long, long) = nil;
			[inv getArgument:&done atIndex:(NSInteger)last];
			if (done != nil) {
				if (sync) {
					done(0L, 0L);
				} else {
					void (^later)(long, long) = [done copy];
					dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
						later(0L, 0L);
						[later release];
					});
				}
			}
			answered = YES;
		}
	} else if (strcmp(name, "getActivationPolicyState:") == 0) {
		Class aps = objc_getClass("CTActivationPolicyState");
		id obj = nil;
		if (aps != Nil) {
			@try {
				obj = [[[aps alloc] init] autorelease];
				if (obj != nil && [obj respondsToSelector:sel_registerName("setCarrierLock:")]) {
					((void (*)(id, SEL, NSInteger))objc_msgSend)(obj, sel_registerName("setCarrierLock:"), (NSInteger)1);
				}
			} @catch (NSException *e) {
				obj = nil;
			}
		}
		if (obj != nil) {
			answered = answer_with(inv, obj, sync);
		} else {
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
	} else if (strcmp(name, "isEmergencyNumberWithWhitelistIncluded:number:completion:") == 0 ||
	    strcmp(name, "isEmergencyNumber:number:completion:") == 0) {
		answered = answer_bool_err(inv, NO, sync);
	} else if (strcmp(name, "checkBasebandConfigUpdateInfo:") == 0) {
		answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
	} else if (strcmp(name, "sendRequest:completionHandler:") == 0 && inv.methodSignature.numberOfArguments >= 4) {
		id req = nil;
		[inv getArgument:&req atIndex:2];
		const char *rcls = req != nil ? object_getClassName(req) : "nil";
		id resp = build_xpc_response(req, rcls);
		if (resp != nil) {
			answered = answer_with(inv, resp, sync);
		} else {
			/* Never let sync sendRequest deadlock on a non-running CommCenter daemon */
			answered = answer_err(inv, [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil], sync);
		}
		NSString *rkey = [NSString stringWithFormat:@"sendRequest:%s", rcls];
		@synchronized (ct_seen) {
			if (rkey != nil && ![ct_seen containsObject:rkey]) {
				[ct_seen addObject:rkey];
				cell_log("CommCenter sendRequest class=%s -> %s", rcls,
				    resp != nil ? object_getClassName(resp) : "ENOTSUP (unblocked)");
			}
		}
	}
	@synchronized (ct_seen) {
		NSString *key = [NSString stringWithUTF8String:name];
		if (key != nil && ![ct_seen containsObject:key]) {
			[ct_seen addObject:key];
			const char *bsig = "";
			if (!answered) {
				NSMethodSignature *msig = inv.methodSignature;
				NSUInteger last = msig.numberOfArguments - 1;
				if (last >= 2 && strncmp([msig getArgumentTypeAtIndex:last], "@?", 2) == 0) {
					void *blk = NULL;
					[inv getArgument:&blk atIndex:(NSInteger)last];
					if (blk != NULL) {
						struct { void *isa; int flags; int reserved; void *invoke; struct { unsigned long reserved; unsigned long size; void *a; void *b; const char *sig; } *desc; } *bl = blk;
						if ((bl->flags & (1 << 30)) != 0 && bl->desc != NULL) {
							const char *s = (bl->flags & (1 << 25)) ? bl->desc->sig : (const char *)bl->desc->a;
							if (s != NULL) bsig = s;
						}
					}
				}
			}
			cell_log("CommCenter asked %s%s%s%s", name, answered ? ": ANSWERED here" : "",
			    bsig[0] ? " block_sig=" : "", bsig);
		}
	}
	if (!answered) {
		[inv invokeWithTarget:real];
	}
}

- (BOOL)respondsToSelector:(SEL)sel
{
	return [real respondsToSelector:sel];
}

- (void)dealloc
{
	[real release];
	[super dealloc];
}

@end

static id
wrap_proxy(id proxy, BOOL synchronous)
{
	if (proxy == nil) {
		return nil;
	}
	HakiosFakeCommCenter *f = [HakiosFakeCommCenter alloc];

	f->real = [proxy retain];
	f->sync = synchronous;
	return [f autorelease];
}

static id (*orig_proxy1)(id, SEL, id);
static id my_proxy1(id self, SEL _cmd, id handler) { return wrap_proxy(orig_proxy1(self, _cmd, handler), NO); }
static id (*orig_proxy2)(id, SEL, id);
static id my_proxy2(id self, SEL _cmd, id handler) { return wrap_proxy(orig_proxy2(self, _cmd, handler), YES); }
static id (*orig_proxy3)(id, SEL, id);
static id my_proxy3(id self, SEL _cmd, id handler) { return wrap_proxy(orig_proxy3(self, _cmd, handler), YES); }
static id (*orig_proxy4)(id, SEL, id, id);
static id my_proxy4(id self, SEL _cmd, id queue, id handler) { return wrap_proxy(orig_proxy4(self, _cmd, queue, handler), NO); }

static void
cell_hook_ct(void)
{
	Class cls;

	if (ct_hooked) {
		return;
	}
	cls = objc_getClass("CoreTelephonyClient");
	if (cls == Nil) {
		return;
	}
	ct_hooked = YES;
	cell_hook(cls, "proxyWithErrorHandler:", "@24@0:8@?16", (IMP)my_proxy1, (IMP *)&orig_proxy1);
	cell_hook(cls, "synchronousProxyWithErrorHandler:", "@24@0:8@?16", (IMP)my_proxy2, (IMP *)&orig_proxy2);
	cell_hook(cls, "proxyWithErrorHandler_sync:", "@24@0:8@?16", (IMP)my_proxy3, (IMP *)&orig_proxy3);
	cell_hook(cls, "proxyWithQueue:errorHandler:", "@32@0:8@16@?24", (IMP)my_proxy4, (IMP *)&orig_proxy4);
}

/* ---- the panes: Cellular Data switch and SIM status -------------------------------------------- */

static BOOL (*orig_data_enabled_cache)(id, SEL);
static BOOL
my_data_enabled_cache(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return data_switch_on();
}

static BOOL (*orig_data_enabled_list)(id, SEL);
static BOOL
my_data_enabled_list(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return data_switch_on();
}

static id (*orig_sim_status)(id, SEL, id);
static id
my_sim_status(id self, SEL _cmd, id context)
{
	(void)self;
	(void)_cmd;
	return sim_status_for_slot(slot_from_any(context));
}

static BOOL
my_is_sim_missing(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return kernel_int("kern.hakios.cellular_sim") <= 0 && !has_sim2();
}

static BOOL
my_is_any_sim_present(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return kernel_int("kern.hakios.cellular_sim") >= 1 || has_sim2();
}

static BOOL
ret_yes(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return YES;
}

static BOOL
ret_no(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return NO;
}

static id (*orig_subs_in_use)(id, SEL);
static id
my_subs_in_use(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	make_subscription();
	return enabled_subscriptions(the_context, the_context2);
}

static id (*orig_sub_contexts)(id, SEL);
static id
my_sub_contexts(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	make_subscription();
	if (!the_context || kernel_int("kern.hakios.cellular_sim1") <= 0) {
		return the_context2 ? @[ the_context2 ] : @[];
	}
	if (the_context2 != nil) {
		return @[ the_context, the_context2 ];
	}
	return the_context != nil ? [NSArray arrayWithObject:the_context] : @[];
}

static id (*orig_active_data_ctx)(id, SEL);
static id
my_active_data_ctx(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return context_for_slot(g_data_slot);
}

static id
my_default_voice_ctx(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return context_for_slot(g_voice_slot);
}

static id the_plan_item;
static id the_plan_item2;

static void
sync_data_voice_prefs(void)
{
	int uim1 = kernel_int("kern.hakios.cellular_sim1");
	BOOL s1 = uim1 > 0 && g_sim_enabled[0];
	BOOL s2 = has_sim2() && g_sim_enabled[1];
	if (the_info) kvc_try(the_info, @"subscriptionsInUse", enabled_subscriptions(the_context, the_context2));
	if (the_context != nil) {
		if ([the_context respondsToSelector:@selector(setIsSimPresent:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context, @selector(setIsSimPresent:), uim1 > 0);
		}
		if ([the_context respondsToSelector:@selector(setIsSimGood:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context, @selector(setIsSimGood:), uim1 == 2);
		}
		if ([the_context respondsToSelector:@selector(setUserDataPreferred:)]) {
			kvc_try(the_context, @"userDataPreferred", @(g_data_slot == 1));
		}
		if ([the_context respondsToSelector:@selector(setUserDefaultVoice:)]) {
			kvc_try(the_context, @"userDefaultVoice", @(g_voice_slot == 1));
		}
	}
	if (the_context2 != nil) {
		if ([the_context2 respondsToSelector:@selector(setIsSimPresent:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context2, @selector(setIsSimPresent:), has_sim2());
		}
		if ([the_context2 respondsToSelector:@selector(setIsSimGood:)]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(the_context2, @selector(setIsSimGood:), kernel_int("kern.hakios.cellular_sim2") == 2);
		}
		if ([the_context2 respondsToSelector:@selector(setUserDataPreferred:)]) {
			kvc_try(the_context2, @"userDataPreferred", @(g_data_slot == 2));
		}
		if ([the_context2 respondsToSelector:@selector(setUserDefaultVoice:)]) {
			kvc_try(the_context2, @"userDefaultVoice", @(g_voice_slot == 2));
		}
	}
	if (the_active != nil) {
		Class ci = objc_getClass("CTXPCContextInfo");
		SEL init3 = sel_registerName("initWithUUID:andAccountID:andSlot:");
		BOOL zh = pref_is_zh();
		if (ci != Nil && [ci instancesRespondToSelector:init3] && the_context != nil) {
			NSMutableArray *all_subs = [NSMutableArray array];
			id uuid1 = [the_context respondsToSelector:@selector(uuid)] ? [the_context performSelector:@selector(uuid)] : nil;
			id info1 = nil;
			if ([uuid1 isKindOfClass:[NSUUID class]]) {
				info1 = [((id (*)(id, SEL, id, id, long))objc_msgSend)([ci alloc], init3, uuid1, @"hakios-sim-1", 1) autorelease];
				if (info1 != nil) {
					if ([info1 respondsToSelector:@selector(setLabelID:)]) kvc_try(info1, @"labelID", @"hakios-sim-1");
					if ([info1 respondsToSelector:@selector(setLabel:)]) kvc_try(info1, @"label", zh ? @"主号" : @"Primary");
					if (uim1 > 0) [all_subs addObject:info1];
				}
			}
			id info2 = nil;
			if (the_context2 != nil) {
				id uuid2 = [the_context2 respondsToSelector:@selector(uuid)] ? [the_context2 performSelector:@selector(uuid)] : nil;
				if ([uuid2 isKindOfClass:[NSUUID class]]) {
					info2 = [((id (*)(id, SEL, id, id, long))objc_msgSend)([ci alloc], init3, uuid2, @"hakios-sim-2", 2) autorelease];
					if (info2 != nil) {
						if ([info2 respondsToSelector:@selector(setLabelID:)]) kvc_try(info2, @"labelID", @"hakios-sim-2");
						if ([info2 respondsToSelector:@selector(setLabel:)]) kvc_try(info2, @"label", zh ? @"副号" : @"Secondary");
						[all_subs addObject:info2];
					}
				}
			}
			if (all_subs.count > 0) {
				NSArray *snap = [NSArray arrayWithArray:all_subs];
				set_typed(the_active, "_subscriptions", @"subscriptions", enabled_subscriptions(info1, info2));
				set_typed(the_active, "_existingUserSubscriptions", @"existingUserSubscriptions", snap);
			}
		}
		int vslot = g_voice_slot;
		int dslot = g_data_slot;
		if (vslot == 1 && !s1 && s2) vslot = 2;
		else if (vslot == 2 && !s2 && s1) vslot = 1;
		if (dslot == 1 && !s1 && s2) dslot = 2;
		else if (dslot == 2 && !s2 && s1) dslot = 1;
		id v_ctx = context_for_slot(vslot);
		id v_uuid = (v_ctx != nil && [v_ctx respondsToSelector:@selector(uuid)]) ?
		    [v_ctx performSelector:@selector(uuid)] : nil;
		if (v_uuid != nil) {
			set_typed(the_active, "_voicePreferred", @"voicePreferred", v_uuid);
		}
		id d_ctx = context_for_slot(dslot);
		id d_uuid = (d_ctx != nil && [d_ctx respondsToSelector:@selector(uuid)]) ?
		    [d_ctx performSelector:@selector(uuid)] : nil;
		if (d_uuid != nil) {
			set_typed(the_active, "_dataPreferred", @"dataPreferred", d_uuid);
		}
	}
	if (the_plan_item != nil) {
		set_plan_bool_ivar(the_plan_item, "_isActiveDataPlan", g_data_slot == 1);
		set_plan_bool_ivar(the_plan_item, "_isDefaultVoice", g_voice_slot == 1);
	}
	if (the_plan_item2 != nil) {
		set_plan_bool_ivar(the_plan_item2, "_isActiveDataPlan", g_data_slot == 2);
		set_plan_bool_ivar(the_plan_item2, "_isDefaultVoice", g_voice_slot == 2);
	}
}

static void
set_data_slot(int slot, const char *how)
{
	prefs_load();
	if ((slot != 1 && slot != 2) || !g_sim_enabled[slot - 1] || (slot == 2 && !has_sim2())) return;
	int next = (slot == 2 && has_sim2()) ? 2 : 1;
	g_data_slot = next;
	prefs_save();
	sync_dsds_sysctls(how);
	sync_data_voice_prefs();
	cell_log("Settings: data slot -> %d (%s)", next, how);
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSNotificationCenter defaultCenter] postNotificationName:@"CTCellularPlanInfoDidChangeNotification" object:nil];
	});
	notify_cell_controllers();
}

static void
set_voice_slot(int slot, const char *how)
{
	prefs_load();
	if ((slot != 1 && slot != 2) || !g_sim_enabled[slot - 1] || (slot == 2 && !has_sim2())) return;
	int next = (slot == 2 && has_sim2()) ? 2 : 1;
	g_voice_slot = next;
	prefs_save();
	sync_dsds_sysctls(how);
	sync_data_voice_prefs();
	cell_log("Settings: voice slot -> %d (%s)", next, how);
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSNotificationCenter defaultCenter] postNotificationName:@"CTCellularPlanInfoDidChangeNotification" object:nil];
	});
	notify_cell_controllers();
}

static id
make_plan_item_for_slot(int slot)
{
	make_subscription();
	if (slot == 2) {
		if (the_context2 == nil) {
			return nil;
		}
		if (the_plan_item2 != nil) {
			return the_plan_item2;
		}
	} else if (the_plan_item != nil) {
		return the_plan_item;
	}
	Class item_cls = objc_getClass("CTCellularPlanItem");
	if (item_cls == Nil) {
		return nil;
	}
	BOOL is_primary = (slot != 2);
	id ctx = is_primary ? the_context : the_context2;
	BOOL zh = pref_is_zh();
	NSString *lbl_key = is_primary ? @"_$!<Primary>!$_" : @"_$!<Secondary>!$_";
	NSString *lbl_name = is_primary ? (zh ? @"主号" : @"Primary") : (zh ? @"副号" : @"Secondary");
	NSString *lbl_id = is_primary ? @"hakios-sim-1" : @"hakios-sim-2";
	NSString *plan_key = is_primary ? @"hakios-sim-1" : @"hakios-sim-2";
	NSString *uuid_str = is_primary ? @"00000000-0000-0000-0000-000000000001" : @"00000000-0000-0000-0000-000000000002";
	@try {
		NSString *op = valid_operator_name_for_slot(is_primary ? 1 : 2);
		id ctx_uuid = (ctx != nil && [ctx respondsToSelector:@selector(uuid)]) ?
		    [ctx performSelector:@selector(uuid)] : nil;
		if ([ctx_uuid respondsToSelector:@selector(UUIDString)]) {
			uuid_str = [ctx_uuid performSelector:@selector(UUIDString)];
		}
		static BOOL plan_ivars_dumped;
		if (!plan_ivars_dumped) {
			plan_ivars_dumped = YES;
			unsigned niv = 0;
			Ivar *ivs = class_copyIvarList(item_cls, &niv);
			char ibuf[400];
			size_t ioff = (size_t)snprintf(ibuf, sizeof(ibuf), "plan-ivars CTCellularPlanItem (%u):", niv);
			unsigned iseg = 0;
			for (unsigned i = 0; ivs != NULL && i < niv; i++) {
				const char *inm = ivar_getName(ivs[i]) ?: "?";
				const char *itp = ivar_getTypeEncoding(ivs[i]) ?: "?";
				int need = snprintf(NULL, 0, " %s(%s)", inm, itp);
				if (ioff + (size_t)need + 2 >= sizeof(ibuf)) {
					cell_log("%s", ibuf);
					ioff = (size_t)snprintf(ibuf, sizeof(ibuf), "plan-ivars CTCellularPlanItem+%u:", ++iseg);
					if (iseg >= 6) break;
				}
				ioff += (size_t)snprintf(ibuf + ioff, sizeof(ibuf) - ioff, " %s(%s)", inm, itp);
			}
			if (ioff > 0) {
				cell_log("%s", ibuf);
			}
			free(ivs);
		}
		id label = nil;
		Class lbl_cls = objc_getClass("CTUserLabel");
		if (lbl_cls != Nil) {
			SEL initLbl = sel_registerName("initWithKey:label:labelId:");
			SEL initLbl2 = sel_registerName("initWithLabel:");
			if ([lbl_cls instancesRespondToSelector:initLbl]) {
				label = [((id (*)(id, SEL, id, id, id))objc_msgSend)([lbl_cls alloc], initLbl,
				    lbl_key, lbl_name, lbl_id) autorelease];
			} else if ([lbl_cls instancesRespondToSelector:initLbl2]) {
				label = [((id (*)(id, SEL, id))objc_msgSend)([lbl_cls alloc], initLbl2, lbl_name) autorelease];
			}
		}
		id item = nil;
		/* Exact iOS 26.6.2 (23G90) initializers discovered from CTCellularPlanItem method dump.
		 * Prefer init12 (physical SIM, plan == nil) so CTCellularPlanItem.name returns op instead of
		 * delegating to a blank [[CTCellularPlan alloc] init] whose carrierName is nil. */
		SEL init14 = sel_registerName(
		    "initWithCellularPlan:uuid:iccid:name:type:phoneNumber:cachedPhoneNumber:label:"
		    "isLocalTransferToeSIMSupported:isTransferred:transferredStatus:"
		    "transferredToDeviceDisplayName:supportedTransferOption:settingsMode:");
		SEL init12 = sel_registerName(
		    "initWithIccid:uuid:name:phoneNumber:cachedPhoneNumber:label:"
		    "isLocalTransferToeSIMSupported:isTransferred:transferredStatus:"
		    "transferredToDeviceDisplayName:supportedTransferOption:settingsMode:");
		SEL init6 = sel_registerName("initWithCellularPlan:uuid:iccid:name:type:phoneNumber:label:");
		SEL init5 = sel_registerName("initWithCellularPlan:uuid:type:phoneNumber:label:");
		static long chosen_settings_mode = -1L;
		if (chosen_settings_mode < 0L) {
			chosen_settings_mode = 1L;
			if ([item_cls instancesRespondToSelector:init12]) {
				long picked_good = -1L;
				long picked_nonpriv = -1L;
				BOOL any_priv = NO;
				for (long sm_try = 0L; sm_try <= 2L; sm_try++) {
					id tmp = [((id (*)(id, SEL, id, id, id, id, id, id, BOOL, BOOL, long, id, unsigned long, long))objc_msgSend)(
					    [item_cls alloc], init12,
					    plan_key, uuid_str, op, @"", @"", label,
					    NO, NO, 0L, nil, 0UL, sm_try) autorelease];
					NSString *td = tmp != nil ? [tmp description] : @"(nil)";
					NSRange r = [td rangeOfString:@"labelId:"];
					NSString *tail = (r.location != NSNotFound) ? [td substringFromIndex:r.location] : td;
					cell_log("plan: settingsMode=%ld tail=%s", sm_try, tail.UTF8String ?: "(nil)");
					BOOL is_priv = ([tail rangeOfString:@"Private"].location != NSNotFound ||
					    [tail rangeOfString:@"NonPublic"].location != NSNotFound ||
					    [tail rangeOfString:@"NPN"].location != NSNotFound);
					BOOL is_good = ([tail rangeOfString:@"Standard"].location != NSNotFound ||
					    [tail rangeOfString:@"Regular"].location != NSNotFound ||
					    [tail rangeOfString:@"Public"].location != NSNotFound ||
					    [tail rangeOfString:@"Default"].location != NSNotFound);
					if (is_priv) any_priv = YES;
					if (picked_good < 0L && is_good && !is_priv) picked_good = sm_try;
					if (picked_nonpriv < 0L && !is_priv) picked_nonpriv = sm_try;
				}
				if (picked_good >= 0L) {
					chosen_settings_mode = picked_good;
				} else if (picked_nonpriv >= 0L && !(any_priv && picked_nonpriv == 0L)) {
					chosen_settings_mode = picked_nonpriv;
				} else {
					chosen_settings_mode = any_priv ? 2L : 1L;
				}
				cell_log("plan: chosen settingsMode=%ld", chosen_settings_mode);
			}
		}
		if ([item_cls instancesRespondToSelector:init12]) {
			item = ((id (*)(id, SEL, id, id, id, id, id, id, BOOL, BOOL, long, id, unsigned long, long))objc_msgSend)(
			    [item_cls alloc], init12,
			    plan_key, uuid_str, op, @"", @"", label,
			    NO, NO, 0L, nil, 0UL, chosen_settings_mode);
		} else if ([item_cls instancesRespondToSelector:init14]) {
			item = ((id (*)(id, SEL, id, id, id, id, long, id, id, id, BOOL, BOOL, long, id, unsigned long, long))objc_msgSend)(
			    [item_cls alloc], init14,
			    nil, uuid_str, plan_key, op, 0L, @"", @"", label,
			    NO, NO, 0L, nil, 0UL, chosen_settings_mode);
		} else if ([item_cls instancesRespondToSelector:init6]) {
			item = ((id (*)(id, SEL, id, id, id, id, long, id, id))objc_msgSend)([item_cls alloc], init6,
			    nil, uuid_str, plan_key, op, 0L, @"", label);
		} else if ([item_cls instancesRespondToSelector:init5]) {
			item = ((id (*)(id, SEL, id, id, long, id, id))objc_msgSend)([item_cls alloc], init5,
			    nil, uuid_str, 0L, @"", label);
		} else {
			item = [[item_cls alloc] init];
		}
		if (item != nil) {
			if ([item respondsToSelector:sel_registerName("setIsSelected:")]) kvc_try(item, @"isSelected", @YES);
			if ([item respondsToSelector:sel_registerName("setIsSelectedState:")]) kvc_try(item, @"isSelectedState", @YES);
			if ([item respondsToSelector:sel_registerName("setSelected:")]) kvc_try(item, @"selected", @YES);
			if ([item respondsToSelector:sel_registerName("setIsSimStateValid:")]) kvc_try(item, @"isSimStateValid", @YES);
			if ([item respondsToSelector:sel_registerName("setIsActiveDataPlan:")]) kvc_try(item, @"isActiveDataPlan", @(slot == g_data_slot));
			if ([item respondsToSelector:sel_registerName("setIsDefaultVoice:")]) kvc_try(item, @"isDefaultVoice", @(slot == g_voice_slot));
			if ([item respondsToSelector:sel_registerName("setUserLabel:")]) kvc_try(item, @"userLabel", label);
			if ([item respondsToSelector:sel_registerName("setCompanionSimLabelId:")]) kvc_try(item, @"companionSimLabelId", lbl_id);
			if ([item respondsToSelector:sel_registerName("setLabelId:")]) kvc_try(item, @"labelId", lbl_id);
			if ([item respondsToSelector:sel_registerName("setSettingsMode:")]) {
				((void (*)(id, SEL, long))objc_msgSend)(item, sel_registerName("setSettingsMode:"), chosen_settings_mode);
			}
			Method m_su = class_getInstanceMethod(item_cls, sel_registerName("setSlotUuid:"));
			if (m_su != NULL) {
				char atype[32] = "";
				method_getArgumentType(m_su, 2, atype, sizeof(atype));
				if (strstr(atype, "NSUUID") != NULL && ctx_uuid != nil) {
					((void (*)(id, SEL, id))objc_msgSend)(item, sel_registerName("setSlotUuid:"), ctx_uuid);
				} else if (uuid_str != nil) {
					((void (*)(id, SEL, id))objc_msgSend)(item, sel_registerName("setSlotUuid:"), uuid_str);
				}
			}
			/* Ensure name is populated even if init left it nil */
			id cur_name = [item respondsToSelector:sel_registerName("name")] ?
			    ((id (*)(id, SEL))objc_msgSend)(item, sel_registerName("name")) : nil;
			if (cur_name == nil || ([cur_name isKindOfClass:[NSString class]] && [(NSString *)cur_name length] == 0)) {
				if ([item respondsToSelector:sel_registerName("setName:")]) {
					kvc_try(item, @"name", op);
				} else {
					Ivar iv_name = class_getInstanceVariable(item_cls, "_name");
					if (iv_name != NULL) {
						id *slot_ptr = (id *)((char *)(void *)item + ivar_getOffset(iv_name));
						if (*slot_ptr != op) {
							[*slot_ptr release];
							*slot_ptr = [op copy];
						}
					}
				}
			}
			/* Fallback ivar writes for read-only properties on CTCellularPlanItem */
			Ivar iv;
			if ((iv = class_getInstanceVariable(item_cls, "_isSelected")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				char *p = (char *)(void *)item + ivar_getOffset(iv);
				if (enc != NULL && (enc[0] == 'B' || enc[0] == 'c')) {
					*(BOOL *)p = YES;
				} else if (enc != NULL && enc[0] == '@') {
					id *optr = (id *)p;
					id yes_n = @YES;
					if (*optr != yes_n) {
						[*optr release];
						*optr = [yes_n retain];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_isSelectedState")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				char *p = (char *)(void *)item + ivar_getOffset(iv);
				if (enc != NULL && (enc[0] == 'B' || enc[0] == 'c')) {
					*(BOOL *)p = YES;
				} else if (enc != NULL && enc[0] == '@') {
					id *optr = (id *)p;
					id yes_n = @YES;
					if (*optr != yes_n) {
						[*optr release];
						*optr = [yes_n retain];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_isSimStateValid")) != NULL) {
				*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = YES;
			}
			if ((iv = class_getInstanceVariable(item_cls, "_isActiveDataPlan")) != NULL) {
				*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = (slot == g_data_slot);
			}
			if ((iv = class_getInstanceVariable(item_cls, "_isDefaultVoice")) != NULL) {
				*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = (slot == g_voice_slot);
			}
			if ((iv = class_getInstanceVariable(item_cls, "_isSelectedOverride")) != NULL) {
				set_plan_selected_ivar(item, g_sim_enabled[is_primary ? 0 : 1]);
			}
			if ((iv = class_getInstanceVariable(item_cls, "_label")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				if (enc != NULL && (strstr(enc, "NSString") != NULL || enc[0] == '@')) {
					id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
					if (*optr != lbl_name) {
						[*optr release];
						*optr = [lbl_name copy];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_shouldDisplay")) != NULL) {
				*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = YES;
			}
			if ((iv = class_getInstanceVariable(item_cls, "_shouldAppearDisabled")) != NULL) {
				*(BOOL *)((char *)(void *)item + ivar_getOffset(iv)) = NO;
			}
			if ((iv = class_getInstanceVariable(item_cls, "_companionSlotUuid")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				if (enc != NULL && strstr(enc, "NSUUID") != NULL && [ctx_uuid isKindOfClass:[NSUUID class]]) {
					id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
					if (*optr != ctx_uuid) {
						[*optr release];
						*optr = [ctx_uuid retain];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_companionSimLabelId")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				if (enc != NULL && (strstr(enc, "NSString") != NULL || enc[0] == '@')) {
					id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
					if (*optr != lbl_id) {
						[*optr release];
						*optr = [lbl_id copy];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_slotUuid")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
				if (enc != NULL && strstr(enc, "NSUUID") != NULL && [ctx_uuid isKindOfClass:[NSUUID class]]) {
					if (*optr != ctx_uuid) {
						[*optr release];
						*optr = [ctx_uuid retain];
					}
				} else if (uuid_str != nil && (enc == NULL || strstr(enc, "NSString") != NULL || enc[0] == '@')) {
					if (*optr != uuid_str) {
						[*optr release];
						*optr = [uuid_str copy];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_labelId")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				if (enc != NULL && (strstr(enc, "NSString") != NULL || enc[0] == '@')) {
					id *optr = (id *)((char *)(void *)item + ivar_getOffset(iv));
					if (*optr != lbl_id) {
						[*optr release];
						*optr = [lbl_id copy];
					}
				}
			}
			if ((iv = class_getInstanceVariable(item_cls, "_settingsMode")) != NULL) {
				const char *enc = ivar_getTypeEncoding(iv);
				if (enc != NULL && (enc[0] == 'q' || enc[0] == 'Q')) {
					*(long *)((char *)(void *)item + ivar_getOffset(iv)) = chosen_settings_mode;
				}
			}
			if (is_primary) {
				[the_plan_item release];
				the_plan_item = item;
			} else {
				[the_plan_item2 release];
				the_plan_item2 = item;
			}
			static int plan_diag_mask;
			int bit = is_primary ? 1 : 2;
			if ((plan_diag_mask & bit) == 0) {
				plan_diag_mask |= bit;
				long sm = [item respondsToSelector:sel_registerName("settingsMode")] ?
				    ((long (*)(id, SEL))objc_msgSend)(item, sel_registerName("settingsMode")) : -1L;
				long ty = [item respondsToSelector:sel_registerName("type")] ?
				    ((long (*)(id, SEL))objc_msgSend)(item, sel_registerName("type")) : -1L;
				BOOL sel_v = [item respondsToSelector:sel_registerName("isSelected")] ?
				    ((BOOL (*)(id, SEL))objc_msgSend)(item, sel_registerName("isSelected")) : NO;
				BOOL act_v = [item respondsToSelector:sel_registerName("isActiveDataPlan")] ?
				    ((BOOL (*)(id, SEL))objc_msgSend)(item, sel_registerName("isActiveDataPlan")) : NO;
				BOOL bkd_v = [item respondsToSelector:sel_registerName("isBackedByCellularPlan")] ?
				    ((BOOL (*)(id, SEL))objc_msgSend)(item, sel_registerName("isBackedByCellularPlan")) : NO;
				cell_log("plan: slot %d settingsMode=%ld type=%ld selected=%d activeData=%d backed=%d",
				    slot, sm, ty, sel_v ? 1 : 0, act_v ? 1 : 0, bkd_v ? 1 : 0);
			}
		}
	} @catch (NSException *e) {
		cell_log("plan: make_plan_item_for_slot(%d) EXCEPTION: %s (%s)",
		    slot, e.name.UTF8String, e.reason.UTF8String);
	}
	return is_primary ? the_plan_item : the_plan_item2;
}

static id
make_plan_item(void)
{
	return make_plan_item_for_slot(1);
}

static NSArray *
make_plan_items(void)
{
	id item1 = make_plan_item_for_slot(1);
	if (item1 == nil) {
		return @[];
	}
	if (has_sim2()) {
		id item2 = make_plan_item_for_slot(2);
		if (item2 != nil) {
			return @[ item1, item2 ];
		}
	}
	return @[ item1 ];
}

static id
make_data_status(void)
{
	BOOL attached = data_switch_on() && line_registered(data_line());
	int rcode = data_status_radio_code();
	if (the_data_status != nil) {
		if ([the_data_status respondsToSelector:sel_registerName("setRoamAllowed:")]) {
			kvc_try(the_data_status, @"roamAllowed", @(g_roaming_on));
		}
		if ([the_data_status respondsToSelector:sel_registerName("setAttached:")]) {
			kvc_try(the_data_status, @"attached", @(attached));
		}
		if ([the_data_status respondsToSelector:sel_registerName("setCellularDataPossible:")]) {
			kvc_try(the_data_status, @"cellularDataPossible", @(attached));
		}
		if ([the_data_status respondsToSelector:sel_registerName("setIndicator:")]) {
			kvc_try(the_data_status, @"indicator", @(rcode));
		}
		if ([the_data_status respondsToSelector:sel_registerName("setRadioTechnology:")]) {
			kvc_try(the_data_status, @"radioTechnology", @(rcode));
		}
		return the_data_status;
	}
	Class cls = objc_getClass("CTDataStatus");
	if (cls == Nil) {
		return nil;
	}
	@try {
		id ds = [[cls alloc] init];
		if (ds != nil) {
			if ([ds respondsToSelector:sel_registerName("setAttached:")]) kvc_try(ds, @"attached", @(attached));
			if ([ds respondsToSelector:sel_registerName("setCellularDataPossible:")]) kvc_try(ds, @"cellularDataPossible", @(attached));
			if ([ds respondsToSelector:sel_registerName("setInHomeCountry:")]) kvc_try(ds, @"inHomeCountry", @YES);
			if ([ds respondsToSelector:sel_registerName("setRoamAllowed:")]) kvc_try(ds, @"roamAllowed", @(g_roaming_on));
			if ([ds respondsToSelector:sel_registerName("setIndicator:")]) kvc_try(ds, @"indicator", @(rcode));
			if ([ds respondsToSelector:sel_registerName("setRadioTechnology:")]) kvc_try(ds, @"radioTechnology", @(rcode));
			the_data_status = [ds retain];
		}
	} @catch (NSException *e) {
		cell_log("plan: make_data_status EXCEPTION: %s", e.name.UTF8String);
	}
	return the_data_status;
}

static id
my_sim_status_dict(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	make_subscription();
	NSMutableDictionary *d = [NSMutableDictionary dictionary];
	NSString *st1 = sim_status_for_slot(1);
	[d setObject:st1 forKey:@1];
	if (the_context != nil) {
		id uuid = [the_context respondsToSelector:@selector(uuid)] ? [the_context performSelector:@selector(uuid)] : nil;
		if (uuid != nil) {
			[d setObject:st1 forKey:uuid];
		}
	}
	if (has_sim2() && the_context2 != nil) {
		NSString *st2 = sim_status_for_slot(2);
		[d setObject:st2 forKey:@2];
		id uuid2 = [the_context2 respondsToSelector:@selector(uuid)] ? [the_context2 performSelector:@selector(uuid)] : nil;
		if (uuid2 != nil) {
			[d setObject:st2 forKey:uuid2];
		}
	}
	return d;
}

static id
my_sub_info(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	make_subscription();
	return the_info;
}

static BOOL
my_slot_active(id self, SEL _cmd, long slot)
{
	(void)self;
	(void)_cmd;
	return (slot == 1 || slot == 2) && g_sim_enabled[slot - 1] && slot == g_data_slot;
}

static void
noop0(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
}

static void
noop_bool(id self, SEL _cmd, BOOL flag)
{
	(void)self;
	(void)_cmd;
	(void)flag;
}

static id (*orig_plan_items)(id, SEL);
static id
my_plan_items(id self, SEL _cmd)
{
	static int hits;
	(void)self;
	(void)_cmd;
	/* Never call orig_plan_items: acquiring PSUICellularPlanManagerCache's os_unfair_lock
	 * while already inside a cache getter triggers _os_unfair_lock_recursive_abort (esr f200b001). */
	NSArray *items = make_plan_items();
	if (hits++ < 3) {
		cell_log("Settings: -[PSUICellularPlanManagerCache planItems] -> %lu synthetic plan(s)",
		    (unsigned long)items.count);
	}
	return items;
}

static id
my_selected_plan_items(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	NSMutableArray *enabled = [NSMutableArray array];
	if (g_sim_enabled[0]) {
		id item1 = make_plan_item_for_slot(1);
		if (item1 != nil) {
			[enabled addObject:item1];
		}
	}
	if (has_sim2() && g_sim_enabled[1]) {
		id item2 = make_plan_item_for_slot(2);
		if (item2 != nil) {
			[enabled addObject:item2];
		}
	}
	return enabled;
}

static id (*orig_selected_plan)(id, SEL);
static id
my_selected_plan(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return make_plan_item_for_slot(g_data_slot);
}

static id
my_selected_plan_for_data(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return data_switch_on() ? make_plan_item_for_slot(g_data_slot) : nil;
}

static void
my_cache_set_selected_plan_for_data(id self, SEL _cmd, id item)
{
	(void)self;
	(void)_cmd;
	if (item == nil) {
		data_switch_set(NO, "PSUICellularPlanManagerCache setSelectedPlanItemForData: nil");
		return;
	}
	int slot = (item == the_plan_item2 || slot_from_any(item) == 2) ? 2 : 1;
	set_data_slot(slot, "PSUICellularPlanManagerCache setSelectedPlanItemForData:");
	data_switch_set(YES, "PSUICellularPlanManagerCache setSelectedPlanItemForData:");
}

static BOOL
ret_no_arg(id self, SEL _cmd, id arg)
{
	(void)self;
	(void)_cmd;
	(void)arg;
	return NO;
}

static id
my_empty_array(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return @[];
}

static int
slot_from_plan_ref(id ref)
{
	if (ref == nil) {
		return 1;
	}
	@try {
		if ([ref respondsToSelector:sel_registerName("iccid")]) {
			id ic = ((id (*)(id, SEL))objc_msgSend)(ref, sel_registerName("iccid"));
			NSString *ics = [ic isKindOfClass:[NSString class]] ? (NSString *)ic : nil;
			if (ics != nil && [ics rangeOfString:@"hakios-sim-2"].location != NSNotFound) {
				return 2;
			}
		}
		if ([ref respondsToSelector:sel_registerName("planId")]) {
			id pid = ((id (*)(id, SEL))objc_msgSend)(ref, sel_registerName("planId"));
			NSString *pids = [pid isKindOfClass:[NSString class]] ? (NSString *)pid : nil;
			if (pids != nil && ([pids rangeOfString:@"hakios-sim-2"].location != NSNotFound ||
			    [pids rangeOfString:@"000000000002"].location != NSNotFound)) {
				return 2;
			}
		}
		NSString *desc = [ref description];
		if (desc != nil && ([desc rangeOfString:@"hakios-sim-2"].location != NSNotFound ||
		    [desc rangeOfString:@"000000000002"].location != NSNotFound)) {
			return 2;
		}
	} @catch (NSException *e) {
		(void)e;
	}
	return 1;
}

static id
my_plan_from_ref(id self, SEL _cmd, id ref)
{
	static int hits;
	(void)self;
	if (ref == nil) {
		return nil;
	}
	NSArray *items = make_plan_items();
	if (items.count == 0) {
		return nil;
	}
	int slot = slot_from_plan_ref(ref);
	id res = (slot == 2 && items.count >= 2) ? [items objectAtIndex:1] : [items objectAtIndex:0];
	if (hits++ < 6) {
		NSString *desc = [ref description] ?: @"(nil)";
		if (desc.length > 140) desc = [desc substringToIndex:140];
		cell_log("Settings: %s ref=%s -> slot %d", sel_getName(_cmd), desc.UTF8String ?: "(nil)", slot);
	}
	return res;
}

static id
my_plan_for_sub_ctx(id self, SEL _cmd, id ctx)
{
	(void)self;
	(void)_cmd;
	NSArray *items = make_plan_items();
	if (items.count == 0) {
		return nil;
	}
	long slot = 1;
	if (ctx != nil && [ctx respondsToSelector:@selector(slotID)]) {
		slot = ((long (*)(id, SEL))objc_msgSend)(ctx, @selector(slotID));
	}
	return (slot == 2 && items.count >= 2) ? [items objectAtIndex:1] : [items objectAtIndex:0];
}

static id
my_sub_ctx_for_plan(id self, SEL _cmd, id plan, id cached)
{
	(void)self;
	(void)_cmd;
	(void)cached;
	make_subscription();
	if (plan != nil && the_plan_item2 != nil && plan == the_plan_item2 && the_context2 != nil) {
		return the_context2;
	}
	return the_context;
}

static id
my_sub_ctx_for_plan_1arg(id self, SEL _cmd, id plan)
{
	return my_sub_ctx_for_plan(self, _cmd, plan, nil);
}

static void
probe_all_methods(const char *cname, unsigned limit)
{
	Class cls = objc_getClass(cname);
	if (cls == Nil) {
		return;
	}
	unsigned n = 0;
	Method *ms = class_copyMethodList(cls, &n);
	if (ms == NULL) {
		return;
	}
	char buf[384];
	size_t off = (size_t)snprintf(buf, sizeof(buf), "all-methods %s (%u):", cname, n);
	unsigned shown = 0;
	for (unsigned i = 0; i < n && i < limit; i++) {
		const char *sn = sel_getName(method_getName(ms[i]));
		if (sn == NULL) continue;
		int need = snprintf(NULL, 0, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
		if (off + (size_t)need + 2 >= sizeof(buf)) {
			cell_log("%s", buf);
			off = (size_t)snprintf(buf, sizeof(buf), "all-methods %s+:", cname);
			if (++shown >= 6) break;
		}
		off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
	}
	if (off > 0) {
		cell_log("%s", buf);
	}
	free(ms);
}

static id (*orig_plg_specifiers)(id, SEL);
static id
my_plg_specifiers(id self, SEL _cmd)
{
	static int on_hits, off_hits;
	id specs = orig_plg_specifiers != NULL ? orig_plg_specifiers(self, _cmd) : nil;
	BOOL is_priv = NO;
	@try {
		id pv = [self valueForKey:@"isPrivateNetworkPlansList"];
		if ([pv respondsToSelector:@selector(boolValue)]) is_priv = [pv boolValue];
	} @catch (NSException *e) {
		(void)e;
	}
	BOOL any_off = (!g_sim_enabled[0] || (has_sim2() && !g_sim_enabled[1]));
	BOOL should_log = any_off ? (off_hits++ < 6) : (on_hits++ < 6);
	unsigned long cnt = [specs isKindOfClass:[NSArray class]] ? (unsigned long)[(NSArray *)specs count] : 0UL;
	if (should_log) {
		cell_log("PLG specifiers: isPrivate=%d count=%lu s1=%d s2=%d",
		    is_priv ? 1 : 0, cnt, g_sim_enabled[0] ? 1 : 0, g_sim_enabled[1] ? 1 : 0);
	}
	if (!is_priv && [specs isKindOfClass:[NSArray class]]) {
		Class pc_cls = objc_getClass("PSUICellularPlanTableCell");
		BOOL zh = pref_is_zh();
		int row_idx = 0;
		for (id sp in (NSArray *)specs) {
			long ct = spec_cell_type(sp);
			id ident = [sp respondsToSelector:@selector(identifier)] ? [sp performSelector:@selector(identifier)] : nil;
			id nm = [sp respondsToSelector:@selector(name)] ? [sp performSelector:@selector(name)] : nil;
			id cc = nil;
			@try {
				if ([sp respondsToSelector:sel_registerName("propertyForKey:")]) {
					cc = ((id (*)(id, SEL, id))objc_msgSend)(sp, sel_registerName("propertyForKey:"), @"cellClass");
				}
			} @catch (NSException *e) {
				(void)e;
			}
			if (ct == 2L) {
				int slot = (row_idx == 1) ? 2 : 1;
				@try {
					id ref = nil;
					if ([sp respondsToSelector:sel_registerName("propertyForKey:")]) {
						ref = ((id (*)(id, SEL, id))objc_msgSend)(sp, sel_registerName("propertyForKey:"),
						    @"PSUICellularPlanReference");
					}
					if (ref != nil) {
						int resolved = known_plan_slot(ref);
						if (resolved) slot = resolved;
					} else if ([sp respondsToSelector:sel_registerName("properties")]) {
						id props = ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("properties"));
						if ([props isKindOfClass:[NSDictionary class]]) {
							for (id pk in (NSDictionary *)props) {
								if (slot_from_plan_ref([(NSDictionary *)props objectForKey:pk]) == 2) {
									slot = 2;
									break;
								}
							}
						}
					} else if ([ident isKindOfClass:[NSString class]] &&
					    [(NSString *)ident rangeOfString:@"hakios-sim-2"].location != NSNotFound) {
						slot = 2;
					}
				} @catch (NSException *e) {
					(void)e;
				}
				NSString *want_name = zh ? (slot == 2 ? @"副号" : @"主号") : (slot == 2 ? @"Secondary" : @"Primary");
				if (nm == nil || ![nm isKindOfClass:[NSString class]] || [(NSString *)nm length] == 0 ||
				    [(NSString *)nm rangeOfString:@"(null)"].location != NSNotFound) {
					if ([sp respondsToSelector:sel_registerName("setName:")]) {
						((void (*)(id, SEL, id))objc_msgSend)(sp, sel_registerName("setName:"), want_name);
						nm = want_name;
					}
				}
				if (pc_cls != Nil && cc != pc_cls &&
				    [sp respondsToSelector:sel_registerName("setProperty:forKey:")]) {
					((void (*)(id, SEL, id, id))objc_msgSend)(sp, sel_registerName("setProperty:forKey:"),
					    pc_cls, @"cellClass");
					cc = pc_cls;
				}
				objc_setAssociatedObject(sp, &plan_slot_key, @(slot), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
				row_idx++;
			}
			if (should_log) {
				cell_log("PLG spec cls=%s cellType=%ld", cc ? class_getName((Class)cc) : "(nil)", ct);
			}
		}
	}
	return specs;
}

static NSString *
label_text_of(id cell, const char *key)
{
	NSString *txt = nil;
	@try {
		id lbl = [cell valueForKey:[NSString stringWithUTF8String:key]];
		if (lbl != nil && [lbl respondsToSelector:sel_registerName("text")]) {
			id t = ((id (*)(id, SEL))objc_msgSend)(lbl, sel_registerName("text"));
			if ([t isKindOfClass:[NSString class]]) txt = (NSString *)t;
		}
	} @catch (NSException *e) {
		(void)e;
	}
	return txt;
}

static BOOL
set_label_text_of(id cell, const char *key, NSString *val)
{
	if (val == nil) return NO;
	@try {
		id lbl = [cell valueForKey:[NSString stringWithUTF8String:key]];
		if (lbl != nil && [lbl respondsToSelector:sel_registerName("setText:")]) {
			((void (*)(id, SEL, id))objc_msgSend)(lbl, sel_registerName("setText:"), val);
			return YES;
		}
	} @catch (NSException *e) {
		(void)e;
	}
	return NO;
}

static int
view_is_hidden_of(id cell, const char *key)
{
	@try {
		id v = [cell valueForKey:[NSString stringWithUTF8String:key]];
		if (v != nil && [v respondsToSelector:sel_registerName("isHidden")]) {
			return ((BOOL (*)(id, SEL))objc_msgSend)(v, sel_registerName("isHidden")) ? 1 : 0;
		}
	} @catch (NSException *e) {
		(void)e;
	}
	return -1;
}

static BOOL
set_view_visible_of(id cell, const char *key, BOOL visible)
{
	@try {
		id v = [cell valueForKey:[NSString stringWithUTF8String:key]];
		if (v == nil) return NO;
		if ([v respondsToSelector:sel_registerName("setHidden:")]) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(v, sel_registerName("setHidden:"), !visible);
		}
		if (visible && [v respondsToSelector:sel_registerName("setAlpha:")]) {
			((void (*)(id, SEL, double))objc_msgSend)(v, sel_registerName("setAlpha:"), 1.0);
		}
		return YES;
	} @catch (NSException *e) {
		(void)e;
	}
	return NO;
}

static void (*orig_plan_cell_refresh)(id, SEL, id);
static void
my_plan_cell_refresh(id self, SEL _cmd, id specifier)
{
	static int on_hits, off_hits;
	if (orig_plan_cell_refresh != NULL) {
		orig_plan_cell_refresh(self, _cmd, specifier);
	}
	int slot = 1;
	@try {
		id ref = nil;
		if (specifier != nil && [specifier respondsToSelector:sel_registerName("propertyForKey:")]) {
			ref = ((id (*)(id, SEL, id))objc_msgSend)(specifier, sel_registerName("propertyForKey:"),
			    @"PSUICellularPlanReference");
		}
		if (ref != nil) {
			slot = slot_from_plan_ref(ref);
		} else if (specifier != nil) {
			if ([specifier respondsToSelector:sel_registerName("properties")]) {
				id props = ((id (*)(id, SEL))objc_msgSend)(specifier, sel_registerName("properties"));
				if ([props isKindOfClass:[NSDictionary class]]) {
					for (id pk in (NSDictionary *)props) {
						id pv = [(NSDictionary *)props objectForKey:pk];
						if (slot_from_plan_ref(pv) == 2) {
							slot = 2;
							break;
						}
					}
				}
			}
			if (slot != 2) {
				NSString *ident = [specifier respondsToSelector:@selector(identifier)] ?
				    [specifier performSelector:@selector(identifier)] : nil;
				NSString *sdesc = [specifier description];
				if ((ident != nil && [ident rangeOfString:@"hakios-sim-2"].location != NSNotFound) ||
				    (sdesc != nil && ([sdesc rangeOfString:@"hakios-sim-2"].location != NSNotFound ||
				    [sdesc rangeOfString:@"000000000002"].location != NSNotFound))) {
					slot = 2;
				}
			}
		}
	} @catch (NSException *e) {
		(void)e;
	}
	NSString *b_norm = label_text_of(self, "_badgeView");
	NSString *b_cent = label_text_of(self, "_centeredBadgeView");
	NSString *n_norm = label_text_of(self, "_nameLabel");
	NSString *n_cent = label_text_of(self, "_centeredNameLabel");
	NSString *n_txt = label_text_of(self, "textLabel");
	NSString *num_before = label_text_of(self, "_numberLabel");
	NSString *st_lbl = label_text_of(self, "_statusLabel");
	NSString *st_det = label_text_of(self, "detailTextLabel");

	NSString *b_any = b_norm ?: b_cent;
	NSString *n_any = n_norm ?: n_cent ?: n_txt;
	if ((b_any != nil && ([b_any isEqualToString:@"副"] || [b_any isEqualToString:@"S"])) ||
	    (n_any != nil && ([n_any rangeOfString:@"副号"].location != NSNotFound ||
	    [n_any rangeOfString:@"Secondary"].location != NSNotFound))) {
		slot = 2;
	}
	BOOL zh = pref_is_zh();
	if (specifier != nil) objc_setAssociatedObject(specifier, &plan_slot_key, @(slot), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	BOOL on_now = g_sim_enabled[(slot == 2) ? 1 : 0];
	NSString *want_badge = zh ? (slot == 2 ? @"副" : @"主") : (slot == 2 ? @"S" : @"P");
	NSString *want_name = zh ? (slot == 2 ? @"副号" : @"主号") : (slot == 2 ? @"Secondary" : @"Primary");
	NSString *want_st = on_now ? (zh ? @"打开" : @"On") : (zh ? @"关闭" : @"Off");

	BOOL fixed = NO;
	if (b_norm == nil || b_norm.length == 0 || [b_norm rangeOfString:@"(null)"].location != NSNotFound) {
		if (set_label_text_of(self, "_badgeView", want_badge)) fixed = YES;
	}
	if (b_cent == nil || b_cent.length == 0 || [b_cent rangeOfString:@"(null)"].location != NSNotFound) {
		if (set_label_text_of(self, "_centeredBadgeView", want_badge)) fixed = YES;
	}
	if (n_norm == nil || n_norm.length == 0 || [n_norm rangeOfString:@"(null)"].location != NSNotFound) {
		if (set_label_text_of(self, "_nameLabel", want_name)) fixed = YES;
	}
	if (n_cent == nil || n_cent.length == 0 || [n_cent rangeOfString:@"(null)"].location != NSNotFound) {
		if (set_label_text_of(self, "_centeredNameLabel", want_name)) fixed = YES;
	}
	if (n_txt == nil || n_txt.length == 0 || [n_txt rangeOfString:@"(null)"].location != NSNotFound) {
		if (set_label_text_of(self, "textLabel", want_name)) fixed = YES;
	}
	{
		BOOL st_lbl_off = (st_lbl != nil && ([st_lbl isEqualToString:@"Off"] ||
		    [st_lbl isEqualToString:@"关闭"] || [st_lbl isEqualToString:@"已关闭"]));
		BOOL st_lbl_on = (st_lbl != nil && ([st_lbl isEqualToString:@"On"] ||
		    [st_lbl isEqualToString:@"打开"] || [st_lbl isEqualToString:@"已打开"]));
		if (st_lbl == nil || st_lbl.length == 0 || (on_now && st_lbl_off) || (!on_now && st_lbl_on)) {
			if (set_label_text_of(self, "_statusLabel", want_st)) fixed = YES;
		}
		BOOL st_det_off = (st_det != nil && ([st_det isEqualToString:@"Off"] ||
		    [st_det isEqualToString:@"关闭"] || [st_det isEqualToString:@"已关闭"]));
		BOOL st_det_on = (st_det != nil && ([st_det isEqualToString:@"On"] ||
		    [st_det isEqualToString:@"打开"] || [st_det isEqualToString:@"已打开"]));
		if (st_det == nil || st_det.length == 0 || (on_now && st_det_off) || (!on_now && st_det_on)) {
			if (set_label_text_of(self, "detailTextLabel", want_st)) fixed = YES;
		}
	}
	if (num_before != nil &&
	    ([num_before rangeOfString:@"(null)"].location != NSNotFound ||
	     [num_before rangeOfString:@"123-4567-8900"].location != NSNotFound ||
	     [num_before rangeOfString:@"456-7890"].location != NSNotFound)) {
		NSString *op = valid_operator_name_for_slot(slot) ?: @"";
		if (set_label_text_of(self, "_numberLabel", op)) fixed = YES;
	}

	int hB = view_is_hidden_of(self, "_badgeView");
	int hCB = view_is_hidden_of(self, "_centeredBadgeView");
	int hN = view_is_hidden_of(self, "_nameLabel");
	int hCN = view_is_hidden_of(self, "_centeredNameLabel");
	int hS = view_is_hidden_of(self, "_statusLabel");
	if (!on_now || (hN != 0 && hCN != 0)) {
		BOOL has_cent = NO;
		BOOL has_norm = NO;
		@try {
			has_cent = ([self valueForKey:@"_centeredNameLabel"] != nil);
		} @catch (NSException *e) {
			(void)e;
		}
		@try {
			has_norm = ([self valueForKey:@"_nameLabel"] != nil);
		} @catch (NSException *e) {
			(void)e;
		}
		if (has_cent) {
			set_label_text_of(self, "_centeredBadgeView", want_badge);
			set_label_text_of(self, "_centeredNameLabel", want_name);
			set_label_text_of(self, "_statusLabel", want_st);
			set_view_visible_of(self, "_centeredBadgeView", YES);
			set_view_visible_of(self, "_centeredNameLabel", YES);
			set_view_visible_of(self, "_statusLabel", YES);
			set_view_visible_of(self, "_badgeView", NO);
			set_view_visible_of(self, "_nameLabel", NO);
			set_view_visible_of(self, "_numberLabel", NO);
			fixed = YES;
		} else if (has_norm) {
			set_label_text_of(self, "_badgeView", want_badge);
			set_label_text_of(self, "_nameLabel", want_name);
			set_label_text_of(self, "_statusLabel", want_st);
			set_view_visible_of(self, "_badgeView", YES);
			set_view_visible_of(self, "_nameLabel", YES);
			set_view_visible_of(self, "_statusLabel", YES);
			set_view_visible_of(self, "_numberLabel", NO);
			fixed = YES;
		} else {
			set_label_text_of(self, "textLabel", want_name);
			set_label_text_of(self, "detailTextLabel", want_st);
			set_view_visible_of(self, "textLabel", YES);
			set_view_visible_of(self, "detailTextLabel", YES);
			fixed = YES;
		}
		if ([self respondsToSelector:sel_registerName("setNeedsLayout")]) {
			((void (*)(id, SEL))objc_msgSend)(self, sel_registerName("setNeedsLayout"));
		}
	}

	if ((!on_now && off_hits++ < 12) || (on_now && on_hits++ < 6)) {
		cell_log("PlanCell cls=%s slot=%d on=%d hB=%d hCB=%d hN=%d hCN=%d hS=%d fixed=%d",
		    object_getClassName(self), slot, on_now ? 1 : 0, hB, hCB, hN, hCN, hS, fixed ? 1 : 0);
	}
}

static BOOL
my_plan_item_is_selected(id self, SEL _cmd)
{
	(void)_cmd;
	if (the_plan_item2 != nil && self == the_plan_item2) {
		return g_sim_enabled[1];
	}
	if (the_plan_item != nil && self == the_plan_item) {
		return g_sim_enabled[0];
	}
	int slot = slot_from_plan_ref(self);
	return g_sim_enabled[(slot == 2) ? 1 : 0];
}

static void
plan_cache_notify_changed(void)
{
	Class cls = objc_getClass("PSUICellularPlanManagerCache");
	if (cls == Nil || ![cls respondsToSelector:sel_registerName("sharedInstance")]) {
		return;
	}
	@try {
		id inst = ((id (*)(id, SEL))objc_msgSend)(cls, sel_registerName("sharedInstance"));
		if (inst != nil && [inst respondsToSelector:sel_registerName("_planInfoDidChange")]) {
			((void (*)(id, SEL))objc_msgSend)(inst, sel_registerName("_planInfoDidChange"));
		}
	} @catch (NSException *e) {
		cell_log("Settings: _planInfoDidChange EXCEPTION: %s", e.name.UTF8String);
	}
}

static void
commit_line_settings(const char *how)
{
	BOOL all_off = !g_sim_enabled[0] && !g_sim_enabled[1];
	prefs_save();
	if (all_off || (!has_sim2() && !g_sim_enabled[0])) {
		data_switch_set(NO, "all SIM lines disabled");
	}
	sync_dsds_sysctls(how);
	sync_data_voice_prefs();
	set_plan_selected_ivar(the_plan_item, g_sim_enabled[0]);
	set_plan_selected_ivar(the_plan_item2, g_sim_enabled[1]);
	cell_log("DSDS settings: s1=%d s2=%d data=%d voice=%d (%s)",
	    g_sim_enabled[0], g_sim_enabled[1], g_data_slot, g_voice_slot, how);
	dispatch_async(dispatch_get_main_queue(), ^{
		plan_cache_notify_changed();
		[[NSNotificationCenter defaultCenter] postNotificationName:@"CTCellularPlanInfoDidChangeNotification" object:nil];
	});
	notify_cell_controllers();
}

static void
sim_line_set_enabled(int slot, BOOL enabled, const char *how)
{
	if ((slot != 1 && slot != 2) || (slot == 2 && !has_sim2())) {
		cell_log("Settings: unresolved line switch (%s), no change", how);
		return;
	}
	prefs_load();
	if (g_sim_enabled[slot - 1] == enabled) return;
	g_sim_enabled[slot - 1] = enabled;
	commit_line_settings(how);
}

static void
apply_enabled_plan_array(id items, const char *how)
{
	if (![items isKindOfClass:[NSArray class]]) return;
	BOOL selected[2] = { NO, NO };
	for (id it in (NSArray *)items) {
		int slot = known_plan_slot(it);
		if (!slot) return;
		selected[slot - 1] = YES;
	}
	prefs_load();
	g_sim_enabled[0] = selected[0];
	g_sim_enabled[1] = selected[1] && has_sim2();
	commit_line_settings(how);
}

static void
my_cache_set_selected_plan(id self, SEL _cmd, id item)
{
	(void)self;
	(void)_cmd;
	/* A cache selection is not a request to provision a disabled line. */
	cell_log("Settings: selected plan slot=%d (cache only)", known_plan_slot(item));
}

static void
my_cache_did_enable_plans(id self, SEL _cmd, id items)
{
	(void)self;
	(void)_cmd;
	(void)items;
	/* The cache observes the change. Only the explicit manager action writes it. */
	prefs_load();
	sync_data_voice_prefs();
}

static void
my_cpm_did_select_enable(id self, SEL _cmd, id item, BOOL enable, id completion)
{
	(void)self;
	(void)_cmd;
	int slot = known_plan_slot(item);
	sim_line_set_enabled(slot, enable, "CTCellularPlanManager didSelectPlanItem:isEnable:");
	if (completion != nil) {
		void (^blk)(BOOL, id) = completion;
		blk(YES, nil);
	}
}

static void
my_cpm_did_enable_plans(id self, SEL _cmd, id items, id completion)
{
	(void)self;
	(void)_cmd;
	apply_enabled_plan_array(items, "CTCellularPlanManager didEnablePlanItems:");
	if (completion != nil) {
		void (^blk)(BOOL, id) = completion;
		blk(YES, nil);
	}
}

static void
my_cpm_did_select_voice(id self, SEL _cmd, id item, id completion)
{
	(void)self;
	(void)_cmd;
	int slot = (item == the_plan_item2 || slot_from_any(item) == 2) ? 2 : 1;
	set_voice_slot(slot, "CTCellularPlanManager didSelectPlanForDefaultVoice:");
	if (completion != nil) {
		void (^blk)(BOOL, id) = completion;
		blk(YES, nil);
	}
}

static void
my_cpm_did_select_data(id self, SEL _cmd, id item, id completion)
{
	(void)self;
	(void)_cmd;
	int slot = (item == the_plan_item2 || slot_from_any(item) == 2) ? 2 : 1;
	set_data_slot(slot, "CTCellularPlanManager didSelectPlanForData:");
	data_switch_set(YES, "CTCellularPlanManager didSelectPlanForData:");
	if (completion != nil) {
		void (^blk)(BOOL, id) = completion;
		blk(YES, nil);
	}
}

static void
my_cpm_did_select_imessage(id self, SEL _cmd, id item, id completion)
{
	(void)self;
	(void)_cmd;
	(void)item;
	if (completion != nil) {
		void (^blk)(BOOL, id) = completion;
		blk(YES, nil);
	}
}

static id
my_get_data_status(id self, SEL _cmd, id ctx)
{
	(void)self;
	(void)_cmd;
	(void)ctx;
	return make_data_status();
}

static void
my_cpm_plan_items_async(id self, SEL _cmd, BOOL update, id completion)
{
	static int hits;
	(void)self;
	(void)_cmd;
	(void)update;
	NSArray *arr = make_plan_items();
	if (hits++ < 3) {
		cell_log("Settings: -[CTCellularPlanManager planItemsShouldUpdate:completion:] -> %lu item(s)", (unsigned long)arr.count);
	}
	if (completion != nil) {
		void (^blk)(id, id) = completion;
		blk(arr, nil);
	}
}

static id
my_cpm_plan_items_sync(id self, SEL _cmd, id *err_out)
{
	(void)self;
	(void)_cmd;
	if (err_out != NULL) *err_out = nil;
	return make_plan_items();
}

static void
my_cpm_dangling_async(id self, SEL _cmd, BOOL update, id completion)
{
	(void)self;
	(void)_cmd;
	(void)update;
	if (completion != nil) {
		void (^blk)(id, id) = completion;
		blk(@[], nil);
	}
}

static long
my_sim_hw_info(id self, SEL _cmd, id ctx)
{
	(void)self;
	(void)_cmd;
	(void)ctx;
	return 1; /* CTSimHardwareTypePhysical */
}

static id
my_carrier_name(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return valid_operator_name();
}

static id
my_plan_label(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	BOOL zh = pref_is_zh();
	return g_data_slot == 2 ? (zh ? @"副号" : @"Secondary") : (zh ? @"主号" : @"Primary");
}

static NSHashTable *g_cell_ctrls;

static void
track_cell_ctrl(id ctrl)
{
	if (ctrl == nil) {
		return;
	}
	if (g_cell_ctrls == nil) {
		g_cell_ctrls = [[NSHashTable weakObjectsHashTable] retain];
	}
	[g_cell_ctrls addObject:ctrl];
}

static void
sync_data_status_fields(void)
{
	if (the_data_status == nil) {
		return;
	}
	BOOL data_on = data_switch_on() && line_registered(data_line());
	int rcode = data_status_radio_code();
	if ([the_data_status respondsToSelector:sel_registerName("setRoamAllowed:")]) {
		kvc_try(the_data_status, @"roamAllowed", @(g_roaming_on));
	}
	if ([the_data_status respondsToSelector:sel_registerName("setAttached:")]) {
		kvc_try(the_data_status, @"attached", @(data_on));
	}
	if ([the_data_status respondsToSelector:sel_registerName("setCellularDataPossible:")]) {
		kvc_try(the_data_status, @"cellularDataPossible", @(data_on));
	}
	if ([the_data_status respondsToSelector:sel_registerName("setIndicator:")]) {
		kvc_try(the_data_status, @"indicator", @(rcode));
	}
	if ([the_data_status respondsToSelector:sel_registerName("setRadioTechnology:")]) {
		kvc_try(the_data_status, @"radioTechnology", @(rcode));
	}
}

static void
notify_cell_controllers(void)
{
	sync_data_status_fields();
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSNotificationCenter defaultCenter] postNotificationName:@"PSUICellularDataOptionsChangedNotification" object:nil];
		if (g_cell_ctrls == nil) {
			return;
		}
		for (id ctrl in [g_cell_ctrls allObjects]) {
			@try {
				if ([ctrl respondsToSelector:sel_registerName("reloadSpecifiers")]) {
					((void (*)(id, SEL))objc_msgSend)(ctrl, sel_registerName("reloadSpecifiers"));
				}
			} @catch (NSException *e) {
				cell_log("Settings: reloadSpecifiers EXCEPTION: %s", e.name.UTF8String);
			}
		}
	});
}

static id (*orig_data_options_detail)(id, SEL, id);
static id
my_data_options_detail(id self, SEL _cmd, id spec)
{
	static int hits;
	track_cell_ctrl(self);
	id res = orig_data_options_detail != NULL ? orig_data_options_detail(self, _cmd, spec) : nil;
	if (hits++ < 8) {
		cell_log("Settings: cellularDataOptionsDetailText -> \"%s\" (roam=%d data=%d)",
		    [res isKindOfClass:[NSString class]] ? [(NSString *)res UTF8String] : "(nil)",
		    g_roaming_on ? 1 : 0, data_switch_on() ? 1 : 0);
	}
	if ([res isKindOfClass:[NSString class]]) {
		NSString *s = (NSString *)res;
		BOOL is_zh = ([s rangeOfString:@"漫游"].location != NSNotFound ||
		    [s rangeOfString:@"关闭"].location != NSNotFound ||
		    [s rangeOfString:@"打开"].location != NSNotFound);
		if (g_roaming_on && ([s rangeOfString:@"已关闭"].location != NSNotFound ||
		    [s rangeOfString:@"Off"].location != NSNotFound)) {
			return is_zh ? @"漫游已打开" : @"Roaming On";
		}
		if (!g_roaming_on && ([s rangeOfString:@"已打开"].location != NSNotFound ||
		    [s rangeOfString:@"已开启"].location != NSNotFound ||
		    [s rangeOfString:@"On"].location != NSNotFound)) {
			return is_zh ? @"漫游已关闭" : @"Roaming Off";
		}
	}
	return res;
}

static void
my_ct_data_set(id self, SEL _cmd, BOOL on)
{
	(void)self;
	(void)_cmd;
	cell_log("Settings: ignored internal -[PSUICoreTelephonyDataCache setCellularDataEnabled:%d] (preserving kernel cellular_mode)",
	    on ? 1 : 0);
}

static BOOL
my_roaming_get(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return g_roaming_on;
}

static BOOL
my_roaming_get_ctx(id self, SEL _cmd, id ctx)
{
	(void)self;
	(void)_cmd;
	(void)ctx;
	return g_roaming_on;
}

static id
my_intl_data_access_dict(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	make_subscription();
	NSMutableDictionary *d = [NSMutableDictionary dictionary];
	NSNumber *val = @(g_roaming_on);
	[d setObject:val forKey:@1];
	if (the_context != nil) {
		[d setObject:val forKey:the_context];
		id uuid = [the_context respondsToSelector:@selector(uuid)] ? [the_context performSelector:@selector(uuid)] : nil;
		if (uuid != nil) {
			[d setObject:val forKey:uuid];
		}
	}
	if (the_context2 != nil) {
		[d setObject:val forKey:@2];
		[d setObject:val forKey:the_context2];
		id uuid2 = [the_context2 respondsToSelector:@selector(uuid)] ? [the_context2 performSelector:@selector(uuid)] : nil;
		if (uuid2 != nil) {
			[d setObject:val forKey:uuid2];
		}
	}
	return d;
}

static void
my_roaming_set(id self, SEL _cmd, BOOL on)
{
	(void)self;
	(void)_cmd;
	g_roaming_on = on;
	prefs_save();
	cell_log("Settings: Data Roaming -> %s", on ? "on" : "off");
	notify_cell_controllers();
}

static void
my_roaming_set_ctx(id self, SEL _cmd, id ctx, BOOL on)
{
	(void)self;
	(void)_cmd;
	(void)ctx;
	g_roaming_on = on;
	prefs_save();
	cell_log("Settings: Data Roaming (ctx) -> %s", on ? "on" : "off");
	notify_cell_controllers();
}

static BOOL
my_airplane_enabled(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return (kernel_mode() & MODE_AIRPLANE) != 0;
}

static void
probe_cell_methods(const char *cname)
{
	Class cls = objc_getClass(cname);
	if (cls == Nil) {
		return;
	}
	unsigned n = 0;
	Method *ms = class_copyMethodList(cls, &n);
	if (ms == NULL) {
		return;
	}
	char buf[384];
	size_t off = (size_t)snprintf(buf, sizeof(buf), "cell-methods %s (%u):", cname, n);
	unsigned shown = 0;
	for (unsigned i = 0; i < n; i++) {
		const char *sn = sel_getName(method_getName(ms[i]));
		if (sn == NULL) continue;
		if (strstr(sn, "SIM") == NULL && strstr(sn, "Sim") == NULL && strstr(sn, "sim") == NULL &&
		    strstr(sn, "Plan") == NULL && strstr(sn, "plan") == NULL && strstr(sn, "Data") == NULL &&
		    strstr(sn, "Sub") == NULL && strstr(sn, "Missing") == NULL && strstr(sn, "Cellular") == NULL) {
			continue;
		}
		int need = snprintf(NULL, 0, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
		if (off + (size_t)need + 2 >= sizeof(buf)) {
			cell_log("%s", buf);
			off = (size_t)snprintf(buf, sizeof(buf), "cell-methods %s+:", cname);
			if (++shown >= 5) break;
		}
		off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
	}
	if (off > 0) {
		cell_log("%s", buf);
	}
	free(ms);
}

static void
noop_arg(id self, SEL _cmd, id arg)
{
	(void)self;
	(void)_cmd;
	(void)arg;
}

static BOOL
my_supports(id self, SEL _cmd)
{
	static int told;
	if (told++ < 4) {
		cell_log("+[%s %s] -> YES (ours)", class_getName(self), sel_getName(_cmd));
	}
	return YES;
}

static BOOL
my_detail_enabled(id self, SEL _cmd)
{
	static int hits;
	BOOL on = data_switch_on();
	(void)self;
	(void)_cmd;
	if (hits++ < 4) {
		cell_log("+[PSCellularDataSettingsDetail isEnabled] -> %d", on ? 1 : 0);
	}
	return on;
}

static void
my_detail_set(id self, SEL _cmd, BOOL on)
{
	(void)self;
	(void)_cmd;
	data_switch_set(on, "+[PSCellularDataSettingsDetail setEnabled:]");
}

static id (*orig_spec_enabled)(id, SEL, id);

static NSString *
spec_title_for_value(NSDictionary *titles, id val)
{
	if (![titles isKindOfClass:[NSDictionary class]] || val == nil) {
		return nil;
	}
	id t = [titles objectForKey:val];
	return [t isKindOfClass:[NSString class]] ? (NSString *)t : nil;
}

static id
my_spec_enabled(id self, SEL _cmd, id specifier)
{
	static int last_slot = -1;
	static BOOL last_on = NO;
	static BOOL dumped_vals;
	prefs_load();
	BOOL on = data_switch_on();
	id sp = specifier != nil ? specifier : self;
	(void)_cmd;

	id values = (sp != nil && [sp respondsToSelector:sel_registerName("values")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("values")) : nil;
	id titles = (sp != nil && [sp respondsToSelector:sel_registerName("titleDictionary")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("titleDictionary")) : nil;

	if (!dumped_vals && [values isKindOfClass:[NSArray class]] && [(NSArray *)values count] > 0) {
		dumped_vals = YES;
		cell_log("PSUICellularDataSpecifier values=%s titles=%s",
		    [[values description] UTF8String] ?: "(nil)",
		    [[titles description] UTF8String] ?: "(nil)");
	}
	if ([values isKindOfClass:[NSArray class]] && [(NSArray *)values count] >= 2) {
		NSArray *arr = (NSArray *)values;
		int target_slot = (g_data_slot == 2 && has_sim2()) ? 2 : 1;
		id target_plan = make_plan_item_for_slot(target_slot);
		id target_ctx = context_for_slot(target_slot);
		id target_uuid = (target_ctx != nil && [target_ctx respondsToSelector:@selector(uuid)]) ?
		    [target_ctx performSelector:@selector(uuid)] : nil;
		NSString *target_ustr = [target_uuid respondsToSelector:@selector(UUIDString)] ?
		    [target_uuid performSelector:@selector(UUIDString)] : nil;
		NSString *kw_en = (target_slot == 2) ? @"Secondary" : @"Primary";
		NSString *kw_zh = (target_slot == 2) ? @"副号" : @"主号";
		id picked = nil;
		if (on) {
			for (id v in arr) {
				NSString *t = spec_title_for_value(titles, v);
				if (t != nil && ([t rangeOfString:kw_en].location != NSNotFound ||
				    [t rangeOfString:kw_zh].location != NSNotFound)) {
					picked = v;
					break;
				}
			}
			if (picked == nil) {
				for (id v in arr) {
					if ((target_plan != nil && v == target_plan) || (target_ustr != nil &&
					    [[v description] rangeOfString:target_ustr].location != NSNotFound)) {
						picked = v;
						break;
					}
				}
			}
			if (picked == nil) {
				NSUInteger idx = (target_slot == 2 && arr.count >= 2) ? 1 : 0;
				picked = [arr objectAtIndex:idx];
			}
		} else {
			for (id v in arr) {
				NSString *t = spec_title_for_value(titles, v);
				if (t != nil && ([t rangeOfString:@"Off"].location != NSNotFound ||
				    [t rangeOfString:@"关闭"].location != NSNotFound)) {
					picked = v;
					break;
				}
			}
			if (picked == nil) {
				picked = [arr lastObject];
			}
		}
		if (last_slot != target_slot || last_on != on) {
			last_slot = target_slot;
			last_on = on;
			cell_log("-[PSUICellularDataSpecifier %s] (dual-SIM picker on=%d slot=%d) -> %s",
			    sel_getName(_cmd), on ? 1 : 0, target_slot, [[picked description] UTF8String] ?: "(nil)");
		}
		return picked;
	}
	if (last_on != on || last_slot != 0) {
		last_slot = 0;
		last_on = on;
		cell_log("-[PSUICellularDataSpecifier %s] -> %d", sel_getName(_cmd), on ? 1 : 0);
	}
	return [NSNumber numberWithBool:on];
}

static Boolean
our_CTCellularDataPlanGetIsEnabled(void)
{
	static int hits;
	Boolean on = data_switch_on() ? true : false;
	if (hits++ < 4) {
		cell_log("CT C: CTCellularDataPlanGetIsEnabled() -> %d", on ? 1 : 0);
	}
	return on;
}

static uint64_t
our_CTServerConnectionGetCellularDataIsEnabled(void *conn, Boolean *isEnabled)
{
	static int hits;
	Boolean on = data_switch_on() ? true : false;
	(void)conn;
	if (isEnabled != NULL) {
		*isEnabled = on;
	}
	if (hits++ < 4) {
		cell_log("CT C: _CTServerConnectionGetCellularDataIsEnabled() -> %d", on ? 1 : 0);
	}
	return 0ULL; /* CTError { domain=0, error=0 } */
}

static uint64_t
our_CTServerConnectionSetCellularDataIsEnabled(void *conn, Boolean enabled)
{
	(void)conn;
	data_switch_set(enabled ? YES : NO, "_CTServerConnectionSetCellularDataIsEnabled");
	return 0ULL;
}

static void
install_ct_c_hooks(void)
{
	static BOOL done_get, done_sget, done_sget_np, done_sset;
	if (!done_get && dlsym(RTLD_DEFAULT, "CTCellularDataPlanGetIsEnabled") != NULL &&
	    mg_branch("CTCellularDataPlanGetIsEnabled", (const void *)our_CTCellularDataPlanGetIsEnabled)) {
		done_get = YES;
		cell_log("CT C: hooked CTCellularDataPlanGetIsEnabled");
	}
	if (!done_sget && dlsym(RTLD_DEFAULT, "_CTServerConnectionGetCellularDataIsEnabled") != NULL &&
	    mg_branch("_CTServerConnectionGetCellularDataIsEnabled", (const void *)our_CTServerConnectionGetCellularDataIsEnabled)) {
		done_sget = YES;
		cell_log("CT C: hooked _CTServerConnectionGetCellularDataIsEnabled");
	}
	if (!done_sget_np && dlsym(RTLD_DEFAULT, "CTServerConnectionGetCellularDataIsEnabled") != NULL &&
	    mg_branch("CTServerConnectionGetCellularDataIsEnabled", (const void *)our_CTServerConnectionGetCellularDataIsEnabled)) {
		done_sget_np = YES;
		cell_log("CT C: hooked CTServerConnectionGetCellularDataIsEnabled");
	}
	if (!done_sset && dlsym(RTLD_DEFAULT, "_CTServerConnectionSetCellularDataIsEnabled") != NULL &&
	    mg_branch("_CTServerConnectionSetCellularDataIsEnabled", (const void *)our_CTServerConnectionSetCellularDataIsEnabled)) {
		done_sset = YES;
		cell_log("CT C: hooked _CTServerConnectionSetCellularDataIsEnabled");
	}
}

static void
my_spec_set(id self, SEL _cmd, id value, id specifier)
{
	id values = (specifier != nil && [specifier respondsToSelector:sel_registerName("values")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(specifier, sel_registerName("values")) : nil;
	id titles = (specifier != nil && [specifier respondsToSelector:sel_registerName("titleDictionary")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(specifier, sel_registerName("titleDictionary")) : nil;
	if ([values isKindOfClass:[NSArray class]] && [(NSArray *)values count] >= 2) {
		NSString *t = spec_title_for_value(titles, value);
		BOOL is_off = (t != nil && ([t rangeOfString:@"Off"].location != NSNotFound ||
		    [t rangeOfString:@"关闭"].location != NSNotFound));
		if (t == nil && [value isKindOfClass:[NSString class]]) {
			NSString *vs = (NSString *)value;
			is_off = ([vs rangeOfString:@"Off"].location != NSNotFound ||
			    [vs rangeOfString:@"关闭"].location != NSNotFound);
		}
		if (value == nil) {
			is_off = YES;
		}
		if (is_off) {
			data_switch_set(NO, "Settings' Cellular Data picker: off");
		} else {
			int picked_slot = 1;
			if (t != nil && ([t rangeOfString:@"Secondary"].location != NSNotFound ||
			    [t rangeOfString:@"副号"].location != NSNotFound)) {
				picked_slot = 2;
			} else if (t != nil && ([t rangeOfString:@"Primary"].location != NSNotFound ||
			    [t rangeOfString:@"主号"].location != NSNotFound)) {
				picked_slot = 1;
			} else if ((the_plan_item2 != nil && value == the_plan_item2) || slot_from_any(value) == 2) {
				picked_slot = 2;
			} else if ([value isKindOfClass:[NSNumber class]] && [(NSArray *)values count] >= 3 &&
			    [value isEqual:[(NSArray *)values objectAtIndex:1]]) {
				picked_slot = 2;
			}
			cell_log("Settings: Cellular Data picker selected slot=%d val=%s title=%s",
			    picked_slot, [[value description] UTF8String] ?: "(nil)", t.UTF8String ?: "(nil)");
			set_data_slot(picked_slot, "Settings' Cellular Data picker");
			data_switch_set(YES, "Settings' Cellular Data picker: on");
		}
	} else if (![value respondsToSelector:@selector(boolValue)]) {
		cell_log("Cellular Data switch: flipped to %s: not a yes or no, nothing changed",
		    [[value description] UTF8String] ?: "nil");
	} else {
		BOOL on = [value boolValue];
		data_switch_set(on, on ? "Settings' Cellular Data switch: on" : "Settings' Cellular Data switch: off");
	}
	if ([self respondsToSelector:sel_registerName("updateCachedState")]) {
		((void (*)(id, SEL))objc_msgSend)(self, sel_registerName("updateCachedState"));
	}
	plan_cache_notify_changed();
	id host = [self respondsToSelector:sel_registerName("hostController")] ?
	    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("hostController")) : nil;
	if (host != nil) {
		track_cell_ctrl(host);
	}
	notify_cell_controllers();
	if (host != nil && [host respondsToSelector:sel_registerName("reloadSpecifier:")]) {
		dispatch_async(dispatch_get_main_queue(), ^{
			((void (*)(id, SEL, id))objc_msgSend)(host, sel_registerName("reloadSpecifier:"), self);
		});
	}
}

static SEL
spec_selector(id specifier, const char *name)
{
	Ivar iv;
	SEL sel = NULL;
	char under[32];

	if (specifier == nil) {
		return NULL;
	}
	snprintf(under, sizeof(under), "_%s", name);
	if ((iv = class_getInstanceVariable(object_getClass(specifier), name)) == NULL &&
	    (iv = class_getInstanceVariable(object_getClass(specifier), under)) == NULL) {
		return NULL;
	}
	memcpy(&sel, (char *)(void *)specifier + ivar_getOffset(iv), sizeof(sel));
	return sel;
}

static BOOL
is_data_switch(SEL sel)
{
	const char *name = sel != NULL ? sel_getName(sel) : NULL;

	return name != NULL && strstr(name, "CellularDataEnabled") != NULL && strstr(name, "App") == NULL &&
	    strstr(name, "Bundle") == NULL;
}

static BOOL
spec_is_dual_sim_picker(id sp)
{
	if (sp == nil) {
		return NO;
	}
	Class ds_cls = objc_getClass("PSUICellularDataSpecifier");
	if (ds_cls != Nil && [sp isKindOfClass:ds_cls]) {
		return YES;
	}
	if ([sp respondsToSelector:sel_registerName("values")]) {
		id vals = ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("values"));
		if ([vals isKindOfClass:[NSArray class]] && [(NSArray *)vals count] >= 2) {
			return YES;
		}
	}
	return NO;
}

static BOOL
spec_is_turn_on_line(id sp)
{
	if (sp == nil) {
		return NO;
	}
	const char *cn = class_getName(object_getClass(sp));
	if (cn != NULL && strstr(cn, "TurnOnThisLine") != NULL) {
		return YES;
	}
	NSString *nm = spec_name_str(sp);
	if (nm != nil && ([nm rangeOfString:@"启用此号码"].location != NSNotFound ||
	    [nm rangeOfString:@"Turn On This Line"].location != NSNotFound)) {
		return YES;
	}
	NSString *sid = spec_id_str(sp);
	if (sid != nil && ([sid rangeOfString:@"TURN_ON_THIS_LINE"].location != NSNotFound ||
	    [sid rangeOfString:@"PLAN_ENABLED"].location != NSNotFound ||
	    [sid rangeOfString:@"ENABLE_PLAN"].location != NSNotFound)) {
		return YES;
	}
	return NO;
}

/* Unlike legacy read-only lookups, unknown must never mean SIM 1 for a write. */
static int
known_plan_slot(id obj)
{
	if (!obj) return 0;
	if ([obj isKindOfClass:[NSString class]]) {
		if ([obj isEqual:@"hakios-sim-1"] || [obj isEqual:@"00000000-0000-0000-0000-000000000001"]) return 1;
		if ([obj isEqual:@"hakios-sim-2"] || [obj isEqual:@"00000000-0000-0000-0000-000000000002"]) return 2;
		return 0;
	}
	if (obj == the_context || obj == the_plan_item) return 1;
	if (obj == the_context2 || obj == the_plan_item2) return 2;
	NSNumber *tag = objc_getAssociatedObject(obj, &plan_slot_key);
	if (tag) return tag.intValue;
	@try {
		if ([obj respondsToSelector:@selector(slotID)]) {
			long slot = ((long (*)(id, SEL))objc_msgSend)(obj, @selector(slotID));
			if (slot == 1 || slot == 2) return (int)slot;
		}
		for (NSString *key in @[@"slotUuid", @"uuid", @"planId", @"iccid", @"identifier", @"name"]) {
			if (![obj respondsToSelector:NSSelectorFromString(key)]) continue;
			id v = [obj valueForKey:key];
			if ([v isKindOfClass:[NSUUID class]]) v = [v UUIDString];
			if (![v isKindOfClass:[NSString class]]) continue;
			if ([v isEqual:@"hakios-sim-2"] || [v isEqual:@"副号"] || [v isEqual:@"Secondary"] ||
			    [v isEqual:@"00000000-0000-0000-0000-000000000002"]) return 2;
			if ([v isEqual:@"hakios-sim-1"] || [v isEqual:@"主号"] || [v isEqual:@"Primary"] ||
			    [v isEqual:@"00000000-0000-0000-0000-000000000001"]) return 1;
		}
	} @catch (NSException *e) { (void)e; }
	return 0;
}

static int
slot_for_turn_on_spec(id sp)
{
	if (!sp) return 0;
	NSNumber *tag = objc_getAssociatedObject(sp, &plan_slot_key);
	if (tag) return tag.intValue;
	for (NSString *key in @[@"subscriptionContext", @"planItem", @"planReference", @"PSUICellularPlanReference",
	    @"specifier", @"parentSpecifier"]) {
		@try {
			if ([sp respondsToSelector:NSSelectorFromString(key)]) {
				int slot = known_plan_slot([sp valueForKey:key]);
				if (slot) return slot;
			}
			if ([sp respondsToSelector:sel_registerName("propertyForKey:")]) {
				id value = ((id (*)(id, SEL, id))objc_msgSend)(sp, sel_registerName("propertyForKey:"), key);
				int slot = known_plan_slot(value);
				if (slot) return slot;
			}
		} @catch (NSException *e) { (void)e; }
	}
	return known_plan_slot(sp);
}

static BOOL
spec_is_turn_off_cellular(id sp)
{
	if (sp == nil) {
		return NO;
	}
	NSString *nm = spec_name_str(sp);
	if (nm != nil && ([nm rangeOfString:@"关闭蜂窝网络"].location != NSNotFound ||
	    [nm rangeOfString:@"Turn Off Cellular"].location != NSNotFound)) {
		return YES;
	}
	NSString *sid = spec_id_str(sp);
	if (sid != nil && ([sid rangeOfString:@"TURN_OFF_CELLULAR"].location != NSNotFound ||
	    [sid rangeOfString:@"DISABLE_CELLULAR"].location != NSNotFound ||
	    [sid rangeOfString:@"DisableCellular"].location != NSNotFound)) {
		return YES;
	}
	return NO;
}

static id
filter_cellular_specifiers(id ctrl, const char *who, id res)
{
	if (![res isKindOfClass:[NSArray class]]) {
		return res;
	}
	NSArray *arr = (NSArray *)res;
	static NSMutableSet *dumped;
	if (dumped == nil) {
		dumped = [[NSMutableSet alloc] init];
	}
	NSString *key = [NSString stringWithUTF8String:who];
	BOOL do_dump = ![dumped containsObject:key];
	if (do_dump) {
		[dumped addObject:key];
	}
	NSMutableArray *out = [NSMutableArray arrayWithCapacity:arr.count];
	for (id sp in arr) {
		if (do_dump) {
			SEL gs = spec_selector(sp, "getter");
			SEL ss = spec_selector(sp, "setter");
			cell_log("SpecDump %s: cls=%s id=%s name=%s ct=%ld get=%s set=%s",
			    who,
			    class_getName(object_getClass(sp)),
			    (spec_id_str(sp) ?: @"(nil)").UTF8String,
			    (spec_name_str(sp) ?: @"(nil)").UTF8String,
			    spec_cell_type(sp),
			    gs != NULL ? sel_getName(gs) : "-",
			    ss != NULL ? sel_getName(ss) : "-");
		}
		if (spec_is_turn_on_line(sp)) {
			int slot = slot_for_turn_on_spec(ctrl);
			if (!slot) slot = slot_for_turn_on_spec(sp);
			if (slot) objc_setAssociatedObject(sp, &plan_slot_key, @(slot), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			if (do_dump) cell_log("DSDS detail %s slot=%d", who, slot);
		}
		if (spec_is_turn_off_cellular(sp)) {
			cell_log("Settings: hid spurious Turn Off Cellular row in %s", who);
			continue;
		}
		[out addObject:sp];
	}
	(void)ctrl;
	return out;
}

static void (*orig_set_pref)(id, SEL, id, id);
static void
my_set_pref(id self, SEL _cmd, id value, id specifier)
{
	if (spec_is_dual_sim_picker(specifier)) {
		track_cell_ctrl(self);
	}
	if (spec_is_turn_on_line(specifier) && [value respondsToSelector:@selector(boolValue)]) {
		int slot = slot_for_turn_on_spec(specifier);
		if (!slot) slot = slot_for_turn_on_spec(self);
		track_cell_ctrl(self);
		sim_line_set_enabled(slot, [value boolValue], "TurnOnThisLine-setPref");
		return;
	}
	SEL setter = spec_selector(specifier, "setter");

	if (!spec_is_dual_sim_picker(specifier) && is_data_switch(setter) && [value respondsToSelector:@selector(boolValue)]) {
		BOOL on = [value boolValue];

		data_switch_set(on, on ? "Settings' Cellular Data switch: on" : "Settings' Cellular Data switch: off");
		track_cell_ctrl(self);
		notify_cell_controllers();
		return;
	}
	orig_set_pref(self, _cmd, value, specifier);
}

static id (*orig_read_pref)(id, SEL, id);
static id
my_read_pref(id self, SEL _cmd, id specifier)
{
	if (spec_is_turn_on_line(specifier)) {
		prefs_load();
		int slot = slot_for_turn_on_spec(specifier);
		if (!slot) slot = slot_for_turn_on_spec(self);
		return @(slot != 0 && g_sim_enabled[slot - 1]);
	}
	if (!spec_is_dual_sim_picker(specifier) && is_data_switch(spec_selector(specifier, "getter"))) {
		return [NSNumber numberWithBool:data_switch_on()];
	}
	return orig_read_pref(self, _cmd, specifier);
}

/* Keep the Preferences switch cache consistent before the queued controller reload. */
static void
line_switch_cache(id sp, int slot)
{
	if (slot < 1 || slot > 2 || ![sp respondsToSelector:sel_registerName("setProperty:forKey:")]) return;
	((void (*)(id, SEL, id, id))objc_msgSend)(sp, sel_registerName("setProperty:forKey:"),
	    @(g_sim_enabled[slot - 1]), @"value");
}

static void (*orig_perform_setter)(id, SEL, id);
static void
my_perform_setter(id self, SEL _cmd, id value)
{
	if (spec_is_turn_on_line(self) && [value respondsToSelector:@selector(boolValue)]) {
		int slot = slot_for_turn_on_spec(self);
		sim_line_set_enabled(slot, [value boolValue], "TurnOnThisLine-spec");
		line_switch_cache(self, slot);
		return;
	}
	SEL setter = spec_selector(self, "setter");

	if (!spec_is_dual_sim_picker(self) && is_data_switch(setter) && [value respondsToSelector:@selector(boolValue)]) {
		BOOL on = [value boolValue];

		data_switch_set(on, on ? "Settings' Cellular Data switch (specifier): on" :
		    "Settings' Cellular Data switch (specifier): off");
		notify_cell_controllers();
		return;
	}
	orig_perform_setter(self, _cmd, value);
}

static id (*orig_perform_getter)(id, SEL);
static id
my_perform_getter(id self, SEL _cmd)
{
	if (spec_is_turn_on_line(self)) {
		prefs_load();
		int slot = slot_for_turn_on_spec(self);
		return @(slot != 0 && g_sim_enabled[slot - 1]);
	}
	if (!spec_is_dual_sim_picker(self) && is_data_switch(spec_selector(self, "getter"))) {
		return [NSNumber numberWithBool:data_switch_on()];
	}
	id res = orig_perform_getter(self, _cmd);
	if (data_switch_on() && [res isKindOfClass:[NSString class]] && !spec_is_dual_sim_picker(self)) {
		NSString *ident = spec_id_str(self);
		if ([ident isEqualToString:@"CELLULAR"] || [ident isEqualToString:@"MOBILE_DATA_SETTINGS_ID"]) {
			NSString *s = (NSString *)res;
			if ([s isEqualToString:@"关闭"] || [s caseInsensitiveCompare:@"Off"] == NSOrderedSame) {
				static BOOL logged_top_off;
				if (!logged_top_off) {
					logged_top_off = YES;
					SEL gs = spec_selector(self, "getter");
					cell_log("Settings: cleared stale top-level %s detail '%s' (getter=%s)",
					    ident.UTF8String, s.UTF8String, gs ? sel_getName(gs) : "-");
				}
				return @"";
			}
		}
	}
	return res;
}

static BOOL
sender_on(id sender, BOOL *known)
{
	*known = YES;
	if ([sender respondsToSelector:sel_registerName("isOn")]) {
		return ((BOOL (*)(id, SEL))objc_msgSend)(sender, sel_registerName("isOn"));
	}
	if ([sender respondsToSelector:@selector(boolValue)]) {
		return [sender boolValue];
	}
	*known = NO;
	return NO;
}

static void
my_cell_set_spec(id self, SEL _cmd, id value, id specifier)
{
	BOOL known, on = sender_on(value, &known);
	(void)specifier;

	if (!known) {
		return;
	}
	cell_log("Settings: -[%s %s]: %s", class_getName(object_getClass(self)), sel_getName(_cmd), on ? "on" : "off");
	data_switch_set(on, on ? "Settings' Cellular Data switch: on" : "Settings' Cellular Data switch: off");
}

/* A row turned off (its specifier's enabled property or its cell): for our two rows turned back on. */
static BOOL
ours_row(id specifier)
{
	id ident = [specifier respondsToSelector:@selector(identifier)] ? [specifier performSelector:@selector(identifier)] : nil;

	return [ident isKindOfClass:[NSString class]] &&
	    ([ident isEqualToString:@"CELLULAR"] || [ident isEqualToString:@"PERSONAL_HOTSPOT"] ||
	     [ident isEqualToString:@"MOBILE_DATA_SETTINGS_ID"] || [ident isEqualToString:@"CELLULAR_DATA"] ||
	     [ident isEqualToString:@"CELLULAR_DATA_OPTIONS"] || [ident isEqualToString:@"DATA_ROAMING"] ||
	     [ident isEqualToString:@"CELLULAR_DATA_SWITCH"]);
}

static void (*orig_set_property)(id, SEL, id, id);
static void
my_set_property(id self, SEL _cmd, id value, id key)
{
	if ([key isKindOfClass:[NSString class]] && [(NSString *)key isEqualToString:@"enabled"] &&
	    [value respondsToSelector:@selector(boolValue)] && ![value boolValue] && ours_row(self)) {
		value = [NSNumber numberWithBool:YES];
	}
	orig_set_property(self, _cmd, value, key);
}

static void (*orig_top_cell_refresh)(id, SEL, id);
static void
my_top_cell_refresh(id self, SEL _cmd, id specifier)
{
	orig_top_cell_refresh(self, _cmd, specifier);
	@try {
		if (specifier == nil) return;
		Class ptc = objc_getClass("PSUICellularPlanTableCell");
		if (ptc != Nil && [self isKindOfClass:ptc]) return;
		NSString *ident = spec_id_str(specifier);
		if (![ident isEqualToString:@"CELLULAR"] && ![ident isEqualToString:@"MOBILE_DATA_SETTINGS_ID"]) return;
		if (!data_switch_on()) return;
		id lbl = [self respondsToSelector:@selector(detailTextLabel)] ? [self performSelector:@selector(detailTextLabel)] : nil;
		id txt = [lbl respondsToSelector:@selector(text)] ? [lbl performSelector:@selector(text)] : nil;
		if ([txt isKindOfClass:[NSString class]] &&
		    ([(NSString *)txt isEqualToString:@"关闭"] || [(NSString *)txt caseInsensitiveCompare:@"Off"] == NSOrderedSame)) {
			static BOOL logged;
			if (!logged) {
				logged = YES;
				cell_log("Settings: cleared stale PSTableCell detail '%s' on %s", [(NSString *)txt UTF8String], ident.UTF8String);
			}
			((void (*)(id, SEL, id))objc_msgSend)(lbl, sel_registerName("setText:"), my_plan_label(nil, NULL));
		}
	} @catch (NSException *e) { (void)e; }
}

static long
my_ct_restricted_state(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return 2L; /* kCTCellularDataNotRestricted */
}

static BOOL
my_cc_available(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return (kernel_int("kern.hakios.cellular_sim_mask") & 3) != 0 && !(kernel_mode() & MODE_AIRPLANE);
}

static BOOL
my_cc_data_on(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return data_switch_on();
}

static void
hook_cc_dynamic_classes(void)
{
	static BOOL det_hooked, ct_data_hooked, cc_vc_hooked;
	if (!det_hooked) {
		Class det = objc_getClass("PSCellularDataSettingsDetail");
		if (det != Nil) {
			det_hooked = YES;
			cell_hook_meta(det, "deviceSupportsCellularData", "B16@0:8", (IMP)my_supports, NULL);
			cell_hook_meta(det, "isEnabled", "B16@0:8", (IMP)my_detail_enabled, NULL);
			cell_hook_meta(det, "setEnabled:", "v20@0:8B16", (IMP)my_detail_set, NULL);
		}
	}
	if (!ct_data_hooked) {
		Class ctd = objc_getClass("CTCellularData");
		if (ctd != Nil) {
			ct_data_hooked = YES;
			cell_hook(ctd, "restrictedState", "Q16@0:8", (IMP)my_ct_restricted_state, NULL);
			cell_log("CTCellularData restrictedState hooked -> 2 (not restricted)");
		}
	}
	if (!cc_vc_hooked) {
		Class vc = objc_getClass("CCUIConnectivityCellularDataViewController");
		if (vc != Nil) {
			cc_vc_hooked = YES;
			probe_all_methods("CCUIConnectivityCellularDataViewController", 40);
			cell_hook(vc, "isEnabled", "B16@0:8", (IMP)my_cc_available, NULL);
			cell_hook(vc, "isSelected", "B16@0:8", (IMP)my_cc_data_on, NULL);
		}
	}
}

static void (*orig_cell_enabled)(id, SEL, BOOL);
static void
my_cell_enabled(id self, SEL _cmd, BOOL enabled)
{
	if (!enabled) {
		id spec = [self respondsToSelector:@selector(specifier)] ? [self performSelector:@selector(specifier)] : nil;

		if (spec != nil && ours_row(spec)) {
			enabled = YES;
		}
	}
	orig_cell_enabled(self, _cmd, enabled);
}

static BOOL cells_scanned;
static BOOL allow_class_scan;

static void
hook_cellular_classes(void)
{
	static const char *const names[] = {
		"PSCellularDataSpecifier",
		"PSUICellularController",
		"PSUICellularDataListItemsController",
	};
	if (cells_scanned || !allow_class_scan) {
		return;
	}
	unsigned hooked = 0;
	for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		Class c = objc_getClass(names[i]);
		if (c == Nil) {
			continue;
		}
		Method m = class_getInstanceMethod(c, sel_registerName("setCellularDataEnabled:specifier:"));
		if (m != NULL) {
			method_setImplementation(m, (IMP)my_cell_set_spec);
			hooked++;
			cell_log("Settings: -[%s setCellularDataEnabled:specifier:] answered here", names[i]);
		}
	}
	if (hooked > 0) {
		cells_scanned = YES;
	}
}

static BOOL
my_dual_sim_capable(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return kernel_int("kern.hakios.cellular_sim2") > 0;
}

/* ---- Settings -> General -> About (PSGAboutDataSource): honest kernel-derived rows ---- */

static void (*orig_about_load_specifiers)(id, SEL);
static BOOL about_hooked;

static BOOL
pref_is_zh(void)
{
	NSArray *langs = [NSLocale preferredLanguages];
	NSString *first = (langs != nil && langs.count > 0) ? [langs objectAtIndex:0] : nil;
	return first != nil && [first hasPrefix:@"zh"];
}

static NSString *
about_radio_string(BOOL zh)
{
	int reg = kernel_int("kern.hakios.cellular_registered");
	int radio = kernel_int("kern.hakios.cellular_radio");
	if (reg == 0) {
		return zh ? @"无服务" : @"No Service";
	}
	if (radio == 12) return @"5G NR";
	if (radio == 8) return @"LTE";
	if (radio == 5) return @"UMTS";
	if (radio == 4) return @"GSM";
	return zh ? @"已注册" : @"Registered";
}

static id
hakios_about_spec_value(id self, SEL _cmd, id specifier)
{
	(void)self;
	(void)_cmd;
	NSString *key = spec_id_str(specifier);
	if ([key hasPrefix:@"HAKIOS_SIM1_"] || [key hasPrefix:@"HAKIOS_SIM2_"]) {
		int slot = [key hasPrefix:@"HAKIOS_SIM2_"] ? 2 : 1;
		int mask = kernel_int("kern.hakios.cellular_sim_mask");
		BOOL zh = pref_is_zh();
		if (!(mask & (1 << (slot - 1)))) return zh ? @"已关闭" : @"Off";
		if ([key hasSuffix:@"_RADIO"]) return about_radio_string(zh);
		if ([key hasSuffix:@"_CARRIER"]) return valid_operator_name();
		if ([key hasSuffix:@"_NETWORK"]) return kernel_int("kern.hakios.cellular_registered") ?
		    valid_operator_name() : (zh ? @"无服务" : @"No Service");
		int state = kernel_int(slot == 2 ? "kern.hakios.cellular_sim2" : "kern.hakios.cellular_sim1");
		if (state >= 2) return zh ? @"就绪" : @"Ready";
		if (state == 1) return zh ? @"已检测到" : @"Detected";
		return zh ? @"无 SIM 卡" : @"No SIM";
	}
	if (specifier != nil && [specifier respondsToSelector:sel_registerName("propertyForKey:")]) {
		return ((id (*)(id, SEL, id))objc_msgSend)(specifier, sel_registerName("propertyForKey:"), @"value");
	}
	return nil;
}

static id
make_about_kv_spec(id target, NSString *ident, NSString *name, NSString *val)
{
	Class sp_cls = objc_getClass("PSSpecifier");
	if (sp_cls == Nil || val == nil) {
		return nil;
	}
	SEL mk = sel_registerName("preferenceSpecifierNamed:target:set:get:detail:cell:edit:");
	if (![sp_cls respondsToSelector:mk]) {
		return nil;
	}
	/* PSTitleValueCell == 4 */
	id sp = ((id (*)(id, SEL, id, id, SEL, SEL, Class, long, Class))objc_msgSend)(
	    sp_cls, mk, name, target, NULL, sel_registerName("hakios_about_value:"), Nil, 4L, Nil);
	if (sp != nil) {
		if ([sp respondsToSelector:sel_registerName("setIdentifier:")]) {
			((void (*)(id, SEL, id))objc_msgSend)(sp, sel_registerName("setIdentifier:"), ident);
		}
		if ([sp respondsToSelector:sel_registerName("setProperty:forKey:")]) {
			((void (*)(id, SEL, id, id))objc_msgSend)(sp, sel_registerName("setProperty:forKey:"), val, @"value");
		}
	}
	return sp;
}

static id
spec_id_str(id sp)
{
	if (sp == nil) return nil;
	if ([sp respondsToSelector:sel_registerName("identifier")]) {
		id s = ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("identifier"));
		if ([s isKindOfClass:[NSString class]]) return s;
	}
	return nil;
}

static id
spec_name_str(id sp)
{
	if (sp == nil) return nil;
	if ([sp respondsToSelector:sel_registerName("name")]) {
		id s = ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("name"));
		if ([s isKindOfClass:[NSString class]]) return s;
	}
	return nil;
}

static long
spec_cell_type(id sp)
{
	Ivar iv = sp != nil ? class_getInstanceVariable(object_getClass(sp), "cellType") : NULL;
	if (iv == NULL && sp != nil) {
		iv = class_getInstanceVariable(object_getClass(sp), "_cellType");
	}
	if (iv != NULL) {
		const char *enc = ivar_getTypeEncoding(iv);
		char *addr = (char *)(void *)sp + ivar_getOffset(iv);
		if (enc != NULL && (enc[0] == 'q' || enc[0] == 'Q')) {
			long v = 0;
			memcpy(&v, addr, sizeof(v));
			return v;
		}
		if (enc != NULL && (enc[0] == 'i' || enc[0] == 'I')) {
			int v = 0;
			memcpy(&v, addr, sizeof(v));
			return (long)v;
		}
	}
	return -1L;
}

static BOOL
spec_is_sim_group(id sp, int slot)
{
	NSString *ident = spec_id_str(sp) ?: @"";
	NSString *name = spec_name_str(sp) ?: @"";
	long ct = spec_cell_type(sp);
	if (ct != 0L && ct != -1L) {
		return NO;
	}
	if (slot == 1) {
		return [name rangeOfString:@"Front SIM"].location != NSNotFound ||
		    [name rangeOfString:@"正面"].location != NSNotFound ||
		    [ident rangeOfString:@"PHYSICAL_SIM_1"].location != NSNotFound ||
		    [ident rangeOfString:@"SIM_SLOT_1"].location != NSNotFound ||
		    [ident rangeOfString:@"FRONT_SIM"].location != NSNotFound;
	}
	return [name rangeOfString:@"Back SIM"].location != NSNotFound ||
	    [name rangeOfString:@"背面"].location != NSNotFound ||
	    [ident rangeOfString:@"PHYSICAL_SIM_2"].location != NSNotFound ||
	    [ident rangeOfString:@"SIM_SLOT_2"].location != NSNotFound ||
	    [ident rangeOfString:@"BACK_SIM"].location != NSNotFound;
}

static void
my_about_load_specifiers(id self, SEL _cmd)
{
	@try {
		if (orig_about_load_specifiers != NULL) {
			orig_about_load_specifiers(self, _cmd);
		}
		id raw = [self respondsToSelector:sel_registerName("specifiers")] ?
		    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("specifiers")) : nil;
		if (raw == nil) {
			Ivar iv = class_getInstanceVariable(object_getClass(self), "_specifiers");
			if (iv != NULL) {
				raw = *(id *)((char *)(void *)self + ivar_getOffset(iv));
			}
		}
		if (![raw isKindOfClass:[NSMutableArray class]] || [(NSMutableArray *)raw count] == 0) {
			cell_log("About: loadSpecifiers left _specifiers %s (count=%lu)",
			    raw != nil ? object_getClassName(raw) : "nil",
			    [raw respondsToSelector:@selector(count)] ?
			        (unsigned long)((NSUInteger (*)(id, SEL))objc_msgSend)(raw, sel_registerName("count")) : 0UL);
			return;
		}
		NSMutableArray *list = (NSMutableArray *)raw;
		/* Rebuild only our rows when Preferences reuses its cached list. */
		for (NSInteger i = (NSInteger)list.count - 1; i >= 0; --i) {
			NSString *key = spec_id_str([list objectAtIndex:(NSUInteger)i]);
			if ([key hasPrefix:@"HAKIOS_SIM1_"] || [key hasPrefix:@"HAKIOS_SIM2_"])
				[list removeObjectAtIndex:(NSUInteger)i];
		}
		static BOOL dumped_about;
		if (!dumped_about) {
			dumped_about = YES;
			NSUInteger limit = list.count < 40 ? list.count : 40;
			cell_log("About: PSGAboutDataSource loadSpecifiers (%lu total, showing %lu):",
			    (unsigned long)list.count, (unsigned long)limit);
			for (NSUInteger i = 0; i < limit; i++) {
				id sp = [list objectAtIndex:i];
				NSString *id_s = spec_id_str(sp) ?: @"(nil)";
				NSString *nm_s = spec_name_str(sp) ?: @"(nil)";
				cell_log("About[%lu]: id=%s name=%s cell=%ld",
				    (unsigned long)i, id_s.UTF8String, nm_s.UTF8String, spec_cell_type(sp));
			}
		}

		BOOL zh = pref_is_zh();
		NSString *bb = baseband_version_string();
		int reg = kernel_int("kern.hakios.cellular_registered");
		int sim1 = kernel_int("kern.hakios.cellular_sim1");
		int sim2 = kernel_int("kern.hakios.cellular_sim2");
		int sim_mask = 3;
		{
			int mv = 0;
			size_t mlen = sizeof(mv);
			if (sysctlbyname("kern.hakios.cellular_sim_mask", &mv, &mlen, NULL, 0) == 0) {
				sim_mask = mv;
			}
		}
		BOOL sim1_on = (sim_mask & 1) != 0;
		BOOL sim2_on = (sim_mask & 2) != 0;
		NSString *off_str = zh ? @"已关闭" : @"Off";
		NSString *op = valid_operator_name();
		NSString *net_val = (reg != 0) ? op : (zh ? @"无服务" : @"No Service");
		NSString *radio_val = about_radio_string(zh);
		BOOL has_modem = NO;
		BOOL has_hakios_sim1 = NO;
		BOOL has_hakios_sim2 = NO;
		NSUInteger carrier_lock_idx = NSNotFound;
		NSUInteger front_idx = NSNotFound;
		NSUInteger back_idx = NSNotFound;
		NSUInteger cert_idx = NSNotFound;

		for (NSUInteger i = 0; i < list.count; i++) {
			id sp = [list objectAtIndex:i];
			NSString *id_s = spec_id_str(sp) ?: @"";
			NSString *nm_s = spec_name_str(sp) ?: @"";
			if ([id_s isEqualToString:@"HAKIOS_SIM1_NETWORK"]) {
				has_hakios_sim1 = YES;
			}
			if ([id_s isEqualToString:@"HAKIOS_SIM2_NETWORK"]) {
				has_hakios_sim2 = YES;
			}
			if ([id_s isEqualToString:@"MODEM_VERSION"] ||
			    [nm_s isEqualToString:@"Modem Firmware"] ||
			    [nm_s isEqualToString:@"调制解调器固件"]) {
				has_modem = YES;
				if (bb != nil && [sp respondsToSelector:sel_registerName("setProperty:forKey:")]) {
					((void (*)(id, SEL, id, id))objc_msgSend)(sp, sel_registerName("setProperty:forKey:"), bb, @"value");
				}
			}
			if ([id_s rangeOfString:@"CARRIER_LOCK"].location != NSNotFound ||
			    [nm_s isEqualToString:@"Carrier Lock"] ||
			    [nm_s isEqualToString:@"运营商锁"]) {
				carrier_lock_idx = i;
			}
			if (front_idx == NSNotFound && spec_is_sim_group(sp, 1)) {
				front_idx = i;
			}
			if (back_idx == NSNotFound && spec_is_sim_group(sp, 2)) {
				back_idx = i;
			}
			if (cert_idx == NSNotFound && ([id_s rangeOfString:@"CERT_TRUST"].location != NSNotFound ||
			    [nm_s isEqualToString:@"Certificate Trust Settings"] ||
			    [nm_s isEqualToString:@"证书信任设置"])) {
				cert_idx = i;
			}
		}

		/* Ensure Back SIM rows are populated cleanly in place when sim2 >= 1 (reverse insert order). */
		if (back_idx != NSNotFound && has_sim2() && !has_hakios_sim2) {
			BOOL has_child = (back_idx + 1 < list.count && spec_cell_type([list objectAtIndex:back_idx + 1]) != 0L);
			if (!has_child) {
				int reg2 = kernel_int("kern.hakios.cellular_registered2");
				int radio2 = kernel_int("kern.hakios.cellular_radio2");
				NSString *op2 = valid_operator_name_for_slot(2);
				NSString *net2 = (reg2 != 0) ? op2 : (zh ? @"无服务" : @"No Service");
				NSString *rad2 = (radio2 == 12) ? @"5G NR" : (radio2 == 8) ? @"LTE" :
				    (radio2 == 5) ? @"3G" : (radio2 == 4) ? @"2G" : (zh ? @"无" : @"None");
				NSString *s2_net = sim2_on ? net2 : off_str;
				NSString *s2_op = sim2_on ? op2 : off_str;
				NSString *s2_radio = sim2_on ? rad2 : off_str;
				NSString *s2_status = !sim2_on ? off_str :
				    ((sim2 >= 2) ? (zh ? @"就绪" : @"Ready") : (zh ? @"已检测到" : @"Detected"));
				id r1 = make_about_kv_spec(self, @"HAKIOS_SIM2_NETWORK", zh ? @"网络" : @"Network", s2_net);
				id r2 = make_about_kv_spec(self, @"HAKIOS_SIM2_CARRIER", zh ? @"运营商" : @"Carrier", s2_op);
				id r3 = make_about_kv_spec(self, @"HAKIOS_SIM2_RADIO", zh ? @"蜂窝网络技术" : @"Network Technology", s2_radio);
				id r4 = make_about_kv_spec(self, @"HAKIOS_SIM2_STATUS", zh ? @"SIM 卡状态" : @"SIM Status", s2_status);
				NSUInteger ins = back_idx + 1;
				if (r4 != nil) [list insertObject:r4 atIndex:ins];
				if (r3 != nil) [list insertObject:r3 atIndex:ins];
				if (r2 != nil) [list insertObject:r2 atIndex:ins];
				if (r1 != nil) [list insertObject:r1 atIndex:ins];
			}
		}

		/* Ensure Front SIM rows are populated cleanly in place (reverse insert order). */
		if (front_idx != NSNotFound && !has_hakios_sim1) {
			BOOL has_child = (front_idx + 1 < list.count && spec_cell_type([list objectAtIndex:front_idx + 1]) != 0L);
			if (!has_child) {
				NSString *s1_net = sim1_on ? net_val : off_str;
				NSString *s1_op = sim1_on ? op : off_str;
				NSString *s1_radio = sim1_on ? radio_val : off_str;
				NSString *s1_status = !sim1_on ? off_str :
				    ((sim1 >= 2) ? (zh ? @"就绪" : @"Ready") :
				    (sim1 == 1 ? (zh ? @"已检测到" : @"Detected") : (zh ? @"无 SIM 卡" : @"No SIM")));
				id r1 = make_about_kv_spec(self, @"HAKIOS_SIM1_NETWORK", zh ? @"网络" : @"Network", s1_net);
				id r2 = make_about_kv_spec(self, @"HAKIOS_SIM1_CARRIER", zh ? @"运营商" : @"Carrier", s1_op);
				id r3 = make_about_kv_spec(self, @"HAKIOS_SIM1_RADIO", zh ? @"蜂窝网络技术" : @"Network Technology", s1_radio);
				id r4 = make_about_kv_spec(self, @"HAKIOS_SIM1_STATUS", zh ? @"SIM 卡状态" : @"SIM Status", s1_status);
				NSUInteger ins = front_idx + 1;
				if (r4 != nil) [list insertObject:r4 atIndex:ins];
				if (r3 != nil) [list insertObject:r3 atIndex:ins];
				if (r2 != nil) [list insertObject:r2 atIndex:ins];
				if (r1 != nil) [list insertObject:r1 atIndex:ins];
			}
		}

		/* Ensure Modem Firmware row is present with honest SM8750-MPSS value. */
		if (!has_modem && bb != nil) {
			id msp = make_about_kv_spec(self, @"MODEM_VERSION", zh ? @"调制解调器固件" : @"Modem Firmware", bb);
			if (msp != nil) {
				if (carrier_lock_idx != NSNotFound) {
					[list insertObject:msp atIndex:carrier_lock_idx];
				} else if (front_idx != NSNotFound) {
					[list insertObject:msp atIndex:front_idx];
				} else if (cert_idx != NSNotFound && cert_idx > 0) {
					[list insertObject:msp atIndex:cert_idx - 1];
				} else {
					[list addObject:msp];
				}
			}
		}
	} @catch (NSException *e) {
		cell_log("About: loadSpecifiers EXCEPTION: %s (%s)",
		    e.name.UTF8String ?: "?", e.reason.UTF8String ?: "?");
	}
}

static void
probe_about_methods(Class cls)
{
	unsigned n = 0;
	Method *ms = class_copyMethodList(cls, &n);
	if (ms == NULL) {
		return;
	}
	char buf[384];
	size_t off = (size_t)snprintf(buf, sizeof(buf), "about-methods %s (%u):", class_getName(cls), n);
	unsigned shown = 0;
	for (unsigned i = 0; i < n; i++) {
		const char *sn = sel_getName(method_getName(ms[i]));
		if (sn == NULL) continue;
		if (strstr(sn, "sim") == NULL && strstr(sn, "SIM") == NULL &&
		    strstr(sn, "modem") == NULL && strstr(sn, "Modem") == NULL &&
		    strstr(sn, "carrier") == NULL && strstr(sn, "Carrier") == NULL &&
		    strstr(sn, "network") == NULL && strstr(sn, "Network") == NULL &&
		    strstr(sn, "baseband") == NULL && strstr(sn, "Baseband") == NULL &&
		    strstr(sn, "specifier") == NULL && strstr(sn, "Specifier") == NULL &&
		    strstr(sn, "value") == NULL) {
			continue;
		}
		int need = snprintf(NULL, 0, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
		if (off + (size_t)need + 2 >= sizeof(buf)) {
			cell_log("%s", buf);
			off = (size_t)snprintf(buf, sizeof(buf), "about-methods %s+:", class_getName(cls));
			if (++shown >= 5) break;
		}
		off += (size_t)snprintf(buf + off, sizeof(buf) - off, " %s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?");
	}
	if (off > 0) {
		cell_log("%s", buf);
	}
	free(ms);
}

static BOOL pane_hooked, sim_cache_hooked, detail_hooked, data_cache_hooked, ct_data_cache_hooked, plan_cache_probed,
    cpm_hooked, spec_cls_hooked, list_cls_hooked, netrb_hooked, ctrl_hooked, spec_hooked, list_hooked;

static void
my_sim_cache_set_default_voice(id self, SEL _cmd, id ctx)
{
	(void)self;
	(void)_cmd;
	set_voice_slot(slot_from_any(ctx), "PSSimStatusCache setDefaultVoiceSubscriptionContext:");
}

static id (*orig_cell_ctrl_specifiers)(id, SEL);
static id (*orig_detail_ctrl_specifiers)(id, SEL);
static id (*orig_ctx_menu_specifiers)(id, SEL);
static BOOL (*orig_caps_cache_can_set)(id, SEL, id, id);
static BOOL (*orig_caps_cache_enabled)(id, SEL, id, id);
static BOOL caps_cache_hooked, detail_ctrl_hooked, ctx_menu_hooked, turn_on_hooked;

static id
my_cell_ctrl_specifiers(id self, SEL _cmd)
{
	track_cell_ctrl(self);
	id res = orig_cell_ctrl_specifiers != NULL ? orig_cell_ctrl_specifiers(self, _cmd) : nil;
	return filter_cellular_specifiers(self, "PSUICellularController", res);
}

static id
my_detail_ctrl_specifiers(id self, SEL _cmd)
{
	track_cell_ctrl(self);
	id res = orig_detail_ctrl_specifiers != NULL ? orig_detail_ctrl_specifiers(self, _cmd) : nil;
	return filter_cellular_specifiers(self, "PSUICellularPlanDetailController", res);
}

static id
my_ctx_menu_specifiers(id self, SEL _cmd)
{
	track_cell_ctrl(self);
	id res = orig_ctx_menu_specifiers != NULL ? orig_ctx_menu_specifiers(self, _cmd) : nil;
	return filter_cellular_specifiers(self, "PSUISubscriptionContextMenusGroup", res);
}

static BOOL
my_caps_cache_can_set(id self, SEL _cmd, id cap, id ctx)
{
	if ([cap isKindOfClass:[NSString class]] && cap_is_disable_cellular((NSString *)cap)) {
		return NO;
	}
	return orig_caps_cache_can_set != NULL ? orig_caps_cache_can_set(self, _cmd, cap, ctx) : NO;
}

static BOOL
my_caps_cache_enabled(id self, SEL _cmd, id cap, id ctx)
{
	if ([cap isKindOfClass:[NSString class]] && cap_is_disable_cellular((NSString *)cap)) {
		return NO;
	}
	return orig_caps_cache_enabled != NULL ? orig_caps_cache_enabled(self, _cmd, cap, ctx) : NO;
}

static id
my_turn_on_get(id self, SEL _cmd, id sp)
{
	(void)_cmd;
	prefs_load();
	int slot = slot_for_turn_on_spec(sp);
	if (!slot) slot = slot_for_turn_on_spec(self);
	return @(slot != 0 && g_sim_enabled[slot - 1]);
}

static void
my_turn_on_set(id self, SEL _cmd, id val, id sp)
{
	(void)_cmd;
	if (![val respondsToSelector:@selector(boolValue)]) {
		return;
	}
	int slot = slot_for_turn_on_spec(sp);
	if (!slot) slot = slot_for_turn_on_spec(self);
	sim_line_set_enabled(slot, [val boolValue], "PSUITurnOnThisLineSpecifier");
	line_switch_cache(self, slot);
}

static id
my_voice_spec_get(id self, SEL _cmd, id specifier)
{
	static int last_voice_slot = -1;
	prefs_load();
	id sp = specifier != nil ? specifier : self;
	(void)_cmd;
	id values = (sp != nil && [sp respondsToSelector:sel_registerName("values")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("values")) : nil;
	id titles = (sp != nil && [sp respondsToSelector:sel_registerName("titleDictionary")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(sp, sel_registerName("titleDictionary")) : nil;
	if (![values isKindOfClass:[NSArray class]] || [(NSArray *)values count] == 0) {
		return nil;
	}
	NSArray *arr = (NSArray *)values;
	int target_slot = (g_voice_slot == 2 && has_sim2()) ? 2 : 1;
	id target_plan = make_plan_item_for_slot(target_slot);
	id target_ctx = context_for_slot(target_slot);
	id target_uuid = (target_ctx != nil && [target_ctx respondsToSelector:@selector(uuid)]) ?
	    [target_ctx performSelector:@selector(uuid)] : nil;
	NSString *target_ustr = [target_uuid respondsToSelector:@selector(UUIDString)] ?
	    [target_uuid performSelector:@selector(UUIDString)] : nil;
	NSString *kw_en = (target_slot == 2) ? @"Secondary" : @"Primary";
	NSString *kw_zh = (target_slot == 2) ? @"副号" : @"主号";
	id picked = nil;
	for (id v in arr) {
		NSString *t = spec_title_for_value(titles, v);
		if (t != nil && ([t rangeOfString:kw_en].location != NSNotFound ||
		    [t rangeOfString:kw_zh].location != NSNotFound)) {
			picked = v;
			break;
		}
	}
	if (picked == nil) {
		for (id v in arr) {
			if ((target_plan != nil && v == target_plan) || (target_ustr != nil &&
			    [[v description] rangeOfString:target_ustr].location != NSNotFound)) {
				picked = v;
				break;
			}
		}
	}
	if (picked == nil) {
		NSUInteger idx = (target_slot == 2 && arr.count >= 2) ? 1 : 0;
		picked = [arr objectAtIndex:idx];
	}
	if (last_voice_slot != target_slot) {
		last_voice_slot = target_slot;
		cell_log("-[PSUIDefaultVoiceLineSpecifier %s] (slot=%d) -> %s",
		    sel_getName(_cmd), target_slot, [[picked description] UTF8String] ?: "(nil)");
	}
	return picked;
}

static void
my_voice_spec_set(id self, SEL _cmd, id value, id specifier)
{
	(void)_cmd;
	id values = (specifier != nil && [specifier respondsToSelector:sel_registerName("values")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(specifier, sel_registerName("values")) : nil;
	id titles = (specifier != nil && [specifier respondsToSelector:sel_registerName("titleDictionary")]) ?
	    ((id (*)(id, SEL))objc_msgSend)(specifier, sel_registerName("titleDictionary")) : nil;
	NSString *t = spec_title_for_value(titles, value);
	int picked_slot = 1;
	if (t != nil && ([t rangeOfString:@"Secondary"].location != NSNotFound ||
	    [t rangeOfString:@"副号"].location != NSNotFound)) {
		picked_slot = 2;
	} else if (t != nil && ([t rangeOfString:@"Primary"].location != NSNotFound ||
	    [t rangeOfString:@"主号"].location != NSNotFound)) {
		picked_slot = 1;
	} else if ((the_plan_item2 != nil && value == the_plan_item2) || slot_from_any(value) == 2) {
		picked_slot = 2;
	} else if ([values isKindOfClass:[NSArray class]] && [(NSArray *)values count] >= 2 &&
	    [value isEqual:[(NSArray *)values objectAtIndex:1]]) {
		picked_slot = 2;
	}
	cell_log("Settings: Default Voice picker selected slot=%d val=%s title=%s",
	    picked_slot, [[value description] UTF8String] ?: "(nil)", t.UTF8String ?: "(nil)");
	set_voice_slot(picked_slot, "PSUIDefaultVoiceLineSpecifier");
	if ([self respondsToSelector:sel_registerName("updateCachedState")]) {
		((void (*)(id, SEL))objc_msgSend)(self, sel_registerName("updateCachedState"));
	}
	plan_cache_notify_changed();
	id host = [self respondsToSelector:sel_registerName("hostController")] ?
	    ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("hostController")) : nil;
	if (host != nil) {
		track_cell_ctrl(host);
		if ([host respondsToSelector:sel_registerName("reloadSpecifier:")]) {
			dispatch_async(dispatch_get_main_queue(), ^{
				((void (*)(id, SEL, id))objc_msgSend)(host, sel_registerName("reloadSpecifier:"), self);
			});
		}
	}
}

static void
cell_hook_panes(void)
{
	Class cls;

	if (!pane_hooked && (cls = objc_getClass("PSSimStatusCache")) != Nil) {
		pane_hooked = YES;
		probe_cell_methods("PSSimStatusCache");
		cell_hook(cls, "simStatus:", "@24@0:8@16", (IMP)my_sim_status, (IMP *)&orig_sim_status);
		cell_hook(cls, "simStatusDict", "@16@0:8", (IMP)my_sim_status_dict, NULL);
		cell_hook(cls, "subscriptionInfo", "@16@0:8", (IMP)my_sub_info, NULL);
		cell_hook(cls, "isSIMMissing", "B16@0:8", (IMP)my_is_sim_missing, NULL);
		cell_hook(cls, "isAnySimPresent", "B16@0:8", (IMP)my_is_any_sim_present, NULL);
		cell_hook(cls, "isDualSimCapable", "B16@0:8", (IMP)my_dual_sim_capable, NULL);
		cell_hook(cls, "isSlotActiveDataSlot:", "B24@0:8q16", (IMP)my_slot_active, NULL);
		cell_hook(cls, "simHardwareInfo:", "q24@0:8@16", (IMP)my_sim_hw_info, NULL);
		cell_hook(cls, "subscriptionsInUse", "@16@0:8", (IMP)my_subs_in_use, (IMP *)&orig_subs_in_use);
		cell_hook(cls, "subscriptionContexts", "@16@0:8", (IMP)my_sub_contexts, (IMP *)&orig_sub_contexts);
		cell_hook(cls, "activeDataSubscriptionContext", "@16@0:8", (IMP)my_active_data_ctx, (IMP *)&orig_active_data_ctx);
		cell_hook(cls, "currentDataSubscriptionContext", "@16@0:8", (IMP)my_active_data_ctx, NULL);
		cell_hook(cls, "userDefaultVoiceSubscriptionContext", "@16@0:8", (IMP)my_default_voice_ctx, NULL);
		cell_hook(cls, "defaultVoiceSubscriptionContext", "@16@0:8", (IMP)my_default_voice_ctx, NULL);
		cell_hook(cls, "setDefaultVoiceSubscriptionContext:", "v24@0:8@16", (IMP)my_sim_cache_set_default_voice, NULL);
		cell_hook(cls, "fetchSubscriptionContextsHasCacheLock:", "v20@0:8B16", (IMP)noop_bool, NULL);
		cell_hook(cls, "fetchSimStatusHasCacheLock:", "v20@0:8B16", (IMP)noop_bool, NULL);
		cell_hook(cls, "fetchSimHardwareInfoHasCacheLock:", "v20@0:8B16", (IMP)noop_bool, NULL);
	}
	if (!detail_hooked && (cls = objc_getClass("PSCellularDataSettingsDetail")) != Nil) {
		detail_hooked = YES;
		cell_hook_meta(cls, "deviceSupportsCellularData", "B16@0:8", (IMP)my_supports, NULL);
		cell_hook_meta(cls, "isEnabled", "B16@0:8", (IMP)my_detail_enabled, NULL);
		cell_hook_meta(cls, "setEnabled:", "v20@0:8B16", (IMP)my_detail_set, NULL);
	}
	if (!data_cache_hooked && (cls = objc_getClass("PSUICellularDataCache")) != Nil) {
		data_cache_hooked = YES;
		cell_hook(cls, "isCellularDataEnabled", "B16@0:8", (IMP)my_data_enabled_cache, (IMP *)&orig_data_enabled_cache);
	}
	if (!ct_data_cache_hooked && (cls = objc_getClass("PSUICoreTelephonyDataCache")) != Nil) {
		ct_data_cache_hooked = YES;
		probe_cell_methods("PSUICoreTelephonyDataCache");
		cell_hook(cls, "isCellularDataEnabled", "B16@0:8", (IMP)my_data_enabled_cache, (IMP *)&orig_data_enabled_cache);
		cell_hook(cls, "cellularDataSetting", "B16@0:8", (IMP)my_data_enabled_cache, NULL);
		cell_hook(cls, "cellularDataSettingInitialized", "B16@0:8", (IMP)ret_yes, NULL);
		cell_hook(cls, "setCellularDataEnabled:", "v20@0:8B16", (IMP)my_ct_data_set, NULL);
		cell_hook(cls, "setCellularDataSetting:", "v20@0:8B16", (IMP)my_ct_data_set, NULL);
		cell_hook(cls, "isAirplaneModeEnabled", "B16@0:8", (IMP)my_airplane_enabled, NULL);
		cell_hook(cls, "getDataStatus:", "@24@0:8@16", (IMP)my_get_data_status, NULL);
		cell_hook(cls, "getInternationalDataAccessStatus", "B16@0:8", (IMP)my_roaming_get, NULL);
		cell_hook(cls, "getInternationalDataAccessStatus:", "B24@0:8@16", (IMP)my_roaming_get_ctx, NULL);
		cell_hook(cls, "intlDataAccessStatus", "@16@0:8", (IMP)my_intl_data_access_dict, NULL);
		cell_hook(cls, "setIntlDataAccessStatus:", "v24@0:8@16", (IMP)noop_arg, NULL);
		cell_hook(cls, "hideDataRoaming:", "B24@0:8@16", (IMP)ret_no, NULL);
		cell_hook(cls, "isPrivateNetworkSIM:", "B24@0:8@16", (IMP)ret_no_arg, NULL);
		cell_hook(cls, "setInternationalDataAccessStatus:", "v20@0:8B16", (IMP)my_roaming_set, NULL);
		cell_hook(cls, "setInternationalDataAccessStatus:status:", "v28@0:8@16B24", (IMP)my_roaming_set_ctx, NULL);
		cell_hook(cls, "fetchInternationalDataAccessStatus:", "v24@0:8@16", (IMP)noop_arg, NULL);
		cell_hook(cls, "fetchCellularDataEnabled", "v16@0:8", (IMP)noop0, NULL);
		cell_hook(cls, "fetchDataStatus", "v16@0:8", (IMP)noop0, NULL);
	}
	if (!plan_cache_probed && (cls = objc_getClass("PSUICellularPlanManagerCache")) != Nil) {
		plan_cache_probed = YES;
		probe_cell_methods("PSUICellularPlanManagerCache");
		probe_cell_methods("CTCellularPlanItem");
		cell_hook(cls, "hasSubscriptions", "B16@0:8", (IMP)my_is_any_sim_present, NULL);
		cell_hook(cls, "isCellularDisabled", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "isAnyPlanActivating", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "isSelectedPlanActivating", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "shouldShowAddPlan", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "shouldShowPlanSelector", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "planItems", "@16@0:8", (IMP)my_plan_items, (IMP *)&orig_plan_items);
		cell_hook(cls, "selectedPlanItem", "@16@0:8", (IMP)my_selected_plan, (IMP *)&orig_selected_plan);
		cell_hook(cls, "selectedPlanItemForData", "@16@0:8", (IMP)my_selected_plan_for_data, NULL);
		cell_hook(cls, "embeddedPlanItems", "@16@0:8", (IMP)my_empty_array, NULL);
		cell_hook(cls, "danglingPlanItems", "@16@0:8", (IMP)my_empty_array, NULL);
		cell_hook(cls, "subscriptionContextForPlanItem:cachedSubscriptionContexts:", "@32@0:8@16@24",
		    (IMP)my_sub_ctx_for_plan, NULL);
		cell_hook(cls, "subscriptionContextForPlanItem:", "@24@0:8@16",
		    (IMP)my_sub_ctx_for_plan_1arg, NULL);
		cell_hook(cls, "planFromReference:", "@24@0:8@16", (IMP)my_plan_from_ref, NULL);
		cell_hook(cls, "planFromReferenceSafe:", "@24@0:8@16", (IMP)my_plan_from_ref, NULL);
		cell_hook(cls, "selectedPlanItems", "@16@0:8", (IMP)my_selected_plan_items, NULL);
		cell_hook(cls, "planItemForSubscriptionContext:", "@24@0:8@16", (IMP)my_plan_for_sub_ctx, NULL);
		cell_hook(cls, "setSelectedPlanItemForData:", "v24@0:8@16", (IMP)my_cache_set_selected_plan_for_data, NULL);
		cell_hook(cls, "didEnablePlanItems:", "v24@0:8@16", (IMP)my_cache_did_enable_plans, NULL);
		cell_hook(cls, "setSelectedPlanItem:", "v24@0:8@16", (IMP)my_cache_set_selected_plan, NULL);
		cell_hook(cls, "_fetchPlanItemsIfNeeded", "v16@0:8", (IMP)noop0, NULL);
		Class pi_cls = objc_getClass("CTCellularPlanItem");
		if (pi_cls != Nil) {
			cell_hook(pi_cls, "isSelected", "B16@0:8", (IMP)my_plan_item_is_selected, NULL);
		}
		probe_cell_methods("PSUICellularPlanListGroup");
		probe_cell_methods("PSUICellularPlanTableCell");
		probe_all_methods("PSUICellularPlanListGroup", 32);
		probe_all_methods("PSUICellularPlanTableCell", 32);
		Class plg_cls = objc_getClass("PSUICellularPlanListGroup");
		if (plg_cls != Nil) {
			cell_hook(plg_cls, "specifiers", "@16@0:8", (IMP)my_plg_specifiers, (IMP *)&orig_plg_specifiers);
		}
		Class pc_cls = objc_getClass("PSUICellularPlanTableCell");
		if (pc_cls != Nil) {
			cell_hook(pc_cls, "refreshCellContentsWithSpecifier:", "v24@0:8@16",
			    (IMP)my_plan_cell_refresh, (IMP *)&orig_plan_cell_refresh);
		}
	}
	if (!cpm_hooked && (cls = objc_getClass("CTCellularPlanManager")) != Nil) {
		cpm_hooked = YES;
		probe_all_methods("CTCellularPlanManager", 40);
		cell_hook(cls, "planItemsShouldUpdate:completion:", "v28@0:8B16@?20", (IMP)my_cpm_plan_items_async, NULL);
		cell_hook(cls, "planItemsWithError:", "@24@0:8^@16", (IMP)my_cpm_plan_items_sync, NULL);
		cell_hook(cls, "danglingPlanItemsShouldUpdate:completion:", "v28@0:8B16@?20", (IMP)my_cpm_dangling_async, NULL);
		cell_hook(cls, "didSelectPlanItem:isEnable:completion:", "v36@0:8@16B24@?28",
		    (IMP)my_cpm_did_select_enable, NULL);
		Method m_dse = class_getInstanceMethod(cls, sel_registerName("didSelectPlanItem:isEnable:completion:"));
		if (m_dse != NULL && method_getImplementation(m_dse) != (IMP)my_cpm_did_select_enable) {
			cell_hook(cls, "didSelectPlanItem:isEnable:completion:", "v32@0:8@16B20@?24",
			    (IMP)my_cpm_did_select_enable, NULL);
		}
		cell_hook(cls, "didEnablePlanItems:completion:", "v32@0:8@16@?24",
		    (IMP)my_cpm_did_enable_plans, NULL);
		cell_hook(cls, "didSelectPlanForDefaultVoice:completion:", "v32@0:8@16@?24",
		    (IMP)my_cpm_did_select_voice, NULL);
		cell_hook(cls, "didSelectPlanForData:completion:", "v32@0:8@16@?24",
		    (IMP)my_cpm_did_select_data, NULL);
		cell_hook(cls, "didSelectPlanForIMessage:completion:", "v32@0:8@16@?24",
		    (IMP)my_cpm_did_select_imessage, NULL);
	}
	if ((cls = objc_getClass("PSUIDefaultVoiceLineSpecifier")) != Nil) {
		static BOOL dvl_probed;
		if (!dvl_probed) {
			dvl_probed = YES;
			probe_all_methods("PSUIDefaultVoiceLineSpecifier", 24);
			cell_hook(cls, "defaultVoiceLine:", "@24@0:8@16", (IMP)my_voice_spec_get, NULL);
			cell_hook(cls, "getDefaultVoiceLine:", "@24@0:8@16", (IMP)my_voice_spec_get, NULL);
			cell_hook(cls, "setDefaultVoiceLine:specifier:", "v32@0:8@16@24", (IMP)my_voice_spec_set, NULL);
		}
	}
	if (!spec_cls_hooked && (cls = objc_getClass("PSUICellularDataSpecifier")) != Nil) {
		spec_cls_hooked = YES;
		probe_cell_methods("PSUICellularDataSpecifier");
		cell_hook(cls, "_isCellularDataEnabled:", "@24@0:8@16", (IMP)my_spec_enabled, (IMP *)&orig_spec_enabled);
		cell_hook(cls, "isCellularDataEnabled:", "@24@0:8@16", (IMP)my_spec_enabled, (IMP *)&orig_spec_enabled);
		cell_hook(cls, "_setCellularDataEnabled:specifier:", "v32@0:8@16@24", (IMP)my_spec_set, NULL);
		cell_hook(cls, "setCellularDataEnabled:specifier:", "v32@0:8@16@24", (IMP)my_spec_set, NULL);
	}
	if (!sim_cache_hooked && (cls = objc_getClass("PSUIPrefsListController")) != Nil) {
		sim_cache_hooked = YES;
		cell_hook(cls, "isCellularDataEnabled", "B16@0:8", (IMP)my_data_enabled_list, (IMP *)&orig_data_enabled_list);
	}
	if (!netrb_hooked && (cls = objc_getClass("PSSystemConfigurationDynamicStoreNETRBWatcher")) != Nil) {
		netrb_hooked = YES;
		cell_hook(cls, "shouldShowTethering", "B16@0:8", (IMP)ret_yes, NULL);
	}
	if (!ctrl_hooked && (cls = objc_getClass("PSUICellularController")) != Nil) {
		ctrl_hooked = YES;
		probe_cell_methods("PSUICellularController");
		cell_hook(cls, "isCellularDisabled", "B16@0:8", (IMP)ret_no, NULL);
		cell_hook(cls, "activeDataPlanCarrierName", "@16@0:8", (IMP)my_carrier_name, NULL);
		cell_hook(cls, "activeDataPlanLabel", "@16@0:8", (IMP)my_plan_label, NULL);
		cell_hook(cls, "cellularDataOptionsDetailText:", "@24@0:8@16", (IMP)my_data_options_detail,
		    (IMP *)&orig_data_options_detail);
		cell_hook(cls, "specifiers", "@16@0:8", (IMP)my_cell_ctrl_specifiers, (IMP *)&orig_cell_ctrl_specifiers);
		cell_hook(cls, "setUpAppUsageGroup:", "v24@0:8@16", (IMP)noop_arg, NULL);
	}
	if (!detail_ctrl_hooked && (cls = objc_getClass("PSUICellularPlanDetailController")) != Nil) {
		detail_ctrl_hooked = YES;
		cell_hook(cls, "specifiers", "@16@0:8", (IMP)my_detail_ctrl_specifiers, (IMP *)&orig_detail_ctrl_specifiers);
	}
	if (!ctx_menu_hooked && (cls = objc_getClass("PSUISubscriptionContextMenusGroup")) != Nil) {
		ctx_menu_hooked = YES;
		cell_hook(cls, "specifiers", "@16@0:8", (IMP)my_ctx_menu_specifiers, (IMP *)&orig_ctx_menu_specifiers);
	}
	if (!caps_cache_hooked && (cls = objc_getClass("PSUICoreTelephonyCapabilitiesCache")) != Nil) {
		caps_cache_hooked = YES;
		probe_cell_methods("PSUICoreTelephonyCapabilitiesCache");
		cell_hook(cls, "canSetCapability:forContext:", "B32@0:8@16@24", (IMP)my_caps_cache_can_set,
		    (IMP *)&orig_caps_cache_can_set);
		cell_hook(cls, "capabilityEnabled:forContext:", "B32@0:8@16@24", (IMP)my_caps_cache_enabled,
		    (IMP *)&orig_caps_cache_enabled);
	}
	if (!turn_on_hooked && (cls = objc_getClass("PSUITurnOnThisLineSpecifier")) != Nil) {
		turn_on_hooked = YES;
		probe_cell_methods("PSUITurnOnThisLineSpecifier");
		cell_hook(cls, "isSwitchEnabled:", "@24@0:8@16", (IMP)my_turn_on_get, NULL);
		cell_hook(cls, "isPlanEnabled:", "@24@0:8@16", (IMP)my_turn_on_get, NULL);
		cell_hook(cls, "setSwitchEnabled:specifier:", "v32@0:8@16@24", (IMP)my_turn_on_set, NULL);
		cell_hook(cls, "setPlanEnabled:specifier:", "v32@0:8@16@24", (IMP)my_turn_on_set, NULL);
	}
	if (!spec_hooked && (cls = objc_getClass("PSSpecifier")) != Nil) {
		spec_hooked = YES;
		cell_hook(cls, "setProperty:forKey:", "v32@0:8@16@24", (IMP)my_set_property, (IMP *)&orig_set_property);
		cell_hook(cls, "performSetterWithValue:", "v24@0:8@16", (IMP)my_perform_setter, (IMP *)&orig_perform_setter);
		cell_hook(cls, "performGetter", "@16@0:8", (IMP)my_perform_getter, (IMP *)&orig_perform_getter);
		if ((cls = objc_getClass("PSTableCell")) != Nil) {
			cell_hook(cls, "setCellEnabled:", "v20@0:8B16", (IMP)my_cell_enabled, (IMP *)&orig_cell_enabled);
			cell_hook(cls, "refreshCellContentsWithSpecifier:", "v24@0:8@16",
			    (IMP)my_top_cell_refresh, (IMP *)&orig_top_cell_refresh);
		}
	}
	if (!list_hooked && (cls = objc_getClass("PSListController")) != Nil) {
		list_hooked = YES;
		cell_hook(cls, "setPreferenceValue:specifier:", "v32@0:8@16@24", (IMP)my_set_pref, (IMP *)&orig_set_pref);
		cell_hook(cls, "readPreferenceValue:", "@24@0:8@16", (IMP)my_read_pref, (IMP *)&orig_read_pref);
	}
	if (!about_hooked && (cls = objc_getClass("PSGAboutDataSource")) != Nil) {
		about_hooked = YES;
		probe_about_methods(cls);
		class_addMethod(cls, sel_registerName("hakios_about_value:"), (IMP)hakios_about_spec_value, "@24@0:8@16");
		cell_hook(cls, "loadSpecifiers", "v16@0:8", (IMP)my_about_load_specifiers, (IMP *)&orig_about_load_specifiers);
	}
	hook_cellular_classes();
}

static BOOL cell_caps_hooked;

static void
cell_hook_caps(void)
{
	Class cls;

	if (cell_caps_hooked) {
		return;
	}
	cls = objc_getClass("PSCapabilityManager");
	if (cls == Nil) {
		return;
	}
	cell_hook(cls, "capabilityBoolAnswer:", "B24@0:8@16", (IMP)cell_bool_answer, (IMP *)&orig_bool_answer);
	cell_hook(cls, "capabilityAnswer:", "@24@0:8@16", (IMP)cell_answer, (IMP *)&orig_answer);
	cell_hook(cls, "hasCapabilities:", "B24@0:8@16", (IMP)cell_has_caps, (IMP *)&orig_has_caps);
	cell_caps_hooked = YES;
}

static void
cell_log_state(void)
{
	int sim = kernel_int("kern.hakios.cellular_sim");
	int up = kernel_int("kern.hakios.cellular_up");
	int registered = kernel_int("kern.hakios.cellular_registered");
	int bars = kernel_int("kern.hakios.cellular_bars");
	int data = kernel_int("kern.hakios.cellular_data");
	int mode = kernel_int("kern.hakios.cellular_mode");
	char op[64] = "?";
	size_t on = sizeof(op) - 1;

	if (sysctlbyname("kern.hakios.cellular_operator", op, &on, NULL, 0) != 0) {
		snprintf(op, sizeof(op), "?");
	}
	op[sizeof(op) - 1] = '\0';
	cell_log("kernel state: sim=%d up=%d registered=%d bars=%d data=%d mode=%d operator=\"%s\"", sim, up, registered, bars,
	    data, mode, op);
}

/* ---- runtime probes (diagnostics for the Settings row and the status bar) ----------------------- */

static void
probe_log_dict(const char *what, id obj)
{
	NSString *s = [obj description];

	if (![s isKindOfClass:[NSString class]]) {
		return;
	}
	if (s.length > 700) {
		s = [[s substringToIndex:700] stringByAppendingString:@"..."];
	}
	cell_log("probe: %s: %s", what, s.UTF8String);
}

static void
probe_walk_specs(id obj, int depth, int *found)
{
	NSString *ident, *name, *caps_text;
	BOOL hit = NO;

	if (depth > 7 || *found >= 24) {
		return;
	}
	if ([obj isKindOfClass:[NSArray class]]) {
		for (id item in (NSArray *)obj) {
			probe_walk_specs(item, depth + 1, found);
		}
		return;
	}
	if (![obj isKindOfClass:[NSDictionary class]]) {
		return;
	}
	NSDictionary *d = (NSDictionary *)obj;

	ident = [d objectForKey:@"id"] ?: [d objectForKey:@"identifier"];
	name = [d objectForKey:@"name"];
	caps_text = [d objectForKey:@"requiredCapabilities"];
	if ([ident isKindOfClass:[NSString class]] && strstr([(NSString *)ident UTF8String], "CELLULAR") != NULL) {
		hit = YES;
	}
	if ([name isKindOfClass:[NSString class]] &&
	    (strstr([(NSString *)name UTF8String], "蜂窝") != NULL || strstr([(NSString *)name UTF8String], "Cellular") != NULL)) {
		hit = YES;
	}
	if (caps_text != nil && [[caps_text description] rangeOfString:@"cellular-data"].location != NSNotFound) {
		hit = YES;
	}
	if (hit) {
		(*found)++;
		probe_log_dict("specifier", d);
	}
	for (id k in d) {
		id v = [d objectForKey:k];

		if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSDictionary class]]) {
			probe_walk_specs(v, depth + 1, found);
		}
	}
}

static void probe_dump_class(const char *name);

static BOOL
probe_has(const void *hay, size_t n, const char *needle)
{
	size_t m = strlen(needle);
	const char *p = hay;

	if (m == 0 || n < m) {
		return NO;
	}
	for (size_t i = 0; i + m <= n; i++) {
		if (p[i] == needle[0] && memcmp(p + i, needle, m) == 0) {
			return YES;
		}
	}
	return NO;
}

static void
probe_scan_bundle(const char *path)
{
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSString stringWithUTF8String:path];
	NSArray *items;
	static const char *const subs[] = { "", "Resources", "CellularSettings.bundle", "Settings.bundle", "en.lproj", "Base.lproj" };

	if (![fm fileExistsAtPath:root]) {
		cell_log("probe: %s absent", path);
		return;
	}
	items = [fm contentsOfDirectoryAtPath:root error:NULL];
	NSString *listing = [[items componentsJoinedByString:@" "] description];
	if (listing.length > 700) {
		listing = [[listing substringToIndex:700] stringByAppendingString:@"..."];
	}
	cell_log("probe: %s: %s", path, listing.UTF8String);
	for (size_t i = 0; i < sizeof(subs) / sizeof(subs[0]); i++) {
		NSString *dir = subs[i][0] != 0 ? [root stringByAppendingPathComponent:[NSString stringWithUTF8String:subs[i]]] : root;
		NSArray *list = [fm contentsOfDirectoryAtPath:dir error:NULL];

		if (list == nil) {
			continue;
		}
		if (subs[i][0] != 0) {
			NSString *sub_listing = [[list componentsJoinedByString:@" "] description];
			if (sub_listing.length > 500) {
				sub_listing = [[sub_listing substringToIndex:500] stringByAppendingString:@"..."];
			}
			cell_log("probe:  %s/%s: %s", path, subs[i], sub_listing.UTF8String);
		}
		for (NSString *name in list) {
			if (![name hasSuffix:@".plist"] && ![name hasSuffix:@".strings"] && ![name hasSuffix:@".json"]) {
				continue;
			}
			NSString *full = [dir stringByAppendingPathComponent:name];
			NSData *data = [NSData dataWithContentsOfFile:full];

			if (data.length == 0 || data.length > 4u * 1024u * 1024u) {
				continue;
			}
			const char *bytes = (const char *)data.bytes;
			size_t len = (size_t)data.length;
			BOOL hit = probe_has(bytes, len, "cellular-data") || probe_has(bytes, len, "CELLULAR") ||
			    probe_has(bytes, len, "Cellular") || probe_has(bytes, len, "cellularData");
			if (hit) {
				cell_log("probe:  MATCH %s/%s (%lu B)", path, name.UTF8String, (unsigned long)len);
			}
		}
	}
}

static void
probe_scan_tree(const char *path, int depth)
{
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSString stringWithUTF8String:path];
	NSArray *items;

	if (depth < 0 || ![fm fileExistsAtPath:root]) {
		return;
	}
	items = [fm contentsOfDirectoryAtPath:root error:NULL];
	for (NSString *name in items) {
		NSString *full = [root stringByAppendingPathComponent:name];
		BOOL is_dir = NO;
		[fm fileExistsAtPath:full isDirectory:&is_dir];
		if (is_dir) {
			probe_scan_tree([full UTF8String], depth - 1);
			continue;
		}
		if (![name hasSuffix:@".plist"] && ![name hasSuffix:@".json"] && ![name hasSuffix:@".strings"] &&
		    ![name hasSuffix:@".bundle"]) {
			continue;
		}
		NSData *data = [NSData dataWithContentsOfFile:full];
		if (data.length == 0 || data.length > 4u * 1024u * 1024u) {
			continue;
		}
		const char *bytes = (const char *)data.bytes;
		size_t len = (size_t)data.length;
		BOOL hit = probe_has(bytes, len, "cellular-data") || probe_has(bytes, len, "CELLULAR") ||
		    probe_has(bytes, len, "Cellular") || probe_has(bytes, len, "cellularData");
		if (hit) {
			cell_log("probe:  TREE MATCH %s (%lu B)", [full UTF8String], (unsigned long)len);
		}
	}
}

static void
probe_dump_chain(const char *name)
{
	Class cls = objc_getClass(name);
	int depth = 0;

	if (cls == Nil) {
		cell_log("probe: class %s absent", name);
		return;
	}
	while (cls != Nil && depth < 4 && strcmp(class_getName(cls), "NSObject") != 0 &&
	    strcmp(class_getName(cls), "_TtCs12_SwiftObject") != 0) {
		cell_log("probe: chain %s super=%s", class_getName(cls), class_getSuperclass(cls) != Nil ?
		    class_getName(class_getSuperclass(cls)) : "nil");
		probe_dump_class(class_getName(cls));
		if (depth == 0) {
			unsigned np = 0;
			Protocol *__unsafe_unretained *protos = class_copyProtocolList(cls, &np);
			for (unsigned i = 0; protos != NULL && i < np; i++) {
				cell_log("probe: proto %s", protocol_getName(protos[i]));
			}
			free(protos);
		}
		cls = class_getSuperclass(cls);
		depth++;
	}
}

static void
probe_preferences(void)
{
	static const char *const bundles[] = {
		"/Applications/Preferences.app",
		"/System/Library/PrivateFrameworks/SettingsCellularUI.framework",
		"/System/Library/PrivateFrameworks/SettingsCellular.framework",
		"/System/Library/PrivateFrameworks/Preferences.framework",
		"/System/Library/PrivateFrameworks/PreferencesExtended.framework",
		"/System/Library/PrivateFrameworks/TelephonyUI.framework",
	};
	uint32_t n = _dyld_image_count();

	for (uint32_t i = 0; i < n; i++) {
		const char *nm = _dyld_get_image_name(i);

		if (nm != NULL && (strstr(nm, "Preferences") != NULL || strstr(nm, "Cellular") != NULL ||
		    strstr(nm, "Telephony") != NULL || strstr(nm, "Settings") != NULL)) {
			cell_log("probe: image %s", nm);
		}
	}
	for (size_t i = 0; i < sizeof(bundles) / sizeof(bundles[0]); i++) {
		probe_scan_bundle(bundles[i]);
	}
	probe_scan_tree("/System/Library/PrivateFrameworks/Settings.framework", 3);
	probe_scan_tree("/System/Library/PrivateFrameworks/SettingsHost.framework", 3);
	probe_scan_tree("/System/Library/PrivateFrameworks/SettingsHostUI.framework", 3);
	probe_scan_tree("/Applications/Preferences.app/Library", 4);
	probe_scan_tree("/System/Library/PrivateFrameworks/SettingsCellularUI.framework", 2);
	probe_dump_class("PSCapabilityManager");
	probe_dump_class("PSUICellularController");
	probe_dump_class("PSUIAppController");
	probe_dump_chain("SettingsApp.CellularDataListItemProvider");
	probe_dump_chain("SettingsApp.SingleItemCellularTelephonyStateProvider");
	probe_dump_chain("SettingsApp.CellularTelephonyStateProvider");
}

static void
probe_vc(id vc, int depth)
{
	if (vc == nil || depth > 4) {
		return;
	}
	Class cls = object_getClass(vc);
	SEL sspec = sel_registerName("specifiers");

	if ([vc respondsToSelector:sspec]) {
		id specs = ((id (*)(id, SEL))objc_msgSend)(vc, sspec);

		if ([specs isKindOfClass:[NSArray class]]) {
			unsigned shown = 0;

			cell_log("probe: %s has %lu specifiers", class_getName(cls), (unsigned long)[(NSArray *)specs count]);
			for (id sp in (NSArray *)specs) {
				NSString *ident = [sp respondsToSelector:@selector(identifier)] ?
				    [sp performSelector:@selector(identifier)] : nil;
				NSString *name = [sp respondsToSelector:@selector(name)] ? [sp performSelector:@selector(name)] : nil;

				cell_log("probe:   %s id=%s name=%s %s", class_getName(object_getClass(sp)),
				    [ident isKindOfClass:[NSString class]] ? [(NSString *)ident UTF8String] : "(nil)",
				    [name isKindOfClass:[NSString class]] ? [(NSString *)name UTF8String] : "(nil)",
				    ours_row(sp) ? "(ours)" : "");
				if (++shown >= 80) {
					break;
				}
			}
		}
	}
	id tops = nil, vcs = nil;

	@try {
		tops = [vc valueForKey:@"topViewController"];
	} @catch (NSException *e) {
		tops = nil;
	}
	@try {
		vcs = [vc valueForKey:@"viewControllers"];
	} @catch (NSException *e) {
		vcs = nil;
	}
	if (tops != nil && tops != vc) {
		probe_vc(tops, depth + 1);
	}
	if ([vcs isKindOfClass:[NSArray class]]) {
		for (id v in (NSArray *)vcs) {
			if (v != vc) {
				probe_vc(v, depth + 1);
			}
		}
	}
}

static void
probe_ui(void)
{
	Class uiapp = objc_getClass("UIApplication");
	SEL shared = sel_registerName("sharedApplication"), swindows = sel_registerName("windows");
	id app, windows;

	if (uiapp == Nil) {
		return;
	}
	app = ((id (*)(id, SEL))objc_msgSend)(uiapp, shared);
	if (app == nil) {
		return;
	}
	windows = ((id (*)(id, SEL))objc_msgSend)(app, swindows);
	if (![windows isKindOfClass:[NSArray class]]) {
		return;
	}
	cell_log("probe: UIApplication windows %lu", (unsigned long)[(NSArray *)windows count]);
	for (id w in (NSArray *)windows) {
		id vc = nil;

		@try {
			vc = [w valueForKey:@"rootViewController"];
		} @catch (NSException *e) {
			vc = nil;
		}
		cell_log("probe: window %s root=%s", class_getName(object_getClass(w)),
		    vc != nil ? class_getName(object_getClass(vc)) : "nil");
		probe_vc(vc, 0);
	}
}

static void
probe_dump_class(const char *name)
{
	Class cls = objc_getClass(name);
	unsigned n = 0, shown = 0;

	if (cls == Nil) {
		cell_log("probe: class %s absent", name);
		return;
	}
	Method *ms = class_copyMethodList(cls, &n);

	cell_log("probe: class %s methods %u", name, n);
	for (unsigned i = 0; ms != NULL && i < n && shown < 120; i++) {
		cell_log("probe: -[%s %s] %s", name, sel_getName(method_getName(ms[i])),
		    method_getTypeEncoding(ms[i]) ?: "?");
		shown++;
	}
	free(ms);
	unsigned ni = 0;
	Ivar *ivs = class_copyIvarList(cls, &ni);

	for (unsigned i = 0; ivs != NULL && i < ni && i < 60; i++) {
		cell_log("probe: ivar %s.%s %s", name, ivar_getName(ivs[i]), ivar_getTypeEncoding(ivs[i]) ?: "?");
	}
	free(ivs);
}

static void (*orig_stbar_update)(id, SEL, id);
static void (*orig_stbar_update_c)(id, SEL, id, id);
static void (*orig_agg_update)(id, SEL, id);
static int sb_data_logs;
static int sb_agg_logs;
static int sb_tick;
static unsigned sb_applied_bars = 0xffffffff, sb_applied_data = 0xffffffff, sb_applied_reg = 0xffffffff;
static int sb_applied_count;

static void
log_status_data(const char *who, id self, id data)
{
	@try {
		NSString *desc = data != nil ? [data description] : @"(nil)";
		if (desc.length > 1200) {
			desc = [[desc substringToIndex:1200] stringByAppendingString:@"..."];
		}
		cell_log("sbdata %s(%s): %s", who, self != nil ? object_getClassName(self) : "nil",
		    desc != nil ? desc.UTF8String : "(nil)");
		if (data != nil && [data respondsToSelector:sel_registerName("existingEntryKeys")]) {
			id keys = ((id (*)(id, SEL))objc_msgSend)(data, sel_registerName("existingEntryKeys"));
			cell_log("sbdata keys: %s", keys != nil ? [[keys description] UTF8String] : "(nil)");
		}
	} @catch (NSException *e) {
		cell_log("sbdata %s EXCEPTION: %s", who, e.name.UTF8String);
	}
}

/* Darwin if_media.h is absent from the public iOS SDK. */
enum { hak_media_valid = 1, hak_media_active = 2 };

static BOOL
wifi_en0_connected(void)
{
	struct ifaddrs *ifas = NULL, *ifa;
	BOOL connected = NO;
	int carrier = -1;
	size_t len = sizeof(carrier);
	if (sysctlbyname("kern.hakios.en0_link_active", &carrier, &len, NULL, 0) != 0) carrier = -1;
	if (carrier == 0) return NO;

	if (getifaddrs(&ifas) != 0 || ifas == NULL) {
		return NO;
	}
	for (ifa = ifas; ifa != NULL; ifa = ifa->ifa_next) {
		if (ifa->ifa_name == NULL || strcmp(ifa->ifa_name, "en0") != 0 || ifa->ifa_addr == NULL) {
			continue;
		}
		if ((ifa->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) {
			continue;
		}
		if (ifa->ifa_addr->sa_family != AF_INET) {
			continue;
		}
		uint32_t addr = ntohl(((const struct sockaddr_in *)ifa->ifa_addr)->sin_addr.s_addr);
		if (addr == 0 || (addr >> 24) == 127 || (addr >> 16) == 0xa9fe) {
			continue;
		}
		connected = YES;
		break;
	}
	freeifaddrs(ifas);
	if (connected && carrier < 0) {
		int fd = socket(AF_INET, SOCK_DGRAM, 0);
		if (fd >= 0) {
			struct ifmediareq req = {0};
			strlcpy(req.ifm_name, "en0", sizeof(req.ifm_name));
			if (ioctl(fd, SIOCGIFMEDIA, &req) == 0 && (req.ifm_status & hak_media_valid))
				connected = (req.ifm_status & hak_media_active) != 0;
			close(fd);
		}
	}
	return connected;
}

static id
make_wifi_entry(BOOL enabled)
{
	Class we_cls = objc_getClass("STStatusBarDataWifiEntry");
	if (we_cls == Nil) {
		return nil;
	}
	id entry = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(we_cls, sel_registerName("alloc")),
	    sel_registerName("init"));
	if (entry == nil) {
		return nil;
	}
	@try {
		[entry setValue:[NSNumber numberWithBool:enabled] forKey:@"enabled"];
		[entry setValue:[NSNumber numberWithInt:0] forKey:@"type"];
		[entry setValue:[NSNumber numberWithInt:(enabled ? 3 : 0)] forKey:@"rawValue"];
		[entry setValue:[NSNumber numberWithInt:(enabled ? 3 : 0)] forKey:@"displayValue"];
		[entry setValue:[NSNumber numberWithBool:NO] forKey:@"displayRawValue"];
		[entry setValue:[NSNumber numberWithInt:(enabled ? 5 : 0)] forKey:@"status"];
	} @catch (NSException *e) {
		cell_log("statusbar: wifi entry KVC failed: %s", e.name.UTF8String);
	}
	return [entry autorelease];
}

static id
make_airplane_entry(BOOL enabled)
{
	Class ae_cls = objc_getClass("STStatusBarDataEntry");
	if (ae_cls == Nil) {
		return nil;
	}
	id entry = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(ae_cls, sel_registerName("alloc")),
	    sel_registerName("init"));
	if (entry == nil) {
		return nil;
	}
	@try {
		[entry setValue:[NSNumber numberWithBool:enabled] forKey:@"enabled"];
	} @catch (NSException *e) {
		(void)e;
	}
	return [entry autorelease];
}

/* the cellular entry of the status bar, from kern.hakios.cellular_* (signal bars, data session) */
static id
make_cell_entry(BOOL wifi_active)
{
	static Class ce_cls;
	int sim = kernel_int("kern.hakios.cellular_sim1");
	BOOL owns_nas = kernel_int("kern.hakios.cellular_nas_slot") == 1;
	int reg = owns_nas && kernel_int("kern.hakios.cellular_registered");
	int bars = kernel_int("kern.hakios.cellular_bars1");
	int data = kernel_int("kern.hakios.cellular_data");
	int mode = kernel_int("kern.hakios.cellular_mode");
	int radio = kernel_int("kern.hakios.cellular_radio");
	char op[64] = "";
	size_t on = sizeof(op) - 1;
	id entry;

	if (ce_cls == Nil) {
		ce_cls = objc_getClass("STStatusBarDataCellularEntry");
	}
	if (ce_cls == Nil) {
		return nil;
	}
	if (!owns_nas || sysctlbyname("kern.hakios.cellular_operator", op, &on, NULL, 0) != 0) {
		op[0] = '\0';
	}
	op[sizeof(op) - 1] = '\0';
	BOOL line_on = (sim > 0) && g_sim_enabled[0] && ((mode & MODE_AIRPLANE) == 0);
	if (!line_on) {
		bars = 0;
		data = 0;
	}
	if (bars < 0) {
		bars = 0;
	}
	if (bars > 4) {
		bars = 4;
	}
	/* STStatusBarDataCellularType: 0=none, 4=3G, 6=LTE, 10=5G; status: 5=Connected, 2=Searching */
	/* Hide cellular RAT badge while Wi-Fi is active so STUIStatusBar renders the Wi-Fi icon in the shared slot. */
	int st_type = 0;
	BOOL slot1_is_data = (g_data_slot == 1 || !has_sim2() || !g_sim_enabled[1]);
	if (!wifi_active && line_on && slot1_is_data && data && (mode & (MODE_DATA_OFF | MODE_AIRPLANE)) == 0) {
		st_type = (radio == 12) ? 10 : (radio == 8) ? 6 : (radio == 5) ? 4 : 0;
	}
	int st_status = (line_on && (reg || bars > 0)) ? 5 : 2;
	entry = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(ce_cls, sel_registerName("alloc")),
	    sel_registerName("init"));
	if (entry == nil) {
		return nil;
	}
	@try {
		[entry setValue:[NSNumber numberWithBool:line_on] forKey:@"enabled"];
		[entry setValue:[NSNumber numberWithInt:bars] forKey:@"rawValue"];
		[entry setValue:[NSNumber numberWithInt:bars] forKey:@"displayValue"];
		[entry setValue:[NSNumber numberWithBool:NO] forKey:@"displayRawValue"];
		[entry setValue:[NSNumber numberWithInt:st_status] forKey:@"status"];
		[entry setValue:[NSNumber numberWithInt:st_type] forKey:@"type"];
		if (line_on) {
			NSString *opStr = (op[0] != '\0') ? [NSString stringWithUTF8String:op] : valid_operator_name_for_slot(1);
			kvc_try(entry, @"string", opStr ?: (pref_is_zh() ? @"主号" : @"Primary"));
		}
	} @catch (NSException *e) {
		cell_log("statusbar: cellular entry KVC failed: %s", e.name.UTF8String);
	}
	return [entry autorelease];
}

/* Secondary SIM status bar entry: only populated when QMI UIM reports a real card in slot 2. */
static id
make_disabled_cell_entry(void)
{
	Class ce_cls = objc_getClass("STStatusBarDataCellularEntry");
	if (ce_cls == Nil) {
		return nil;
	}
	id entry = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(ce_cls, sel_registerName("alloc")),
	    sel_registerName("init"));
	if (entry == nil) {
		return nil;
	}
	@try {
		[entry setValue:[NSNumber numberWithBool:NO] forKey:@"enabled"];
		[entry setValue:[NSNumber numberWithInt:0] forKey:@"rawValue"];
		[entry setValue:[NSNumber numberWithInt:0] forKey:@"displayValue"];
		[entry setValue:[NSNumber numberWithBool:NO] forKey:@"displayRawValue"];
		[entry setValue:[NSNumber numberWithInt:0] forKey:@"status"];
		[entry setValue:[NSNumber numberWithInt:0] forKey:@"type"];
	} @catch (NSException *e) {
		(void)e;
	}
	return [entry autorelease];
}

static id
make_secondary_cell_entry(BOOL wifi_active)
{
	static Class ce_cls;
	int sim2 = kernel_int("kern.hakios.cellular_sim2");
	int mode = kernel_int("kern.hakios.cellular_mode");
	int bars = kernel_int("kern.hakios.cellular_bars2");
	int reg2 = kernel_int("kern.hakios.cellular_registered2");
	int data = kernel_int("kern.hakios.cellular_data");
	int radio = kernel_int("kern.hakios.cellular_radio2");
	if (!radio && kernel_int("kern.hakios.cellular_nas_slot") == 2) radio = kernel_int("kern.hakios.cellular_radio");
	id entry;

	if (sim2 < 1 || !g_sim_enabled[1]) {
		return make_disabled_cell_entry();
	}
	if (ce_cls == Nil) {
		ce_cls = objc_getClass("STStatusBarDataCellularEntry");
	}
	if (ce_cls == Nil) {
		return nil;
	}
	if ((mode & MODE_AIRPLANE) != 0) {
		bars = 0;
	} else {
		if (bars < 0) {
			bars = 0;
		}
		if (bars > 4) {
			bars = 4;
		}
	}
	int st_type = 0;
	if (!wifi_active && data && g_data_slot == 2 && (mode & (MODE_DATA_OFF | MODE_AIRPLANE)) == 0) {
		st_type = (radio == 12) ? 10 : (radio == 8) ? 6 : (radio == 5) ? 4 : 0;
	}
	entry = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(ce_cls, sel_registerName("alloc")),
	    sel_registerName("init"));
	if (entry == nil) {
		return nil;
	}
	@try {
		[entry setValue:[NSNumber numberWithBool:((mode & MODE_AIRPLANE) == 0)] forKey:@"enabled"];
		[entry setValue:[NSNumber numberWithInt:bars] forKey:@"rawValue"];
		[entry setValue:[NSNumber numberWithInt:bars] forKey:@"displayValue"];
		[entry setValue:[NSNumber numberWithBool:NO] forKey:@"displayRawValue"];
		BOOL s2_reg = (mode & MODE_AIRPLANE) == 0 &&
		    (reg2 > 0 || (kernel_int("kern.hakios.cellular_nas_slot") == 2 && kernel_int("kern.hakios.cellular_registered") > 0));
		[entry setValue:[NSNumber numberWithInt:(s2_reg ? 5 : 2)] forKey:@"status"];
		[entry setValue:[NSNumber numberWithInt:st_type] forKey:@"type"];
		/* Use SIM 2's own confirmed operator name, never SIM 1's. */
		if (!(mode & MODE_AIRPLANE)) kvc_try(entry, @"string", valid_operator_name_for_slot(2));
	} @catch (NSException *e) {
		cell_log("statusbar: secondary cellular entry KVC failed: %s", e.name.UTF8String);
	}
	return [entry autorelease];
}

static id
augment_status_data_ex(id data, BOOL force_copy)
{
	if (data == nil) {
		return nil;
	}
	@try {
		prefs_load();
		BOOL native_wifi = NO;
		@try {
			id existing_wifi = [data valueForKey:@"wifiEntry"];
			if (existing_wifi != nil) {
				id en = [existing_wifi valueForKey:@"enabled"];
				if (en != nil && [en respondsToSelector:@selector(boolValue)] && [en boolValue]) {
					native_wifi = YES;
				}
			}
		} @catch (NSException *e) {
			(void)e;
		}
		BOOL en0_up = wifi_en0_connected();
		BOOL wifi_active = en0_up;
		int mode = kernel_int("kern.hakios.cellular_mode");
		BOOL airplane_on = (mode & MODE_AIRPLANE) != 0;
		BOOL lone_second = (!g_sim_enabled[0] || kernel_int("kern.hakios.cellular_sim1") <= 0) && g_sim_enabled[1] && has_sim2();
		id entry = lone_second ? make_secondary_cell_entry(wifi_active) : make_cell_entry(wifi_active);
		id sec = lone_second ? make_disabled_cell_entry() : make_secondary_cell_entry(wifi_active);
		id wifi_entry = nil;
		id airplane_entry = nil;
		id mut = nil;
		id target = nil;

		if (entry == nil) {
			return data;
		}
		if (en0_up && !native_wifi) {
			wifi_entry = make_wifi_entry(YES);
		} else if (!en0_up) {
			wifi_entry = make_wifi_entry(NO);
		}
		if (airplane_on) {
			airplane_entry = make_airplane_entry(YES);
		}
		if (!force_copy && [data respondsToSelector:sel_registerName("setCellularEntry:")]) {
			target = data;
		} else {
			mut = [data respondsToSelector:@selector(mutableCopyWithZone:)] ? [data mutableCopy] : nil;
			if (mut != nil && ![mut respondsToSelector:sel_registerName("setCellularEntry:")]) {
				[mut release];
				mut = nil;
			}
			if (mut == nil && [data respondsToSelector:sel_registerName("setCellularEntry:")]) {
				mut = [data retain];
			}
			if (mut == nil) {
				Class mcls = objc_getClass("STMutableStatusBarData");
				if (mcls != Nil) {
					mut = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(mcls, sel_registerName("alloc")),
					    sel_registerName("init"));
				}
			}
			if (mut != nil && [mut respondsToSelector:sel_registerName("setCellularEntry:")]) {
				target = mut;
			} else {
				[mut release];
				return data;
			}
		}
		/* Preserve system entries even when STMutableStatusBarData was created empty. */
		@try {
			id battery = [data valueForKey:@"mainBatteryEntry"];
			int soc = -1;
			size_t size = sizeof(soc);
			if (sysctlbyname("kern.hakios.battery_soc", &soc, &size, NULL, 0) == 0 &&
			    soc >= 0 && soc <= 100 && [target respondsToSelector:sel_registerName("setMainBatteryEntry:")]) {
				Class cls = objc_getClass("STStatusBarDataBatteryEntry");
				/* Control Center consumes the formatted detail separately from capacity.
				 * Preserve a correct native entry, including its localized text. */
				NSString *detail = [NSString stringWithFormat:@"%d%%", soc];
				id b = nil;
				BOOL native_ok = NO;
				@try {
					id native_text = [battery valueForKey:@"detailString"];
					native_ok = battery && [[battery valueForKey:@"enabled"] boolValue] &&
					    [[battery valueForKey:@"capacity"] intValue] == soc &&
					    [native_text isKindOfClass:[NSString class]] && [native_text length] > 0;
				} @catch (NSException *e) { (void)e; }
				if (native_ok) {
					b = battery;
				} else {
					if ([battery respondsToSelector:@selector(mutableCopyWithZone:)])
						b = [[battery mutableCopy] autorelease];
					if (!b || b == battery) {
						b = cls ? [[[cls alloc] init] autorelease] : nil;
						if (battery && b) {
							for (NSString *key in @[@"state", @"saverModeActive", @"prominentlyShowsDetailString"]) {
								@try { kvc_try(b, key, [battery valueForKey:key]); } @catch (NSException *e) { (void)e; }
							}
						}
					}
					if (b) {
						[b setValue:@(soc) forKey:@"capacity"];
						[b setValue:@(YES) forKey:@"enabled"];
						/* Some builds expose detailString through KVC only. */
						@try { [b setValue:detail forKey:@"detailString"]; }
						@catch (NSException *e) { (void)e; }
					}
				}
				if (b || battery) [target setValue:(b ?: battery) forKey:@"mainBatteryEntry"];
				static int logs;
				static int prior_soc = -1;
				if (logs++ < 3 || soc != prior_soc) {
					prior_soc = soc;
					id published = [target valueForKey:@"mainBatteryEntry"];
					id text = [published valueForKey:@"detailString"];
					cell_log("battery: soc=%d native=%d published=%d detail=%d", soc, native_ok,
					    [[published valueForKey:@"capacity"] intValue],
					    [text isKindOfClass:[NSString class]] && [text length] > 0);
				}
			} else if (battery && target != data && [target respondsToSelector:sel_registerName("setMainBatteryEntry:")]) {
				[target setValue:battery forKey:@"mainBatteryEntry"];
			}
		} @catch (NSException *e) {
			static unsigned failures;
			if (failures++ < 3) cell_log("battery: update failed %s", e.name.UTF8String);
		}
		((void (*)(id, SEL, id))objc_msgSend)(target, sel_registerName("setCellularEntry:"), entry);
		if (sec != nil && [target respondsToSelector:sel_registerName("setSecondaryCellularEntry:")]) {
			((void (*)(id, SEL, id))objc_msgSend)(target, sel_registerName("setSecondaryCellularEntry:"), sec);
		}
		if (wifi_entry != nil && [target respondsToSelector:sel_registerName("setWifiEntry:")]) {
			((void (*)(id, SEL, id))objc_msgSend)(target, sel_registerName("setWifiEntry:"), wifi_entry);
		}
		if (airplane_entry != nil && [target respondsToSelector:sel_registerName("setAirplaneModeEntry:")]) {
			((void (*)(id, SEL, id))objc_msgSend)(target, sel_registerName("setAirplaneModeEntry:"), airplane_entry);
		}
		return mut != nil ? [mut autorelease] : data;
	} @catch (NSException *e) {
		cell_log("statusbar: augment_status_data EXCEPTION: %s", e.name.UTF8String);
	}
	return data;
}

static id
augment_status_data(id data)
{
	return augment_status_data_ex(data, NO);
}

static void
my_stbar_update(id self, SEL _cmd, id data)
{
	if (sb_data_logs++ < 3) {
		log_status_data("STUIStatusBar", self, data);
	}
	orig_stbar_update(self, _cmd, augment_status_data(data));
}

static void
my_stbar_update_c(id self, SEL _cmd, id data, id completion)
{
	if (sb_data_logs++ < 3) {
		log_status_data("STUIStatusBarC", self, data);
	}
	orig_stbar_update_c(self, _cmd, augment_status_data(data), completion);
}

static void
my_agg_update(id self, SEL _cmd, id data)
{
	if (sb_agg_logs++ < 3) {
		log_status_data("Aggregator", self, data);
	}
	orig_agg_update(self, _cmd, augment_status_data(data));
}

static int sb_bar_logs;
static const char *
desc_of(id o)
{
	NSString *s;

	if (o == nil) {
		return "(nil)";
	}
	s = [o description];
	return [s isKindOfClass:[NSString class]] ? [s UTF8String] : "?";
}

static int sb_last_window_count;
static int sb_apply_detail_logs;
static BOOL sb_ever_applied;

static void
apply_statusbar_view(id v, int depth)
{
	if (v == nil || depth > 12) {
		return;
	}
	Class bar_cls = objc_getClass("STUIStatusBar");
	if (bar_cls != Nil && [v isKindOfClass:bar_cls]) {
		id cur = nil;
		@try {
			cur = [v valueForKey:@"currentData"];
		} @catch (NSException *e) {
			cur = nil;
		}
		if (cur == nil) {
			Class mcls = objc_getClass("STMutableStatusBarData");
			if (mcls != Nil) {
				cur = [((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(mcls, sel_registerName("alloc")),
				    sel_registerName("init")) autorelease];
			}
		}
		if (cur != nil && orig_stbar_update != NULL) {
			/* Never mutate currentData in place: STUIStatusBar diffs against that snapshot. */
			id aug = augment_status_data_ex(cur, YES);
			if (aug != nil) {
				orig_stbar_update(v, sel_registerName("updateWithData:"), aug);
				sb_applied_count++;
				if (sb_apply_detail_logs < 2) {
					sb_apply_detail_logs++;
					id ce = nil, se = nil, we = nil;
					@try {
						ce = [aug valueForKey:@"cellularEntry"];
						se = [aug valueForKey:@"secondaryCellularEntry"];
						we = [aug valueForKey:@"wifiEntry"];
					} @catch (NSException *e) {
						(void)e;
					}
					cell_log("statusbar: applied bar#%d cur=%p aug=%p same=%d wifi=%s cell=%s sec=%s",
					    sb_applied_count, (void *)cur, (void *)aug, cur == aug ? 1 : 0,
					    desc_of(we), desc_of(ce), desc_of(se));
				}
			}
		}
	}
	@try {
		NSArray *subs = [v valueForKey:@"subviews"];
		if ([subs isKindOfClass:[NSArray class]]) {
			for (id sv in (NSArray *)subs) {
				apply_statusbar_view(sv, depth + 1);
			}
		}
	} @catch (NSException *e) {
	}
}

static void
apply_statusbar(void)
{
	Class uiapp = objc_getClass("UIApplication");
	id app, windows;
	NSMutableArray *all_windows = [NSMutableArray array];
	NSMutableSet *seen = [NSMutableSet set];

	if (uiapp == Nil) {
		sb_last_window_count = 0;
		return;
	}
	app = ((id (*)(id, SEL))objc_msgSend)(uiapp, sel_registerName("sharedApplication"));
	if (app == nil) {
		sb_last_window_count = 0;
		return;
	}
	@try {
		windows = ((id (*)(id, SEL))objc_msgSend)(app, sel_registerName("windows"));
		if ([windows isKindOfClass:[NSArray class]]) {
			for (id w in (NSArray *)windows) {
				NSValue *key = [NSValue valueWithPointer:(const void *)w];
				if (![seen containsObject:key]) {
					[seen addObject:key];
					[all_windows addObject:w];
				}
			}
		}
	} @catch (NSException *e) {
		(void)e;
	}
	@try {
		if ([app respondsToSelector:sel_registerName("connectedScenes")]) {
			id scenes = ((id (*)(id, SEL))objc_msgSend)(app, sel_registerName("connectedScenes"));
			if ([scenes respondsToSelector:@selector(countByEnumeratingWithState:objects:count:)]) {
				for (id scene in scenes) {
					if ([scene respondsToSelector:sel_registerName("windows")]) {
						id sws = ((id (*)(id, SEL))objc_msgSend)(scene, sel_registerName("windows"));
						if ([sws isKindOfClass:[NSArray class]]) {
							for (id w in (NSArray *)sws) {
								NSValue *key = [NSValue valueWithPointer:(const void *)w];
								if (![seen containsObject:key]) {
									[seen addObject:key];
									[all_windows addObject:w];
								}
							}
						}
					}
				}
			}
		}
	} @catch (NSException *e) {
		(void)e;
	}
	sb_last_window_count = (int)[all_windows count];
	sb_applied_count = 0;
	for (id w in all_windows) {
		apply_statusbar_view(w, 0);
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:@"HKStatusBarUpdated" object:nil];
}

static void
hakios_sb_try_hooks(void)
{
	static BOOL h1, h2, h3;
	Class cls;

	if (!h1 && (cls = objc_getClass("STUIStatusBar")) != Nil) {
		cell_hook(cls, "updateWithData:", "v24@0:8@16", (IMP)my_stbar_update, (IMP *)&orig_stbar_update);
		h1 = YES;
	}
	if (!h2 && (cls = objc_getClass("STUIStatusBar")) != Nil) {
		cell_hook(cls, "_updateWithData:completionHandler:", "v32@0:8@16@?24", (IMP)my_stbar_update_c,
		    (IMP *)&orig_stbar_update_c);
		h2 = YES;
	}
	if (!h3 && (cls = objc_getClass("STUIStatusBarDataAggregator")) != Nil) {
		cell_hook(cls, "updateWithData:", "v24@0:8@16", (IMP)my_agg_update, (IMP *)&orig_agg_update);
		h3 = YES;
	}
}

static void
probe_statusbar(void)
{
	static const char *const names[] = {
		"SBStatusBarStateAggregator", "SBStatusBarDataManager", "SBStatusBarManager",
		"SBSystemStatusBarManager", "SBStatusBarDataAggregator",
		"STUIStatusBarData", "STUIStatusBarDataAggregator", "STUIStatusBarStateAggregator",
		"STUIStatusBar", "STUIStatusBarCellularItem", "STUIStatusBarCellularDataEntry",
		"STUIStatusBarDataEntry", "STUIStatusBarSignalStrengthItemView", "STUIStatusBarCellularNetworkTypeView",
		"STUIStatusBarCellularSignalView", "STUIStatusBarBatteryItem", "STUIStatusBarTimeItem",
		"STStatusBarData", "STStatusBarDataCellularEntry", "STStatusBarDataAggregator",
		"SBStatusBarSignalStrengthItem", "SBStatusBarCellularItem",
		"STMutableStatusBarData", "STMutableStatusBarDataCellularEntry", "STStatusBarDataEntry",
		"STStatusBarDataStringEntry", "STStatusBarDataImageEntry", "STStatusBarDataSignalStrengthEntry",
		"STStatusBarDataBoolEntry", "STUIStatusBarCellularItemTypeStringProvider", "STUIStatusBarCellularSignalView",
		"STTelephonyStatusDomainDataProvider", "STTelephonyStatusDomainData", "STTelephonyStatusDomainPublisher",
		"STTelephonyStatusDomain", "STStatusDomainData", "STStatusDomainPublisher", "STSystemStatusDomainData",
	};
	uint32_t n = _dyld_image_count();
	int present = 0;

	for (uint32_t i = 0; i < n; i++) {
		const char *nm = _dyld_get_image_name(i);

		if (nm != NULL && (strstr(nm, "Status") != NULL || strstr(nm, "Telephony") != NULL ||
		    strstr(nm, "SpringBoard") != NULL || strstr(nm, "FrontBoard") != NULL)) {
			cell_log("probe: image %s", nm);
		}
	}
	for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		if (objc_getClass(names[i]) != Nil) {
			present++;
			cell_log("probe: %s present", names[i]);
			probe_dump_class(names[i]);
		}
	}
	cell_log("probe: statusbar classes present %d of %zu", present, sizeof(names) / sizeof(names[0]));
}

static void hakios_cell_try_hooks(void);

static void
cell_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;
	(void)slide;
	if (h == NULL || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "GeneralSettingsUI") != NULL ||
	    strstr(info.dli_fname, "SettingsCellular") != NULL) {
		dispatch_async(dispatch_get_main_queue(), ^{
			hakios_cell_try_hooks();
		});
	}
}

static BOOL
cell_bb_native_enabled(void)
{
	char ba[1024];
	size_t len = sizeof(ba) - 1;
	if (sysctlbyname("kern.bootargs", ba, &len, NULL, 0) != 0) {
		return NO;
	}
	ba[len < sizeof(ba) ? len : sizeof(ba) - 1] = '\0';
	const char *p = ba;
	while (*p != '\0') {
		while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
		const char *s = p;
		while (*p != '\0' && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') p++;
		if ((size_t)(p - s) == 4 && memcmp(s, "bb=1", 4) == 0) {
			return YES;
		}
	}
	return NO;
}

__attribute__((constructor))
static void
hakios_cellular_init(void)
{
	if (cell_bb_native_enabled()) {
		return;
	}
	const char *proc = getprogname();
	BOOL prefs = proc != NULL && strcmp(proc, "Preferences") == 0;
	BOOL springboard = proc != NULL && strcmp(proc, "SpringBoard") == 0;
	BOOL cc_ext = proc != NULL && (strcmp(proc, "ToggleCellularDataModeExtension") == 0 ||
	    strcmp(proc, "ControlCenterControlsExtension") == 0);
	BOOL phone_or_sms = proc != NULL && (strcmp(proc, "MobilePhone") == 0 || strcmp(proc, "MobileSMS") == 0);
	BOOL daemon_ct = proc != NULL && (strcmp(proc, "callservicesd") == 0 || strcmp(proc, "imagent") == 0 ||
	    strcmp(proc, "IMDPersistenceAgent") == 0);

	cell_fd = open("/dev/console", O_WRONLY | O_NOCTTY);
	if (cell_fd < 0) {
		return;
	}
	cell_asked = [[NSMutableSet alloc] init];
	ct_seen = [[NSMutableSet alloc] init];
	cell_log("loaded (Preferences=%d phone_or_sms=%d daemon_ct=%d cc_ext=%d)", prefs ? 1 : 0, phone_or_sms ? 1 : 0,
	    daemon_ct ? 1 : 0, cc_ext ? 1 : 0);
	cell_log_state();
	if (!springboard) {
		static int proc_prefs_tok = NOTIFY_TOKEN_INVALID;
		if (proc_prefs_tok == NOTIFY_TOKEN_INVALID) {
			notify_register_dispatch(HAKIOS_CELL_PREFS_NOTIFY, &proc_prefs_tok, dispatch_get_main_queue(), ^(int token) {
				(void)token;
				@autoreleasepool {
					prefs_load();
					sync_data_voice_prefs();
					[[NSNotificationCenter defaultCenter] postNotificationName:@"CTCellularPlanInfoDidChangeNotification" object:nil];
					cell_log("dsds: synced from prefs notify (data=%d voice=%d s1=%d s2=%d)",
					    g_data_slot, g_voice_slot, g_sim_enabled[0] ? 1 : 0, g_sim_enabled[1] ? 1 : 0);
				}
			});
		}
	}
	if (springboard) {
		hakios_sb_try_hooks();
		/* Connectivity controls can query CT directly in SpringBoard. */
		cell_hook_ct();
		install_ct_c_hooks();
		hook_cc_dynamic_classes();
		[[NSNotificationCenter defaultCenter] addObserverForName:NSBundleDidLoadNotification
		    object:nil queue:nil usingBlock:^(NSNotification *note) {
			(void)note;
			hook_cc_dynamic_classes();
		}];
		dispatch_source_t sb_det = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
		    dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
		if (sb_det != NULL) {
			__block int sb_ticks = 0;
			__block BOOL det_hooked = NO, cc_logged = NO;
			dispatch_source_set_timer(sb_det, dispatch_time(DISPATCH_TIME_NOW, 1ull * NSEC_PER_SEC),
			    2ull * NSEC_PER_SEC, 200ull * NSEC_PER_MSEC);
			dispatch_source_set_event_handler(sb_det, ^{
				install_ct_c_hooks();
				cell_hook_ct();
				if (!det_hooked) {
					Class det = objc_getClass("PSCellularDataSettingsDetail");
					if (det != Nil) {
						det_hooked = YES;
						cell_hook_meta(det, "deviceSupportsCellularData", "B16@0:8", (IMP)my_supports, NULL);
						cell_hook_meta(det, "isEnabled", "B16@0:8", (IMP)my_detail_enabled, NULL);
						cell_hook_meta(det, "setEnabled:", "v20@0:8B16", (IMP)my_detail_set, NULL);
					}
				}
				if (!cc_logged && sb_ticks >= 2) {
					cc_logged = YES;
					cell_log("SpringBoard CC classes: CellularDataVC=%d Detail=%d",
					    objc_getClass("CCUIConnectivityCellularDataViewController") != Nil ? 1 : 0,
					    objc_getClass("PSCellularDataSettingsDetail") != Nil ? 1 : 0);
				}
				if (sb_ticks == 5) {
					static BOOL cc_cls_probed;
					if (!cc_cls_probed) {
						cc_cls_probed = YES;
						unsigned ncls = 0, hits = 0;
						Class *all = objc_copyClassList(&ncls);
						NSMutableArray<NSString *> *found = [NSMutableArray array];
						for (unsigned i = 0; all != NULL && i < ncls && hits < 25; i++) {
							const char *cn = class_getName(all[i]);
							if (cn != NULL && (strstr(cn, "Connectivity") != NULL ||
							    strstr(cn, "CellularData") != NULL ||
							    strstr(cn, "ToggleCellular") != NULL)) {
								[found addObject:@(cn)];
								hits++;
							}
						}
						free(all);
						cell_log("CC class probe (%u/%u): %s", hits, ncls,
						    [[found componentsJoinedByString:@" "] UTF8String] ?: "");
					}
				}
				if (++sb_ticks >= 15) {
					dispatch_source_cancel(sb_det);
				}
			});
			dispatch_resume(sb_det);
		}
		static unsigned line_generation;
		static int sb_prefs_tok = NOTIFY_TOKEN_INVALID;
		if (sb_prefs_tok == NOTIFY_TOKEN_INVALID) {
			notify_register_dispatch(HAKIOS_CELL_PREFS_NOTIFY, &sb_prefs_tok, dispatch_get_main_queue(), ^(int token) {
				(void)token;
				@autoreleasepool {
					prefs_load();
					sync_data_voice_prefs();
					apply_statusbar();
					unsigned generation = ++line_generation;
					dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC),
					    dispatch_get_main_queue(), ^{
						if (generation == line_generation) apply_statusbar();
					});
					cell_log("statusbar: synced from prefs notify (data=%d s1=%d s2=%d)",
					    g_data_slot, g_sim_enabled[0] ? 1 : 0, g_sim_enabled[1] ? 1 : 0);
				}
			});
		}
		static dispatch_source_t sb_refresh_timer;
		sb_refresh_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
		if (sb_refresh_timer != NULL) {
			__block int last_radio = -1, last_bars2 = -1, last_reg2 = -1, last_radio2 = -1;
			__block unsigned last_mode = 0xffffffffu;
			__block int last_data_slot = -1, last_soc = -1;
			__block BOOL last_s1 = YES, last_s2 = YES, last_wifi_up = NO;
			__block int refresh_logs = 0;
			__block BOOL zero_bar_logged = NO;
			dispatch_source_set_timer(sb_refresh_timer, dispatch_time(DISPATCH_TIME_NOW, 3ull * NSEC_PER_SEC),
			    2ull * NSEC_PER_SEC, 250ull * NSEC_PER_MSEC);
			dispatch_source_set_event_handler(sb_refresh_timer, ^{
				@autoreleasepool {
					prefs_load();
					int sim = kernel_int("kern.hakios.cellular_sim");
					int sim2 = kernel_int("kern.hakios.cellular_sim2");
					int bars = kernel_int("kern.hakios.cellular_bars1");
					int bars2 = kernel_int("kern.hakios.cellular_bars2");
					int data = kernel_int("kern.hakios.cellular_data");
					int reg = kernel_int("kern.hakios.cellular_registered");
					int reg2 = kernel_int("kern.hakios.cellular_registered2");
					int radio = kernel_int("kern.hakios.cellular_radio");
					int radio2 = kernel_int("kern.hakios.cellular_radio2");
					unsigned mode = (unsigned)kernel_int("kern.hakios.cellular_mode");
					BOOL wifi_up = wifi_en0_connected();
					int soc = kernel_int("kern.hakios.battery_soc");
					BOOL changed = ((unsigned)bars != sb_applied_bars ||
					    bars2 != last_bars2 || reg2 != last_reg2 || radio2 != last_radio2 ||
					    (unsigned)data != sb_applied_data ||
					    (unsigned)reg != sb_applied_reg ||
					    radio != last_radio ||
					    mode != last_mode ||
					    g_data_slot != last_data_slot ||
					    g_sim_enabled[0] != last_s1 ||
					    g_sim_enabled[1] != last_s2 ||
					    wifi_up != last_wifi_up || soc != last_soc);
					BOOL keep_5g = (data == 1 && (mode & (MODE_DATA_OFF | MODE_AIRPLANE)) == 0 && (++sb_tick % 3) == 0);
					if (changed || keep_5g || !sb_ever_applied) {
						apply_statusbar();
						if (sb_applied_count > 0) {
							sb_ever_applied = YES;
							sb_applied_bars = (unsigned)bars;
							sb_applied_data = (unsigned)data;
							sb_applied_reg = (unsigned)reg;
							last_radio = radio;
							last_bars2 = bars2;
							last_reg2 = reg2;
							last_radio2 = radio2;
							last_mode = mode;
							last_data_slot = g_data_slot;
							last_s1 = g_sim_enabled[0];
							last_s2 = g_sim_enabled[1];
							if (last_wifi_up != wifi_up || last_soc != soc)
								cell_log("statusbar: en0=%d wifi=%d soc=%d views=%d", kernel_int("kern.hakios.en0_link_active"),
								    wifi_up, soc, sb_applied_count);
							last_wifi_up = wifi_up;
							last_soc = soc;
							if (refresh_logs < 6) {
								refresh_logs++;
								cell_log("statusbar: refreshed %d bar(s) in %d win(s) (wifi=%d bars=%d bars2=%d data=%d reg=%d radio=%d sim=%d sim2=%d s1=%d s2=%d dslot=%d mode=%u)",
								    sb_applied_count, sb_last_window_count, wifi_up ? 1 : 0, bars, bars2, data, reg, radio,
								    sim, sim2, g_sim_enabled[0] ? 1 : 0, g_sim_enabled[1] ? 1 : 0,
								    g_data_slot, mode);
							}
						} else if (!zero_bar_logged) {
							zero_bar_logged = YES;
							cell_log("statusbar: 0 bars found yet in %d win(s); will retry on next tick",
							    sb_last_window_count);
						}
					}
				}
			});
			dispatch_resume(sb_refresh_timer);
		}
		return;
	}
	if (cc_ext) {
		install_mg_hooks(YES);
		install_ct_c_hooks();
		cell_hook_ct();
		hook_cc_dynamic_classes();
		[[NSNotificationCenter defaultCenter] addObserverForName:NSBundleDidLoadNotification
		    object:nil queue:nil usingBlock:^(NSNotification *note) {
			(void)note;
			hook_cc_dynamic_classes();
		}];
		dispatch_source_t sb_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
		    dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
		if (sb_timer != NULL) {
			__block int sb_ticks = 0;
			__block BOOL det_hooked = NO;
			dispatch_source_set_timer(sb_timer, dispatch_time(DISPATCH_TIME_NOW, 300ull * NSEC_PER_MSEC),
			    500ull * NSEC_PER_MSEC, 50ull * NSEC_PER_MSEC);
			dispatch_source_set_event_handler(sb_timer, ^{
				cell_hook_ct();
				if (!det_hooked) {
					Class det = objc_getClass("PSCellularDataSettingsDetail");
					if (det != Nil) {
						det_hooked = YES;
						cell_hook_meta(det, "deviceSupportsCellularData", "B16@0:8", (IMP)my_supports, NULL);
						cell_hook_meta(det, "isEnabled", "B16@0:8", (IMP)my_detail_enabled, NULL);
						cell_hook_meta(det, "setEnabled:", "v20@0:8B16", (IMP)my_detail_set, NULL);
					}
				}
				if (++sb_ticks >= 20) {
					dispatch_source_cancel(sb_timer);
				}
			});
			dispatch_resume(sb_timer);
		}
		return;
	}
	if (prefs || phone_or_sms || daemon_ct) {
		install_mg_hooks(prefs);
	}
	if (prefs) {
		hook_cc_dynamic_classes();
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2ull * NSEC_PER_SEC),
		    dispatch_get_main_queue(), ^{
			static BOOL settings_probed;
			if (settings_probed) return;
			settings_probed = YES;
			probe_dump_chain("SettingsApp.CellularDataListItemProvider");
			probe_dump_chain("SettingsApp.SingleItemCellularTelephonyStateProvider");
			probe_dump_chain("SettingsApp.CellularTelephonyStateProvider");
			cell_log("probe: CT C syms getSettings=%d copySettings=%d getEnabledNP=%d",
			    dlsym(RTLD_DEFAULT, "_CTServerConnectionGetCellularDataSettings") != NULL ? 1 : 0,
			    dlsym(RTLD_DEFAULT, "_CTServerConnectionCopyCellularDataSettings") != NULL ? 1 : 0,
			    dlsym(RTLD_DEFAULT, "CTServerConnectionGetCellularDataIsEnabled") != NULL ? 1 : 0);
			Class ct_cls = objc_getClass("CoreTelephonyClient");
			if (ct_cls != Nil) {
				unsigned int mc = 0;
				Method *ms = class_copyMethodList(ct_cls, &mc);
				NSMutableArray *hits = [NSMutableArray array];
				for (unsigned int i = 0; i < mc && hits.count < 25; i++) {
					const char *sn = sel_getName(method_getName(ms[i]));
					if (sn && (strstr(sn, "DataEnabled") || strstr(sn, "DataStatus") || strstr(sn, "DataSettings"))) {
						[hits addObject:[NSString stringWithFormat:@"%s(%s)", sn, method_getTypeEncoding(ms[i]) ?: "?"]];
					}
				}
				if (ms) free(ms);
				cell_log("probe: CoreTelephonyClient data methods (%lu): %s",
				    (unsigned long)hits.count,
				    [[hits componentsJoinedByString:@" "] UTF8String] ?: "");
			}
		});
	}
	if (phone_or_sms) {
		/* Local notification only. Never rewrite the mask or the data slot here. */
		[[NSNotificationCenter defaultCenter] addObserverForName:@"HKSelectVoiceLine" object:nil
		    queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
			int slot = [note.object intValue];
			if (slot != 1 && slot != 2) return;
			prefs_load();
			int mask = kernel_int("kern.hakios.cellular_sim_mask");
			if ((mask & 3) != 3 || !has_sim2() || !g_sim_enabled[0] || !g_sim_enabled[1]) return;
			if (sysctlbyname("kern.hakios.cellular_voice_slot", NULL, NULL, &slot, sizeof(slot)) ||
			    kernel_int("kern.hakios.cellular_voice_slot") != slot) {
				cell_log("dsds: selection of slot %d failed, errno=%d", slot, errno);
				return;
			}
			g_voice_slot = slot;
			prefs_save();
			sync_data_voice_prefs();
			cell_log("dsds: user selected shared voice/SMS slot %d", slot);
		}];
	}
	if (phone_or_sms || daemon_ct) {
		cell_hook_ct();
		install_ids_unblock();
		dispatch_source_t ct_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
		    dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
		if (ct_timer != NULL) {
			__block int ct_ticks = 0;
			dispatch_source_set_timer(ct_timer, dispatch_time(DISPATCH_TIME_NOW, 100ull * NSEC_PER_MSEC),
			    300ull * NSEC_PER_MSEC, 50ull * NSEC_PER_MSEC);
			dispatch_source_set_event_handler(ct_timer, ^{
				cell_hook_ct();
				install_ids_unblock();
				if (++ct_ticks >= 30) {
					dispatch_source_cancel(ct_timer);
				}
			});
			dispatch_resume(ct_timer);
		}
		return;
	}
	if (!prefs) {
		return;
	}
	install_ct_c_hooks();
	_dyld_register_func_for_add_image(cell_image_added);
	hakios_cell_try_hooks();
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		cell_log("probe: Preferences UI (2 s)");
		probe_ui();
	});
	/*
	 * Classes of the settings bundles and CoreTelephony come in with later images: look again every half second on the
	 * main queue (each hook is made once; a class not there yet is simply tried again).
	 */
	dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());

	if (timer != NULL) {
		__block unsigned attempts = 0;
		dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 500ull * NSEC_PER_MSEC, 100ull * NSEC_PER_MSEC);
		dispatch_source_set_event_handler(timer, ^{
			allow_class_scan = YES;
			hakios_cell_try_hooks();
			/* Later bundles are covered by cell_image_added. */
			if (++attempts == 40) dispatch_source_cancel(timer);
		});
		dispatch_resume(timer);
	}
}

static void
hakios_cell_try_hooks(void)
{
	cell_hook_caps();
	cell_hook_ct();
	cell_hook_panes();
}
