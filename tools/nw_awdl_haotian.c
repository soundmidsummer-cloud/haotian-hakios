/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Haotian (SM8750 / WCN7861 Peach v2) AWDL runtime for Ath12kWifi + Linux v7.0.14 ath12k.
 * Ported from K90's proven P17 lx_awdl.c design and adapted to Ath12kWifi's cooperative
 * single-threaded station dispatcher (returns between ROC windows so en0 AirPlay/data TX
 * is never starved).
 */
#include "lx_pci.h"
#include <net/mac80211.h>
#include "core.h"
#include "nw_awdl_proto.h"

extern int haotian_awdl_requested(void);
extern const uint8_t *haotian_awdl_address(void);
extern unsigned haotian_awdl_services(uint8_t *buf, unsigned cap);
extern void haotian_awdl_hostname(char *buf, unsigned cap);
extern unsigned haotian_awdl_dequeue(uint8_t *buf, unsigned cap);
extern void haotian_awdl_input(const uint8_t *buf, unsigned len);
extern void haotian_awdl_seen(const uint8_t *mac, int rssi, uint64_t until_ns);
extern void haotian_awdl_action(const uint8_t *frame, unsigned len, unsigned freq, int signal, uint64_t ts_us);
extern void haotian_awdl_sync(unsigned role);
extern uint64_t haotian_awdl_now_us(void);
extern unsigned haotian_awdl_take_diag_freq(void);

extern int lx_ath12k_awdl_monitor_prepare(struct ieee80211_hw *hw, u8 *mac, struct cfg80211_chan_def *home);
extern int lx_ath12k_awdl_monitor_up(struct ieee80211_hw *hw);
extern int lx_ath12k_awdl_monitor_delete(struct ieee80211_hw *hw);
extern int lx_ath12k_awdl_filter(struct ieee80211_hw *hw, bool enable, bool data);

extern int nw_sta_tx_pending(void);
extern int nw_wifi_tx_inflight(void);

enum {
	NW_AWDL_DATA_RING = 64,
	/*
	 * WCN7861 Peach v2 (QCC2072) WMI_OFFCHAN_DATA_TX_SEND_CMD stalls and fails
	 * 100% (status 1 on ROC cancel) on 802.11 frames > 1024 B (1092..1521 B),
	 * while <= 970 B succeeds 100% (< 1 ms). Fragment outgoing IPv6 packets
	 * > 942 B Ethernet (968 B 802.11) per RFC 8200 section 4.5 (8-octet aligned
	 * 880 B chunks) so full-MTU QUIC Initial (1262 B) and 1-RTT (1495 B) AirDrop
	 * datagrams transmit cleanly and reassemble transparently in peer XNU frag6.
	 */
	NW_AWDL_IPV6_FRAG_CHUNK = 880u,
	NW_AWDL_MAX_FRAG_ETH = 14u + 40u + 8u + NW_AWDL_IPV6_FRAG_CHUNK,
};

struct nw_awdl_window {
	struct nw_awdl_rx_ring rx;
	uint8_t services[NW_AWDL_MAX_SERVICE_TLVS];
	unsigned frequency;
	unsigned polls[2], reaped[2];
	unsigned data_head, data_tail, received, delivered, data_seen, data_full;
	struct {
		size_t length;
		uint8_t frame[NW_AWDL_MAX_ETH_FRAME];
	} data[NW_AWDL_DATA_RING];
	uint8_t tx_packet[NW_AWDL_MAX_ETH_FRAME];
	uint8_t tx_frag[NW_AWDL_MAX_FRAG_ETH];
	unsigned ppdus, mpdus, pending, drops, monitor_frames, off_channel, setup_ms, beacons, monitor_beacons;
};

static struct {
	struct nw_awdl_window *active;
	struct nw_awdl_proto *proto;
	void *vif_mem;
	struct ieee80211_vif *vif;
	uint8_t monitor_mac[ETH_ALEN];
	bool vif_added;
	bool monitor_prepared;
	bool monitor_up;
	bool offchannel;
	unsigned diag_freq;
	unsigned next_freq;
	unsigned prev_freq;
	unsigned round;
	unsigned consec_err;
	unsigned state_logs;
	uint32_t frag_id;
	uint64_t next_due_us;
	uint64_t backoff_until_us;
	uint64_t idle_since_us;
} g_awdl;

static const u8 g_awdl_no_bssid[ETH_ALEN] = { 0 };
static const u8 g_awdl_bssid[ETH_ALEN] = { 0x00, 0x25, 0x00, 0xff, 0x94, 0x73 };

/*
 * Unwrap standard AWDL data frames and also full-MTU (1500 B IPv6) peer frames
 * that Apple wraps in an 8-byte RFC 1042 SNAP length header
 * (aa aa 03 00 00 00 <len<=0x05ff>) ahead of the inner Apple AWDL LLC
 * (aa aa 03 00 17 f2 08 00) + 8-byte AWDL data subheader.
 */
