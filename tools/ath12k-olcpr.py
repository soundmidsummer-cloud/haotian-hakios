#!/usr/bin/env python3
"""Patch Linux ath12k qmi.h / qmi.c to decode OL CPR TLV 0x22 for WCN7861 (Peach v2).
Called by tools/mk-ath12k-haotian.sh; every mark must match exactly once.
"""
import sys


def edit(p, subs):
    s = open(p, encoding='utf-8').read()
    for old, new in subs:
        assert s.count(old) == 1, "%s: mark found %d times: %r" % (p, s.count(old), old[:60])
        s = s.replace(old, new)
    open(p, 'w', encoding='utf-8', newline='\n').write(s)


edit(sys.argv[1], [
    ('struct qmi_wlanfw_cap_resp_msg_v01 {\n',
     'struct nw_pmu_param {\n\tu8 pin_name[32];\n\tu32 wake_volt_valid;\n\tu32 wake_volt;\n'
     '\tu32 sleep_volt_valid;\n\tu32 sleep_volt;\n};\n\n'
     'struct nw_pmu_cfg {\n\tu32 pmu_param_len;\n\tstruct nw_pmu_param pmu_param[16];\n};\n\n'
     'struct qmi_wlanfw_cap_resp_msg_v01 {\n'),
    ('\tstruct qmi_wlanfw_dev_mem_info_s_v01 dev_mem[ATH12K_QMI_WLFW_MAX_DEV_MEM_NUM_V01];\n};\n',
     '\tstruct qmi_wlanfw_dev_mem_info_s_v01 dev_mem[ATH12K_QMI_WLFW_MAX_DEV_MEM_NUM_V01];\n'
     '\tu8 ol_cpr_cfg_valid;\t/* tools/ath12k-olcpr.py */\n\tstruct nw_pmu_cfg ol_cpr_cfg;\n};\n'),
])


def u32(field, struct='nw_pmu_param'):
    return ('\t{ .data_type = QMI_UNSIGNED_4_BYTE, .elem_len = 1, .elem_size = sizeof(u32), .array_type = NO_ARRAY,\n'
            '\t  .tlv_type = 0, .offset = offsetof(struct %s, %s) },\n' % (struct, field))


eis = ('/* Firmware OL CPR table (tools/ath12k-olcpr.py) */\n'
       'static const struct qmi_elem_info nw_pmu_param_ei[] = {\n'
       '\t{ .data_type = QMI_UNSIGNED_1_BYTE, .elem_len = 32, .elem_size = sizeof(u8), .array_type = STATIC_ARRAY,\n'
       '\t  .tlv_type = 0, .offset = offsetof(struct nw_pmu_param, pin_name) },\n'
       + u32('wake_volt_valid') + u32('wake_volt') + u32('sleep_volt_valid') + u32('sleep_volt') +
       '\t{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },\n};\n\n'
       'static const struct qmi_elem_info nw_pmu_cfg_ei[] = {\n'
       '\t{ .data_type = QMI_DATA_LEN, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,\n'
       '\t  .tlv_type = 0, .offset = offsetof(struct nw_pmu_cfg, pmu_param_len) },\n'
       '\t{ .data_type = QMI_STRUCT, .elem_len = 16, .elem_size = sizeof(struct nw_pmu_param),\n'
       '\t  .array_type = VAR_LEN_ARRAY, .tlv_type = 0, .offset = offsetof(struct nw_pmu_cfg, pmu_param),\n'
       '\t  .ei_array = nw_pmu_param_ei },\n'
       '\t{ .data_type = QMI_EOTI, .array_type = NO_ARRAY, .tlv_type = QMI_COMMON_TLV_TYPE },\n};\n\n')

edit(sys.argv[2], [
    ('static const struct qmi_elem_info qmi_wlanfw_cap_resp_msg_v01_ei[] = {\n',
     eis + 'static const struct qmi_elem_info qmi_wlanfw_cap_resp_msg_v01_ei[] = {\n'),
    ('\t\t.offset\t\t= offsetof(struct qmi_wlanfw_cap_resp_msg_v01, dev_mem),\n'
     '\t\t.ei_array\t= qmi_wlanfw_dev_mem_info_s_v01_ei,\n\t},\n',
     '\t\t.offset\t\t= offsetof(struct qmi_wlanfw_cap_resp_msg_v01, dev_mem),\n'
     '\t\t.ei_array\t= qmi_wlanfw_dev_mem_info_s_v01_ei,\n\t},\n'
     '\t{ .data_type = QMI_OPT_FLAG, .elem_len = 1, .elem_size = sizeof(u8), .array_type = NO_ARRAY,\n'
     '\t  .tlv_type = 0x22, .offset = offsetof(struct qmi_wlanfw_cap_resp_msg_v01, ol_cpr_cfg_valid) },\n'
     '\t{ .data_type = QMI_STRUCT, .elem_len = 1, .elem_size = sizeof(struct nw_pmu_cfg), .array_type = NO_ARRAY,\n'
     '\t  .tlv_type = 0x22, .offset = offsetof(struct qmi_wlanfw_cap_resp_msg_v01, ol_cpr_cfg),\n'
     '\t  .ei_array = nw_pmu_cfg_ei },\n'),
    ('\tif (resp.dev_mem_info_valid) {\n\t\tfor (i = 0; i < ATH12K_QMI_WLFW_MAX_DEV_MEM_NUM_V01; i++) {\n',
     '\tif (!resp.ol_cpr_cfg_valid)\n'
     '\t\tath12k_info(ab, "ol cpr: none in the capabilities\\n");\n'
     '\tfor (i = 0; resp.ol_cpr_cfg_valid && i < resp.ol_cpr_cfg.pmu_param_len && i < 16; i++) {\n'
     '\t\tstruct nw_pmu_param *pp = &resp.ol_cpr_cfg.pmu_param[i];\n\n'
     '\t\tath12k_info(ab, "ol cpr: %.32s wake %u sleep %u\\n", pp->pin_name,\n'
     '\t\t\t    pp->wake_volt_valid ? pp->wake_volt : 0, pp->sleep_volt_valid ? pp->sleep_volt : 0);\n'
     '\t}\n\n'
     '\tif (resp.dev_mem_info_valid) {\n\t\tfor (i = 0; i < ATH12K_QMI_WLFW_MAX_DEV_MEM_NUM_V01; i++) {\n'),
])
