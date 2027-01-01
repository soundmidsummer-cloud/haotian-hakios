/* SPDX-License-Identifier: MIT */
/*
 * hakios_nfcd.m -- Clean-room iOS 26 (23G90) CoreNFC XPC Daemon (com.apple.nfcd.service.corenfc)
 * for haotian (Xiaomi 15 Pro, SM8750, ST ST21NFC/ST54L @ 0x08).
 *
 * Bridges Apple's unmodified CoreNFC.framework (NFCNDEFReaderSession, NFCTagReaderSession,
 * NFCISO15693ReaderSession) directly to /dev/hakios-nfc using the verified NCI 2.0 / ISO-DEP /
 * T2T / T3T / T4T / T5T engine in tools/nfc_bridge.c (linked with -DNFCD_BRIDGE_HOST_TEST=1).
 *
 * Safety & Security Redlines:
 *   - 0.00 Hz / 0 mW idle standby: NEVER opens /dev/hakios-nfc or toggles VEN until a client
 *     actively starts a reader session; unconditionally drops RF + VEN on endSession/disconnect.
 *   - Permanently blocks CardSession, VASReader, PaymentTagReader, Presentment Suppression,
 *     and all Apple Pay / SEP / Stockholm eSE / EMV / HomeKey / VAS SELECT AIDs.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#include "hakios_nfcd_core.h"

/* Mirror of /dev/hakios-nfc ioctl ABI & tools/nfc_bridge.c C protocol engine */
#define RWNFC_DEV_PATH              "/dev/hakios-nfc"
#define RWNFC_NCI_MAX_FRAME         258u
#define RWNFC_MAX_APDU_BUF          4096u
#define RWNFC_MAX_NDEF_BUF          2048u
#define RWNFC_U_PROTO_ISO_DEP       0x04u

struct rwnfc_tag_info_u {
	uint8_t  valid;
	uint8_t  rf_disc_id;
	uint8_t  rf_interface;
	uint8_t  rf_protocol;
	uint8_t  rf_tech_mode;
	uint8_t  uid_len;
	uint8_t  uid[10];
	uint8_t  atqa[2];
	uint8_t  sak;
	uint8_t  ats_len;
	uint8_t  ats[32];
	uint32_t seq;
};

struct rwnfc_info_u {
	uint32_t chip_type;
	uint32_t i2c_addr;
	uint32_t powered;
	uint32_t nci_ready;
	uint32_t polling;
	uint8_t  nci_version;
	uint8_t  mfr_id;
	uint8_t  mfr_info_len;
	uint8_t  mfr_info[16];
	uint8_t  max_ctrl_payload;
	uint8_t  irq_level;
	uint8_t  clkreq_level;
	uint8_t  reserved0;
	uint32_t nfcc_features;
	uint32_t tx_frames;
	uint32_t rx_frames;
	uint32_t i2c_errors;
	uint32_t tags_seen;
	int32_t  last_err;
};

struct rwnfc_xchg_u {
	uint16_t tx_len;
	uint16_t rx_len;
	uint32_t timeout_ms;
	uint8_t  tx[RWNFC_NCI_MAX_FRAME];
	uint8_t  rx[RWNFC_NCI_MAX_FRAME];
};

struct rwnfc_bridge_ops {
	void *cookie;
	int (*nci_xchg)(void *cookie, const uint8_t *tx, uint16_t tx_len,
	                uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms);
	int (*nci_recv)(void *cookie, uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms);
};

struct rwnfc_bridge_ctx {
	struct rwnfc_bridge_ops ops;
	uint8_t  max_data_payload;
	uint8_t  rf_credits;
	uint32_t data_tx_pkts;
	uint32_t data_rx_pkts;
	uint32_t apdu_count;
	uint32_t blocked_aid_hits;
};

struct rwnfc_apdu_rsp {
	uint8_t  data[RWNFC_MAX_APDU_BUF];
	uint32_t data_len;
	uint8_t  sw1;
	uint8_t  sw2;
};

#define RWNFC_IOC_POWER             _IOW('N', 2, uint32_t)
#define RWNFC_IOC_NCI_INIT          _IOR('N', 3, struct rwnfc_info_u)
#define RWNFC_IOC_DISCOVER          _IOW('N', 4, uint32_t)
#define RWNFC_IOC_XCHG_NCI          _IOWR('N', 5, struct rwnfc_xchg_u)
#define RWNFC_IOC_GET_TAG           _IOR('N', 6, struct rwnfc_tag_info_u)

extern bool rwnfc_aid_is_blocked(const uint8_t *aid, size_t aid_len);
extern void rwnfc_bridge_init(struct rwnfc_bridge_ctx *b, const struct rwnfc_bridge_ops *ops,
                              uint8_t max_data_payload);
extern int  rwnfc_nci_data_transceive(struct rwnfc_bridge_ctx *b,
                                      const uint8_t *tx_payload, uint32_t tx_len,
                                      uint8_t *rx_payload, uint32_t rx_cap, uint32_t *rx_len_out,
                                      uint32_t timeout_ms);
extern int  rwnfc_apdu_transceive(struct rwnfc_bridge_ctx *b,
                                  const uint8_t *cmd, uint32_t cmd_len,
                                  struct rwnfc_apdu_rsp *rsp, uint32_t timeout_ms);
extern int  rwnfc_tag_read_ndef(struct rwnfc_bridge_ctx *b, const struct rwnfc_tag_info_u *tag,
                                uint8_t *ndef_out, uint32_t cap, uint32_t *len_out, uint32_t timeout_ms);
extern int  rwnfc_tag_write_ndef(struct rwnfc_bridge_ctx *b, const struct rwnfc_tag_info_u *tag,
                                 const uint8_t *ndef, uint32_t ndef_len, uint32_t timeout_ms);

static void
nfcd_log(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	fprintf(stderr, "hakios-nfcd: %s\n", buf);
	fflush(stderr);
}

static NSError *
nfcd_error(NSInteger code, NSString *desc)
{
	/* 23G90 CoreNFC checks [error.domain isEqualToString:@"nfcd"] to treat
	 * daemon rejections as terminal (avoiding 5x XPC retry loops). */
	return [NSError errorWithDomain:@"nfcd"
	                           code:code
	                       userInfo:@{ NSLocalizedDescriptionKey: desc ?: @"NFC error" }];
}

/* Dynamically resolved 23G90 CoreNFC / NearField / libnfshared classes */
static Class g_clsNFCHWManagerIface;
static Class g_clsNFCHWManagerCallbacks;
static Class g_clsNFReaderSessionIface;
static Class g_clsNFReaderSessionCallbacks;
static Class g_clsNFTag;
static Class g_clsNFNdefMessage;
static Class g_clsNFReaderSessionConfig;
static Class g_clsNFHardwareControllerInfo;
static Class g_clsSFNFCUI;

/* Shared serial queue & single active reader session across corenfc + hwmanager listeners */
static dispatch_queue_t g_nfcQueue;
static id g_activeSession;

static void
nfcd_attach_proto(Class cls, const char *name)
{
	if (cls == nil || name == NULL) {
		return;
	}
	Protocol *p = objc_getProtocol(name);
	if (p != NULL) {
		(void)class_addProtocol(cls, p);
	}
}

static void
nfcd_load_frameworks(void)
{
	(void)dlopen("/usr/lib/libnfshared.dylib", RTLD_NOW | RTLD_GLOBAL);
	(void)dlopen("/System/Library/PrivateFrameworks/NearField.framework/NearField", RTLD_NOW | RTLD_GLOBAL);
	(void)dlopen("/System/Library/Frameworks/CoreNFC.framework/CoreNFC", RTLD_NOW | RTLD_GLOBAL);
	(void)dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_NOW | RTLD_GLOBAL);

	g_clsNFCHWManagerIface        = NSClassFromString(@"NFCHardwareManagerInterface");
	g_clsNFCHWManagerCallbacks    = NSClassFromString(@"NFCHardwareManagerCallbacks");
	g_clsNFReaderSessionIface     = NSClassFromString(@"NFReaderSessionInterface");
	g_clsNFReaderSessionCallbacks = NSClassFromString(@"NFReaderSessionCallbacks");
	/* CoreNFC NFReaderSessionCallbacks NSSecureCoding whitelists NFTagInternal & NFNdefMessageInternal */
	g_clsNFTag                    = NSClassFromString(@"NFTagInternal");
	if (g_clsNFTag == nil) {
		g_clsNFTag            = NSClassFromString(@"NFTag");
	}
	g_clsNFNdefMessage            = NSClassFromString(@"NFNdefMessageInternal");
	if (g_clsNFNdefMessage == nil) {
		g_clsNFNdefMessage    = NSClassFromString(@"NFNdefMessage");
	}
	g_clsNFReaderSessionConfig    = NSClassFromString(@"NFReaderSessionConfig");
	g_clsNFHardwareControllerInfo = NSClassFromString(@"NFHardwareControllerInfo");
	g_clsSFNFCUI                  = NSClassFromString(@"SFNFCTagReaderUIController");

	nfcd_log("frameworks loaded: hwIface=%d rdrIface=%d tagCls=%s ndefCls=%s cfg=%d ctrlInfo=%d sfUI=%d",
	    g_clsNFCHWManagerIface != nil, g_clsNFReaderSessionIface != nil,
	    g_clsNFTag ? class_getName(g_clsNFTag) : "nil",
	    g_clsNFNdefMessage ? class_getName(g_clsNFNdefMessage) : "nil",
	    g_clsNFReaderSessionConfig != nil, g_clsNFHardwareControllerInfo != nil,
	    g_clsSFNFCUI != nil);
}

