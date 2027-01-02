/*
 * libhakios-sms.dylib: text messages (SMS) for iOS from the phone's own modem.
 *
 * Ported for Xiaomi 15 Pro (haotian, SM8750 / iOS 26 23G90) from ios-hyper's
 * components/sms/inject_sms.m (melvincarroz/ios-hyper), whose kernel side is
 * drivers/board/modem_sm8750.c's QMI WMS client: /dev/hakios-sms.
 *
 *   - read:  "R <unix time> <TPDU in hex>\n" (GSM 03.40 SMS-DELIVER, no SMSC address),
 *            read every 2 s by imagent; decoded (sender, time, GSM 7-bit / UCS-2,
 *            concatenated parts) and handed to the SMS service session as received.
 *   - write: "S <TPDU in hex>\n" (SMS-SUBMIT without SMSC address) sends through the
 *            modem's WMS Raw Send (0x20); the session is told once the network answered.
 *   - injected into imagent, MessagesBlastDoorService, UnknownSendersBlastDoorService and
 *     MobileSMS by etc/inject.conf. The kernel's mini sandbox answers BlastDoor's
 *     "am I sandboxed?" question itself (sandbox_blastdoor=1, default on), so no hook here.
 *
 * Lines on /dev/console: "hakios-sms: ...". Only when modem_sm8750=1 (and not
 * modem_sms_off=1). Numbers and message text are never logged.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdarg.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

@interface NSObject (HKSMSPrivate)
+ (id)sharedAccountController;
- (id)anySessionForServiceName:(NSString *)name;
@end

static void
say(const char *format, ...)
{
	static int said;
	char line[1000];
	int n = snprintf(line, sizeof(line), "hakios-sms: %s[%d]: ", getprogname(), getpid());
	va_list ap;

	if (said++ > 400) {
		return;
	}
	va_start(ap, format);
	n += vsnprintf(line + n, sizeof(line) - (size_t)n, format, ap);
	va_end(ap);
	if (n > (int)sizeof(line) - 2) {
		n = sizeof(line) - 2;
	}
	line[n++] = '\n';
	int fd = open("/dev/console", O_WRONLY | O_NOCTTY | O_NONBLOCK);
	if (fd >= 0) {
		write(fd, line, (size_t)n);
		close(fd);
	}
}

/* an object-returning getter of a private class, nil if it has none */
static id
get(id object, const char *name)
{
	SEL sel = sel_registerName(name);

	return [object respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(object, sel) : nil;
}

static id
sms_session(void)
{
	Class controller = objc_getClass("IMDAccountController");

	return controller ? [[controller sharedAccountController] anySessionForServiceName:@"SMS"] : nil;
}

/* ---- GSM 03.40 ---------------------------------------------------------------------------------------------------- */

static NSString *const gsm7_basic = @"@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\x1bÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?"
    "¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà";

static unichar
gsm7_ext(unsigned c)
{
	switch (c) {
	case 0x0a: return '\f';
	case 0x14: return '^';
	case 0x28: return '{';
	case 0x29: return '}';
	case 0x2f: return '\\';
	case 0x3c: return '[';
	case 0x3d: return '~';
	case 0x3e: return ']';
	case 0x40: return '|';
	case 0x65: return 0x20ac;      /* € */
	}
	return '?';
}

/* count septets from data, the first one skip_bits into it */
static NSString *
gsm7(const uint8_t *data, size_t size, unsigned count, unsigned skip_bits)
{
	NSMutableString *out = [NSMutableString string];
	BOOL escape = NO;

	for (unsigned i = 0; i < count; i++) {
		unsigned bit = skip_bits + 7 * i, byte = bit / 8, shift = bit % 8;
		unsigned v;

		if (byte >= size) {
			break;
		}
		v = data[byte] >> shift;
		if (shift > 1 && byte + 1 < size) {
			v |= (unsigned)data[byte + 1] << (8 - shift);
		}
		v &= 0x7f;
		if (escape) {
			unichar u = gsm7_ext(v);
			[out appendString:[NSString stringWithCharacters:&u length:1]];
			escape = NO;
		} else if (v == 0x1b) {
			escape = YES;
		} else if (v < gsm7_basic.length) {
			unichar u = [gsm7_basic characterAtIndex:v];
			[out appendString:[NSString stringWithCharacters:&u length:1]];
		}
	}
	return out;
}

static NSString *
semi_octets(const uint8_t *data, size_t bytes, unsigned digits)
{
	NSMutableString *s = [NSMutableString string];

	for (size_t i = 0; i < bytes && s.length < digits; i++) {
		unsigned lo = data[i] & 15, hi = data[i] >> 4;

		if (lo < 10) [s appendFormat:@"%u", lo];
		if (s.length < digits && hi < 10) [s appendFormat:@"%u", hi];
	}
	return s;
}

static unsigned
bcd(uint8_t b)
{
	return (b & 15) * 10 + (b >> 4);
}

@interface HKSMS : NSObject
@property (copy) NSString *sender, *text;
@property (strong) NSDate *date;
@property BOOL alphanumeric;
@property unsigned ref, part, parts;
@end
@implementation HKSMS
@end

static HKSMS *
decode(NSData *pdu_data)
{
	const uint8_t *p = pdu_data.bytes;
	size_t size = pdu_data.length, at = 0;
	HKSMS *m = [HKSMS new];

	if (size < 13) return nil;
	uint8_t first = p[at++];
	if ((first & 3) != 0) return nil;              /* SMS-DELIVER only */
	unsigned digits = p[at], ton = p[at + 1], bytes = (digits + 1) / 2;
	if (at + 2 + bytes > size) return nil;
	if (((ton >> 4) & 7) == 5) {
		m.sender = gsm7(p + at + 2, bytes, digits * 4 / 7, 0);
		m.alphanumeric = YES;
	} else {
		m.sender = [(((ton >> 4) & 7) == 1 ? @"+" : @"") stringByAppendingString:semi_octets(p + at + 2, bytes, digits)];
	}
	at += 2 + bytes;
	if (at + 2 + 7 + 1 > size) return nil;
	uint8_t dcs = p[at + 1];
	const uint8_t *ts = p + at + 2;
	{
		NSDateComponents *c = [NSDateComponents new];
		int quarters = (int)bcd(ts[6] & 0xf7);

		c.year = 2000 + bcd(ts[0]); c.month = bcd(ts[1]); c.day = bcd(ts[2]);
		c.hour = bcd(ts[3]); c.minute = bcd(ts[4]); c.second = bcd(ts[5]);
		c.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:(ts[6] & 8 ? -1 : 1) * quarters * 15 * 60];
		m.date = [[NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian] dateFromComponents:c] ?: [NSDate date];
	}
	at += 9;
	unsigned udl = p[at++];
	const uint8_t *ud = p + at;
	size_t ud_size = size - at;
	unsigned header = 0;
	if ((first & 0x40) && ud_size > 0) {
		header = ud[0] + 1u;
		for (unsigned i = 1; i + 1 < header && i + 1 < ud_size;) {
			unsigned iei = ud[i], n = ud[i + 1];

			if (iei == 0 && n == 3 && i + 4 < ud_size) {
				m.ref = ud[i + 2]; m.parts = ud[i + 3]; m.part = ud[i + 4];
			} else if (iei == 8 && n == 4 && i + 5 < ud_size) {
				m.ref = (unsigned)ud[i + 2] << 8 | ud[i + 3]; m.parts = ud[i + 4]; m.part = ud[i + 5];
			}
			i += 2 + n;
		}
	}
	unsigned alphabet = (dcs & 0xc0) == 0 || (dcs & 0xc0) == 0x40 ? (dcs >> 2) & 3 : ((dcs & 0xf0) == 0xf0 ? (dcs >> 2) & 1 : 0);
	if (alphabet == 0) {
		unsigned skip = header ? (header * 8 + 6) / 7 : 0;      /* septets the header takes */
		m.text = gsm7(ud, ud_size, udl > skip ? udl - skip : 0, skip * 7);
	} else if (alphabet == 2) {
		size_t end = MIN((size_t)udl, ud_size);
		m.text = end > header ? [[NSString alloc] initWithBytes:ud + header length:(end - header) & ~1u
		    encoding:NSUTF16BigEndianStringEncoding] : @"";
	} else {
		m.text = @"(data message)";
	}
	return m;
}

/* the parts of long messages, kept until all are there */
static NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, HKSMS *> *> *pending;

static HKSMS *
assemble(HKSMS *m)
{
	if (m.parts <= 1) return m;
	NSString *key = [NSString stringWithFormat:@"%@/%u/%u", m.sender, m.ref, m.parts];
	NSMutableDictionary *have = pending[key] ?: (pending[key] = [NSMutableDictionary dictionary]);
	have[@(m.part)] = m;
	if (have.count < m.parts) return nil;
	NSMutableString *text = [NSMutableString string];
	for (unsigned i = 1; i <= m.parts; i++) {
		[text appendString:((HKSMS *)have[@(i)]).text ?: @""];
	}
	HKSMS *whole = have[@1] ?: m;
	whole.text = text;
	whole.parts = 1;
	[pending removeObjectForKey:key];
	return whole;
}

/* ---- receiving: to the SMS service ------------------------------------------------------------------------------- */

static unsigned next_id = 900000;