static int
awdl_decap_frame(const u8 *frame, unsigned length, uint8_t *out, size_t out_cap, size_t *out_len)
{
	int err = nw_awdl_data_decap(frame, length, out, out_cap, out_len);
	if (err == 0) {
		return 0;
	}
	if (!frame || !out || !out_len || (frame[0] != 0x08u && frame[0] != 0x88u) || (frame[1] & 0x43u) != 0u) {
		return err;
	}
	unsigned hdr_len = frame[0] == 0x88u ? 26u : 24u;
	if (length < hdr_len + 24u || memcmp(frame + 16u, g_awdl_bssid, ETH_ALEN) != 0) {
		return err;
	}
	const u8 *llc = frame + hdr_len;
	if (llc[0] != 0xaau || llc[1] != 0xaau || llc[2] != 0x03u ||
	    llc[3] != 0x00u || llc[4] != 0x00u || llc[5] != 0x00u) {
		return err;
	}
	unsigned snap_len = ((unsigned)llc[6] << 8) | (unsigned)llc[7];
	if (snap_len < 16u || snap_len > 0x05ffu) {
		return err;
	}
	const u8 *inner = llc + 8u;
	if (inner[0] != 0xaau || inner[1] != 0xaau || inner[2] != 0x03u ||
	    inner[3] != 0x00u || inner[4] != 0x17u || inner[5] != 0xf2u ||
	    inner[6] != 0x08u || inner[7] != 0x00u) {
		return err;
	}
	const u8 *sub = inner + 8u;
	const u8 *payload = sub + 8u;
	unsigned avail = length - (hdr_len + 24u);
	unsigned payload_len = snap_len - 16u;
	if (payload_len > avail) {
		payload_len = avail;
	}
	if (payload_len == 0u || payload_len > NW_AWDL_MAX_MTU || 14u + payload_len > out_cap) {
		return err;
	}
	memcpy(out + 0u, frame + 4u, ETH_ALEN);
	memcpy(out + 6u, frame + 10u, ETH_ALEN);
	out[12] = sub[6];
	out[13] = sub[7];
	memcpy(out + 14u, payload, payload_len);
	*out_len = 14u + payload_len;
	{
		static unsigned unwrap_logs;
		if (unwrap_logs++ < 8u) {
			lx_log(6, "lx: AWDL unwrapped outer-SNAP len=%u snap=%#x -> eth=%u",
			    length, snap_len, (unsigned)(14u + payload_len));
		}
	}
	return 0;
}

bool
nw_awdl_listening(struct ieee80211_hw *hw)
{
	(void)hw;
	return __atomic_load_n(&g_awdl.active, __ATOMIC_ACQUIRE) != NULL;
}

bool
nw_awdl_offchannel(void)
{
	return __atomic_load_n(&g_awdl.offchannel, __ATOMIC_ACQUIRE);
}

void
nw_awdl_status(struct ieee80211_hw *hw, unsigned ring, unsigned reaped)
{
	(void)hw;
	struct nw_awdl_window *window = __atomic_load_n(&g_awdl.active, __ATOMIC_ACQUIRE);
	if (window && ring < ARRAY_SIZE(window->polls)) {
		window->polls[ring]++;
		window->reaped[ring] += reaped;
	}
}

void
nw_awdl_receive(struct ieee80211_hw *hw, const u8 *frame, unsigned length, unsigned frequency, int signal, bool monitor)
{
	(void)hw;
	struct nw_awdl_window *window = __atomic_load_n(&g_awdl.active, __ATOMIC_ACQUIRE);
	if (!window || !frame || !length) {
		return;
	}
	uint64_t now = haotian_awdl_now_us();

	window->monitor_frames += monitor ? 1u : 0u;
	if (frequency && frequency != window->frequency) {
		window->off_channel++;
	} else if (monitor && length >= 24 && (frame[0] == 0x08 || frame[0] == 0x88)) {
		unsigned head = __atomic_load_n(&window->data_head, __ATOMIC_RELAXED);
		unsigned tail = __atomic_load_n(&window->data_tail, __ATOMIC_ACQUIRE);
		window->data_seen++;
		if (head - tail < NW_AWDL_DATA_RING) {
			unsigned slot = head & (NW_AWDL_DATA_RING - 1u);
			int derr = awdl_decap_frame(frame, length, window->data[slot].frame,
			    sizeof(window->data[slot].frame), &window->data[slot].length);
			if (!derr) {
				__atomic_store_n(&window->data_head, head + 1u, __ATOMIC_RELEASE);
				window->received++;
			} else if (g_awdl.proto && g_awdl.proto->peer_count > 0) {
				static unsigned decap_logs;
				if (decap_logs < 8u && length >= 36u &&
				    (frame[16] == 0x00 && frame[17] == 0x25 && frame[18] == 0x00)) {
					decap_logs++;
					lx_log(6, "lx: AWDL decap fail #%u err=%d len=%u fc=%02x%02x a1=%02x:%02x:%02x:%02x:%02x:%02x a2=%02x:%02x:%02x:%02x:%02x:%02x p=%02x%02x%02x%02x%02x%02x%02x%02x%02x%02x%02x%02x",
					    decap_logs, derr, length, frame[0], frame[1],
					    frame[4], frame[5], frame[6], frame[7], frame[8], frame[9],
					    frame[10], frame[11], frame[12], frame[13], frame[14], frame[15],
					    frame[24], frame[25], frame[26], frame[27], frame[28], frame[29],
					    frame[30], frame[31], frame[32], frame[33], frame[34], frame[35]);
				}
			}
		} else {
			window->data_full++;
		}
	} else if (length >= 36 && frame[0] == 0x80) {
		if (monitor) {
			window->monitor_beacons++;
		} else {
			window->beacons++;
		}
	} else {
		nw_awdl_rx_ring_ingest(&window->rx, frame, length, window->frequency, (int8_t)signal, now);
	}
}