/* Methods invoked dynamically on iOS Foundation NSXPC* and NearField/CoreNFC classes */
@interface NSObject (HKNFCPrivate)
- (instancetype)initWithMachServiceName:(NSString *)name;
- (void)setDelegate:(id)delegate;
- (void)resume;
- (void)setExportedInterface:(id)iface;
- (void)setRemoteObjectInterface:(id)iface;
- (void)setExportedObject:(id)obj;
- (void)setInvalidationHandler:(void (^)(void))handler;
- (void)setInterruptionHandler:(void (^)(void))handler;
- (pid_t)processIdentifier;
+ (id)currentConnection;
+ (id)interface;
+ (id)interfaceWithProtocol:(Protocol *)proto;
+ (void)_configureInterface:(id)iface;
- (void)setInterface:(id)iface forSelector:(SEL)sel argumentIndex:(NSUInteger)arg ofReply:(BOOL)ofReply;
- (void)setClasses:(NSSet *)classes forSelector:(SEL)sel argumentIndex:(NSUInteger)arg ofReply:(BOOL)ofReply;
+ (NSString *)sessionTypeString:(NSUInteger)sessionType;
- (NSUInteger)sessionType;
- (NSUInteger)uiMode;
- (NSString *)initialScanText;
- (instancetype)initWithNFTag:(id)tag;
- (instancetype)initWithDictionary:(NSDictionary *)dict;
- (instancetype)initWithData:(NSData *)data;
- (NSData *)asData;
- (void)didStartSession:(NSError *)error;
- (void)didDetectTags:(NSArray *)tags connectedTagIndex:(NSUInteger)idx;
- (void)didDetectNDEFMessages:(NSArray *)msgs fromTags:(NSArray *)tags
            connectedTagIndex:(NSUInteger)idx updateUICallback:(void (^)(void))cb;
- (void)didTerminate:(NSError *)error;
- (void)didUIControllerInvalidate:(NSError *)error;
@end

/* Typed proxy for Apple Sharing.framework SFNFCTagReaderUIController (native iOS bottom NFC sheet) */
@protocol HKSFNFCTagReaderUIProxy <NSObject>
- (void)setDispatchQueue:(dispatch_queue_t)queue;
- (void)setPurpose:(NSString *)purpose;
- (void)setInvalidationHandler:(void (^)(void))handler;
- (void)activateWithCompletion:(void (^)(NSError *err))completion;
- (void)nfcTagScannedCount:(NSInteger)count;
- (void)invalidate;
@end

/* Backing object passed to -[NFTag initWithNFTag:] to create genuine NSSecureCoding NFTag instances */
@interface HKNFTagSource : NSObject
@property (nonatomic) unsigned int type;
@property (nonatomic) unsigned int technology;
@property (nonatomic, copy) NSData *tagID;
@property (nonatomic, copy) NSData *UID;
@property (nonatomic) unsigned int ndefAvailability;
@property (nonatomic) unsigned long long ndefMessageSize;
@property (nonatomic) unsigned long long ndefContainerSize;
@property (nonatomic, copy) NSData *AppData;
@property (nonatomic, copy) NSData *atqa;
@property (nonatomic, copy) NSData *sak;
@property (nonatomic, copy) NSData *historicalBytes;
@property (nonatomic, copy) NSData *selectedAID;
@property (nonatomic) double sfgt;
@property (nonatomic) unsigned char sfgi;
@property (nonatomic) BOOL supportsPACE;
@property (nonatomic, copy) NSData *pupi;
@property (nonatomic, copy) NSData *applicationData;
@property (nonatomic) BOOL applicationDataCoding;
@property (nonatomic, copy) NSData *IDm;
@property (nonatomic, copy) NSData *PMm;
@property (nonatomic, copy) NSData *SystemCode;
@property (nonatomic, copy) NSArray *allSystemCodes;
- (id)tagA;
- (id)tagB;
- (id)tagF;
@end

@implementation HKNFTagSource
- (id)tagA { return (self.technology == HKNFC_NFTECH_A) ? self : nil; }
- (id)tagB { return (self.technology == HKNFC_NFTECH_B) ? self : nil; }
- (id)tagF { return (self.technology == HKNFC_NFTECH_F) ? self : nil; }
@end

static uint64_t
nfcd_mono_ms(void)
{
	struct timespec ts;
	if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
		return 0ULL;
	}
	return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

static int
nfcd_fd_xchg(void *cookie, const uint8_t *tx, uint16_t tx_len,
             uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms)
{
	int fd = *(int *)cookie;
	if (fd < 0 || tx_len > RWNFC_NCI_MAX_FRAME) {
		return -EINVAL;
	}
	struct rwnfc_xchg_u x;
	memset(&x, 0, sizeof(x));
	x.tx_len = tx_len;
	x.timeout_ms = timeout_ms ? timeout_ms : 250u;
	memcpy(x.tx, tx, tx_len);
	if (ioctl(fd, RWNFC_IOC_XCHG_NCI, &x) < 0) {
		return -errno;
	}
	if (x.rx_len > rx_cap) {
		return -EMSGSIZE;
	}
	memcpy(rx, x.rx, x.rx_len);
	*rx_len = x.rx_len;
	return 0;
}

static int
nfcd_fd_recv(void *cookie, uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms)
{
	int fd = *(int *)cookie;
	if (fd < 0) {
		return -EBADF;
	}
	uint64_t deadline = nfcd_mono_ms() + (timeout_ms ? (uint64_t)timeout_ms : 250ULL);
	for (;;) {
		ssize_t r = read(fd, rx, rx_cap);
		if (r > 0) {
			*rx_len = (uint16_t)r;
			return 0;
		}
		if (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
			return -errno;
		}
		if (nfcd_mono_ms() >= deadline) {
			return -ETIMEDOUT;
		}
		usleep(5000);
	}
}

/* CoreNFC / NearField reader session proxy exported over NSXPCConnection */
@interface HKNFCReaderSessionProxy : NSObject {
	dispatch_queue_t _q;
	dispatch_source_t _pollTimer;
	pid_t _ownerPid;
	int _fd;
	BOOL _active;
	BOOL _polling;
	BOOL _isNdefSession;
	BOOL _showUI;
	NSInteger _scannedCount;
	NSString *_scanText;
	id<HKSFNFCTagReaderUIProxy> _uiCtrl;
	uint32_t _lastSeq;
	struct rwnfc_tag_info_u _curTag;
	struct rwnfc_bridge_ctx _bctx;
	id _callbacks;
	id _curNFTag;
	NSData *_curNdefBytes;
}
@property (nonatomic, readonly) pid_t ownerPid;
- (instancetype)initWithQueue:(dispatch_queue_t)queue
                    callbacks:(id)callbacks
                isNdefSession:(BOOL)isNdef
                     ownerPid:(pid_t)ownerPid
                       showUI:(BOOL)showUI
                     scanText:(NSString *)scanText;
- (void)shutdownSession;
@end

@implementation HKNFCReaderSessionProxy
@synthesize ownerPid = _ownerPid;

- (instancetype)initWithQueue:(dispatch_queue_t)queue
                    callbacks:(id)callbacks
                isNdefSession:(BOOL)isNdef
                     ownerPid:(pid_t)ownerPid
                       showUI:(BOOL)showUI
                     scanText:(NSString *)scanText
{
	self = [super init];
	if (self) {
		_q = queue;
		_ownerPid = ownerPid;
		_fd = -1;
		_active = YES;
		_polling = NO;
		_isNdefSession = isNdef;
		_showUI = showUI;
		_scanText = [scanText copy];
		_scannedCount = 0;
		_uiCtrl = nil;
		_callbacks = callbacks;
		memset(&_curTag, 0, sizeof(_curTag));
		memset(&_bctx, 0, sizeof(_bctx));
	}
	return self;
}

- (void)_activateUILocked
{
	if (!_showUI || _uiCtrl != nil || g_clsSFNFCUI == nil) {
		return;
	}
	id<HKSFNFCTagReaderUIProxy> ui = (id<HKSFNFCTagReaderUIProxy>)[[g_clsSFNFCUI alloc] init];
	if (ui == nil) {
		return;
	}
	[ui setDispatchQueue:_q];
	if (_scanText.length > 0) {
		[ui setPurpose:_scanText];
	}
	__weak HKNFCReaderSessionProxy *weakSelf = self;
	[ui setInvalidationHandler:^{
		HKNFCReaderSessionProxy *strongSelf = weakSelf;
		if (strongSelf == nil) {
			return;
		}
		nfcd_log("SFNFCTagReaderUIController invalidated (active=%d scanned=%ld)",
		    strongSelf->_active ? 1 : 0, (long)strongSelf->_scannedCount);
		strongSelf->_uiCtrl = nil;
		if (strongSelf->_active) {
			strongSelf->_active = NO;
			[strongSelf _closeHardwareLocked];
			id cb = strongSelf->_callbacks;
			strongSelf->_callbacks = nil;
			if (cb != nil) {
				NSError *cancelErr = nfcd_error(200, @"Session invalidated by user");
				if ([cb respondsToSelector:@selector(didUIControllerInvalidate:)]) {
					[cb didUIControllerInvalidate:cancelErr];
				} else if ([cb respondsToSelector:@selector(didTerminate:)]) {
					[cb didTerminate:cancelErr];
				}
			}
		}
	}];
	_uiCtrl = ui;
	[ui activateWithCompletion:^(NSError *err) {
		nfcd_log("SFNFCTagReaderUIController activated ok=%d err=%s",
		    err == nil ? 1 : 0, err ? err.localizedDescription.UTF8String : "none");
	}];
}