static NSString *
sms_iso_country_code(void)
{
	char mcc[16] = "";
	size_t n = sizeof(mcc) - 1;
	if (sysctlbyname("kern.hakios.cellular_mcc", mcc, &n, NULL, 0) == 0 && mcc[0] != '\0') {
		if (strncmp(mcc, "460", 3) == 0) return @"cn";
		if (strncmp(mcc, "466", 3) == 0) return @"tw";
		if (strncmp(mcc, "454", 3) == 0) return @"hk";
		if (strncmp(mcc, "455", 3) == 0) return @"mo";
		if (strncmp(mcc, "440", 3) == 0 || strncmp(mcc, "441", 3) == 0) return @"jp";
		if (strncmp(mcc, "450", 3) == 0) return @"kr";
		if (strncmp(mcc, "228", 3) == 0) return @"ch";
		if (strncmp(mcc, "234", 3) == 0 || strncmp(mcc, "235", 3) == 0) return @"gb";
		if (strncmp(mcc, "262", 3) == 0) return @"de";
		if (strncmp(mcc, "208", 3) == 0) return @"fr";
		if (strncmp(mcc, "310", 3) == 0 || strncmp(mcc, "311", 3) == 0 ||
		    strncmp(mcc, "312", 3) == 0 || strncmp(mcc, "313", 3) == 0 ||
		    strncmp(mcc, "316", 3) == 0) return @"us";
	}
	return @"cn";
}

static BOOL
sms_set_ctmessage_reply_enabled(id message, BOOL enabled)
{
	if (message == nil) {
		return NO;
	}
	Ivar iv = class_getInstanceVariable(object_getClass(message), "_replyEnabled");
	if (iv == NULL) {
		return NO;
	}
	const char *enc = ivar_getTypeEncoding(iv);
	if (enc == NULL || (enc[0] != 'B' && enc[0] != 'c' && enc[0] != 'C')) {
		return NO;
	}
	ptrdiff_t off = ivar_getOffset(iv);
	*((uint8_t *)((uint8_t *)(__bridge void *)message + off)) = enabled ? 1u : 0u;
	return YES;
}

static void
deliver(HKSMS *m)
{
	id session = sms_session();
	Class ctmessage = objc_getClass("CTMessage"), ctnumber = objc_getClass("CTPhoneNumber");
	SEL convert = sel_registerName("_convertCTMessageToDictionary:requiresUpload:");
	SEL process27 = sel_registerName("_processReceivedDictionary:storageContext:receivedViaRelay:withCompletionBlock:");
	SEL process16 = sel_registerName("_processReceivedDictionary:storageContext:withCompletionBlock:");
	BOOL has27 = [session respondsToSelector:process27], has16 = [session respondsToSelector:process16];

	if (session == nil || ctmessage == Nil || ctnumber == Nil || !(has27 || has16) || ![session respondsToSelector:convert]) {
		say("received (%lu characters)", (unsigned long)m.text.length);
		say("NOT DELIVERED: session %s (%s), CTMessage %s, CTPhoneNumber %s, receive %s", session ? "there" : "MISSING",
		    session ? class_getName(object_getClass(session)) : "-", ctmessage ? "there" : "MISSING", ctnumber ? "there" : "MISSING",
		    has27 ? "27" : has16 ? "16" : "MISSING");
		return;
	}
	@try {
		NSString *cc = sms_iso_country_code();
		id number = ((id (*)(id, SEL, id, id))objc_msgSend)(ctnumber, sel_registerName("phoneNumberWithDigits:countryCode:"), m.sender, cc);
		id message = ((id (*)(id, SEL, id))objc_msgSend)([ctmessage alloc], sel_registerName("initWithDate:"), m.date);
		BOOL can_reply = !m.alphanumeric;
		BOOL iv_ok = sms_set_ctmessage_reply_enabled(message, can_reply);
		BOOL ct_reply = [message respondsToSelector:sel_registerName("replyEnabled")] &&
		    ((BOOL (*)(id, SEL))objc_msgSend)(message, sel_registerName("replyEnabled"));

		say("received (%lu characters, alpha=%d, reply=%d/%d)",
		    (unsigned long)m.text.length, m.alphanumeric ? 1 : 0, iv_ok ? 1 : 0, ct_reply ? 1 : 0);
		if (m.alphanumeric) {
			((void (*)(id, SEL, BOOL))objc_msgSend)(number, sel_registerName("setIsShortCode:"), YES);
		}
		((void (*)(id, SEL, id))objc_msgSend)(message, sel_registerName("setSender:"), number);
		((void (*)(id, SEL, id))objc_msgSend)(message, sel_registerName("addText:"), m.text);
		((void (*)(id, SEL, unsigned))objc_msgSend)(message, sel_registerName("setMessageId:"), next_id++);
		bool upload = false;
		NSDictionary *dictionary = ((id (*)(id, SEL, id, bool *))objc_msgSend)(session, convert, message, &upload);
		if (dictionary == nil) {
			say("NOT DELIVERED: the session made no dictionary of it");
			return;
		}
		void *send_sym = dlsym(RTLD_DEFAULT, "IMDCTMessageDictionarySendEnabledKey");
		if (can_reply && send_sym != NULL) {
			CFStringRef send_key = *(CFStringRef const *)send_sym;
			if (send_key != NULL) {
				NSString *key = (__bridge NSString *)send_key;
				id cur = [dictionary objectForKey:key];
				if (![cur respondsToSelector:@selector(boolValue)] || ![cur boolValue]) {
					NSMutableDictionary *md = [dictionary mutableCopy];
					[md setObject:@YES forKey:key];
					dictionary = md;
				}
			}
		}
		unsigned handed = next_id - 1;
		void (^done)(void) = ^{ say("the SMS service is done with message %u", handed); };
		if (has27) {
			((void (*)(id, SEL, id, id, BOOL, id))objc_msgSend)(session, process27, dictionary, nil, NO, done);
		} else {
			((void (*)(id, SEL, id, id, id))objc_msgSend)(session, process16, dictionary, nil, done);
		}
		say("handed to %s as received", class_getName(object_getClass(session)));
	} @catch (NSException *e) {
		say("EXCEPTION %s: %s", e.name.UTF8String, e.reason.UTF8String);
	}
}

/* ---- sending: SMS-SUBMIT ----------------------------------------------------------------------------------------- */

/* the GSM 7-bit code of a character (basic table, or 0x1b + extension), -1 if it has none */
static int
gsm7_code(unichar u, BOOL *extended)
{
	static const unichar ext_chars[] = { '\f', '^', '{', '}', '\\', '[', '~', ']', '|', 0x20ac };
	static const unsigned ext_codes[] = { 0x0a, 0x14, 0x28, 0x29, 0x2f, 0x3c, 0x3d, 0x3e, 0x40, 0x65 };

	*extended = NO;
	for (unsigned i = 0; i < gsm7_basic.length; i++) {
		if ([gsm7_basic characterAtIndex:i] == u && i != 0x1b) return (int)i;
	}
	for (unsigned i = 0; i < sizeof(ext_chars) / sizeof(ext_chars[0]); i++) {
		if (ext_chars[i] == u) {
			*extended = YES;
			return (int)ext_codes[i];
		}
	}
	return -1;
}

/* septets (each 0..127) packed LSB first after `fill` bits of padding */
static NSData *
pack7(NSData *septets, unsigned fill)
{
	const uint8_t *s = septets.bytes;
	NSUInteger n = septets.length, bits = fill + 7 * n;
	NSMutableData *out = [NSMutableData dataWithLength:(bits + 7) / 8];
	uint8_t *o = out.mutableBytes;

	for (NSUInteger i = 0; i < n; i++) {
		NSUInteger bit = fill + 7 * i;

		o[bit / 8] |= (uint8_t)(s[i] << (bit % 8));
		if (bit % 8 > 1) {
			o[bit / 8 + 1] |= (uint8_t)(s[i] >> (8 - bit % 8));
		}
	}
	return out;
}

/*
 * the destination address field: digit count, type (0x91 international, 0x81 as dialled), semi-octets; nil if a text cannot be
 * sent to it (2026-11-25: a name, an e-mail address; its digits alone would be another number). Other marks are skipped.
 */
static NSData *
address_field(NSString *number)
{
	uint8_t digits[24];
	NSUInteger n = 0;
	BOOL international = NO;

	for (NSUInteger i = 0; i < number.length; i++) {
		unichar c = [number characterAtIndex:i];

		if (c == '+' && n == 0) {
			international = YES;
		} else if ((c >= '0' && c <= '9') || c == '*' || c == '#') {
			if (n == sizeof(digits)) return nil;
			digits[n++] = c == '*' ? 10 : c == '#' ? 11 : (uint8_t)(c - '0');
		} else if ((c | 32) >= 'a' && (c | 32) <= 'z') {
			return nil;
		} else if (c == '@' || c == ':' || c == ',' ||
		    (c > 127 && [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:c])) {
			return nil;
		}
	}
	const uint8_t *from = digits;
	if (!international && n > 4 && digits[0] == 0 && digits[1] == 0) {
		international = YES;
		from += 2;
		n -= 2;
	}
	if (n < 3 || n > 20) return nil;
	NSMutableData *a = [NSMutableData data];
	uint8_t head[2] = { (uint8_t)n, international ? 0x91 : 0x81 };
	[a appendBytes:head length:2];
	for (NSUInteger i = 0; i < n; i += 2) {
		uint8_t b = (uint8_t)((i + 1 < n ? from[i + 1] : 15) << 4 | from[i]);
		[a appendBytes:&b length:1];
	}
	return a;
}

