/* SPDX-License-Identifier: MIT */
/*
 * hakios_nfcd_core.h -- Pure-C, host-testable CoreNFC policy, tag mapping & NCI helpers
 * for haotian (Xiaomi 15 Pro, SM8750, ST ST21NFC/ST54L @ 0x08) on iOS 26 (23G90).
 *
 * Verified against 23G90 CoreNFC.framework, NearField.framework and libnfshared.dylib:
 *   - Mach service: com.apple.nfcd.service.corenfc
 *   - Allowed session types: NDEFReader, TagReader, ISO15693Reader
 *   - Permanently blocked: VASReader, PaymentTagReader, CardSession, Apple Pay/SEP/EMV AIDs
 */
#ifndef _HAKIOS_NFCD_CORE_H_
#define _HAKIOS_NFCD_CORE_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

/*
 * CoreNFC feature bitmask policy (verified by disassembling 23G90 CoreNFC-366.9.1):
 *   0x01: NFCReaderSession.readingAvailable
 *   0x06: NFCNDEFReaderSession.readingAvailable (0x02 | 0x04)
 *   0x08: NFCISO15693ReaderSession.readingAvailable
 *   0x10: NFCTagReaderSession.readingAvailable
 * Permanently blocked (~0x1FULL):
 *   0x20: NFCVASReaderSession (Apple VAS)
 *   0x40: CardSession / HCE
 *   0x80: NFCPaymentTagReaderSession (Apple Pay / Payment)
 */
#define HKNFC_FEAT_READER_ALLOWED_MASK  0x1FULL

/* NearField NFTagTechnology bit values (verified against 23G90 NFTagInternal.m) */
#define HKNFC_NFTECH_A                  1u
#define HKNFC_NFTECH_B                  2u
#define HKNFC_NFTECH_F                  4u
#define HKNFC_NFTECH_ISO15693           8u

/*
 * NearField NFTagType values (verified by disassembling 23G90 CoreNFC-366.9.1
 * -[NFCTagReaderSession didDetectTags:connectedTagIndex:] & -[NFCMiFareTag initWithSession:tag:startupConfig:]):
 *   0x03 Generic 4A -> NFCISO7816Tag
 *   0x06 Generic 4B -> NFCISO7816Tag
 *   0x07 FeliCa     -> NFCFeliCaTag
 *   0x08 ISO15693   -> NFCISO15693Tag
 *   0x09 MiFare     -> NFCMiFareTag (NFCMiFareUnknown, incl. MIFARE Classic)
 *   0x0e MiFare UL  -> NFCMiFareTag (NFCMiFareUltralight)
 *   0x0f MiFare+    -> NFCMiFareTag (NFCMiFarePlus)
 *   0x10 DESFire    -> NFCMiFareTag (NFCMiFareDESFire)
 */
#define HKNFC_NFTYPE_GENERIC_A          1u
#define HKNFC_NFTYPE_GENERIC_3A         2u
#define HKNFC_NFTYPE_GENERIC_4A         3u
#define HKNFC_NFTYPE_GENERIC_B          4u
#define HKNFC_NFTYPE_GENERIC_3B         5u
#define HKNFC_NFTYPE_GENERIC_4B         6u
#define HKNFC_NFTYPE_FELICA             7u
#define HKNFC_NFTYPE_ISO15693           8u
#define HKNFC_NFTYPE_MIFARE             9u
#define HKNFC_NFTYPE_NFCIP              10u
#define HKNFC_NFTYPE_MIFARE_UL          14u
#define HKNFC_NFTYPE_MIFARE_PLUS        15u
#define HKNFC_NFTYPE_MIFARE_DESFIRE     16u

/* ST ST21NFC / ST54L proprietary MIFARE protocol code (from /odm/etc/libnfc-hal-st.conf) */
#define HKNFC_PROTO_ST_MIFARE           0x90u

/* NearField NFHardwareSupport values (verified against 23G90 NearField.framework) */
#define HKNFC_HWSUPPORT_UNKNOWN         1u
#define HKNFC_HWSUPPORT_SUPPORTED       2u
#define HKNFC_HWSUPPORT_UNSUPPORTED     4u

/* NearField radioEnableState values (verified against 23G90 NearField.framework) */
#define HKNFC_RADIO_STATE_ENABLED       1
#define HKNFC_RADIO_STATE_DISABLED      2

/* NearField NFNdefAvailability values */
#define HKNFC_NDEF_NOT_SUPPORTED        1u
#define HKNFC_NDEF_READ_WRITE           2u
#define HKNFC_NDEF_READ_ONLY            3u

struct hknfc_tag_meta {
	uint32_t technology;
	uint32_t type;
	bool     ndef_capable;
};

static inline uint32_t
hknfc_hw_support_state(bool hw_node_present)
{
	return hw_node_present ? HKNFC_HWSUPPORT_SUPPORTED : HKNFC_HWSUPPORT_UNSUPPORTED;
}

static inline int
hknfc_hw_radio_state(bool hw_node_present)
{
	return hw_node_present ? HKNFC_RADIO_STATE_ENABLED : HKNFC_RADIO_STATE_DISABLED;
}

