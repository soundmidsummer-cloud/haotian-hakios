#!/usr/bin/env bash
# Build arm64e ath12k.o for Xiaomi 15 Pro (haotian / SM8750 / WCN7861 Peach v2 17cb:110e)
# from pinned Linux v7.0.14 (ath12k BSD-3-Clause-Clear + MHI host + QMI) and pinned
# UniXNU/Ath12kWifi runtime. Links cleanly into XNU 12377 via HAKIOS_OBJECTS.
#
# Usage: tools/mk-ath12k-haotian.sh [--build-dir DIR] [--out FILE] [--arch arm64e|arm64]
set -euo pipefail

LINUX=v7.0.14
ATH12KWIFI=f6bf561f92cc42761bdd417fce1d53fe1db9477c
ROOT=$(cd "$(dirname "$0")/.." && pwd)
B="$ROOT/work/ath12k-build"
OUT=""
ARCH="arm64e"

while [ $# -gt 0 ]; do
	case "$1" in
		--build-dir) B="$2"; shift 2 ;;
		--out) OUT="$2"; shift 2 ;;
		--arch) ARCH="$2"; shift 2 ;;
		*) echo "Unknown arg: $1" >&2; exit 2 ;;
	esac
done

mkdir -p "$B"
B=$(cd "$B" && pwd)
[ -n "$OUT" ] || OUT="$B/out/ath12k.o"
mkdir -p "$(dirname "$OUT")"
cd "$B"

# --- Fetch pinned sources ---
if [ ! -f deps/linux/drivers/net/wireless/ath/ath12k/core.c ]; then
	rm -rf deps/linux
	mkdir -p deps
	git clone -q --depth 1 --branch "$LINUX" --filter=blob:none --sparse \
		https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git deps/linux
	git -C deps/linux sparse-checkout set --no-cone /drivers/net/wireless/ath/ /drivers/bus/mhi/ /include/ \
		/drivers/soc/qcom/qmi_interface.c /drivers/soc/qcom/qmi_encdec.c
fi
if [ "$(git -C ath12kwifi rev-parse HEAD 2>/dev/null || true)" != "$ATH12KWIFI" ]; then
	rm -rf ath12kwifi
	git clone -q https://github.com/UniXNU/Ath12kWifi.git ath12kwifi
	git -C ath12kwifi checkout -q "$ATH12KWIFI"
fi

# UniXNU/Ath12kWifi (BSD-2-Clause-Patent): freestanding AWDL protocol core (same rev & SHA-256 as K90)
AWDL_REV=1846d2db2bc0adba9ce5a3de7283a958544ef94c
AWDL="$B/awdl/$AWDL_REV"
mkdir -p "$AWDL"
awdl_source() {
	local file="$AWDL/${1##*/}" sha="$2"
	if [ ! -f "$file" ]; then
		curl -fsSL --retry 2 -o "$file.part" "https://raw.githubusercontent.com/UniXNU/Ath12kWifi/$AWDL_REV/$1"
		echo "$sha  $file.part" | shasum -a 256 -c --quiet
		mv "$file.part" "$file"
	else
		echo "$sha  $file" | shasum -a 256 -c --quiet
	fi
}
awdl_source include/nw_awdl_proto.h b26a394aa2b3f209b13911eb93d5e63148d413d7485cdf57605749b5b22e0c73
awdl_source include/nw_p2p_awdl.h 665cde5573970d756e143fabcdbd49b4b447e4a9adf4397594377f2d80918558
awdl_source src/nw_awdl_proto.c 51c8701cbdfbaa05423f64bd60603401e34f7e4c4c309fddbb7c597b256a9b53
awdl_source src/nw_p2p_awdl.c ffb8dd54c2bc42d7b46e3af9d5731ab82b65c4be2c910a9382c13c0eb4148d10

L="$B/deps/linux"
A="$L/drivers/net/wireless/ath/ath12k"
W="$B/ath12kwifi"

rm -rf gen
mkdir -p gen/pinned/linux/soc/qcom gen/pinned/net gen/pinned/uapi/linux gen/ath12k-src/wifi7 gen/mhi-src gen/src gen/shim/src
for h in linux/mhi.h linux/ieee80211.h linux/soc/qcom/qmi.h net/cfg80211.h net/regulatory.h net/codel.h \
	net/ieee80211_radiotap.h; do
	ln -s "$L/include/$h" "gen/pinned/$h"
done
for f in "$L"/include/linux/ieee80211-*.h; do ln -s "$f" gen/pinned/linux/; done
ln -s "$L/include/uapi/linux/nl80211.h" gen/pinned/linux/nl80211.h
ln -s "$L/include/uapi/linux/rfkill.h" gen/pinned/linux/rfkill.h
ln -s "$L/include/uapi/linux/rfkill.h" gen/pinned/uapi/linux/rfkill.h
ln -s "$L/include/net/mac80211.h" gen/pinned/net/mac80211.real.h
for f in "$A"/*.c "$A"/*.h; do ln -s "$f" gen/ath12k-src/; done
for f in "$A"/wifi7/*.c "$A"/wifi7/*.h; do ln -s "$f" gen/ath12k-src/wifi7/; done
rm gen/ath12k-src/trace.h
{
	echo '#ifndef LX_ATH12K_TRACE_H'
	echo '#define LX_ATH12K_TRACE_H'
	grep -ohE "trace_ath12k_[a-z_0-9]+" "$A"/*.c "$A"/*.h "$A"/wifi7/*.c | sort -u | sed 's/.*/#define &(...) ((void)0)/'
	echo '#endif'
} > gen/ath12k-src/trace.h
H="$L/drivers/bus/mhi/host"
for f in "$H"/*.c "$H/internal.h"; do ln -s "$f" gen/mhi-src/; done
cp "$W/shim/mhi/trace.h" gen/mhi-src/trace.h
ln -s "$L/drivers/bus/mhi/common.h" gen/common.h

edit() {
	local f="gen/$1"
	local src
	src=$(readlink "$f" || true)
	[ -n "$src" ] && { rm "$f"; cp "$src" "$f"; }
	python3 -I -c "$2" "$f"
}
PY_HEAD='import sys
p = sys.argv[1]; s = open(p).read()
def sub(old, new, n=1):
    global s
    assert s.count(old) == n, "%s: mark not found %d times: %r" % (p, n, old[:60])
    s = s.replace(old, new)
'
PY_TAIL='
open(p, "w").write(s)'

# 1. Smaller RX rings for lowdma window + RX refill shortfall tracking (refill_pending) + 0007 monitor status buffer size
edit ath12k-src/dp.h "$PY_HEAD
sub('#define DP_RXDMA_BUF_RING_SIZE\t\t4096', '#define DP_RXDMA_BUF_RING_SIZE\t\t512')
sub('#define DP_RX_MAC_BUF_RING_SIZE\t\t2048', '#define DP_RX_MAC_BUF_RING_SIZE\t\t128')
sub('#define RX_MON_STATUS_BUF_RESERVATION\t128\n'
    '#define RX_MON_STATUS_BUF_SIZE\t\t(RX_MON_STATUS_BASE_BUF_SIZE - \\\\\n'
    '\t\t\t\t (RX_MON_STATUS_BUF_RESERVATION + \\\\\n'
    '\t\t\t\t  RX_MON_STATUS_BUF_ALIGN + \\\\\n'
    '\t\t\t\t  SKB_DATA_ALIGN(sizeof(struct skb_shared_info))))\n',
    '/* 0007-monitor-status-size: shim allocates skb_shared_info outside DMA buffer */\n'
    '#define RX_MON_STATUS_BUF_SIZE\t\tRX_MON_STATUS_BASE_BUF_SIZE\n')
sub('struct dp_rxdma_ring {\n\tstruct dp_srng refill_buf_ring;\n\tint bufs_max;\n};',
    'struct dp_rxdma_ring {\n\tstruct dp_srng refill_buf_ring;\n\tint refill_pending; /* outstanding replacements, protected by srng->lock */\n\tint bufs_max;\n};')$PY_TAIL"

# 2. WMI cmd send wait_event_timeout_once + dump unknown events + ensure MODE_11AC_VHT160 in put_wmi_channel + 60 ms active dwell for 5 GHz
edit ath12k-src/wmi.c "$PY_HEAD
i = s.index('int ath12k_wmi_cmd_send('); j = s.index('\n}\n', i)
assert s[i:j].count('wait_event_timeout(') == 1
s = s[:i] + s[i:j].replace('wait_event_timeout(', 'wait_event_timeout_once(') + s[j:]
sub('\t\tath12k_dbg(ab, ATH12K_DBG_WMI, \"Unknown eventid: 0x%x\\\\n\", id);\n',
    '\t\tath12k_dbg(ab, ATH12K_DBG_WMI, \"Unknown eventid: 0x%x\\\\n\", id);\n'
    '\t\tath12k_dbg_dump(ab, ATH12K_DBG_WMI, NULL, \"\", skb->data, skb->len);\n')
sub('\targ->dwell_time_active = 50;\n', '\targ->dwell_time_active = 110;\n')
sub('\targ->dwell_time_active_2g = 0;\n', '\targ->dwell_time_active_2g = 50;\n')
if 'MODE_11AC_VHT160' not in s and 'arg->mode == MODE_11AX_HE160)' in s:
    s = s.replace('arg->mode == MODE_11AX_HE160)', 'arg->mode == MODE_11AX_HE160 ||\n\t\t   arg->mode == MODE_11AC_VHT160)', 1)$PY_TAIL"

# 3. hw.c: Peach v2 (driven as QCC2072) uses external PMIC 32 kHz sleep clock, ASPM off & AUX_UC feature bit only
edit ath12k-src/wifi7/hw.c "$PY_HEAD
sub('\t\t.rfkill_pin = 48,', '\t\t.rfkill_pin = 0,')
i = s.index('.name = \"qcc2072 hw1.0\"')
j = s.index('.internal_sleep_clock = true,', i)
s = s[:j] + '.internal_sleep_clock = false,\t/* peach: haotian runs PMK8550 32 kHz sleep clock */' + s[j + len('.internal_sleep_clock = true,'):]
old = ('.qmi_cnss_feature_bitmap = BIT(CNSS_QDSS_CFG_MISS_V01) |\n\t\t\t\t\t   BIT(CNSS_PCIE_PERST_NO_PULL_V01) |\n'
       '\t\t\t\t\t   BIT(CNSS_AUX_UC_SUPPORT_V01),')
j = s.index(old, i)
s = s[:j] + '.qmi_cnss_feature_bitmap = BIT(CNSS_AUX_UC_SUPPORT_V01),\t/* as cnss2 for peach */' + s[j + len(old):]
j = s.index('.supports_aspm = true,', i)
s = s[:j] + '.supports_aspm = false,\t/* keep ASPM disabled on haotian PCIe0 */' + s[j + len('.supports_aspm = true,'):]$PY_TAIL"

# 3b. Direct UMAC doorbells (wifi_shadow=0 default) & optional TX IOVA align (wifi_iova=0 default)
edit ath12k-src/ce.c "$PY_HEAD
sub('\tif (!ab->hw_params->supports_shadow_regs)\n\t\treturn;\n',
    '\tif (!ab->hw_params->supports_shadow_regs || !({ extern int haotian_wifi_shadow(void); haotian_wifi_shadow(); }))\n\t\treturn;\n')$PY_TAIL"
edit ath12k-src/wifi7/hal.c "$PY_HEAD
sub('\t\tif (!ab->hw_params->supports_shadow_regs) {\n\t\t\tsrng->u.src_ring.hp_addr =',
    '\t\tif (!ab->hw_params->supports_shadow_regs || !({ extern int haotian_wifi_shadow(void); haotian_wifi_shadow(); })) {\n\t\t\tsrng->u.src_ring.hp_addr =')
sub('\t\tif (!ab->hw_params->supports_shadow_regs) {\n\t\t\tsrng->u.dst_ring.tp_addr =',
    '\t\tif (!ab->hw_params->supports_shadow_regs || !({ extern int haotian_wifi_shadow(void); haotian_wifi_shadow(); })) {\n\t\t\tsrng->u.dst_ring.tp_addr =')$PY_TAIL"
edit ath12k-src/wifi7/dp_tx.c "$PY_HEAD
sub('\tu32 iova_mask = dp->hw_params->iova_mask;\n',
    '\tu32 iova_mask = ({ extern int haotian_wifi_iova(void); haotian_wifi_iova() ? (ATH12K_PCIE_MAX_PAYLOAD_SIZE - 1) : dp->hw_params->iova_mask; });\n')
sub('\tbank_config |= u32_encode_bits(0, HAL_TX_BANK_CONFIG_DSCP_TIP_MAP_ID);\n\n\treturn bank_config;\n',
    '\tbank_config |= u32_encode_bits(0, HAL_TX_BANK_CONFIG_DSCP_TIP_MAP_ID);\n\n'
    '\tif (ab->hw_rev == ATH12K_HW_QCC2072_HW10 && ahvif->vdev_type == WMI_VDEV_TYPE_STA) {\n'
    '\t\tbank_config &= ~(HAL_TX_BANK_CONFIG_ADDRX_EN |\n'
    '\t\t\t\t HAL_TX_BANK_CONFIG_ADDRY_EN |\n'
    '\t\t\t\t HAL_TX_BANK_CONFIG_VDEV_ID_CHECK_EN);\n'
    '\t}\n\n'
    '\treturn bank_config;\n')$PY_TAIL"

# 3c. dp_peer.c & dp.c: peer_id==0 lookup fix and bank_profiles NULL guards on firmware restart
edit ath12k-src/dp_peer.c "$PY_HEAD
sub('\tif (!peer_id || peer_id >= ATH12K_DP_PEER_ID_INVALID)\n',
    '\tif (peer_id >= ATH12K_DP_PEER_ID_INVALID)\n')$PY_TAIL"
edit ath12k-src/dp.c "$PY_HEAD
sub('\tspin_lock_bh(&dp->tx_bank_lock);\n\t/* TODO: implement using idr kernel framework*/\n',
    '\tspin_lock_bh(&dp->tx_bank_lock);\n\tif (!dp->bank_profiles) {\n\t\tspin_unlock_bh(&dp->tx_bank_lock);\n\t\treturn DP_INVALID_BANK_ID;\n\t}\n\t/* TODO: implement using idr kernel framework*/\n')
sub('\tspin_lock_bh(&dp->tx_bank_lock);\n\tdp->bank_profiles[bank_id].num_users--;\n\tspin_unlock_bh(&dp->tx_bank_lock);\n',
    '\tif (!dp)\n\t\treturn;\n\tspin_lock_bh(&dp->tx_bank_lock);\n\tif (dp->bank_profiles && bank_id < dp->num_bank_profiles && dp->bank_profiles[bank_id].num_users)\n\t\tdp->bank_profiles[bank_id].num_users--;\n\tspin_unlock_bh(&dp->tx_bank_lock);\n')
sub('\tkfree(dp->bank_profiles);\n\tdp->bank_profiles = NULL;\n',
    '\tif (!dp->bank_profiles)\n\t\treturn;\n\tspin_lock_bh(&dp->tx_bank_lock);\n\tkfree(dp->bank_profiles);\n\tdp->bank_profiles = NULL;\n\tdp->num_bank_profiles = 0;\n\tspin_unlock_bh(&dp->tx_bank_lock);\n')$PY_TAIL"

# 4. qmi.c / qmi.h: MLO cap always sent, AUX non-fatal, QDSS, OL CPR, CBC, configurable feature/nm_modem/nocbc
edit ath12k-src/qmi.c "$PY_HEAD
sub('\tif (!ag->mlo_capable) {\n\t\tath12k_dbg(ab, ATH12K_DBG_QMI,\n\t\t\t   \"MLO is disabled hence skip QMI MLO cap\");\n\t\treturn 0;\n\t}\n\n', '')
sub('\t\t\tath12k_warn(ab, \"qmi failed to send aux_uc info req: %d\\\\n\", ret);\n\t\t\treturn ret;\n',
    '\t\t\tath12k_warn(ab, \"qmi failed to send aux_uc info req: %d (continuing)\\\\n\", ret);\n\t\t\tret = 0;\n')
sub('\tif (ab->hw_params->internal_sleep_clock) {\n\t\treq.nm_modem_valid = 1;\n',
    '\tif (ab->hw_params->internal_sleep_clock || ({ extern int haotian_wifi_nm_modem(void); haotian_wifi_nm_modem(); })) {\n\t\treq.nm_modem_valid = 1;\n')
sub('\t\treq.feature_list = ab->hw_params->qmi_cnss_feature_bitmap;\n',
    '\t\treq.feature_list = ({ extern uint64_t haotian_wifi_features(uint64_t); haotian_wifi_features(ab->hw_params->qmi_cnss_feature_bitmap); });\n')
sub('\tif (ab->hw_params->supports_shadow_regs) {\n\t\treq->shadow_reg_v3_valid = 1;\n',
    '\tif (ab->hw_params->supports_shadow_regs && ({ extern int haotian_wifi_shadow(void); haotian_wifi_shadow(); })) {\n\t\treq->shadow_reg_v3_valid = 1;\n')$PY_TAIL"

for f in qmi.h qmi.c; do
	src=$(readlink "gen/ath12k-src/$f" || true)
	[ -n "$src" ] && { rm "gen/ath12k-src/$f"; cp "$src" "gen/ath12k-src/$f"; }
done
python3 -I "$ROOT/tools/ath12k-qdss.py" gen/ath12k-src/qmi.c
python3 -I "$ROOT/tools/ath12k-olcpr.py" gen/ath12k-src/qmi.h gen/ath12k-src/qmi.c
python3 -I "$ROOT/tools/ath12k-cbc.py" gen/ath12k-src/qmi.c

edit ath12k-src/qmi.c "$PY_HEAD
sub('if (!nw_cbc_tried && !ab->qmi.cal_done && nw_cbc(ab))',
    'if (!nw_cbc_tried && !ab->qmi.cal_done && !({ extern int haotian_wifi_no_cbc(void); haotian_wifi_no_cbc(); }) && nw_cbc(ab))')$PY_TAIL"

# 5. mac.c: always use board en0 MAC, scan link guard, settle/nonss/noidleps/sar/passive/vcmode/coex hooks
edit ath12k-src/mac.c "$PY_HEAD
old = '\t\t\tar->mac_addr[4] += ar->pdev_idx;\n\t\t}\n'
sub(old, old + '\t\t{\n\t\t\tnw_board_mac(ar->mac_addr);\n\t\t\tar->mac_addr[4] += ar->pdev_idx;\n\t\t}\n')
sub('#include \"mac.h\"\n', '#include \"mac.h\"\nvoid nw_board_mac(u8 *a);\n')
old = '\tscan_links_map = ~ahvif->links_map & ATH12K_SCAN_LINKS_MASK;\n'
sub(old, '\tif (!ahvif->links_map)\n\t\treturn 0;\n' + old)
old = '\tath12k_dbg(ab, ATH12K_DBG_MAC, \"vdev %pM created, vdev_id %d\\\\n\",\n\t\t   vif->addr, arvif->vdev_id);\n'
sub(old, old + '\t{ extern void haotian_wifi_settle(void); haotian_wifi_settle(); }\n'
    '\t{ extern int haotian_wifi_coex(void); extern int ath12k_wmi_coex_config(struct ath12k *, u32, u32, const u32 *);\n'
    '\t  static const u32 coex[7][7] = { { 12, 0x0a0a }, { 19, (u32)-80 }, { 24, 0 }, { 25, 25 }, { 26, (u32)-65 },\n'
    '\t\t{ 27, (u32)-25, (u32)-21, (u32)-20, (u32)-16, (u32)-15, (u32)-11 }, { 42, 1 } };\n'
    '\t  if (haotian_wifi_coex())\n'
    '\t\tfor (int i = 0; i < 7; i++)\n'
    '\t\t\tif (ath12k_wmi_coex_config(ar, arvif->vdev_id, coex[i][0], &coex[i][1]))\n'
    '\t\t\t\tath12k_warn(ab, \"coex config %u not sent\\\\n\", coex[i][0]); }\n')
old = '\tnss = hweight32(ar->cfg_tx_chainmask) ? : 1;\n\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id,\n\t\t\t\t\t    WMI_VDEV_PARAM_NSS, nss);\n'
sub(old, '\tnss = hweight32(ar->cfg_tx_chainmask) ? : 1;\n\t{ extern int haotian_wifi_skip_nss(void); if (haotian_wifi_skip_nss()) goto nss_done_16; }\n\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id,\n\t\t\t\t\t    WMI_VDEV_PARAM_NSS, nss);\n')
sub('\t\t\t    arvif->vdev_id, ar->cfg_tx_chainmask, nss, ret);\n\t\tgoto err_vdev_del;\n\t}\n',
    '\t\t\t    arvif->vdev_id, ar->cfg_tx_chainmask, nss, ret);\n\t\tgoto err_vdev_del;\n\t}\nnss_done_16:\t;\n')
sub('\t/* allow device to enter IMPS */\n\tif (ab->hw_params->idle_ps) {\n',
    '\t/* allow device to enter IMPS */\n\tif (ab->hw_params->idle_ps && ({ extern int haotian_wifi_idle_ps(void); haotian_wifi_idle_ps(); })) {\n')
