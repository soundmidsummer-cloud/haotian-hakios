#!/usr/bin/env python3
"""Patch Linux ath12k qmi.c for WCN7861 (Peach v2) cold-boot calibration (CBC).
Called by tools/mk-ath12k-haotian.sh; every mark must match exactly once.
"""
import sys

p = sys.argv[1]
s = open(p, encoding='utf-8').read()


def sub(old, new):
    global s
    assert s.count(old) == 1, "%s: mark found %d times: %r" % (p, s.count(old), old[:60])
    s = s.replace(old, new)


sub('#include "qmi.h"\n', '#include "qmi.h"\n#include "hif.h"\t/* tools/ath12k-cbc.py */\n#include "pci.h"\n')

code = r'''
/* Cold-boot calibration for WCN7861 Peach v2 (tools/ath12k-cbc.py) */
#define NW_QMI_CAL_REPORT_REQ			0x0026
#define NW_QMI_CAL_REPORT_REQ_MAX_LEN		43
#define NW_QMI_CAL_DONE_IND			0x003E
#define NW_FIRMWARE_MODE_CALIBRATION		7
#define NW_CBC_TIMEOUT_MS			15000

struct nw_cal_report_req {
	u32 meta_data_len;
	u32 meta_data[5];
	u8 cal_file_download_size_valid;
	u64 cal_file_download_size;
};

struct nw_cal_report_resp {
	struct qmi_response_type_v01 resp;
};

struct nw_cal_done_ind {
	char placeholder;
};

static const struct qmi_elem_info nw_cal_report_req_ei[] = {
	{ .data_type = QMI_DATA_LEN, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x01, .offset = offsetof(struct nw_cal_report_req, meta_data_len) },
	{ .data_type = QMI_SIGNED_4_BYTE_ENUM, .elem_len = 5, .elem_size = sizeof(u32), .array_type = VAR_LEN_ARRAY,
	  .tlv_type = 0x01, .offset = offsetof(struct nw_cal_report_req, meta_data) },
	{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x12, .offset = offsetof(struct nw_cal_report_req, cal_file_download_size_valid) },
	{ .data_type = QMI_UNSIGNED_8_BYTE, .elem_len = 1, .elem_size = sizeof(u64), .array_type = NO_ARRAY,
	  .tlv_type = 0x12, .offset = offsetof(struct nw_cal_report_req, cal_file_download_size) },
	{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },
};

static const struct qmi_elem_info nw_cal_report_resp_ei[] = {
	{ .data_type = QMI_STRUCT, .elem_len = 1, .elem_size = sizeof(struct qmi_response_type_v01),
	  .array_type = NO_ARRAY, .tlv_type = 0x02, .offset = offsetof(struct nw_cal_report_resp, resp),
	  .ei_array = qmi_response_type_v01_ei },
	{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },
};

static const struct qmi_elem_info nw_cal_done_ind_ei[] = {
	{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },
};

static struct completion nw_cbc_done;
static bool nw_cbc_tried;

static void nw_cal_done_ind_cb(struct qmi_handle *qmi_hdl, struct sockaddr_qrtr *sq,
			       struct qmi_txn *txn, const void *data)
{
	complete(&nw_cbc_done);
}

static int nw_qmi_cal_report_send(struct ath12k_base *ab)
{
	struct nw_cal_report_req req = {};
	struct nw_cal_report_resp resp = {};
	struct qmi_txn txn;
	int ret;

	req.cal_file_download_size_valid = 1;
	req.cal_file_download_size = 0;
	ret = qmi_txn_init(&ab->qmi.handle, &txn, nw_cal_report_resp_ei, &resp);
	if (ret < 0)
		return ret;
	ret = qmi_send_request(&ab->qmi.handle, NULL, &txn, NW_QMI_CAL_REPORT_REQ, NW_QMI_CAL_REPORT_REQ_MAX_LEN,
			       nw_cal_report_req_ei, &req);
	if (ret < 0) {
		qmi_txn_cancel(&txn);
		return ret;
	}
	ret = qmi_txn_wait(&txn, msecs_to_jiffies(ATH12K_QMI_WLANFW_TIMEOUT_MS));
	if (ret < 0)
		return ret;
	if (resp.resp.result != QMI_RESULT_SUCCESS_V01)
		return -resp.resp.error ? -resp.resp.error : -EINVAL;
	return 0;
}

static int ath12k_qmi_wlanfw_mode_send(struct ath12k_base *ab, u32 mode);

static bool nw_cbc(struct ath12k_base *ab)
{
	unsigned long left;
	u64 t0;
	int ret;

	nw_cbc_tried = true;
	init_completion(&nw_cbc_done);
	ret = nw_qmi_cal_report_send(ab);
	if (ret)
		ath12k_warn(ab, "cbc: cal report: %d (going on)\n", ret);
	ret = ath12k_qmi_wlanfw_mode_send(ab, NW_FIRMWARE_MODE_CALIBRATION);
	if (ret < 0) {
		ath12k_warn(ab, "cbc: calibration mode refused: %d: mission mode without it\n", ret);
		return false;
	}
	t0 = lx_now_ms();
	ath12k_info(ab, "cbc: the firmware calibrates\n");
	left = wait_for_completion_timeout(&nw_cbc_done, msecs_to_jiffies(NW_CBC_TIMEOUT_MS));
	ath12k_info(ab, "cbc: calibration %s after %llu ms\n", left ? "DONE" : "TIMED OUT", lx_now_ms() - t0);
	{ extern volatile int nw_trace; extern int haotian_wifi_cbc_cold(void); if (haotian_wifi_cbc_cold()) nw_trace = 1; }
	ret = ath12k_qmi_wlanfw_mode_send(ab, ATH12K_FIRMWARE_MODE_OFF);
	if (ret < 0)
		ath12k_warn(ab, "cbc: mode off: %d\n", ret);
	if (left)
		ab->qmi.cal_done = 1;
	ath12k_info(ab, "cbc: power-cycling device (cal_done %u)\n", ab->qmi.cal_done);
	set_bit(ATH12K_PCI_FLAG_INIT_DONE, &ath12k_pci_priv(ab)->flags);
	{
		extern int haotian_wifi_cbc_cold(void);
		extern void haotian_wifi_cycle(void);

		if (haotian_wifi_cbc_cold() == 4) {
			extern int haotian_wifi_rddm_seen(u64);
			u64 from = lx_now_ms();
			int waited = 0;

			while (!haotian_wifi_rddm_seen(from) && waited < 10000) {
				msleep(100);
				waited += 100;
			}
			msleep(2000);
			haotian_wifi_cycle();
		}
		{ extern volatile int nw_quiet; if (haotian_wifi_cbc_cold()) nw_quiet = 1; }
		if (haotian_wifi_cbc_cold() == 3) {
			msleep(3000);
			haotian_wifi_cycle();
		}
		if (haotian_wifi_cbc_cold() == 1) {
			haotian_wifi_cycle();
			ath12k_pci_priv(ab)->register_window = 0;
		}
		if (haotian_wifi_cbc_cold() >= 3) {
			extern void haotian_wifi_note(const char *);
			haotian_wifi_note("cbc: cold cycle settle 1.5s");
			msleep(1500);
			ath12k_pci_priv(ab)->register_window = 0;
		}
	}
	ath12k_hif_power_down(ab, false);
	{ extern volatile int nw_quiet; nw_quiet = 0; }
	{
		extern int haotian_wifi_cbc_cold(void);
		extern void haotian_wifi_cycle(void);

		if (haotian_wifi_cbc_cold() == 2) {
			msleep(200);
			haotian_wifi_cycle();
		}
	}
	msleep(100);
	ret = ath12k_hif_power_up(ab);
	if (ret)
		ath12k_err(ab, "cbc: power up: %d\n", ret);
	return true;
}
'''

