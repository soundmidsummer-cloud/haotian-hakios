/* UIKit is loaded only in the UI hosts listed in inject.conf, never in imagent. */
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <sys/sysctl.h>
#include <notify.h>

static int read_state(const char *name)
{
	int value = -1;
	size_t n = sizeof(value);
	return sysctlbyname(name, &value, &n, NULL, 0) == 0 ? value : -1;
}

static int live_lines(void)
{
	int mask = read_state("kern.hakios.cellular_sim_mask");
	if (mask < 0) return 0;
	return mask & ((read_state("kern.hakios.cellular_sim1") > 0 ? 1 : 0) |
	               (read_state("kern.hakios.cellular_sim2") > 0 ? 2 : 0));
}

static BOOL zh(void)
{
	return [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"];
}

static BOOL isPhone, isMessages, isSettings;
static char pickerKey, detailKey;
static void refresh(void);

/* Keep the selection explicit. The modem uses a shared calls/SMS preference. */
static void picker(UIWindow *window, int lines)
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

static void collect(UIView *view, NSMutableArray<UILabel *> *labels, int depth)
{
	if (!view || view.hidden || depth > 10) return;
	if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
	for (UIView *child in view.subviews) collect(child, labels, depth + 1);
}

/* Match a single visible Settings cell by its title, never an arbitrary "Off". */
static void settingsRow(UIView *cell, int lines, BOOL on)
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
	if (slot != 1 && slot != 2) return;
	if (!(lines & (1 << (slot - 1)))) slot = (lines & 1) ? 1 : 2;
	NSString *value = !on ? (zh() ? @"关闭" : @"Off") :
	    slot == 2 ? (zh() ? @"副号" : @"Secondary") : (zh() ? @"主号" : @"Primary");
	for (UILabel *label in labels) {
		NSString *text = label.text ?: @"";
		if ([@[@"Off", @"关闭", @"關閉", @"Primary", @"Secondary", @"主号", @"副号"] containsObject:text] ||
		    [text isEqual:objc_getAssociatedObject(label, &detailKey)]) {
			if (![text isEqual:value]) label.text = value;
			objc_setAssociatedObject(label, &detailKey, value, OBJC_ASSOCIATION_COPY_NONATOMIC);
		}
	}
}

static NSString *carrier(int slot)
{
	char text[64] = {0};
	size_t size = sizeof(text) - 1;
	const char *key = slot == 1 ? "kern.hakios.cellular_operator" : "kern.hakios.cellular_operator2";
	if (sysctlbyname(key, text, &size, NULL, 0)) return nil;
	return [NSString stringWithUTF8String:text];
}

/* Some compact status layouts expose only one carrier label even with both
 * entries present. Use the existing text area only inside Control Center. */