sub('\trcu_assign_pointer(ab->pdevs_active[ar->pdev_idx],\n\t\t\t   &ab->pdevs[ar->pdev_idx]);\n',
    '\t{ extern int haotian_wifi_sar(void); int sar = haotian_wifi_sar();\n'
    '\t  if (sar > 0) {\n'
    '\t\tret = ath12k_wmi_pdev_set_param(ar, WMI_PDEV_PARAM_TXPOWER_LIMIT2G, (1u << 8) | (u32)sar, pdev->pdev_id);\n'
    '\t\tif (!ret) ret = ath12k_wmi_pdev_set_param(ar, WMI_PDEV_PARAM_TXPOWER_LIMIT5G, (1u << 8) | (u32)sar, pdev->pdev_id);\n'
    '\t\tar->txpower_limit_2g = ar->txpower_limit_5g = (1u << 8) | (u32)sar;\n'
    '\t  } }\n'
    '\trcu_assign_pointer(ab->pdevs_active[ar->pdev_idx],\n\t\t\t   &ab->pdevs[ar->pdev_idx]);\n'
    '\tif (test_bit(WMI_TLV_SERVICE_REG_CC_EXT_EVENT_SUPPORT, ab->wmi_ab.svc_map) &&\n'
    '\t    (ar->alpha2[0] != \'U\' || ar->alpha2[1] != \'S\')) {\n'
    '\t\tstruct wmi_set_current_country_arg cc_arg = {};\n'
    '\t\tath12k_info(ab, \"boot regd: switching country %.2s -> US for full 5 GHz U-NII-2E (5470-5725 MHz)\\\\n\", ar->alpha2);\n'
    '\t\tmemcpy(&cc_arg.alpha2, \"US\", 2);\n'
    '\t\tmemcpy(&ar->alpha2, \"US\", 2);\n'
    '\t\tar->regdom_set_by_user = true;\n'
    '\t\treinit_completion(&ar->regd_update_completed);\n'
    '\t\tif (ath12k_wmi_send_set_current_country_cmd(ar, &cc_arg) == 0) {\n'
    '\t\t\twait_for_completion_timeout(&ar->regd_update_completed, msecs_to_jiffies(500));\n'
    '\t\t\tath12k_reg_update_chan_list(ar, false);\n'
    '\t\t}\n'
    '\t}\n')
sub('\tparam_id = WMI_VDEV_PARAM_RTS_THRESHOLD;\n'
    '\tparam_value = hw->wiphy->rts_threshold;\n'
    '\tar->rts_threshold = param_value;\n'
    '\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id,\n'
    '\t\t\t\t\t    param_id, param_value);\n'
    '\tif (ret) {\n'
    '\t\tath12k_warn(ar->ab, \"failed to set rts threshold for vdev %d: %d\\\\n\",\n'
    '\t\t\t    arvif->vdev_id, ret);\n'
    '\t}\n',
    '\tparam_id = WMI_VDEV_PARAM_RTS_THRESHOLD;\n'
    '\tparam_value = hw->wiphy->rts_threshold;\n'
    '\tar->rts_threshold = param_value;\n'
    '\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id,\n'
    '\t\t\t\t\t    param_id, param_value);\n'
    '\tif (ret) {\n'
    '\t\tath12k_warn(ar->ab, \"failed to set rts threshold for vdev %d: %d\\\\n\",\n'
    '\t\t\t    arvif->vdev_id, ret);\n'
    '\t}\n'
    '\tif (hw->wiphy->frag_threshold && hw->wiphy->frag_threshold < 0x10000u) {\n'
    '\t\t(void)ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id,\n'
    '\t\t\t\t\t\t    WMI_VDEV_PARAM_FRAGMENTATION_THRESHOLD,\n'
    '\t\t\t\t\t\t    hw->wiphy->frag_threshold);\n'
    '\t}\n')
sub('\tif (req->n_ssids) {\n\t\targ->num_ssids = req->n_ssids;\n',
    '\tif (req->n_ssids && !({ extern int haotian_wifi_passive(void); haotian_wifi_passive(); })) {\n\t\targ->num_ssids = req->n_ssids;\n')
sub('\t} else {\n\t\targ->scan_f_passive = 1;\n\t}\n\n\tif (n_channels) {\n',
    '\t} else {\n'
    '\t\targ->scan_f_passive = 1;\n'
    '\t\targ->scan_f_promisc_mode = 1;\n'
    '\t\targ->dwell_time_passive = 300;\n'
    '\t}\n\n\tif (n_channels) {\n')
sub('\t/* txpwr is set as 2 units per dBm in FW*/\n\ttxpower = min_t(u32, max_t(u32, ar->min_tx_power, txpower),\n\t\t\tar->max_tx_power) * 2;\n',
    '\t/* txpwr is set as 2 units per dBm in FW*/\n\ttxpower = min_t(u32, max_t(u32, ar->min_tx_power, txpower),\n\t\t\tar->max_tx_power) * 2;\n'
    '\t{ extern int haotian_wifi_sar(void); int sar = haotian_wifi_sar();\n'
    '\t  if (sar > 0 && txpower > sar) txpower = sar; }\n')
sub('\tret = ath12k_wmi_pdev_set_param(ar, WMI_PDEV_PARAM_PMF_QOS,\n',
    '\t{ extern uint32_t haotian_wifi_vcmode(void); uint32_t vc = haotian_wifi_vcmode();\n'
    '\t  if (vc != 0 && ath12k_wmi_pdev_set_param(ar, 0x9a, vc, pdev->pdev_id) != 0) ath12k_warn(ab, \"vc mode %u refused\\\\n\", vc); }\n'
    '\tret = ath12k_wmi_pdev_set_param(ar, WMI_PDEV_PARAM_PMF_QOS,\n')
# 5 GHz on Peach v2 (QCC2072): downgrade EHT -> VHT (or HE) and clear passive flag for STA joining a beaconing AP
vi = s.index('ath12k_mac_vdev_start_restart('); vj = s.index('\n}\n', vi)
vs = s[vi:vj]
assert vs.count('\targ.min_power = 0;\n') == 1
vs = vs.replace('\targ.min_power = 0;\n',
    '\t{ extern int haotian_wifi_vdev_ac(void); int vac = haotian_wifi_vdev_ac();\n'
    '\t  if (chandef->chan->band == NL80211_BAND_5GHZ && vac != 99) {\n'
    '\t\tif (vac == 2) {\n'
    '\t\t\tif (arg.mode == MODE_11BE_EHT160) arg.mode = MODE_11AX_HE160;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT80) arg.mode = MODE_11AX_HE80;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT40) arg.mode = MODE_11AX_HE40;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT20) arg.mode = MODE_11AX_HE20;\n'
    '\t\t} else if (vac == 1 || (vac == 0 && ab->hw_rev == ATH12K_HW_QCC2072_HW10)) {\n'
    '\t\t\tif (arg.mode == MODE_11BE_EHT160) arg.mode = MODE_11AC_VHT160;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT80) arg.mode = MODE_11AC_VHT80;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT40) arg.mode = MODE_11AC_VHT40;\n'
    '\t\t\telse if (arg.mode == MODE_11BE_EHT20) arg.mode = MODE_11AC_VHT20;\n'
    '\t\t}\n'
    '\t  } }\n'
    '\targ.min_power = 0;\n', 1)
assert vs.count('\targ.passive |= !!(chandef->chan->flags & IEEE80211_CHAN_NO_IR);\n') == 1
vs = vs.replace('\targ.passive |= !!(chandef->chan->flags & IEEE80211_CHAN_NO_IR);\n',
    '\targ.passive |= !!(chandef->chan->flags & IEEE80211_CHAN_NO_IR);\n'
    '\tif (ahvif->vdev_type == WMI_VDEV_TYPE_STA) {\n'
    '\t\targ.passive = 0;\n'
    '\t\targ.chan_radar = 0;\n'
    '\t\tif (chandef->chan->center_freq >= 5470 && chandef->chan->center_freq <= 5725 &&\n'
    '\t\t    test_bit(WMI_TLV_SERVICE_REG_CC_EXT_EVENT_SUPPORT, ab->wmi_ab.svc_map) &&\n'
    '\t\t    (ar->alpha2[0] != \'U\' || ar->alpha2[1] != \'S\')) {\n'
    '\t\t\tstruct wmi_set_current_country_arg cc_arg = {};\n'
    '\t\t\tath12k_info(ab, \"5 GHz U-NII-2E (%u MHz) outside CN regd: switching country to US\\\\n\", chandef->chan->center_freq);\n'
    '\t\t\tmemcpy(&cc_arg.alpha2, \"US\", 2);\n'
    '\t\t\tmemcpy(&ar->alpha2, \"US\", 2);\n'
    '\t\t\tath12k_mac_11d_scan_stop(ar);\n'
    '\t\t\tar->regdom_set_by_user = true;\n'
    '\t\t\treinit_completion(&ar->regd_update_completed);\n'
    '\t\t\tif (ath12k_wmi_send_set_current_country_cmd(ar, &cc_arg) == 0) {\n'
    '\t\t\t\twait_for_completion_timeout(&ar->regd_update_completed, msecs_to_jiffies(500));\n'
    '\t\t\t\tath12k_reg_update_chan_list(ar, false);\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n', 1)
s = s[:vi] + vs + s[vj:]$PY_TAIL"

# 5b. reg.c: keep 5 GHz in ar->freq_range on single_pdev_only 6 GHz-capable chips (WCN7861/QCC2072)
#     when regdomain (e.g. CN) has 0 6 GHz rules, and fix band[] index (NL80211_BAND_* vs WMI_HOST_WLAN_*_CAP)
edit ath12k-src/reg.c "$PY_HEAD
sub('\tif (supported_bands & WMI_HOST_WLAN_2GHZ_CAP) {\n'
    '\t\tif (ab->hw_params->single_pdev_only) {\n'
    '\t\t\tphy_id = ar->pdev->cap.band[WMI_HOST_WLAN_2GHZ_CAP].phy_id;\n'
    '\t\t\treg_cap = &ab->hal_reg_cap[phy_id];\n'
    '\t\t}\n'
    '\n'
    '\t\tfreq_low = max(reg_cap->low_2ghz_chan, ab->reg_freq_2ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_2ghz_chan, ab->reg_freq_2ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n'
    '\n'
    '\tif (supported_bands & WMI_HOST_WLAN_5GHZ_CAP && !ar->supports_6ghz) {\n'
    '\t\tif (ab->hw_params->single_pdev_only) {\n'
    '\t\t\tphy_id = ar->pdev->cap.band[WMI_HOST_WLAN_5GHZ_CAP].phy_id;\n'
    '\t\t\treg_cap = &ab->hal_reg_cap[phy_id];\n'
    '\t\t}\n'
    '\n'
    '\t\tfreq_low = max(reg_cap->low_5ghz_chan, ab->reg_freq_5ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_5ghz_chan, ab->reg_freq_5ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n'
    '\n'
    '\tif (supported_bands & WMI_HOST_WLAN_5GHZ_CAP && ar->supports_6ghz) {\n'
    '\t\tfreq_low = max(reg_cap->low_5ghz_chan, ab->reg_freq_6ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_5ghz_chan, ab->reg_freq_6ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n',
    '\tif (supported_bands & WMI_HOST_WLAN_2GHZ_CAP) {\n'
    '\t\tif (ab->hw_params->single_pdev_only) {\n'
    '\t\t\tphy_id = ar->pdev->cap.band[NL80211_BAND_2GHZ].phy_id;\n'
    '\t\t\treg_cap = &ab->hal_reg_cap[phy_id];\n'
    '\t\t}\n'
    '\n'
    '\t\tfreq_low = max(reg_cap->low_2ghz_chan, ab->reg_freq_2ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_2ghz_chan, ab->reg_freq_2ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n'
    '\n'
    '\tif (supported_bands & WMI_HOST_WLAN_5GHZ_CAP &&\n'
    '\t    (!ar->supports_6ghz || ab->hw_params->single_pdev_only)) {\n'
    '\t\tif (ab->hw_params->single_pdev_only) {\n'
    '\t\t\tphy_id = ar->pdev->cap.band[NL80211_BAND_5GHZ].phy_id;\n'
    '\t\t\treg_cap = &ab->hal_reg_cap[phy_id];\n'
    '\t\t}\n'
    '\n'
    '\t\tfreq_low = max(reg_cap->low_5ghz_chan, ab->reg_freq_5ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_5ghz_chan, ab->reg_freq_5ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n'
    '\n'
    '\tif (supported_bands & WMI_HOST_WLAN_5GHZ_CAP && ar->supports_6ghz &&\n'
    '\t    ab->reg_freq_6ghz.end_freq > 0) {\n'
    '\t\tif (ab->hw_params->single_pdev_only) {\n'
    '\t\t\tphy_id = ar->pdev->cap.band[NL80211_BAND_5GHZ].phy_id;\n'
    '\t\t\treg_cap = &ab->hal_reg_cap[phy_id];\n'
    '\t\t}\n'
    '\n'
    '\t\tfreq_low = max(reg_cap->low_5ghz_chan, ab->reg_freq_6ghz.start_freq);\n'
    '\t\tfreq_high = min(reg_cap->high_5ghz_chan, ab->reg_freq_6ghz.end_freq);\n'
    '\n'
    '\t\tath12k_mac_update_freq_range(ar, freq_low, freq_high);\n'
    '\t}\n')
if '\tch->dfs_set = !!(channel->flags & IEEE80211_CHAN_RADAR);\n' in s:
    s = s.replace('\tch->dfs_set = !!(channel->flags & IEEE80211_CHAN_RADAR);\n',
        '\tch->dfs_set = false;\n', 1)
if '\tch->is_chan_passive = !!(channel->flags & IEEE80211_CHAN_NO_IR);\n' in s:
    s = s.replace('\tch->is_chan_passive = !!(channel->flags & IEEE80211_CHAN_NO_IR);\n',
        '\tch->is_chan_passive = false;\n', 1)
if '\tch->is_chan_passive = !!(channel->flags & IEEE80211_CHAN_NO_IR) || ch->dfs_set;\n' in s:
    s = s.replace('\tch->is_chan_passive = !!(channel->flags & IEEE80211_CHAN_NO_IR) || ch->dfs_set;\n',
        '\tch->is_chan_passive = false;\n', 1)$PY_TAIL"

# 6. wmi.c: coex config command + Peach v2 STA powersave skip (prevents WMI_STA_POWERSAVE_PARAM_CMDID credit timeout)
edit ath12k-src/wmi.c "$PY_HEAD
sub('int ath12k_wmi_pdev_set_ps_mode(struct ath12k *ar, int vdev_id, u32 enable)\n{\n\tstruct ath12k_wmi_pdev *wmi = ar->wmi;\n',
    'int ath12k_wmi_coex_config(struct ath12k *ar, u32 vdev_id, u32 type, const u32 *args)\n'
    '{\n'
    '\tstruct ath12k_wmi_pdev *wmi = ar->wmi;\n'
    '\tstruct sk_buff *skb = ath12k_wmi_alloc_skb(wmi->wmi_ab, 9 * sizeof(__le32));\n'
    '\t__le32 *cmd;\n\tint ret;\n\n'
    '\tif (!skb) return -ENOMEM;\n'
    '\tcmd = (__le32 *)skb->data;\n'
    '\tcmd[0] = ath12k_wmi_tlv_cmd_hdr(WMI_TAG_COEX_CONFIG_CMD, 9 * sizeof(__le32));\n'
    '\tcmd[1] = cpu_to_le32(vdev_id);\n'
    '\tcmd[2] = cpu_to_le32(type);\n'
    '\tfor (int i = 0; i < 6; i++) cmd[3 + i] = cpu_to_le32(args[i]);\n'
    '\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_COEX_CONFIG_CMDID);\n'
    '\tif (ret) dev_kfree_skb(skb);\n'
    '\treturn ret;\n}\n\n'
    'int ath12k_wmi_pdev_set_ps_mode(struct ath12k *ar, int vdev_id, u32 enable)\n{\n'
    '\tstruct ath12k_wmi_pdev *wmi = ar->wmi;\n'
    '\t{ extern int haotian_wifi_skip_sta_ps(void); if (haotian_wifi_skip_sta_ps()) return 0; }\n')
sub('int ath12k_wmi_set_sta_ps_param(struct ath12k *ar, u32 vdev_id,\n\t\t\t\tu32 param, u32 param_value)\n{\n\tstruct ath12k_wmi_pdev *wmi = ar->wmi;\n',
    'int ath12k_wmi_set_sta_ps_param(struct ath12k *ar, u32 vdev_id,\n\t\t\t\tu32 param, u32 param_value)\n{\n'
    '\tstruct ath12k_wmi_pdev *wmi = ar->wmi;\n'
    '\t{ extern int haotian_wifi_skip_sta_ps(void); if (haotian_wifi_skip_sta_ps()) return 0; }\n')$PY_TAIL"

# 7. RX reorder queue descriptors in DMA memory & RX refill fix
edit ath12k-src/wifi7/dp_rx.c "$PY_HEAD
sub('vaddr = kzalloc(hw_desc_sz + HAL_LINK_DESC_ALIGN - 1, GFP_ATOMIC);', 'vaddr = lx_dma_zalloc(hw_desc_sz + HAL_LINK_DESC_ALIGN - 1);')
old = ('\tif (!total_msdu_reaped)\n\t\tgoto exit;\n\n\tfor (device_id = 0; device_id < ATH12K_MAX_DEVICES; device_id++) {\n'
       '\t\tif (!num_buffs_reaped[device_id])\n\t\t\tcontinue;\n\n\t\tpartner_dp = ath12k_dp_hw_grp_to_dp(dp_hw_grp, device_id);\n'
       '\t\trx_ring = &partner_dp->rx_refill_buf_ring;\n\n\t\tath12k_dp_rx_bufs_replenish(partner_dp,')
sub(old, old.replace('\tif (!total_msdu_reaped)\n\t\tgoto exit;\n\n', ''))
sub('exit:\n\treturn total_msdu_reaped;', '\treturn total_msdu_reaped;')$PY_TAIL"
edit ath12k-src/dp_rx.c "$PY_HEAD
sub('\tint num_free;\n\tint num_remain;\n\tu32 cookie;\n',
    '\tint num_free;\n\tint num_remain;\n\tint pending;\n\tu32 cookie;\n')
sub('\tnum_free = ath12k_hal_srng_src_num_free(ab, srng, true);\n'
    '\tif (!req_entries && (num_free > (rx_ring->bufs_max * 3) / 4))\n'
    '\t\treq_entries = num_free;\n',
    '\tnum_free = ath12k_hal_srng_src_num_free(ab, srng, true);\n'
    '\t/* Track short refills (e.g. temporary DMA/skb pressure) so nw_wifi_step() retries. */\n'
    '\tpending = rx_ring->refill_pending;\n'
    '\tif (!list_empty(used_list)) {\n'
    '\t\tpending += req_entries;\n'
    '\t} else if (!req_entries) {\n'
    '\t\tif (num_free > (rx_ring->bufs_max * 3) / 4)\n'
    '\t\t\tpending = max(pending, num_free);\n'
    '\t\treq_entries = pending;\n'
    '\t} else {\n'
    '\t\treq_entries = min(req_entries, pending);\n'
    '\t}\n')
sub('out:\n\tath12k_hal_srng_access_end(ab, srng);\n',
    'out:\n\tWRITE_ONCE(rx_ring->refill_pending, pending - (req_entries - num_remain));\n'
    '\tath12k_hal_srng_access_end(ab, srng);\n')
sub('\trx_ring->bufs_max = rx_ring->refill_buf_ring.size /\n'
    '\t\t\tath12k_hal_srng_get_entrysize(ab, HAL_RXDMA_BUF);\n',
    '\trx_ring->refill_pending = 0;\n'
    '\trx_ring->bufs_max = rx_ring->refill_buf_ring.size /\n'
    '\t\t\tath12k_hal_srng_get_entrysize(ab, HAL_RXDMA_BUF);\n')
sub('\t\tkfree(tid_qbuf->vaddr);', '\t\tlx_dma_kfree(tid_qbuf->vaddr);')$PY_TAIL"

# 8. HTT stats + MHI pre-load + MHI pm flush_work & post-cycle reset skip
edit ath12k-src/dp_htt.c "$PY_HEAD
sub('\t\tath12k_debugfs_htt_ext_stats_handler(ab, skb);',
    '\t\t{ extern void nw_htt_ext_stats(struct ath12k_base *, struct sk_buff *); nw_htt_ext_stats(ab, skb); }')$PY_TAIL"
edit mhi-src/boot.c "$PY_HEAD
old = '\tret = request_firmware(&firmware, fw_name, dev);'
sub(old, '\t{ extern void nw_mhi_pre_load(struct mhi_controller *); nw_mhi_pre_load(mhi_cntrl); }\n' + old)$PY_TAIL"
edit mhi-src/pm.c "$PY_HEAD
sub('\t/* Wait for shutdown to complete */\n\tflush_work(&mhi_cntrl->st_worker);\n',
    '\tif (cancel_work_sync(&mhi_cntrl->st_worker))\n\t\tmhi_cntrl->st_worker.func(&mhi_cntrl->st_worker);\n')
sub('\t/* Trigger MHI RESET so that the device will not access host memory */\n\tif (!MHI_PM_IN_FATAL_STATE(mhi_cntrl->pm_state)) {\n\t\t/* Skip MHI RESET if in RDDM state */\n',
    '\t/* Trigger MHI RESET so that the device will not access host memory */\n\tif (!MHI_PM_IN_FATAL_STATE(mhi_cntrl->pm_state) && !({ extern int haotian_wifi_just_cycled(void); haotian_wifi_just_cycled(); })) {\n\t\t/* Skip MHI RESET if in RDDM state */\n')$PY_TAIL"