/* the SMS-SUBMIT TPDUs (hex) for a text to a number: one, or several parts with a concatenation header */
static NSArray<NSString *> *
encode_submit(NSString *to, NSString *text)
{
	static uint8_t reference;
	static BOOL seeded;
	NSMutableData *septets = [NSMutableData data];
	BOOL gsm = YES;

	for (NSUInteger i = 0; i < text.length && gsm; i++) {
		BOOL ext;
		int code = gsm7_code([text characterAtIndex:i], &ext);

		if (code < 0) {
			gsm = NO;
			break;
		}
		if (ext) {
			uint8_t esc = 0x1b;
			[septets appendBytes:&esc length:1];
		}
		uint8_t c = (uint8_t)code;
		[septets appendBytes:&c length:1];
	}
	NSData *ucs2 = gsm ? nil : [text dataUsingEncoding:NSUTF16BigEndianStringEncoding];
	NSUInteger single = gsm ? 160 : 140, per_part = gsm ? 153 : 134;      /* septets, or UCS-2 bytes */
	NSUInteger total = gsm ? septets.length : ucs2.length;
	NSUInteger starts[256], parts = 0;
	NSData *address = address_field(to);
	NSMutableArray *out = [NSMutableArray array];

	if (address == nil || total == 0) return out;
	for (NSUInteger at = 0; at < total; parts++) {
		NSUInteger size = MIN(total <= single ? single : per_part, total - at);

		if (parts == 255) return out;
		if (at + size < total && gsm && ((const uint8_t *)septets.bytes)[at + size - 1] == 0x1b) {
			size--;         /* (an escape stays with its character) */
		} else if (at + size < total && !gsm && (((const uint8_t *)ucs2.bytes)[at + size - 2] & 0xfc) == 0xd8) {
			size -= 2;      /* (so do the halves of an emoji) */
		}
		starts[parts] = at;
		at += size;
	}
	starts[parts] = total;
	if (!seeded) {
		reference = (uint8_t)arc4random();      /* (not 1 after every start: a phone may still hold parts of an older "1") */
		seeded = YES;
	}
	reference++;
	for (NSUInteger p = 0; p < parts; p++) {
		NSUInteger from = starts[p], size = starts[p + 1] - from;
		NSMutableData *pdu = [NSMutableData data];
		uint8_t first = parts > 1 ? 0x41 : 0x01, mr = 0, pid = 0, dcs = gsm ? 0x00 : 0x08;

		if (p + 1 == parts) first |= 0x20;      /* (2026-11-25) a delivery report asked for, of the last part */
		[pdu appendBytes:&first length:1];
		[pdu appendBytes:&mr length:1];
		[pdu appendData:address];
		[pdu appendBytes:&pid length:1];
		[pdu appendBytes:&dcs length:1];
		uint8_t udh[6] = { 5, 0, 3, reference, (uint8_t)parts, (uint8_t)(p + 1) };
		if (gsm) {
			NSData *chunk = [septets subdataWithRange:NSMakeRange(from, size)];
			uint8_t udl = (uint8_t)(size + (parts > 1 ? 7 : 0));
			[pdu appendBytes:&udl length:1];
			if (parts > 1) [pdu appendBytes:udh length:6];
			[pdu appendData:pack7(chunk, parts > 1 ? 1 : 0)];
		} else {
			uint8_t udl = (uint8_t)(size + (parts > 1 ? 6 : 0));
			[pdu appendBytes:&udl length:1];
			if (parts > 1) [pdu appendBytes:udh length:6];
			[pdu appendData:[ucs2 subdataWithRange:NSMakeRange(from, size)]];
		}
		NSMutableString *hex = [NSMutableString string];
		for (NSUInteger i = 0; i < pdu.length; i++) [hex appendFormat:@"%02x", ((const uint8_t *)pdu.bytes)[i]];
		[out addObject:hex];
	}
	return out;
}

/* the kernel's counts of what the network took / refused (kern.hakios.sms_sent, sms_send_failed) */
static uint32_t
sms_count(const char *name)
{
	uint32_t value = 0;
	size_t size = sizeof(value);

	return sysctlbyname(name, &value, &size, NULL, 0) == 0 ? value : 0;
}

/*
 * a text to one number: its SMS-SUBMIT parts, each written to the kernel and waited for (2026-11-25: all at once, the modem had
 * several in hand, and one lost part is a text the other phone never shows). YES if the network took every one. A refused one,
 * or no answer in 4 minutes (the modem gives up after ~70 s, the kernel then tries once more), ends it.
 */
static BOOL
send_parts(NSArray<NSString *> *pdus)
{
	int fd = open("/dev/hakios-sms", O_WRONLY);
	NSUInteger went = 0;
	const char *why = "";

	if (fd < 0) {
		say("SEND: /dev/hakios-sms: %s", strerror(errno));
		return NO;
	}
	uint32_t slot = sms_count("kern.hakios.cellular_voice_slot");
	for (NSString *hex in pdus) {
		if ((slot != 1 && slot != 2) || sms_count("kern.hakios.cellular_sms_slot_applied") != slot) {
			why = "selected SMS line not confirmed";
			break;
		}
		uint32_t sent0 = sms_count("kern.hakios.sms_sent"), failed0 = sms_count("kern.hakios.sms_send_failed");
		NSString *line = [NSString stringWithFormat:@"S%u %@\n", slot, hex];
		BOOL taken = NO;

		if (write(fd, line.UTF8String, strlen(line.UTF8String)) <= 0) {
			why = strerror(errno);
			break;
		}
		why = "no answer";
		for (int waited = 0; waited < 4 * 240; waited++) {
			if (sms_count("kern.hakios.sms_sent") != sent0) { taken = YES; break; }
			if (sms_count("kern.hakios.sms_send_failed") != failed0) { why = "refused, or no word from the network"; break; }
			usleep(250000);
		}
		if (!taken) break;
		went++;
	}
	close(fd);
	say("SEND: %lu of %lu part(s) taken%s%s", (unsigned long)went, (unsigned long)pdus.count, went == pdus.count ? "" : ": ",
	    went == pdus.count ? "" : why);
	return went > 0 && went == pdus.count;
}

/*
 * Delivery reports (2026-11-25): the message centre's word that a text reached the other phone. "The network took it" only
 * means the message centre has it; a green bubble without "Delivered" looks the same either way. All on the main queue.
 */
static NSMutableArray<NSDictionary *> *awaiting;        /* texts taken: ref, number, guid, session */
static NSMutableArray<NSDictionary *> *early;           /* reports read before their text was noted here */

static NSString *
number_tail(NSString *number)
{
	NSMutableString *digits = [NSMutableString string];

	for (NSUInteger i = 0; i < number.length; i++) {
		unichar c = [number characterAtIndex:i];
		if (c >= '0' && c <= '9') [digits appendFormat:@"%C", c];
	}
	return digits.length > 8 ? [digits substringFromIndex:digits.length - 8] : digits;
}

static BOOL
same_text(NSDictionary *a, NSDictionary *b)
{
	return [a[@"ref"] isEqual:b[@"ref"]] && [a[@"number"] isEqual:b[@"number"]];
}

static void
tell_report(NSDictionary *text, NSDictionary *report)
{
	unsigned status = [report[@"status"] unsignedIntValue];
	id session = text[@"session"];
	SEL receipt = sel_registerName("didReceiveMessageDeliveryReceiptForMessageID:date:");

	if (status >= 0x20 || ![session respondsToSelector:receipt]) {
		say("REPORT: reference %u, status %#x: %s", [report[@"ref"] unsignedIntValue], status, status < 0x20 ?
		    "delivered, but the session cannot be told" : status < 0x40 ? "not yet, the message centre keeps trying" : "NOT DELIVERED");
		return;
	}
	@try {
		BOOL ok = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(session, receipt, text[@"guid"], [NSDate date]);

		say("REPORT: reference %u: DELIVERED to the other phone (the session was told: %s)", [report[@"ref"] unsignedIntValue],
		    ok ? "yes" : "no");
	} @catch (NSException *e) {
		say("REPORT: delivered, not told: %s", e.reason.UTF8String);
	}
}

/* a text the network took, noted for its report */
static void
note_sent(id session, id guid, NSString *to, uint32_t ref)
{
	if (guid == nil || session == nil) return;
	NSDictionary *text = @{ @"ref": @(ref & 0xff), @"number": number_tail(to), @"guid": guid, @"session": session };

	for (NSDictionary *report in early) {
		if (same_text(text, report)) {
			tell_report(text, report);
			if ([report[@"status"] unsignedIntValue] >= 0x20) break;
			[early removeObject:report];
			return;
		}
	}
	if (awaiting == nil) awaiting = [NSMutableArray array];
	if (awaiting.count >= 50) [awaiting removeObjectAtIndex:0];
	[awaiting addObject:text];
}

/* SMS-STATUS-REPORT (GSM 03.40 9.2.2.3): type, reference, the other number, two times, status; NO if it is none */
static BOOL
status_report(NSData *pdu)
{
	const uint8_t *p = pdu.bytes;
	size_t bytes;

	if (pdu.length < 19 || (p[0] & 3) != 2) return NO;
	bytes = (p[2] + 1u) / 2;
	if (4 + bytes + 14 >= pdu.length) return NO;
	NSDictionary *report = @{ @"ref": @(p[1]), @"number": number_tail(semi_octets(p + 4, bytes, p[2])),
		                  @"status": @(p[4 + bytes + 14]) };
	for (NSDictionary *text in awaiting) {
		if (same_text(text, report)) {
			tell_report(text, report);
			if (p[4 + bytes + 14] < 0x20) [awaiting removeObject:text];
			return YES;
		}
	}
	say("REPORT: reference %u, status %#x, for no text known here (yet)", p[1], p[4 + bytes + 14]);
	if (early == nil) early = [NSMutableArray array];
	if (early.count >= 20) [early removeObjectAtIndex:0];
	[early addObject:report];
	return YES;
}

/* the number a chat is with: iOS 16.5 passed its identifier (a string); an object's identifier otherwise */
static NSString *
chat_number(id chat)
{
	id v = [chat isKindOfClass:[NSString class]] ? chat : (get(chat, "chatIdentifier") ?: get(chat, "identifier"));
	return [v isKindOfClass:[NSString class]] ? [v componentsSeparatedByString:@";"].lastObject : nil;
}

