/* UIKit is loaded only in the UI hosts listed in inject.conf, never in imagent. */
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <notify.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

static int g_line_fd = -1;

static void
line_log(const char *fmt, ...)
{
	if (g_line_fd < 0) {
		g_line_fd = open("/dev/console", O_WRONLY | O_NOCTTY);
		if (g_line_fd < 0) return;
	}
	char buf[384];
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

static BOOL isPhone, isMessages, isSettings;
static char pickerKey, detailKey;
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
	if (!view || view.hidden || depth > 16) return;
	if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
	for (UIView *child in view.subviews) collect(child, labels, depth + 1);
}

/* Match a single visible Settings cell by its title, never an arbitrary "Off". */
static void
settingsRow(UIView *cell, int lines, BOOL on)
{
	NSMutableArray<UILabel *> *labels = [NSMutableArray array];
	collect(cell, labels, 0);
	BOOL cellular = NO;
	for (UILabel *label in labels) {
		if ([@[@"蜂窝网络", @"蜂窩網路", @"Cellular", @"Mobile Service", @"Mobile Data"] containsObject:label.text ?: @""])
			cellular = YES;
	}
	if (!cellular) return;
	int slot = read_state("kern.hakios.cellular_data_slot");
	if (slot != 1 && slot != 2) slot = 1;
	if (!(lines & (1 << (slot - 1)))) slot = (lines & 1) ? 1 : 2;
	NSString *value;
	if (!on) {
		value = zh() ? @"关闭" : @"Off";
	} else if (lines == 3) {
		value = slot == 2 ? (zh() ? @"副号" : @"Secondary") : (zh() ? @"主号" : @"Primary");
	} else {
		value = zh() ? @"打开" : @"On";
	}
	BOOL updated = NO;
	for (UILabel *label in labels) {
		NSString *text = label.text ?: @"";
		if ([@[@"Off", @"关闭", @"關閉", @"On", @"打开", @"打開", @"Primary", @"Secondary", @"主号", @"副号"] containsObject:text] ||
		    [text isEqual:objc_getAssociatedObject(label, &detailKey)]) {
			if (![text isEqual:value]) {
				label.text = value;
				updated = YES;
			}
			objc_setAssociatedObject(label, &detailKey, value, OBJC_ASSOCIATION_COPY_NONATOMIC);
		}
	}
	static BOOL logged_update, logged_unmatched;
	if (updated && !logged_update) {
		logged_update = YES;
		line_log("Settings cellular row -> %s (lines=%d on=%d slot=%d)", value.UTF8String, lines, on ? 1 : 0, slot);
	} else if (!updated && !logged_unmatched && on) {
		NSMutableArray<NSString *> *txts = [NSMutableArray array];
		for (UILabel *l in labels) {
			if (l.text.length) [txts addObject:l.text];
		}
		BOOL already = NO;
		for (NSString *t in txts) {
			if ([t isEqualToString:value]) already = YES;
		}
		if (!already) {
			logged_unmatched = YES;
			line_log("Settings cellular row unmatched labels=[%s]",
			    [[txts componentsJoinedByString:@"|"] UTF8String] ?: "");
		}
	}
}

static NSString *
carrier(int slot)
{
	char text[64] = {0};
	size_t size = sizeof(text) - 1;
	const char *key = slot == 1 ? "kern.hakios.cellular_operator" : "kern.hakios.cellular_operator2";
	if (sysctlbyname(key, text, &size, NULL, 0)) return nil;
	return [NSString stringWithUTF8String:text];
}

static NSString *
rat_text(int radio)
{
	if (radio == 12) return @"5G";
	if (radio == 8) return @"LTE";
	if (radio == 5) return @"3G";
	return nil;
}

/* Collect leaf/cluster leading views in Control Center's STUIStatusBar without
 * hiding full-width container views (which would also hide battery/right cluster). */