# 9. Peach v2 (17cb:110e) as QCC2072 UMAC + WCN7850 GCC (0x1e40304) + board data lookup + hwmode + HTC credits
edit ath12k-src/core.h "$PY_HEAD
sub('#define ATH12K_RESET_TIMEOUT_HZ\t\t\t(20 * HZ)', '#define ATH12K_RESET_TIMEOUT_HZ\t\t\t(2 * HZ)')
sub('#define ATH12K_RESET_MAX_FAIL_COUNT_FIRST\t3', '#define ATH12K_RESET_MAX_FAIL_COUNT_FIRST\t12')
sub('#define ATH12K_RESET_MAX_FAIL_COUNT_FINAL\t5', '#define ATH12K_RESET_MAX_FAIL_COUNT_FINAL\t12')$PY_TAIL"
edit ath12k-src/pci.c "$PY_HEAD
sub('static void ath12k_pci_soc_global_reset(struct ath12k_base *ab)\n',
    'void nw_pci_restore_window(struct ath12k_base *ab) { ath12k_pci_restore_window(ab); }\n'
    'static bool g_haotian_wake_held;\n\n'
    'static void ath12k_pci_soc_global_reset(struct ath12k_base *ab)\n')
sub('\tif (power_on) {\n\t\tath12k_pci_enable_ltssm(ab);\n\t\tath12k_pci_clear_all_intrs(ab);\n',
    '\t/* Always restore PCIe window + arm LTSSM/PCIE_HOT_RST before SOC_GLOBAL_RESET (cold WLAN_EN clears both!) */\n'
    '\tath12k_pci_restore_window(ab);\n'
    '\tath12k_pci_enable_ltssm(ab);\n'
    '\tif (power_on) {\n\t\tath12k_pci_clear_all_intrs(ab);\n')
sub('\tath12k_pci_ce_irq_disable_sync(ab);\n\tath12k_ce_cleanup_pipes(ab);\n',
    '\tath12k_pci_ce_irq_disable_sync(ab);\n\tath12k_ce_cleanup_pipes(ab);\n'
    '\tif (g_haotian_wake_held && ab_pci->mhi_ctrl && ab_pci->mhi_ctrl->mhi_dev) {\n'
    '\t\tg_haotian_wake_held = false;\n'
    '\t\tmhi_device_put(ab_pci->mhi_ctrl->mhi_dev);\n'
    '\t}\n')
sub('\tath12k_pci_ce_irqs_enable(ab);\n\tath12k_ce_rx_post_buf(ab);\n',
    '\t{ extern int haotian_wifi_force_wake(void);\n'
    '\t  if (haotian_wifi_force_wake()) {\n'
    '\t\tif (!g_haotian_wake_held && ab_pci->mhi_ctrl && ab_pci->mhi_ctrl->mhi_dev &&\n'
    '\t\t    mhi_device_get_sync(ab_pci->mhi_ctrl->mhi_dev) == 0)\n'
    '\t\t\tg_haotian_wake_held = true;\n'
    '\t\tath12k_pci_force_wake(ab);\n'
    '\t\tath12k_info(ab, \"haotian: MHI wake_lock=%d PCIE_SOC_WAKE=1\\\\n\", g_haotian_wake_held);\n'
    '\t  } }\n'
    '\tath12k_pci_ce_irqs_enable(ab);\n\tath12k_ce_rx_post_buf(ab);\n')
sub('\tath12k_dbg(ab, ATH12K_DBG_PCI, \"pci pcie_hot_rst 0x%x\\\\n\", val);\n\n\tmdelay(5);\n}\n',
    '\tath12k_dbg(ab, ATH12K_DBG_PCI, \"pci pcie_hot_rst 0x%x\\\\n\", val);\n\n\tmdelay(5);\n'
    '\t{ extern void haotian_wifi_post_hot_rst(void); haotian_wifi_post_hot_rst(); }\n}\n')$PY_TAIL"
edit ath12k-src/wifi7/pci.c "$PY_HEAD
sub('#define QCC2072_DEVICE_ID\t\t0x1112\n', '#define QCC2072_DEVICE_ID\t\t0x1112\n#define PEACH_DEVICE_ID\t\t\t0x110e\n')
sub('\t{ PCI_VDEVICE(QCOM, QCC2072_DEVICE_ID) },\n', '\t{ PCI_VDEVICE(QCOM, QCC2072_DEVICE_ID) },\n\t{ PCI_VDEVICE(QCOM, PEACH_DEVICE_ID) },\n')
sub('\tcase QCC2072_DEVICE_ID:\n\t\tab->id.bdf_search', '\tcase QCC2072_DEVICE_ID:\n\tcase PEACH_DEVICE_ID:\n\t\tab->id.bdf_search')$PY_TAIL"
edit ath12k-src/wifi7/hal_qcc2072.c "$PY_HEAD
sub('.gcc_gcc_pcie_hot_rst = 0x1e65304,', '.gcc_gcc_pcie_hot_rst = 0x1e40304,\t/* peach GCC at 0x1e40000 */')$PY_TAIL"
edit ath12k-src/core.c "$PY_HEAD
old = '\tbd_api = 1;\n\tret = ath12k_core_fetch_board_data_api_1(ab, bd, ATH12K_DEFAULT_BOARD_FILE);\n'
sub(old, '\tbd_api = 1;\n\t{\n\t\tchar peach[24];\n\t\tu32 id = ab->qmi.target.board_id;\n\n'
    '\t\tif (id < 0xff)\n\t\t\tsnprintf(peach, sizeof(peach), \"bdwlan.e%02x\", id);\n'
    '\t\telse if (id == 0xff)\n\t\t\tsnprintf(peach, sizeof(peach), \"bdwlan.elf\");\n'
    '\t\telse\n\t\t\tsnprintf(peach, sizeof(peach), \"bdwlan%02x.e%02x\", (id >> 8) & 0xff, id & 0xff);\n'
    '\t\tath12k_info(ab, \"board data: board id 0x%x, %s\\\\n\", id, peach);\n'
    '\t\tif (!ath12k_core_fetch_board_data_api_1(ab, bd, peach) ||\n'
    '\t\t    !ath12k_core_fetch_board_data_api_1(ab, bd, \"bdwlan.elf\"))\n\t\t\tgoto success;\n\t}\n'
    + old.replace('\tbd_api = 1;\n', ''))
sub('\t\tret = ath12k_wmi_set_hw_mode(ab, WMI_HOST_HW_MODE_DBS);\n',
    '\t\tif (ab->hw_rev == ATH12K_HW_QCC2072_HW10)\n\t\t\tath12k_wmi_disable_async_sbs(ab);\n'
    '\t\t{ extern int haotian_wifi_hw_mode(void); int m = haotian_wifi_hw_mode();\n'
    '\t\tret = m < 0 ? 0 : ath12k_wmi_set_hw_mode(ab, (enum wmi_host_hw_mode_config_type)m); }\n')$PY_TAIL"
edit ath12k-src/htc.c "$PY_HEAD
sub('\thtc->total_transmit_credits = credit_count;\n',
    '\thtc->total_transmit_credits = ({ extern uint32_t haotian_wifi_credits(uint32_t); haotian_wifi_credits(credit_count); });\n')$PY_TAIL"

# 10. Ath12kWifi runtime recovery, QRTR logging, dispatcher trace/quiet
cp "$W/src/nw_wifi.c" "$W/src/nw_mac80211.c" "$W/src/nw_sta.c" "$W/src/nw_qrtr.c" gen/src/
cp "$W/shim/src/lx_rt.c" gen/shim/src/lx_rt.c

edit src/nw_wifi.c "$PY_HEAD
sub('#include \"pci.h\"\n', '#include \"dp_rx.h\"\n#include \"pci.h\"\n')
sub('static void wmi_stuck(void) {\n',
    '#define NW_RESTARTS_MOST 12\nstatic int g_restarts;\n'
    'void haotian_wifi_cycle(void);\n'
    'void haotian_wifi_diag(void);\n'
    'void nw_pci_restore_window(struct ath12k_base *ab);\n'
    'void nw_wifi_restarted(void) { g_wmi_stuck = 0; }\n'
    'int nw_wifi_tx_inflight(void) {\n'
    '  if (!g_hw) return 0;\n'
    '  struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0); struct ath12k_dp *dp = ath12k_ab_to_dp(ar->ab);\n'
    '  u32 enq = dp->device_stats.tx_enqueued[0], cmp = dp->device_stats.tx_completed[0];\n'
    '  return enq > cmp ? (int)(enq - cmp) : 0;\n'
    '}\n'
    'void nw_wifi_diag_quiet(void) {\n'
    '  if (!g_hw) return;\n'
    '  struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0); struct ath12k_base *ab = ar->ab;\n'
    '  struct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
    '  for (int cp = 1; cp <= 4; cp++) ring_state(ab, cp);\n'
    '  { struct hal_srng *s = &ab->hal.srng_list[dp->tx_ring[0].tcl_data_ring.ring_id];\n'
    '    lx_log(3, \"quiet: tcl0 hp %u reap %u cached-tp %u tp %u enq %u compl %u\",\n'
    '           s->u.src_ring.hp, s->u.src_ring.reap_hp, s->u.src_ring.cached_tp,\n'
    '           s->u.src_ring.tp_addr ? *(volatile u32 *)s->u.src_ring.tp_addr : 0xffffffffu,\n'
    '           dp->device_stats.tx_enqueued[0], dp->device_stats.tx_completed[0]); }\n'
    '  lx_log(3, \"quiet: wmi credits %d, mhi ee %d state %d\", ab->htc.endpoint[ATH12K_HTC_EP_2].tx_credits,\n'
    '         ath12k_pci_priv(ab)->mhi_ctrl->ee, ath12k_pci_priv(ab)->mhi_ctrl->dev_state);\n'
    '  pci_state();\n'
    '  haotian_wifi_diag();\n'
    '}\n'
    'void nw_wifi_diag_quiet_rddm(void) {\n'
    '  extern int haotian_wifi_quiet_rddm(void);\n'
    '  if (!g_hw || !haotian_wifi_quiet_rddm()) return;\n'
    '  struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0); struct ath12k_base *ab = ar->ab;\n'
    '  struct mhi_controller *mc = ath12k_pci_priv(ab)->mhi_ctrl;\n'
    '  u32 old_to = mc->timeout_ms; mc->timeout_ms = 5000;\n'
    '  int r = mhi_force_rddm_mode(mc);\n'
    '  mc->timeout_ms = old_to;\n'
    '  lx_log(3, \"quiet: forcing RDDM dump: %d (ee %d state %d)\", r, mc->ee, mc->dev_state);\n'
    '  haotian_wifi_diag();\n'
    '}\n'
    'static void wmi_stuck(void) {\n')
sub('  for (int p = 1; p <= 4; p++) ring_state(ab, p);\n',
    '  for (int cp = 1; cp <= 4; cp++) ring_state(ab, cp);\n'
    '  { extern int haotian_wifi_sol_crash(void); if (haotian_wifi_sol_crash()) { g_wmi_stuck = 3; return; } }\n')
sub('  lx_log(3, \"stuck: asking for the RAM dump: %d\", mhi_force_rddm_mode(ath12k_pci_priv(ab)->mhi_ctrl));\n',
    '  if (g_restarts < NW_RESTARTS_MOST) {\n'
    '    g_restarts++; g_wmi_stuck = 3;\n'
    '    haotian_wifi_cycle();\n'
    '    nw_pci_restore_window(ab);\n'
    '    atomic_set(&ab->reset_count, 0); atomic_set(&ab->fail_cont_count, 0);\n'
    '    lx_log(3, \"stuck: firmware restarted (%d of %d)\", g_restarts, NW_RESTARTS_MOST);\n'
    '    queue_work(ab->workqueue_aux, &ab->reset_work);\n'
    '    return;\n'
    '  }\n'
    '  lx_log(3, \"stuck: asking for the RAM dump: %d\", mhi_force_rddm_mode(ath12k_pci_priv(ab)->mhi_ctrl));\n')
sub('int nw_wifi_step(void) {\n  static unsigned last_frames; irq_poll(); lx_pump(); nw_sta_run(); wmi_stuck();\n',
    'int nw_wifi_step(void) {\n  static unsigned last_frames; irq_poll(); lx_pump();\n'
    '  if (g_hw && g_hw->priv) {\n'
    '    struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0);\n'
    '    struct ath12k_dp *dp = ar && ar->ab ? ath12k_ab_to_dp(ar->ab) : 0;\n'
    '    if (dp && dp->rx_refill_buf_ring.refill_buf_ring.vaddr &&\n'
    '        READ_ONCE(dp->rx_refill_buf_ring.refill_pending) > 0) {\n'
    '      LIST_HEAD(available);\n'
    '      ath12k_dp_rx_bufs_replenish(dp, &dp->rx_refill_buf_ring, &available, 64);\n'
    '    }\n'
    '  }\n'
    '  nw_sta_run(); wmi_stuck();\n')$PY_TAIL"

edit src/nw_mac80211.c "$PY_HEAD
sub('  mutex_init(&w->mtx); INIT_LIST_HEAD(&w->wdev_list);\n'
    '  hw->wiphy = w; hw->priv = priv; hw->queues = 1; hw->max_rates = 4; hw->max_rate_tries = 1;\n',
    '  mutex_init(&w->mtx); INIT_LIST_HEAD(&w->wdev_list);\n'
    '  w->rts_threshold = 2347; w->frag_threshold = 2346;\n'
    '  hw->wiphy = w; hw->priv = priv; hw->queues = 1; hw->max_rates = 4; hw->max_rate_tries = 1;\n')
sub('void ieee80211_restart_hw(struct ieee80211_hw *hw) { (void)hw; lx_log(4, \"wifi: firmware restart requested\"); }',
    'static struct work_struct g_restart_work;\n'
    'static void restart_run(struct work_struct *w) { extern void nw_sta_restart(struct ieee80211_hw *); (void)w; if (g_hw) nw_sta_restart(g_hw); }\n'
    'void ieee80211_restart_hw(struct ieee80211_hw *hw) {\n'
    '  (void)hw; lx_log(4, \"wifi: firmware restarted: re-initializing station\");\n'
    '  INIT_WORK(&g_restart_work, restart_run); lx_queue_work(&g_restart_work); }')$PY_TAIL"

edit src/nw_sta.c "$PY_HEAD
sub('    if (width == 2 && vht[4] < 200) {                                /* 160 MHz: segment 0 is one half, segment 1 the other */\n'
    '      u32 other = freq_of_index(vht[4], primary);\n'
    '      if (other == centre - 40 || other == centre + 40) centre = (centre + other) / 2; }\n'
    '    if (centre && (centre == primary - 30 || centre == primary - 10 || centre == primary + 10 || centre == primary + 30\n'
    '                   || centre == primary - 50 || centre == primary + 50 || centre == primary - 70 || centre == primary + 70)) {\n'
    '      g_center_freq1 = centre;\n'
    '      if (width == 2) return NL80211_CHAN_WIDTH_160;\n'
    '      if (width == 1) return NL80211_CHAN_WIDTH_80;\n'
    '      if (width == 3 && vht[4] < 200) return NL80211_CHAN_WIDTH_80P80; } }\n',
    '    bool rev160 = false;\n'
    '    if (width == 2 && vht[4] < 200) {                                /* 160 MHz: segment 0 is one half, segment 1 the other */\n'
    '      u32 other = freq_of_index(vht[4], primary);\n'
    '      if (other == centre - 40 || other == centre + 40) centre = (centre + other) / 2;\n'
    '    } else if (width == 1 && vht[4] && vht[4] < 200) {\n'
    '      int d = (int)vht[3] - (int)vht[4];\n'
    '      if (d == 8 || d == -8) { centre = freq_of_index(vht[4], primary); rev160 = true; }\n'
    '    }\n'
    '    if (centre && (centre == primary - 30 || centre == primary - 10 || centre == primary + 10 || centre == primary + 30\n'
    '                   || centre == primary - 50 || centre == primary + 50 || centre == primary - 70 || centre == primary + 70)) {\n'
    '      g_center_freq1 = centre;\n'
    '      if (width == 2 || rev160) return NL80211_CHAN_WIDTH_160;\n'
    '      if (width == 1) return NL80211_CHAN_WIDTH_80;\n'
    '      if (width == 3 && vht[4] < 200) return NL80211_CHAN_WIDTH_80P80; } }\n')
sub('  const bool wide = g_width == NL80211_CHAN_WIDTH_40 || g_width == NL80211_CHAN_WIDTH_80 || g_width == NL80211_CHAN_WIDTH_160;\n'
    '  if (sb->ht_cap.ht_supported) {\n'
    '    struct ieee80211_ht_cap cap; memset(&cap, 0, sizeof cap);\n'
    '    cap.cap_info = cpu_to_le16(sb->ht_cap.cap & ~(wide ? 0 : IEEE80211_HT_CAP_SUP_WIDTH_20_40));\n',
    '  const bool wide = g_width == NL80211_CHAN_WIDTH_40 || g_width == NL80211_CHAN_WIDTH_80 || g_width == NL80211_CHAN_WIDTH_160 || g_width == NL80211_CHAN_WIDTH_80P80;\n'
    '  if (sb->ht_cap.ht_supported) {\n'
    '    struct ieee80211_ht_cap cap; memset(&cap, 0, sizeof cap);\n'
    '    u16 hcap = (sb->ht_cap.cap & ~IEEE80211_HT_CAP_SM_PS) | (WLAN_HT_CAP_SM_PS_DISABLED << IEEE80211_HT_CAP_SM_PS_SHIFT);\n'
    '    if (!wide) hcap &= ~(IEEE80211_HT_CAP_SUP_WIDTH_20_40 | IEEE80211_HT_CAP_SGI_40);\n'
    '    cap.cap_info = cpu_to_le16(hcap);\n')
sub('  if (sb->vht_cap.vht_supported && band != NL80211_BAND_2GHZ) {\n'
    '    struct ieee80211_vht_cap cap; memset(&cap, 0, sizeof cap);\n'
    '    cap.vht_cap_info = cpu_to_le32(sb->vht_cap.cap);\n',
    '  if (sb->vht_cap.vht_supported && band != NL80211_BAND_2GHZ) {\n'
    '    struct ieee80211_vht_cap cap; memset(&cap, 0, sizeof cap);\n'
    '    u32 vcap = sb->vht_cap.cap;\n'
    '    if (g_width != NL80211_CHAN_WIDTH_160 && g_width != NL80211_CHAN_WIDTH_80P80)\n'
    '      vcap &= ~(IEEE80211_VHT_CAP_SUPP_CHAN_WIDTH_MASK | IEEE80211_VHT_CAP_SHORT_GI_160 | IEEE80211_VHT_CAP_EXT_NSS_BW_MASK);\n'
    '    if (g_width != NL80211_CHAN_WIDTH_80 && g_width != NL80211_CHAN_WIDTH_160 && g_width != NL80211_CHAN_WIDTH_80P80)\n'
    '      vcap &= ~IEEE80211_VHT_CAP_SHORT_GI_80;\n'
    '    cap.vht_cap_info = cpu_to_le32(vcap);\n')
sub('    g_width = NL80211_CHAN_WIDTH_20; g_center_freq1 = C.ap.freq; continue; }\n',
    '    g_width = NL80211_CHAN_WIDTH_20; g_center_freq1 = C.ap.freq; build_cap_ies(g_cap_band); continue; }\n')
sub('  g_bss[at] = b; nw_wifi_stats.bss_seen = g_nbss;\n',
    '  g_bss[at] = b; nw_wifi_stats.bss_seen = g_nbss;\n'
    '  if (C.state >= NW_STA_AUTH && !memcmp(b.bssid, C.ap.bssid, 6) && b.signal < 0) C.ap.signal = b.signal;\n')
sub('  struct sk_buff *skb = alloc_skb(64 + body + 32, 0); if (!skb) return 0;\n  skb_reserve(skb, 32); return skb; }\n',
    '  struct sk_buff *skb = alloc_skb(128 + body + 128, 0); if (!skb) return 0;\n  skb_reserve(skb, 128); return skb; }\n')
sub('  if (C.hb_quiet == 1) { nw_wifi_htt_stats(37); nw_wifi_htt_stats(5); nw_wifi_htt_stats(45); nw_wifi_htt_stats(15); } }',
    '  if (C.hb_quiet == 1) { nw_wifi_htt_stats(37); nw_wifi_htt_stats(5); nw_wifi_htt_stats(45); nw_wifi_htt_stats(15); }\n'
    '  if (C.hb_quiet == 2) { extern void nw_wifi_diag_quiet(void); nw_wifi_diag_quiet(); }\n'
    '  if (C.hb_quiet == 4) { extern void nw_wifi_diag_quiet_rddm(void); nw_wifi_diag_quiet_rddm(); } }')