static char carrierKey, colorKey;
static void controlCenterLines(UIView *bar, int lines)
{
	UILabel *extra = objc_getAssociatedObject(bar, &carrierKey);
	extra.hidden = YES;
	NSArray *saved = objc_getAssociatedObject(extra, &carrierKey);
	for (UILabel *original in saved) original.alpha = 1;
	if (extra) objc_setAssociatedObject(extra, &carrierKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	if (lines != 3 || read_state("kern.hakios.cellular_mode") & 2) return;
	NSString *a = carrier(1), *b = carrier(2);
	if (!a.length || !b.length || read_state("kern.hakios.cellular_nas_slot") != 1 ||
	    read_state("kern.hakios.cellular_registered") != 1 ||
	    read_state("kern.hakios.cellular_registered2") != 1) return;
	NSMutableArray *labels = [NSMutableArray array];
	collect(bar, labels, 0);
	UILabel *found = nil;
	for (UILabel *label in labels) {
		if (label == extra || label.alpha != 1 ||
		    (![label.text isEqual:a] && ![label.text isEqual:b])) continue;
		if (found) return;
		found = label;
	}
	if (!found || bar.bounds.size.height < 30) return;
	CGRect box = [found convertRect:found.bounds toView:bar];
	CGFloat width = MIN(188, bar.bounds.size.width * .6 - CGRectGetMinX(box));
	if (width < 80 || CGRectGetMinX(box) < 0) return;
	if (!extra) {
		extra = [UILabel new];
		extra.numberOfLines = 2;
		extra.userInteractionEnabled = NO;
		[bar addSubview:extra];
		objc_setAssociatedObject(bar, &carrierKey, extra, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	extra.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
	extra.textColor = found.textColor;
	extra.frame = CGRectMake(CGRectGetMinX(box), MAX(0, MIN(bar.bounds.size.height-30, CGRectGetMidY(box)-15)), width, 30);
	int b1 = read_state("kern.hakios.cellular_bars1"), b2 = read_state("kern.hakios.cellular_bars2");
	if (b1 < 0 || b1 > 4 || b2 < 0 || b2 > 4) return;
	extra.text = [NSString stringWithFormat:@"1  %@  %d/4\n2  %@  %d/4", a, b1, b, b2];
	if ([extra sizeThatFits:CGSizeMake(CGFLOAT_MAX, 30)].width > width) return;
	objc_setAssociatedObject(extra, &carrierKey, @[found], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	found.alpha = 0;
	extra.hidden = NO;
}

static void inspect(UIView *v, int lines, BOOL on, int depth, int *budget)
{
	if (depth > 20 || *budget <= 0 || v.hidden || v.alpha < .01) return;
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
		NSString *key = v.accessibilityIdentifier ?: @"";
		NSString *label = v.accessibilityLabel ?: @"";
		if ([key isEqual:@"com.apple.control-center.CellularData"] ||
		    [key isEqual:@"com.apple.ControlCenter.CellularData"] ||
		    [NSStringFromClass(v.class) containsString:@"CellularDataButton"] ||
		    [@[@"Cellular Data", @"Mobile Data", @"蜂窝数据", @"行動數據"] containsObject:label]) {
			UIControl *control = (UIControl *)v;
			if (![control isKindOfClass:UISwitch.class]) {
				if (control.selected != on) control.selected = on;
				id prior = objc_getAssociatedObject(control, &colorKey);
				if (on && control.enabled && control.bounds.size.width <= 96 && control.bounds.size.height <= 96) {
					if (!prior) objc_setAssociatedObject(control, &colorKey, control.backgroundColor ?: NSNull.null,
					    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
					control.backgroundColor = UIColor.systemGreenColor;
				} else if (prior) {
					control.backgroundColor = prior == NSNull.null ? nil : prior;
					objc_setAssociatedObject(control, &colorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
				}
			}
		}
	}
	for (UIView *child in v.subviews) inspect(child, lines, on, depth + 1, budget);
}

static void refresh(void)
{
	int lines = live_lines(), mode = read_state("kern.hakios.cellular_mode");
	if (mode < 0) return;
	BOOL on = lines && !(mode & 3);
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
		if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
		for (UIWindow *window in ((UIWindowScene *)scene).windows) {
			if (window.hidden) continue;
			if (isPhone || isMessages) picker(window, lines);
			else {
				if (isSettings && !window.isKeyWindow) continue;
				if (!isSettings && ![NSStringFromClass(window.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) containsString:@"ControlCenter"] &&
				    ![NSStringFromClass(window.rootViewController.class) hasPrefix:@"CCUI"] &&
				    ![NSProcessInfo.processInfo.processName containsString:@"Extension"]) continue;
				int budget = 540;
				inspect(window, lines, on, 0, &budget);
			}
		}
	}
}

static void scheduleRefresh(void)
{
	static BOOL queued;
	if (queued) return;
	queued = YES;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 160 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		queued = NO;
		refresh();
	});
}

__attribute__((constructor)) static void lineUI(void)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		NSString *name = NSProcessInfo.processInfo.processName;
		isPhone = [name isEqual:@"MobilePhone"];
		isMessages = [name isEqual:@"MobileSMS"];
		isSettings = [name isEqual:@"Preferences"];
		for (NSString *event in @[UIApplicationDidBecomeActiveNotification, UIWindowDidBecomeKeyNotification,
		    UISceneDidActivateNotification, UIWindowDidBecomeVisibleNotification, @"HKStatusBarUpdated", @"CTCellularPlanInfoDidChangeNotification",
		    @"PSUICellularDataOptionsChangedNotification", @"UIWindowSceneDidUpdateCoordinateSpaceNotification"]) {
			[NSNotificationCenter.defaultCenter addObserverForName:event object:nil queue:NSOperationQueue.mainQueue
			    usingBlock:^(__unused NSNotification *n) { scheduleRefresh(); }];
		}
		int token;
		notify_register_dispatch("com.hakios.cellular.prefs.changed", &token, dispatch_get_main_queue(),
		    ^(__unused int t) { scheduleRefresh(); });
		scheduleRefresh();
	});
}