static IMP orig_send3, orig_send4;

/* the session told (main queue): the message went, or "Not Delivered" */
static void
tell_session(id self, id message, id chat, unsigned char style, BOOL went)
{
	SEL did = sel_registerName("didSendMessage:forChat:style:"), set = sel_registerName("setErrorCode:");
	SEL error = sel_registerName("didReceiveError:forMessageID:forceError:");
	id guid = get(message, "guid");

	@try {
		if ([self respondsToSelector:did] && (went || [message respondsToSelector:set])) {
			/*
			 * (2026-11-24) didReceiveError:forMessageID:forceError: left the bubble's bar running on 27; Apple's own failures are
			 * the item with an error code, handed back as finished: "Not Delivered". (2026-11-25) And none when it went: "Try Again"
			 * can bring the item back with the old one, which didSendMessage would store with the "sent".
			 */
			if ([message respondsToSelector:set]) {
				((void (*)(id, SEL, unsigned int))objc_msgSend)(message, set, went ? 0 : 4);
			}
			((void (*)(id, SEL, id, id, unsigned char))objc_msgSend)(self, did, message, chat, style);
			say("SEND: %s", went ? "THE NETWORK TOOK IT -- the session was told it went" :
			    "FAILED -- the message got error 4 and was handed back (Not Delivered)");
		} else if (!went && guid != nil && [self respondsToSelector:error]) {
			((void (*)(id, SEL, unsigned int, id, BOOL))objc_msgSend)(self, error, 4, guid, YES);
			say("SEND: FAILED -- no setErrorCode: on %s: told by didReceiveError instead", object_getClassName(message));
		} else {
			say("SEND: %s, and the session could not be told", went ? "went" : "failed");
		}
	} @catch (NSException *e) {
		say("SEND: %s, not told: %s", went ? "went" : "failed", e.reason.UTF8String);
	}
}

/* YES if the message was taken care of here; NO to leave it to the service (whose own way is dead without CommCenter) */
static BOOL
our_send(id self, id message, id chat, unsigned char style)
{
	NSString *text = get(message, "plainBody");
	NSString *to = chat_number(chat);

	if (text == nil) {
		id body = get(message, "body");
		text = [body isKindOfClass:[NSAttributedString class]] ? [(NSAttributedString *)body string] : nil;
	}
	BOOL attachment = [text rangeOfString:@"\uFFFC"].location != NSNotFound;
	text = [text stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
	NSData *address = address_field(to);
	say("SEND (Messages) style %c, %lu characters%s, to %s (%u digits, type %#x)", style, (unsigned long)text.length,
	    attachment ? " and an attachment" : "", address ? "a number" : to.length ? "NO NUMBER" : "?",
	    address ? ((const uint8_t *)address.bytes)[0] : 0, address ? ((const uint8_t *)address.bytes)[1] : 0);
	if (text.length == 0 && !attachment) {
		return NO;
	}
	/*
	 * (2026-11-25) A group's, a picture (MMS) or one to an e-mail address cannot go as a text: "Not Delivered" at once. The service's
	 * own way leaves the bar running for ever; a picture went as a text with an empty box and looked sent.
	 */
	if (style != '-' || attachment || address == nil) {
		say("SEND: not possible as a text (%s)", style != '-' ? "a group" : attachment ? "an attachment" : "no number");
		dispatch_async(dispatch_get_main_queue(), ^{ tell_session(self, message, chat, style, NO); });
		return YES;
	}
	/* The session is told only once the network answered (send_parts). One text at a time, so the kernel's counts are its. */
	static dispatch_queue_t queue;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ queue = dispatch_queue_create("hakios-sms.send", DISPATCH_QUEUE_SERIAL); });

	dispatch_async(queue, ^{
		BOOL went = send_parts(encode_submit(to, text));
		uint32_t ref = sms_count("kern.hakios.sms_reference");

		dispatch_async(dispatch_get_main_queue(), ^{
			tell_session(self, message, chat, style, went);
			if (went) note_sent(self, get(message, "guid"), to, ref);
		});
	});
	return YES;
}

static void
my_send3(id self, SEL cmd, id message, id chat, unsigned char style)
{
	if (!our_send(self, message, chat, style)) {
		((void (*)(id, SEL, id, id, unsigned char))orig_send3)(self, cmd, message, chat, style);
	}
}

static void
my_send4(id self, SEL cmd, id message, id chat, unsigned char style, id account)
{
	if (!our_send(self, message, chat, style)) {
		((void (*)(id, SEL, id, id, unsigned char, id))orig_send4)(self, cmd, message, chat, style, account);
	}
}

/* iOS 27 (2026-11-24): a green-bubble text never reached sendMessage:toChat:style:(account:) -- the daemon comes in
 * another way (IMDTelephonyServiceSession, new in 27, shared by SMS and RCS). Every other way in is taken as well;
 * the deeper steps are only traced, to see the path if none of these is used. */
static IMP orig_send_id4, orig_send_id5, orig_send_item, orig_process, orig_make_sender;

static void
my_send_id4(id self, SEL cmd, id message, id chatID, id identifier, unsigned char style)
{
	say("way in: sendMessage:toChatID:identifier:style:");
	if (!our_send(self, message, identifier ?: chatID, style)) {
		((void (*)(id, SEL, id, id, id, unsigned char))orig_send_id4)(self, cmd, message, chatID, identifier, style);
	}
}

static void
my_send_id5(id self, SEL cmd, id message, id chatID, id identifier, unsigned char style, id account)
{
	say("way in: sendMessage:toChatID:identifier:style:account:");
	if (!our_send(self, message, identifier ?: chatID, style)) {
		((void (*)(id, SEL, id, id, id, unsigned char, id))orig_send_id5)(self, cmd, message, chatID, identifier, style,
		                                                                  account);
	}
}

static void
my_send_item(id self, SEL cmd, id item, id forChat, id chat, unsigned char style)
{
	say("way in: sendMessageFromIMMessageItem:forChat:chat:style: (%s, %s)", forChat ? object_getClassName(forChat) : "nil",
	    chat ? object_getClassName(chat) : "nil");
	if (!our_send(self, item, chat_number(forChat) ? forChat : chat, style)) {
		((void (*)(id, SEL, id, id, id, unsigned char))orig_send_item)(self, cmd, item, forChat, chat, style);
	}
}

static void
my_process(id self, SEL cmd, id message, id chat, unsigned char style, BOOL watchdog, id block)
{
	say("traced: processMessageForSending:toChat:style:allowWatchdog:completionBlock: (%s, chat %s, style %c) -- NOT ours",
	    message ? object_getClassName(message) : "nil", chat ? object_getClassName(chat) : "nil", style);
	((void (*)(id, SEL, id, id, unsigned char, BOOL, id))orig_process)(self, cmd, message, chat, style, watchdog, block);
}

static id
my_make_sender(id self, SEL cmd, id item, id chat, unsigned char style, id recipients)
{
	id sender = ((id (*)(id, SEL, id, id, unsigned char, id))orig_make_sender)(self, cmd, item, chat, style, recipients);

	say("traced: makeSenderFor:forChat:chatStyle:recipients: -> %s -- NOT ours", sender ? object_getClassName(sender) : "nil");
	return sender;
}

/* a method of `cls` itself replaced (added first when it is only inherited: the base class stays as it is) */
static BOOL
replace(Class cls, const char *name, IMP mine, IMP *orig)
{
	SEL sel = sel_registerName(name);
	Method m = cls != Nil ? class_getInstanceMethod(cls, sel) : NULL;

	if (m == NULL) {
		return NO;
	}
	*orig = method_getImplementation(m);
	if (!class_addMethod(cls, sel, mine, method_getTypeEncoding(m))) {
		method_setImplementation(class_getInstanceMethod(cls, sel), mine);
	}
	return YES;
}

/* ---- /dev/hakios-sms --------------------------------------------------------------------------------------------- */

static int sms_fd = -1;
static NSMutableData *carry;

static void
poll_device(void)
{
	char buffer[4096];
	ssize_t n;

	if (sms_fd < 0) {
		static BOOL told;

		sms_fd = open("/dev/hakios-sms", O_RDONLY | O_NONBLOCK);
		if (sms_fd < 0) {
			if (!told) say("/dev/hakios-sms cannot be opened: %s", strerror(errno));
			told = YES;
			return;
		}
		say("/dev/hakios-sms open: texts are received");
	}
	while ((n = read(sms_fd, buffer, sizeof(buffer))) > 0) {
		[carry appendBytes:buffer length:(NSUInteger)n];
	}
	for (;;) {
		const char *bytes = carry.bytes;
		const char *nl = memchr(bytes, '\n', carry.length);
		if (nl == NULL) break;
		NSString *line = [[NSString alloc] initWithBytes:bytes length:(NSUInteger)(nl - bytes) encoding:NSASCIIStringEncoding];
		[carry replaceBytesInRange:NSMakeRange(0, (NSUInteger)(nl - bytes) + 1) withBytes:NULL length:0];
		NSArray *f = [line componentsSeparatedByString:@" "];
		if (f.count < 3 || ![f[0] isEqualToString:@"R"]) continue;
		NSString *hex = f[2];
		NSMutableData *pdu = [NSMutableData data];
		for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
			unsigned b = 0;
			sscanf([hex substringWithRange:NSMakeRange(i, 2)].UTF8String, "%2x", &b);
			uint8_t c = (uint8_t)b;
			[pdu appendBytes:&c length:1];
		}
		if (status_report(pdu)) continue;
		HKSMS *m = decode(pdu);
		if (m == nil) {
			say("a message that is not an SMS-DELIVER, or broken (%lu bytes)", (unsigned long)pdu.length);
			continue;
		}
		if ((m = assemble(m)) != nil) {
			deliver(m);
		}
	}
}