sub('static void send_queued(void) {\n  for (;;) {\n    lock(); struct txq_item *it = g_txq_head; if (it) { g_txq_head = it->next; if (!g_txq_head) g_txq_tail = 0; g_txq_n--; } unlock();\n    if (!it) return;\n    if (C.state == NW_STA_UP && it->len >= 14) tx_eth(it->data, it->len);\n    lx_free(it); } }\nint nw_sta_tx_pending(void) { return g_txq_n != 0; }\nint nw_wifi_tx(const uint8_t *eth, size_t len) {\n  if (len < 14 || len > 2000) return -1; if (g_txq_n >= 128) return -2;',
    'extern int nw_wifi_tx_inflight(void);\n'
    'static void send_queued(void) {\n'
    '  for (int sent = 0; sent < 4; sent++) {\n'
    '    if (nw_wifi_tx_inflight() >= 16) return;\n'
    '    lock(); struct txq_item *it = g_txq_head; if (it) { g_txq_head = it->next; if (!g_txq_head) g_txq_tail = 0; g_txq_n--; } unlock();\n'
    '    if (!it) return;\n'
    '    if (C.state == NW_STA_UP && it->len >= 14) tx_eth(it->data, it->len);\n'
    '    lx_free(it); } }\n'
    'int nw_sta_tx_pending(void) { return g_txq_n != 0 && nw_wifi_tx_inflight() < 16; }\n'
    'int nw_wifi_tx(const uint8_t *eth, size_t len) {\n'
    '  if (len < 14 || len > 2000) return -1; if (g_txq_n >= 256) return -2;')
s += ('\nvoid nw_wifi_restarted(void);\n'
      'void nw_sta_restart(struct ieee80211_hw *hw) {\n'
      '  int r, was = C.state;\n'
      '  lx_cancel_delayed(&g_timer);\n'
      '  g_scan_running = 0; g_connect_waits = 0; memset(&C, 0, sizeof C); C.state = NW_STA_OFF;\n'
      '  nw_wifi_bss_set(0, 0, 0, 0); nw_wifi_sta_set(0); nw_wifi_chanctx_set(0);\n'
      '  if (!g_vif || !g_ops) return;\n'
      '  nw_wifi_restarted();\n'
      '  lx_delay_ms(250);\n'
      '  r = g_ops->start(hw);\n'
      '  if (r) {\n'
      '    if (g_ops->reconfig_complete) g_ops->reconfig_complete(hw, IEEE80211_RECONFIG_TYPE_RESTART);\n'
      '    nw_wifi_stats.last_err = r; return;\n'
      '  }\n'
      '  /* Restore HW 802.11 encap/decap offload flags cleared if prior WMI vdev set param timed out */\n'
      '  g_vif->offload_flags = IEEE80211_OFFLOAD_ENCAP_ENABLED | IEEE80211_OFFLOAD_DECAP_ENABLED;\n'
      '  g_vif->cfg.assoc = false; g_vif->cfg.aid = 0; g_vif->bss_conf.bssid = g_no_bssid;\n'
      '  r = g_ops->add_interface(hw, g_vif);\n'
      '  if (r) {\n'
      '    if (g_ops->reconfig_complete) g_ops->reconfig_complete(hw, IEEE80211_RECONFIG_TYPE_RESTART);\n'
      '    nw_wifi_stats.last_err = r; return;\n'
      '  }\n'
      '  if (g_ops->reconfig_complete) g_ops->reconfig_complete(hw, IEEE80211_RECONFIG_TYPE_RESTART);\n'
      '  C.state = NW_STA_IDLE; nw_wifi_stats.stage = 4; nw_wifi_stats.last_err = 0;\n'
      '  g_req.kind = REQ_SCAN; g_scan_directed = 0;\n'
      '  lx_log(6, \"wifi: firmware restarted: interface up, scanning\");\n'
      '  if (was >= NW_STA_AUTH && g_ev.link_lost) g_ev.link_lost(0);\n'
      '}\n')$PY_TAIL"

# Apply after the queue and firmware restart hooks above.
patch -d gen -p1 -F 0 < "$ROOT/tools/ath12k-station.patch"
patch -d gen -p1 -F 0 < "$ROOT/tools/ath12k-scan.patch"

# Peach v2 PA, 5 GHz discovery (MAX_BSS=128, smart eviction, UNII-1/3 active probing) & WMI stability hooks (applied after -F 0 patches so context stays exact)
edit src/nw_sta.c "$PY_HEAD
sub('#define MAX_BSS 48\n', '#define MAX_BSS 128\n')
sub('  if (at < 0) { if (g_nbss < MAX_BSS) at = g_nbss++; else { u64 old = ~0ull; for (int i = 0; i < MAX_BSS; i++) if (g_bss[i].seen < old) { old = g_bss[i].seen; at = i; } } }\n',
    '  if (at < 0) {\n'
    '    if (g_nbss < MAX_BSS) at = g_nbss++;\n'
    '    else {\n'
    '      /* Prefer evicting hidden SSIDs and 2.4 GHz entries before named 5 GHz networks. */\n'
    '      int best_pri = 99; u64 old = ~0ull;\n'
    '      for (int i = 0; i < MAX_BSS; i++) {\n'
    '        int pri = (g_bss[i].ssid_len ? 2 : 0) + (g_bss[i].freq >= 4900 ? 1 : 0);\n'
    '        if (pri < best_pri || (pri == best_pri && g_bss[i].seen < old)) { best_pri = pri; old = g_bss[i].seen; at = i; }\n'
    '      }\n'
    '    }\n'
    '  }\n')
sub('  for (int b = 0; b < NUM_NL80211_BANDS; b++) { struct ieee80211_supported_band *sb = g_hw->wiphy->bands[b]; if (!sb || b == NL80211_BAND_6GHZ) continue;\n'
    '    for (int i = 0; i < sb->n_channels; i++) if (!(sb->channels[i].flags & IEEE80211_CHAN_DISABLED)) rq->req.channels[k++] = &sb->channels[i]; }\n',
    '  /* Scan active non-DFS channels first (2.4 GHz 1-13 + 5 GHz UNII-1 36-48 & UNII-3 149-165) before DFS/passive channels.\n'
    '   * Clear NO_IR on non-DFS UNII-1/UNII-3 so WCN7861 actively probes 5 GHz APs instead of passive-only listening. */\n'
    '  for (int pass = 0; pass < 2; pass++) {\n'
    '    for (int b = 0; b < NUM_NL80211_BANDS; b++) { struct ieee80211_supported_band *sb = g_hw->wiphy->bands[b]; if (!sb || b == NL80211_BAND_6GHZ) continue;\n'
    '      for (int i = 0; i < sb->n_channels; i++) { struct ieee80211_channel *ch = &sb->channels[i];\n'
    '        if (ch->flags & IEEE80211_CHAN_DISABLED) continue;\n'
    '        int f = ch->center_freq;\n'
    '        int unii_act = (f >= 5180 && f <= 5240) || (f >= 5745 && f <= 5825);\n'
    '        if (f >= 5180 && f <= 5825) ch->flags &= ~(IEEE80211_CHAN_NO_IR | IEEE80211_CHAN_RADAR);\n'
    '        int pri = (f >= 2412 && f <= 2472) || unii_act;\n'
    '        if ((pass == 0) == (pri != 0)) rq->req.channels[k++] = ch; } } }\n')
sub('  lx_log(6, \"wifi: scan %u finished%s, %u networks\", nw_wifi_stats.scans, aborted ? \" (aborted)\" : \"\", nw_wifi_stats.bss_seen);\n',
    '  { int n5 = 0; lock(); for (int i = 0; i < g_nbss; i++) if (g_bss[i].freq >= 4900) n5++; unlock();\n'
    '    lx_log(6, \"wifi: scan %u finished%s, %u networks (%d on 5 GHz)\", nw_wifi_stats.scans, aborted ? \" (aborted)\" : \"\", nw_wifi_stats.bss_seen, n5); }\n')
sub('  if (vht && vht[1] >= 5 && primary >= 4900) {',
    '  if (!({ extern int haotian_wifi_max_bw40(void); haotian_wifi_max_bw40(); }) && vht && vht[1] >= 5 && primary >= 4900) {')
sub('g_vif->bss_conf.txpower = ch->max_power;',
    '{ extern int haotian_wifi_sar(void); int _cap = haotian_wifi_sar() / 2; if (_cap <= 0) _cap = 20; g_vif->bss_conf.txpower = ch->max_power > _cap ? _cap : ch->max_power; }')
sub('  struct ieee80211_tx_control ctl = { .sta = C.sta };\n  C.last_tx = lx_now_ms(); g_ops->tx(g_hw, &ctl, skb); }\n',
    '  struct ieee80211_tx_control ctl = { .sta = C.sta };\n  C.last_tx = lx_now_ms(); g_ops->tx(g_hw, &ctl, skb);\n'
    '  if (len >= 400u) { extern uint32_t haotian_wifi_tx_pace_ms(void); uint32_t _p = haotian_wifi_tx_pace_ms(); if (_p) msleep(_p); } }\n')
sub('  for (int sent = 0; sent < 4; sent++) {\n    if (nw_wifi_tx_inflight() >= 16) return;\n',
    '  for (int sent = 0; sent < 16; sent++) {\n    if (nw_wifi_tx_inflight() >= 48) return;\n')
sub('  return pending && nw_wifi_tx_inflight() < 16;\n',
    '  return pending && nw_wifi_tx_inflight() < 48;\n')
sub('  if (!accepting_tx || g_txq_n >= 256) { unlock(); lx_free(it); return -2; }\n',
    '  if (!accepting_tx || g_txq_n >= 512) { unlock(); lx_free(it); return -2; }\n')
sub('if (n % 10) return; nw_wifi_htt_stats(37); }',
    'if (n % 10) return; { extern int haotian_wifi_htt_stats(void); if (haotian_wifi_htt_stats()) nw_wifi_htt_stats(37); } }')
sub('  if (C.hb_quiet == 1) { nw_wifi_htt_stats(37); nw_wifi_htt_stats(5); nw_wifi_htt_stats(45); nw_wifi_htt_stats(15); }\n',
    '  if (C.hb_quiet == 1) { extern int haotian_wifi_htt_stats(void); if (haotian_wifi_htt_stats()) { nw_wifi_htt_stats(37); nw_wifi_htt_stats(5); nw_wifi_htt_stats(45); nw_wifi_htt_stats(15); } }\n')
sub('#define IE_MAX 384\n', '#define IE_MAX 768\n')
sub('o->ie_len = b->ie_len; memcpy(o->ie, b->ie, b->ie_len); r = 0; }',
    'o->ie_len = b->ie_len < sizeof(o->ie) ? b->ie_len : sizeof(o->ie);\n    memcpy(o->ie, b->ie, o->ie_len); r = 0; }')
sub('o->ver = 2;', 'o->ver = k->ver;', 3)
sub('static void start_connect(void) {\n',
    'static int bss_score(const struct bss *b) {\n'
    '  return b->signal + (b->freq >= 4900 && b->freq < 5925 ? 18 : 0);\n'
    '}\n'
    'static void start_connect(void) {\n')
sub('if (active_join.has_bssid && memcmp(b->bssid, active_join.bssid, 6)) continue; if (!best || b->signal > best->signal) best = b; }',
    'if (active_join.has_bssid && memcmp(b->bssid, active_join.bssid, 6)) continue; if (!best || bss_score(b) > bss_score(best)) best = b; }')$PY_TAIL"

# QCC2072 / WCN7861 5 GHz & Wi-Fi 7 RX/BA/scan/regd fixes (ported from dada_wifi7.patch, applied after -F 0 patches)
edit ath12k-src/wifi7/hal_rx_desc.h "$PY_HEAD
sub('\t__le32 res0;\n\t__le32 res1;\n} __packed;\n\n#define QCN9274_MPDU_START_SELECT_MPDU_START_TAG',
    '\t__le32 res0;\n\t__le32 res1;\n} __packed;\n\n'
    'struct rx_mpdu_start_qcc2072 {\n'
    '\t__le32 info0;\n\t__le32 info2;\n\t__le32 reo_queue_desc_lo;\n\t__le32 info1;\n'
    '\t__le32 pn[4];\n\t__le32 info4;\n\t__le32 peer_meta_data;\n\t__le16 ast_index;\n'
    '\t__le16 sw_peer_id;\n\t__le16 info3;\n\t__le16 phy_ppdu_id;\n\t__le32 info5;\n'
    '\t__le32 info6;\n\t__le16 frame_ctrl;\n\t__le16 duration;\n\tu8 addr1[ETH_ALEN];\n'
    '\tu8 addr2[ETH_ALEN];\n\tu8 addr3[ETH_ALEN];\n\t__le16 seq_ctrl;\n\tu8 addr4[ETH_ALEN];\n'
    '\t__le16 qos_ctrl;\n\t__le32 ht_ctrl;\n\t__le32 info7;\n\t__le32 res0;\n\t__le32 res1;\n'
    '\t__le32 res2;\n\t__le32 info8;\n\t__le32 res3;\n\t__le32 res4;\n} __packed;\n\n'
    '#define QCN9274_MPDU_START_SELECT_MPDU_START_TAG')
sub('\tstruct rx_mpdu_start_qcn9274 mpdu_start;\n\tstruct rx_pkt_hdr_tlv_qcc2072 pkt_hdr_tlv;',
    '\tstruct rx_mpdu_start_qcc2072 mpdu_start;\n\tstruct rx_pkt_hdr_tlv_qcc2072 pkt_hdr_tlv;')$PY_TAIL"

edit ath12k-src/dp_rx.c "$PY_HEAD
sub('\tif (rxcb->peer_id)\n\t\tpeer = ath12k_dp_link_peer_find_by_peerid(dp_pdev, rxcb->peer_id);\n',
    '\tpeer = ath12k_dp_link_peer_find_by_peerid(dp_pdev, rxcb->peer_id);\n')$PY_TAIL"

edit ath12k-src/wmi.h "$PY_HEAD
sub('int ath12k_wmi_set_hw_mode(struct ath12k_base *ab,\n',
    'int ath12k_wmi_disable_async_sbs(struct ath12k_base *ab);\n'
    'void ath12k_wmi_reoq3_vdev_started(struct ath12k *ar, int vdev_id);\n'
    'int ath12k_wmi_set_hw_mode(struct ath12k_base *ab,\n')$PY_TAIL"

edit ath12k-src/wmi.c "$PY_HEAD
sub('int ath12k_wmi_vdev_stop(struct ath12k *ar, u8 vdev_id)\n',
    '#define HAKIOS_REOQ3_MAX 24\n'
    'static struct {\n'
    '\tbool used;\n\tstruct ath12k *ar;\n\tint vdev_id;\n\tu8 addr[ETH_ALEN];\n'
    '\tdma_addr_t paddr;\n\tu8 tid, valid;\n\tu32 win;\n'
    '} hakios_reoq3[HAKIOS_REOQ3_MAX];\n'
    'static unsigned long long hakios_reoq3_started_map;\n\n'
    'static bool hakios_reoq3_started(int vdev_id)\n{\n'
    '\treturn vdev_id >= 0 && vdev_id < 64 && ((hakios_reoq3_started_map >> vdev_id) & 1);\n}\n\n'
    'static bool hakios_reoq3_hold(struct ath12k *ar, int vdev_id, const u8 *addr, dma_addr_t paddr, u8 tid, u8 valid, u32 win)\n{\n'
    '\tint i;\n'
    '\tif (vdev_id < 0 || vdev_id >= 64 || hakios_reoq3_started(vdev_id)) return false;\n'
    '\tfor (i = 0; i < HAKIOS_REOQ3_MAX; i++)\n'
    '\t\tif (hakios_reoq3[i].used && hakios_reoq3[i].vdev_id == vdev_id && hakios_reoq3[i].tid == tid && ether_addr_equal(hakios_reoq3[i].addr, addr)) break;\n'
    '\tif (i == HAKIOS_REOQ3_MAX)\n'
    '\t\tfor (i = 0; i < HAKIOS_REOQ3_MAX && hakios_reoq3[i].used; i++) ;\n'
    '\tif (i == HAKIOS_REOQ3_MAX) return false;\n'
    '\thakios_reoq3[i].used = true; hakios_reoq3[i].ar = ar; hakios_reoq3[i].vdev_id = vdev_id;\n'
    '\tether_addr_copy(hakios_reoq3[i].addr, addr); hakios_reoq3[i].paddr = paddr;\n'
    '\thakios_reoq3[i].tid = tid; hakios_reoq3[i].valid = valid; hakios_reoq3[i].win = win;\n'
    '\treturn true;\n}\n\n'
    'void ath12k_wmi_reoq3_vdev_started(struct ath12k *ar, int vdev_id)\n{\n'
    '\tstatic const u8 first[2] = { 16, 0 };\n\tint i, k, sent = 0;\n'
    '\tif (vdev_id < 0 || vdev_id >= 64) return;\n'
    '\thakios_reoq3_started_map |= 1ULL << vdev_id;\n'
    '\tfor (k = 0; k < 3; k++) {\n'
    '\t\tfor (i = 0; i < HAKIOS_REOQ3_MAX; i++) {\n'
    '\t\t\tif (!hakios_reoq3[i].used || hakios_reoq3[i].vdev_id != vdev_id) continue;\n'
    '\t\t\tif (k < 2 && hakios_reoq3[i].tid != first[k]) continue;\n'
    '\t\t\thakios_reoq3[i].used = false;\n'
    '\t\t\tif (!ath12k_wmi_peer_rx_reorder_queue_setup(hakios_reoq3[i].ar, vdev_id, hakios_reoq3[i].addr, hakios_reoq3[i].paddr, hakios_reoq3[i].tid, hakios_reoq3[i].valid, hakios_reoq3[i].win)) sent++;\n'
    '\t\t}\n'
    '\t}\n'
    '\tath12k_info(ar->ab, \"reoq3: vdev %d started, flushed %d held queue(s) as 0x6026\\\\n\", vdev_id, sent);\n}\n\n'
    'static void hakios_reoq3_drop(int vdev_id, const u8 *addr, bool stopped)\n{\n'
    '\tint i;\n'
    '\tif (stopped && vdev_id >= 0 && vdev_id < 64) hakios_reoq3_started_map &= ~(1ULL << vdev_id);\n'
    '\tfor (i = 0; i < HAKIOS_REOQ3_MAX; i++)\n'
    '\t\tif (hakios_reoq3[i].used && hakios_reoq3[i].vdev_id == vdev_id && (addr == NULL || ether_addr_equal(hakios_reoq3[i].addr, addr)))\n'
    '\t\t\thakios_reoq3[i].used = false;\n}\n\n'
    'int ath12k_wmi_vdev_stop(struct ath12k *ar, u8 vdev_id)\n')
sub('\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_VDEV_STOP_CMDID);\n',
    '\thakios_reoq3_drop(vdev_id, NULL, true);\n'
    '\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_VDEV_STOP_CMDID);\n')
sub('\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_PEER_DELETE_CMDID);\n',
    '\thakios_reoq3_drop(vdev_id, peer_addr, false);\n'
    '\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_PEER_DELETE_CMDID);\n')
sub('\tstruct wmi_peer_reorder_queue_setup_cmd *cmd;\n\tstruct sk_buff *skb;\n\tint ret;\n',
    '\tstruct wmi_peer_reorder_queue_setup_cmd *cmd;\n\tstruct sk_buff *skb;\n\tint ret;\n\n'
    '\tif (ar->ab->hw_rev == ATH12K_HW_QCC2072_HW10) {\n'
    '\t\t__le32 *w;\n'
    '\t\tif (hakios_reoq3_hold(ar, vdev_id, addr, paddr, tid, ba_window_size_valid, ba_window_size)) return 0;\n'
    '\t\tskb = ath12k_wmi_alloc_skb(ar->wmi->wmi_ab, 48);\n'
    '\t\tif (!skb) return -ENOMEM;\n'
    '\t\tw = (__le32 *)skb->data; memset(w, 0, 48);\n'
    '\t\tw[0] = cpu_to_le32(0x04c5000c); w[1] = cpu_to_le32(vdev_id);\n'
    '\t\tether_addr_copy((u8 *)&w[2], addr);\n'
    '\t\tw[4] = cpu_to_le32(0x0012001c); w[5] = cpu_to_le32(0x04c60018);\n'
    '\t\tw[6] = cpu_to_le32(tid); w[7] = cpu_to_le32(lower_32_bits(paddr));\n'
    '\t\tw[8] = cpu_to_le32(upper_32_bits(paddr)); w[9] = cpu_to_le32(tid);\n'
    '\t\tw[10] = cpu_to_le32(ba_window_size_valid); w[11] = cpu_to_le32(ba_window_size);\n'
    '\t\tath12k_info(ar->ab, \"wmi rx reorder queue setup (0x6026) vdev_id %d tid %d window %u\\\\n\", vdev_id, tid, ba_window_size);\n'
    '\t\tret = ath12k_wmi_cmd_send(ar->wmi, skb, 0x6026);\n'
    '\t\tif (ret) { ath12k_warn(ar->ab, \"failed to send reorder queue setup (0x6026)\\\\n\"); dev_kfree_skb(skb); }\n'
    '\t\treturn ret;\n'
    '\t}\n')
sub('\tif (ar->state_11d == ATH12K_11D_PREPARING)\n'
    '\t\targ->scan_priority = WMI_SCAN_PRIORITY_MEDIUM;\n'
    '\telse\n'
    '\t\targ->scan_priority = WMI_SCAN_PRIORITY_LOW;\n'
    '\tcmd->notify_scan_events = cpu_to_le32(arg->notify_scan_events);\n',
    '\tif (arg->scan_priority <= WMI_SCAN_PRIORITY_LOW) {\n'
    '\t\tif (ar->state_11d == ATH12K_11D_PREPARING)\n'
    '\t\t\targ->scan_priority = WMI_SCAN_PRIORITY_MEDIUM;\n'
    '\t\telse\n'
    '\t\t\targ->scan_priority = WMI_SCAN_PRIORITY_LOW;\n'
    '\t}\n'
    '\tcmd->scan_priority = cpu_to_le32(arg->scan_priority);\n'
    '\tcmd->notify_scan_events = cpu_to_le32(arg->notify_scan_events);\n')
