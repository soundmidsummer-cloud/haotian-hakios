#!/usr/bin/env python3
"""Patch Linux ath12k qmi.c to download qdss_trace_config.cfg after AUX ucode for WCN7861 (Peach v2).
Called by tools/mk-ath12k-haotian.sh; every mark must match exactly once.
"""
import sys

p = sys.argv[1]
s = open(p, encoding='utf-8').read()


def sub(old, new):
    global s
    assert s.count(old) == 1, "%s: mark found %d times: %r" % (p, s.count(old), old[:60])
    s = s.replace(old, new)


code = r'''
/* QDSS trace configuration download (tools/ath12k-qdss.py): Peach v2 waits for it after M3 + AUX. */
#define NW_QMI_QDSS_CFG_DOWNLOAD_REQ		0x0044
#define NW_QMI_QDSS_CFG_DOWNLOAD_REQ_MAX_LEN	6167
#define NW_QMI_QDSS_CFG_PIECE			6144

struct nw_qdss_cfg_req {
	u8 total_size_valid;
	u32 total_size;
	u8 seg_id_valid;
	u32 seg_id;
	u8 data_valid;
	u32 data_len;
	u8 data[NW_QMI_QDSS_CFG_PIECE];
	u8 end_valid;
	u8 end;
};

struct nw_qdss_cfg_resp {
	struct qmi_response_type_v01 resp;
};

static const struct qmi_elem_info nw_qdss_cfg_req_ei[] = {
	{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x10, .offset = offsetof(struct nw_qdss_cfg_req, total_size_valid) },
	{ .data_type = QMI_UNSIGNED_4_BYTE, .elem_len = 1, .elem_size = sizeof(u32), .array_type = NO_ARRAY,
	  .tlv_type = 0x10, .offset = offsetof(struct nw_qdss_cfg_req, total_size) },
	{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x11, .offset = offsetof(struct nw_qdss_cfg_req, seg_id_valid) },
	{ .data_type = QMI_UNSIGNED_4_BYTE, .elem_len = 1, .elem_size = sizeof(u32), .array_type = NO_ARRAY,
	  .tlv_type = 0x11, .offset = offsetof(struct nw_qdss_cfg_req, seg_id) },
	{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x12, .offset = offsetof(struct nw_qdss_cfg_req, data_valid) },
	{ .data_type = QMI_DATA_LEN, .elem_len = 1, .elem_size = sizeof(u16), .array_type = NO_ARRAY,
	  .tlv_type = 0x12, .offset = offsetof(struct nw_qdss_cfg_req, data_len) },
	{ .data_type = QMI_UNSIGNED_1_BYTE, .elem_len = NW_QMI_QDSS_CFG_PIECE, .elem_size = sizeof(u8),
	  .array_type = VAR_LEN_ARRAY, .tlv_type = 0x12, .offset = offsetof(struct nw_qdss_cfg_req, data) },
	{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x13, .offset = offsetof(struct nw_qdss_cfg_req, end_valid) },
	{ .data_type = QMI_UNSIGNED_1_BYTE, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,
	  .tlv_type = 0x13, .offset = offsetof(struct nw_qdss_cfg_req, end) },
	{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },
};

static const struct qmi_elem_info nw_qdss_cfg_resp_ei[] = {
	{ .data_type = QMI_STRUCT, .elem_len = 1, .elem_size = sizeof(struct qmi_response_type_v01),
	  .array_type = NO_ARRAY, .tlv_type = 0x02, .offset = offsetof(struct nw_qdss_cfg_resp, resp),
	  .ei_array = qmi_response_type_v01_ei },
	{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },
};

static int nw_qmi_qdss_cfg_send(struct ath12k_base *ab)
{
	extern int haotian_wifi_qdss(void);
	static const char qdss_etb_lp[] =
		"seq_start;\nseq_type:mem_req;\nsink:etb_lp,0x1,0x1000;\nsw_pwr_mask:0x35;\nseq_end;\n";
	int mode = haotian_wifi_qdss();
	const struct firmware *fw = NULL;
	struct nw_qdss_cfg_req *req;
	struct nw_qdss_cfg_resp resp;
	struct qmi_txn txn;
	const u8 *at;
	size_t total, left;
	u32 piece = 0;
	int ret = 0;

	if (mode == 2) {
		ath12k_info(ab, "qmi qdss: skipped by wifi_qdss=2\n");
		return 0;
	}
	if (mode == 1) {
		fw = ath12k_core_firmware_request(ab, "qdss_trace_config.cfg");
		if (IS_ERR(fw)) {
			ath12k_warn(ab, "qmi qdss: no trace configuration: %ld (falling back to etb_lp)\n", PTR_ERR(fw));
			fw = NULL;
		}
	}
	if (fw) {
		at = fw->data;
		total = fw->size;
	} else {
		/* Built-in amss20.bin safe QDSS config: sink:etb_lp keeps WCSS_DBG (0xe1001000) powered on BW switch */
		at = (const u8 *)qdss_etb_lp;
		total = sizeof(qdss_etb_lp);
	}
	left = total;
	req = kzalloc(sizeof(*req), GFP_KERNEL);
	if (!req) {
		if (fw)
			release_firmware(fw);
		return -ENOMEM;
	}
	while (left) {
		memset(req, 0, sizeof(*req));
		memset(&resp, 0, sizeof(resp));
		req->total_size_valid = 1;
		req->total_size = left;
		req->seg_id_valid = 1;
		req->seg_id = piece;
		req->data_valid = 1;
		req->end_valid = 1;
		if (left > NW_QMI_QDSS_CFG_PIECE) {
			req->data_len = NW_QMI_QDSS_CFG_PIECE;
		} else {
			req->data_len = left;
			req->end = 1;
		}
		memcpy(req->data, at, req->data_len);
		ret = qmi_txn_init(&ab->qmi.handle, &txn, nw_qdss_cfg_resp_ei, &resp);
		if (ret < 0)
			break;
		ret = qmi_send_request(&ab->qmi.handle, NULL, &txn, NW_QMI_QDSS_CFG_DOWNLOAD_REQ,
				       NW_QMI_QDSS_CFG_DOWNLOAD_REQ_MAX_LEN, nw_qdss_cfg_req_ei, req);
		if (ret < 0) {
			qmi_txn_cancel(&txn);
			break;
		}
		ret = qmi_txn_wait(&txn, msecs_to_jiffies(ATH12K_QMI_WLANFW_TIMEOUT_MS));
		if (ret < 0)
			break;
		if (resp.resp.result != QMI_RESULT_SUCCESS_V01) {
			ret = -EINVAL;
			break;
		}
		ret = 0;
		at += req->data_len;
		left -= req->data_len;
		piece++;
	}
	if (!ret)
		ath12k_info(ab, "qmi qdss: trace configuration sent (%s, %zu bytes in %u pieces)\n",
			    fw ? "file" : "etb_lp", total, piece);
	kfree(req);
	if (fw)
		release_firmware(fw);
	return ret;
}
'''

sub('/* clang stack usage explodes if this is inlined */\nstatic noinline_for_stack\nint ath12k_qmi_event_load_bdf(',
    code.lstrip('\n') + '\n/* clang stack usage explodes if this is inlined */\nstatic noinline_for_stack\nint ath12k_qmi_event_load_bdf(')

i = s.index('int ath12k_qmi_event_load_bdf(')
j = s.index('\n\treturn ret;\n}\n', i)
s = s[:j] + ('\n\n\t/* Send QDSS trace config after AUX (non-fatal) */\n'
             '\tif (nw_qmi_qdss_cfg_send(ab))\n\t\tath12k_warn(ab, "qmi qdss: trace configuration not sent\\n");\n'
             '\tret = 0;') + s[j:]

open(p, 'w', encoding='utf-8', newline='\n').write(s)