/* ---- MessagesBlastDoorService: "am I sandboxed?" ------------------------------------------------------------------
 * The kernel's mini sandbox answers sandbox_check(pid, NULL, 0) with "sandboxed" for a process whose name has
 * "BlastDoo" in it (kernel/overlay/bsd/kern/sandbox_blastdoor.h, boot-arg sandbox_blastdoor default 1). Nothing
 * to hook in the library: BlastDoor gets past its start test and unpacks the messages imagent hands it. */

/* ---- is the SM8750 modem driver on in this boot? ------------------------------------------------------------- */

static int
boot_token_is(const char *args, const char *want)
{
	size_t wl = strlen(want);
	const char *p = args;

	while (*p != 0) {
		while (*p == ' ' || *p == '\t' || *p == '\n') {
			p++;
		}
		const char *start = p;

		while (*p != 0 && *p != ' ' && *p != '\t' && *p != '\n') {
			p++;
		}
		if ((size_t)(p - start) == wl && memcmp(start, want, wl) == 0) {
			return 1;
		}
	}
	return 0;
}

static BOOL
bb_native_this_boot(void)
{
	char args[1024] = "";
	size_t size = sizeof(args) - 1;

	if (sysctlbyname("kern.bootargs", args, &size, NULL, 0) != 0) {
		return NO;
	}
	args[size] = 0;
	return boot_token_is(args, "bb=1");
}

static BOOL
modem_this_boot(void)
{
	char args[1024] = "";
	size_t size = sizeof(args) - 1;

	if (sysctlbyname("kern.bootargs", args, &size, NULL, 0) != 0) {
		return NO;
	}
	args[size] = 0;
	return boot_token_is(args, "modem_sm8750=1") && !boot_token_is(args, "modem_sms_off=1");
}

/* ---- MobileSMS: "Shared with You" app icons ------------------------------------------------------------------------
 * 2026-11-24: Messages crashed at every launch: -[CKSyndicationSharedWithYouViewController collectionView:cellForItem...]
 * -> CKAppIconLinkView setUpViewsForApp: -> -[LPImage initWithData:MIMEType:] with nil data (an app icon this system does
 * not hand out) -> NSInvalidArgumentException "Trying to create an LPImage with nil data". A nil icon now becomes a
 * transparent 1x1 PNG (an empty tile), not an abort. */

static IMP orig_lpimage_init;

static id
our_lpimage_init(id self, SEL _cmd, NSData *data, NSString *mime, id properties)
{
	if (data == nil || data.length == 0) {
		static const unsigned char png[] = {
			0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00,
			0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00,
			0x0b, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0x60, 0x00, 0x02, 0x00, 0x00, 0x05, 0x00, 0x01, 0xe9, 0xfa,
			0xdc, 0xd8, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
		};
		static int told;

		if (told++ < 3) say("Messages: an image without data (an app icon) -> an empty tile");
		data = [NSData dataWithBytes:png length:sizeof(png)];
		mime = @"image/png";
	}
	return ((id (*)(id, SEL, NSData *, NSString *, id))orig_lpimage_init)(self, _cmd, data, mime, properties);
}

static volatile int sms_main_ticked;

static void
sms_say_pc(const char *tag, unsigned t, const char *what, uintptr_t pc)
{
	Dl_info dl;

	pc &= 0x0000007fffffffffUL;
	if (pc != 0 && dladdr((void *)pc, &dl) && dl.dli_fname != NULL) {
		const char *img = strrchr(dl.dli_fname, '/') ? strrchr(dl.dli_fname, '/') + 1 : dl.dli_fname;
		say("sample %s t%u %s %s`%s+%#lx", tag, t, what, img, dl.dli_sname ?: "?",
		    (unsigned long)(pc - (uintptr_t)(dl.dli_saddr ?: dl.dli_fbase)));
	} else {
		say("sample %s t%u %s %#lx", tag, t, what, (unsigned long)pc);
	}
}

static void
sms_sample_threads(const char *tag)
{
	thread_act_array_t threads;
	mach_msg_type_number_t count = 0;
	thread_t self = mach_thread_self();
	uintptr_t pcs[14];

	if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) {
		return;
	}
	say("sample %s: %u threads", tag, count);
	for (unsigned t = 0; t < count && t < 16; t++) {
		arm_thread_state64_t st;
		mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
		char tname[64] = "";
		pthread_t pt = pthread_from_mach_thread_np(threads[t]);
		uintptr_t lo = 0, hi = 0;
		unsigned got = 0;

		if (threads[t] == self) {
			continue;
		}
		if (pt != NULL) {
			pthread_getname_np(pt, tname, sizeof(tname));
			hi = (uintptr_t)pthread_get_stackaddr_np(pt);
			lo = hi - pthread_get_stacksize_np(pt);
		}
		if (thread_suspend(threads[t]) != KERN_SUCCESS) {
			continue;
		}
		if (thread_get_state(threads[t], ARM_THREAD_STATE64, (thread_state_t)&st, &n) == KERN_SUCCESS) {
			uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(st);

			pcs[got++] = (uintptr_t)__darwin_arm_thread_state64_get_pc(st);
			pcs[got++] = (uintptr_t)__darwin_arm_thread_state64_get_lr(st);
			while (got < 14 && fp >= lo && fp + 16 <= hi && (fp & 7) == 0) {
				uintptr_t *frame = (uintptr_t *)fp;
				pcs[got++] = frame[1];
				if (frame[0] <= fp) {
					break;
				}
				fp = frame[0];
			}
		}
		thread_resume(threads[t]);
		say("sample %s t%u '%s' (%u frames)", tag, t, tname, got);
		for (unsigned i = 0; i < got; i++) {
			sms_say_pc(tag, t, i == 0 ? "pc" : i == 1 ? "lr" : "fr", pcs[i]);
		}
	}
	for (unsigned t = 0; t < count; t++) {
		mach_port_deallocate(mach_task_self(), threads[t]);
	}
	vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(threads[0]));
	mach_port_deallocate(mach_task_self(), self);
}

static void *
sms_watchdog_thread(void *arg)
{
	const char *who = (const char *)arg;
	BOOL is_imagent = (strcmp(getprogname(), "imagent") == 0);

	sleep(6);
	if (!sms_main_ticked) {
		say("%s main queue STILL BLOCKED after 6s!", who);
		sms_sample_threads(who);
	} else {
		say("%s main queue alive after 6s", who);
	}
	if (is_imagent) {
		int last_tick = sms_main_ticked;
		int stalled_logged = 0;
		for (int round = 0; round < 30; round++) {
			sleep(10);
			int cur = sms_main_ticked;
			if (cur == last_tick && cur > 0) {
				if (stalled_logged < 2) {
					stalled_logged++;
					say("imagent main queue STALLED at tick=%d (round %d)!", cur, round);
					sms_sample_threads("imagent-stall");
				}
			} else {
				last_tick = cur;
				if (round == 0 || round == 2) {
					say("imagent heartbeat: tick=%d sms_cls=%d", cur,
					    objc_getClass("SMSServiceSession") != Nil ? 1 : 0);
				}
			}
		}
	}
	return NULL;
}

static IMP orig_xpc_init_mach;
static IMP orig_xpc_init_ep;
static IMP orig_xpc_sync_proxy;
static IMP orig_listener_init;
static IMP orig_listener_resume;
static int xpc_trace_logs;
static const void *kListenerNameKey = &kListenerNameKey;

@interface HakiosXPCTraceProxy : NSProxy {
@public
	id real;
	NSString *svc;
}
@end

@implementation HakiosXPCTraceProxy

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel
{
	return [real methodSignatureForSelector:sel];
}

- (BOOL)respondsToSelector:(SEL)sel
{
	return [real respondsToSelector:sel];
}

- (void)forwardInvocation:(NSInvocation *)inv
{
	const char *sn = sel_getName(inv.selector);
	BOOL skip = (sn != NULL && strcmp(sn, "conformsToProtocol:") == 0);
	if (!skip && xpc_trace_logs < 160) {
		xpc_trace_logs++;
		say("XPC SYNC CALL enter: svc=%s sel=%s main=%d",
		    svc ? svc.UTF8String : "(nil)", sn ?: "?", [NSThread isMainThread] ? 1 : 0);
	}
	[inv invokeWithTarget:real];
	if (!skip && xpc_trace_logs < 160) {
		xpc_trace_logs++;
		say("XPC SYNC CALL done:  svc=%s sel=%s",
		    svc ? svc.UTF8String : "(nil)", sn ?: "?");
	}
}

@end

static id
our_xpc_init_mach(id self, SEL _cmd, NSString *name, NSUInteger opts)
{
	id conn = ((id (*)(id, SEL, NSString *, NSUInteger))orig_xpc_init_mach)(self, _cmd, name, opts);
	if (xpc_trace_logs < 48) {
		xpc_trace_logs++;
		say("XPC init: service=%s opts=%#lx main=%d",
		    name ? name.UTF8String : "(nil)", (unsigned long)opts, [NSThread isMainThread] ? 1 : 0);
	}
	return conn;
}

static id
our_xpc_init_ep(id self, SEL _cmd, id ep)
{
	id conn = ((id (*)(id, SEL, id))orig_xpc_init_ep)(self, _cmd, ep);
	if (xpc_trace_logs < 48) {
		xpc_trace_logs++;
		say("XPC initEndpoint: ep=%p main=%d", (__bridge void *)ep, [NSThread isMainThread] ? 1 : 0);
	}
	return conn;
}