sub('int ath12k_wmi_set_hw_mode(struct ath12k_base *ab,\n',
    'static int ath12k_wmi_mac_config42(struct ath12k_base *ab, u32 scan_cfg, u32 fw_cfg)\n{\n'
    '\tstruct ath12k_wmi_base *wmi_ab = &ab->wmi_ab;\n'
    '\tstruct sk_buff *skb = ath12k_wmi_alloc_skb(wmi_ab, 4 * sizeof(__le32));\n'
    '\t__le32 *cmd; int ret;\n'
    '\tif (!skb) return -ENOMEM;\n'
    '\tcmd = (__le32 *)skb->data;\n'
    '\tcmd[0] = ath12k_wmi_tlv_cmd_hdr(0x204, 4 * sizeof(__le32));\n'
    '\tcmd[1] = 0; cmd[2] = cpu_to_le32(scan_cfg); cmd[3] = cpu_to_le32(fw_cfg);\n'
    '\tret = ath12k_wmi_cmd_send(&wmi_ab->wmi[0], skb, 0x401f);\n'
    '\tif (ret) dev_kfree_skb(skb);\n'
    '\treturn ret;\n}\n\n'
    'int ath12k_wmi_disable_async_sbs(struct ath12k_base *ab)\n{\n'
    '\tint ret = ath12k_wmi_mac_config42(ab, 0, 0);\n'
    '\tath12k_info(ab, \"mac_config scan=0 fw=0 ret=%d\\\\n\", ret);\n'
    '\treturn ret;\n}\n\n'
    'int ath12k_wmi_set_hw_mode(struct ath12k_base *ab,\n')
sub('\tdp->peer_metadata_ver = arg.res_cfg.peer_metadata_ver;\n',
    '\thakios_reoq3_started_map = 0;\n\tmemset(hakios_reoq3, 0, sizeof(hakios_reoq3));\n'
    '\tdp->peer_metadata_ver = arg.res_cfg.peer_metadata_ver;\n')$PY_TAIL"

edit ath12k-src/mac.c "$PY_HEAD
sub('\tarvif->is_up = true;\n\tarvif->rekey_data.enable_offload = false;\n',
    '\tarvif->is_up = true;\n\tarvif->rekey_data.enable_offload = false;\n'
    '\tif (ar->ab->hw_rev == ATH12K_HW_QCC2072_HW10 && bss_conf->he_support) {\n'
    '\t\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id, WMI_VDEV_PARAM_BA_MODE, WMI_BA_MODE_BUFFER_SIZE_256);\n'
    '\t\tif (ret) ap_sta->max_rx_aggregation_subframes = 64;\n'
    '\t\tath12k_info(ar->ab, \"HE BA window=%u ret=%d\\\\n\", ap_sta->max_rx_aggregation_subframes, ret);\n'
    '\t\tif (bss_conf->he_oper.params) {\n'
    '\t\t\tret = ath12k_wmi_vdev_set_param_cmd(ar, arvif->vdev_id, WMI_VDEV_PARAM_HEOPS_0_31, bss_conf->he_oper.params);\n'
    '\t\t\tif (ret) ath12k_warn(ar->ab, \"HE operation failed: %d\\\\n\", ret);\n'
    '\t\t}\n'
    '\t}\n')
sub('\tif (ar->regdom_set_by_user)\n\t\tgoto fin;\n',
    '\tif (ar->ab->hw_rev == ATH12K_HW_QCC2072_HW10 || ar->regdom_set_by_user)\n\t\tgoto fin;\n')
vi = s.index('ath12k_mac_vdev_start_restart('); vj = s.index('\n}\n', vi)
vs = s[vi:vj]
assert vs.count('\tar->num_started_vdevs++;\n') == 1
vs = vs.replace('\tar->num_started_vdevs++;\n',
    '\tif (!restart && ab->hw_rev == ATH12K_HW_QCC2072_HW10)\n'
    '\t\tath12k_wmi_reoq3_vdev_started(ar, arg.vdev_id);\n'
    '\tif (!restart)\n'
    '\t\tar->num_started_vdevs++;\n', 1)
s = s[:vi] + vs + s[vj:]$PY_TAIL"

edit src/nw_qrtr.c "$PY_HEAD
sub('  switch (le32_to_cpu(p->cmd)) {\n  case QRTR_TYPE_HELLO:',
    '  if (le32_to_cpu(p->cmd) == QRTR_TYPE_NEW_LOOKUP || le32_to_cpu(p->cmd) == QRTR_TYPE_NEW_SERVER)\n'
    '    pr_info(\"qrtr: node %u port %u: %s service %u instance %u\\\\n\", src_node, src_port,\n'
    '            le32_to_cpu(p->cmd) == QRTR_TYPE_NEW_LOOKUP ? \"LOOKUP\" : \"SERVER\", le32_to_cpu(p->server.service), le32_to_cpu(p->server.instance));\n'
    '  switch (le32_to_cpu(p->cmd)) {\n  case QRTR_TYPE_HELLO:')$PY_TAIL"

edit shim/src/lx_rt.c "$PY_HEAD
sub('void lx_delay_us(unsigned int us) { lx_delay_ms((us + 999) / 1000 ? (us + 999) / 1000 : 0); if (!us) return; }\n',
    'extern void haotian_wifi_delay_us(unsigned int us);\nvoid lx_delay_us(unsigned int us) { if (!us) return; haotian_wifi_delay_us(us); }\n')
sub('volatile uint64_t nw_wifi_where[4];\n',
    'volatile uint64_t nw_wifi_where[4];\nvolatile int nw_trace;\nvolatile int nw_quiet;\n')
sub('  { static u64 last_raise; u64 t = lx_now_ms(); if (t != last_raise) { last_raise = t; lx_irq_raise_all(); } }\n',
    '  { static u64 last_raise; u64 t = lx_now_ms(); if (t != last_raise && !nw_quiet) { last_raise = t; lx_irq_raise_all(); } }\n')
sub('  nw_wifi_where[2] = g_depth; nw_wifi_where[3] = lx_now_ms(); }\n',
    '  nw_wifi_where[2] = g_depth; nw_wifi_where[3] = lx_now_ms();\n'
    '  if (nw_trace && (kind == 2 || kind == 3)) lx_log(6, \"trace %llu ms: %s +%#llx depth %d\", (unsigned long long)lx_now_ms(), kind == 2 ? \"timer\" : \"work\", (unsigned long long)nw_wifi_where[1], g_depth); }\n')$PY_TAIL"

# 11. M2 AirDrop / AWDL P2P ROC + monitor + offchan data TX engine (ported from K90 P17 for WCN7861/QCC2072)
edit ath12k-src/mac.c "$PY_HEAD
# 0004-p2p-listen: P2P_DEVICE ROC promiscuous + offchan mgmt/data TX + bounded dwell
sub('\targ->dwell_time_passive = scan_time_msec;\n'
    '\targ->max_scan_time = scan_time_msec;\n'
    '\targ->scan_f_passive = 1;\n'
    '\targ->burst_duration = duration;\n',
    '\targ->dwell_time_passive = scan_time_msec;\n'
    '\targ->max_scan_time = scan_time_msec;\n'
    '\targ->scan_f_passive = 1;\n'
    '\t/* AWDL sync actions carry a BSSID different from the associated AP. */\n'
    '\tif (vif->type == NL80211_IFTYPE_P2P_DEVICE) {\n'
    '\t\targ->scan_priority = WMI_SCAN_PRIORITY_HIGH;\n'
    '\t\targ->min_rest_time = 0;\n'
    '\t\targ->max_rest_time = 0;\n'
    '\t\targ->scan_f_promisc_mode = 1;\n'
    '\t\targ->scan_f_offchan_mgmt_tx = type == IEEE80211_ROC_TYPE_MGMT_TX;\n'
    '\t\targ->scan_f_offchan_data_tx = arg->scan_f_offchan_mgmt_tx;\n'
    '\t\t/* Bound the firmware dwell even if the host cancels late. */\n'
    '\t\targ->dwell_time_active = duration;\n'
    '\t\targ->dwell_time_active_2g = duration;\n'
    '\t\targ->dwell_time_passive = duration;\n'
    '\t}\n'
    '\targ->burst_duration = duration;\n')
# 0009-p2p-roc-reuse: keep P2P scan link alive until remove_interface
sub('\tif (!arvif || arvif->is_started)\n'
    '\t\tgoto work_complete;\n\n'
    '\tath12k_dbg(ar->ab, ATH12K_DBG_MAC, \"mac clean scan vdev (link id %u)\",\n',
    '\tif (!arvif || arvif->is_started)\n'
    '\t\tgoto work_complete;\n\n'
    '\t/* The P2P interface owns its scan link until remove_interface. */\n'
    '\tif (ar->scan.is_roc && arvif->ahvif->vif->type == NL80211_IFTYPE_P2P_DEVICE)\n'
    '\t\tgoto work_complete;\n\n'
    '\tath12k_dbg(ar->ab, ATH12K_DBG_MAC, \"mac clean scan vdev (link id %u)\",\n')
# 0006-p2p-roc-monitor: split monitor vdev prepare (home) vs up (foreign) + AWDL helpers
sub('static int ath12k_mac_monitor_vdev_start(struct ath12k *ar, int vdev_id,\n'
    '\t\t\t\t\t struct cfg80211_chan_def *chandef)\n'
    '{\n'
    '\tstruct ieee80211_channel *channel;\n'
    '\tstruct wmi_vdev_start_req_arg arg = {};\n'
    '\tstruct ath12k_wmi_vdev_up_params params = {};\n'
    '\tint ret;\n',
    'static int ath12k_mac_monitor_vdev_prepare(struct ath12k *ar, int vdev_id,\n'
    '\t\t\t\t\t struct cfg80211_chan_def *chandef)\n'
    '{\n'
    '\tstruct ieee80211_channel *channel;\n'
    '\tstruct wmi_vdev_start_req_arg arg = {};\n'
    '\tint ret;\n')
sub('\tparams.vdev_id = vdev_id;\n'
    '\tparams.bssid = ar->mac_addr;\n'
    '\tret = ath12k_wmi_vdev_up(ar, &params);\n'
    '\tif (ret) {\n'
    '\t\tath12k_warn(ar->ab, \"failed to put up monitor vdev %i: %d\\\\n\",\n'
    '\t\t\t    vdev_id, ret);\n'
    '\t\tgoto vdev_stop;\n'
    '\t}\n\n'
    '\tath12k_dbg(ar->ab, ATH12K_DBG_MAC, \"mac monitor vdev %i started\\\\n\",\n'
    '\t\t   vdev_id);\n'
    '\treturn 0;\n\n'
    'vdev_stop:\n'
    '\tret = ath12k_wmi_vdev_stop(ar, vdev_id);\n'
    '\tif (ret)\n'
    '\t\tath12k_warn(ar->ab, \"failed to stop monitor vdev %i after start failure: %d\\\\n\",\n'
    '\t\t\t    vdev_id, ret);\n'
    '\treturn ret;\n'
    '}\n',
    '\treturn 0;\n'
    '}\n\n'
    'static int ath12k_mac_monitor_vdev_start(struct ath12k *ar, int vdev_id,\n'
    '\t\t\t\t\tstruct cfg80211_chan_def *chandef)\n'
    '{\n'
    '\tint ret = ath12k_mac_monitor_vdev_prepare(ar, vdev_id, chandef);\n\n'
    '\tif (ret)\n'
    '\t\treturn ret;\n'
    '\tret = ath12k_monitor_vdev_up(ar, vdev_id);\n'
    '\tif (ret && ath12k_wmi_vdev_stop(ar, vdev_id))\n'
    '\t\tath12k_warn(ar->ab, \"failed to stop monitor vdev %i after start failure: %d\\\\n\",\n'
    '\t\t\t    vdev_id, ret);\n'
    '\treturn ret;\n'
    '}\n')
sub('static int ath12k_mac_monitor_start(struct ath12k *ar)\n',
    '/* VDEV_START waits for a firmware reply on the home channel. Complete it\n'
    ' * before ROC and defer VDEV_UP until the foreign channel notification. */\n'
    'int lx_ath12k_awdl_monitor_prepare(struct ieee80211_hw *hw, u8 *mac,\n'
    '\t\t\t\t   struct cfg80211_chan_def *home)\n'
    '{\n'
    '\tstruct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);\n'
    '\tstruct ath12k_base *ab = ar->ab;\n'
    '\tstruct ath12k_wmi_vdev_create_arg arg = {};\n'
    '\tint id, ret;\n\n'
    '\tlockdep_assert_wiphy(hw->wiphy);\n'
    '\tif (ar->monitor_vdev_created || ar->monitor_started ||\n'
    '\t    !ab->free_vdev_map || ar->num_created_vdevs >= TARGET_NUM_VDEVS(ab))\n'
    '\t\treturn -EBUSY;\n'
    '\tid = __ffs64(ab->free_vdev_map);\n'
    '\targ.if_id = id;\n'
    '\targ.type = WMI_VDEV_TYPE_MONITOR;\n'
    '\targ.subtype = WMI_VDEV_SUBTYPE_NONE;\n'
    '\targ.pdev_id = ar->pdev->pdev_id;\n'
    '\targ.mbssid_flags = WMI_VDEV_MBSSID_FLAGS_NON_MBSSID_AP;\n'
    '\targ.if_stats_id = ATH12K_INVAL_VDEV_STATS_ID;\n'
    '\targ.chains[NL80211_BAND_2GHZ].tx = ar->num_tx_chains;\n'
    '\targ.chains[NL80211_BAND_2GHZ].rx = ar->num_rx_chains;\n'
    '\targ.chains[NL80211_BAND_5GHZ].tx = ar->num_tx_chains;\n'
    '\targ.chains[NL80211_BAND_5GHZ].rx = ar->num_rx_chains;\n'
    '\tret = ath12k_wmi_vdev_create(ar, mac, &arg);\n'
    '\tif (ret)\n'
    '\t\treturn ret;\n'
    '\tar->monitor_vdev_id = id;\n'
    '\tar->monitor_vdev_created = true;\n'
    '\tar->allocated_vdev_map |= BIT_ULL(id);\n'
    '\tab->free_vdev_map &= ~BIT_ULL(id);\n'
    '\tar->num_created_vdevs++;\n\n'
    '\tret = ath12k_mac_monitor_vdev_prepare(ar, id, home);\n'
    '\tif (ret)\n'
    '\t\tath12k_mac_monitor_vdev_delete(ar);\n'
    '\treturn ret;\n'
    '}\n\n'
    'int lx_ath12k_awdl_monitor_up(struct ieee80211_hw *hw)\n'
    '{\n'
    '\tstruct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);\n\n'
    '\treturn ath12k_monitor_vdev_up(ar, ar->monitor_vdev_id);\n'
    '}\n\n'
    'int lx_ath12k_awdl_monitor_delete(struct ieee80211_hw *hw)\n'
    '{\n'
    '\tstruct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);\n'
    '\tint stop = ath12k_mac_monitor_vdev_stop(ar);\n'
    '\tint ret = ath12k_mac_monitor_vdev_delete(ar);\n\n'
    '\tif (ar->monitor_vdev_created)\n'
    '\t\treturn ret ? ret : -ETIMEDOUT;\n'
    '\treturn stop;\n'
    '}\n\n'
    'static int ath12k_mac_monitor_start(struct ath12k *ar)\n')$PY_TAIL"

