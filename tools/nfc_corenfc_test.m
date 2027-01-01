/* SPDX-License-Identifier: MIT */
/*
 * nfc_corenfc_test.m -- End-to-end iOS 26 CoreNFC.framework live reader test
 * for haotian (Xiaomi 15 Pro, SM8750, ST ST21NFC/ST54L @ 0x08).
 *
 * Exercises Apple's unmodified CoreNFC.framework over NSXPCConnection to
 * com.apple.nfcd.service.corenfc (hakios_nfcd):
 *   1. Checks +[NFCNDEFReaderSession readingAvailable] & +[NFCTagReaderSession readingAvailable]
 *   2. Starts an NFCTagReaderSession (ISO14443 | ISO15693 | ISO18092)
 *   3. Logs tagReaderSessionDidBecomeActive: and tagReaderSession:didDetectTags:
 *   4. Cleanly invalidates session so ST54L returns to 0 mW VEN=0 standby.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

@protocol HKCoreNFCTagProxy <NSObject>
- (NSUInteger)type;
- (NSData *)identifier;
- (id<HKCoreNFCTagProxy>)asNFCMiFareTag;
- (id<HKCoreNFCTagProxy>)asNFCISO7816Tag;
- (id<HKCoreNFCTagProxy>)asNFCFeliCaTag;
- (id<HKCoreNFCTagProxy>)asNFCISO15693Tag;
@end

@protocol HKCoreNFCSessionProxy <NSObject>
+ (BOOL)readingAvailable;
- (instancetype)initWithPollingOption:(NSInteger)option delegate:(id)delegate queue:(dispatch_queue_t)queue;
- (void)setAlertMessage:(NSString *)alertMessage;
- (void)beginSession;
- (void)invalidateSession;
@end

@protocol HKNearFieldTagProxy <NSObject>
- (unsigned int)type;
- (unsigned int)technology;
- (NSData *)tagID;
- (NSData *)UID;
@end

@protocol HKNearFieldHWManagerProxy <NSObject>
+ (id)sharedHardwareManager;
- (unsigned int)getHwSupport;
- (id)getRadioEnabledState:(NSInteger *)state;
- (BOOL)areSessionsAllowed;
- (id)controllerInfoWithError:(NSError **)err;
- (NSArray *)secureElementsWithError:(NSError **)err;
- (BOOL)expressModesEnabled;
- (id)startReaderSession:(void (^)(id session, NSError *err))cb;
- (id)startContactlessPaymentSession:(void (^)(id session, NSError *err))cb;
- (id)startHCESession:(void (^)(id session, NSError *err))cb;
@end

@protocol HKNearFieldControllerInfoProxy <NSObject>
- (BOOL)hasAntenna;
- (BOOL)hasReaderModeSupport;
- (BOOL)hasSEPoweredInOFF;
- (BOOL)hasCarKeySupport;
- (BOOL)hasLPEMSupport;
@end

@protocol HKNearFieldReaderSessionProxy <NSObject>
- (void)setDelegate:(id)del;
- (BOOL)startPollingWithError:(NSError **)err;
- (void)endSession;
@end

static void
ctest_log(const char *fmt, ...);

@interface HKNearFieldTestDelegate : NSObject {
	dispatch_semaphore_t _done;
	BOOL _gotTag;
}
@property (nonatomic, readonly) BOOL gotTag;
- (instancetype)initWithSemaphore:(dispatch_semaphore_t)sem;
@end

@implementation HKNearFieldTestDelegate
@synthesize gotTag = _gotTag;

- (instancetype)initWithSemaphore:(dispatch_semaphore_t)sem
{
	self = [super init];
	if (self) {
		_done = sem;
	}
	return self;
}

- (void)readerSession:(id)session didDetectTags:(NSArray *)tags
{
	ctest_log("hwmanager didDetectTags count=%lu", (unsigned long)tags.count);
	for (id rawTag in tags) {
		id<HKNearFieldTagProxy> tag = (id<HKNearFieldTagProxy>)rawTag;
		unsigned int ttype = [tag respondsToSelector:@selector(type)] ? [tag type] : 0;
		unsigned int tech = [tag respondsToSelector:@selector(technology)] ? [tag technology] : 0;
		NSData *uid = [tag respondsToSelector:@selector(tagID)] ? [tag tagID] : nil;
		if (uid == nil && [tag respondsToSelector:@selector(UID)]) {
			uid = [tag UID];
		}
		NSMutableString *hex = [NSMutableString string];
		const uint8_t *b = (const uint8_t *)uid.bytes;
		for (NSUInteger i = 0; i < uid.length; i++) {
			[hex appendFormat:@"%02X", b[i]];
		}
		ctest_log("hwmanager NFTag type=%u tech=%u uid=%s", ttype, tech, hex.UTF8String);
	}
	_gotTag = (tags.count > 0);
	[(id<HKNearFieldReaderSessionProxy>)session endSession];
	dispatch_semaphore_signal(_done);
}

- (void)readerSessionDidEndUnexpectedly:(id)session
{
	(void)session;
	ctest_log("hwmanager readerSessionDidEndUnexpectedly");
	dispatch_semaphore_signal(_done);
}

@end

static int
run_hwmanager_test(unsigned int timeout_sec)
{
	void *nf = dlopen("/System/Library/PrivateFrameworks/NearField.framework/NearField", RTLD_NOW | RTLD_GLOBAL);
	if (nf == NULL) {
		ctest_log("hwmanager dlopen NearField failed: %s", dlerror());
		return 10;
	}
	Protocol *pDel = objc_getProtocol("NFReaderSessionDelegate");
	if (pDel != NULL) {
		(void)class_addProtocol([HKNearFieldTestDelegate class], pDel);
	}
	Class clsHW = NSClassFromString(@"NFHardwareManager");
	if (clsHW == nil) {
		ctest_log("hwmanager NFHardwareManager class missing");
		return 11;
	}
	id<HKNearFieldHWManagerProxy> hw = ((id (*)(id, SEL))objc_msgSend)(clsHW, @selector(sharedHardwareManager));
	unsigned int hwSup = [hw getHwSupport];
	NSInteger radioState = -1;
	(void)[hw getRadioEnabledState:&radioState];
	BOOL sessionsOK = [hw areSessionsAllowed];
	NSError *ciErr = nil;
	id<HKNearFieldControllerInfoProxy> ci = [hw controllerInfoWithError:&ciErr];
	NSError *seErr = nil;
	NSArray *ses = [hw secureElementsWithError:&seErr];
	BOOL express = [hw expressModesEnabled];
	ctest_log("hwmanager status hwSupport=%u radio=%ld allowed=%d antenna=%d rdrMode=%d seOff=%d carKey=%d lpem=%d seCount=%lu expressEnabled=%d",
	    hwSup, (long)radioState, sessionsOK ? 1 : 0,
	    ci ? ([ci hasAntenna] ? 1 : 0) : 0,
	    ci ? ([ci hasReaderModeSupport] ? 1 : 0) : 0,
	    ci ? ([ci hasSEPoweredInOFF] ? 1 : 0) : 1,
	    ci ? ([ci hasCarKeySupport] ? 1 : 0) : 1,
	    ci ? ([ci hasLPEMSupport] ? 1 : 0) : 1,
	    (unsigned long)ses.count, express ? 1 : 0);
	if (hwSup != 2u || radioState != 1 || !sessionsOK || ci == nil ||
	    ![ci hasAntenna] || ![ci hasReaderModeSupport] ||
	    [ci hasSEPoweredInOFF] || [ci hasCarKeySupport] || [ci hasLPEMSupport] ||
	    ses.count != 0 || express) {
		ctest_log("FAIL hwmanager status/security policy mismatch");
		return 12;
	}

	/* Negative security check: payment & HCE sessions MUST be blocked */
	dispatch_semaphore_t paySem = dispatch_semaphore_create(0);
	__block BOOL payBlocked = NO;
	(void)[hw startContactlessPaymentSession:^(id s, NSError *err) {
		payBlocked = (s == nil || err != nil);
		dispatch_semaphore_signal(paySem);
	}];
	(void)dispatch_semaphore_wait(paySem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));

	dispatch_semaphore_t hceSem = dispatch_semaphore_create(0);
	__block BOOL hceBlocked = NO;
	(void)[hw startHCESession:^(id s, NSError *err) {
		hceBlocked = (s == nil || err != nil);
		dispatch_semaphore_signal(hceSem);
	}];
	(void)dispatch_semaphore_wait(hceSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
	ctest_log("hwmanager security payBlocked=%d hceBlocked=%d", payBlocked ? 1 : 0, hceBlocked ? 1 : 0);
	if (!payBlocked || !hceBlocked) {
		ctest_log("FAIL hwmanager security guard failed");
		return 13;
	}

	/* Live NearField reader session (same path used by Control Center NFC Tag Reader & Shortcuts) */
	dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
	dispatch_semaphore_t tagSem = dispatch_semaphore_create(0);
	HKNearFieldTestDelegate *del = [[HKNearFieldTestDelegate alloc] initWithSemaphore:tagSem];
	__block id<HKNearFieldReaderSessionProxy> rdr = nil;
	__block NSError *startErr = nil;
	(void)[hw startReaderSession:^(id session, NSError *err) {
		rdr = (id<HKNearFieldReaderSessionProxy>)session;
		startErr = err;
		dispatch_semaphore_signal(startSem);
	}];
	if (dispatch_semaphore_wait(startSem, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0 ||
	    rdr == nil || startErr != nil) {
		ctest_log("hwmanager startReaderSession failed err=%s",
		    startErr ? startErr.localizedDescription.UTF8String : "timeout");
		return 14;
	}
	[rdr setDelegate:del];
	NSError *pollErr = nil;
	BOOL pollOK = [rdr startPollingWithError:&pollErr];
	ctest_log("hwmanager startPolling ok=%d (timeout=%us)", pollOK ? 1 : 0, timeout_sec);
	if (!pollOK) {
		ctest_log("hwmanager startPolling failed err=%s",
		    pollErr ? pollErr.localizedDescription.UTF8String : "nil");
		[rdr endSession];
		return 15;
	}
	long timedOut = dispatch_semaphore_wait(tagSem,
	    dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_sec * NSEC_PER_SEC));
	if (timedOut != 0) {
		ctest_log("hwmanager timeout after %us without tag", timeout_sec);
		[rdr endSession];
		return 16;
	}
	ctest_log("hwmanager PASS gotTag=%d", del.gotTag ? 1 : 0);
	return del.gotTag ? 0 : 17;
}