static unsigned
ingest_actions(struct nw_awdl_window *window, struct nw_awdl_proto *proto, unsigned first, unsigned end)
{
	struct nw_awdl_rx_ring *rx = &window->rx;
	unsigned expired = 0;

	for (unsigned i = first; i < end; i++) {
		const struct nw_awdl_rx_slot *slot = &rx->slots[(rx->head + i) % NW_AWDL_RX_RING_SLOTS];
		uint64_t received = slot->meta.rx_ts_us / 1000u;
		expired += nw_awdl_proto_expire_peers(proto, received);
		if (!memcmp(slot->meta.sa, proto->self_mac, ETH_ALEN)) {
			continue;
		}
		nw_awdl_proto_ingest_rx(proto, &slot->meta, slot->frame, slot->len, received);
	}
	return expired;
}

static void
deliver_data(struct nw_awdl_window *window, struct nw_awdl_proto *proto)
{
	unsigned head = __atomic_load_n(&window->data_head, __ATOMIC_ACQUIRE);
	unsigned tail = __atomic_load_n(&window->data_tail, __ATOMIC_RELAXED);
	while (tail != head) {
		unsigned slot = tail & (NW_AWDL_DATA_RING - 1u);
		nw_awdl_proto_note_rx_eth(proto, window->data[slot].frame, window->data[slot].length,
		    haotian_awdl_now_us() / 1000u);
		haotian_awdl_input(window->data[slot].frame, window->data[slot].length);
		tail++;
		__atomic_store_n(&window->data_tail, tail, __ATOMIC_RELEASE);
		window->delivered++;
	}
}

static void
consume_actions(struct nw_awdl_window *window, struct nw_awdl_proto *proto, unsigned processed, unsigned expired)
{
	struct nw_awdl_rx_ring *rx = &window->rx;
	expired += ingest_actions(window, proto, processed, rx->count);
	expired += nw_awdl_proto_expire_peers(proto, haotian_awdl_now_us() / 1000u);
	if (proto->service_tlv_len) {
		for (unsigned i = 0; i < NW_AWDL_MAX_PEERS; i++) {
			const struct nw_awdl_peer *peer = &proto->peers[i];
			if (peer->in_use && peer->has_sync) {
				haotian_awdl_seen(peer->mac, peer->rssi_dbm,
				    (peer->last_seen_ms + NW_AWDL_PEER_EXPIRY_MS) * 1000000ull);
			}
		}
		haotian_awdl_sync(nw_awdl_proto_is_master(proto) ? 2u : 1u);
	}
	for (unsigned i = 0; i < rx->count; i++) {
		const struct nw_awdl_rx_slot *slot = &rx->slots[(rx->head + i) % NW_AWDL_RX_RING_SLOTS];
		if (memcmp(slot->meta.sa, proto->self_mac, ETH_ALEN)) {
			haotian_awdl_action(slot->frame, slot->len, slot->meta.freq_mhz,
			    slot->meta.rssi_dbm, slot->meta.rx_ts_us);
		}
	}
	deliver_data(window, proto);
	if (window->data_seen) {
		lx_log(6, "lx: AWDL decapsulated %u of %u data frames (ring_full %u)",
		    window->received, window->data_seen, window->data_full);
	}
	lx_log(6, "lx: AWDL %u MHz: setup %u ms polls %u/%u buffers %u/%u beacons %u/%u ppdu %u mpdu %u pending %u drop %u monitor %u other-channel %u actions %u apple %u bad %u full %u PSF %u MIF %u peers %u sync %llu",
	    window->frequency, window->setup_ms, window->polls[0], window->polls[1],
	    window->reaped[0], window->reaped[1], window->beacons, window->monitor_beacons,
	    window->ppdus, window->mpdus, window->pending, window->drops, window->monitor_frames, window->off_channel,
	    rx->stats.rx_mgmt_action, rx->stats.rx_apple_vendor, rx->stats.rx_malformed,
	    rx->stats.rx_dropped_full, rx->stats.rx_psf, rx->stats.rx_mif, proto->peer_count,
	    (unsigned long long)proto->sync_rx_seq);
	if (rx->count || expired) {
		lx_log(6, "lx: AWDL election: changes %u master %u aligned %u expired %u",
		    proto->stats.elections_changed, nw_awdl_proto_is_master(proto) ? 1u : 0u,
		    proto->has_master_sync ? 1u : 0u, expired);
		static bool logged_local;
		if (!logged_local && proto->service_tlv_len) {
			logged_local = true;
			lx_log(6, "lx: AWDL local host=\"%s\" svc=%u mac=%02x:%02x:%02x:%02x:%02x:%02x",
			    proto->hostname, (unsigned)proto->service_tlv_len,
			    proto->self_mac[0], proto->self_mac[1], proto->self_mac[2],
			    proto->self_mac[3], proto->self_mac[4], proto->self_mac[5]);
		}
		static uint8_t logged_peer[ETH_ALEN];
		for (unsigned i = 0; i < NW_AWDL_MAX_PEERS; i++) {
			const struct nw_awdl_peer *p = &proto->peers[i];
			if (p->in_use && p->has_chanseq && memcmp(logged_peer, p->mac, ETH_ALEN) != 0) {
				memcpy(logged_peer, p->mac, ETH_ALEN);
				lx_log(6, "lx: AWDL peer %02x:%02x:%02x:%02x:%02x:%02x chanseq=%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u",
				    p->mac[0], p->mac[1], p->mac[2], p->mac[3], p->mac[4], p->mac[5],
				    p->chanseq[0], p->chanseq[1], p->chanseq[2], p->chanseq[3],
				    p->chanseq[4], p->chanseq[5], p->chanseq[6], p->chanseq[7],
				    p->chanseq[8], p->chanseq[9], p->chanseq[10], p->chanseq[11],
				    p->chanseq[12], p->chanseq[13], p->chanseq[14], p->chanseq[15]);
				break;
			}
		}
	}
}