# 0005 + 0008 wifi7/dp_rx.c: unified WCN7850/QCC2072 RXDMA monitor filter (keeps QCC2072 HAL descriptor offsets intact)
edit ath12k-src/wifi7/dp_rx.c "$PY_HEAD
old = (
'int ath12k_dp_rxdma_ring_sel_config_wcn7850(struct ath12k_base *ab)\n'
'{\n'
'\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
'\tstruct htt_rx_ring_tlv_filter tlv_filter = {};\n'
'\tu32 ring_id;\n'
'\tint ret = 0;\n'
'\tu32 hal_rx_desc_sz = ab->hal.hal_desc_sz;\n'
'\tint i;\n\n'
'\tring_id = dp->rx_refill_buf_ring.refill_buf_ring.ring_id;\n\n'
'\ttlv_filter.rx_filter = HTT_RX_TLV_FLAGS_RXDMA_RING;\n'
'\ttlv_filter.pkt_filter_flags2 = HTT_RX_FP_CTRL_PKT_FILTER_TLV_FLAGS2_BAR;\n'
'\ttlv_filter.pkt_filter_flags3 = HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_MCAST |\n'
'\t\t\t\t\tHTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_UCAST |\n'
'\t\t\t\t\tHTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_NULL_DATA;\n'
'\ttlv_filter.offset_valid = true;\n'
'\ttlv_filter.rx_packet_offset = hal_rx_desc_sz;\n\n'
'\ttlv_filter.rx_header_offset = offsetof(struct hal_rx_desc_wcn7850, pkt_hdr_tlv);\n\n'
'\ttlv_filter.rx_mpdu_start_offset =\n'
'\t\tath12k_hal_rx_desc_get_mpdu_start_offset_wcn7850();\n'
'\ttlv_filter.rx_msdu_end_offset =\n'
'\t\tath12k_hal_rx_desc_get_msdu_end_offset_wcn7850();\n\n'
'\t/* TODO: Selectively subscribe to required qwords within msdu_end\n'
'\t * and mpdu_start and setup the mask in below msg\n'
'\t * and modify the rx_desc struct\n'
'\t */\n\n'
'\tfor (i = 0; i < ab->hw_params->num_rxdma_per_pdev; i++) {\n'
'\t\tring_id = dp->rx_mac_buf_ring[i].ring_id;\n'
'\t\tret = ath12k_dp_tx_htt_rx_filter_setup(ab, ring_id, i,\n'
'\t\t\t\t\t\t       HAL_RXDMA_BUF,\n'
'\t\t\t\t\t\t       DP_RXDMA_REFILL_RING_SIZE,\n'
'\t\t\t\t\t\t       &tlv_filter);\n'
'\t}\n\n'
'\treturn ret;\n'
'}\n\n'
'int ath12k_dp_rxdma_ring_sel_config_qcc2072(struct ath12k_base *ab)\n'
'{\n'
'\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
'\tstruct htt_rx_ring_tlv_filter tlv_filter = {};\n'
'\tu32 ring_id;\n'
'\tint ret = 0;\n'
'\tu32 hal_rx_desc_sz = ab->hal.hal_desc_sz;\n'
'\tint i;\n\n'
'\tring_id = dp->rx_refill_buf_ring.refill_buf_ring.ring_id;\n\n'
'\ttlv_filter.rx_filter = HTT_RX_TLV_FLAGS_RXDMA_RING;\n'
'\ttlv_filter.pkt_filter_flags2 = HTT_RX_FP_CTRL_PKT_FILTER_TLV_FLAGS2_BAR;\n'
'\ttlv_filter.pkt_filter_flags3 = HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_MCAST |\n'
'\t\t\t\t       HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_UCAST |\n'
'\t\t\t\t       HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_NULL_DATA;\n'
'\ttlv_filter.offset_valid = true;\n'
'\ttlv_filter.rx_packet_offset = hal_rx_desc_sz;\n\n'
'\ttlv_filter.rx_header_offset = offsetof(struct hal_rx_desc_qcc2072, pkt_hdr_tlv);\n\n'
'\ttlv_filter.rx_mpdu_start_offset =\n'
'\t\tath12k_hal_rx_desc_get_mpdu_start_offset_qcc2072();\n'
'\ttlv_filter.rx_msdu_end_offset =\n'
'\t\tath12k_hal_rx_desc_get_msdu_end_offset_qcc2072();\n\n'
'\t/*\n'
'\t * TODO: Selectively subscribe to required qwords within msdu_end\n'
'\t * and mpdu_start and setup the mask in below msg\n'
'\t * and modify the rx_desc struct\n'
'\t */\n\n'
'\tfor (i = 0; i < ab->hw_params->num_rxdma_per_pdev; i++) {\n'
'\t\tring_id = dp->rx_mac_buf_ring[i].ring_id;\n'
'\t\tret = ath12k_dp_tx_htt_rx_filter_setup(ab, ring_id, i,\n'
'\t\t\t\t\t\t       HAL_RXDMA_BUF,\n'
'\t\t\t\t\t\t       DP_RXDMA_REFILL_RING_SIZE,\n'
'\t\t\t\t\t\t       &tlv_filter);\n'
'\t}\n\n'
'\treturn ret;\n'
'}\n')
new = (
'static int rxdma_rx_filter(struct ath12k_base *ab, bool qcc2072,\n'
'\t\t\t   const struct htt_rx_ring_tlv_filter *monitor)\n'
'{\n'
'\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
'\tstruct htt_rx_ring_tlv_filter tlv_filter = {};\n'
'\tu32 ring_id;\n'
'\tint ret = 0;\n'
'\tu32 hal_rx_desc_sz = ab->hal.hal_desc_sz;\n'
'\tint i;\n\n'
'\tring_id = dp->rx_refill_buf_ring.refill_buf_ring.ring_id;\n\n'
'\ttlv_filter.rx_filter = HTT_RX_TLV_FLAGS_RXDMA_RING;\n'
'\tif (monitor) {\n'
'\t\ttlv_filter.enable_log_mgmt_type = true;\n'
'\t\ttlv_filter.conf_len_mgmt = HTT_RX_RING_DEFAULT_DMA_LENGTH;\n'
'\t\ttlv_filter.pkt_filter_flags0 = monitor->pkt_filter_flags0;\n'
'\t\ttlv_filter.pkt_filter_flags1 = monitor->pkt_filter_flags1;\n'
'\t}\n'
'\ttlv_filter.pkt_filter_flags2 = HTT_RX_FP_CTRL_PKT_FILTER_TLV_FLAGS2_BAR;\n'
'\ttlv_filter.pkt_filter_flags3 = HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_MCAST |\n'
'\t\t\t\t       HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_UCAST |\n'
'\t\t\t\t       HTT_RX_FP_DATA_PKT_FILTER_TLV_FLASG3_NULL_DATA;\n'
'\tif (monitor && monitor->enable_log_data_type) {\n'
'\t\ttlv_filter.enable_log_data_type = true;\n'
'\t\ttlv_filter.conf_len_data = HTT_RX_RING_DEFAULT_DMA_LENGTH;\n'
'\t\ttlv_filter.pkt_filter_flags3 |= monitor->pkt_filter_flags3;\n'
'\t}\n'
'\ttlv_filter.offset_valid = true;\n'
'\ttlv_filter.rx_packet_offset = hal_rx_desc_sz;\n\n'
'\tif (qcc2072) {\n'
'\t\ttlv_filter.rx_header_offset = offsetof(struct hal_rx_desc_qcc2072, pkt_hdr_tlv);\n'
'\t\ttlv_filter.rx_mpdu_start_offset = ath12k_hal_rx_desc_get_mpdu_start_offset_qcc2072();\n'
'\t\ttlv_filter.rx_msdu_end_offset = ath12k_hal_rx_desc_get_msdu_end_offset_qcc2072();\n'
'\t} else {\n'
'\t\ttlv_filter.rx_header_offset = offsetof(struct hal_rx_desc_wcn7850, pkt_hdr_tlv);\n'
'\t\ttlv_filter.rx_mpdu_start_offset = ath12k_hal_rx_desc_get_mpdu_start_offset_wcn7850();\n'
'\t\ttlv_filter.rx_msdu_end_offset = ath12k_hal_rx_desc_get_msdu_end_offset_wcn7850();\n'
'\t}\n\n'
'\tfor (i = 0; i < ab->hw_params->num_rxdma_per_pdev; i++) {\n'
'\t\tring_id = dp->rx_mac_buf_ring[i].ring_id;\n'
'\t\tret = ath12k_dp_tx_htt_rx_filter_setup(ab, ring_id, i,\n'
'\t\t\t\t\t\t       HAL_RXDMA_BUF,\n'
'\t\t\t\t\t\t       DP_RXDMA_REFILL_RING_SIZE,\n'
'\t\t\t\t\t\t       &tlv_filter);\n'
'\t\tif (ret)\n'
'\t\t\treturn ret;\n'
'\t}\n\n'
'\treturn ret;\n'
'}\n\n'
'int ath12k_dp_rxdma_ring_sel_config_wcn7850(struct ath12k_base *ab)\n'
'{\n'
'\treturn rxdma_rx_filter(ab, false, NULL);\n'
'}\n\n'
'int ath12k_dp_rxdma_ring_sel_config_qcc2072(struct ath12k_base *ab)\n'
'{\n'
'\treturn rxdma_rx_filter(ab, true, NULL);\n'
'}\n\n'
'/* WCN7850/QCC2072 send foreign-BSSID actions to the monitor status rings.\n'
' * Leave the station data subscription unchanged throughout the ROC. */\n'
'int lx_ath12k_awdl_filter(struct ieee80211_hw *hw, bool enable, bool data)\n'
'{\n'
'\tstruct ath12k *ar = ath12k_ah_to_ar(ath12k_hw_to_ah(hw), 0);\n'
'\tstruct ath12k_base *ab = ar->ab;\n'
'\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
'\tbool qcc2072 = ab->hw_rev == ATH12K_HW_QCC2072_HW10;\n'
'\tstruct htt_rx_ring_tlv_filter mon = {};\n'
'\tint first = 0, ret, i;\n\n'
'\tif (!ab->hw_params->rx_mac_buf_ring || ab->hw_params->rxdma1_enable ||\n'
'\t    ar->monitor_started)\n'
'\t\treturn -EOPNOTSUPP;\n'
'\tif (enable) {\n'
'\t\textern void ath12k_wifi7_dp_rx_mon_dest_drain(struct ath12k *ar);\n'
'\t\tath12k_wifi7_dp_rx_mon_dest_drain(ar);\n'
'\t\tmon.rx_filter = HTT_RX_MON_FILTER_TLV_FLAGS_MON_STATUS_RING;\n'
'\t\tmon.drop_threshold_valid = true;\n'
'\t\tmon.rx_drop_threshold = HTT_RX_RING_TLV_DROP_THRESHOLD_VALUE;\n'
'\t\tmon.enable_log_mgmt_type = true;\n'
'\t\tmon.conf_len_mgmt = HTT_RX_RING_DEFAULT_DMA_LENGTH;\n'
'\t\tmon.enable_rx_tlv_offset = true;\n'
'\t\tmon.rx_tlv_offset = HTT_RX_RING_PKT_TLV_OFFSET;\n'
'\t\tmon.pkt_filter_flags0 = HTT_RX_FP_MGMT_PKT_FILTER_TLV_FLAGS0_BEACON |\n'
'\t\t\t\t\tHTT_RX_MO_MGMT_PKT_FILTER_TLV_FLAGS0_BEACON;\n'
'\t\tmon.pkt_filter_flags1 = HTT_RX_FP_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION |\n'
'\t\t\t\t\tHTT_RX_FP_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION_NOACK |\n'
'\t\t\t\t\tHTT_RX_MD_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION |\n'
'\t\t\t\t\tHTT_RX_MD_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION_NOACK |\n'
'\t\t\t\t\tHTT_RX_MO_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION |\n'
'\t\t\t\t\tHTT_RX_MO_MGMT_PKT_FILTER_TLV_FLAGS1_ACTION_NOACK;\n'
'\t\tif (data) {\n'
'\t\t\tmon.enable_log_data_type = true;\n'
'\t\t\tmon.conf_len_data = HTT_RX_RING_DEFAULT_DMA_LENGTH;\n'
'\t\t\tmon.pkt_filter_flags3 = HTT_RX_MO_DATA_PKT_FILTER_TLV_FLASG3_MCAST |\n'
'\t\t\t\t\t\tHTT_RX_MO_DATA_PKT_FILTER_TLV_FLASG3_UCAST;\n'
'\t\t}\n'
'\t\tret = rxdma_rx_filter(ab, qcc2072, &mon);\n'
'\t\tif (ret)\n'
'\t\t\treturn ret;\n'
'\t} else {\n'
'\t\tmon.rxmon_disable = true;\n'
'\t}\n'
'\tfor (i = 0; i < ab->hw_params->num_rxdma_per_pdev; i++) {\n'
'\t\tstruct dp_srng *ring = &dp->rx_mon_status_refill_ring[i].refill_buf_ring;\n\n'
'\t\tif (!ring->vaddr) {\n'
'\t\t\tfirst = -ENODEV;\n'
'\t\t\tcontinue;\n'
'\t\t}\n'
'\t\tret = ath12k_dp_tx_htt_rx_filter_setup(ab, ring->ring_id, i,\n'
'\t\t\t\t\t\t       HAL_RXDMA_MONITOR_STATUS,\n'
'\t\t\t\t\t\t       RX_MON_STATUS_BUF_SIZE, &mon);\n'
'\t\tif (ret && !first)\n'
'\t\t\tfirst = ret;\n'
'\t}\n'
'\tif (!enable) {\n'
'\t\textern void ath12k_wifi7_dp_rx_mon_dest_drain(struct ath12k *ar);\n'
'\t\tret = rxdma_rx_filter(ab, qcc2072, NULL);\n'
'\t\tif (!first)\n'
'\t\t\tfirst = ret;\n'
'\t\tath12k_wifi7_dp_rx_mon_dest_drain(ar);\n'
'\t}\n'
'\treturn first;\n'
'}\n')
sub(old, new)$PY_TAIL"

# 0005 wifi7/dp_mon.c: monitor single-buffer MPDU delivery to AWDL, HP+1 reap, hal_desc_sz, bounds & NULL guards
edit ath12k-src/wifi7/dp_mon.c "$PY_HEAD
sub('#include \"dp_mon.h\"\n',
    '#include \"dp_mon.h\"\n\n'
    'extern bool nw_awdl_listening(struct ieee80211_hw *hw);\n'
    'extern void nw_awdl_status(struct ieee80211_hw *hw, unsigned ring, unsigned reaped);\n'
    'extern void nw_awdl_receive(struct ieee80211_hw *hw, const u8 *frame, unsigned length,\n'
    '\t\t\t    unsigned frequency, int signal, bool monitor);\n')
sub('\tstruct sk_buff *mon_skb, *skb_next, *header;\n'
    '\tstruct ieee80211_rx_status *rxs = &dp_pdev->rx_status;\n'
    '\tu8 decap = DP_RX_DECAP_TYPE_RAW;\n\n'
    '\tmon_skb = ath12k_dp_mon_rx_merg_msdus(dp_pdev, mon_mpdu, ppduinfo, rxs);\n',
    '\tstruct sk_buff *mon_skb, *skb_next, *header;\n'
    '\tstruct ieee80211_rx_status *rxs = &dp_pdev->rx_status;\n'
    '\tu8 decap = DP_RX_DECAP_TYPE_RAW;\n'
    '\tstruct ath12k *ar = ath12k_pdev_dp_to_ar(dp_pdev);\n\n'
    '\tif (!ar->monitor_started && !ar->ab->hw_params->rxdma1_enable) {\n'
    '\t\tstruct sk_buff *head = mon_mpdu->head;\n'
    '\t\tstruct hal_rx_desc *desc;\n'
    '\t\tstruct ieee80211_rx_status status = {};\n'
    '\t\tstruct hal_rx_desc_data info = { .rx_status = &status };\n'
    '\t\tu32 offset = ar->ab->hal.hal_desc_sz, len;\n'
    '\t\tint signal = (s8)ppduinfo->rssi_comb;\n\n'
    '\t\tif (!head || head->next || head->len <= offset)\n'
    '\t\t\tgoto mon_deliver_fail;\n'
    '\t\tdesc = (struct hal_rx_desc *)head->data;\n'
    '\t\tath12k_dp_extract_rx_desc_data(dp_pdev->dp->hal, &info, desc, desc);\n'
    '\t\tif ((info.err_bitmap & HAL_RX_MPDU_ERR_FCS) ||\n'
    '\t\t    (info.decap_type != DP_RX_DECAP_TYPE_RAW &&\n'
    '\t\t     info.decap_type != DP_RX_DECAP_TYPE_NATIVE_WIFI))\n'
    '\t\t\tgoto mon_deliver_fail;\n'
    '\t\toffset += info.l3_pad_bytes;\n'
    '\t\tif (head->len < offset + 24 + FCS_LEN)\n'
    '\t\t\tgoto mon_deliver_fail;\n'
    '\t\tlen = head->len - offset;\n'
    '\t\tif (info.decap_type == DP_RX_DECAP_TYPE_RAW)\n'
    '\t\t\tlen -= FCS_LEN;\n'
    '\t\tif (!test_bit(WMI_TLV_SERVICE_HW_DB2DBM_CONVERSION_SUPPORT,\n'
    '\t\t\t      ar->ab->wmi_ab.svc_map)) {\n'
    '\t\t\tspin_lock_bh(&ar->data_lock);\n'
    '\t\t\tsignal += ath12k_pdev_get_noise_floor(ar);\n'
    '\t\t\tspin_unlock_bh(&ar->data_lock);\n'
    '\t\t}\n'
    '\t\tnw_awdl_receive(ath12k_ar_to_hw(ar), head->data + offset, len,\n'
    '\t\t\t\tppduinfo->freq, signal, true);\n'
    '\t\tdev_kfree_skb_any(head);\n'
    '\t\treturn 0;\n'
    '\t}\n\n'
    '\tmon_skb = ath12k_dp_mon_rx_merg_msdus(dp_pdev, mon_mpdu, ppduinfo, rxs);\n')
sub('\tspin_lock_bh(&pmon->mon_lock);\n\n'
    '\tif (le32_get_bits(ent_desc->info1,\n',
    '\tspin_lock_bh(&pmon->mon_lock);\n\n'
    '\tif (*ppdu_id == 0xffffffffu) {\n'
    '\t\tdrop_mpdu = true;\n'
    '\t\tpmon->mon_last_linkdesc_paddr = 0;\n'
    '\t} else if (*ppdu_id == 0xfffffffeu) {\n'
    '\t\tpmon->mon_last_linkdesc_paddr = 0;\n'
    '\t}\n\n'
    '\tif (le32_get_bits(ent_desc->info1,\n')
sub('\t\t\t\tif (ath12k_dp_mon_comp_ppduid(msdu_ppdu_id,\n'
    '\t\t\t\t\t\t\t      ppdu_id)) {\n',
    '\t\t\t\tif (*ppdu_id != 0xfffffffeu &&\n'
    '\t\t\t\t    ath12k_dp_mon_comp_ppduid(msdu_ppdu_id,\n'
    '\t\t\t\t\t\t\t      ppdu_id)) {\n')
sub('\tis_frag = false;\n\tis_first_msdu = true;\n\trx_pkt_offset = sizeof(struct hal_rx_desc);\n',
    '\tis_frag = false;\n\tis_first_msdu = true;\n\trx_pkt_offset = ab->hal.hal_desc_sz;\n')
sub('\t\tath12k_wifi7_hal_rx_msdu_list_get(ar, msdu_link_desc, &msdu_list,\n'
    '\t\t\t\t\t\t  &num_msdus);\n'
    '\t\tdesc_info = ath12k_dp_get_rx_desc(ar->ab->dp,\n'
    '\t\t\t\t\t\t  msdu_list.sw_cookie[num_msdus - 1]);\n'
    '\t\ttail_rx_desc = (struct hal_rx_desc *)(desc_info->skb)->data;\n\n'
    '\t\tfor (i = 0; i < num_msdus; i++) {\n'
    '\t\t\tu32 l2_hdr_offset;\n\n'
    '\t\t\tif (pmon->mon_last_buf_cookie == msdu_list.sw_cookie[i]) {\n',
    '\t\tath12k_wifi7_hal_rx_msdu_list_get(ar, msdu_link_desc, &msdu_list,\n'
    '\t\t\t\t\t\t  &num_msdus);\n'
    '\t\tif (!num_msdus || num_msdus > ARRAY_SIZE(msdu_list.sw_cookie))\n'
    '\t\t\tbreak;\n'
    '\t\tdesc_info = ath12k_dp_get_rx_desc(ar->ab->dp,\n'
    '\t\t\t\t\t\t  msdu_list.sw_cookie[num_msdus - 1]);\n'
    '\t\tif (!desc_info || !desc_info->skb)\n'
    '\t\t\tbreak;\n'
    '\t\ttail_rx_desc = (struct hal_rx_desc *)(desc_info->skb)->data;\n\n'
    '\t\tfor (i = 0; i < num_msdus; i++) {\n'
    '\t\t\tu32 l2_hdr_offset;\n\n'
    '\t\t\tif (ar->monitor_started &&\n'
    '\t\t\t    pmon->mon_last_buf_cookie == msdu_list.sw_cookie[i]) {\n')
sub('\t\t\tdesc_info =\n'
    '\t\t\t\tath12k_dp_get_rx_desc(ar->ab->dp, msdu_list.sw_cookie[i]);\n'
    '\t\t\tmsdu = desc_info->skb;\n\n'
    '\t\t\tif (!msdu) {\n'
    '\t\t\t\tath12k_dbg(ar->ab, ATH12K_DBG_DATA,\n'
    '\t\t\t\t\t   \"msdu_pop: invalid msdu (%d/%d)\\\\n\",\n'
    '\t\t\t\t\t   i + 1, num_msdus);\n'
    '\t\t\t\tgoto next_msdu;\n'
    '\t\t\t}\n',
    '\t\t\tdesc_info =\n'
    '\t\t\t\tath12k_dp_get_rx_desc(ar->ab->dp, msdu_list.sw_cookie[i]);\n'
    '\t\t\tif (!desc_info)\n'
    '\t\t\t\tcontinue;\n'
    '\t\t\tmsdu = desc_info->skb;\n\n'
    '\t\t\tif (!msdu) {\n'
    '\t\t\t\tath12k_dbg(ar->ab, ATH12K_DBG_DATA,\n'
    '\t\t\t\t\t   \"msdu_pop: invalid msdu (%d/%d)\\\\n\",\n'
    '\t\t\t\t\t   i + 1, num_msdus);\n'
    '\t\t\t\tcontinue;\n'
    '\t\t\t}\n')
sub('\tLIST_HEAD(rx_desc_used_list);\n'
    '\tstruct hal_srng *srng;\n\n'
    '\tring_id = dp->rxdma_err_dst_ring[mac_id].ring_id;\n',
    '\tLIST_HEAD(rx_desc_used_list);\n'
    '\tstruct hal_srng *srng;\n\n'
    '\tif (mac_id >= ab->hw_params->num_rxdma_dst_ring)\n'
    '\t\tmac_id = 0;\n'
    '\tif (!dp->rxdma_err_dst_ring[mac_id].vaddr)\n'
    '\t\treturn;\n'
    '\tring_id = dp->rxdma_err_dst_ring[mac_id].ring_id;\n')
sub('\twhile ((ring_entry = ath12k_hal_srng_dst_peek(ar->ab, mon_dst_srng))) {\n'
    '\t\tstruct sk_buff *head_msdu, *tail_msdu;\n\n'
    '\t\thead_msdu = NULL;\n',
    '\twhile ((ring_entry = ath12k_hal_srng_dst_peek(ar->ab, mon_dst_srng))) {\n'
    '\t\tstruct sk_buff *head_msdu, *tail_msdu;\n\n'
    '\t\tif (!ar->monitor_started) {\n'
    '\t\t\tif (!quota)\n'
    '\t\t\t\tbreak;\n'
    '\t\t\tquota--;\n'
    '\t\t}\n'
    '\t\thead_msdu = NULL;\n')
sub('\t\tif (dp->mon_dest_ring_stuck_cnt > MON_DEST_RING_STUCK_MAX_CNT) {\n',
    '\t\tif (dp->mon_dest_ring_stuck_cnt > (ar->monitor_started ? MON_DEST_RING_STUCK_MAX_CNT : 1u)) {\n')
sub('\t\tring_entry = ath12k_hal_srng_dst_get_next_entry(ar->ab,\n'
    '\t\t\t\t\t\t\t\tmon_dst_srng);\n'
    '\t}\n'
    '\tath12k_hal_srng_access_end(ar->ab, mon_dst_srng);\n',
    '\t\tring_entry = ath12k_hal_srng_dst_get_next_entry(ar->ab,\n'
    '\t\t\t\t\t\t\t\tmon_dst_srng);\n'
    '\t\tif (!ar->monitor_started) {\n'
    '\t\t\tspin_lock_bh(&pmon->mon_lock);\n'
    '\t\t\tpmon->mon_last_linkdesc_paddr = 0;\n'
    '\t\t\tspin_unlock_bh(&pmon->mon_lock);\n'
    '\t\t}\n'
    '\t}\n'
    '\tath12k_hal_srng_access_end(ar->ab, mon_dst_srng);\n')
