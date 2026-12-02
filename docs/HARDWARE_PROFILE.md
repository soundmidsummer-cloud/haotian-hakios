# 硬件档案 — Xiaomi 15 Pro (haotian)

采集时间：2026-12-02 10:31–10:41 GMT+8
采集方式：ADB（序列号 `c6968f99`，KSU root）、`/proc/bootconfig`、`/sys/firmware/fdt`、`dmesg`、`getevent`
证据编号与原始命令见 [EVIDENCE.md](EVIDENCE.md)。**本文件中没有一个数值是推测的**；无法实证的项目标为「待验证」。

## 1. 设备身份

| 项 | 值 | 来源 |
|---|---|---|
| 型号 | `2410DPN6CC` | `ro.product.model` |
| 设备代号 | `haotian` | `ro.product.device` |
| 产品名 | `haotian` | `ro.product.name` |
| 构建指纹 | `Xiaomi/haotian/haotian:17/CP2A.260605.016/OS4.0.4.0.XOBCNXM:user/release-keys` | `ro.build.fingerprint` |
| Android | 17（SDK 37） | `ro.build.version.*` |
| 设备树 model | `Qualcomm Technologies, Inc. Haotian based on SM8750` | FDT `/` model |
| board-id / msm-id | `0x40008` / `0x100026a,0x20000,…` | FDT `/` |
| 内核 | `6.6.118-android15-8-gf72a02f47f4b-abogki551678766-4k` | `uname -r` |
| Root | KernelSU（`/data/adb/ksu`、`ksud`，9 组 `ksu_backup_*`） | `ls /data/adb` |

## 2. 启动状态（关键前提）

| 项 | 值 | 判读 |
|---|---|---|
| `androidboot.verifiedbootstate` | **`orange`** | **Bootloader 已解锁**。`/proc/bootconfig` 是内核提供的，无法被应用层伪装 |
| `ro.boot.verifiedbootstate` | `green` | 被 tricky_store / PIF **伪装**，与内核值相反，不可信 |
| `ro.boot.flash.locked` | `1` | 同上，伪装值，不可信 |
| `ro.boot.veritymode` | `enforcing` | dm-verity 对 stock 分区仍启用 |
| 当前槽位 | `_a` | `ro.boot.slot_suffix` |

> 结论：`fastboot boot` 这条「只从 RAM 运行、不写存储」的路径**可用**。这也是本项目采用的唯一启动方式。

## 3. SoC 与 CPU

| 项 | 值 |
|---|---|
| SoC | Qualcomm SM8750（Snapdragon 8 Elite），`ro.soc.model=SM8750` |
| 板级平台 | `sun`（`ro.board.platform`） |
| 核心数 | 8 |
| 集群 0 | `cpu@0..500`，MPIDR `0x000`–`0x500`，`capacity-dmips-mhz = 1792`（6 核，Oryon-M） |
| 集群 1 | `cpu@10000`、`cpu@10100`，MPIDR `0x10000`/`0x10100`，`capacity-dmips-mhz = 1894`（2 核，Oryon-L 超大核） |
| PSCI | `arm,psci-1.0`，`method = "smc"` |

**陷阱**：MPIDR 的第二亲和域编号。`core-shift = 8` 只能寻址 0–5 号核；两个超大核在 `Aff2 = 1`，需要 loader 的单移位核心模型扩展后才能启用 SMP。这与小米 15（dada）移植记录的约束完全一致。

## 4. 内存

| 项 | 值 |
|---|---|
| `MemTotal` | 15,476,196 kB ≈ 14.76 GiB（16 GB 规格，扣除保留区） |
| `ddr_size` | `0x10`（16 GB） |
| DRAM 起始 | `0x80000000` |
| 主要块 | `0x880000000`/`0x2F6FD000`、`0x8C0000000`/`0x140000000`、`0xA00000000`/`0x200000000` |
| userdata | 385,244,696,576 B ≈ 359 GiB（512 GB 规格） |

## 5. 中断 / 定时器