static int
send_frame(struct ieee80211_hw *hw, const struct ieee80211_ops *ops, struct ieee80211_vif *vif,
    struct ieee80211_channel *channel, struct nw_awdl_proto *proto, const uint8_t *ethernet, unsigned bytes)
{
	struct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);
	struct ieee80211_tx_control control = {};
	size_t length = 0;

	struct sk_buff *skb = alloc_skb(128 + NW_AWDL_MAX_DOT11_DATA_FRAME + 128, GFP_ATOMIC);
	if (!skb) {
		return -ENOMEM;
	}
	skb_reserve(skb, 128);
	uint8_t *frame = skb_put(skb, NW_AWDL_MAX_DOT11_DATA_FRAME);
	int error;
	if (ethernet) {
		nw_awdl_proto_note_tx_eth(proto, ethernet, bytes, haotian_awdl_now_us() / 1000u);
		error = nw_awdl_data_encap(proto, ethernet, bytes, frame, NW_AWDL_MAX_DOT11_DATA_FRAME, &length);
	} else {
		uint64_t now = haotian_awdl_now_us();
		error = proto->hostname[0] && proto->service_tlv_len ?
		    nw_awdl_proto_build_mif(proto, now, frame, NW_AWDL_MAX_FRAME_LEN, &length) :
		    nw_awdl_proto_build_psf(proto, now, frame, NW_AWDL_MAX_FRAME_LEN, &length);
	}
	if (error || !length || length > NW_AWDL_MAX_DOT11_DATA_FRAME) {
		dev_kfree_skb_any(skb);
		return -EINVAL;
	}
	skb_trim(skb, (u32)length);
	struct ieee80211_tx_info *info = IEEE80211_SKB_CB(skb);
	memset(info, 0, sizeof(*info));
	info->control.vif = vif;
	info->band = channel->band;
	info->flags = IEEE80211_TX_CTL_TX_OFFCHAN;
	if (frame[4] & 1) {
		info->flags |= IEEE80211_TX_CTL_NO_ACK;
	}
	ops->tx(hw, &control, skb);
	wiphy_work_flush(hw->wiphy, &ar->wmi_mgmt_tx_work);
	return 0;
}

static int
send_eth_packet(struct ieee80211_hw *hw, const struct ieee80211_ops *ops, struct ieee80211_vif *vif,
    struct ieee80211_channel *channel, struct nw_awdl_window *window, struct nw_awdl_proto *proto,
    const uint8_t *ethernet, unsigned bytes, int base_pending, unsigned *sent_out)
{
	struct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);

	if (bytes > NW_AWDL_MAX_FRAG_ETH &&
	    bytes >= 14u + 40u + 8u &&
	    ethernet[12] == 0x86u && ethernet[13] == 0xddu &&
	    (ethernet[14] >> 4) == 6u) {
		unsigned ip6_plen = ((unsigned)ethernet[18] << 8) | (unsigned)ethernet[19];
		uint8_t orig_nxt = ethernet[20];
		if (ip6_plen > NW_AWDL_IPV6_FRAG_CHUNK &&
		    54u + ip6_plen <= bytes &&
		    (orig_nxt == 17u || orig_nxt == 6u || orig_nxt == 58u)) {
			if (!g_awdl.frag_id) {
				g_awdl.frag_id = (uint32_t)(haotian_awdl_now_us() ^ 0x5a3c91d7u);
			}
			uint32_t frag_id = ++g_awdl.frag_id;
			if (!frag_id) {
				frag_id = ++g_awdl.frag_id;
			}
			uint8_t *out = window->tx_frag;
			unsigned off = 0u, nfrags = 0u;
			int err = 0;

			while (!err && off < ip6_plen) {
				unsigned rem = ip6_plen - off;
				bool more = rem > NW_AWDL_IPV6_FRAG_CHUNK;
				unsigned chunk = more ? NW_AWDL_IPV6_FRAG_CHUNK : rem;
				uint16_t frag_plen = (uint16_t)(8u + chunk);
				uint16_t offlg = (uint16_t)((off & 0xfff8u) | (more ? 1u : 0u));

				memcpy(out, ethernet, 54u);
				out[18] = (uint8_t)(frag_plen >> 8);
				out[19] = (uint8_t)(frag_plen & 0xffu);
				out[20] = 44u; /* IPPROTO_FRAGMENT */
				out[54] = orig_nxt;
				out[55] = 0u;
				out[56] = (uint8_t)(offlg >> 8);
				out[57] = (uint8_t)(offlg & 0xffu);
				out[58] = (uint8_t)(frag_id >> 24);
				out[59] = (uint8_t)(frag_id >> 16);
				out[60] = (uint8_t)(frag_id >> 8);
				out[61] = (uint8_t)(frag_id & 0xffu);
				memcpy(out + 62u, ethernet + 54u + off, chunk);

				err = send_frame(hw, ops, vif, channel, proto, out, 62u + chunk);
				nfrags++;
				(*sent_out)++;
				off += chunk;

				if (!err && off < ip6_plen) {
					uint64_t wait_end = haotian_awdl_now_us() + 8000u;
					while (atomic_read(&ar->num_pending_mgmt_tx) > base_pending &&
					       haotian_awdl_now_us() < wait_end) {
						deliver_data(window, proto);
						lx_delay_ms(1);
					}
				}
			}
			{
				static unsigned frag_logs;
				unsigned n = frag_logs++;
				if (n < 16u || (n & 63u) == 0u) {
					lx_log(6, "lx: AWDL ipv6 frag #%u: eth %u -> %u frags (nxt=%u id=%#x err=%d)",
					    n, bytes, nfrags, (unsigned)orig_nxt, frag_id, err);
				}
			}
			return err;
		}
	}
	(*sent_out)++;
	return send_frame(hw, ops, vif, channel, proto, ethernet, bytes);
}