sub('\tif (rx_bufs_used) {\n'
    '\t\trx_mon_stats->dest_ppdu_done++;\n'
    '\t\tath12k_dp_rx_bufs_replenish(ar->ab->dp,\n'
    '\t\t\t\t\t    &dp->rx_refill_buf_ring,\n'
    '\t\t\t\t\t    &rx_desc_used_list,\n'
    '\t\t\t\t\t    rx_bufs_used);\n'
    '\t}\n'
    '}\n',
    '\tif (rx_bufs_used) {\n'
    '\t\trx_mon_stats->dest_ppdu_done++;\n'
    '\t\tath12k_dp_rx_bufs_replenish(ar->ab->dp,\n'
    '\t\t\t\t\t    &dp->rx_refill_buf_ring,\n'
    '\t\t\t\t\t    &rx_desc_used_list,\n'
    '\t\t\t\t\t    rx_bufs_used);\n'
    '\t}\n'
    '}\n\n'
    '/* Direct passive-AWDL reap of rxdma_err_dst_ring[0] so 5 GHz MPDUs whose\n'
    ' * monitor status buffers return BUF_DONE/PPDU_NOT_DONE are delivered live. */\n'
    'static u32 ath12k_wifi7_dp_rx_mon_dest_reap_awdl(struct ath12k *ar,\n'
    '\t\t\t\t\t\t struct napi_struct *napi)\n'
    '{\n'
    '\tstruct ath12k_mon_data *pmon = (struct ath12k_mon_data *)&ar->dp.mon_data;\n'
    '\tstruct ath12k_pdev_mon_stats *rx_mon_stats = &pmon->rx_mon_stats;\n'
    '\tstruct ath12k_base *ab = ar->ab;\n'
    '\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
    '\tstruct hal_srng *mon_dst_srng;\n'
    '\tvoid *ring_entry;\n'
    '\tu32 rx_bufs_used = 0, reaped = 0, delivered = 0;\n'
    '\tLIST_HEAD(rx_desc_used_list);\n\n'
    '\tif (ar->monitor_started || !dp->rxdma_err_dst_ring[0].vaddr)\n'
    '\t\treturn 0;\n'
    '\tmon_dst_srng = &ab->hal.srng_list[dp->rxdma_err_dst_ring[0].ring_id];\n'
    '\tspin_lock_bh(&mon_dst_srng->lock);\n'
    '\tath12k_hal_srng_access_begin(ab, mon_dst_srng);\n'
    '\twhile (reaped < 32 &&\n'
    '\t       (ring_entry = ath12k_hal_srng_dst_peek(ab, mon_dst_srng))) {\n'
    '\t\tstruct sk_buff *head_msdu = NULL, *tail_msdu = NULL;\n'
    '\t\tu32 npackets = 0, any_ppdu = 0xfffffffeu;\n\n'
    '\t\trx_bufs_used += ath12k_wifi7_dp_rx_mon_mpdu_pop(ar, 0, ring_entry,\n'
    '\t\t\t\t\t\t\t\t&head_msdu, &tail_msdu,\n'
    '\t\t\t\t\t\t\t\t&rx_desc_used_list,\n'
    '\t\t\t\t\t\t\t\t&npackets, &any_ppdu);\n'
    '\t\tif (head_msdu && tail_msdu) {\n'
    '\t\t\tstruct dp_mon_mpdu tmp_mpdu = {};\n'
    '\t\t\tu16 saved_freq = pmon->mon_ppdu_info.freq;\n'
    '\t\t\tu8 saved_rssi = pmon->mon_ppdu_info.rssi_comb;\n\n'
    '\t\t\tpmon->mon_ppdu_info.freq = 0;\n'
    '\t\t\tif (!pmon->mon_ppdu_info.rssi_comb)\n'
    '\t\t\t\tpmon->mon_ppdu_info.rssi_comb = 46;\n'
    '\t\t\ttmp_mpdu.head = head_msdu;\n'
    '\t\t\ttmp_mpdu.tail = tail_msdu;\n'
    '\t\t\ttmp_mpdu.err_bitmap = pmon->err_bitmap;\n'
    '\t\t\ttmp_mpdu.decap_format = pmon->decap_format;\n'
    '\t\t\tath12k_wifi7_dp_mon_rx_deliver(&ar->dp, &tmp_mpdu, &pmon->mon_ppdu_info, napi);\n'
    '\t\t\tpmon->mon_ppdu_info.freq = saved_freq;\n'
    '\t\t\tpmon->mon_ppdu_info.rssi_comb = saved_rssi;\n'
    '\t\t\trx_mon_stats->dest_mpdu_done++;\n'
    '\t\t\tdelivered++;\n'
    '\t\t}\n'
    '\t\tath12k_hal_srng_dst_get_next_entry(ab, mon_dst_srng);\n'
    '\t\tspin_lock_bh(&pmon->mon_lock);\n'
    '\t\tpmon->mon_last_linkdesc_paddr = 0;\n'
    '\t\tspin_unlock_bh(&pmon->mon_lock);\n'
    '\t\treaped++;\n'
    '\t}\n'
    '\tath12k_hal_srng_access_end(ab, mon_dst_srng);\n'
    '\tspin_unlock_bh(&mon_dst_srng->lock);\n\n'
    '\tif (rx_bufs_used) {\n'
    '\t\trx_mon_stats->dest_ppdu_done++;\n'
    '\t\tath12k_dp_rx_bufs_replenish(dp, &dp->rx_refill_buf_ring,\n'
    '\t\t\t\t\t    &rx_desc_used_list, rx_bufs_used);\n'
    '\t}\n'
    '\tif (delivered) {\n'
    '\t\tstatic unsigned reap_logs;\n'
    '\t\tif (reap_logs++ < 12u)\n'
    '\t\t\tath12k_info(ab, \"AWDL direct dest reap #%u delivered=%u reaped=%u bufs=%u\\\\n\",\n'
    '\t\t\t\t    reap_logs, delivered, reaped, rx_bufs_used);\n'
    '\t}\n'
    '\treturn delivered;\n'
    '}\n\n'
    '/* Drain orphaned monitor MPDUs on AWDL dwell boundaries so stale PPDU IDs\n'
    ' * from a prior band/window cannot wedge mon_dst_srng or leak RXDMA buffers. */\n'
    'void ath12k_wifi7_dp_rx_mon_dest_drain(struct ath12k *ar)\n'
    '{\n'
    '\tstruct ath12k_mon_data *pmon = (struct ath12k_mon_data *)&ar->dp.mon_data;\n'
    '\tstruct ath12k_base *ab = ar->ab;\n'
    '\tstruct ath12k_dp *dp = ath12k_ab_to_dp(ab);\n'
    '\tstruct hal_srng *mon_dst_srng;\n'
    '\tvoid *ring_entry;\n'
    '\tu32 rx_bufs_used = 0, drained = 0;\n'
    '\tLIST_HEAD(rx_desc_used_list);\n\n'
    '\tif (ar->monitor_started || !dp->rxdma_err_dst_ring[0].vaddr)\n'
    '\t\treturn;\n'
    '\tmon_dst_srng = &ab->hal.srng_list[dp->rxdma_err_dst_ring[0].ring_id];\n'
    '\tspin_lock_bh(&mon_dst_srng->lock);\n'
    '\tath12k_hal_srng_access_begin(ab, mon_dst_srng);\n'
    '\twhile (drained < 512 &&\n'
    '\t       (ring_entry = ath12k_hal_srng_dst_peek(ab, mon_dst_srng))) {\n'
    '\t\tstruct sk_buff *head_msdu = NULL, *tail_msdu = NULL;\n'
    '\t\tu32 npackets = 0, drain_ppdu = 0xffffffffu;\n\n'
    '\t\trx_bufs_used += ath12k_wifi7_dp_rx_mon_mpdu_pop(ar, 0, ring_entry,\n'
    '\t\t\t\t\t\t\t\t&head_msdu, &tail_msdu,\n'
    '\t\t\t\t\t\t\t\t&rx_desc_used_list,\n'
    '\t\t\t\t\t\t\t\t&npackets, &drain_ppdu);\n'
    '\t\tath12k_hal_srng_dst_get_next_entry(ab, mon_dst_srng);\n'
    '\t\tdrained++;\n'
    '\t}\n'
    '\tath12k_hal_srng_access_end(ab, mon_dst_srng);\n'
    '\tspin_unlock_bh(&mon_dst_srng->lock);\n\n'
    '\tspin_lock_bh(&pmon->mon_lock);\n'
    '\tdp->mon_dest_ring_stuck_cnt = 0;\n'
    '\tpmon->mon_last_linkdesc_paddr = 0;\n'
    '\tpmon->mon_ppdu_status = DP_PPDU_STATUS_START;\n'
    '\tmemset(&pmon->mon_ppdu_info, 0, sizeof(pmon->mon_ppdu_info));\n'
    '\tpmon->mon_ppdu_info.peer_id = HAL_INVALID_PEERID;\n'
    '\tspin_unlock_bh(&pmon->mon_lock);\n\n'
    '\tif (rx_bufs_used)\n'
    '\t\tath12k_dp_rx_bufs_replenish(dp, &dp->rx_refill_buf_ring,\n'
    '\t\t\t\t\t    &rx_desc_used_list, rx_bufs_used);\n'
    '\tif (drained) {\n'
    '\t\tstatic unsigned drain_logs;\n'
    '\t\tif (drain_logs++ < 16u)\n'
    '\t\t\tath12k_info(ab, \"AWDL mon_dest_drain #%u drained=%u bufs=%u\\\\n\",\n'
    '\t\t\t\t    drain_logs, drained, rx_bufs_used);\n'
    '\t}\n'
    '}\n')
sub('\tstatus_desc = ath12k_hal_srng_src_next_peek(ab, srng);\n'
    '\tif (!status_desc)\n'
    '\t\treturn DP_MON_STATUS_NO_DMA;\n',
    '\tu32 next = (srng->u.src_ring.hp + 2 * srng->entry_size) % srng->ring_size;\n\n'
    '\tif (next == srng->u.src_ring.cached_tp)\n'
    '\t\treturn DP_MON_STATUS_NO_DMA;\n'
    '\tstatus_desc = srng->ring_base_vaddr + next;\n')
sub('\tenum hal_rx_mon_status hal_status;\n'
    '\tu16 tlv_tag, tlv_len;\n'
    '\tu8 *ptr = skb->data;\n\n'
    '\tdo {\n'
    '\t\ttlv = (struct hal_tlv_64_hdr *)ptr;\n',
    '\tenum hal_rx_mon_status hal_status = HAL_RX_MON_STATUS_PPDU_NOT_DONE;\n'
    '\tu16 tlv_tag, tlv_len;\n'
    '\tu8 *ptr = skb->data;\n\n'
    '\tdo {\n'
    '\t\tif (skb->len - (ptr - skb->data) < sizeof(*tlv))\n'
    '\t\t\tbreak;\n'
    '\t\ttlv = (struct hal_tlv_64_hdr *)ptr;\n')
sub('\t\telse\n'
    '\t\t\ttlv_len = le64_get_bits(tlv->tl, HAL_TLV_64_HDR_LEN);\n\n'
    '\t\thal_status = ath12k_wifi7_dp_mon_rx_parse_status_tlv(dp_pdev, pmon,\n',
    '\t\telse\n'
    '\t\t\ttlv_len = le64_get_bits(tlv->tl, HAL_TLV_64_HDR_LEN);\n\n'
    '\t\tif (tlv_len > skb->len - (ptr - skb->data) - sizeof(*tlv))\n'
    '\t\t\tbreak;\n'
    '\t\thal_status = ath12k_wifi7_dp_mon_rx_parse_status_tlv(dp_pdev, pmon,\n')
sub('\tvoid *rx_mon_status_desc;\n'
    '\tstruct hal_srng *srng;\n'
    '\tstruct ath12k_dp *dp;\n',
    '\tvoid *rx_mon_status_desc, *completed;\n'
    '\tstruct hal_srng *srng;\n'
    '\tstruct ath12k_dp *dp;\n')
sub('\t\tath12k_wifi7_hal_rx_buf_addr_info_get(rx_mon_status_desc, &paddr,\n'
    '\t\t\t\t\t\t      &cookie, &rbm);\n',
    '\t\tcompleted = ath12k_hal_srng_src_next_peek(ab, srng);\n'
    '\t\tif (!completed)\n'
    '\t\t\tbreak;\n'
    '\t\tdma_rmb();\n'
    '\t\tath12k_wifi7_hal_rx_buf_addr_info_get(completed, &paddr,\n'
    '\t\t\t\t\t\t      &cookie, &rbm);\n')
sub('move_next:\n'
    '\t\tskb = ath12k_dp_rx_alloc_mon_status_buf(ab, rx_ring,\n',
    'move_next:\n'
    '\t\tath12k_wifi7_hal_rx_buf_addr_info_set(completed, 0, 0,\n'
    '\t\t\t\t\t\t      ab->hal.hal_params->rx_buf_rbm);\n'
    '\t\tskb = ath12k_dp_rx_alloc_mon_status_buf(ab, rx_ring,\n')
sub('\tnum_buffs_reaped = ath12k_wifi7_dp_rx_reap_mon_status_ring(ar->ab, mac_id,\n'
    '\t\t\t\t\t\t\t\t   budget, &skb_list);\n'
    '\tif (!num_buffs_reaped)\n',
    '\tnum_buffs_reaped = ath12k_wifi7_dp_rx_reap_mon_status_ring(ar->ab, mac_id,\n'
    '\t\t\t\t\t\t\t\t   budget, &skb_list);\n'
    '\tif (!ar->monitor_started)\n'
    '\t\tnw_awdl_status(ath12k_ar_to_hw(ar), mac_id, num_buffs_reaped);\n'
    '\tif (!num_buffs_reaped)\n')
sub('\twhile ((skb = __skb_dequeue(&skb_list))) {\n'
    '\t\tmemset(ppdu_info, 0, sizeof(*ppdu_info));\n'
    '\t\tppdu_info->peer_id = HAL_INVALID_PEERID;\n\n'
    '\t\thal_status = ath12k_wifi7_dp_mon_parse_rx_dest(&ar->dp, pmon, skb);\n\n'
    '\t\tif (ar->monitor_started &&\n'
    '\t\t    pmon->mon_ppdu_status == DP_PPDU_STATUS_START &&\n'
    '\t\t    hal_status == HAL_TLV_STATUS_PPDU_DONE) {\n'
    '\t\t\trx_mon_stats->status_ppdu_done++;\n'
    '\t\t\tpmon->mon_ppdu_status = DP_PPDU_STATUS_DONE;\n'
    '\t\t\tath12k_wifi7_dp_rx_mon_dest_process(ar, mac_id, *budget, napi);\n'
    '\t\t\tpmon->mon_ppdu_status = DP_PPDU_STATUS_START;\n'
    '\t\t}\n\n'
    '\t\tdev_kfree_skb_any(skb);\n'
    '\t}\n\n'
    'exit:\n'
    '\treturn num_buffs_reaped;\n',
    '\twhile ((skb = __skb_dequeue(&skb_list))) {\n'
    '\t\tif (ar->monitor_started || !ppdu_info->ppdu_id) {\n'
    '\t\t\tmemset(ppdu_info, 0, sizeof(*ppdu_info));\n'
    '\t\t\tppdu_info->peer_id = HAL_INVALID_PEERID;\n'
    '\t\t}\n\n'
    '\t\thal_status = ath12k_wifi7_dp_mon_parse_rx_dest(&ar->dp, pmon, skb);\n\n'
    '\t\tif ((ar->monitor_started || nw_awdl_listening(ath12k_ar_to_hw(ar))) &&\n'
    '\t\t    pmon->mon_ppdu_status == DP_PPDU_STATUS_START &&\n'
    '\t\t    hal_status == HAL_RX_MON_STATUS_PPDU_DONE) {\n'
    '\t\t\trx_mon_stats->status_ppdu_done++;\n'
    '\t\t\tpmon->mon_ppdu_status = DP_PPDU_STATUS_DONE;\n'
    '\t\t\tath12k_wifi7_dp_rx_mon_dest_process(ar, mac_id, max(*budget, 1), napi);\n'
    '\t\t\tpmon->mon_ppdu_status = DP_PPDU_STATUS_START;\n'
    '\t\t\tmemset(ppdu_info, 0, sizeof(*ppdu_info));\n'
    '\t\t\tppdu_info->peer_id = HAL_INVALID_PEERID;\n'
    '\t\t} else if (!ar->monitor_started && nw_awdl_listening(ath12k_ar_to_hw(ar))) {\n'
    '\t\t\tstatic unsigned nd_logs;\n'
    '\t\t\tif (nd_logs < 10u) {\n'
    '\t\t\t\tu16 tg[6] = {}, tl[6] = {};\n'
    '\t\t\t\tu8 *p = skb->data;\n'
    '\t\t\t\tint k;\n'
    '\t\t\t\tfor (k = 0; k < 6 && skb->len - (p - skb->data) >= sizeof(struct hal_tlv_64_hdr); k++) {\n'
    '\t\t\t\t\tstruct hal_tlv_64_hdr *h = (struct hal_tlv_64_hdr *)p;\n'
    '\t\t\t\t\ttg[k] = le64_get_bits(h->tl, HAL_TLV_64_HDR_TAG);\n'
    '\t\t\t\t\ttl[k] = (tg[k] == HAL_RX_PPDU_END) ? sizeof(struct hal_rx_rxpcu_classification_overview) : le64_get_bits(h->tl, HAL_TLV_64_HDR_LEN);\n'
    '\t\t\t\t\tif (tl[k] > skb->len - (p - skb->data) - sizeof(*h))\n'
    '\t\t\t\t\t\tbreak;\n'
    '\t\t\t\t\tp = PTR_ALIGN(p + sizeof(*h) + tl[k], HAL_TLV_64_ALIGN);\n'
    '\t\t\t\t}\n'
    '\t\t\t\tnd_logs++;\n'
    '\t\t\t\tath12k_info(ar->ab, \"AWDL mon non-done #%u st=%d len=%u freq=%u pid=%#x t=[%u:%u %u:%u %u:%u %u:%u %u:%u %u:%u]\\\\n\",\n'
    '\t\t\t\t\t    nd_logs, (int)hal_status, skb->len, ppdu_info->freq, ppdu_info->ppdu_id,\n'
    '\t\t\t\t\t    tg[0], tl[0], tg[1], tl[1], tg[2], tl[2], tg[3], tl[3], tg[4], tl[4], tg[5], tl[5]);\n'
    '\t\t\t}\n'
    '\t\t}\n\n'
    '\t\tdev_kfree_skb_any(skb);\n'
    '\t}\n\n'
    'exit:\n'
    '\tif (!ar->monitor_started && nw_awdl_listening(ath12k_ar_to_hw(ar)))\n'
    '\t\tath12k_wifi7_dp_rx_mon_dest_reap_awdl(ar, napi);\n'
    '\treturn num_buffs_reaped;\n')
sub('\t\tif (ar->monitor_started)\n'
    '\t\t\tnum_buffs_reaped =\n'
    '\t\t\t\t__ath12k_wifi7_dp_mon_process_ring(ar, mac_id, napi,\n',
    '\t\tif (ar->monitor_started || nw_awdl_listening(ath12k_ar_to_hw(ar)))\n'
    '\t\t\tnum_buffs_reaped =\n'
    '\t\t\t\t__ath12k_wifi7_dp_mon_process_ring(ar, mac_id, napi,\n')
sub('\t\t\t\tath12k_warn(ab,\n'
    '\t\t\t\t\t    \"mon status DONE not set %llx, buf_id %d\\\\n\",\n'
    '\t\t\t\t\t    le64_get_bits(tlv->tl, HAL_TLV_HDR_TAG),\n'
    '\t\t\t\t\t    buf_id);\n',
    '\t\t\t\t{ static unsigned mon_done_warns;\n'
    '\t\t\t\t  if (mon_done_warns++ < 8u)\n'
    '\t\t\t\t\tath12k_warn(ab, \"mon status DONE not set %llx, buf_id %d\\\\n\",\n'
    '\t\t\t\t\t\t    le64_get_bits(tlv->tl, HAL_TLV_HDR_TAG), buf_id);\n'
    '\t\t\t\t}\n')$PY_TAIL"

# 0008 wifi7/hw.c + wmi.c: off-channel P2P_DEVICE data TX, deflink fallback, & completion event
edit src/nw_mac80211.c "$PY_HEAD
sub('void ieee80211_tx_status_irqsafe(struct ieee80211_hw *hw, struct sk_buff *skb) { (void)hw; kfree_skb(skb); }',
    'void ieee80211_tx_status_irqsafe(struct ieee80211_hw *hw, struct sk_buff *skb) {\n'
    '  static unsigned awdl_mgmt_tx_logs, awdl_data_tx_logs, awdl_big_tx_logs, awdl_fail_tx_logs;\n'
    '  (void)hw;\n'
    '  if (skb && (IEEE80211_SKB_CB(skb)->flags & IEEE80211_TX_CTL_TX_OFFCHAN)) {\n'
    '    bool is_data = skb->len >= 1 && (skb->data[0] & 0x0c) == 8;\n'
    '    unsigned n = is_data ? awdl_data_tx_logs++ : awdl_mgmt_tx_logs++;\n'
    '    unsigned ok = !!(IEEE80211_SKB_CB(skb)->flags & (IEEE80211_TX_STAT_NOACK_TRANSMITTED | IEEE80211_TX_STAT_ACK));\n'
    '    bool want_big = is_data && skb->len >= 1000u && awdl_big_tx_logs < 32u;\n'
    '    bool want_fail = is_data && !ok && awdl_fail_tx_logs < 32u;\n'
    '    if (want_big) awdl_big_tx_logs++;\n'
    '    if (want_fail) awdl_fail_tx_logs++;\n'
    '    if ((is_data ? (n < 32u || (n & 31u) == 0u) : (n < 8u || (n & 63u) == 0u)) || want_big || want_fail) {\n'
    '      lx_log(6, \"lx: off-channel %s TX #%u: %u bytes, firmware success %u\",\n'
    '          is_data ? \"data\" : \"management\", n, skb->len, ok);\n'
    '    }\n'
    '  }\n'
    '  kfree_skb(skb); }')$PY_TAIL"

edit ath12k-src/wifi7/hw.c "$PY_HEAD
sub('\tarvif = rcu_dereference(ahvif->link[link_id]);\n'
    '\tif (!arvif || !arvif->ar) {\n',
    '\tarvif = rcu_dereference(ahvif->link[link_id]);\n'
    '\tif ((!arvif || !arvif->ar) && vif->type == NL80211_IFTYPE_P2P_DEVICE &&\n'
    '\t    link_id == ATH12K_FIRST_SCAN_LINK) {\n'
    '\t\tlink_id = 0;\n'
    '\t\tarvif = rcu_dereference(ahvif->link[0]);\n'
    '\t}\n'
    '\tif (!arvif || !arvif->ar) {\n')
sub('\t} else if (ieee80211_is_mgmt(hdr->frame_control)) {\n',
    '\t} else if (ieee80211_is_mgmt(hdr->frame_control) ||\n'
    '\t\t   (vif->type == NL80211_IFTYPE_P2P_DEVICE &&\n'
    '\t\t    (info_flags & IEEE80211_TX_CTL_TX_OFFCHAN))) {\n')$PY_TAIL"