static void
ctest_log(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	printf("corenfc-test: %s\n", buf);
	fflush(stdout);
}

@interface HKCoreNFCTestDelegate : NSObject {
	dispatch_semaphore_t _done;
	BOOL _gotTag;
}
@property (nonatomic, readonly) BOOL gotTag;
- (instancetype)initWithSemaphore:(dispatch_semaphore_t)sem;
@end

@implementation HKCoreNFCTestDelegate
@synthesize gotTag = _gotTag;

- (instancetype)initWithSemaphore:(dispatch_semaphore_t)sem
{
	self = [super init];
	if (self) {
		_done = sem;
	}
	return self;
}

- (void)tagReaderSessionDidBecomeActive:(id)session
{
	(void)session;
	ctest_log("sessionDidBecomeActive (CoreNFC XPC -> hakios_nfcd -> ST54L RF active)");
}

- (void)tagReaderSession:(id)session didDetectTags:(NSArray *)tags
{
	ctest_log("didDetectTags count=%lu", (unsigned long)tags.count);
	for (id rawTag in tags) {
		id<HKCoreNFCTagProxy> tag = (id<HKCoreNFCTagProxy>)rawTag;
		NSUInteger ttype = [tag respondsToSelector:@selector(type)] ? [tag type] : 0;
		NSData *ident = nil;
		id<HKCoreNFCTagProxy> sub = nil;
		if ([tag respondsToSelector:@selector(asNFCMiFareTag)] && (sub = [tag asNFCMiFareTag]) != nil) {
			ident = [sub respondsToSelector:@selector(identifier)] ? [sub identifier] : nil;
		} else if ([tag respondsToSelector:@selector(asNFCISO7816Tag)] && (sub = [tag asNFCISO7816Tag]) != nil) {
			ident = [sub respondsToSelector:@selector(identifier)] ? [sub identifier] : nil;
		} else if ([tag respondsToSelector:@selector(asNFCISO15693Tag)] && (sub = [tag asNFCISO15693Tag]) != nil) {
			ident = [sub respondsToSelector:@selector(identifier)] ? [sub identifier] : nil;
		}
		if (ident == nil && [tag respondsToSelector:@selector(identifier)]) {
			ident = [tag identifier];
		}
		NSMutableString *hex = [NSMutableString string];
		const uint8_t *b = (const uint8_t *)ident.bytes;
		for (NSUInteger i = 0; i < ident.length; i++) {
			[hex appendFormat:@"%02X", b[i]];
		}
		ctest_log("CoreNFC tag type=%lu uid=%s desc=%s",
		    (unsigned long)ttype, hex.UTF8String, [tag description].UTF8String);
	}
	_gotTag = YES;
	[(id<HKCoreNFCSessionProxy>)session invalidateSession];
	dispatch_semaphore_signal(_done);
}