static unsigned
next_social_freq(unsigned previous, unsigned home)
{
	/* Apple AWDL uses three primary social channels: ch 6 (2437), ch 149 (5745), ch 44 (5220). */
	static const unsigned social[3] = { 2437u, 5745u, 5220u };
	unsigned start = 0u;

	for (unsigned i = 0; i < 3u; i++) {
		if (social[i] == previous) {
			start = (i + 1u) % 3u;
			break;
		}
	}
	for (unsigned i = 0; i < 3u; i++) {
		unsigned cand = social[(start + i) % 3u];
		if (cand != home) {
			return cand;
		}
	}
	return previous ? previous : 2437u;
}

static void
schedule_next(struct nw_awdl_proto *proto, unsigned previous, unsigned home)
{
	uint64_t now = haotian_awdl_now_us();
	unsigned alternate = next_social_freq(previous, home);

	if (proto->has_master_sync) {
		/* Measured aligned ROC setup on WCN7861 is 9-16 ms; 16 ms lead lands right at slot start. */
		const uint64_t lead = 16000u;
		uint64_t target = now + NW_AWDL_SLOT_US - nw_awdl_proto_slot_offset_us(proto, now);
		for (unsigned i = 0; i < NW_AWDL_CHANSEQ_LEN; i++, target += NW_AWDL_SLOT_US) {
			/* Keep >= 55 ms (+16 ms ROC lead >= 71 ms) on home channel between dwells so
			 * adjacent peer slots (e.g. 0,1,2) never starve en0 of 100 ms AP beacons. */
			if (target < now + lead + 55000u) {
				continue;
			}
			unsigned freq = 0;
			bool any_peer_chanseq = false;
			for (unsigned p = 0; p < NW_AWDL_MAX_PEERS; p++) {
				if (proto->peers[p].in_use && proto->peers[p].has_chanseq) {
					any_peer_chanseq = true;
					uint8_t pch = nw_awdl_proto_peer_chan_at(proto, proto->peers[p].mac, target + 1000u);
					unsigned pfreq = pch ? nw_awdl_chan_to_freq(pch) : 0u;
					if (pfreq != 0u && pfreq != home &&
					    (pfreq == 2437u || pfreq == 5220u || pfreq == 5745u)) {
						freq = pfreq;
						break;
					}
				}
			}
			if (!any_peer_chanseq) {
				freq = nw_awdl_proto_current_freq_mhz(proto, (target + 1000u) / 1000u);
			}
			if (freq == 0u || freq == home || (freq != 2437u && freq != 5220u && freq != 5745u)) {
				continue;
			}
			g_awdl.next_freq = freq;
			g_awdl.next_due_us = target - lead;
			return;
		}
	}
	g_awdl.next_freq = alternate;
	g_awdl.next_due_us = now + 85000u;
}

void
nw_awdl_quiesce(struct ieee80211_hw *hw, const struct ieee80211_ops *ops)
{
	__atomic_store_n(&g_awdl.active, NULL, __ATOMIC_RELEASE);
	__atomic_store_n(&g_awdl.offchannel, false, __ATOMIC_RELEASE);
	if (g_awdl.monitor_prepared && hw) {
		int stop = lx_ath12k_awdl_monitor_delete(hw);
		if (stop) {
			lx_log(4, "lx: AWDL monitor cleanup failed: %d", stop);
		}
		(void)lx_ath12k_awdl_filter(hw, false, false);
		g_awdl.monitor_prepared = false;
		g_awdl.monitor_up = false;
	}
	if (g_awdl.vif_added && hw && ops && g_awdl.vif) {
		ops->remove_interface(hw, g_awdl.vif);
		g_awdl.vif_added = false;
	}
	if (g_awdl.vif_mem) {
		kfree(g_awdl.vif_mem);
		g_awdl.vif_mem = NULL;
		g_awdl.vif = NULL;
	}
	g_awdl.next_freq = 0;
	g_awdl.next_due_us = 0;
	g_awdl.idle_since_us = 0;
	g_awdl.round = 0;
}

