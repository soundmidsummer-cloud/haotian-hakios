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
	UIButton *button = objc_getAssociatedObject(window, &pickerKey);
	if (lines != 3 || !window.isKeyWindow || window.windowLevel != UIWindowLevelNormal ||
	    !window.rootViewController || window.rootViewController.presentedViewController) {
		button.hidden = YES;
		return;
	}
	if (!button) {
		button = [UIButton buttonWithType:UIButtonTypeSystem];
		button.showsMenuAsPrimaryAction = YES;
		button.backgroundColor = UIColor.secondarySystemBackgroundColor;
		button.layer.cornerRadius = 16;
		button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
		button.accessibilityIdentifier = @"hakios.linePicker";
		button.translatesAutoresizingMaskIntoConstraints = NO;
		[window addSubview:button];
		[NSLayoutConstraint activateConstraints:@[
			[button.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-6],
			[button.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:52],
			[button.widthAnchor constraintEqualToConstant:68],
			[button.heightAnchor constraintEqualToConstant:34]]];
		objc_setAssociatedObject(window, &pickerKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
	button.hidden = NO;
	int selected = read_state("kern.hakios.cellular_voice_slot");
	BOOL pending = isMessages && read_state("kern.hakios.cellular_sms_slot_applied") != selected;
	NSString *title = zh() ? @"电话与短信默认号码" : @"Default for calls and SMS";
	NSMutableArray *items = [NSMutableArray array];
	for (int line = 1; line <= 2; ++line) {
		UIAction *action = [UIAction actionWithTitle:[NSString stringWithFormat:@"SIM %d", line]
		    image:nil identifier:nil handler:^(__unused UIAction *sender) {
			if (live_lines() != 3) return;
			[NSNotificationCenter.defaultCenter postNotificationName:@"HKSelectVoiceLine" object:@(line)];
			refresh();
			for (int i = 1; i <= 3; ++i)
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 2LL * NSEC_PER_SEC),
				    dispatch_get_main_queue(), ^{ refresh(); });
		}];
		action.state = selected == line ? UIMenuElementStateOn : UIMenuElementStateOff;
		[items addObject:action];
	}
	button.menu = [UIMenu menuWithTitle:title children:items];
	button.accessibilityLabel = title;
	NSString *text = [NSString stringWithFormat:@"SIM %d%@", selected, pending ? @"…" : @""];
	[button setTitle:text forState:UIControlStateNormal];
	button.accessibilityValue = text;
	[window bringSubviewToFront:button];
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

static void inspect(UIView *v, int lines, BOOL on, int depth, int *budget)
{
	if (depth > 20 || *budget <= 0 || v.hidden || v.alpha < .01) return;
	--*budget;
	if (isSettings && ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionViewCell.class])) {
		settingsRow(v, lines, on);
		return;
	}
	if (!isSettings && [v isKindOfClass:UIControl.class]) {
		NSString *key = v.accessibilityIdentifier ?: @"";
		NSString *label = v.accessibilityLabel ?: @"";
		if ([key isEqual:@"com.apple.control-center.CellularData"] ||
		    [@[@"Cellular Data", @"Mobile Data", @"蜂窝数据", @"行動數據"] containsObject:label]) {
			UIControl *control = (UIControl *)v;
			if (![control isKindOfClass:UISwitch.class] && control.selected != on)
				control.selected = on;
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
		    UIWindowDidBecomeVisibleNotification, @"CTCellularPlanInfoDidChangeNotification",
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