- (void)_dismissUILocked:(BOOL)delayForCheckmark
{
	id<HKSFNFCTagReaderUIProxy> ui = _uiCtrl;
	if (ui == nil) {
		return;
	}
	_uiCtrl = nil;
	[ui setInvalidationHandler:nil];
	if (delayForCheckmark) {
		/* Keep Apple's blue checkmark animation visible briefly after ST54L drops to VEN=0 */
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)), _q, ^{
			[ui invalidate];
			nfcd_log("SFNFCTagReaderUIController dismissed after checkmark");
		});
	} else {
		[ui invalidate];
		nfcd_log("SFNFCTagReaderUIController dismissed");
	}
}

- (void)dealloc
{
	[self _closeHardwareLocked];
}

- (void)_stopTimerLocked
{
	if (_pollTimer != nil) {
		dispatch_source_cancel(_pollTimer);
		_pollTimer = nil;
	}
}

- (void)_closeHardwareLocked
{
	[self _stopTimerLocked];
	_polling = NO;
	if (_fd >= 0) {
		uint32_t off = 0u;
		(void)ioctl(_fd, RWNFC_IOC_DISCOVER, &off);
		(void)ioctl(_fd, RWNFC_IOC_POWER, &off);
		close(_fd);
		_fd = -1;
		nfcd_log("hardware closed -> standby (VEN=0, 0.00 Hz)");
	}
	memset(&_curTag, 0, sizeof(_curTag));
	_curNFTag = nil;
	_curNdefBytes = nil;
}

- (void)shutdownSession
{
	dispatch_async(_q, ^{
		self->_active = NO;
		[self _closeHardwareLocked];
		[self _dismissUILocked:(self->_scannedCount > 0)];
		self->_callbacks = nil;
	});
}

- (BOOL)_openAndInitHardwareLocked:(NSError **)errOut
{
	if (_fd >= 0) {
		return YES;
	}
	int fd = open(RWNFC_DEV_PATH, O_RDWR | O_NONBLOCK);
	if (fd < 0) {
		if (errOut) {
			*errOut = nfcd_error(1, [NSString stringWithFormat:@"open %s failed (%d)", RWNFC_DEV_PATH, errno]);
		}
		return NO;
	}
	struct rwnfc_info_u info;
	memset(&info, 0, sizeof(info));
	if (ioctl(fd, RWNFC_IOC_NCI_INIT, &info) < 0) {
		int e = errno;
		uint32_t off = 0u;
		(void)ioctl(fd, RWNFC_IOC_POWER, &off);
		close(fd);
		if (errOut) {
			*errOut = nfcd_error(1, [NSString stringWithFormat:@"ST21NFC NCI init failed (%d)", e]);
		}
		return NO;
	}
	_fd = fd;
	struct rwnfc_bridge_ops bops = {
		.cookie   = &_fd,
		.nci_xchg = nfcd_fd_xchg,
		.nci_recv = nfcd_fd_recv,
	};
	rwnfc_bridge_init(&_bctx, &bops, info.max_ctrl_payload ? info.max_ctrl_payload : 255u);
	nfcd_log("ST21NFC online chip=%u addr=%#x nci=%#x mfr=%#x",
	    info.chip_type, info.i2c_addr, info.nci_version, info.mfr_id);
	return YES;
}

- (id)_buildNFTagFrom:(const struct rwnfc_tag_info_u *)t ndefBytes:(NSData *)ndefData
{
	struct hknfc_tag_meta meta;
	hknfc_map_nci_tag(t->rf_tech_mode, t->rf_protocol, t->sak, &meta);

	HKNFTagSource *src = [HKNFTagSource new];
	src.type = meta.type;
	src.technology = meta.technology;

	NSData *uidData = (t->uid_len > 0u && t->uid_len <= sizeof(t->uid))
	    ? [NSData dataWithBytes:t->uid length:t->uid_len]
	    : [NSData data];
	src.tagID = uidData;
	src.UID = uidData;
	if (meta.technology == HKNFC_NFTECH_A) {
		src.atqa = [NSData dataWithBytes:t->atqa length:2];
		src.sak = [NSData dataWithBytes:&t->sak length:1];
		if (t->ats_len > 0u && t->ats_len <= sizeof(t->ats)) {
			src.historicalBytes = [NSData dataWithBytes:t->ats length:t->ats_len];
		}
	} else if (meta.technology == HKNFC_NFTECH_B) {
		src.pupi = uidData;
	} else if (meta.technology == HKNFC_NFTECH_F) {
		src.IDm = uidData;
	}
	if (ndefData != nil && ndefData.length > 0) {
		src.ndefAvailability = HKNFC_NDEF_READ_WRITE;
		src.ndefMessageSize = ndefData.length;
		src.ndefContainerSize = ndefData.length > 256 ? ndefData.length : 256;
	} else if (meta.ndef_capable) {
		src.ndefAvailability = HKNFC_NDEF_READ_WRITE;
		src.ndefMessageSize = 0;
		src.ndefContainerSize = 256;
	} else {
		src.ndefAvailability = HKNFC_NDEF_NOT_SUPPORTED;
		src.ndefMessageSize = 0;
		src.ndefContainerSize = 0;
	}

	if (g_clsNFTag != nil) {
		id nfTag = [[g_clsNFTag alloc] initWithNFTag:src];
		if (nfTag != nil) {
			return nfTag;
		}
	}
	return src;
}

- (void)_pollTickLocked
{
	if (!_active || !_polling || _fd < 0) {
		return;
	}
	uint8_t frame[RWNFC_NCI_MAX_FRAME];
	ssize_t r = read(_fd, frame, sizeof(frame));
	if (r <= 0) {
		return;
	}
	if (r >= 5 && frame[0] == 0x61u && frame[1] == 0x06u) {
		memset(&_curTag, 0, sizeof(_curTag));
		_curNFTag = nil;
		_curNdefBytes = nil;
		return;
	}
	struct rwnfc_tag_info_u tag;
	memset(&tag, 0, sizeof(tag));
	if (ioctl(_fd, RWNFC_IOC_GET_TAG, &tag) != 0 || !tag.valid || tag.seq == _lastSeq) {
		return;
	}
	_lastSeq = tag.seq;
	_curTag = tag;
	_curNdefBytes = nil;

	struct hknfc_tag_meta meta;
	hknfc_map_nci_tag(tag.rf_tech_mode, tag.rf_protocol, tag.sak, &meta);
	if (meta.ndef_capable) {
		uint8_t ndef_raw[RWNFC_MAX_NDEF_BUF];
		uint32_t ndef_len = 0u;
		if (rwnfc_tag_read_ndef(&_bctx, &tag, ndef_raw, sizeof(ndef_raw), &ndef_len, 400u) == 0 &&
		    ndef_len > 0u) {
			_curNdefBytes = [NSData dataWithBytes:ndef_raw length:ndef_len];
		}
	}

	id nfTag = [self _buildNFTagFrom:&tag ndefBytes:_curNdefBytes];
	_curNFTag = nfTag;
	_scannedCount++;
	if (_uiCtrl != nil) {
		[_uiCtrl nfcTagScannedCount:_scannedCount];
		nfcd_log("SFNFCTagReaderUIController nfcTagScannedCount=%ld", (long)_scannedCount);
	}
	nfcd_log("detected tag seq=%u tech=%u proto=%#x sak=%#x uid_len=%u ndef_len=%lu",
	    tag.seq, tag.rf_tech_mode, tag.rf_protocol, tag.sak, tag.uid_len,
	    (unsigned long)_curNdefBytes.length);

	id cb = _callbacks;
	if (cb == nil) {
		return;
	}
	if (_isNdefSession && _curNdefBytes != nil && _curNdefBytes.length > 0 && g_clsNFNdefMessage != nil) {
		id msg = [[g_clsNFNdefMessage alloc] initWithData:_curNdefBytes];
		if (msg != nil) {
			[cb didDetectNDEFMessages:@[msg] fromTags:@[nfTag] connectedTagIndex:0 updateUICallback:^{}];
			return;
		}
	}
	[cb didDetectTags:@[nfTag] connectedTagIndex:0];
}

