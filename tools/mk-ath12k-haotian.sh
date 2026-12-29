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

# 1. Smaller RX rings for lowdma window + RX refill shortfall tracking (refill_pending)
edit ath12k-src/dp.h "$PY_HEAD
sub('#define DP_RXDMA_BUF_RING_SIZE\t\t4096', '#define DP_RXDMA_BUF_RING_SIZE\t\t512')
sub('#define DP_RX_MAC_BUF_RING_SIZE\t\t2048', '#define DP_RX_MAC_BUF_RING_SIZE\t\t128')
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
    'g_vif->bss_conf.txpower = ch->max_power > 14 ? 14 : ch->max_power;')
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
sub('\tcmd->notify_scan_events = cpu_to_le32(arg->notify_scan_events);\n',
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
for f in "${SOURCES[@]}"; do
	src="$W/$f.c"
	[ -f "gen/$f.c" ] && src="gen/$f.c"
	compile "$src" "obj/$(basename "$f").o" "-I$B/gen/mhi-src" &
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
KERNEL="haotian_wifi_note haotian_wifi_diag haotian_wifi_quiet_rddm haotian_wifi_shadow haotian_wifi_iova haotian_wifi_force_wake haotian_wifi_rddm_seen haotian_wifi_cbc_cold haotian_wifi_sol_crash haotian_wifi_coex haotian_wifi_vcmode haotian_wifi_credits haotian_wifi_cycle haotian_wifi_settle haotian_wifi_skip_nss haotian_wifi_skip_sta_ps haotian_wifi_idle_ps haotian_wifi_hw_mode haotian_wifi_sar haotian_wifi_passive haotian_wifi_nm_modem haotian_wifi_just_cycled haotian_wifi_features haotian_wifi_no_cbc haotian_wifi_qdss haotian_wifi_delay_us haotian_wifi_post_hot_rst haotian_wifi_htt_stats haotian_wifi_tx_pace_ms haotian_wifi_max_bw40 haotian_wifi_vdev_ac memcmp memcpy memmove memset strcmp strncmp strlen strnlen strchr strrchr strncpy strlcpy strlcat strtoul bzero snprintf vsnprintf __stack_chk_fail __stack_chk_guard"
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
