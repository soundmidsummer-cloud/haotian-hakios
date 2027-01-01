#!/usr/bin/env python3
"""Host regression tests for SM8750 ST21NFC driver (nfc_sm8750.c) and userspace bridge (tools/nfc_bridge.c)."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

DRIVER_TEST_C = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "nfc_sm8750.h"

struct mock_hw {
	/* Read-only bus/pin state */
	bool sda_high;
	bool scl_high;
	bool ven_level;
	bool clkreq_level;
	bool irq_level;
	uint32_t egpio_mask;
	struct rwnfc_bus_diag_ro diag;
	int st21_probe_rc;
	int probe_ro_calls;
	uint8_t last_probe_addr;

	/* Reset / power / bus standby trace */
	int ven_edges;
	bool ven_hist[32];
	uint32_t delay_hist[32];
	int delay_calls;
	uint32_t total_delay_ms;
	int bus_standby_calls;

	/* I2C TX/RX scripting */
	uint8_t rx_stream[64][RWNFC_NCI_MAX_FRAME];
	uint32_t rx_lens[64];
	int rx_rcs[64];
	int rx_head;
	int rx_tail;
	int tx_count;
	uint8_t last_tx[RWNFC_NCI_MAX_FRAME];
	uint32_t last_tx_len;
	int fail_tx_until;
};

static void mock_push_rx(struct mock_hw *m, const uint8_t *data, uint32_t len, int rc) {
	assert(m->rx_tail < 64);
	if (len > 0u) {
		memcpy(m->rx_stream[m->rx_tail], data, len);
	}
	m->rx_lens[m->rx_tail] = len;
	m->rx_rcs[m->rx_tail] = rc;
	m->rx_tail++;
}

static void mock_push_frame(struct mock_hw *m, const uint8_t *frame, uint32_t len) {
	assert(len >= 3u);
	mock_push_rx(m, frame, 3u, 0);
	if (len > 3u) {
		mock_push_rx(m, frame + 3u, len - 3u, 0);
	}
}

static int mock_i2c_write(void *cookie, uint8_t addr, const uint8_t *buf, uint32_t len) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	assert(addr == RWNFC_I2C_ADDR_ST21NFC);
	m->tx_count++;
	if (m->tx_count <= m->fail_tx_until) {
		return -EIO;
	}
	memcpy(m->last_tx, buf, len);
	m->last_tx_len = len;
	return 0;
}

static int mock_i2c_read(void *cookie, uint8_t addr, uint8_t *buf, uint32_t len) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	assert(addr == RWNFC_I2C_ADDR_ST21NFC);
	if (m->rx_head >= m->rx_tail) {
		return -EIO;
	}
	int rc = m->rx_rcs[m->rx_head];
	uint32_t avail = m->rx_lens[m->rx_head];
	if (rc == 0) {
		assert(avail == len);
		memcpy(buf, m->rx_stream[m->rx_head], len);
	}
	m->rx_head++;
	return rc;
}

static void mock_set_ven(void *cookie, bool high) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	m->ven_level = high;
	if (m->ven_edges < 32) {
		m->ven_hist[m->ven_edges++] = high;
	}
}

static bool mock_get_irq(void *cookie) {
	return ((struct mock_hw *)cookie)->irq_level;
}

static bool mock_get_clkreq(void *cookie) {
	return ((struct mock_hw *)cookie)->clkreq_level;
}

static void mock_delay_ms(void *cookie, uint32_t ms) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	if (m->delay_calls < 32) {
		m->delay_hist[m->delay_calls] = ms;
	}
	m->delay_calls++;
	m->total_delay_ms += ms;
}

static int mock_i2c_probe_ro(void *cookie, uint8_t addr) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	m->probe_ro_calls++;
	m->last_probe_addr = addr;
	return m->st21_probe_rc;
}

static bool mock_get_ven(void *cookie) {
	return ((struct mock_hw *)cookie)->ven_level;
}

static void mock_get_bus_lines(void *cookie, bool *sda, bool *scl, uint32_t *egpio) {
	struct mock_hw *m = (struct mock_hw *)cookie;
	if (sda) *sda = m->sda_high;
	if (scl) *scl = m->scl_high;
	if (egpio) *egpio = m->egpio_mask;
}

static void mock_get_bus_diag(void *cookie, struct rwnfc_bus_diag_ro *out) {
	*out = ((struct mock_hw *)cookie)->diag;
}

static void mock_bus_standby(void *cookie) {
	((struct mock_hw *)cookie)->bus_standby_calls++;
}

static struct rwnfc_ops make_ops(struct mock_hw *m) {
	struct rwnfc_ops ops;
	memset(&ops, 0, sizeof(ops));
	ops.cookie = m;
	ops.i2c_write = mock_i2c_write;
	ops.i2c_read = mock_i2c_read;
	ops.set_ven = mock_set_ven;
	ops.get_irq = mock_get_irq;
	ops.get_clkreq = mock_get_clkreq;
	ops.delay_ms = mock_delay_ms;
	ops.i2c_probe_ro = mock_i2c_probe_ro;
	ops.get_ven = mock_get_ven;
	ops.get_bus_lines = mock_get_bus_lines;
	ops.get_bus_diag = mock_get_bus_diag;
	ops.bus_standby = mock_bus_standby;
	return ops;
}

static void test_tlmm_helpers(void) {
	uint32_t island_pad = RWNFC_TLMM_CFG_EGPIO_PRESENT | RWNFC_TLMM_CFG_PULL_DOWN;
	uint32_t claimed = rwnfc_tlmm_claim_apss_cfg(island_pad, RWNFC_TLMM_CFG_PULL_NONE | RWNFC_TLMM_CFG_OE);
	assert((claimed & RWNFC_TLMM_CFG_EGPIO_PRESENT) != 0u);
	assert((claimed & RWNFC_TLMM_CFG_EGPIO_ENABLE) != 0u);
	assert((claimed & RWNFC_TLMM_CFG_OE) != 0u);
	assert((claimed & 3u) == RWNFC_TLMM_CFG_PULL_NONE);

	/* APSS-only pad (e.g. GPIO75 IRQ) must never receive EGPIO bits */
	uint32_t apss_pad = RWNFC_TLMM_CFG_PULL_DOWN;
	uint32_t irq_cfg = rwnfc_tlmm_claim_apss_cfg(apss_pad,
	    RWNFC_TLMM_CFG_PULL_DOWN | RWNFC_TLMM_CFG_EGPIO_ENABLE);
	assert((irq_cfg & (RWNFC_TLMM_CFG_EGPIO_PRESENT | RWNFC_TLMM_CFG_EGPIO_ENABLE)) == 0u);
	assert((irq_cfg & 3u) == RWNFC_TLMM_CFG_PULL_DOWN);

	/* Open-drain I2C lines: high = input + PULL_UP + I2C_PULL; low = +OE */
	uint32_t sda_hi = rwnfc_tlmm_i2c_line_cfg(island_pad, true);
	uint32_t sda_lo = rwnfc_tlmm_i2c_line_cfg(island_pad, false);
	assert((sda_hi & RWNFC_TLMM_CFG_OE) == 0u);
	assert((sda_hi & RWNFC_TLMM_CFG_I2C_PULL) != 0u);
	assert((sda_hi & 3u) == RWNFC_TLMM_CFG_PULL_UP);
	assert((sda_lo & RWNFC_TLMM_CFG_OE) != 0u);
	assert((sda_lo & RWNFC_TLMM_CFG_EGPIO_ENABLE) != 0u);
}

static void test_probe_ro_diag_states(void) {
	struct mock_hw m;
	struct rwnfc_ctx ctx;
	struct rwnfc_probe_ro pr;
	struct rwnfc_bus_diag_ro diag;
	char buf[256];

	/* 1. Standby idle (VEN=0, SDA=1, SCL=1): 0 VEN toggles, 0 I2C probes/writes */
	memset(&m, 0, sizeof(m));
	m.sda_high = true;
	m.scl_high = true;
	m.ven_level = false;
	m.egpio_mask = 0x0fu;
	m.diag.valid = 1u;
	m.diag.egpio_ap_mask = 0x1fu; /* bit4 must be masked off because egpio_mask lacks bit4 */
	m.diag.i2c_pull_mask = 0x03u;
	m.diag.ese_nreset_level = 1u;
	struct rwnfc_ops ops = make_ops(&m);
	rwnfc_ctx_init(&ctx, &ops);
	assert(rwnfc_probe_ro_diag(&ctx, &pr, &diag) == 0);
	assert(pr.i2c_writes == 0u && m.probe_ro_calls == 0 && m.ven_edges == 0 && m.tx_count == 0);
	assert(diag.egpio_ap_mask == 0x0fu);
	assert(strcmp(rwnfc_probe_ro_state(&pr, &diag), "standby_idle") == 0);
	assert(rwnfc_format_probe_ro_diag(&pr, &diag, buf, sizeof(buf)) > 0);
	assert(strstr(buf, "state=standby_idle") != NULL && strstr(buf, "i2c_wr=0") != NULL);

	/* 2. Standby Island eGPIO ownership */
	m.sda_high = false;
	m.scl_high = false;
	m.diag.egpio_ap_mask = 0x00u;
	assert(rwnfc_probe_ro_diag(&ctx, &pr, &diag) == 0);
	assert(strcmp(rwnfc_probe_ro_state(&pr, &diag), "standby_egpio_island") == 0);

	/* 3. Standby unpulled */
	m.egpio_mask = 0x00u;
	m.diag.i2c_pull_mask = 0x00u;
	assert(rwnfc_probe_ro_diag(&ctx, &pr, &diag) == 0);
	assert(strcmp(rwnfc_probe_ro_state(&pr, &diag), "standby_unpulled") == 0);

	/* 4. Standby rail-gated */
	m.diag.i2c_pull_mask = 0x03u;
	assert(rwnfc_probe_ro_diag(&ctx, &pr, &diag) == 0);
	assert(strcmp(rwnfc_probe_ro_state(&pr, &diag), "standby_rail_gated") == 0);

	/* 5. Already powered (VEN=1, SDA=1, SCL=1): probes 0x08 read-only ONLY */
	m.ven_level = true;
	m.sda_high = true;
	m.scl_high = true;
	m.st21_probe_rc = 0;
	assert(rwnfc_probe_ro_diag(&ctx, &pr, &diag) == 0);
	assert(m.probe_ro_calls == 1 && m.last_probe_addr == RWNFC_I2C_ADDR_ST21NFC);
	assert(pr.st21_ack == 1u && pr.sn300_ack == 0u && pr.i2c_writes == 0u);
	assert(strcmp(rwnfc_probe_ro_state(&pr, &diag), "active_st21") == 0);
}

static void test_double_pulse_and_standby(void) {
	struct mock_hw m;
	struct rwnfc_ctx ctx;
	memset(&m, 0, sizeof(m));
	struct rwnfc_ops ops = make_ops(&m);
	rwnfc_ctx_init(&ctx, &ops);

	/* ST21NFC double pulse: LOW(10) -> HIGH(10) -> LOW(10) -> HIGH(20) = 50ms, 0 bus_standby */
	assert(rwnfc_hw_reset(&ctx, RWNFC_CHIP_ST_ST21) == 0);
	assert(m.ven_edges == 4);
	assert(m.ven_hist[0] == false && m.ven_hist[1] == true &&
	       m.ven_hist[2] == false && m.ven_hist[3] == true);
	assert(m.delay_calls == 4 && m.total_delay_ms == 50u);
	assert(m.delay_hist[0] == 10u && m.delay_hist[1] == 10u &&
	       m.delay_hist[2] == 10u && m.delay_hist[3] == 20u);
	assert(m.bus_standby_calls == 0);
	assert(ctx.powered == true);

	/* Power-down drives VEN low AND restores standby bus once */
	assert(rwnfc_power_down(&ctx) == 0);
	assert(m.ven_level == false && m.bus_standby_calls == 1 && ctx.powered == false);
}

static void test_st21_idle_retry_and_auto_probe(void) {
	struct mock_hw m;
	struct rwnfc_ctx ctx;
	memset(&m, 0, sizeof(m));
	m.irq_level = true;
	struct rwnfc_ops ops = make_ops(&m);
	rwnfc_ctx_init(&ctx, &ops);
	ctx.chip_type = RWNFC_CHIP_ST_ST21;
	ctx.i2c_addr = RWNFC_I2C_ADDR_ST21NFC;

	/* 25 consecutive 0x7E 0x7E 0x7E idle headers (> old 16-try limit) before valid frame */
	static const uint8_t idle3[3] = { 0x7eu, 0x7eu, 0x7eu };
	for (int i = 0; i < 25; i++) {
		mock_push_rx(&m, idle3, 3u, 0);
	}
	static const uint8_t rsp_ok[4] = { 0x40u, 0x00u, 0x01u, 0x00u };
	mock_push_frame(&m, rsp_ok, sizeof(rsp_ok));

	uint8_t out[RWNFC_NCI_MAX_FRAME];
	uint32_t out_len = 0u;
	assert(rwnfc_recv_frame(&ctx, out, sizeof(out), &out_len, 100u) == 0);
	assert(out_len == 4u && memcmp(out, rsp_ok, 4u) == 0);

	/* Non-blocking timeout_ms=0 with 0x7E returns -EAGAIN immediately with 0 sleeps */
	m.delay_calls = 0;
	mock_push_rx(&m, idle3, 3u, 0);
	assert(rwnfc_recv_frame(&ctx, out, sizeof(out), &out_len, 0u) == -EAGAIN);
	assert(m.delay_calls == 0);

	/* Full auto_probe: attempt 1 TX NACK -> attempt 2 wakes ST21NFC NCI 2.0 */
	memset(&m, 0, sizeof(m));
	m.irq_level = false;
	m.fail_tx_until = 1; /* first CORE_RESET_CMD fails, triggers 2nd attempt */
	ops = make_ops(&m);
	rwnfc_ctx_init(&ctx, &ops);
	assert(strcmp(rwnfc_mode_name(&ctx), "standby") == 0);

	/* Attempt 2 responses: CORE_RESET_RSP + CORE_RESET_NTF (NCI 2.0, MFR ST=0x02) + CORE_INIT_RSP */
	static const uint8_t reset_rsp[4] = { 0x40u, 0x00u, 0x01u, 0x00u };
	static const uint8_t reset_ntf[11] = {
		0x60u, 0x00u, 0x08u, 0x02u, 0x00u, 0x20u, RWNFC_MFR_ST, 0x03u, 0x54u, 0x4cu, 0x01u
	};
	static const uint8_t init_rsp[12] = {
		0x40u, 0x01u, 0x09u, 0x00u, 0x11u, 0x22u, 0x33u, 0x44u, 0x02u, 0x00u, 0x01u, 0xffu
	};
	mock_push_frame(&m, reset_rsp, sizeof(reset_rsp));
	mock_push_frame(&m, reset_ntf, sizeof(reset_ntf));
	mock_push_frame(&m, init_rsp, sizeof(init_rsp));
	/* Keep IRQ high for receives (spontaneous drain on attempt 1 gets EIO cleanly, then attempt 2 works) */
	ops.get_irq = NULL;
	rwnfc_ctx_init(&ctx, &ops);
	assert(rwnfc_auto_probe_and_init(&ctx) == 0);
	assert(ctx.chip_type == RWNFC_CHIP_ST_ST21 && ctx.i2c_addr == 0x08u);
	assert(ctx.nci_ready && ctx.nci_version == 0x20u && ctx.mfr_id == RWNFC_MFR_ST);
	assert(ctx.mfr_info_len == 3u && ctx.nfcc_features == 0x44332211u && ctx.max_ctrl_payload == 0xffu);
	assert(strcmp(rwnfc_mode_name(&ctx), "active") == 0);
	assert(m.bus_standby_calls == 0);

	/* Start discovery fallback: 4-tech map rejected -> 2-tech map ok; 4-tech disc rejected -> 2-tech disc ok */
	static const uint8_t map_rej[4] = { 0x41u, 0x00u, 0x01u, RWNFC_STATUS_REJECTED };
	static const uint8_t map_ok[4]  = { 0x41u, 0x00u, 0x01u, RWNFC_STATUS_OK };
	static const uint8_t disc_rej[4] = { 0x41u, 0x03u, 0x01u, RWNFC_STATUS_REJECTED };
	static const uint8_t disc_ok[4]  = { 0x41u, 0x03u, 0x01u, RWNFC_STATUS_OK };
	mock_push_frame(&m, map_rej, sizeof(map_rej));
	mock_push_frame(&m, map_ok, sizeof(map_ok));
	mock_push_frame(&m, disc_rej, sizeof(disc_rej));
	mock_push_frame(&m, disc_ok, sizeof(disc_ok));
	assert(rwnfc_start_discovery(&ctx) == 0);
	assert(ctx.polling == true);

	/* Tag activation (NFC-A ISO-DEP with 4-byte UID + ATS) */
	static const uint8_t act_a[] = {
		0x61u, 0x05u, 22u,
		1u, RWNFC_IFACE_ISO_DEP, RWNFC_PROTO_ISO_DEP, RWNFC_TECH_A_PASSIVE_POLL,
		0xffu, 1u,
		9u, 0x00u, 0x04u, 4u, 0xdeu, 0xadu, 0xbeu, 0xefu, 1u, 0x20u,
		0x00u, 0x00u, 0x00u,
		2u, 0x78u, 0x80u
	};
	mock_push_frame(&m, act_a, sizeof(act_a));
	assert(rwnfc_poll_once(&ctx, 50u) == 0);
	assert(ctx.tags_seen == 1u && ctx.last_tag.valid == 1u);
	assert(ctx.last_tag.uid_len == 4u && ctx.last_tag.uid[0] == 0xdeu && ctx.last_tag.sak == 0x20u);
	assert(ctx.last_tag.ats_len == 2u && ctx.last_tag.ats[0] == 0x78u);

	/* RF_DEACTIVATE_NTF (Discovery) clears tag but keeps polling=true */
	static const uint8_t deact_ntf[5] = { 0x61u, 0x06u, 0x02u, RWNFC_DEACT_TYPE_DISCOVERY, 0x00u };
	mock_push_frame(&m, deact_ntf, sizeof(deact_ntf));
	assert(rwnfc_poll_once(&ctx, 50u) == 0);
	assert(ctx.last_tag.valid == 0u && ctx.polling == true && ctx.deact_count == 1u);

	/* Release cleanup stops discovery, powers down VEN, and restores standby bus */
	static const uint8_t deact_rsp[4] = { 0x41u, 0x06u, 0x01u, 0x00u };
	mock_push_frame(&m, deact_rsp, sizeof(deact_rsp));
	rwnfc_release_cleanup(&ctx);
	assert(!ctx.polling && !ctx.powered && !ctx.nci_ready && m.bus_standby_calls == 1);

	/* Probe failure leaves chip powered down and bus restored */
	memset(&m, 0, sizeof(m));
	m.fail_tx_until = 10;
	ops = make_ops(&m);
	ops.get_irq = NULL;
	rwnfc_ctx_init(&ctx, &ops);
	assert(rwnfc_auto_probe_and_init(&ctx) == -ENODEV);
	assert(!ctx.powered && !ctx.nci_ready && m.ven_level == false && m.bus_standby_calls == 1);
	assert(strcmp(rwnfc_mode_name(&ctx), "probed_none") == 0);
}

int main(void) {
	test_tlmm_helpers();
	test_probe_ro_diag_states();
	test_double_pulse_and_standby();
	test_st21_idle_retry_and_auto_probe();
	printf("nfc_sm8750 host tests: ALL PASS\n");
	return 0;
}
'''

BRIDGE_TEST_C = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define NFCD_BRIDGE_HOST_TEST 1
#include "nfc_bridge.c"
#include "hakios_nfcd_core.h"

struct mock_bridge {
	uint8_t tx_log[32][RWNFC_NCI_MAX_FRAME];
	uint16_t tx_lens[32];
	int tx_cnt;
	uint8_t rx_q[32][RWNFC_NCI_MAX_FRAME];
	uint16_t rx_lens[32];
	int rx_head;
	int rx_tail;
};

static void mb_push(struct mock_bridge *mb, const uint8_t *frame, uint16_t len) {
	assert(mb->rx_tail < 32);
	memcpy(mb->rx_q[mb->rx_tail], frame, len);
	mb->rx_lens[mb->rx_tail] = len;
	mb->rx_tail++;
}

static int mb_xchg(void *cookie, const uint8_t *tx, uint16_t tx_len,
                   uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms) {
	(void)timeout_ms;
	struct mock_bridge *mb = (struct mock_bridge *)cookie;
	assert(mb->tx_cnt < 32);
	memcpy(mb->tx_log[mb->tx_cnt], tx, tx_len);
	mb->tx_lens[mb->tx_cnt] = tx_len;
	mb->tx_cnt++;
	if (mb->rx_head >= mb->rx_tail) return -EIO;
	uint16_t l = mb->rx_lens[mb->rx_head];
	assert(l <= rx_cap);
	memcpy(rx, mb->rx_q[mb->rx_head], l);
	*rx_len = l;
	mb->rx_head++;
	return 0;
}

static int mb_recv(void *cookie, uint8_t *rx, uint16_t rx_cap, uint16_t *rx_len, uint32_t timeout_ms) {
	(void)timeout_ms;
	struct mock_bridge *mb = (struct mock_bridge *)cookie;
	if (mb->rx_head >= mb->rx_tail) return -ETIMEDOUT;
	uint16_t l = mb->rx_lens[mb->rx_head];
	assert(l <= rx_cap);
	memcpy(rx, mb->rx_q[mb->rx_head], l);
	*rx_len = l;
	mb->rx_head++;
	return 0;
}

static void test_apple_pay_and_emv_hard_block(void) {
	struct mock_bridge mb;
	memset(&mb, 0, sizeof(mb));
	struct rwnfc_bridge_ops ops = { .cookie = &mb, .nci_xchg = mb_xchg, .nci_recv = mb_recv };
	struct rwnfc_bridge_ctx b;
	rwnfc_bridge_init(&b, &ops, 255u);

	/* Blocked AIDs: Visa, MC, Amex, JCB, GP ISD, Discover, CUP, HomeKey, 2PAY, 1PAY, OSE.VAS */
	static const struct { const uint8_t aid[14]; uint32_t len; } blocked[] = {
		{ { 0xa0, 0x00, 0x00, 0x00, 0x03, 0x10, 0x10 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x00, 0x04, 0x10, 0x10 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x00, 0x25, 0x01 }, 6 },
		{ { 0xa0, 0x00, 0x00, 0x00, 0x65, 0x10, 0x10 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x01, 0x51, 0x00, 0x00 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x01, 0x52, 0x30, 0x10 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x03, 0x33, 0x01, 0x01 }, 7 },
		{ { 0xa0, 0x00, 0x00, 0x08, 0x58, 0x01, 0x01 }, 7 },
		{ { '2','P','A','Y','.','S','Y','S','.','D','D','F','0','1' }, 14 },
		{ { '1','P','A','Y','.','S','Y','S','.','D','D','F','0','1' }, 14 },
		{ { 'O','S','E','.','V','A','S','.','0','1' }, 10 },
	};
	for (size_t i = 0; i < sizeof(blocked) / sizeof(blocked[0]); i++) {
		uint8_t cmd[32];
		uint32_t clen = 0u;
		struct rwnfc_apdu_rsp rsp;
		assert(rwnfc_apdu_build(0x00, 0xa4, 0x04, 0x00, blocked[i].aid, blocked[i].len, 0,
		                        cmd, sizeof(cmd), &clen) == 0);
		assert(rwnfc_apdu_transceive(&b, cmd, clen, &rsp, 100u) == -EPERM);
	}
	/* Extended Lc SELECT for Visa must ALSO be blocked with 0 wire TX */
	uint8_t ext_visa[] = { 0x00, 0xa4, 0x04, 0x00, 0x00, 0x00, 0x07,
	                       0xa0, 0x00, 0x00, 0x00, 0x03, 0x10, 0x10 };
	struct rwnfc_apdu_rsp rsp;
	assert(rwnfc_apdu_transceive(&b, ext_visa, sizeof(ext_visa), &rsp, 100u) == -EPERM);
	assert(b.blocked_aid_hits == 12u);
	assert(mb.tx_cnt == 0); /* ZERO bytes touched the RF link */

	/* Standard T4T NDEF AID is allowed */
	static const uint8_t ndef_aid[7] = { 0xd2, 0x76, 0x00, 0x00, 0x85, 0x01, 0x01 };
	assert(!rwnfc_aid_is_blocked(ndef_aid, sizeof(ndef_aid)));
}

static void test_pbf_and_apdu_chaining(void) {
	struct mock_bridge mb;
	memset(&mb, 0, sizeof(mb));
	struct rwnfc_bridge_ops ops = { .cookie = &mb, .nci_xchg = mb_xchg, .nci_recv = mb_recv };
	struct rwnfc_bridge_ctx b;
	rwnfc_bridge_init(&b, &ops, 16u); /* force segmentation on >16 B */

	/* 20-byte TX splits into 16B (PBF=1 -> credits) + 4B (PBF=0 -> credits + RX PBF=1 + RX PBF=0) */
	uint8_t tx[20];
	for (int i = 0; i < 20; i++) tx[i] = (uint8_t)(0x40 + i);
	uint8_t credits[6] = { 0x60, 0x06, 0x03, 0x01, 0x00, 0x01 };
	uint8_t rx1[7] = { RWNFC_NCI_PBF_BIT, 0x00, 0x04, 'H', 'A', 'K', 'I' };
	uint8_t rx2[5] = { 0x00, 0x00, 0x02, 'O', 'S' };
	mb_push(&mb, credits, sizeof(credits));
	mb_push(&mb, credits, sizeof(credits));
	mb_push(&mb, rx1, sizeof(rx1));
	mb_push(&mb, rx2, sizeof(rx2));

	uint8_t out[32];
	uint32_t out_len = 0u;
	assert(rwnfc_nci_data_transceive(&b, tx, sizeof(tx), out, sizeof(out), &out_len, 100u) == 0);
	assert(out_len == 6u && memcmp(out, "HAKIOS", 6u) == 0);
	assert(b.data_tx_pkts == 2u && b.data_rx_pkts == 2u && b.rf_credits == 3u);

	/* SW1=0x6C Le retry followed by SW1=0x61 GET RESPONSE chaining */
	memset(&mb, 0, sizeof(mb));
	rwnfc_bridge_init(&b, &ops, 255u);
	uint8_t r_6c[5] = { 0x00, 0x00, 0x02, 0x6c, 0x04 };
	uint8_t r_61[7] = { 0x00, 0x00, 0x04, 0xaa, 0xbb, 0x61, 0x02 };
	uint8_t r_90[7] = { 0x00, 0x00, 0x04, 0xcc, 0xdd, 0x90, 0x00 };
	mb_push(&mb, r_6c, sizeof(r_6c));
	mb_push(&mb, r_61, sizeof(r_61));
	mb_push(&mb, r_90, sizeof(r_90));

	uint8_t cmd[5] = { 0x00, 0xb0, 0x00, 0x00, 0x01 };
	struct rwnfc_apdu_rsp arsp;
	assert(rwnfc_apdu_transceive(&b, cmd, sizeof(cmd), &arsp, 100u) == 0);
	assert(arsp.sw1 == 0x90u && arsp.sw2 == 0x00u && arsp.data_len == 4u);
	assert(arsp.data[0] == 0xaa && arsp.data[1] == 0xbb &&
	       arsp.data[2] == 0xcc && arsp.data[3] == 0xdd);
}

static void test_ndef_t3t_and_ipc_standby(void) {
	/* NDEF URI + Text roundtrip */
	uint8_t ndef[128];
	uint32_t nlen = 0u;
	struct rwnfc_ndef_parsed parsed;
	assert(rwnfc_encode_ndef_uri("https://github.com/soundmidsummer-cloud", ndef, sizeof(ndef), &nlen) == 0);
	assert(rwnfc_parse_ndef_tlv(ndef, nlen, &parsed) && parsed.valid);
	assert(strcmp(parsed.type, "U") == 0);
	assert(strcmp(parsed.text, "https://github.com/soundmidsummer-cloud") == 0);

	assert(rwnfc_encode_ndef_text("zh", "Xiaomi15Pro", ndef, sizeof(ndef), &nlen) == 0);
	assert(rwnfc_parse_ndef_tlv(ndef, nlen, &parsed) && parsed.valid);
	assert(strcmp(parsed.type, "T") == 0 && strcmp(parsed.text, "Xiaomi15Pro") == 0);

	/* T3T FeliCa AIB checksum build/parse + corruption detection */
	struct rwnfc_t3t_aib aib = { .ver = 0x10, .nbr = 4, .nbw = 2, .nmaxb = 16, .writef = 0, .rwflag = 1, .ln = 32 };
	uint8_t blk0[16];
	rwnfc_t3t_build_aib(&aib, blk0);
	struct rwnfc_t3t_aib out_aib;
	assert(rwnfc_t3t_parse_aib(blk0, &out_aib) && out_aib.ln == 32u && out_aib.rwflag == 1u);
	blk0[15] ^= 0x01u;
	assert(!rwnfc_t3t_parse_aib(blk0, &out_aib));

	/* IPC standby 0.00 Hz poll timeout, slot limits, oversize/NUL drop, blocked APDU */
	struct rwnfc_serve_state sv;
	rwnfc_serve_init(&sv, 1000ULL, 5000ULL, 3000ULL, 0ULL);
	assert(rwnfc_standby_poll_timeout_ms(&sv, 1000ULL, 0ULL) == -1); /* 0.00 Hz idle sleep */

	struct mock_bridge mb;
	memset(&mb, 0, sizeof(mb));
	struct rwnfc_bridge_ops ops = { .cookie = &mb, .nci_xchg = mb_xchg, .nci_recv = mb_recv };
	struct rwnfc_bridge_ctx b;
	rwnfc_bridge_init(&b, &ops, 255u);
	struct rwnfc_info_u info;
	memset(&info, 0, sizeof(info));

	int s0 = rwnfc_serve_accept_slot(&sv, 10, 1000ULL);
	assert(s0 == 0 && sv.active_clients == 1u);
	assert(rwnfc_standby_poll_timeout_ms(&sv, 1500ULL, 0ULL) == 4500);

	char resp[512];
	const char *cmd1 = "HWMANAGER\n";
	assert(rwnfc_serve_feed_client(&sv, 0u, (const uint8_t *)cmd1, strlen(cmd1), 1500ULL,
	                               &b, &info, resp, sizeof(resp)) > 0);
	assert(strstr(resp, "\"state\":\"standby\"") != NULL && strstr(resp, "\"applePayBlocked\":true") != NULL);

	const char *cmd2 = "APDU 00A4040007A0000000031010\n";
	assert(rwnfc_serve_feed_client(&sv, 0u, (const uint8_t *)cmd2, strlen(cmd2), 1600ULL,
	                               &b, &info, resp, sizeof(resp)) > 0);
	assert(strstr(resp, "blocked_aid") != NULL && mb.tx_cnt == 0);

	/* NUL injection rejected */
	uint8_t bad[4] = { 'P', 0, 'N', '\n' };
	assert(rwnfc_serve_feed_client(&sv, 0u, bad, sizeof(bad), 1700ULL,
	                               &b, &info, resp, sizeof(resp)) == -EMSGSIZE);
	assert(sv.oversize_drops == 1u);

	/* Idle eviction after client_idle_ms */
	int evicted[4];
	uint32_t ev_cnt = 0u;
	assert(!rwnfc_serve_housekeep(&sv, 7000ULL, evicted, 4u, &ev_cnt));
	assert(ev_cnt == 1u && evicted[0] == 10 && sv.active_clients == 0u && sv.client_timeouts == 1u);
	assert(rwnfc_standby_poll_timeout_ms(&sv, 7000ULL, 0ULL) == -1);
}

static void test_corenfc_daemon_policy(void) {
	/* Feature bitmask policy (verified against 23G90 CoreNFC-366.9.1):
	 *   0x01 NFCReaderSession, 0x06 NFCNDEFReaderSession,
	 *   0x08 NFCISO15693ReaderSession, 0x10 NFCTagReaderSession -> ALLOWED
	 *   0x20 NFCVASReaderSession, 0x40 CardSession/HCE, 0x80 NFCPaymentTagReaderSession -> BLOCKED */
	assert(hknfc_features_supported(0x01ULL, true));
	assert(hknfc_features_supported(0x06ULL, true));
	assert(hknfc_features_supported(0x08ULL, true));
	assert(hknfc_features_supported(0x10ULL, true));
	assert(hknfc_features_supported(0x1fULL, true));
	assert(!hknfc_features_supported(0x01ULL, false));
	assert(!hknfc_features_supported(0x10ULL, false));
	assert(!hknfc_features_supported(0x00ULL, true));
	assert(!hknfc_features_supported(0x20ULL, true)); /* NFCVASReaderSession */
	assert(!hknfc_features_supported(0x21ULL, true));
	assert(!hknfc_features_supported(0x40ULL, true)); /* CardSession / HCE */
	assert(!hknfc_features_supported(0x80ULL, true)); /* NFCPaymentTagReaderSession */
	assert(!hknfc_features_supported(0x90ULL, true));

	/* Session type allow/block list (verified against 23G90 libnfshared) */
	assert(hknfc_session_type_allowed("NDEFReader"));
	assert(hknfc_session_type_allowed("TagReader"));
	assert(hknfc_session_type_allowed("ISO15693Reader"));
	assert(!hknfc_session_type_allowed("VASReader"));
	assert(!hknfc_session_type_allowed("PaymentTagReader"));
	assert(!hknfc_session_type_allowed("CardSession"));
	assert(!hknfc_session_type_allowed(NULL));

	/* NCI -> NearField NFTag mapping (verified against 23G90 NFCTagReaderSession didDetectTags:) */
	struct hknfc_tag_meta m;
	hknfc_map_nci_tag(0x00u, 0x90u, 0x08u, &m);
	assert(m.technology == HKNFC_NFTECH_A && m.type == HKNFC_NFTYPE_MIFARE && m.type == 9u && !m.ndef_capable);
	hknfc_map_nci_tag(0x00u, 0x04u, 0x20u, &m);
	assert(m.technology == HKNFC_NFTECH_A && m.type == HKNFC_NFTYPE_GENERIC_4A && m.type == 3u && m.ndef_capable);
	hknfc_map_nci_tag(0x00u, 0x02u, 0x00u, &m);
	assert(m.technology == HKNFC_NFTECH_A && m.type == HKNFC_NFTYPE_MIFARE_UL && m.type == 14u && m.ndef_capable);
	hknfc_map_nci_tag(0x01u, 0x04u, 0x00u, &m);
	assert(m.technology == HKNFC_NFTECH_B && m.type == HKNFC_NFTYPE_GENERIC_4B && m.type == 6u && m.ndef_capable);
	hknfc_map_nci_tag(0x02u, 0x03u, 0x00u, &m);
	assert(m.technology == HKNFC_NFTECH_F && m.type == HKNFC_NFTYPE_FELICA && m.type == 7u && m.ndef_capable);
	hknfc_map_nci_tag(0x06u, 0x06u, 0x00u, &m);
	assert(m.technology == HKNFC_NFTECH_ISO15693 && m.type == HKNFC_NFTYPE_ISO15693 && m.type == 8u && m.ndef_capable);

	/* RF_DEACTIVATE_CMD (Discovery) builder */
	uint8_t deact[4];
	hknfc_build_rf_deactivate_discovery(deact);
	assert(deact[0] == 0x21u && deact[1] == 0x06u && deact[2] == 0x01u && deact[3] == 0x03u);

	/* Transceive payment/Apple Pay/EMV/HomeKey/VAS AID guard (short & extended Lc) */
	uint8_t visa_short[] = { 0x00, 0xa4, 0x04, 0x00, 0x07, 0xa0, 0x00, 0x00, 0x00, 0x03, 0x10, 0x10 };
	uint8_t ppse_ext[] = { 0x00, 0xa4, 0x04, 0x00, 0x00, 0x00, 0x0e,
	                       '2','P','A','Y','.','S','Y','S','.','D','D','F','0','1' };
	uint8_t ndef_sel[] = { 0x00, 0xa4, 0x04, 0x00, 0x07, 0xd2, 0x76, 0x00, 0x00, 0x85, 0x01, 0x01 };
	assert(hknfc_transceive_is_blocked(visa_short, sizeof(visa_short), rwnfc_aid_is_blocked));
	assert(hknfc_transceive_is_blocked(ppse_ext, sizeof(ppse_ext), rwnfc_aid_is_blocked));
	assert(!hknfc_transceive_is_blocked(ndef_sel, sizeof(ndef_sel), rwnfc_aid_is_blocked));

	/* Phase 4B com.apple.nfcd.hwmanager reader-only policy */
	assert(hknfc_hw_support_state(true) == HKNFC_HWSUPPORT_SUPPORTED && HKNFC_HWSUPPORT_SUPPORTED == 2u);
	assert(hknfc_hw_support_state(false) == HKNFC_HWSUPPORT_UNSUPPORTED && HKNFC_HWSUPPORT_UNSUPPORTED == 4u);
	assert(hknfc_hw_radio_state(true) == HKNFC_RADIO_STATE_ENABLED && HKNFC_RADIO_STATE_ENABLED == 1);
	assert(hknfc_hw_radio_state(false) == HKNFC_RADIO_STATE_DISABLED && HKNFC_RADIO_STATE_DISABLED == 2);
	assert(hknfc_hwmanager_session_allowed("queueReaderSessionInternal:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueContactlessPaymentSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueLoyaltyAndPaymentSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueHostEmulationSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueSecureElementManagerSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueFieldDetectSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueNdefTagSession:sessionAttribute:data:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueUnifiedAccessSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed("queueLPEMConfigSession:sessionAttribute:completion:"));
	assert(!hknfc_hwmanager_session_allowed(NULL));
}

int main(void) {
	test_apple_pay_and_emv_hard_block();
	test_pbf_and_apdu_chaining();
	test_ndef_t3t_and_ipc_standby();
	test_corenfc_daemon_policy();
	printf("nfc_bridge + hakios_nfcd_core host tests: ALL PASS\n");
	return 0;
}
'''


def check_static_contracts() -> None:
    lr = (ROOT / "upstream/kernel/arch/arm64/kernel/loader_return.c").read_text(encoding="utf-8")
    assert "extern void hakios_nfc_sm8750_quiesce(void);" in lr, "loader_return.c missing extern hakios_nfc_sm8750_quiesce"
    assert "hakios_nfc_sm8750_quiesce();" in lr, "loader_return.c does not call hakios_nfc_sm8750_quiesce()"

    nfc = (ROOT / "upstream/kernel/drivers/board/nfc_sm8750.c").read_text(encoding="utf-8")
    assert '#include "log.h"' in nfc, "nfc_sm8750.c must include log.h for hakios_say()"
    assert 'printf("nfc8750:' not in nfc, "nfc_sm8750.c must use hakios_say() instead of printf()"
    assert 'PE_parse_boot_argn("nfc_probe"' in nfc, "nfc_sm8750.c missing read-only nfc_probe boot-arg"
    assert 'hakios_say("nfc8750: ro_probe ' in nfc, "nfc_sm8750.c missing hakios_say ro_probe telemetry"
    assert 'hakios_say("nfc8750: boot probe ' in nfc, "nfc_sm8750.c missing hakios_say boot probe telemetry"
    set_ven = nfc.split("k_nfc_set_ven(void *c, bool high)", 1)[1].split("static void\nk_nfc_bus_standby", 1)[0]
    assert "k_nfc_bus_restore_standby()" not in set_ven, "k_nfc_set_ven(false) must not tear down I2C bus mid-reset"
    quiesce = nfc.split("hakios_nfc_sm8750_quiesce(void)", 1)[1]
    assert "k_nfc_bus_restore_standby();" in quiesce, "hakios_nfc_sm8750_quiesce must restore standby bus"


def run() -> None:
    check_static_contracts()
    cc = os.environ.get("CC", "cc")
    flags = ["-O2", "-Wall", "-Wextra", "-Werror"]
    with tempfile.TemporaryDirectory(prefix="sm8750-nfc-test-") as td:
        tmp = Path(td)
        drv_test = tmp / "test_nfc_drv.c"
        drv_bin = tmp / "test_nfc_drv"
        drv_test.write_text(DRIVER_TEST_C, encoding="utf-8")
        subprocess.run(
            [
                cc, *flags,
                f"-I{ROOT / 'upstream/kernel/drivers/board'}",
                str(ROOT / "upstream/kernel/drivers/board/nfc_sm8750.c"),
                str(drv_test),
                "-o", str(drv_bin),
            ],
            check=True,
        )
        subprocess.run([str(drv_bin)], check=True)

        br_test = tmp / "test_nfc_bridge.c"
        br_bin = tmp / "test_nfc_bridge"
        br_test.write_text(BRIDGE_TEST_C, encoding="utf-8")
        subprocess.run(
            [
                cc, *flags,
                f"-I{ROOT / 'tools'}",
                str(br_test),
                "-o", str(br_bin),
            ],
            check=True,
        )
        subprocess.run([str(br_bin)], check=True)


if __name__ == "__main__":
    run()