- (void)_startPollTimerLocked
{
	[self _stopTimerLocked];
	dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
	dispatch_source_set_timer(timer,
	    dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC),
	    25 * NSEC_PER_MSEC,
	    5 * NSEC_PER_MSEC);
	__weak HKNFCReaderSessionProxy *weakSelf = self;
	dispatch_source_set_event_handler(timer, ^{
		[weakSelf _pollTickLocked];
	});
	_pollTimer = timer;
	dispatch_resume(timer);
}

/* ---- NFSessionInterface ---- */

- (oneway void)endSession:(void (^)(void))completion
{
	dispatch_async(_q, ^{
		nfcd_log("endSession");
		self->_active = NO;
		[self _closeHardwareLocked];
		[self _dismissUILocked:(self->_scannedCount > 0)];
		self->_callbacks = nil;
		if (completion) completion();
	});
}

- (oneway void)activateWithToken:(NSData *)token completion:(void (^)(NSError *))completion
{
	(void)token;
	if (completion) completion(nil);
}

- (oneway void)createHandoffTokenWithCompletion:(void (^)(NSData *, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"handoff unsupported"));
}

- (oneway void)prioritizeSessionWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

/* ---- NFReaderSessionInterface ---- */

- (oneway void)startPollingWithConfig:(id)config completion:(void (^)(NSError *))completion
{
	(void)config;
	dispatch_async(_q, ^{
		NSError *err = nil;
		if (![self _openAndInitHardwareLocked:&err]) {
			if (completion) completion(err);
			return;
		}
		uint32_t en = 1u;
		if (ioctl(self->_fd, RWNFC_IOC_DISCOVER, &en) < 0) {
			int e = errno;
			[self _closeHardwareLocked];
			if (completion) {
				completion(nfcd_error(1, [NSString stringWithFormat:@"RF discover failed (%d)", e]));
			}
			return;
		}
		self->_polling = YES;
		[self _startPollTimerLocked];
		[self _activateUILocked];
		nfcd_log("polling started (13.56 MHz RF active, ui=%d)", self->_showUI ? 1 : 0);
		if (completion) completion(nil);
	});
}

- (oneway void)stopPollingWithCompletion:(void (^)(NSError *))completion
{
	dispatch_async(_q, ^{
		[self _stopTimerLocked];
		self->_polling = NO;
		if (self->_fd >= 0) {
			uint32_t off = 0u;
			(void)ioctl(self->_fd, RWNFC_IOC_DISCOVER, &off);
		}
		if (completion) completion(nil);
	});
}

- (oneway void)restartPollingWithConfiguration:(id)config completion:(void (^)(NSError *))completion
{
	(void)config;
	dispatch_async(_q, ^{
		if (self->_fd < 0) {
			if (completion) completion(nfcd_error(200, @"session not active"));
			return;
		}
		uint8_t cmd[4], rx[RWNFC_NCI_MAX_FRAME];
		uint16_t rlen = 0u;
		hknfc_build_rf_deactivate_discovery(cmd);
		(void)nfcd_fd_xchg(&self->_fd, cmd, sizeof(cmd), rx, sizeof(rx), &rlen, 200u);
		memset(&self->_curTag, 0, sizeof(self->_curTag));
		self->_curNFTag = nil;
		self->_curNdefBytes = nil;
		self->_polling = YES;
		[self _startPollTimerLocked];
		if (completion) completion(nil);
	});
}

- (oneway void)connect:(id)tag completion:(void (^)(id, NSError *))completion
{
	dispatch_async(_q, ^{
		if (!self->_curTag.valid || self->_curNFTag == nil) {
			if (completion) completion(nil, nfcd_error(100, @"no tag present"));
			return;
		}
		if (completion) completion(self->_curNFTag ?: tag, nil);
	});
}

- (oneway void)disconnectWithCardRemoval:(BOOL)removal completion:(void (^)(NSError *))completion
{
	(void)removal;
	dispatch_async(_q, ^{
		if (self->_fd >= 0) {
			uint8_t cmd[4], rx[RWNFC_NCI_MAX_FRAME];
			uint16_t rlen = 0u;
			hknfc_build_rf_deactivate_discovery(cmd);
			(void)nfcd_fd_xchg(&self->_fd, cmd, sizeof(cmd), rx, sizeof(rx), &rlen, 200u);
		}
		memset(&self->_curTag, 0, sizeof(self->_curTag));
		self->_curNFTag = nil;
		self->_curNdefBytes = nil;
		if (completion) completion(nil);
	});
}

- (oneway void)checkNdefSupportWithCompletion:(void (^)(NSInteger, NSUInteger, NSError *))completion
{
	dispatch_async(_q, ^{
		if (!self->_curTag.valid) {
			if (completion) completion(HKNFC_NDEF_NOT_SUPPORTED, 0, nfcd_error(100, @"no tag"));
			return;
		}
		struct hknfc_tag_meta meta;
		hknfc_map_nci_tag(self->_curTag.rf_tech_mode, self->_curTag.rf_protocol, self->_curTag.sak, &meta);
		if (!meta.ndef_capable) {
			if (completion) completion(HKNFC_NDEF_NOT_SUPPORTED, 0, nil);
			return;
		}
		if (completion) completion(HKNFC_NDEF_READ_WRITE, RWNFC_MAX_NDEF_BUF, nil);
	});
}

- (oneway void)checkPresenceWithCompletion:(void (^)(NSError *, BOOL))completion
{
	dispatch_async(_q, ^{
		BOOL present = (self->_fd >= 0 && self->_curTag.valid != 0u);
		if (completion) completion(nil, present);
	});
}

- (oneway void)ndefReadWithCompletion:(void (^)(NSError *, id))completion
{
	dispatch_async(_q, ^{
		if (self->_fd < 0 || !self->_curTag.valid) {
			if (completion) completion(nfcd_error(100, @"no tag"), nil);
			return;
		}
		NSData *data = self->_curNdefBytes;
		if (data == nil) {
			uint8_t raw[RWNFC_MAX_NDEF_BUF];
			uint32_t len = 0u;
			int rc = rwnfc_tag_read_ndef(&self->_bctx, &self->_curTag, raw, sizeof(raw), &len, 500u);
			if (rc != 0 || len == 0u) {
				if (completion) completion(nfcd_error(102, @"NDEF read failed"), nil);
				return;
			}
			data = [NSData dataWithBytes:raw length:len];
			self->_curNdefBytes = data;
		}
		id msg = (g_clsNFNdefMessage != nil) ? [[g_clsNFNdefMessage alloc] initWithData:data] : nil;
		if (msg == nil) {
			if (completion) completion(nfcd_error(102, @"NFNdefMessage decode failed"), nil);
			return;
		}
		if (completion) completion(nil, msg);
	});
}

- (oneway void)ndefWrite:(id)msg completion:(void (^)(NSError *))completion
{
	dispatch_async(_q, ^{
		if (self->_fd < 0 || !self->_curTag.valid || msg == nil) {
			if (completion) completion(nfcd_error(100, @"no tag or empty message"));
			return;
		}
		NSData *raw = [msg asData];
		if (raw == nil || raw.length == 0 || raw.length > RWNFC_MAX_NDEF_BUF) {
			if (completion) completion(nfcd_error(103, @"invalid NDEF payload"));
			return;
		}
		int rc = rwnfc_tag_write_ndef(&self->_bctx, &self->_curTag,
		    (const uint8_t *)raw.bytes, (uint32_t)raw.length, 500u);
		if (rc != 0) {
			if (completion) completion(nfcd_error(103, [NSString stringWithFormat:@"NDEF write failed (%d)", rc]));
			return;
		}
		self->_curNdefBytes = raw;
		if (completion) completion(nil);
	});
}

- (oneway void)transceive:(NSData *)data completion:(void (^)(id, NSData *, NSError *))completion
{
	dispatch_async(_q, ^{
		if (self->_fd < 0 || !self->_curTag.valid || data == nil || data.length == 0) {
			if (completion) completion(nil, nil, nfcd_error(100, @"no tag or empty payload"));
			return;
		}
		if (hknfc_transceive_is_blocked((const uint8_t *)data.bytes, data.length, rwnfc_aid_is_blocked)) {
			nfcd_log("BLOCKED payment/Apple Pay/EMV/VAS SELECT AID in transceive");
			if (completion) completion(nil, nil, nfcd_error(2, @"blocked payment/SE AID"));
			return;
		}
		if (self->_curTag.rf_protocol == RWNFC_U_PROTO_ISO_DEP && data.length >= 4) {
			struct rwnfc_apdu_rsp arsp;
			int rc = rwnfc_apdu_transceive(&self->_bctx, (const uint8_t *)data.bytes,
			    (uint32_t)data.length, &arsp, 500u);
			if (rc == -EPERM) {
				if (completion) completion(nil, nil, nfcd_error(2, @"blocked payment/SE AID"));
				return;
			}
			if (rc != 0) {
				if (completion) completion(nil, nil, nfcd_error(100, @"APDU transceive failed"));
				return;
			}
			NSMutableData *out = [NSMutableData dataWithCapacity:arsp.data_len + 2];
			if (arsp.data_len > 0) {
				[out appendBytes:arsp.data length:arsp.data_len];
			}
			uint8_t sw[2] = { arsp.sw1, arsp.sw2 };
			[out appendBytes:sw length:2];
			if (completion) completion(self->_curNFTag, out, nil);
			return;
		}
		uint8_t rx[RWNFC_MAX_APDU_BUF];
		uint32_t rlen = 0u;
		int rc = rwnfc_nci_data_transceive(&self->_bctx, (const uint8_t *)data.bytes,
		    (uint32_t)data.length, rx, sizeof(rx), &rlen, 500u);
		if (rc != 0) {
			if (completion) completion(nil, nil, nfcd_error(100, @"RF transceive failed"));
			return;
		}
		NSData *out = [NSData dataWithBytes:rx length:rlen];
		if (completion) completion(self->_curNFTag, out, nil);
	});
}