static void
collect_leading_views(UIView *parent, UIView *bar, UIView *skip, CGFloat maxRight,
    NSMutableArray<UIView *> *out, int depth)
{
	if (!parent || depth > 8) return;
	for (UIView *sub in parent.subviews) {
		if (sub == skip || sub.hidden || sub.alpha < 0.01) continue;
		CGRect r = [sub convertRect:sub.bounds toView:bar];
		if (r.size.width < 1 || r.size.height < 1) continue;
		if (CGRectGetMaxX(r) <= maxRight) {
			[out addObject:sub];
		} else if (CGRectGetMinX(r) < maxRight) {
			collect_leading_views(sub, bar, skip, maxRight, out, depth + 1);
		}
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

static char containerKey, hiddenViewsKey, colorKey;

static void
restore_hidden_views(UIView *container)
{
	NSArray<UIView *> *saved = objc_getAssociatedObject(container, &hiddenViewsKey);
	for (UIView *v in saved) v.alpha = 1.0;
	if (container) objc_setAssociatedObject(container, &hiddenViewsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void
controlCenterLines(UIView *bar, int lines)
{
	UIView *container = objc_getAssociatedObject(bar, &containerKey);
	if (container) {
		container.hidden = YES;
		restore_hidden_views(container);
	}
	int mode = read_state("kern.hakios.cellular_mode");
	if (lines != 3 || mode < 0 || (mode & 2)) return;
	NSString *a = carrier(1), *b = carrier(2);
	if (!a.length || !b.length ||
	    read_state("kern.hakios.cellular_nas_slot") != 1 ||
	    read_state("kern.hakios.cellular_registered") != 1 ||
	    read_state("kern.hakios.cellular_registered2") != 1) return;
	int b1 = read_state("kern.hakios.cellular_bars1");
	int b2 = read_state("kern.hakios.cellular_bars2");
	if (b1 < 0 || b1 > 4 || b2 < 0 || b2 > 4) return;
	if (bar.bounds.size.height < 30.0 || bar.bounds.size.width < 200.0) return;

	CGFloat maxRight = bar.bounds.size.width * 0.62;
	NSMutableArray<UIView *> *leading = [NSMutableArray array];
	collect_leading_views(bar, bar, container, maxRight, leading, 0);

	NSMutableArray<UILabel *> *labels = [NSMutableArray array];
	collect(bar, labels, 0);
	UILabel *anchorLbl = nil;
	for (UILabel *lbl in labels) {
		if (container && [lbl isDescendantOfView:container]) continue;
		if (lbl.text.length && ([lbl.text isEqualToString:a] || [lbl.text isEqualToString:b])) {
			anchorLbl = lbl;
			break;
		}
	}
	if (!anchorLbl || leading.count == 0) return;

	CGFloat minX = bar.bounds.size.width;
	CGFloat sumMidY = 0;
	int nY = 0;
	for (UIView *v in leading) {
		CGRect r = [v convertRect:v.bounds toView:bar];
		if (r.origin.x >= 0 && r.origin.x < minX) minX = r.origin.x;
		sumMidY += CGRectGetMidY(r);
		nY++;
	}
	if (minX >= maxRight - 80.0 || nY == 0) return;
	CGFloat midY = sumMidY / (CGFloat)nY;
	CGFloat width = MIN(220.0, maxRight - minX);
	CGFloat yTop = MAX(0.0, MIN(bar.bounds.size.height - 34.0, midY - 17.0));

	if (!container) {
		container = [[UIView alloc] initWithFrame:CGRectZero];
		container.tag = 0x484b4453;
		container.userInteractionEnabled = NO;
		[bar addSubview:container];
		objc_setAssociatedObject(bar, &containerKey, container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	container.frame = CGRectMake(minX, yTop, width, 34.0);
	for (UIView *old in [container.subviews copy]) [old removeFromSuperview];

	UIColor *tint = anchorLbl.textColor ?: UIColor.whiteColor;
	BOOL dataOn = !(mode & 3) && read_state("kern.hakios.cellular_data") > 0;
	BOOL wifiActive = read_state("kern.hakios.en0_link_active") > 0;
	int dslot = read_state("kern.hakios.cellular_data_slot");
	if (dslot != 2) dslot = 1;
	int r1 = read_state("kern.hakios.cellular_radio");
	int r2 = read_state("kern.hakios.cellular_radio2");
	NSString *rat1 = (dataOn && !wifiActive && dslot == 1) ? rat_text(r1) : nil;
	NSString *rat2 = (dataOn && !wifiActive && dslot == 2) ? rat_text(r2) : nil;

	[container addSubview:make_dual_row(0.0, width, b1, zh() ? @"主" : @"P", a, rat1, tint)];
	[container addSubview:make_dual_row(18.0, width, b2, zh() ? @"副" : @"S", b, rat2, tint)];

	for (UIView *v in leading) v.alpha = 0.0;
	objc_setAssociatedObject(container, &hiddenViewsKey, leading, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	container.hidden = NO;
	[bar bringSubviewToFront:container];
}

static BOOL
is_excluded_control(NSString *clsName, NSString *ident, NSString *label)
{
	static NSArray<NSString *> *badTokens;
	if (!badTokens) {
		badTokens = @[
			@"Airplane", @"飞行", @"飛行",
			@"AirDrop", @"隔空",
			@"WiFi", @"Wi-Fi", @"无线", @"無線",
			@"Bluetooth", @"蓝牙", @"藍牙",
			@"Hotspot", @"热点", @"熱點",
			@"Satellite", @"卫星", @"衛星",
			@"VPN"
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

static BOOL g_cc_dumped;
static int g_cc_dump_count;

static void
inspect(UIView *v, int lines, BOOL on, int depth, int *budget)
{
	if (depth > 20 || *budget <= 0 || v.hidden || v.alpha < 0.01) return;
	--*budget;
	if (isSettings && ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionViewCell.class])) {
		settingsRow(v, lines, on);
		return;
	}
	if (!isSettings && [v isKindOfClass:NSClassFromString(@"STUIStatusBar")]) {
		controlCenterLines(v, lines);
		return;
	}
	if (!isSettings) {
		NSString *clsName = NSStringFromClass(v.class) ?: @"";
		BOOL isRound = [clsName containsString:@"CCUIRoundButton"] || [clsName containsString:@"CCUILabeledRoundButton"];
		if ([v isKindOfClass:UIControl.class] || isRound) {
			NSString *key = v.accessibilityIdentifier ?: @"";
			NSString *label = v.accessibilityLabel ?: @"";
			if (!g_cc_dumped && g_cc_dump_count < 25) {
				CGRect f = v.frame;
				BOOL sel = [v isKindOfClass:UIControl.class] ? ((UIControl *)v).selected : NO;
				BOOL en = [v isKindOfClass:UIControl.class] ? ((UIControl *)v).enabled : NO;
				line_log("CC[%d] cls=%s f=(%.0f,%.0f,%.0f,%.0f) id=\"%s\" lbl=\"%s\" en=%d sel=%d",
				    g_cc_dump_count, clsName.UTF8String, f.origin.x, f.origin.y, f.size.width, f.size.height,
				    key.UTF8String, label.UTF8String, en ? 1 : 0, sel ? 1 : 0);
				g_cc_dump_count++;
			}
			if ([v isKindOfClass:UIControl.class] && !is_excluded_control(clsName, key, label)) {
				BOOL matchCell =
				    [key isEqualToString:@"com.apple.control-center.CellularData"] ||
				    [key isEqualToString:@"com.apple.ControlCenter.CellularData"] ||
				    [clsName containsString:@"CellularData"] ||
				    [@[@"Cellular Data", @"Mobile Data", @"蜂窝数据", @"行動數據"] containsObject:label];
				if (matchCell) {
					UIControl *control = (UIControl *)v;
					if (![control isKindOfClass:UISwitch.class]) {
						if (control.selected != on) control.selected = on;
						id prior = objc_getAssociatedObject(control, &colorKey);
						CGFloat w = control.bounds.size.width, h = control.bounds.size.height;
						if (on && control.enabled && w >= 20 && h >= 20 && w <= 96 && h <= 96) {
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
					}
				}
			}
		}
	}
	for (UIView *child in v.subviews) inspect(child, lines, on, depth + 1, budget);
}

static void
refresh(void)
{
	int lines = live_lines(), mode = read_state("kern.hakios.cellular_mode");
	if (mode < 0) return;
	BOOL on = lines && !(mode & 3);
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
		if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
		for (UIWindow *window in ((UIWindowScene *)scene).windows) {
			if (window.hidden) continue;
			if (isPhone || isMessages) {
				picker(window, lines);
			} else {
				if (isSettings && !window.isKeyWindow) continue;
				if (!isSettings && ![NSStringFromClass(window.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) hasPrefix:@"CCUI"] &&
				    ![NSProcessInfo.processInfo.processName containsString:@"Extension"]) continue;
				int budget = isSettings ? 4000 : 800;
				inspect(window, lines, on, 0, &budget);
				if (!isSettings && g_cc_dump_count > 0) g_cc_dumped = YES;
			}
		}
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

__attribute__((constructor))
static void
lineUI(void)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		NSString *name = NSProcessInfo.processInfo.processName;
		isPhone = [name isEqualToString:@"MobilePhone"];
		isMessages = [name isEqualToString:@"MobileSMS"];
		isSettings = [name isEqualToString:@"Preferences"];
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
		    ^(__unused int t) { scheduleRefresh(); });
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