void
nw_awdl_reset(void)
{
	__atomic_store_n(&g_awdl.active, NULL, __ATOMIC_RELEASE);
	__atomic_store_n(&g_awdl.offchannel, false, __ATOMIC_RELEASE);
	g_awdl.monitor_prepared = false;
	g_awdl.monitor_up = false;
	g_awdl.vif_added = false;
	if (g_awdl.vif_mem) {
		kfree(g_awdl.vif_mem);
		g_awdl.vif_mem = NULL;
		g_awdl.vif = NULL;
	}
	if (g_awdl.proto) {
		kfree(g_awdl.proto);
		g_awdl.proto = NULL;
	}
	g_awdl.diag_freq = 0;
	g_awdl.next_freq = 0;
	g_awdl.prev_freq = 0;
	g_awdl.next_due_us = 0;
	g_awdl.backoff_until_us = 0;
	g_awdl.idle_since_us = 0;
	g_awdl.round = 0;
	g_awdl.consec_err = 0;
}

void
nw_awdl_run(struct ieee80211_hw *hw, const struct ieee80211_ops *ops, struct ieee80211_vif *sta_vif,
    struct ieee80211_chanctx_conf *home_ctx, int sta_up, int sta_busy)
{
	unsigned diag = haotian_awdl_take_diag_freq();
	if (diag) {
		g_awdl.diag_freq = diag;
	}
	int req = haotian_awdl_requested();

	if ((req || g_awdl.diag_freq) && g_awdl.state_logs < 8u && (!sta_up || sta_busy)) {
		g_awdl.state_logs++;
		lx_log(6, "lx: AWDL deferred (req=%d diag=%u sta_up=%d sta_busy=%d)",
		    req, g_awdl.diag_freq, sta_up, sta_busy);
	}
	if (sta_busy == 2) {
		/* en0 quiet >= 2 s: stay on home channel until an AP beacon arrives without tearing down monitor vdev. */
		return;
	}
	if (!sta_up || sta_busy || !hw || !ops || !sta_vif || !home_ctx || !home_ctx->def.chan ||
	    !ops->remain_on_channel || !ops->cancel_remain_on_channel) {
		if (g_awdl.vif_added) {
			nw_awdl_quiesce(hw, ops);
		}
		return;
	}
	if (!req && !g_awdl.diag_freq) {
		if (g_awdl.vif_added) {
			uint64_t now_idle = haotian_awdl_now_us();
			if (!g_awdl.idle_since_us) {
				g_awdl.idle_since_us = now_idle;
			} else if (now_idle - g_awdl.idle_since_us >= 5000000u) {
				/* Only tear down monitor+P2P vdevs after 5 s of continuous idle; transient
				 * service refreshes otherwise trigger a ~1 s ROC cold-start death spiral. */
				nw_awdl_quiesce(hw, ops);
			}
		}
		return;
	}
	g_awdl.idle_since_us = 0;

	uint64_t now_us = haotian_awdl_now_us();
	bool is_diag = g_awdl.diag_freq != 0;
	if (!is_diag) {
		if (g_awdl.backoff_until_us && now_us < g_awdl.backoff_until_us) {
			return;
		}
		if (g_awdl.vif_added && now_us < g_awdl.next_due_us) {
			return;
		}
		/* Yield briefly to en0 bulk TX bursts (e.g., 60 fps AirPlay mirroring). */
		if ((nw_sta_tx_pending() || nw_wifi_tx_inflight() >= 8) &&
		    (!g_awdl.next_due_us || now_us < g_awdl.next_due_us + 150000u)) {
			return;
		}
	}

	unsigned home = home_ctx->def.chan->center_freq;
	unsigned frequency;
	if (is_diag) {
		frequency = g_awdl.diag_freq;
		g_awdl.diag_freq = 0;
		if (frequency == home) {
			lx_log(4, "lx: AWDL diag %u MHz matches home channel %u MHz (skipping)", frequency, home);
			return;
		}
	} else if (g_awdl.next_freq && g_awdl.next_freq != home) {
		frequency = g_awdl.next_freq;
	} else {
		frequency = next_social_freq(g_awdl.prev_freq, home);
	}

	struct ieee80211_channel *channel = ieee80211_get_channel(hw->wiphy, frequency);
	if (!channel || (channel->flags & (IEEE80211_CHAN_DISABLED | IEEE80211_CHAN_RADAR))) {
		lx_log(4, "lx: AWDL channel %u MHz unavailable", frequency);
		g_awdl.backoff_until_us = now_us + 1000000u;
		return;
	}

	const uint8_t *address = haotian_awdl_address();
	uint8_t p2p_mac[ETH_ALEN];
	if (nw_p2p_derive_mac(sta_vif->addr, 1, p2p_mac) ||
	    nw_p2p_derive_mac(sta_vif->addr, 2, g_awdl.monitor_mac)) {
		return;
	}
	if (address) {
		memcpy(p2p_mac, address, ETH_ALEN);
	}

	if (!g_awdl.proto) {
		struct nw_awdl_proto *proto = kzalloc(sizeof(*proto), GFP_KERNEL);
		if (!proto) {
			return;
		}
		if (nw_awdl_proto_init(proto, p2p_mac, now_us / 1000u)) {
			kfree(proto);
			return;
		}
		nw_awdl_proto_set_enabled(proto, true, NW_AWDL_OPER_MODE_AUTO, now_us / 1000u);
		nw_awdl_proto_set_country(proto, "XX");
		/* The pinned encoder's Version TLV identifies a macOS sender. */
		proto->omit_mask = NW_AWDL_OMIT_VERSION;
		g_awdl.proto = proto;
	}