- (oneway void)performVAS:(NSArray *)vas completion:(void (^)(NSError *, NSArray *))completion
{
	(void)vas;
	nfcd_log("BLOCKED performVAS");
	if (completion) completion(nfcd_error(1, @"Apple VAS unsupported"), nil);
}

- (oneway void)setECPPayload:(NSData *)ecp completion:(void (^)(NSError *))completion
{
	(void)ecp;
	if (completion) completion(nfcd_error(1, @"ECP unsupported"));
}

- (oneway void)writeProtectNDEFTagWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nfcd_error(1, @"writeProtect unsupported"));
}

- (oneway void)updateSharingUIScanText:(NSString *)text completion:(void (^)(NSError *))completion
{
	dispatch_async(_q, ^{
		self->_scanText = [text copy];
		if (self->_uiCtrl != nil && text != nil) {
			[self->_uiCtrl setPurpose:text];
		}
		if (completion) completion(nil);
	});
}

- (oneway void)updateSharingUIStateOnInvalidation:(NSInteger)state completion:(void (^)(NSError *))completion
{
	(void)state;
	if (completion) completion(nil);
}

/* ---- NFReaderSessionInternalInterface (NearField.framework hwmanager reader) ---- */

- (oneway void)configurePollingProfile:(NSInteger)profile completion:(void (^)(NSError *))completion
{
	(void)profile;
	if (completion) completion(nil);
}

- (oneway void)expectedAllowedReaderTimeWithCompletion:(void (^)(double, NSError *))completion
{
	if (completion) completion(60.0, nil);
}

- (oneway void)skipMifareClassificationWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

- (oneway void)enableContinuousWave:(BOOL)wave withFrequencySweep:(BOOL)sweep
                         completion:(void (^)(NSError *))completion
{
	(void)wave; (void)sweep;
	if (completion) completion(nfcd_error(1, @"CW test mode unsupported"));
}

- (oneway void)execRemoteAdminScript:(id)script completion:(void (^)(id, NSUInteger, NSError *))completion
{
	(void)script;
	nfcd_log("BLOCKED execRemoteAdminScript");
	if (completion) completion(nil, 0, nfcd_error(1, @"Remote admin script blocked"));
}

- (oneway void)formatNdefWithKey:(NSData *)key completion:(void (^)(NSError *))completion
{
	(void)key;
	if (completion) completion(nfcd_error(1, @"formatNdefWithKey unsupported"));
}

- (oneway void)felicaRequestService:(id)service completion:(void (^)(id, NSError *))completion
{
	(void)service;
	if (completion) completion(nil, nfcd_error(1, @"FeliCa service query unsupported"));
}

- (oneway void)felicaRequestService:(id)service forSystemCode:(id)code
                         completion:(void (^)(id, NSError *))completion
{
	(void)service; (void)code;
	if (completion) completion(nil, nfcd_error(1, @"FeliCa service query unsupported"));
}

- (oneway void)felicaStateForSystemCode:(id)code withRequestService:(id)service
                performSearchServiceCode:(BOOL)search
                             completion:(void (^)(id, NSError *))completion
{
	(void)code; (void)service; (void)search;
	if (completion) completion(nil, nfcd_error(1, @"FeliCa state query unsupported"));
}

@end

static pid_t
nfcd_current_client_pid(void)
{
	Class clsConn = NSClassFromString(@"NSXPCConnection");
	if (clsConn == nil) {
		return -1;
	}
	id conn = [clsConn currentConnection];
	return conn ? [conn processIdentifier] : -1;
}

/* Helper: safely replace the shared active reader session on g_nfcQueue */
static HKNFCReaderSessionProxy *
nfcd_start_shared_reader_locked(id callbacks, BOOL isNdef, pid_t ownerPid,
                                BOOL showUI, NSString *scanText)
{
	if (g_activeSession != nil) {
		[(HKNFCReaderSessionProxy *)g_activeSession shutdownSession];
		g_activeSession = nil;
	}
	HKNFCReaderSessionProxy *proxy = [[HKNFCReaderSessionProxy alloc] initWithQueue:g_nfcQueue
	                                                                     callbacks:callbacks
	                                                                 isNdefSession:isNdef
	                                                                      ownerPid:ownerPid
	                                                                        showUI:showUI
	                                                                      scanText:scanText];
	g_activeSession = proxy;
	return proxy;
}

static void
nfcd_stop_shared_reader_for_pid_locked(pid_t pid)
{
	if (g_activeSession != nil) {
		HKNFCReaderSessionProxy *cur = (HKNFCReaderSessionProxy *)g_activeSession;
		if (pid <= 0 || cur.ownerPid <= 0 || cur.ownerPid == pid) {
			[cur shutdownSession];
			g_activeSession = nil;
		}
	}
}

/* Mach service listener for com.apple.nfcd.service.corenfc */
@interface HKNFCServer : NSObject
@end

@implementation HKNFCServer

- (BOOL)listener:(id)listener shouldAcceptNewConnection:(id)conn
{
	(void)listener;
	if (g_clsNFCHWManagerIface != nil) {
		[conn setExportedInterface:[g_clsNFCHWManagerIface interface]];
	}
	if (g_clsNFCHWManagerCallbacks != nil) {
		[conn setRemoteObjectInterface:[g_clsNFCHWManagerCallbacks interface]];
	}
	[conn setExportedObject:self];
	pid_t pid = [conn processIdentifier];
	[conn setInvalidationHandler:^{
		nfcd_log("client pid=%d invalidated", pid);
		dispatch_async(g_nfcQueue, ^{
			nfcd_stop_shared_reader_for_pid_locked(pid);
		});
	}];
	[conn setInterruptionHandler:^{
		nfcd_log("client pid=%d interrupted", pid);
	}];
	[conn resume];
	nfcd_log("accepted CoreNFC client pid=%d", pid);
	return YES;
}

/* ---- NFCHardwareManagerInterface ---- */

- (oneway void)areFeaturesSupported:(unsigned long long)supported
                         completion:(void (^)(BOOL, NSError *))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	bool ok = hknfc_features_supported((uint64_t)supported, present);
	nfcd_log("areFeaturesSupported mask=%#llx dev=%d -> %d", supported, present ? 1 : 0, ok ? 1 : 0);
	if (completion) {
		completion(ok ? YES : NO, ok ? nil : nfcd_error(1, @"NFC feature unsupported"));
	}
}

- (oneway void)isCardSessionEligibleWithCompletion:(void (^)(NSError *, BOOL))completion
{
	if (completion) completion(nfcd_error(1, @"CardSession / HCE unsupported"), NO);
}

- (oneway void)queueCardFieldDetectSession:(id)session completion:(void (^)(id, NSError *))completion
{
	(void)session;
	if (completion) completion(nil, nfcd_error(1, @"CardFieldDetect unsupported"));
}

- (oneway void)queueCardSession:(id)session sessionConfig:(id)config
                     completion:(void (^)(id, BOOL, NSError *))completion
{
	(void)session; (void)config;
	if (completion) completion(nil, NO, nfcd_error(1, @"CardSession / HCE unsupported"));
}

- (oneway void)requestSuppressPresentmentWithCompletion:(void (^)(id, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"Presentment suppression unsupported"));
}

- (oneway void)releaseSuppressPresentmentAssertion:(id)assertion
                                        completion:(void (^)(NSError *))completion
{
	(void)assertion;
	if (completion) completion(nil);
}

- (oneway void)queueReaderSession:(id)callbacks
                    sessionConfig:(id)config
                       completion:(void (^)(id, BOOL, NSError *))completion
{
	NSUInteger stype = 0;
	if (config != nil && [config respondsToSelector:@selector(sessionType)]) {
		stype = [config sessionType];
	}
	NSString *sname = nil;
	if (g_clsNFReaderSessionConfig != nil &&
	    [g_clsNFReaderSessionConfig respondsToSelector:@selector(sessionTypeString:)]) {
		sname = [g_clsNFReaderSessionConfig sessionTypeString:stype];
	}
	const char *cstr = sname ? sname.UTF8String : "TagReader";
	if (!hknfc_session_type_allowed(cstr)) {
		nfcd_log("BLOCKED disallowed sessionType=%lu (%s)", (unsigned long)stype, cstr);
		if (completion) completion(nil, NO, nfcd_error(1, @"Payment/VAS reader session blocked"));
		return;
	}
	BOOL isNdef = (strcmp(cstr, "NDEFReader") == 0);
	NSUInteger uiMode = 1;
	if (config != nil && [config respondsToSelector:@selector(uiMode)]) {
		uiMode = [config uiMode];
	}
	NSString *scanText = nil;
	if (config != nil && [config respondsToSelector:@selector(initialScanText)]) {
		scanText = [config initialScanText];
	}
	BOOL showUI = (uiMode != 0);
	pid_t ownerPid = nfcd_current_client_pid();
	dispatch_async(g_nfcQueue, ^{
		HKNFCReaderSessionProxy *proxy = nfcd_start_shared_reader_locked(
		    callbacks, isNdef, ownerPid, showUI, scanText);
		nfcd_log("queued CoreNFC reader session type=%s pid=%d uiMode=%lu",
		    cstr, ownerPid, (unsigned long)uiMode);
		if (completion) {
			completion(proxy, NO, nil);
		}
		dispatch_async(g_nfcQueue, ^{
			if ([callbacks respondsToSelector:@selector(didStartSession:)]) {
				[callbacks didStartSession:nil];
			}
		});
	});
}