| 项 | 地址 | 说明 |
|---|---|---|
| GICv3 distributor | `0x16000000`，size `0x10000` | `interrupt-controller@16000000` |
| GICv3 redistributor | `0x16080000`，size `0x200000` | `#redistributor-regions = 1` |
| redistributor 间距 | `0x40000`（256 KB） | 8 核 × 0x40000 = 0x200000 |
| 系统定时器 | `0x16800000`，size `0x1000` | `timer@16800000` |
| 定时器频率 | `0x124F800` = **19.2 MHz** | `clock-frequency` |

## 6. 显示

| 项 | 值 |
|---|---|
| 面板节点 | `qcom,mdss_dsi_o2_42_02_0a_dsc_cmd`（**不是** nt37801） |
| 绑定证据 | `/proc/cmdline`: `msm_drm.dsi_display0=qcom,mdss_dsi_o2_42_02_0a_dsc_cmd` |
| 面板 ID | `AV154BK03TBJ9`（`msm_drm.panel_cell_id`），build `Pc6` |
| 分辨率 | **1440 × 3200** |
| 运行时证据 | `dmesg`: `hactive=1440, vactive=3200, fps=120, clk_rate=1286000000` |
| 物理尺寸 | 70.1 × 155.8 mm（6.73"，522 ppi） |
| 色深 | 30 bpp，DSC 命令模式 |
| 背光 | DCS，`15`..`0x3fff`，初始 `614`，2 字节 MSB-first |
| MDSS MDP | `0xae00000` |
| DSI0 控制器 | `0xae94000` |
| Framebuffer 候选 | `/reserved-memory/splash_region` = `0xFC800000`，size `0x2B00000`（**待 loader 实测确认**） |

Android 用户态上报 `1080x2400`，那是**缩放后的逻辑分辨率**（`wm size`），不是面板原生分辨率。

## 7. 存储 / USB / 外设

| 块 | 地址 |
|---|---|
| UFS host | `0x1d84000`（`ufshc@1d84000`，reg `ufs_mem`） |
| UFS PHY | `0x1d80000` |
| USB (SSUSB) | `0xa600000` |
| UART7 | `0xa9c000`（Qualcomm GENI/QUP，**不是 PL011**，所以内核串口日志需走 loader 的 `xl log`） |
| TLMM (GPIO) | `0x7760000` |
| SPMI arbiter | core `0xc400000`，cnfg `0xc42d000`，obsrvr `0xc440000`，chnls `0xc500000` |
| Apps SMMU | `0x15000000` |
| TSENS | `0xc228000`、`0xc229000`、`0xc22a000`、`0xc22b000` |
| GCC | `0x100000` |
| DISPCC | `0xaf00000` |

## 8. GPU

| 项 | 值 |
|---|---|
| 型号 | Adreno 830 |
| `kgsl-3d0` | `0x3d00000`，size `0x40000`；第二段 `0x3d50000`/`0x10000` |
| KGSL SMMU | `0x3da0000`，size `0x40000` |
| GPU microcode 保留区 | `0x9B09A000` |
| OpenGL ES | `196610` = 3.2 |
| 状态 | **未移植**。内核侧 `adreno { }` 段尚缺 `gmu`/`pdc`（设备树不含），见 PORT_STATUS |

## 9. 触控

`getevent -pl`：设备名 `Xiaomi_Touch_Input_0`，`ABS_MT_SLOT` 0..9（10 点），`ABS_MT_TOUCH_MAJOR` 0..255。
具体控制器型号与 I²C/SPI 地址**未确认**（设备树中的 `touch { }` 段需补全），列为待验证。

## 10. 输入设备（真机可见）

```
sun-mtp-snd-card Button Jack      -- 耳机按键
sun-mtp-snd-card Headset Jack
Xiaomi_Touch_Input_0              -- 触摸
```

按键：电源键在 PMK8550 `pon`（`0x013`），音量上在 PM8550 `GPIO6`（`0x18d`）。