static id
our_xpc_sync_proxy(id self, SEL _cmd, id errHandler)
{
	NSString *svc = [self respondsToSelector:@selector(serviceName)] ? [self performSelector:@selector(serviceName)] : nil;
	if (xpc_trace_logs < 64) {
		xpc_trace_logs++;
		say("XPC SYNC proxy: service=%s main=%d",
		    svc ? svc.UTF8String : "(nil)", [NSThread isMainThread] ? 1 : 0);
	}
	id proxy = ((id (*)(id, SEL, id))orig_xpc_sync_proxy)(self, _cmd, errHandler);
	if (proxy != nil && (svc == nil || [svc isEqualToString:@"com.apple.imagent.embedded.auth"] ||
	    [svc isEqualToString:@"com.apple.sociallayerd"] || [svc hasPrefix:@"com.apple.im"])) {
		HakiosXPCTraceProxy *wrap = [HakiosXPCTraceProxy alloc];
		wrap->real = proxy;
		wrap->svc = svc;
		return wrap;
	}
	return proxy;
}

static id
our_listener_init(id self, SEL _cmd, NSString *name)
{
	id l = ((id (*)(id, SEL, NSString *))orig_listener_init)(self, _cmd, name);
	if (l != nil && name != nil) {
		objc_setAssociatedObject(l, kListenerNameKey, name, OBJC_ASSOCIATION_COPY_NONATOMIC);
	}
	say("XPC listener init: mach=%s main=%d", name ? name.UTF8String : "(nil)", [NSThread isMainThread] ? 1 : 0);
	return l;
}

static void
our_listener_resume(id self, SEL _cmd)
{
	NSString *name = objc_getAssociatedObject(self, kListenerNameKey);
	say("XPC listener resume: mach=%s delegate=%s main=%d",
	    name ? name.UTF8String : "(anon)",
	    [self respondsToSelector:@selector(delegate)] && [self performSelector:@selector(delegate)] ?
	        object_getClassName([self performSelector:@selector(delegate)]) : "nil",
	    [NSThread isMainThread] ? 1 : 0);
	((void (*)(id, SEL))orig_listener_resume)(self, _cmd);
}

/* ---- ApplePushService (APSConnection) bypass for imagent ---------------------------------------------------------
 * imagent's main thread deadlocks inside -[APSConnection initWithEnvironmentName:...] -> dispatch_sync(ivarQueue) ->
 * xpc_connection_send_message_with_reply_sync(com.apple.apsd) because apsd does not run on hackios. That freezes
 * imagent's main queue before it resumes com.apple.imagent.embedded.auth, causing MobileSMS to hang on a blank white
 * screen waiting for requestSetupXPCObjectWithClientID:capabilities:context:reply:. Return a harmless no-op
 * APSConnection stand-in so imagent finishes startup, loads SMSServiceSession, and answers MobileSMS immediately. */

@interface HakiosFakeAPSConnection : NSObject
@property (weak) id delegate;
@property (copy) NSArray *enabledTopics;
@property (copy) NSArray *ignoredTopics;
@property (copy) NSArray *opportunisticTopics;
@property (copy) NSArray *nonWakingTopics;
@end

@implementation HakiosFakeAPSConnection

- (BOOL)isKindOfClass:(Class)aClass
{
	Class aps = objc_getClass("APSConnection");
	if (aps != Nil && aClass == aps) {
		return YES;
	}
	return [super isKindOfClass:aClass];
}

- (NSData *)publicToken { return nil; }
- (BOOL)isConnected { return NO; }
- (NSUInteger)messageSize { return 4096; }
- (NSUInteger)largeMessageSize { return 4096; }
- (BOOL)usesAppLaunchStats { return NO; }
- (void)shutdown {}
- (void)scheduleInRunLoop:(NSRunLoop *)runLoop { (void)runLoop; }
- (void)removeFromRunLoop {}
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i { self.enabledTopics = e; self.ignoredTopics = i; }
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i opportunisticTopics:(NSArray *)o
{
	self.enabledTopics = e; self.ignoredTopics = i; self.opportunisticTopics = o;
}
- (void)setEnabledTopics:(NSArray *)e ignoredTopics:(NSArray *)i opportunisticTopics:(NSArray *)o nonWakingTopics:(NSArray *)n
{
	self.enabledTopics = e; self.ignoredTopics = i; self.opportunisticTopics = o; self.nonWakingTopics = n;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel
{
	NSMethodSignature *sig = [super methodSignatureForSelector:sel];
	if (sig != nil) return sig;
	Class aps = objc_getClass("APSConnection");
	return aps != Nil ? [aps instanceMethodSignatureForSelector:sel] : nil;
}

- (void)forwardInvocation:(NSInvocation *)inv
{
	static int aps_fwd_logs;
	if (aps_fwd_logs++ < 12) {
		say("APS stub no-op: %s", sel_getName(inv.selector));
	}
	const char *rt = inv.methodSignature.methodReturnType;
	if (rt != NULL && rt[0] != 'v') {
		NSUInteger len = inv.methodSignature.methodReturnLength;
		if (len > 0 && len <= 64) {
			uint8_t zero[64] = { 0 };
			[inv setReturnValue:zero];
		}
	}
}

@end

static id __attribute__((ns_returns_retained))
our_aps_init5(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id port, BOOL sleepPush, id queue)
{
	(void)self; (void)_cmd; (void)port; (void)sleepPush; (void)queue;
	say("APSConnection init bypassed (env=%s) -> HakiosFakeAPSConnection",
	    [env isKindOfClass:[NSString class]] ? ((NSString *)env).UTF8String : "?");
	return [[HakiosFakeAPSConnection alloc] init];
}

static id __attribute__((ns_returns_retained))
our_aps_init4(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id port, id queue)
{
	return our_aps_init5(self, _cmd, env, port, NO, queue);
}

static id __attribute__((ns_returns_retained))
our_aps_init2(__attribute__((ns_consumed)) id self, SEL _cmd, id env, id arg2)
{
	return our_aps_init5(self, _cmd, env, arg2, NO, nil);
}

static id __attribute__((ns_returns_retained))
our_aps_init1(__attribute__((ns_consumed)) id self, SEL _cmd, id env)
{
	return our_aps_init5(self, _cmd, env, nil, NO, nil);
}

static BOOL
sms_aps_is_valid_env(id self, SEL _cmd, id env)
{
	(void)self; (void)_cmd; (void)env;
	return YES;
}

static double
sms_aps_server_time(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return 0.0;
}

static id
sms_aps_debug_state(id self, SEL _cmd)
{
	(void)self; (void)_cmd;
	return @{};
}

static BOOL
sms_replace_class_sel(Class cls, const char *name, const char *want_prefix, IMP mine)
{
	Method m = cls != Nil ? class_getClassMethod(cls, sel_registerName(name)) : NULL;
	const char *enc = m != NULL ? method_getTypeEncoding(m) : NULL;

	if (m == NULL || enc == NULL || (want_prefix != NULL && strncmp(enc, want_prefix, strlen(want_prefix)) != 0)) {
		return NO;
	}
	method_setImplementation(m, mine);
	return YES;
}

/* ---- apsd sync-XPC guard for imagent (blocks IDSFoundation/ApplePushService xpc_send_sync deadlocks) ---- */

typedef void *(*sms_xpc_send_sync_fn)(void *conn, void *msg);
typedef const char *(*sms_xpc_get_name_fn)(void *conn);
typedef void *(*sms_xpc_dict_create_fn)(const char *const *keys, const void *const *vals, size_t count);

static sms_xpc_send_sync_fn sms_orig_xpc_send_sync;
static sms_xpc_get_name_fn sms_real_xpc_get_name;
static void *sms_real_xpc_err_invalid;
static sms_xpc_dict_create_fn sms_real_xpc_dict_create;
static int sms_apsd_blocked_logs;
static int sms_xpc_inline_ok;

static void *
sms_our_xpc_send_sync(void *conn, void *msg)
{
	const char *name = (conn != NULL && sms_real_xpc_get_name != NULL) ? sms_real_xpc_get_name(conn) : NULL;

	if (name != NULL && strstr(name, "apsd") != NULL) {
		if (__atomic_fetch_add(&sms_apsd_blocked_logs, 1, __ATOMIC_RELAXED) < 8) {
			say("blocked sync XPC to %s (no apsd) -> XPC_ERROR_CONNECTION_INVALID", name);
		}
		if (sms_real_xpc_err_invalid != NULL) {
			return sms_real_xpc_err_invalid;
		}
		return sms_real_xpc_dict_create != NULL ? sms_real_xpc_dict_create(NULL, NULL, 0) : NULL;
	}
	return sms_orig_xpc_send_sync != NULL ? sms_orig_xpc_send_sync(conn, msg) : NULL;
}

static BOOL
sms_word_relocatable(uint32_t w)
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
sms_hook_xpc_inline(void)
{
	void *at = dlsym(RTLD_DEFAULT, "xpc_connection_send_message_with_reply_sync");
	if (at == NULL) {
		return NO;
	}
#if __has_feature(ptrauth_calls)
	uint64_t where = (uint64_t)(uintptr_t)ptrauth_strip(at, ptrauth_key_function_pointer);
	uint64_t target = (uint64_t)(uintptr_t)ptrauth_strip((const void *)sms_our_xpc_send_sync, ptrauth_key_function_pointer);
#else
	uint64_t where = (uint64_t)(uintptr_t)at;
	uint64_t target = (uint64_t)(uintptr_t)(const void *)sms_our_xpc_send_sync;
#endif
	Dl_info d0 = { 0 }, d1 = { 0 };
	int ok0 = dladdr((const void *)(uintptr_t)where, &d0);
	int ok1 = dladdr((const void *)(uintptr_t)(where + 15u), &d1);
	void *s0 = (ok0 && d0.dli_saddr != NULL) ?
#if __has_feature(ptrauth_calls)
	    ptrauth_strip(d0.dli_saddr, ptrauth_key_function_pointer)
#else
	    d0.dli_saddr
#endif
	    : NULL;
	void *s1 = (ok1 && d1.dli_saddr != NULL) ?
#if __has_feature(ptrauth_calls)
	    ptrauth_strip(d1.dli_saddr, ptrauth_key_function_pointer)
#else
	    d1.dli_saddr
#endif
	    : NULL;
	if (!ok0 || !ok1 || s0 == NULL || s0 != (void *)(uintptr_t)where || s1 != s0) {
		return NO;
	}
	uint32_t orig[4];
	memcpy(orig, (const void *)(uintptr_t)where, sizeof(orig));
	for (int i = 0; i < 4; i++) {
		if (!sms_word_relocatable(orig[i])) {
			return NO;
		}
	}
	vm_address_t tramp = 0;
	if (vm_allocate(mach_task_self(), &tramp, vm_page_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
		return NO;
	}
	uint64_t resume = where + 16u;
	uint32_t stub[8] = {
		orig[0], orig[1], orig[2], orig[3],
		0x58000050u, 0xd61f0200u, (uint32_t)resume, (uint32_t)(resume >> 32)
	};
	memcpy((void *)(uintptr_t)tramp, stub, sizeof(stub));
	if (vm_protect(mach_task_self(), tramp, vm_page_size, 0, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
		vm_deallocate(mach_task_self(), tramp, vm_page_size);
		return NO;
	}
	sys_icache_invalidate((void *)(uintptr_t)tramp, sizeof(stub));
#if __has_feature(ptrauth_calls)
	sms_orig_xpc_send_sync = (sms_xpc_send_sync_fn)ptrauth_sign_unauthenticated(
	    (void *)(uintptr_t)tramp, ptrauth_key_function_pointer, 0);
#else
	sms_orig_xpc_send_sync = (sms_xpc_send_sync_fn)(uintptr_t)tramp;
#endif
	uint32_t jump[4] = { 0x58000050u, 0xd61f0200u, (uint32_t)target, (uint32_t)(target >> 32) };
	vm_address_t page = (vm_address_t)(where & ~(uint64_t)(vm_page_size - 1));
	vm_size_t len = (vm_size_t)(((where + sizeof(jump) + vm_page_size - 1) & ~(uint64_t)(vm_page_size - 1)) - page);
	if (vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
		sms_orig_xpc_send_sync = NULL;
		vm_deallocate(mach_task_self(), tramp, vm_page_size);
		return NO;
	}
	memcpy((void *)(uintptr_t)where, jump, sizeof(jump));
	vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_EXECUTE);
	sys_icache_invalidate((void *)(uintptr_t)where, sizeof(jump));
	return YES;
}

static unsigned
sms_rebind_xpc_image(const struct mach_header_64 *h, intptr_t slide)
{
	const struct load_command *lc = (const void *)(h + 1);
	const struct segment_command_64 *linkedit = NULL;
	const struct symtab_command *symtab = NULL;
	const struct dysymtab_command *dysymtab = NULL;
	unsigned rebound = 0;

	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT)) {
			linkedit = (const void *)lc;
		} else if (lc->cmd == LC_SYMTAB) {
			symtab = (const void *)lc;
		} else if (lc->cmd == LC_DYSYMTAB) {
			dysymtab = (const void *)lc;
		}
	}
	if (!linkedit || !symtab || !dysymtab) {
		return 0;
	}
	const uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
	const struct nlist_64 *syms = (const void *)(base + symtab->symoff);
	const char *strs = (const char *)(base + symtab->stroff);
	const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);
	const size_t ps = (size_t)getpagesize();

	lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_SEGMENT_64) continue;
		const struct segment_command_64 *seg = (const void *)lc;
		const struct section_64 *sect = (const void *)(seg + 1);
		for (uint32_t s = 0; s < seg->nsects; ++s, ++sect) {
			const uint32_t type = sect->flags & SECTION_TYPE;
			if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
			const bool is_auth_got = strcmp(sect->sectname, "__auth_got") == 0;
			void **slots = (void **)((uintptr_t)slide + (uintptr_t)sect->addr);
			for (uint64_t k = 0; k < sect->size / sizeof(void *); ++k) {
				const uint32_t idx = indirect[sect->reserved1 + k];
				if (idx & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
				const char *sym = strs + syms[idx].n_un.n_strx;
				if (strcmp(sym, "_xpc_connection_send_message_with_reply_sync") != 0) continue;
#if __has_feature(ptrauth_calls)
				void *signed_hook = is_auth_got
				    ? ptrauth_auth_and_resign((void *)sms_our_xpc_send_sync, ptrauth_key_function_pointer, 0,
				        ptrauth_key_asia, &slots[k])
				    : (void *)sms_our_xpc_send_sync;
#else
				void *signed_hook = (void *)sms_our_xpc_send_sync;
#endif
				if (slots[k] == signed_hook) continue;
				const uintptr_t page = (uintptr_t)&slots[k] & ~(uintptr_t)(ps - 1);
				if (mprotect((void *)page, ps, PROT_READ | PROT_WRITE) != 0 &&
				    vm_protect(mach_task_self(), page, (vm_size_t)ps, false,
				        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
					continue;
				}
				if (sms_orig_xpc_send_sync == NULL) {
#if __has_feature(ptrauth_calls)
					sms_orig_xpc_send_sync = (sms_xpc_send_sync_fn)(is_auth_got
					    ? ptrauth_auth_and_resign(slots[k], ptrauth_key_asia, &slots[k],
					        ptrauth_key_function_pointer, 0)
					    : slots[k]);
#else
					sms_orig_xpc_send_sync = (sms_xpc_send_sync_fn)slots[k];
#endif
				}
				slots[k] = signed_hook;
				rebound++;
			}
		}
	}
	return rebound;
}

