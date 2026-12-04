# archived-experiments/ — 已结案实验补丁归档

本目录下的补丁记录早期真机探索阶段的实验代码，**不参与主线构建**（`scripts/apply-patches.sh` 仅读取顶层 `patches/*.patch`）。

| 文件 | 对应证据 | 归档原因（详见 `DECISIONS.md`） |
|---|---|---|
| `opencore-0003-24bpp-framebuffer.patch` | H-44, H-45 | 24bpp 假设已在真机证伪（H-45/H-77 实测面板 GOP 为 `1440x3200` 32bpp）；且与 `OpenDuet.c` 后续改动存在行号冲突 |
| `opencore-0004-opendu-usb-driver.patch` | H-50..H-64 | 实证了 DWC3 寄存器存活与软复位，但 H-64 查明 SM8750 USB2 数据线经 PMIH010x 内部 SPMI `eusb2-repeater@fd00` 中继，在极简 `OpenDuet` 中重做 SPMI + eUSB2 + QMP PHY 全栈性价比极低，故暂停裸机 USB 路线，改走 `OpenLaunchd` 2x 大字号屏幕 Shell |
