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

	nfcd_log("frameworks loaded: hwIface=%d rdrIface=%d tagCls=%s ndefCls=%s cfg=%d",
	    g_clsNFCHWManagerIface != nil, g_clsNFReaderSessionIface != nil,
	    g_clsNFTag ? class_getName(g_clsNFTag) : "nil",
	    g_clsNFNdefMessage ? class_getName(g_clsNFNdefMessage) : "nil",
	    g_clsNFReaderSessionConfig != nil);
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
+ (id)interface;
+ (NSString *)sessionTypeString:(NSUInteger)sessionType;
- (NSUInteger)sessionType;
- (instancetype)initWithNFTag:(id)tag;
- (instancetype)initWithData:(NSData *)data;
- (NSData *)asData;
- (void)didStartSession:(NSError *)error;
- (void)didDetectTags:(NSArray *)tags connectedTagIndex:(NSUInteger)idx;
- (void)didDetectNDEFMessages:(NSArray *)msgs fromTags:(NSArray *)tags
            connectedTagIndex:(NSUInteger)idx updateUICallback:(void (^)(void))cb;
- (void)didTerminate:(NSError *)error;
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

/* CoreNFC reader session proxy exported over NSXPCConnection */
@interface HKNFCReaderSessionProxy : NSObject {
	dispatch_queue_t _q;
	dispatch_source_t _pollTimer;
	int _fd;
	BOOL _active;
	BOOL _polling;
	BOOL _isNdefSession;
	uint32_t _lastSeq;
	struct rwnfc_tag_info_u _curTag;
	struct rwnfc_bridge_ctx _bctx;
	id _callbacks;
	id _curNFTag;
	NSData *_curNdefBytes;
}
- (instancetype)initWithQueue:(dispatch_queue_t)queue
                    callbacks:(id)callbacks
                isNdefSession:(BOOL)isNdef;
- (void)shutdownSession;
@end

@implementation HKNFCReaderSessionProxy

- (instancetype)initWithQueue:(dispatch_queue_t)queue
                    callbacks:(id)callbacks
                isNdefSession:(BOOL)isNdef
{
	self = [super init];
	if (self) {
		_q = queue;
		_fd = -1;
		_active = YES;
		_polling = NO;
		_isNdefSession = isNdef;
		_callbacks = callbacks;
		memset(&_curTag, 0, sizeof(_curTag));
		memset(&_bctx, 0, sizeof(_bctx));
	}
	return self;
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
		nfcd_log("polling started (13.56 MHz RF active)");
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
	(void)text;
	if (completion) completion(nil);
}

- (oneway void)updateSharingUIStateOnInvalidation:(NSInteger)state completion:(void (^)(NSError *))completion
{
	(void)state;
	if (completion) completion(nil);
}

@end

/* Mach service listener for com.apple.nfcd.service.corenfc */
@interface HKNFCServer : NSObject {
	dispatch_queue_t _q;
	HKNFCReaderSessionProxy *_currentSession;
}
@end

@implementation HKNFCServer

- (instancetype)init
{
	self = [super init];
	if (self) {
		_q = dispatch_queue_create("com.hakios.nfcd.serial", DISPATCH_QUEUE_SERIAL);
	}
	return self;
}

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
	__weak HKNFCServer *weakSelf = self;
	pid_t pid = [conn processIdentifier];
	[conn setInvalidationHandler:^{
		nfcd_log("client pid=%d invalidated", pid);
		HKNFCServer *strongSelf = weakSelf;
		if (strongSelf != nil) {
			dispatch_async(strongSelf->_q, ^{
				[strongSelf->_currentSession shutdownSession];
				strongSelf->_currentSession = nil;
			});
		}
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
	dispatch_async(_q, ^{
		if (self->_currentSession != nil) {
			[self->_currentSession shutdownSession];
			self->_currentSession = nil;
		}
		HKNFCReaderSessionProxy *proxy = [[HKNFCReaderSessionProxy alloc] initWithQueue:self->_q
		                                                                     callbacks:callbacks
		                                                                 isNdefSession:isNdef];
		self->_currentSession = proxy;
		nfcd_log("queued CoreNFC reader session type=%s", cstr);
		if (completion) {
			completion(proxy, NO, nil);
		}
		dispatch_async(self->_q, ^{
			if ([callbacks respondsToSelector:@selector(didStartSession:)]) {
				[callbacks didStartSession:nil];
			}
		});
	});
}

@end

int
main(int argc, char **argv)
{
	(void)argc; (void)argv;
	@autoreleasepool {
		nfcd_load_frameworks();
		/*
		 * Attach runtime protocols from libnfshared & CoreNFC so:
		 *   - -[NFTagInternal initWithNFTag:] copies NFTagA/B/F properties (checks conformsToProtocol:)
		 *   - NSXPCConnection validates HKNFCServer & HKNFCReaderSessionProxy proxies cleanly
		 */
		nfcd_attach_proto([HKNFTagSource class], "NFTag");
		nfcd_attach_proto([HKNFTagSource class], "NFTagA");
		nfcd_attach_proto([HKNFTagSource class], "NFTagB");
		nfcd_attach_proto([HKNFTagSource class], "NFTagF");
		nfcd_attach_proto([HKNFCServer class], "NFCHardwareManagerInterface");
		nfcd_attach_proto([HKNFCReaderSessionProxy class], "NFReaderSessionInterface");
		nfcd_attach_proto([HKNFCReaderSessionProxy class], "NFSessionInterface");

		Class clsListener = NSClassFromString(@"NSXPCListener");
		if (clsListener == nil) {
			nfcd_log("FATAL: NSXPCListener class unavailable");
			return 1;
		}
		HKNFCServer *server = [HKNFCServer new];
		id listener = [[clsListener alloc] initWithMachServiceName:@"com.apple.nfcd.service.corenfc"];
		((void (*)(id, SEL, id))objc_msgSend)(listener, @selector(setDelegate:), server);
		[listener resume];
		nfcd_log("listening on com.apple.nfcd.service.corenfc (standby 0.00 Hz, Apple Pay/EMV blocked)");
		dispatch_main();
	}
	return 0;
}