static void
sms_xpc_image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;

	if (sms_xpc_inline_ok || h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "ApplePushService") != NULL ||
	    strstr(info.dli_fname, "IDSFoundation") != NULL) {
		unsigned n = sms_rebind_xpc_image((const struct mach_header_64 *)h, slide);
		if (n > 0) {
			say("apsd XPC GOT rebound %u slot(s) in %s", n, info.dli_fname);
		}
	}
}

static void
install_apsd_xpc_guard(void)
{
	sms_real_xpc_get_name = (sms_xpc_get_name_fn)dlsym(RTLD_DEFAULT, "xpc_connection_get_name");
	sms_real_xpc_err_invalid = dlsym(RTLD_DEFAULT, "_xpc_error_connection_invalid");
	sms_real_xpc_dict_create = (sms_xpc_dict_create_fn)dlsym(RTLD_DEFAULT, "xpc_dictionary_create");
	sms_xpc_inline_ok = sms_hook_xpc_inline() ? 1 : 0;
	if (!sms_xpc_inline_ok) {
		_dyld_register_func_for_add_image(sms_xpc_image_added);
	}
	say("apsd sync-XPC guard installed (inline=%d got_watch=%d err_sym=%d)",
	    sms_xpc_inline_ok, !sms_xpc_inline_ok, sms_real_xpc_err_invalid != NULL);
}

static void
install_aps_bypass(void)
{
	dlopen("/System/Library/PrivateFrameworks/ApplePushService.framework/ApplePushService", RTLD_NOW);
	Class aps = objc_getClass("APSConnection");
	if (aps == Nil) {
		say("APSConnection class not found");
		return;
	}
	IMP unused = NULL;
	BOOL a = replace(aps, "initWithEnvironmentName:namedDelegatePort:enablePushDuringSleep:queue:", (IMP)our_aps_init5, &unused);
	BOOL b = replace(aps, "initWithEnvironmentName:namedDelegatePort:queue:", (IMP)our_aps_init4, &unused);
	BOOL b2 = replace(aps, "initWithEnvironmentName:namedDelegatePort:queue:user:", (IMP)our_aps_init4, &unused);
	BOOL c = replace(aps, "initWithEnvironmentName:queue:", (IMP)our_aps_init2, &unused);
	BOOL d = replace(aps, "initWithEnvironmentName:namedDelegatePort:", (IMP)our_aps_init2, &unused);
	BOOL e = replace(aps, "initWithEnvironmentName:", (IMP)our_aps_init1, &unused);
	BOOL cv = sms_replace_class_sel(aps, "isValidEnvironment:", "B", (IMP)sms_aps_is_valid_env);
	BOOL cs = sms_replace_class_sel(aps, "serverTime", "d", (IMP)sms_aps_server_time);
	BOOL cd = sms_replace_class_sel(aps, "connectionsDebuggingState", "@", (IMP)sms_aps_debug_state);
	say("APSConnection bypass installed (5=%d 4=%d 4u=%d 2q=%d 2p=%d 1=%d cls=%d/%d/%d)",
	    a, b, b2, c, d, e, cv, cs, cd);
}

static void
install_xpc_tracer(void)
{
	static BOOL done;
	if (done) return;
	Class xpc_cls = objc_getClass("NSXPCConnection");
	if (xpc_cls != Nil) {
		done = YES;
		replace(xpc_cls, "initWithMachServiceName:options:", (IMP)our_xpc_init_mach, &orig_xpc_init_mach);
		replace(xpc_cls, "initWithListenerEndpoint:", (IMP)our_xpc_init_ep, &orig_xpc_init_ep);
		replace(xpc_cls, "synchronousRemoteObjectProxyWithErrorHandler:", (IMP)our_xpc_sync_proxy, &orig_xpc_sync_proxy);
		Class lst_cls = objc_getClass("NSXPCListener");
		if (lst_cls != Nil) {
			replace(lst_cls, "initWithMachServiceName:", (IMP)our_listener_init, &orig_listener_init);
			replace(lst_cls, "resume", (IMP)our_listener_resume, &orig_listener_resume);
		}
		say("NSXPCConnection sync-proxy + listener tracer installed");
	}
}

