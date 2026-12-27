/* UIKit is loaded only in the UI hosts listed in inject.conf, never in imagent. */
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <notify.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

#define MODE_DATA_OFF 1
#define MODE_AIRPLANE 2

static int g_line_fd = -1;

static void
line_log(const char *fmt, ...)
{
	if (g_line_fd < 0) {
		g_line_fd = open("/dev/console", O_WRONLY | O_NOCTTY);
		if (g_line_fd < 0) return;
	}
	char buf[448];
	const char *proc = getprogname() ?: "?";
	int n = snprintf(buf, sizeof(buf), "hakios-line-ui: %s[%d]: ", proc, (int)getpid());
	if (n < 0 || (size_t)n >= sizeof(buf) - 2) return;
	va_list ap;
	va_start(ap, fmt);
	int m = vsnprintf(buf + n, sizeof(buf) - (size_t)n - 2, fmt, ap);
	va_end(ap);
	if (m < 0) return;
	size_t len = (size_t)n + (size_t)m;
	if (len >= sizeof(buf) - 2) len = sizeof(buf) - 2;
	buf[len++] = '\n';
	(void)write(g_line_fd, buf, len);
}

static int
read_state(const char *name)
{
	int value = -1;
	size_t n = sizeof(value);
	return sysctlbyname(name, &value, &n, NULL, 0) == 0 ? value : -1;
}

static int
live_lines(void)
{
	int mask = read_state("kern.hakios.cellular_sim_mask");
	if (mask < 0) return 0;
	return mask & ((read_state("kern.hakios.cellular_sim1") > 0 ? 1 : 0) |
	               (read_state("kern.hakios.cellular_sim2") > 0 ? 2 : 0));
}