@end

/*
 * Phase 4B: Reader-only Mach service listener for com.apple.nfcd.hwmanager (NearField.framework).
 * Answers read-only hardware/radio queries at 0.00 Hz without waking ST54L, serves
 * queueReaderSessionInternal:sessionAttribute:completion: for Control Center NFC Tag Reader &
 * Shortcuts, and permanently blocks all eSE, Apple Pay, Express Transit, CarKey, LPEM, and HCE calls.
 */
static id
nfcd_build_hwmanager_interface(void)
{
	Class clsIface = NSClassFromString(@"NSXPCInterface");
	Protocol *pHW = objc_getProtocol("NFHardwareManagerInterface");
	if (clsIface == nil || pHW == NULL) {
		return nil;
	}
	id iface = [clsIface interfaceWithProtocol:pHW];
	if (iface == nil) {
		return nil;
	}

	NSSet *plistClasses = [NSSet setWithObjects:
	    [NSDictionary class], [NSMutableDictionary class],
	    [NSArray class], [NSMutableArray class],
	    [NSString class], [NSMutableString class],
	    [NSNumber class], [NSData class], [NSMutableData class],
	    [NSUUID class], [NSDate class], nil];
	[iface setClasses:plistClasses forSelector:@selector(stateInfoWithCompletion:) argumentIndex:0 ofReply:YES];
	[iface setClasses:plistClasses forSelector:@selector(rfSettingsWithCompletion:) argumentIndex:0 ofReply:YES];
	[iface setClasses:plistClasses forSelector:@selector(updateBackgroundTagReading:params:completion:) argumentIndex:1 ofReply:NO];
	[iface setClasses:plistClasses forSelector:@selector(queueReaderSessionInternal:sessionAttribute:completion:) argumentIndex:1 ofReply:NO];
	if (g_clsNFHardwareControllerInfo != nil) {
		[iface setClasses:[NSSet setWithObject:g_clsNFHardwareControllerInfo]
		      forSelector:@selector(controllerInfoWithCompletion:)
		    argumentIndex:0
		          ofReply:YES];
	}
	[iface setClasses:[NSSet setWithObject:[NSArray class]]
	      forSelector:@selector(secureElementsWithCompletion:)
	    argumentIndex:0
	          ofReply:YES];

	Protocol *pHWCb = objc_getProtocol("NFHardwareManagerCallbacks");
	if (pHWCb != NULL) {
		[iface setInterface:[clsIface interfaceWithProtocol:pHWCb]
		        forSelector:@selector(registerForCallbacks:withUUID:completion:)
		      argumentIndex:0
		            ofReply:NO];
	}

	/* Reader session callback + proxy interfaces (with NFTagInternal & NFNdefMessageInternal whitelisted) */
	Protocol *pRdrIntCb = objc_getProtocol("NFReaderSessionInternalCallbacks");
	if (pRdrIntCb == NULL) {
		pRdrIntCb = objc_getProtocol("NFReaderSessionCallbacks");
	}
	if (pRdrIntCb != NULL) {
		id cbIface = [clsIface interfaceWithProtocol:pRdrIntCb];
		if (g_clsNFTag != nil) {
			NSSet *tagSet = [NSSet setWithObjects:[NSArray class], g_clsNFTag, nil];
			[cbIface setClasses:tagSet
			        forSelector:@selector(didDetectTags:connectedTagIndex:)
			      argumentIndex:0
			            ofReply:NO];
			[cbIface setClasses:tagSet
			        forSelector:@selector(didDetectNDEFMessages:fromTags:connectedTagIndex:updateUICallback:)
			      argumentIndex:1
			            ofReply:NO];
		}
		if (g_clsNFNdefMessage != nil) {
			NSSet *ndefSet = [NSSet setWithObjects:[NSArray class], g_clsNFNdefMessage, nil];
			[cbIface setClasses:ndefSet
			        forSelector:@selector(didDetectNDEFMessages:fromTags:connectedTagIndex:updateUICallback:)
			      argumentIndex:0
			            ofReply:NO];
		}
		[iface setInterface:cbIface
		        forSelector:@selector(queueReaderSessionInternal:sessionAttribute:completion:)
		      argumentIndex:0
		            ofReply:NO];
	}

	Protocol *pRdrInt = objc_getProtocol("NFReaderSessionInternalInterface");
	id rdrProxyIface = (pRdrInt != NULL) ? [clsIface interfaceWithProtocol:pRdrInt] : nil;
	if (rdrProxyIface != nil && g_clsNFReaderSessionIface != nil &&
	    [g_clsNFReaderSessionIface respondsToSelector:@selector(_configureInterface:)]) {
		[g_clsNFReaderSessionIface _configureInterface:rdrProxyIface];
	} else if (rdrProxyIface == nil && g_clsNFReaderSessionIface != nil) {
		rdrProxyIface = [g_clsNFReaderSessionIface interface];
	}
	if (rdrProxyIface != nil) {
		[iface setInterface:rdrProxyIface
		        forSelector:@selector(queueReaderSessionInternal:sessionAttribute:completion:)
		      argumentIndex:0
		            ofReply:YES];
	}

	/* Wire callback interfaces for blocked session queues so XPC rejects cleanly without dropping connection */
	static const struct {
		const char *selName;
		const char *cbProto;
	} blockedQueues[] = {
		{ "queueContactlessPaymentSession:sessionAttribute:completion:",           "NFContactlessPaymentSessionCallbacks" },
		{ "queueLoyaltyAndPaymentSession:sessionAttribute:completion:",            "NFContactlessPaymentSessionCallbacks" },
		{ "queueContactlessSession:sessionAttribute:completion:",                  "NFContactlessSessionCallbacks" },
		{ "queueFieldDetectSession:sessionAttribute:completion:",                  "NFFieldDetectSessionCallbacks" },
		{ "queueHostEmulationSession:sessionAttribute:completion:",                "NFHostEmulationSessionCallbacks" },
		{ "queueSecureElementAndHostEmulationSession:sessionAttribute:completion:","NFSecureElementAndHostCardEmulationSessionCallbacks" },
		{ "queueSecureElementManagerSession:sessionAttribute:completion:",         "NFSecureElementManagerSessionCallbacks" },
		{ "queueSecureElementReaderSession:sessionAttribute:completion:",          "NFSecureElementReaderSessionCallbacks" },
		{ "queueSecureElementLoggingSession:sessionAttribute:completion:",         "NFSecureElementLoggingSessionCallbacks" },
		{ "queueECommercePaymentSession:sessionAttribute:completion:",             "NFECommercePaymentSessionCallbacks" },
		{ "queuePeerPaymentSession:sessionAttribute:completion:",                  "NFPeerPaymentSessionCallbacks" },
		{ "queueCardMigrationPaymentSession:sessionAttribute:completion:",         "NFCardMigrationPaymentSessionCallbacks" },
		{ "queueCredentialSession:sessionAttribute:completion:",                   "NFCredentialSessionCallbackInterface" },
		{ "queueUnifiedAccessSession:sessionAttribute:completion:",                "NFUnifiedAccessSessionCallbacksInterface" },
		{ "queueSeshatSession:sessionAttribute:completion:",                       "NFSeshatSessionCallbacks" },
		{ "queueTrustSession:sessionAttribute:completion:",                        "NFTrustSessionCallbacks" },
		{ "queueLPEMConfigSession:sessionAttribute:completion:",                   "NFLPEMConfigSessionCallbacks" },
		{ "queueInternalConfigurationSession:sessionAttribute:completion:",        "NFInternalConfigurationSessionCallbacks" },
		{ "queueNdefTagSession:sessionAttribute:data:completion:",                 "NFNdefTagSessionCallbacks" },
	};
	for (size_t i = 0; i < sizeof(blockedQueues) / sizeof(blockedQueues[0]); i++) {
		SEL s = sel_registerName(blockedQueues[i].selName);
		Protocol *p = objc_getProtocol(blockedQueues[i].cbProto);
		if (p == NULL) {
			p = objc_getProtocol("NFSessionCallbackInterface");
		}
		if (p != NULL) {
			[iface setInterface:[clsIface interfaceWithProtocol:p]
			        forSelector:s
			      argumentIndex:0
			            ofReply:NO];
		}
	}
	return iface;
}