/* iOS 26 ChatKit hides the SMS reply input box when +[IMCTSMSUtilities isMessagesTheDefaultTextApp]
 * returns NO (RAM-var LaunchServices has no defaultApplicationForCategory:10 record yet -> nil ->
 * -[IMService(CKAdditions) __ck_isSendingAllowedForChat:] returns NO -> -[CKCoreChatController isReadOnly]
 * returns YES -> -[CKChatController shouldShowEntryView] returns NO). */
static BOOL
sms_ret_yes(id self, SEL _cmd)
{
	(void)self;
	(void)_cmd;
	return YES;
}

static IMP orig_should_show_entry;
static int entry_view_diag_logs;

static BOOL
our_should_show_entry_view(id self, SEL _cmd)
{
	BOOL show = orig_should_show_entry != NULL
	    ? ((BOOL (*)(id, SEL))orig_should_show_entry)(self, _cmd)
	    : YES;
	if (__atomic_fetch_add(&entry_view_diag_logs, 1, __ATOMIC_RELAXED) < 8) {
		BOOL ro = NO, reply = NO, def_app = NO;
		long long js = -1;
		@try {
			if ([self respondsToSelector:sel_registerName("isReadOnly")]) {
				ro = ((BOOL (*)(id, SEL))objc_msgSend)(self, sel_registerName("isReadOnly"));
			}
			id conv = [self respondsToSelector:sel_registerName("conversation")]
			    ? ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("conversation")) : nil;
			if (conv != nil && [conv respondsToSelector:sel_registerName("hasReplyEnabled")]) {
				reply = ((BOOL (*)(id, SEL))objc_msgSend)(conv, sel_registerName("hasReplyEnabled"));
			}
			id chat = (conv != nil && [conv respondsToSelector:sel_registerName("chat")])
			    ? ((id (*)(id, SEL))objc_msgSend)(conv, sel_registerName("chat")) : nil;
			if (chat != nil && [chat respondsToSelector:sel_registerName("joinState")]) {
				js = ((long long (*)(id, SEL))objc_msgSend)(chat, sel_registerName("joinState"));
			}
			Class u = objc_getClass("IMCTSMSUtilities");
			if (u != Nil && [u respondsToSelector:sel_registerName("isMessagesTheDefaultTextApp")]) {
				def_app = ((BOOL (*)(id, SEL))objc_msgSend)(u, sel_registerName("isMessagesTheDefaultTextApp"));
			}
		} @catch (NSException *e) {
			(void)e;
		}
		say("Messages shouldShowEntryView=%d (isReadOnly=%d hasReply=%d defaultTextApp=%d joinState=%lld)",
		    show ? 1 : 0, ro ? 1 : 0, reply ? 1 : 0, def_app ? 1 : 0, js);
	}
	return show;
}

static void
install_default_text_app_hooks(void)
{
	dlopen("/System/Library/PrivateFrameworks/IMSharedUtilities.framework/IMSharedUtilities", RTLD_NOW);
	Class utils = objc_getClass("IMCTSMSUtilities");
	Class mgr = objc_getClass("IMCTSMSUtilitiesManager");
	BOOL c_ok = NO, m_ok = NO;
	if (utils != Nil) {
		c_ok = sms_replace_class_sel(utils, "isMessagesTheDefaultTextApp", "B", (IMP)sms_ret_yes);
	}
	if (mgr != Nil) {
		IMP unused = NULL;
		m_ok = replace(mgr, "isMessagesTheDefaultTextApp", (IMP)sms_ret_yes, &unused);
	}
	say("Messages default text app guard installed (IMCTSMSUtilities=%d Manager=%d)", c_ok ? 1 : 0, m_ok ? 1 : 0);
}

static void
messages_app(void)
{
	pthread_t th;

	install_xpc_tracer();
	install_default_text_app_hooks();
	dlopen("/System/Library/PrivateFrameworks/ChatKit.framework/ChatKit", RTLD_NOW);
	Class chat_vc = objc_getClass("CKChatController");
	if (chat_vc != Nil) {
		replace(chat_vc, "shouldShowEntryView", (IMP)our_should_show_entry_view, &orig_should_show_entry);
	}
	dlopen("/System/Library/Frameworks/LinkPresentation.framework/LinkPresentation", RTLD_NOW);
	Class cls = objc_getClass("LPImage");

	if (cls != Nil && class_getInstanceMethod(cls, sel_registerName("initWithData:MIMEType:properties:")) != NULL) {
		replace(cls, "initWithData:MIMEType:properties:", (IMP)our_lpimage_init, &orig_lpimage_init);
		say("Messages: app icons without data are drawn empty, not a crash");
	} else {
		say("Messages: no -[LPImage initWithData:MIMEType:properties:] here");
	}
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		sms_main_ticked = 1;
		say("Messages main queue ticked at 1s!");
	});
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		@try {
			Class app_cls = objc_getClass("UIApplication");
			id app = app_cls ? ((id (*)(id, SEL))objc_msgSend)(app_cls, sel_registerName("sharedApplication")) : nil;
			NSArray *wins = app ? ((id (*)(id, SEL))objc_msgSend)(app, sel_registerName("windows")) : nil;
			say("Messages probe (3s): windows=%lu", (unsigned long)wins.count);
			for (id w in wins) {
				id rvc = [w valueForKey:@"rootViewController"];
				say("Messages probe: win=%s rvc=%s", object_getClassName(w), rvc ? object_getClassName(rvc) : "nil");
			}
		} @catch (NSException *e) {
			say("Messages probe EXCEPTION: %s", e.name.UTF8String);
		}
	});
	if (pthread_create(&th, NULL, sms_watchdog_thread, (void *)"MobileSMS-6s") == 0) {
		pthread_detach(th);
	}
}

__attribute__((constructor))
static void
hakios_sms_init(void)
{
	static dispatch_source_t timer;

	if (strcmp(getprogname(), "MobileSMS") == 0) {
		messages_app();
		return;
	}
	if (bb_native_this_boot()) {
		/* Route B (bb=1): stock CommCenter owns SMS; keep only the apsd deadlock guard in imagent. */
		if (strcmp(getprogname(), "imagent") == 0) {
			install_aps_bypass();
			install_apsd_xpc_guard();
			install_default_text_app_hooks();
		}
		return;
	}
	if (!modem_this_boot()) {
		return;
	}
	if (strstr(getprogname(), "BlastDoorService") != NULL) {
		/* the kernel's mini sandbox answers its start check (sandbox_blastdoor); nothing to do here */
		say("BlastDoor: its sandbox check is answered by the kernel");
		return;
	}
	if (strcmp(getprogname(), "IMDPersistenceAgent") == 0) {
		install_xpc_tracer();
		pthread_t th;
		if (pthread_create(&th, NULL, sms_watchdog_thread, (void *)"IMDPersist-6s") == 0) {
			pthread_detach(th);
		}
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			sms_main_ticked = 1;
		});
		say("IMDPersistenceAgent: tracer active");
		return;
	}
	if (strcmp(getprogname(), "imagent") != 0) {
		return;
	}
	install_aps_bypass();
	install_apsd_xpc_guard();
	install_default_text_app_hooks();
	install_xpc_tracer();
	pending = [NSMutableDictionary dictionary];
	carry = [NSMutableData data];
	timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
	dispatch_source_set_event_handler(timer, ^{
		static BOOL hooked;
		static unsigned ticks;
		Class sms = objc_getClass("SMSServiceSession");
		sms_main_ticked++;

		/* (the SMS plug-in loads late: looked for during the first three minutes) */
		if (!hooked && sms != Nil && ticks++ < 90) {
			BOOL a = replace(sms, "sendMessage:toChat:style:", (IMP)my_send3, &orig_send3);
			BOOL b = replace(sms, "sendMessage:toChat:style:account:", (IMP)my_send4, &orig_send4);

			BOOL c = replace(sms, "sendMessage:toChatID:identifier:style:", (IMP)my_send_id4, &orig_send_id4);
			BOOL d = replace(sms, "sendMessage:toChatID:identifier:style:account:", (IMP)my_send_id5, &orig_send_id5);
			BOOL e = replace(sms, "sendMessageFromIMMessageItem:forChat:chat:style:", (IMP)my_send_item, &orig_send_item);
			BOOL f = replace(sms, "processMessageForSending:toChat:style:allowWatchdog:completionBlock:", (IMP)my_process,
			                 &orig_process);
			BOOL g = replace(sms, "makeSenderFor:forChat:chatStyle:recipients:", (IMP)my_make_sender, &orig_make_sender);

			hooked = a || b || c || d || e;
			say("sending through the kernel: sendMessage:toChat:style: %s, ...account: %s, toChatID:identifier: %s/%s, "
			    "FromIMMessageItem: %s; traced: processMessageForSending %s, makeSenderFor %s",
			    a ? "taken" : "-", b ? "taken" : "-", c ? "taken" : "-", d ? "taken" : "-", e ? "taken" : "-",
			    f ? "yes" : "-", g ? "yes" : "-");
		}
		poll_device();
	});
	dispatch_resume(timer);
	{
		pthread_t th;
		if (pthread_create(&th, NULL, sms_watchdog_thread, (void *)"imagent-6s") == 0) {
			pthread_detach(th);
		}
	}
	say("built in (libhakios-sms): texts from and to the modem (haotian /dev/hakios-sms)");
}