	struct nw_awdl_window *window = kzalloc(sizeof(*window), GFP_KERNEL);
	if (!window) {
		return;
	}
	window->frequency = frequency;
	if (address) {
		haotian_awdl_hostname(g_awdl.proto->hostname, sizeof(g_awdl.proto->hostname));
		unsigned bytes = haotian_awdl_services(window->services, sizeof(window->services));
		if (nw_awdl_proto_set_service_tlvs(g_awdl.proto, window->services, bytes)) {
			kfree(window);
			return;
		}
	}
	if (!is_diag && (!address || !g_awdl.proto->service_tlv_len)) {
		if (g_awdl.state_logs < 12u) {
			g_awdl.state_logs++;
			lx_log(6, "lx: AWDL idle: addr=%d svc_tlv_len=%u",
			    address != NULL ? 1 : 0, (unsigned)g_awdl.proto->service_tlv_len);
		}
		kfree(window);
		if (g_awdl.vif_added) {
			if (!address) {
				nw_awdl_quiesce(hw, ops);
			} else if (!g_awdl.idle_since_us) {
				g_awdl.idle_since_us = now_us;
			} else if (now_us - g_awdl.idle_since_us >= 5000000u) {
				nw_awdl_quiesce(hw, ops);
			}
		}
		return;
	}
	nw_awdl_rx_ring_init(&window->rx, NULL, NULL);
	nw_awdl_rx_ring_set_enabled(&window->rx, true);

	if (!g_awdl.vif_added) {
		void *mem = kzalloc(64 + sizeof(struct ieee80211_vif) + hw->vif_data_size, GFP_KERNEL);
		if (!mem) {
			kfree(window);
			return;
		}
		struct ieee80211_vif *vif = (struct ieee80211_vif *)(((uintptr_t)mem + 63u) & ~(uintptr_t)63u);
		vif->type = NL80211_IFTYPE_P2P_DEVICE;
		vif->p2p = true;
		memcpy(vif->addr, p2p_mac, ETH_ALEN);
		vif->addr_valid = true;
		vif->bss_conf.vif = vif;
		vif->bss_conf.link_id = 0;
		vif->bss_conf.bssid = g_awdl_no_bssid;
		memcpy(vif->bss_conf.addr, vif->addr, ETH_ALEN);
		vif->link_conf[0] = &vif->bss_conf;
		vif->cab_queue = IEEE80211_INVAL_HW_QUEUE;
		for (int i = 0; i < IEEE80211_NUM_ACS; i++) {
			vif->hw_queue[i] = IEEE80211_INVAL_HW_QUEUE;
		}
		int add_ret = ops->add_interface(hw, vif);
		if (add_ret) {
			lx_log(3, "lx: AWDL add_interface failed: %d", add_ret);
			kfree(mem);
			kfree(window);
			g_awdl.backoff_until_us = now_us + 500000u;
			return;
		}
		g_awdl.vif_mem = mem;
		g_awdl.vif = vif;
		g_awdl.vif_added = true;

		int mon_ret = lx_ath12k_awdl_monitor_prepare(hw, g_awdl.monitor_mac, &home_ctx->def);
		if (mon_ret) {
			lx_log(3, "lx: AWDL monitor_prepare failed: %d", mon_ret);
			nw_awdl_quiesce(hw, ops);
			kfree(window);
			g_awdl.backoff_until_us = now_us + 500000u;
			return;
		}
		g_awdl.monitor_prepared = true;
		g_awdl.monitor_up = false;
	}

