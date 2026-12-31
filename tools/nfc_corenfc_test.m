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
- (void)beginSession;
- (void)invalidateSession;
@end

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
	for (int i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
			timeout_sec = (unsigned int)strtoul(argv[++i], NULL, 10);
		} else if (strcmp(argv[i], "--delay") == 0 && i + 1 < argc) {
			delay_sec = (unsigned int)strtoul(argv[++i], NULL, 10);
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
		ctest_log("beginSession (timeout=%us)", timeout_sec);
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