edit ath12k-src/wmi.c "$PY_HEAD
sub('\t[WMI_TAG_MGMT_TX_COMPL_EVENT] = {\n'
    '\t\t.min_len = sizeof(struct wmi_mgmt_tx_compl_event) },\n',
    '\t[WMI_TAG_MGMT_TX_COMPL_EVENT] = {\n'
    '\t\t.min_len = sizeof(struct wmi_mgmt_tx_compl_event) },\n'
    '\t[WMI_TAG_OFFCHAN_DATA_TX_COMPL_EVENT] = {\n'
    '\t\t.min_len = 3 * sizeof(__le32) },\n')
sub('\tu32 vdev_id = arvif->vdev_id;\n'
    '\tbool link_agnostic = false;\n'
    '\tstruct sk_buff *skb;\n'
    '\tint ret, len;\n'
    '\tvoid *ptr;\n\n'
    '\tbuf_len = min_t(int, frame->len, WMI_MGMT_SEND_DOWNLD_LEN);\n',
    '\tu32 vdev_id = arvif->vdev_id;\n'
    '\tbool link_agnostic = false;\n'
    '\tbool unicast_data = vif->type == NL80211_IFTYPE_P2P_DEVICE &&\n'
    '\t\t\t    ieee80211_is_data(hdr->frame_control) &&\n'
    '\t\t\t    !is_multicast_ether_addr(hdr->addr1);\n'
    '\tstruct sk_buff *skb;\n'
    '\tint ret, len;\n'
    '\tvoid *ptr;\n\n'
    '\tif (unicast_data && !test_bit(WMI_TLV_SERVICE_OFFCHAN_TX_WMI, ab->wmi_ab.svc_map) &&\n'
    '\t    !test_bit(WMI_TLV_SERVICE_OFFCHAN_DATA_TID_SUPPORT, ab->wmi_ab.svc_map))\n'
    '\t\treturn -EOPNOTSUPP;\n\n'
    '\tbuf_len = min_t(int, frame->len, WMI_MGMT_SEND_DOWNLD_LEN);\n')
sub('\tcmd->tlv_header = ath12k_wmi_tlv_cmd_hdr(WMI_TAG_MGMT_TX_SEND_CMD,\n'
    '\t\t\t\t\t\t sizeof(*cmd));\n',
    '\tcmd->tlv_header = ath12k_wmi_tlv_cmd_hdr(unicast_data ? WMI_TAG_OFFCHAN_DATA_TX_SEND_CMD :\n'
    '\t\t\t\t\t\t WMI_TAG_MGMT_TX_SEND_CMD,\n'
    '\t\t\t\t\t\t sizeof(*cmd));\n')
sub('\tret = ath12k_wmi_cmd_send(wmi, skb, WMI_MGMT_TX_SEND_CMDID);\n',
    '\tret = ath12k_wmi_cmd_send(wmi, skb, unicast_data ? WMI_OFFCHAN_DATA_TX_SEND_CMDID :\n'
    '\t\t\t\t  WMI_MGMT_TX_SEND_CMDID);\n')
sub('static struct ath12k *ath12k_get_ar_on_scan_state(struct ath12k_base *ab,\n',
    'static void ath12k_offchan_data_complete(struct ath12k_base *ab, struct sk_buff *skb)\n'
    '{\n'
    '\tconst void **tb = ath12k_wmi_tlv_parse_alloc(ab, skb, GFP_ATOMIC);\n'
    '\tconst __le32 *event;\n'
    '\tstruct ath12k *ar;\n\n'
    '\tif (IS_ERR(tb))\n'
    '\t\treturn;\n'
    '\tevent = tb[WMI_TAG_OFFCHAN_DATA_TX_COMPL_EVENT];\n'
    '\tif (event) {\n'
    '\t\tu32 did = le32_to_cpu(event[0]), st = le32_to_cpu(event[1]), pid = le32_to_cpu(event[2]);\n'
    '\t\tstatic unsigned oc_logs;\n'
    '\t\tif (oc_logs++ < 32u || st != 0)\n'
    '\t\t\tath12k_info(ab, \"offchan data tx compl pdev %u desc_id %u status %u\\\\n\", pid, did, st);\n'
    '\t\trcu_read_lock();\n'
    '\t\tar = ath12k_mac_get_ar_by_pdev_id(ab, pid);\n'
    '\t\tif (ar)\n'
    '\t\t\twmi_process_mgmt_tx_comp(ar, did, st, 0);\n'
    '\t\trcu_read_unlock();\n'
    '\t}\n'
    '\tkfree(tb);\n'
    '}\n\n'
    'static struct ath12k *ath12k_get_ar_on_scan_state(struct ath12k_base *ab,\n')
sub('\tcase WMI_MGMT_TX_COMPLETION_EVENTID:\n'
    '\t\tath12k_mgmt_tx_compl_event(ab, skb);\n'
    '\t\tbreak;\n',
    '\tcase WMI_MGMT_TX_COMPLETION_EVENTID:\n'
    '\t\tath12k_mgmt_tx_compl_event(ab, skb);\n'
    '\t\tbreak;\n'
    '\tcase WMI_OFFCHAN_DATA_TX_COMPLETION_EVENTID:\n'
    '\t\tath12k_offchan_data_complete(ab, skb);\n'
    '\t\tbreak;\n')$PY_TAIL"

# Drain orphaned rxdma_err_dst_ring[0] entries after AWDL quiesces so shared RXDMA buffers never starve en0
edit src/nw_wifi.c "$PY_HEAD
sub('int nw_wifi_step(void) {\n'
    '  static unsigned last_frames; irq_poll(); lx_pump();\n'
    '  if (g_hw && g_hw->priv) {\n'
    '    struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0);\n'
    '    struct ath12k_dp *dp = ar && ar->ab ? ath12k_ab_to_dp(ar->ab) : 0;\n'
    '    if (dp && dp->rx_refill_buf_ring.refill_buf_ring.vaddr &&\n'
    '        READ_ONCE(dp->rx_refill_buf_ring.refill_pending) > 0) {\n'
    '      LIST_HEAD(available);\n'
    '      ath12k_dp_rx_bufs_replenish(dp, &dp->rx_refill_buf_ring, &available, 64);\n'
    '    }\n'
    '  }\n',
    'extern bool nw_awdl_listening(struct ieee80211_hw *hw);\n'
    'extern void ath12k_wifi7_dp_rx_mon_dest_drain(struct ath12k *ar);\n'
    'int nw_wifi_step(void) {\n'
    '  static unsigned last_frames; irq_poll(); lx_pump();\n'
    '  if (g_hw && g_hw->priv) {\n'
    '    struct ath12k *ar = ath12k_ah_to_ar(g_hw->priv, 0);\n'
    '    struct ath12k_base *ab = ar ? ar->ab : 0;\n'
    '    struct ath12k_dp *dp = ab ? ath12k_ab_to_dp(ab) : 0;\n'
    '    if (dp) {\n'
    '      if (!ar->monitor_started && !nw_awdl_listening(g_hw) &&\n'
    '          dp->rxdma_err_dst_ring[0].vaddr &&\n'
    '          ring_count(ab, &dp->rxdma_err_dst_ring[0], 1) > 0)\n'
    '        ath12k_wifi7_dp_rx_mon_dest_drain(ar);\n'
    '      if (dp->rx_refill_buf_ring.refill_buf_ring.vaddr) {\n'
    '        int pend = READ_ONCE(dp->rx_refill_buf_ring.refill_pending);\n'
    '        int nfree = ring_count(ab, &dp->rx_refill_buf_ring.refill_buf_ring, 0);\n'
    '        if (pend > 0 || nfree > (dp->rx_refill_buf_ring.bufs_max * 3) / 4) {\n'
    '          LIST_HEAD(available);\n'
    '          ath12k_dp_rx_bufs_replenish(dp, &dp->rx_refill_buf_ring, &available, pend > 0 ? 64 : 0);\n'
    '        }\n'
    '      }\n'
    '    }\n'
    '  }\n')$PY_TAIL"

# Hook AWDL into nw_sta.c (off-channel RSSI protection, mgmt RX forwarding, quiesce/reset/run)
edit src/nw_sta.c "$PY_HEAD
sub('static void teardown(int notify_lost, int reason);\n',
    'extern bool nw_awdl_listening(struct ieee80211_hw *hw);\n'
    'extern bool nw_awdl_offchannel(void);\n'
    'extern void nw_awdl_receive(struct ieee80211_hw *hw, const u8 *frame, unsigned length, unsigned frequency, int signal, bool monitor);\n'
    'extern void nw_awdl_quiesce(struct ieee80211_hw *hw, const struct ieee80211_ops *ops);\n'
    'extern void nw_awdl_reset(void);\n'
    'extern void nw_awdl_run(struct ieee80211_hw *hw, const struct ieee80211_ops *ops, struct ieee80211_vif *sta_vif, struct ieee80211_chanctx_conf *home_ctx, int sta_up, int sta_busy);\n'
    'static void teardown(int notify_lost, int reason);\n')
sub('  if (C.state >= NW_STA_AUTH && !memcmp(b.bssid, C.ap.bssid, 6) && b.signal < 0) C.ap.signal = b.signal;\n',
    '  if (!nw_awdl_offchannel() && C.state >= NW_STA_AUTH && !memcmp(b.bssid, C.ap.bssid, 6) && b.signal < 0) C.ap.signal = b.signal;\n')
sub('  if (ieee80211_is_beacon(h->frame_control) || ieee80211_is_probe_resp(h->frame_control)) { nw_wifi_stats.beacons++; static int n; if (n < 12) lx_log(6, \"wifi: beacon %d: %u bytes\", ++n, skb->len); note_bss(skb); return; }\n',
    '  if (ieee80211_is_beacon(h->frame_control) || ieee80211_is_probe_resp(h->frame_control)) {\n'
    '    if (nw_awdl_listening(g_hw) && ieee80211_is_beacon(h->frame_control)) {\n'
    '      struct ieee80211_rx_status *st = IEEE80211_SKB_RXCB(skb);\n'
    '      nw_awdl_receive(g_hw, skb->data, skb->len, st->freq, st->signal, false);\n'
    '      return;\n'
    '    }\n'
    '    nw_wifi_stats.beacons++; static int n; if (n < 12) lx_log(6, \"wifi: beacon %d: %u bytes\", ++n, skb->len); note_bss(skb); return;\n'
    '  }\n'
    '  if (nw_awdl_listening(g_hw) && ieee80211_is_action(h->frame_control)) {\n'
    '    struct ieee80211_rx_status *st = IEEE80211_SKB_RXCB(skb);\n'
    '    nw_awdl_receive(g_hw, skb->data, skb->len, st->freq, st->signal, false);\n'
    '    if (C.state < NW_STA_AUTH || memcmp(h->addr2, C.ap.bssid, 6)) return;\n'
    '  }\n')
sub('static void teardown(int notify_lost, int reason) {\n  lx_cancel_delayed(&g_timer);\n',
    'static void teardown(int notify_lost, int reason) {\n  nw_awdl_quiesce(g_hw, g_ops);\n  lx_cancel_delayed(&g_timer);\n')
sub('    if (kind == REQ_SCAN) do_scan(g_scan_directed ? g_scan_ssid : 0, g_scan_directed ? g_scan_ssid_len : 0);\n',
    '    if (kind == REQ_SCAN) { nw_awdl_quiesce(g_hw, g_ops); do_scan(g_scan_directed ? g_scan_ssid : 0, g_scan_directed ? g_scan_ssid_len : 0); }\n')
sub('    if (C.state == NW_STA_UP || C.state >= NW_STA_AUTH) send_queued(); } }\n',
    '    if (C.state == NW_STA_UP || C.state >= NW_STA_AUTH) send_queued();\n'
    '    nw_awdl_run(g_hw, g_ops, g_vif, C.ctx, C.state == NW_STA_UP, (g_scan_running || g_connect_waits) ? 1 : ((C.bmiss_at != 0 || C.hb_quiet >= 2) ? 2 : 0)); } }\n')
sub('static void beacon_miss_check(u64 now) {\n'
    '  if (!C.bmiss_at) return;\n'
    '  if (nw_wifi_stats.frames - C.bmiss_frames >= 2) { lx_log(6, \"wifi: beacon miss, but %u frames arrived: staying\", nw_wifi_stats.frames - C.bmiss_frames); C.bmiss_at = 0; return; }\n'
    '  if (now - C.bmiss_at >= 5000) { lx_log(4, \"wifi: beacon miss and nothing received for 5 s: link lost\"); C.bmiss_at = 0; teardown(1, 0); } }\n',
    'static void send_bmiss_probe(void) {\n'
    '  if (!g_hw || !g_ops || !g_vif || nw_awdl_offchannel()) return;\n'
    '  const int *rates = C.ap.freq >= 4900 ? rates_5g : rates_2g;\n'
    '  unsigned nr = C.ap.freq >= 4900 ? ARRAY_SIZE(rates_5g) : ARRAY_SIZE(rates_2g);\n'
    '  unsigned n1 = nr > 8 ? 8 : nr, n2 = nr > 8 ? nr - 8 : 0;\n'
    '  unsigned slen = C.ap.ssid_len > 32 ? 32 : C.ap.ssid_len;\n'
    '  struct sk_buff *skb = new_frame(2 + slen + 2 + n1 + (n2 ? 2 + n2 : 0));\n'
    '  if (!skb) return;\n'
    '  mgmt_header(skb, IEEE80211_FTYPE_MGMT | IEEE80211_STYPE_PROBE_REQ);\n'
    '  u8 *p = skb_put(skb, 2 + slen); p[0] = WLAN_EID_SSID; p[1] = (u8)slen;\n'
    '  if (slen) memcpy(p + 2, C.ap.ssid, slen);\n'
    '  p = skb_put(skb, 2 + n1); p[0] = WLAN_EID_SUPP_RATES; p[1] = (u8)n1;\n'
    '  for (unsigned i = 0; i < n1; i++) p[2 + i] = (u8)rates[i];\n'
    '  if (n2) { p = skb_put(skb, 2 + n2); p[0] = WLAN_EID_EXT_SUPP_RATES; p[1] = (u8)n2; for (unsigned i = 0; i < n2; i++) p[2 + i] = (u8)rates[8 + i]; }\n'
    '  tx_frame(skb); }\n'
    'static void beacon_miss_check(u64 now) {\n'
    '  static u64 bmiss_probe_at;\n'
    '  if (!C.bmiss_at) { bmiss_probe_at = 0; return; }\n'
    '  if (nw_wifi_stats.frames - C.bmiss_frames >= 2) { lx_log(6, \"wifi: beacon miss, but %u frames arrived: staying\", nw_wifi_stats.frames - C.bmiss_frames); C.bmiss_at = 0; bmiss_probe_at = 0; return; }\n'
    '  if (!nw_awdl_offchannel() && (!bmiss_probe_at || now - bmiss_probe_at >= 1200)) { bmiss_probe_at = now; send_bmiss_probe(); }\n'
    '  if (now - C.bmiss_at >= 5000) { lx_log(4, \"wifi: beacon miss and nothing received for 5 s: link lost\"); C.bmiss_at = 0; bmiss_probe_at = 0; teardown(1, 0); } }\n')
sub('  lx_cancel_delayed(&g_timer);\n  int scanning = g_scan_running || retry_at != 0, joining = g_connect_waits;\n',
    '  nw_awdl_reset();\n  lx_cancel_delayed(&g_timer);\n  int scanning = g_scan_running || retry_at != 0, joining = g_connect_waits;\n')$PY_TAIL"

# --- Compile ---
SOURCES=(
	src/nw_crypto src/nw_debug src/nw_mac80211 src/nw_mhi src/nw_net src/nw_pci
	src/nw_qrtr src/nw_qrtr_mhi src/nw_sta src/nw_wifi shim/src/lx_rt shim/src/mhi_hook
)
MHI=(init main pm boot)
QMI=(qmi_interface qmi_encdec)
DRIVER=(
	ce core dbring dp dp_htt dp_mon dp_peer dp_rx dp_tx fw hal htc mac mhi p2p pci peer qmi reg wmi
	wifi7/ce wifi7/core wifi7/dp wifi7/dp_mon wifi7/dp_rx wifi7/dp_tx wifi7/hal wifi7/hal_qcc2072
	wifi7/hal_qcn9274 wifi7/hal_rx wifi7/hal_tx wifi7/hal_wcn7850 wifi7/hw wifi7/mhi wifi7/pci wifi7/wmi
)

if [ "$(uname -s)" = Darwin ]; then
	CLANG_BIN=$(xcrun --sdk iphoneos --find clang)
	LD_BIN=$(xcrun --sdk iphoneos --find ld)
else
	CLANG_BIN=${CLANG_BIN:-clang}
	LD_BIN=${LD_BIN:-ld64}
fi
CINC=$("$CLANG_BIN" -print-resource-dir)/include
CC_ARGS=(
	"$CLANG_BIN" -target "${ARCH}-apple-ios16.5"
	-mkernel -mgeneral-regs-only -fno-builtin -fno-common -ffreestanding -fno-strict-aliasing -nostdinc
	-isystem "$W/shim/libc" -isystem "$CINC" -std=gnu11 -O2 -g0 -w -DCONFIG_ATH12K_DEBUG -include lx_pci.h
	"-I$W/shim/include" "-I$W/include" "-I$B/gen/pinned" "-I$W/src"
	"-I$B/gen/ath12k-src" "-I$B/gen/ath12k-src/wifi7"
)

rm -rf obj out
mkdir -p obj out
compile() {
	local src="$1" obj="$2"
	shift 2
	"${CC_ARGS[@]}" "$@" -c "$src" -o "$obj" 2> "$obj.err" || rm -f "$obj"
}
compile_awdl() {
	local src="$1" obj="$2"
	"$CLANG_BIN" -target "${ARCH}-apple-ios16.5" \
		-mkernel -mgeneral-regs-only -fno-builtin -fno-common -ffreestanding -fno-strict-aliasing -nostdinc \
		-isystem "$W/shim/libc" -isystem "$CINC" -std=gnu11 -O2 -g0 -w "-I$AWDL" \
		-c "$src" -o "$obj" 2> "$obj.err" || rm -f "$obj"
}
for f in "${SOURCES[@]}"; do
	src="$W/$f.c"
	[ -f "gen/$f.c" ] && src="gen/$f.c"
	compile "$src" "obj/$(basename "$f").o" "-I$B/gen/mhi-src" &
done
compile "$ROOT/tools/nw_awdl_haotian.c" "obj/nw_awdl_haotian.o" "-I$AWDL" &
for f in nw_awdl_proto nw_p2p_awdl; do
	compile_awdl "$AWDL/$f.c" "obj/$f.o" &
done
for f in "${MHI[@]}"; do compile "gen/mhi-src/$f.c" "obj/mhi_$f.o" "-I$B/gen/mhi-src" & done
for f in "${QMI[@]}"; do compile "$L/drivers/soc/qcom/$f.c" "obj/$f.o" & done
wait
for f in "${DRIVER[@]}"; do compile "gen/ath12k-src/$f.c" "obj/ath12k_${f//\//_}.o" & done
wait

bad=
for f in obj/*.err; do
	[ -s "$f" ] && [ ! -f "${f%.err}" ] && { echo "--- $(basename "$f" .o.err)"; grep -m6 -A3 "error:" "$f"; bad=1; }
done
[ -z "$bad" ] || exit 1

"$LD_BIN" -r -arch "$ARCH" obj/*.o -o out/all.o 2> out/ld.err || { cat out/ld.err; exit 1; }
KERNEL="haotian_wifi_note haotian_wifi_diag haotian_wifi_quiet_rddm haotian_wifi_shadow haotian_wifi_iova haotian_wifi_force_wake haotian_wifi_rddm_seen haotian_wifi_cbc_cold haotian_wifi_sol_crash haotian_wifi_coex haotian_wifi_vcmode haotian_wifi_credits haotian_wifi_cycle haotian_wifi_settle haotian_wifi_skip_nss haotian_wifi_skip_sta_ps haotian_wifi_idle_ps haotian_wifi_hw_mode haotian_wifi_sar haotian_wifi_passive haotian_wifi_nm_modem haotian_wifi_just_cycled haotian_wifi_features haotian_wifi_no_cbc haotian_wifi_qdss haotian_wifi_delay_us haotian_wifi_post_hot_rst haotian_wifi_htt_stats haotian_wifi_tx_pace_ms haotian_wifi_max_bw40 haotian_wifi_vdev_ac haotian_awdl_requested haotian_awdl_address haotian_awdl_services haotian_awdl_hostname haotian_awdl_dequeue haotian_awdl_input haotian_awdl_seen haotian_awdl_action haotian_awdl_sync haotian_awdl_now_us haotian_awdl_random haotian_awdl_take_diag_freq memcmp memcpy memmove memset strcmp strncmp strlen strnlen strchr strrchr strncpy strlcpy strlcat strtoul bzero snprintf vsnprintf __stack_chk_fail __stack_chk_guard"
nm -u -j out/all.o | sed 's/^_//' | sort -u > out/undefined.txt
missing=
while IFS= read -r s; do
	[ -n "$s" ] || continue
	case " $KERNEL " in *" $s "*) continue ;; esac
	echo "mk-ath12k-haotian.sh: nothing defines $s" >&2
	missing=1
done < out/undefined.txt
[ -z "$missing" ] || exit 1
printf '_nw_wifi_*\n_lx_stack_peak\n_lx_depth_peak\n' > out/exported.txt
"$LD_BIN" -r -arch "$ARCH" -exported_symbols_list out/exported.txt out/all.o -o "$OUT" 2> out/ld.err || { cat out/ld.err; exit 1; }
rm -f out/all.o
echo "mk-ath12k-haotian.sh: built $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes, arch=$ARCH)"