	struct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);
	struct ath12k_pdev_mon_stats *stats = &ar->dp.mon_data.rx_mon_stats;
	struct nw_awdl_proto *proto = g_awdl.proto;
	const unsigned dwell = 64u, listen_ms = dwell - 14u;
	bool sync = (address != NULL) && !(channel->flags & IEEE80211_CHAN_NO_IR);
	unsigned processed = 0, expired = 0;

	__atomic_store_n(&g_awdl.offchannel, true, __ATOMIC_RELEASE);
	uint64_t requested_us = haotian_awdl_now_us();
	int error = ops->remain_on_channel(hw, g_awdl.vif, channel, dwell,
	    sync ? IEEE80211_ROC_TYPE_MGMT_TX : IEEE80211_ROC_TYPE_NORMAL);
	if (error) {
		__atomic_store_n(&g_awdl.offchannel, false, __ATOMIC_RELEASE);
		lx_log(4, "lx: AWDL remain_on_channel(%u MHz) failed: %d", frequency, error);
		nw_awdl_quiesce(hw, ops);
		kfree(window);
		g_awdl.backoff_until_us = haotian_awdl_now_us() + 500000u;
		return;
	}

	uint64_t began_us = haotian_awdl_now_us();
	unsigned wait_ms = (unsigned)((began_us - requested_us) / 1000u);
	lx_log(6, "lx: AWDL dwell %u wait %u ms", g_awdl.round, wait_ms);
	unsigned ppdus = READ_ONCE(stats->status_ppdu_done);
	unsigned mpdus = READ_ONCE(stats->dest_mpdu_done);
	unsigned pending = READ_ONCE(stats->dest_mon_not_reaped);
	unsigned drops = READ_ONCE(stats->dest_mpdu_drop);

	__atomic_store_n(&g_awdl.active, window, __ATOMIC_RELEASE);
	if (!g_awdl.monitor_up) {
		error = lx_ath12k_awdl_monitor_up(hw);
		if (!error) {
			g_awdl.monitor_up = true;
		}
	}
	bool up = g_awdl.monitor_up && !error;
	if (!error) {
		error = lx_ath12k_awdl_filter(hw, true, address != NULL);
	}
	window->setup_ms = (unsigned)((haotian_awdl_now_us() - began_us) / 1000u);

	if (!error && sync) {
		expired = nw_awdl_proto_expire_peers(proto, began_us / 1000u);
		uint64_t wait_listen_us = (proto->peer_count && proto->has_master_sync) ?
		    (wait_ms >= 20u ? 3000u : 6000u) : 14000u;
		uint64_t cutoff_us = began_us + wait_listen_us;
		while (!window->rx.count && !__atomic_load_n(&window->data_head, __ATOMIC_ACQUIRE) &&
		       haotian_awdl_now_us() < cutoff_us) {
			lx_delay_ms(1);
		}
		processed = window->rx.count;
		expired += ingest_actions(window, proto, 0, processed);

		if ((proto->peer_count || __atomic_load_n(&window->data_head, __ATOMIC_ACQUIRE) || proto->service_tlv_len) &&
		    (haotian_awdl_now_us() - began_us) < 34000u) {
			int base_pending = atomic_read(&ar->num_pending_mgmt_tx);
			if (base_pending < 0) {
				base_pending = 0;
			}
			error = send_frame(hw, ops, g_awdl.vif, channel, proto, NULL, 0);
			/* Let MIF (desc_id 0) complete first so unicast offchan data TX never starves it. */
			uint64_t mif_wait_us = haotian_awdl_now_us() + 6000u;
			while (!error && atomic_read(&ar->num_pending_mgmt_tx) > base_pending &&
			       haotian_awdl_now_us() < mif_wait_us) {
				deliver_data(window, proto);
				lx_delay_ms(1);
			}
			/* Pace unicast offchan data TX to 1 in-flight at a time (up to 32 frames/dwell,
			 * allowing ~16 fragmented full-MTU QUIC datagrams) and leave >= 16 ms before
			 * listen_ms (50 ms) so final frame + ACKs finish cleanly before ROC cancel. */
			enum { burst = 32 };
			uint64_t deadline_us = began_us + 34000u;
			unsigned sent = 0;
			while (!error && (proto->peer_count || __atomic_load_n(&window->data_head, __ATOMIC_ACQUIRE) || proto->service_tlv_len) &&
			       sent < burst && haotian_awdl_now_us() < deadline_us) {
				deliver_data(window, proto);
				if (haotian_awdl_now_us() >= deadline_us) {
					break;
				}
				if (atomic_read(&ar->num_pending_mgmt_tx) > base_pending) {
					lx_delay_ms(1);
					continue;
				}
				unsigned plen = haotian_awdl_dequeue(window->tx_packet, sizeof(window->tx_packet));
				if (plen) {
					error = send_eth_packet(hw, ops, g_awdl.vif, channel, window, proto,
					    window->tx_packet, plen, base_pending, &sent);
					continue;
				}
				lx_delay_ms(1);
			}
			if (window->delivered || sent) {
				lx_log(6, "lx: AWDL early input %u, TX %u", window->delivered, sent);
			}
		}
	}

	uint64_t end_listen_us = began_us + (uint64_t)listen_ms * 1000u;
	while (!error && haotian_awdl_now_us() < end_listen_us) {
		deliver_data(window, proto);
		lx_delay_ms(1);
	}

	__atomic_store_n(&g_awdl.active, NULL, __ATOMIC_RELEASE);
	window->ppdus = READ_ONCE(stats->status_ppdu_done) - ppdus;
	window->mpdus = READ_ONCE(stats->dest_mpdu_done) - mpdus;
	window->pending = READ_ONCE(stats->dest_mon_not_reaped) - pending;
	window->drops = READ_ONCE(stats->dest_mpdu_drop) - drops;
	int cancel = ops->cancel_remain_on_channel(hw, g_awdl.vif);
	int restore = up ? lx_ath12k_awdl_filter(hw, false, false) : 0;
	__atomic_store_n(&g_awdl.offchannel, false, __ATOMIC_RELEASE);
	if (restore) {
		lx_log(4, "lx: AWDL filter restore failed: %d", restore);
	}
	if (!error) {
		error = restore ? restore : cancel;
	}

	consume_actions(window, proto, processed, expired);
	g_awdl.round++;
	g_awdl.prev_freq = frequency;

	if (error || is_diag || !address || window->setup_ms >= listen_ms) {
		bool had_err = error != 0 || window->setup_ms >= listen_ms;
		nw_awdl_quiesce(hw, ops);
		if (had_err) {
			g_awdl.consec_err++;
			uint64_t wait_us = g_awdl.consec_err >= 3u ? 5000000u : 500000u;
			lx_log(4, "lx: AWDL window err=%d setup=%ums (consec=%u, backoff=%llums)",
			    error, window->setup_ms, g_awdl.consec_err, (unsigned long long)(wait_us / 1000u));
			g_awdl.backoff_until_us = haotian_awdl_now_us() + wait_us;
		} else {
			g_awdl.consec_err = 0;
		}
	} else {
		g_awdl.consec_err = 0;
		schedule_next(proto, frequency, home);
	}
	kfree(window);
}