sub('static const struct qmi_msg_handler ath12k_qmi_msg_handlers[] = {\n',
    code.lstrip('\n') + '\nstatic const struct qmi_msg_handler ath12k_qmi_msg_handlers[] = {\n')

sub('\t\t\tclear_bit(ATH12K_FLAG_CRASH_FLUSH,\n\t\t\t\t  &ab->dev_flags);\n\t\t\tret = ath12k_core_qmi_firmware_ready(ab);\n',
    '\t\t\tclear_bit(ATH12K_FLAG_CRASH_FLUSH,\n\t\t\t\t  &ab->dev_flags);\n'
    '\t\t\tif (!nw_cbc_tried && !ab->qmi.cal_done && nw_cbc(ab))\n\t\t\t\tbreak;\n'
    '\t\t\tret = ath12k_core_qmi_firmware_ready(ab);\n')

sub('\t/* end of list */\n\t{},\n};\n\nstatic int ath12k_qmi_ops_new_server(',
    '\t{\n\t\t.type = QMI_INDICATION,\n\t\t.msg_id = NW_QMI_CAL_DONE_IND,\n\t\t.ei = nw_cal_done_ind_ei,\n'
    '\t\t.decoded_size = sizeof(struct nw_cal_done_ind),\n\t\t.fn = nw_cal_done_ind_cb,\n\t},\n'
    '\t/* end of list */\n\t{},\n};\n\nstatic int ath12k_qmi_ops_new_server(')

open(p, 'w', encoding='utf-8', newline='\n').write(s)