static void
nfcd_reject_hwmanager_session(const char *name, void (^completion)(id, BOOL, NSError *))
{
	nfcd_log("BLOCKED hwmanager %s", name);
	if (completion) {
		completion(nil, NO, nfcd_error(1, @"SE/Apple Pay/HCE unsupported on haotian"));
	}
}

@interface HKNFCHWManagerServer : NSObject {
	id _hwInterface;
}
@end

@implementation HKNFCHWManagerServer

- (instancetype)init
{
	self = [super init];
	if (self) {
		_hwInterface = nfcd_build_hwmanager_interface();
	}
	return self;
}

- (BOOL)listener:(id)listener shouldAcceptNewConnection:(id)conn
{
	(void)listener;
	if (_hwInterface != nil) {
		[conn setExportedInterface:_hwInterface];
	}
	[conn setExportedObject:self];
	pid_t pid = [conn processIdentifier];
	[conn setInvalidationHandler:^{
		nfcd_log("hwmanager client pid=%d invalidated", pid);
		dispatch_async(g_nfcQueue, ^{
			nfcd_stop_shared_reader_for_pid_locked(pid);
		});
	}];
	[conn setInterruptionHandler:^{
		nfcd_log("hwmanager client pid=%d interrupted", pid);
	}];
	[conn resume];
	nfcd_log("accepted hwmanager client pid=%d", pid);
	return YES;
}

/* ---- Read-only status / info queries (0.00 Hz / 0 mW, NEVER wakes ST54L) ---- */

- (oneway void)isHWSupportedWithCompletion:(void (^)(unsigned int))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	uint32_t st = hknfc_hw_support_state(present);
	nfcd_log("hwmanager isHWSupported dev=%d -> %u", present ? 1 : 0, st);
	if (completion) completion(st);
}

- (oneway void)waitForHWSupportedWithCompletion:(void (^)(unsigned int))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	uint32_t st = hknfc_hw_support_state(present);
	nfcd_log("hwmanager waitForHWSupported dev=%d -> %u", present ? 1 : 0, st);
	if (completion) completion(st);
}

- (oneway void)registerForCallbacks:(id)callbacks withUUID:(NSUUID *)uuid
                         completion:(void (^)(unsigned int))completion
{
	(void)callbacks; (void)uuid;
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	uint32_t st = hknfc_hw_support_state(present);
	nfcd_log("hwmanager registerForCallbacks -> %u", st);
	if (completion) completion(st);
}

- (oneway void)unregisterForCallbacks:(id)callbacks
{
	(void)callbacks;
}

- (oneway void)radioEnableStateWithCompletion:(void (^)(NSInteger, NSError *))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	int rstate = hknfc_hw_radio_state(present);
	if (completion) completion((NSInteger)rstate, nil);
}

- (oneway void)enableRadio:(BOOL)radio completion:(void (^)(NSError *))completion
{
	(void)radio;
	if (completion) completion(nil);
}

- (oneway void)areSessionsAllowedWithCompletion:(void (^)(BOOL, NSError *))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	if (completion) completion(present ? YES : NO, nil);
}

- (oneway void)controllerInfoWithCompletion:(void (^)(id, NSError *))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	NSDictionary *dict = @{
		@"siliconVersion":        @(0x20u),
		@"siliconName":           @(0x54u),
		@"ROMVersion":            @(0x20u),
		@"firmwareVersion":       @(0x20u),
		@"firmwareRevision":      @(0x01u),
		@"middlewareVersion":     @(0x20u),
		@"hasAntenna":            @(present),
		@"hasMFW":                @NO,
		@"hasHLMSupport":         @NO,
		@"hasLPEMSupport":        @NO,
		@"hasSEPoweredInOFF":     @NO,
		@"hasCarKeySupport":      @NO,
		@"hasReaderModeSupport":  @(present),
		@"poweredRunDuringSleep": @NO,
	};
	id info = (g_clsNFHardwareControllerInfo != nil)
	    ? [[g_clsNFHardwareControllerInfo alloc] initWithDictionary:dict]
	    : nil;
	nfcd_log("hwmanager controllerInfo -> present=%d info=%d", present ? 1 : 0, info != nil);
	if (completion) {
		completion(info, info != nil ? nil : nfcd_error(1, @"controllerInfo unavailable"));
	}
}

- (oneway void)stateInfoWithCompletion:(void (^)(NSDictionary *, NSError *))completion
{
	bool present = (access(RWNFC_DEV_PATH, F_OK) == 0);
	NSDictionary *st = @{
		@"hwSupport":       @(hknfc_hw_support_state(present)),
		@"radioEnabled":    @(present),
		@"readerOnly":      @YES,
		@"applePayBlocked": @YES,
	};
	if (completion) completion(st, nil);
}

- (oneway void)secureElementsWithCompletion:(void (^)(NSArray *, NSError *))completion
{
	/* Permanently expose ZERO Secure Elements (Apple Pay / SEP / Stockholm eSE blocked) */
	if (completion) completion(@[], nil);
}

- (oneway void)expressModesInfoWithOption:(unsigned int)option
                               completion:(void (^)(NSInteger, NSError *))completion
{
	(void)option;
	if (completion) completion(0, nil);
}

- (oneway void)getTemperatureWithCompletion:(void (^)(double, NSError *))completion
{
	if (completion) completion(25.0, nil);
}

- (oneway void)rfSettingsWithCompletion:(void (^)(NSDictionary *, NSError *))completion
{
	if (completion) completion(@{}, nil);
}

- (oneway void)preWarmWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

- (oneway void)actOnUserInitiatedSystemShutDown:(unsigned int)down
                                      completion:(void (^)(NSError *))completion
{
	(void)down;
	dispatch_async(g_nfcQueue, ^{
		if (g_activeSession != nil) {
			[(HKNFCReaderSessionProxy *)g_activeSession shutdownSession];
			g_activeSession = nil;
		}
		if (completion) completion(nil);
	});
}

- (oneway void)updateBackgroundTagReading:(unsigned int)reading
                                   params:(NSDictionary *)params
                               completion:(void (^)(NSError *, unsigned int))completion
{
	(void)reading; (void)params;
	/* Keep background passive polling OFF (0.00 Hz / 0 mW idle); explicit reader sessions wake RF */
	if (completion) completion(nil, 0u);
}

- (oneway void)currentInMetroStatus:(void (^)(BOOL, NSError *))completion
{
	if (completion) completion(NO, nil);
}

/* ---- Allowed Reader Session (Control Center NFC Tag Reader / Shortcuts / NearField reader) ---- */

- (oneway void)queueReaderSessionInternal:(id)callbacks
                         sessionAttribute:(NSDictionary *)attr
                               completion:(void (^)(id, BOOL, NSError *))completion
{
	if (!hknfc_hwmanager_session_allowed("queueReaderSessionInternal:sessionAttribute:completion:")) {
		if (completion) completion(nil, NO, nfcd_error(1, @"Reader session blocked"));
		return;
	}
	BOOL showUI = NO;
	if (attr != nil && [attr isKindOfClass:[NSDictionary class]]) {
		id v = attr[@"session.show.corenfc.ui"];
		if ([v respondsToSelector:@selector(boolValue)]) {
			showUI = [v boolValue];
		}
	}
	pid_t ownerPid = nfcd_current_client_pid();
	dispatch_async(g_nfcQueue, ^{
		HKNFCReaderSessionProxy *proxy = nfcd_start_shared_reader_locked(
		    callbacks, NO, ownerPid, showUI, nil);
		nfcd_log("hwmanager queued NearField reader session pid=%d showUI=%d",
		    ownerPid, showUI ? 1 : 0);
		if (completion) {
			completion(proxy, YES, nil);
		}
		dispatch_async(g_nfcQueue, ^{
			if ([callbacks respondsToSelector:@selector(didStartSession:)]) {
				[callbacks didStartSession:nil];
			}
		});
	});
}

/* ---- Permanently Blocked SE / Apple Pay / Express / HCE / CarKey / LPEM Methods ---- */