- (void)tagReaderSession:(id)session didInvalidateWithError:(NSError *)error
{
	(void)session;
	ctest_log("didInvalidateWithError code=%ld domain=%s msg=%s",
	    (long)error.code, error.domain.UTF8String, error.localizedDescription.UTF8String);
	dispatch_semaphore_signal(_done);
}

@end

int
main(int argc, char **argv)
{
	unsigned int timeout_sec = 90u;
	unsigned int delay_sec = 10u;
	BOOL test_hwmanager = NO;
	for (int i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
			timeout_sec = (unsigned int)strtoul(argv[++i], NULL, 10);
		} else if (strcmp(argv[i], "--delay") == 0 && i + 1 < argc) {
			delay_sec = (unsigned int)strtoul(argv[++i], NULL, 10);
		} else if (strcmp(argv[i], "--hwmanager") == 0) {
			test_hwmanager = YES;
		}
	}
	if (delay_sec > 0u) {
		sleep(delay_sec);
	}
	@autoreleasepool {
		void *h = dlopen("/System/Library/Frameworks/CoreNFC.framework/CoreNFC", RTLD_NOW | RTLD_GLOBAL);
		if (h == NULL) {
			ctest_log("dlopen CoreNFC failed: %s", dlerror());
			return 1;
		}
		Protocol *pTagDel = objc_getProtocol("NFCTagReaderSessionDelegate");
		if (pTagDel != NULL) {
			(void)class_addProtocol([HKCoreNFCTestDelegate class], pTagDel);
		}
		Class clsBase = NSClassFromString(@"NFCReaderSession");
		Class clsNDEF = NSClassFromString(@"NFCNDEFReaderSession");
		Class cls15693 = NSClassFromString(@"NFCISO15693ReaderSession");
		Class clsTag  = NSClassFromString(@"NFCTagReaderSession");
		Class clsVAS  = NSClassFromString(@"NFCVASReaderSession");
		Class clsPay  = NSClassFromString(@"NFCPaymentTagReaderSession");
		BOOL baseAvail   = clsBase  ? ((BOOL (*)(id, SEL))objc_msgSend)(clsBase,  @selector(readingAvailable)) : NO;
		BOOL ndefAvail   = clsNDEF  ? ((BOOL (*)(id, SEL))objc_msgSend)(clsNDEF,  @selector(readingAvailable)) : NO;
		BOOL i15693Avail = cls15693 ? ((BOOL (*)(id, SEL))objc_msgSend)(cls15693, @selector(readingAvailable)) : NO;
		BOOL tagAvail    = clsTag   ? ((BOOL (*)(id, SEL))objc_msgSend)(clsTag,   @selector(readingAvailable)) : NO;
		BOOL vasAvail    = clsVAS   ? ((BOOL (*)(id, SEL))objc_msgSend)(clsVAS,   @selector(readingAvailable)) : NO;
		BOOL payAvail    = clsPay   ? ((BOOL (*)(id, SEL))objc_msgSend)(clsPay,   @selector(readingAvailable)) : NO;
		ctest_log("readingAvailable base=%d ndef=%d iso15693=%d tag=%d vas=%d payment=%d",
		    baseAvail ? 1 : 0, ndefAvail ? 1 : 0, i15693Avail ? 1 : 0,
		    tagAvail ? 1 : 0, vasAvail ? 1 : 0, payAvail ? 1 : 0);
		if (!tagAvail || clsTag == nil) {
			Class clsHW = NSClassFromString(@"NFCHardwareManager");
			if (clsHW != nil) {
				id mgr = ((id (*)(id, SEL))objc_msgSend)(clsHW, @selector(sharedHardwareManager));
				NSError *err = nil;
				BOOL ok = mgr ? ((BOOL (*)(id, SEL, unsigned long long, NSError **))objc_msgSend)(
				    mgr, @selector(areFeaturesSupported:outError:), 0x10ULL, &err) : NO;
				ctest_log("hwManager diag ok=%d err=%ld:%s:%s",
				    ok ? 1 : 0, (long)err.code,
				    err.domain ? err.domain.UTF8String : "nil",
				    err.localizedDescription ? err.localizedDescription.UTF8String : "nil");
			}
			return 2;
		}
		if (vasAvail || payAvail) {
			ctest_log("FAIL security guard: VAS/Payment unexpectedly available");
			return 6;
		}
		if (test_hwmanager) {
			return run_hwmanager_test(timeout_sec);
		}
		dispatch_semaphore_t sem = dispatch_semaphore_create(0);
		dispatch_queue_t q = dispatch_queue_create("com.hakios.corenfc.test", DISPATCH_QUEUE_SERIAL);
		HKCoreNFCTestDelegate *del = [[HKCoreNFCTestDelegate alloc] initWithSemaphore:sem];
		/* NFCPollingISO14443 (1) | NFCPollingISO15693 (2) | NFCPollingISO18092 (4) = 7 */
		id<HKCoreNFCSessionProxy> session = [((id<HKCoreNFCSessionProxy>)[clsTag alloc])
		    initWithPollingOption:7 delegate:del queue:q];
		if (session == nil) {
			ctest_log("NFCTagReaderSession init returned nil");
			return 3;
		}
		if ([session respondsToSelector:@selector(setAlertMessage:)]) {
			[session setAlertMessage:@"请将 NFC 卡片贴近手机背部上方"];
		}
		ctest_log("beginSession (timeout=%us, native iOS bottom sheet enabled)", timeout_sec);
		[session beginSession];
		long timedOut = dispatch_semaphore_wait(sem,
		    dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_sec * NSEC_PER_SEC));
		if (timedOut != 0) {
			ctest_log("timeout after %us without tag", timeout_sec);
			[session invalidateSession];
			return 4;
		}
		ctest_log("PASS gotTag=%d", del.gotTag ? 1 : 0);
		return del.gotTag ? 0 : 5;
	}
}
