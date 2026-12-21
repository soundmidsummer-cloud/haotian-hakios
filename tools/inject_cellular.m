/*
 * libhakios-cellular.dylib: makes the cellular settings of iOS visible on haotian, where the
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
 * The kernel's state for the pane is in the sysctls kern.hakios.cellular_* (sim, registered,
 * bars, operator; published by drivers/board/modem_sm8750.c).
 *
 * Everything it does is logged, once per key, to /dev/console as "hakios-cell: ...".
 */
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

static int cell_fd = -1;
static int cell_logs;

static void
cell_log(const char *format, ...)
{
	char line[512];
	int n;

	if (cell_fd < 0 || cell_logs > 200) {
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
	(void)write(cell_fd, line, len);
}

/* The capabilities this phone has but MobileGestalt does not tell Settings. */
static const char *const cell_capabilities[] = {
	"cellular-data",
};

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

static void
cell_hook(Class cls, const char *name, const char *want, IMP mine, IMP *orig)
{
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
	*orig = method_getImplementation(m);
	method_setImplementation(m, mine);
	cell_log("-[%s %s] hooked (%s)", class_getName(cls), name, types);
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
	int sim = -1, registered = -1, bars = -1, up = -1, data = -1;
	size_t n = sizeof(sim);
	char op[64] = "";
	size_t on = sizeof(op) - 1;

	(void)sysctlbyname("kern.hakios.cellular_sim", &sim, &n, NULL, 0);
	n = sizeof(registered);
	(void)sysctlbyname("kern.hakios.cellular_registered", &registered, &n, NULL, 0);
	n = sizeof(bars);
	(void)sysctlbyname("kern.hakios.cellular_bars", &bars, &n, NULL, 0);
	n = sizeof(up);
	(void)sysctlbyname("kern.hakios.cellular_up", &up, &n, NULL, 0);
	n = sizeof(data);
	(void)sysctlbyname("kern.hakios.cellular_data", &data, &n, NULL, 0);
	if (sysctlbyname("kern.hakios.cellular_operator", op, &on, NULL, 0) == 0) {
		op[on < sizeof(op) ? on : sizeof(op) - 1] = '\0';
	}
	cell_log("kernel state: sim=%d up=%d registered=%d bars=%d data=%d operator=\"%s\"", sim, up, registered, bars, data, op);
}

__attribute__((constructor))
static void
hakios_cellular_init(void)
{
	const char *proc = getprogname();
	BOOL prefs = proc != NULL && strcmp(proc, "Preferences") == 0;
	BOOL sb = proc != NULL && (strcmp(proc, "SpringBoard") == 0 || strcmp(proc, "PosterBoard") == 0);
	(void)sb;

	cell_fd = open("/dev/console", O_WRONLY | O_NOCTTY);
	if (cell_fd < 0) {
		return;
	}
	cell_asked = [[NSMutableSet alloc] init];
	cell_log("loaded (Preferences=%d)", prefs ? 1 : 0);
	cell_log_state();
	if (!prefs) {
		return;
	}
	cell_hook_caps();
	if (!cell_caps_hooked) {
		/* the Preferences framework's class may come in with a later image: try once on the main queue */
		dispatch_async(dispatch_get_main_queue(), ^{
			cell_hook_caps();
			if (!cell_caps_hooked) {
				cell_log("PSCapabilityManager still absent: capabilities left to iOS");
			}
		});
	}
}