#define HKNFC_BLOCK_SESSION(selPrefix) \
- (oneway void)selPrefix:(id)session sessionAttribute:(id)attr completion:(void (^)(id, BOOL, NSError *))completion \
{ (void)session; (void)attr; nfcd_reject_hwmanager_session(#selPrefix, completion); }

HKNFC_BLOCK_SESSION(queueContactlessPaymentSession)
HKNFC_BLOCK_SESSION(queueLoyaltyAndPaymentSession)
HKNFC_BLOCK_SESSION(queueContactlessSession)
HKNFC_BLOCK_SESSION(queueFieldDetectSession)
HKNFC_BLOCK_SESSION(queueHostEmulationSession)
HKNFC_BLOCK_SESSION(queueSecureElementAndHostEmulationSession)
HKNFC_BLOCK_SESSION(queueSecureElementManagerSession)
HKNFC_BLOCK_SESSION(queueSecureElementReaderSession)
HKNFC_BLOCK_SESSION(queueSecureElementLoggingSession)
HKNFC_BLOCK_SESSION(queueSecureTransactionServicesSession)
HKNFC_BLOCK_SESSION(queueSecureTransactionServicesHybridSession)
HKNFC_BLOCK_SESSION(queueECommercePaymentSession)
HKNFC_BLOCK_SESSION(queuePeerPaymentSession)
HKNFC_BLOCK_SESSION(queueCardMigrationPaymentSession)
HKNFC_BLOCK_SESSION(queueCredentialSession)
HKNFC_BLOCK_SESSION(queueUnifiedAccessSession)
HKNFC_BLOCK_SESSION(queueSeshatSession)
HKNFC_BLOCK_SESSION(queueTrustSession)
HKNFC_BLOCK_SESSION(queueLPEMConfigSession)
HKNFC_BLOCK_SESSION(queueInternalConfigurationSession)
#undef HKNFC_BLOCK_SESSION

- (oneway void)queueNdefTagSession:(id)session sessionAttribute:(id)attr data:(id)data
                         completion:(void (^)(id, BOOL, NSError *))completion
{
	(void)session; (void)attr; (void)data;
	nfcd_reject_hwmanager_session("queueNdefTagSession", completion);
}

- (oneway void)cachedEmbeddedSecureElementSerialNumber:(void (^)(NSData *, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"No eSE on haotian"));
}

- (oneway void)checkExpressPassCompatibility:(id)compat callback:(void (^)(BOOL, NSError *))cb
{
	(void)compat;
	if (cb) cb(NO, nfcd_error(1, @"Express Pass unsupported"));
}

- (oneway void)checkExpressPassCompatibilityDeprecated:(id)compat callback:(void (^)(BOOL, NSError *))cb
{
	(void)compat;
	if (cb) cb(NO, nfcd_error(1, @"Express Pass unsupported"));
}

- (oneway void)requestAssertion:(id)assertion waitOnComplete:(BOOL)wait
                     completion:(void (^)(id, NSError *))completion
{
	(void)assertion; (void)wait;
	if (completion) completion(nil, nfcd_error(1, @"NFC assertions unsupported"));
}

- (oneway void)releaseAssertion:(id)assertion waitOnComplete:(BOOL)wait
                     completion:(void (^)(NSError *))completion
{
	(void)assertion; (void)wait;
	if (completion) completion(nil);
}

- (oneway void)openSinglePollExpressModeAssertion:(double)assertion
                                       completion:(void (^)(NSError *))completion
{
	(void)assertion;
	if (completion) completion(nfcd_error(1, @"Express Mode unsupported"));
}

- (oneway void)cancelSinglePollExpressModeAssertionWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

- (oneway void)enableLPEMFeature:(unsigned long long)feat completion:(void (^)(NSError *))completion
{
	(void)feat;
	if (completion) completion(nfcd_error(1, @"LPEM unsupported"));
}

- (oneway void)disableLPEMFeature:(unsigned long long)feat completion:(void (^)(NSError *))completion
{
	(void)feat;
	if (completion) completion(nil);
}

- (oneway void)setFieldDetectEnabled:(BOOL)enabled completion:(void (^)(NSError *))completion
{
	(void)enabled;
	if (completion) completion(nfcd_error(1, @"FieldDetect unsupported"));
}

- (oneway void)configureReaderModeRFForTransitPartner:(BOOL)partner
                                       transitPartner:(unsigned int)tid
                                           completion:(void (^)(NSError *))completion
{
	(void)partner; (void)tid;
	if (completion) completion(nfcd_error(1, @"Transit RF unsupported"));
}

- (oneway void)getPowerCountersWithCompletion:(void (^)(NSDictionary *, NSError *))completion
{
	if (completion) completion(@{}, nil);
}

- (oneway void)getDieIDWithCompletion:(void (^)(NSData *, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"DieID unavailable"));
}

- (oneway void)getFlashWriteCountersWithCompletion:(void (^)(NSDictionary *, NSError *))completion
{
	if (completion) completion(@{}, nil);
}

- (oneway void)getHostCardEmulationLogWithCompletion:(void (^)(NSArray *, NSError *))completion
{
	if (completion) completion(@[], nil);
}

- (oneway void)getLPEMFTALoggingWithCompletion:(void (^)(NSData *, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"LPEM unsupported"));
}

- (oneway void)getUniqueFDRKeyWithCompletion:(void (^)(NSData *, NSError *))completion
{
	if (completion) completion(nil, nfcd_error(1, @"FDR unavailable"));
}

- (oneway void)headlessFactoryModeWithCompletion:(void (^)(BOOL, NSError *))completion
{
	if (completion) completion(NO, nil);
}

- (oneway void)configureHeadlessFactoryMode:(BOOL)mode completion:(void (^)(NSError *))completion
{
	(void)mode;
	if (completion) completion(nfcd_error(1, @"Headless factory unsupported"));
}

- (oneway void)disableHeadlessMiniNVWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

- (oneway void)dumpLPMDebugLogWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nil);
}

- (oneway void)enableHeadlessTestMode:(unsigned short)mode completion:(void (^)(NSError *))completion
{
	(void)mode;
	if (completion) completion(nfcd_error(1, @"Headless test unsupported"));
}

- (oneway void)postPaymentTagReaderDeveloperPresentmentReportsWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nfcd_error(1, @"PaymentTagReader blocked"));
}

- (oneway void)pushSignedRF:(NSData *)rf completion:(void (^)(NSError *))completion
{
	(void)rf;
	if (completion) completion(nfcd_error(1, @"pushSignedRF unsupported"));
}

- (oneway void)setAntiRelayRID:(NSData *)rid completion:(void (^)(NSError *))completion
{
	(void)rid;
	if (completion) completion(nfcd_error(1, @"AntiRelay unsupported"));
}

- (oneway void)setChipscope:(BOOL)chipscope completion:(void (^)(NSError *))completion
{
	(void)chipscope;
	if (completion) completion(nfcd_error(1, @"Chipscope unsupported"));
}

- (oneway void)toggleGPIO:(unsigned short)gpio completion:(void (^)(NSError *))completion
{
	(void)gpio;
	if (completion) completion(nfcd_error(1, @"toggleGPIO unsupported"));
}

- (oneway void)triggerCoreDumpWithCompletion:(void (^)(NSError *))completion
{
	if (completion) completion(nfcd_error(1, @"triggerCoreDump unsupported"));
}

- (oneway void)triggerCrash:(unsigned short)crash completion:(void (^)(NSError *))completion
{
	(void)crash;
	if (completion) completion(nfcd_error(1, @"triggerCrash unsupported"));
}

- (oneway void)triggerDelayedWake:(unsigned char)wake completion:(void (^)(NSError *))completion
{
	(void)wake;
	if (completion) completion(nfcd_error(1, @"triggerDelayedWake unsupported"));
}

@end

int
main(int argc, char **argv)
{
	(void)argc; (void)argv;
	@autoreleasepool {
		g_nfcQueue = dispatch_queue_create("com.hakios.nfcd.serial", DISPATCH_QUEUE_SERIAL);
		nfcd_load_frameworks();
		/*
		 * Attach runtime protocols from libnfshared, CoreNFC & NearField so:
		 *   - -[NFTagInternal initWithNFTag:] copies NFTagA/B/F properties (checks conformsToProtocol:)
		 *   - NSXPCConnection validates HKNFCServer, HKNFCHWManagerServer & HKNFCReaderSessionProxy
		 */
		nfcd_attach_proto([HKNFTagSource class], "NFTag");
		nfcd_attach_proto([HKNFTagSource class], "NFTagA");
		nfcd_attach_proto([HKNFTagSource class], "NFTagB");
		nfcd_attach_proto([HKNFTagSource class], "NFTagF");
		nfcd_attach_proto([HKNFCServer class], "NFCHardwareManagerInterface");
		nfcd_attach_proto([HKNFCHWManagerServer class], "NFHardwareManagerInterface");
		nfcd_attach_proto([HKNFCReaderSessionProxy class], "NFReaderSessionInterface");
		nfcd_attach_proto([HKNFCReaderSessionProxy class], "NFReaderSessionInternalInterface");
		nfcd_attach_proto([HKNFCReaderSessionProxy class], "NFSessionInterface");

		Class clsListener = NSClassFromString(@"NSXPCListener");
		if (clsListener == nil) {
			nfcd_log("FATAL: NSXPCListener class unavailable");
			return 1;
		}
		HKNFCServer *corenfcServer = [HKNFCServer new];
		id corenfcListener = [[clsListener alloc] initWithMachServiceName:@"com.apple.nfcd.service.corenfc"];
		((void (*)(id, SEL, id))objc_msgSend)(corenfcListener, @selector(setDelegate:), corenfcServer);
		[corenfcListener resume];

		HKNFCHWManagerServer *hwServer = [HKNFCHWManagerServer new];
		id hwListener = [[clsListener alloc] initWithMachServiceName:@"com.apple.nfcd.hwmanager"];
		((void (*)(id, SEL, id))objc_msgSend)(hwListener, @selector(setDelegate:), hwServer);
		[hwListener resume];

		nfcd_log("listening on com.apple.nfcd.service.corenfc + com.apple.nfcd.hwmanager (standby 0.00 Hz, Apple Pay/eSE/HCE blocked)");
		dispatch_main();
	}
	return 0;
}