static BOOL
zh(void)
{
	return [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"];
}

static NSString *
cellular_detail_value(int lines, BOOL on)
{
	if (!on) return zh() ? @"关闭" : @"Off";
	if (lines != 3) return zh() ? @"打开" : @"On";
	int slot = read_state("kern.hakios.cellular_data_slot");
	if (slot != 1 && slot != 2) slot = 1;
	if (!(lines & (1 << (slot - 1)))) slot = (lines & 1) ? 1 : 2;
	return slot == 2 ? (zh() ? @"副号" : @"Secondary") : (zh() ? @"主号" : @"Primary");
}

static BOOL
is_cellular_title(NSString *t)
{
	if (!t.length) return NO;
	return [@[@"蜂窝网络", @"蜂窩網路", @"Cellular", @"Mobile Service", @"Mobile Data"] containsObject:t];
}

static BOOL
is_cellular_status_token(NSString *t)
{
	if (!t.length) return NO;
	return [@[@"Off", @"关闭", @"關閉", @"On", @"打开", @"打開", @"Primary", @"Secondary", @"主号", @"副号"] containsObject:t];
}

static BOOL
is_off_token(NSString *t)
{
	if (!t.length) return NO;
	return [t isEqualToString:@"Off"] || [t isEqualToString:@"关闭"] || [t isEqualToString:@"關閉"];
}

static BOOL
contains_cellular_title(NSString *t)
{
	if (!t.length) return NO;
	for (NSString *k in @[@"蜂窝网络", @"蜂窩網路", @"Cellular", @"Mobile Service", @"Mobile Data"]) {
		if ([t rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL
contains_off_token(NSString *t)
{
	if (!t.length) return NO;
	return [t rangeOfString:@"关闭"].location != NSNotFound ||
	       [t rangeOfString:@"關閉"].location != NSNotFound ||
	       [t rangeOfString:@"Off" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL
contains_on_token(NSString *t)
{
	if (!t.length) return NO;
	for (NSString *k in @[@"Primary", @"Secondary", @"主号", @"副号", @"打开", @"打開"]) {
		if ([t rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL isPhone, isMessages, isSettings, isSpringBoard;
static char pickerKey, detailKey, prefBadgeKey, tapKey, colorKey;
static char containerKey, hiddenViewsKey;
static void refresh(void);

/* Keep the selection explicit. The modem uses a shared calls/SMS preference. */
static void
picker(UIWindow *window, int lines)
{
	UISegmentedControl *buttons = objc_getAssociatedObject(window, &pickerKey);
	if (lines != 3 || !window.isKeyWindow || window.windowLevel != UIWindowLevelNormal ||
	    !window.rootViewController || [window.rootViewController.presentedViewController isKindOfClass:UIAlertController.class]) {
		buttons.hidden = YES;
		return;
	}
	if (!buttons) {
		buttons = [[UISegmentedControl alloc] initWithItems:@[@"SIM 1", @"SIM 2"]];
		buttons.accessibilityIdentifier = @"hakios.linePicker";
		buttons.accessibilityLabel = zh() ? @"电话与短信默认号码" : @"Default for calls and SMS";
		buttons.backgroundColor = UIColor.secondarySystemBackgroundColor;
		buttons.translatesAutoresizingMaskIntoConstraints = NO;
		[window addSubview:buttons];
		[NSLayoutConstraint activateConstraints:@[
			[buttons.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-8],
			[buttons.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:52],
			[buttons.widthAnchor constraintEqualToConstant:132],
			[buttons.heightAnchor constraintEqualToConstant:34]]];
		objc_setAssociatedObject(window, &pickerKey, buttons, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[buttons addAction:[UIAction actionWithHandler:^(UIAction *action) {
			UISegmentedControl *sender = action.sender;
			NSInteger line = sender.selectedSegmentIndex + 1;
			if (live_lines() == 3 && (line == 1 || line == 2)) {
				[NSNotificationCenter.defaultCenter postNotificationName:@"HKSelectVoiceLine" object:@(line)];
			}
			refresh();
			if (isMessages) {
				for (int i = 1; i <= 3; ++i)
					dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 2LL * NSEC_PER_SEC),
					    dispatch_get_main_queue(), ^{ refresh(); });
			}
		}] forControlEvents:UIControlEventValueChanged];
	}
	buttons.hidden = NO;
	int selected = read_state("kern.hakios.cellular_voice_slot");
	int applied = isMessages ? read_state("kern.hakios.cellular_sms_slot_applied") : selected;
	buttons.selectedSegmentIndex = selected == 1 || selected == 2 ? selected - 1 : UISegmentedControlNoSegment;
	[buttons setTitle:selected == 1 && applied != 1 ? @"SIM 1…" : @"SIM 1" forSegmentAtIndex:0];
	[buttons setTitle:selected == 2 && applied != 2 ? @"SIM 2…" : @"SIM 2" forSegmentAtIndex:1];
	[window bringSubviewToFront:buttons];
}

static void
collect(UIView *view, NSMutableArray<UILabel *> *labels, int depth)
{
	if (!view || view.hidden || depth > 20) return;
	if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
	for (UIView *child in view.subviews) collect(child, labels, depth + 1);
}

static void
collect_acc_elements(id obj, NSMutableArray<NSString *> *accs, int depth)
{
	if (!obj || depth > 8 || accs.count >= 32) return;
	if ([obj respondsToSelector:@selector(accessibilityLabel)]) {
		id lbl = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(accessibilityLabel));
		if ([lbl isKindOfClass:NSString.class] && [(NSString *)lbl length] && ![accs containsObject:lbl]) {
			[accs addObject:lbl];
		}
	}
	if ([obj respondsToSelector:@selector(accessibilityValue)]) {
		id val = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(accessibilityValue));
		if ([val isKindOfClass:NSString.class] && [(NSString *)val length] && ![accs containsObject:val]) {
			[accs addObject:val];
		}
	}
	if ([obj respondsToSelector:@selector(accessibilityElements)]) {
		id els = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(accessibilityElements));
		if ([els isKindOfClass:NSArray.class]) {
			for (id child in (NSArray *)els) {
				if (accs.count >= 32) break;
				collect_acc_elements(child, accs, depth + 1);
			}
		}
	}
}

static void
collect_acc(UIView *view, NSMutableArray<NSString *> *accs, NSMutableArray<NSString *> *clsTree, int depth)
{
	if (!view || view.hidden || depth > 12) return;
	if (accs.count < 32 && view.accessibilityLabel.length && ![accs containsObject:view.accessibilityLabel]) {
		[accs addObject:view.accessibilityLabel];
	}
	if (accs.count < 32 && view.accessibilityValue.length && ![accs containsObject:view.accessibilityValue]) {
		[accs addObject:view.accessibilityValue];
	}
	if (clsTree.count < 16) [clsTree addObject:NSStringFromClass(view.class) ?: @"?"];
	for (UIView *child in view.subviews) collect_acc(child, accs, clsTree, depth + 1);
}

static BOOL
cell_is_cellular(UIView *cell, NSMutableArray<UILabel *> *labels, BOOL *accHasOff, BOOL *accHasOn)
{
	BOOL hit = NO;
	for (UILabel *label in labels) {
		if (is_cellular_title(label.text)) hit = YES;
		if (accHasOff && contains_off_token(label.text)) *accHasOff = YES;
		if (accHasOn && contains_on_token(label.text)) *accHasOn = YES;
	}
	NSMutableArray<NSString *> *accs = [NSMutableArray array];
	NSMutableArray<NSString *> *tree = [NSMutableArray array];
	collect_acc(cell, accs, tree, 0);
	collect_acc_elements(cell, accs, 0);
	for (NSString *a in accs) {
		if (contains_cellular_title(a)) hit = YES;
		if (accHasOff && contains_off_token(a)) *accHasOff = YES;
		if (accHasOn && contains_on_token(a)) *accHasOn = YES;
	}
	return hit;
}

static void (*orig_label_set_text)(id, SEL, id);
static void
my_label_set_text(id self, SEL _cmd, id text)
{
	if (isSettings && [text isKindOfClass:NSString.class] && is_off_token((NSString *)text)) {
		int lines = live_lines();
		int mode = read_state("kern.hakios.cellular_mode");
		if (lines > 0 && mode >= 0 && !(mode & 3)) {
			UIView *v = [(UIView *)self superview];
			for (int d = 0; v && d < 6; d++, v = v.superview) {
				if ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionViewCell.class]) {
					NSMutableArray<UILabel *> *labels = [NSMutableArray array];
					collect(v, labels, 0);
					if (cell_is_cellular(v, labels, NULL, NULL)) {
						NSString *val = cellular_detail_value(lines, YES);
						static BOOL logged_swz;
						if (!logged_swz) {
							logged_swz = YES;
							line_log("Settings UILabel setText intercepted '%s' -> '%s'",
							    [(NSString *)text UTF8String], val.UTF8String);
						}
						orig_label_set_text(self, _cmd, val);
						return;
					}
					break;
				}
			}
		}
	}
	orig_label_set_text(self, _cmd, text);
}

static int g_pref_cells_seen;
static int g_pref_cells_matched;
static NSMutableArray<NSString *> *g_pref_dump;
static BOOL pref_dumped;

/* Match a single visible Settings cell by its title or accessibilityLabel/elements. */
static void
settingsRow(UIView *cell, int lines, BOOL on)
{
	g_pref_cells_seen++;
	NSMutableArray<UILabel *> *labels = [NSMutableArray array];
	collect(cell, labels, 0);
	BOOL accHasOff = NO;
	BOOL accHasOn = NO;
	if (!cell_is_cellular(cell, labels, &accHasOff, &accHasOn)) {
		if (g_pref_dump && g_pref_dump.count < 10) {
			NSMutableArray<NSString *> *accs = [NSMutableArray array];
			NSMutableArray<NSString *> *tree = [NSMutableArray array];
			collect_acc(cell, accs, tree, 0);
			collect_acc_elements(cell, accs, 0);
			[g_pref_dump addObject:[NSString stringWithFormat:@"cls=%s acc=\"%s\" els=[%s]",
			    NSStringFromClass(cell.class).UTF8String ?: "?",
			    (cell.accessibilityLabel ?: @"").UTF8String,
			    [[accs componentsJoinedByString:@"|"] UTF8String] ?: ""]];
		}
		return;
	}
	g_pref_cells_matched++;

	NSString *value = cellular_detail_value(lines, on);
	BOOL matchedLabel = NO;
	BOOL updated = NO;
	for (UILabel *label in labels) {
		NSString *text = label.text ?: @"";
		if (is_cellular_status_token(text) || [text isEqual:objc_getAssociatedObject(label, &detailKey)]) {
			matchedLabel = YES;
			if (![text isEqualToString:value]) {
				label.text = value;
				updated = YES;
			}
			objc_setAssociatedObject(label, &detailKey, value, OBJC_ASSOCIATION_COPY_NONATOMIC);
		}
	}

	UILabel *badge = objc_getAssociatedObject(cell, &prefBadgeKey);
	if (matchedLabel) {
		if (badge) badge.hidden = YES;
	} else {
		static BOOL logged_swiftui;
		if (!logged_swiftui) {
			logged_swiftui = YES;
			NSMutableArray<NSString *> *accs = [NSMutableArray array];
			NSMutableArray<NSString *> *tree = [NSMutableArray array];
			collect_acc(cell, accs, tree, 0);
			collect_acc_elements(cell, accs, 0);
			line_log("PrefCell swiftui cls=%s frame=(%.0f,%.0f,%.0f,%.0f) on=%d accOff=%d accOn=%d accs=[%s]",
			    NSStringFromClass(cell.class).UTF8String ?: "?",
			    cell.frame.origin.x, cell.frame.origin.y,
			    cell.bounds.size.width, cell.bounds.size.height,
			    on ? 1 : 0, accHasOff ? 1 : 0, accHasOn ? 1 : 0,
			    [[accs componentsJoinedByString:@"|"] UTF8String] ?: "");
		}
		if (on && (accHasOff || !accHasOn) && cell.bounds.size.width >= 180.0 && cell.bounds.size.height >= 30.0) {
			if (!badge) {
				badge = [[UILabel alloc] initWithFrame:CGRectZero];
				badge.textAlignment = NSTextAlignmentRight;
				badge.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightRegular];
				badge.textColor = UIColor.secondaryLabelColor;
				badge.userInteractionEnabled = NO;
				badge.opaque = YES;
				[cell addSubview:badge];
				objc_setAssociatedObject(cell, &prefBadgeKey, badge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			}
			badge.text = value;
			badge.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
			badge.frame = CGRectMake(cell.bounds.size.width - 116.0,
			    (cell.bounds.size.height - 26.0) * 0.5, 84.0, 26.0);
			badge.hidden = NO;
			[cell bringSubviewToFront:badge];
		} else if (badge) {
			badge.hidden = YES;
		}
	}

	static BOOL logged_update;
	if (updated && !logged_update) {
		logged_update = YES;
		line_log("Settings cellular row -> %s (lines=%d on=%d)", value.UTF8String, lines, on ? 1 : 0);
	}
}

static NSString *
carrier(int slot)
{
	static NSString *cached1, *cached2;
	char text[64] = {0};
	size_t size = sizeof(text) - 1;
	const char *key = slot == 1 ? "kern.hakios.cellular_operator" : "kern.hakios.cellular_operator2";
	NSString *fresh = nil;
	if (sysctlbyname(key, text, &size, NULL, 0) == 0 && text[0] != '\0') {
		fresh = [NSString stringWithUTF8String:text];
	}
	if (fresh.length) {
		if (slot == 1) cached1 = fresh;
		else cached2 = fresh;
		return fresh;
	}
	NSString *prev = (slot == 1) ? cached1 : cached2;
	if (prev.length) return prev;
	return slot == 2 ? (zh() ? @"副号" : @"Secondary") : (zh() ? @"主号" : @"Primary");
}

static NSString *
rat_text(int radio)
{
	if (radio == 12) return @"5G";
	if (radio == 8) return @"LTE";
	if (radio == 5) return @"3G";
	return nil;
}

static BOOL
is_in_control_center(UIView *view)
{
	for (UIView *v = view; v; v = v.superview) {
		NSString *c = NSStringFromClass(v.class) ?: @"";
		if ([c containsString:@"CCUI"] || [c containsString:@"ControlCenter"]) return YES;
	}
	for (UIResponder *r = view.nextResponder; r; r = r.nextResponder) {
		NSString *c = NSStringFromClass(r.class) ?: @"";
		if ([c containsString:@"CCUI"] || [c containsString:@"ControlCenter"]) return YES;
	}
	return NO;
}

static void
restore_hidden_views(UIView *container)
{
	if (!container) return;
	NSArray<UIView *> *saved = objc_getAssociatedObject(container, &hiddenViewsKey);
	for (UIView *v in saved) v.hidden = NO;
	objc_setAssociatedObject(container, &hiddenViewsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* Both the layout hook and queued notification work must agree on visibility.
 * An ancestor can fade or detach while the bar itself still reports alpha 1. */
static BOOL
cc_bar_visible(UIView *bar)
{
	if (!bar.window || bar.bounds.size.height < 34.0 || bar.bounds.size.width < 200.0) return NO;
	for (UIView *v = bar; v; v = v.superview) {
		if (v.hidden || v.alpha < 0.2) return NO;
	}
	return is_in_control_center(bar);
}

static void (*orig_stbar_layout)(id, SEL);
static void
my_stbar_layout(id self, SEL _cmd)
{
	orig_stbar_layout(self, _cmd);
	if (!isSpringBoard) return;
	UIView *bar = (UIView *)self;
	UIView *container = objc_getAssociatedObject(bar, &containerKey);
	if (container && (!cc_bar_visible(bar) || ![container isDescendantOfView:bar])) {
		container.hidden = YES;
		restore_hidden_views(container);
	}
}

static UIView *
make_dual_row(CGFloat y, CGFloat maxW, int bars, NSString *badgeText, NSString *op, NSString *rat, UIColor *tint)
{
	UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, maxW, 16)];
	row.userInteractionEnabled = NO;
	if (bars < 0) bars = 0;
	if (bars > 4) bars = 4;

	static const CGFloat heights[4] = { 4.0, 6.5, 9.0, 11.5 };
	for (int i = 0; i < 4; i++) {
		CGFloat h = heights[i];
		UIView *seg = [[UIView alloc] initWithFrame:CGRectMake(i * 4.0, 13.5 - h, 2.5, h)];
		seg.layer.cornerRadius = 1.0;
		seg.backgroundColor = (i < bars) ? tint : [tint colorWithAlphaComponent:0.32];
		[row addSubview:seg];
	}

	CGFloat x = 18.0;
	if (badgeText.length) {
		UILabel *pill = [[UILabel alloc] initWithFrame:CGRectMake(x, 2.0, 13.0, 12.0)];
		pill.text = badgeText;
		pill.textAlignment = NSTextAlignmentCenter;
		pill.font = [UIFont systemFontOfSize:9.0 weight:UIFontWeightBold];
		pill.textColor = tint;
		pill.backgroundColor = [tint colorWithAlphaComponent:0.22];
		pill.layer.cornerRadius = 3.0;
		pill.clipsToBounds = YES;
		[row addSubview:pill];
		x += 17.0;
	}

	UILabel *opLbl = [[UILabel alloc] initWithFrame:CGRectZero];
	opLbl.text = op;
	opLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
	opLbl.textColor = tint;
	[opLbl sizeToFit];
	CGFloat opMax = maxW - x - (rat.length ? 26.0 : 0.0);
	if (opMax < 20.0) opMax = 20.0;
	CGFloat opW = MIN(opLbl.bounds.size.width, opMax);
	opLbl.frame = CGRectMake(x, (16.0 - opLbl.bounds.size.height) * 0.5, opW, opLbl.bounds.size.height);
	[row addSubview:opLbl];
	x += opW;

	if (rat.length) {
		UILabel *ratLbl = [[UILabel alloc] initWithFrame:CGRectZero];
		ratLbl.text = rat;
		ratLbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
		ratLbl.textColor = tint;
		[ratLbl sizeToFit];
		if (x + 4.0 + ratLbl.bounds.size.width <= maxW) {
			ratLbl.frame = CGRectMake(x + 4.0, (16.0 - ratLbl.bounds.size.height) * 0.5,
			    ratLbl.bounds.size.width, ratLbl.bounds.size.height);
			[row addSubview:ratLbl];
		}
	}
	return row;
}

static void
controlCenterLines(UIView *bar, int lines)
{
	UIView *container = objc_getAssociatedObject(bar, &containerKey);
	if (container) {
		container.hidden = YES;
		restore_hidden_views(container);
	}
	if (lines == 0 || !cc_bar_visible(bar)) return;
	int mode = read_state("kern.hakios.cellular_mode");
	if (mode < 0 || (mode & MODE_AIRPLANE)) return;

	int b1 = read_state("kern.hakios.cellular_bars1");
	int b2 = read_state("kern.hakios.cellular_bars2");
	if (b1 < 0) b1 = 0;
	if (b1 > 4) b1 = 4;
	if (b2 < 0) b2 = 0;
	if (b2 > 4) b2 = 4;
	int nasSlot = read_state("kern.hakios.cellular_nas_slot");
	BOOL dataOn = !(mode & (MODE_DATA_OFF | MODE_AIRPLANE)) && read_state("kern.hakios.cellular_data") > 0;
	BOOL wifiActive = read_state("kern.hakios.en0_link_active") > 0;
	int dslot = read_state("kern.hakios.cellular_data_slot") == 2 ? 2 : 1;
	int r1 = read_state("kern.hakios.cellular_radio");
	int r2 = read_state("kern.hakios.cellular_radio2");
	if (r2 == 0 && nasSlot == 2) r2 = r1;

	NSString *a = carrier(1);
	NSString *b = carrier(2);
	NSMutableArray<UILabel *> *labels = [NSMutableArray array];
	collect(bar, labels, 0);
	UILabel *anchorLbl = nil;
	for (UILabel *lbl in labels) {
		if (container && [lbl isDescendantOfView:container]) continue;
		if (!lbl.text.length) continue;
		if ([lbl.text isEqualToString:a] || [lbl.text isEqualToString:b] ||
		    [lbl.text isEqualToString:@"主号"] || [lbl.text isEqualToString:@"副号"] ||
		    [lbl.text isEqualToString:@"Primary"] || [lbl.text isEqualToString:@"Secondary"]) {
			anchorLbl = lbl;
			break;
		}
	}

	CGFloat hostMaxRight = bar.bounds.size.width * 0.62;
	/* Never paint over the whole bar while UIKit is replacing the carrier group. */
	UIView *host = anchorLbl.superview;
	if (!host || host == bar || host.hidden || host.alpha < 0.2 ||
	    [host convertRect:host.bounds toView:bar].size.width > hostMaxRight) return;

	NSMutableArray<UIView *> *toHide = [NSMutableArray array];
	CGFloat minX = CGFLOAT_MAX;
	CGFloat sumMidY = 0;
	int nY = 0;
	for (UIView *sub in host.subviews) {
		if (sub == container || sub.tag == 0x484b4453) continue;
		if (sub.hidden) continue;
		CGRect rBar = [sub convertRect:sub.bounds toView:bar];
		if (rBar.size.width < 1 || rBar.size.height < 1) continue;
		if (CGRectGetMaxX(rBar) > hostMaxRight) continue;
		[toHide addObject:sub];
		if (sub.frame.origin.x >= 0 && sub.frame.origin.x < minX) minX = sub.frame.origin.x;
		sumMidY += CGRectGetMidY(sub.frame);
		nY++;
	}
	if (nY == 0 || minX == CGFLOAT_MAX) return;
	CGFloat midY = sumMidY / (CGFloat)nY;
	CGFloat width = MIN(220.0, hostMaxRight - [host convertPoint:CGPointMake(minX, 0) toView:bar].x);
	if (width < 110.0) width = 110.0;

	if (!container) {
		container = [[UIView alloc] initWithFrame:CGRectZero];
		container.tag = 0x484b4453;
		container.userInteractionEnabled = NO;
		objc_setAssociatedObject(bar, &containerKey, container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	if (container.superview != host) {
		[container removeFromSuperview];
		[host addSubview:container];
	}
	for (UIView *old in [container.subviews copy]) [old removeFromSuperview];

	UIColor *tint = anchorLbl ? (anchorLbl.textColor ?: UIColor.whiteColor) : UIColor.whiteColor;
	if (lines == 3) {
		CGFloat yTop = MAX(-4.0, MIN(host.bounds.size.height - 30.0, midY - 17.0));
		container.frame = CGRectMake(minX, yTop, width, 34.0);
		NSString *rat1 = (dataOn && !wifiActive && dslot == 1) ? rat_text(r1) : nil;
		NSString *rat2 = (dataOn && !wifiActive && dslot == 2) ? rat_text(r2) : nil;
		[container addSubview:make_dual_row(0.0, width, b1, zh() ? @"主" : @"P", a, rat1, tint)];
		[container addSubview:make_dual_row(18.0, width, b2, zh() ? @"副" : @"S", b, rat2, tint)];
	} else {
		int slot = (lines == 1) ? 1 : 2;
		int bars = (slot == 1) ? b1 : b2;
		NSString *op = (slot == 1) ? a : b;
		NSString *rat = (dataOn && !wifiActive) ? rat_text((slot == 1) ? r1 : r2) : nil;
		CGFloat yTop = MAX(-2.0, MIN(host.bounds.size.height - 16.0, midY - 9.0));
		container.frame = CGRectMake(minX, yTop, width, 18.0);
		[container addSubview:make_dual_row(1.0, width, bars, nil, op, rat, tint)];
	}

	if (toHide.count > 0) {
		for (UIView *v in toHide) v.hidden = YES;
		objc_setAssociatedObject(container, &hiddenViewsKey, toHide, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	container.hidden = NO;
	[host bringSubviewToFront:container];
}

static BOOL
is_excluded_control(NSString *clsName, NSString *ident, NSString *label)
{
	static NSArray<NSString *> *badTokens;
	if (!badTokens) {
		badTokens = @[
			@"Airplane", @"飞行", @"飛行",
			@"AirDrop", @"隔空",
			@"WiFi", @"Wi-Fi", @"wifi-button", @"无线", @"無線",
			@"Bluetooth", @"bluetooth-button", @"蓝牙", @"藍牙",
			@"Hotspot", @"热点", @"熱點",
			@"Satellite", @"卫星", @"衛星",
			@"VPN", @"vpn-button"
		];
	}
	for (NSString *tok in badTokens) {
		if ((clsName && [clsName rangeOfString:tok options:NSCaseInsensitiveSearch].location != NSNotFound) ||
		    (ident && [ident rangeOfString:tok options:NSCaseInsensitiveSearch].location != NSNotFound) ||
		    (label && [label rangeOfString:tok options:NSCaseInsensitiveSearch].location != NSNotFound)) {
			return YES;
		}
	}
	return NO;
}

static void
toggle_cellular_mode_data(void)
{
	int mode = read_state("kern.hakios.cellular_mode");
	if (mode < 0) return;
	int next = mode ^ MODE_DATA_OFF;
	if (sysctlbyname("kern.hakios.cellular_mode", NULL, NULL, &next, sizeof(next)) == 0) {
		notify_post("com.hakios.cellular.prefs.changed");
		line_log("cellular-button toggled -> data_on=%d (mode %d -> %d)",
		    (next & MODE_DATA_OFF) ? 0 : 1, mode, next);
	} else {
		line_log("cellular-button toggle FAILED errno=%d", errno);
	}
	refresh();
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC),
	    dispatch_get_main_queue(), ^{ refresh(); });
}

static NSString *
owning_vc_name(UIView *v)
{
	for (UIResponder *r = v.nextResponder; r; r = r.nextResponder) {
		if ([r isKindOfClass:UIViewController.class]) {
			return NSStringFromClass(r.class) ?: @"?";
		}
	}
	return @"(none)";
}

static void
style_cellular_button(UIControl *control, int lines, int mode, BOOL on)
{
	if ([control isKindOfClass:UISwitch.class]) return;
	BOOL avail = (lines != 0) && !(mode & MODE_AIRPLANE);
	if (control.enabled != avail) control.enabled = avail;
	if (control.selected != (on && avail)) control.selected = (on && avail);
	if ([control respondsToSelector:sel_registerName("setHighlightColor:")]) {
		((void (*)(id, SEL, id))objc_msgSend)(control, sel_registerName("setHighlightColor:"), UIColor.systemGreenColor);
	}
	id prior = objc_getAssociatedObject(control, &colorKey);
	CGFloat w = control.bounds.size.width, h = control.bounds.size.height;
	if (on && avail && w >= 18 && h >= 18 && w <= 96 && h <= 96) {
		if (!prior) {
			objc_setAssociatedObject(control, &colorKey,
			    control.backgroundColor ?: NSNull.null,
			    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		}
		control.backgroundColor = UIColor.systemGreenColor;
		control.layer.cornerRadius = MIN(w, h) * 0.5;
		control.clipsToBounds = YES;
	} else if (prior) {
		control.backgroundColor = prior == NSNull.null ? nil : prior;
		objc_setAssociatedObject(control, &colorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	UIView *p = control.superview;
	for (int i = 0; i < 2 && p; i++, p = p.superview) {
		if ([NSStringFromClass(p.class) containsString:@"CCUILabeledRoundButton"] ||
		    [p isKindOfClass:UIControl.class]) {
			if ([p respondsToSelector:sel_registerName("setEnabled:")]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(p, sel_registerName("setEnabled:"), avail);
			}
			if ([p respondsToSelector:sel_registerName("setSelected:")]) {
				((void (*)(id, SEL, BOOL))objc_msgSend)(p, sel_registerName("setSelected:"), on && avail);
			}
		}
	}
	if (!objc_getAssociatedObject(control, &tapKey)) {
		objc_setAssociatedObject(control, &tapKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[control addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
			toggle_cellular_mode_data();
		}] forControlEvents:UIControlEventTouchUpInside];
		line_log("wired cellular-button cls=%s super=%s vc=%s en=%d sel=%d",
		    NSStringFromClass(control.class).UTF8String ?: "?",
		    control.superview ? NSStringFromClass(control.superview.class).UTF8String : "(nil)",
		    owning_vc_name(control).UTF8String,
		    control.enabled ? 1 : 0, control.selected ? 1 : 0);
	}
}

static void
inspect(UIView *v, int lines, int mode, BOOL on, int depth, int *budget)
{
	if (depth > 32 || *budget <= 0 || v.hidden || v.alpha < 0.01) return;
	--*budget;
	if (isSettings && ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionViewCell.class])) {
		settingsRow(v, lines, on);
		return;
	}
	if (!isSettings && [v isKindOfClass:NSClassFromString(@"STUIStatusBar")]) {
		controlCenterLines(v, lines);
		return;
	}
	if (!isSettings && [v isKindOfClass:UIControl.class]) {
		NSString *clsName = NSStringFromClass(v.class) ?: @"";
		NSString *key = v.accessibilityIdentifier ?: @"";
		NSString *label = v.accessibilityLabel ?: @"";
		if (!is_excluded_control(clsName, key, label)) {
			BOOL matchCell =
			    [key isEqualToString:@"cellular-button"] ||
			    [key isEqualToString:@"com.apple.control-center.CellularData"] ||
			    [key isEqualToString:@"com.apple.ControlCenter.CellularData"] ||
			    [clsName containsString:@"CellularData"] ||
			    [@[@"Cellular Data", @"Mobile Data", @"蜂窝数据", @"行動數據"] containsObject:label];
			if (matchCell) {
				style_cellular_button((UIControl *)v, lines, mode, on);
			}
		}
	}
	for (UIView *child in v.subviews) inspect(child, lines, mode, on, depth + 1, budget);
}

static void
refresh(void)
{
	int lines = live_lines(), mode = read_state("kern.hakios.cellular_mode");
	if (mode < 0) return;
	BOOL on = lines && !(mode & (MODE_DATA_OFF | MODE_AIRPLANE));
	if (isSettings) {
		g_pref_cells_seen = 0;
		g_pref_cells_matched = 0;
		g_pref_dump = pref_dumped ? nil : [NSMutableArray array];
	}
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
		if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
		for (UIWindow *window in ((UIWindowScene *)scene).windows) {
			if (window.hidden) continue;
			if (isPhone || isMessages) {
				picker(window, lines);
			} else if (isSettings) {
				int budget = 8000;
				inspect(window, lines, mode, on, 0, &budget);
			} else {
				if (![NSStringFromClass(window.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) hasPrefix:@"CCUI"] &&
				    ![NSProcessInfo.processInfo.processName containsString:@"Extension"]) continue;
				int budget = 1000;
				inspect(window, lines, mode, on, 0, &budget);
			}
		}
	}
	if (isSettings && g_pref_dump) {
		if (g_pref_cells_seen > 5 && g_pref_cells_matched == 0 && !pref_dumped) {
			pref_dumped = YES;
			line_log("PrefDump seen=%d matched=0:", g_pref_cells_seen);
			for (NSString *entry in g_pref_dump) {
				line_log("  %s", entry.UTF8String ?: "?");
			}
		}
		g_pref_dump = nil;
	}
}

static void
scheduleRefresh(void)
{
	static BOOL queued;
	if (queued) return;
	queued = YES;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 160 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		queued = NO;
		refresh();
	});
}

static void
install_ui_swizzles(void)
{
	if (isSettings) {
		Method m = class_getInstanceMethod(UILabel.class, @selector(setText:));
		if (m && !orig_label_set_text) {
			orig_label_set_text = (void (*)(id, SEL, id))method_getImplementation(m);
			method_setImplementation(m, (IMP)my_label_set_text);
		}
	}
	if (isSpringBoard) {
		Class sb = NSClassFromString(@"STUIStatusBar");
		if (sb) {
			Method m = class_getInstanceMethod(sb, @selector(layoutSubviews));
			if (m && !orig_stbar_layout) {
				orig_stbar_layout = (void (*)(id, SEL))method_getImplementation(m);
				method_setImplementation(m, (IMP)my_stbar_layout);
			}
		}
	}
}

__attribute__((constructor))
static void
lineUI(void)
{
	/* Open /dev/console synchronously before sandbox_init() closes it. */
	if (g_line_fd < 0) {
		g_line_fd = open("/dev/console", O_WRONLY | O_NOCTTY);
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		NSString *name = NSProcessInfo.processInfo.processName;
		isPhone = [name isEqualToString:@"MobilePhone"];
		isMessages = [name isEqualToString:@"MobileSMS"];
		isSettings = [name isEqualToString:@"Preferences"];
		isSpringBoard = [name isEqualToString:@"SpringBoard"];
		line_log("loaded isSettings=%d isSB=%d isPhone=%d isMsg=%d",
		    isSettings ? 1 : 0, isSpringBoard ? 1 : 0, isPhone ? 1 : 0, isMessages ? 1 : 0);
		install_ui_swizzles();
		for (NSString *event in @[UIApplicationDidBecomeActiveNotification, UIWindowDidBecomeKeyNotification,
		    UISceneDidActivateNotification, UIWindowDidBecomeVisibleNotification, @"HKStatusBarUpdated",
		    @"CTCellularPlanInfoDidChangeNotification", @"PSUICellularDataOptionsChangedNotification",
		    @"UIWindowSceneDidUpdateCoordinateSpaceNotification",
		    @"UINavigationControllerDidShowViewControllerNotification"]) {
			[NSNotificationCenter.defaultCenter addObserverForName:event object:nil queue:NSOperationQueue.mainQueue
			    usingBlock:^(__unused NSNotification *n) { scheduleRefresh(); }];
		}
		int token;
		notify_register_dispatch("com.hakios.cellular.prefs.changed", &token, dispatch_get_main_queue(),
		    ^(__unused int t) {
			refresh();
			scheduleRefresh();
		});
		if (isSettings) {
			static dispatch_source_t pref_timer;
			pref_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
			if (pref_timer) {
				dispatch_source_set_timer(pref_timer, dispatch_time(DISPATCH_TIME_NOW, 1000ull * NSEC_PER_MSEC),
				    1000ull * NSEC_PER_MSEC, 200ull * NSEC_PER_MSEC);
				dispatch_source_set_event_handler(pref_timer, ^{
					if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
						scheduleRefresh();
					}
				});
				dispatch_resume(pref_timer);
			}
		}
		scheduleRefresh();
	});
}