/*
 * Phase 4B com.apple.nfcd.hwmanager session allow-list:
 * ONLY plain tag reader sessions (Control Center NFC Tag Reader / Shortcuts / NearField reader)
 * are allowed; all SE, Apple Pay, Express Transit, HCE, CarKey, LPEM, and FieldDetect sessions
 * are permanently blocked.
 */
static inline bool
hknfc_hwmanager_session_allowed(const char *selector_name)
{
	if (selector_name == NULL) {
		return false;
	}
	return strcmp(selector_name, "queueReaderSessionInternal:sessionAttribute:completion:") == 0;
}

static inline bool
hknfc_features_supported(uint64_t feature_mask, bool hw_node_present)
{
	if (!hw_node_present || feature_mask == 0ULL) {
		return false;
	}
	return (feature_mask & ~HKNFC_FEAT_READER_ALLOWED_MASK) == 0ULL;
}

static inline bool
hknfc_session_type_allowed(const char *type_str)
{
	if (type_str == NULL) {
		return false;
	}
	return strcmp(type_str, "NDEFReader") == 0 ||
	       strcmp(type_str, "TagReader") == 0 ||
	       strcmp(type_str, "ISO15693Reader") == 0;
}

static inline void
hknfc_map_nci_tag(uint8_t rf_tech_mode, uint8_t rf_protocol, uint8_t sak,
                  struct hknfc_tag_meta *out)
{
	if (out == NULL) {
		return;
	}
	memset(out, 0, sizeof(*out));

	if (rf_tech_mode == 0x00u) { /* NFC-A */
		out->technology = HKNFC_NFTECH_A;
		if (rf_protocol == 0x04u) { /* ISO-DEP */
			out->type = HKNFC_NFTYPE_GENERIC_4A;
			out->ndef_capable = true;
		} else if (rf_protocol == 0x02u) { /* T2T / MIFARE UL / NTAG */
			out->type = HKNFC_NFTYPE_MIFARE_UL;
			out->ndef_capable = true;
		} else if (rf_protocol == HKNFC_PROTO_ST_MIFARE ||
		           sak == 0x08u || sak == 0x18u || sak == 0x09u) {
			/* 23G90 NFCTagReaderSession wraps 0x09/0x0e/0x0f/0x10 as NFCMiFareTag */
			out->type = HKNFC_NFTYPE_MIFARE;
			out->ndef_capable = false;
		} else {
			out->type = HKNFC_NFTYPE_MIFARE;
			out->ndef_capable = false;
		}
	} else if (rf_tech_mode == 0x01u) { /* NFC-B */
		out->technology = HKNFC_NFTECH_B;
		if (rf_protocol == 0x04u) {
			out->type = HKNFC_NFTYPE_GENERIC_4B;
			out->ndef_capable = true;
		} else {
			out->type = HKNFC_NFTYPE_GENERIC_B;
			out->ndef_capable = false;
		}
	} else if (rf_tech_mode == 0x02u) { /* NFC-F (FeliCa) */
		out->technology = HKNFC_NFTECH_F;
		out->type = HKNFC_NFTYPE_FELICA;
		out->ndef_capable = (rf_protocol == 0x03u);
	} else if (rf_tech_mode == 0x06u) { /* NFC-V (ISO 15693) */
		out->technology = HKNFC_NFTECH_ISO15693;
		out->type = HKNFC_NFTYPE_ISO15693;
		out->ndef_capable = (rf_protocol == 0x06u);
	} else {
		out->technology = HKNFC_NFTECH_A;
		out->type = HKNFC_NFTYPE_GENERIC_A;
		out->ndef_capable = false;
	}
}

/* NCI 2.0 RF_DEACTIVATE_CMD (0x03 = Discovery) to re-enter polling after a tag read */
static inline void
hknfc_build_rf_deactivate_discovery(uint8_t cmd[4])
{
	cmd[0] = 0x21u;
	cmd[1] = 0x06u;
	cmd[2] = 0x01u;
	cmd[3] = 0x03u;
}

/*
 * Guard raw transceive buffers against Apple Pay / SEP / Stockholm eSE / EMV / HomeKey / VAS
 * SELECT-by-DF-Name APDUs (INS=0xA4, P1=0x04, both short and extended Lc).
 * Caller supplies the existing rwnfc_aid_is_blocked() predicate.
 */
static inline bool
hknfc_transceive_is_blocked(const uint8_t *buf, size_t len,
                            bool (*aid_blocked_fn)(const uint8_t *, size_t))
{
	if (buf == NULL || aid_blocked_fn == NULL || len < 6u) {
		return false;
	}
	if (buf[1] == 0xa4u && buf[2] == 0x04u) {
		size_t aid_off = 5u;
		size_t aid_len = buf[4];
		if (buf[4] == 0x00u && len >= 8u) {
			aid_off = 7u;
			aid_len = ((size_t)buf[5] << 8) | (size_t)buf[6];
		}
		if (aid_len <= len - aid_off && aid_blocked_fn(buf + aid_off, aid_len)) {
			return true;
		}
	}
	return false;
}

#endif /* _HAKIOS_NFCD_CORE_H_ */
