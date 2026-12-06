# DECISIONS — 架构决策、路线取舍与已排除方案记录

> 记录每一次关键架构判断的证据与原因，防止后续研发重复踩入已证伪或低性价比的死胡同。

## D-01 · 坚守 `hakios-xnu-kernel@common` + `xnu-opencore` 核心主线，不回退旧血缘

- **背景**：旧血缘（基于 K90 分支的 `haotian-port`）虽已在本机跑通桌面（H-83..H-85），但其代码结构与上游当前主线 `common` 无共同祖先，机型常量硬编码在源码内，无法随上游演进。
- **决策**：严格以 `oosexgang/hakios-xnu-kernel@common`（纯数据驱动 `board.dts` + `soc.dtsi` + 主机 `workbench` 硬件模型测试）和 `oosexgang/xnu-opencore` 为唯一开发主线；参考仓（`dada`、`k90`、`dodge`）仅作为协议与寄存器序列来源，所有迁入驱动必须按 `writing-a-driver.md` 数据化并补齐主机测试。

## D-02 · 叫停 `OpenDuet` 裸机 DWC3 USB 设备栈研发（归档 H-50..H-64）

- **背景**：H-50..H-64 曾尝试在 `OpenDuet` 中手写 DWC3 设备驱动以支持 `fastboot get_staged` 取日志；真机实证 DWC3 控制器存活（H-55），但 USB2 信号经 PMIC `pmih010x@7/eusb2-repeater@fd00`（SPMI 总线）中继，ABL 跳转前已关闭中继器（H-64）。
- **决策**：立即停止在 `OpenDuet` 内重写 SPMI + PMIC eUSB2 repeater + M31 PHY + QMP Combo PHY + DWC3 全栈，原实验补丁归档至 `patches/archived-experiments/opencore-0004-opendu-usb-driver.patch`。
- **替代路径**：短期采用 `OpenDuet` 全 ASCII 屏幕输出 + XNU `console_scale=2`（16×32 大字体）+ `OpenLaunchd` `startup.sh` 自动诊断脚本；中后期若需高频驻留 USB 通道，评估在本地（不入公开库）使用 `iola1999/hackios-mu-silicium` (`PakalaPkg`) 加载手机自身 `uefi.img` 的原厂 USB DXE。

## D-03 · 已证伪方案归档：面板并非 24bpp RGB888

- **背景**：H-44 曾根据缩放分辨率推算面板为 24bpp，H-45/H-77 真机实测 24bpp 全黑、而 `1440×3200 / stride 1440 / 32bpp` @ `0xFC800000` 显示规整文字。
- **决策**：`opencore-0003-24bpp-framebuffer.patch` 归档至 `patches/archived-experiments/`，并在 `Include/Devices.json` 中固化 `haotian` 原生 `1440×3200` 32bpp，彻底防止 `opencore build` 读取 Android `wm size` (`1080×2400`) 覆盖配置（H-43/H-77）。

## D-04 · 解耦 `B5`：先以开源 `OpenLaunchd` PID 1 Shell 完成全部内核与驱动真机验收

- **背景**：此前误将 H-41 QEMU 的 `exec /sbin/launchd failed, errno 13 (EACCES)` 当作“缺少未公开 `darwin-renoir` 与 Apple IPSW（B5）”的必然结果。
- **根因与决策**：2026-12-03 审计查明 `errno 13` 实为 Windows NTFS 上 `Path.chmod(0o755)` 无效、导致 `mkapfs.py` 将 `/sbin/launchd` 以 `0100666` 写入 `root.img`（H-90）。通过 `patches/opencore-0004` 传入显式 `0100755` manifest 后，同一颗内核在无任何 Apple 文件条件下已于 QEMU 顺利进入 `OpenLaunchd` `#` Shell。因此前中期全部内核子系统与外设驱动均在开源 `OpenLaunchd` 下完成真机闭环验证，与商业用户态（B5）彻底解耦。

## D-05 · 首启强制 `rtc=0` 隔离未验证的 SPMI v7 仲裁器

- **依据**：`drivers/board/rtc.c` 是唯一在 `features = <>` 为空时仍默认开机执行 SPMI 读取的驱动，而 `drivers/board/spmi.h` 明确声明 v7/v8 偏移尚未在任何真机验证（H-87）。
- **决策**：Phase 1 默认 `boot-args` 加入 `rtc=0`，确保首次真机进入 `OpenLaunchd` Shell 零外设总线访问；进入 Phase 2 后再用 `buttons=1` 只读探测单独验证 SPMI v7。

## D-06 · 禁止盲抄同 SoC 机型触控与 GPIO 配置

- **依据**：`haotian` 搭载 **Synaptics S3910P** (`synaptics,tcm-spi`)，挂在 `qup1_se0` (`0xa80000`, `gpio32..35`) + SoC TLMM `gpio114` AVDD（H-88, H-112）：既不能用 Goodix 驱动（社区 `1527183723/xnu-touch-build` 已连败 8 次），也不能照抄小米 15 `dada` 的 `gpio40..43` + `ldob16` 或 SM7325 的 QUP 时钟偏移。同时修正 `soc.dtsi` 的 `tlmm` 从误判的 `0x07760000` (`lpi_pinctrl`) 回到 `0x0f100000`（H-86）。

## D-07 · 严禁在 `dispcc` 越界或电源域关闭时盲读 DSI 寄存器（`backlight.c` 安全门禁）

- **背景**：H-107 在真机上观测到 `dispcc + 0x9000` 读回 `0`，前序临时改动选择在 `GDSC == 0` 时直接读 `dsi + DSI_CTRL` 并放宽 DSI 版本判据；但离线审计查明真实根因是上游 `ml_io_map(profile.dispcc, 0x4000)` 映射过小（SM8750 的 `0x9000`/`0x80b0` 全部越界）以及 SM8750 `mdss_gdsc` 使用 `POLL_CFG_GDSCR` (`+4` bit 16)，且盲读未上电 DSI 破坏了 6 项主机安全单测并在息屏态存在 AHB 挂死风险（H-113）。
- **决策**：扩 `dispcc` 映射至 `0x10000` 并按 Linux `gdsc.c` 支持 `CFG_GDSCR (+4)` `BIT(16)` 判据，恢复 `GDSC` 断电零访问红线与 DSI `>= 2.2` 判据（`patches/kernel-0007`）。

## D-08 · Synaptics S3910P 驱动采用「GENI FIFO + `0xff` GPIO SPI 双模」与「零闪存 `GET_TOUCH_REPORT_CONFIG` 保留」路线

- **依据**：SM8750 在 Gunyah/ABL 交接后 `qup1_se0` 可能处于 GPI DMA 受限态而无 FIFO SPI 固件（`dodge` 真机实证）；且 S3910P 出厂应用固件自带触摸报告配置，无需向芯片刷写固件或非易失配置。
- **决策**：`drivers/board/synaptics.c`（`patches/kernel-0008`）优先尝试 GENI FIFO SPI，检测到无 SPI 固件或 GPI DMA 受限时自动回退至 Mode-0 GPIO SPI（读操作 MOSI 发 `0xff` 空闲字节），全部通过 `GET_TOUCH_REPORT_CONFIG` 通用字节码解析帧，严禁任何刷写/NVM 命令，并保留 `touchscreen=-1` 只读探测与 `synaptics_steps=1..4` 分步验证门控。

## D-09 · Adreno 830 PAS 13 `gen80000_zap.mbn` 严禁在 GX 3D 核上电前调用

- **事件与根因**：在 Phase 5 Stage 3 实验（`boot-p5-gpu-step5.img`）中，仅在 CX 域上电（GX 仍处于 `pwr_clk=0x3` 断电态）时提前调用了 TrustZone `PAS_AUTH_AND_RESET (0x42000205, PAS 13)`，触发硬件立即复位回 Android。对照 `iola1999/hackios-xnu-kernel@k90-port` `adreno8.c:358`（`adreno8_step_zap` 前置 `adreno8_gpu_cp_ready()`，排在第 18 步）证实：PAS 13 鉴权复位会访问 GX 域内的安全寄存器，GX 未由 GMU 上电时会直接触发 TZ/NoC 总线超时复位。
- **决策**：立即停止并回退未提交的提前 PAS 13 代码，严格遵循 SM8750 硬件依赖顺序推进 Phase 5：`CX GDSC + 时钟`（已验，H-120）→ `GMU ITCM/DTCM` → `KGSL-SMMU GMU 空间` → `gen80000_gmu.bin` 启动 CM3 → `HFI 队列 + ARC/BW 表` → `GMU 拉起 GX 3D 核` → `CP SQE/AQE` → **最后执行 PAS 13 `gen80000_zap.mbn`（`0x9b09a000`）**。


## D-10 · Adreno 830 GMU TCM 16 KiB 硬边界与 SMMUv2 `S2CR.SHCFG` (`[9:8]`) 规范（H-122/H-123）

- **背景**：Phase 5 Step 6 首测连续两次触发硬件复位，经静态审计与 `adreno8=6` 二分排查锁定两项底层约束：
  1. SM8750 GMU **ITCM 仅 16 KiB（`0x0..0x3fff`）**、**DTCM 仅 16 KiB（`0x10004000..0x10007fff`）**；`gen80000_gmu.bin` 中 `0x4000` (`0x15824 B`) 与 `0x100000`/`0x200000`/`0x300000` 的 `type=1` 预留段均属 **SMMU 映射 DRAM**，绝不可当作 ITCM 写入 `GMU_ITCM + 0x4000`（会直接覆盖 `GMU_DTCM` 与 GMU 控制寄存器）。
  2. ARM SMMUv2 `SMMU_S2CRn` 的 `SHCFG` 字段在 **`bits [9:8]`（`3u << 8`）**；误置 `3u << 22` 会被 SM8750 QHEE/Gunyah EL2 Hypervisor 拦截拒绝并触发整机复位。
- **决策**：在 `drivers/board/adreno_gen8.c` 中固化 `adreno8_fw_region()` 边界检查与 4 KiB 粒度 3 级 SMMU 页表动态映射器，并严格使用 `SMMU_S2CR_SHCFG_NSH = (3u << 8)`；修正后 H-122 (`adreno8=6`) 与 H-123 (`adreno8=7`) 均一次真机通过（`GMU_FW_STARTED 0x100`, `24.5 ms`, 0 fault）。


## D-11 · 禁止对 `ml_io_map_wcomb` 调用 `ml_io_unmap`；`HFI START` 后保持 CX/GMU 常驻（H-124/H-125）

- **依据**：XNU 12377 的 `ml_io_unmap` 对 `ml_io_map_wcomb` 返回的 `io_map` 别名调用 `pmap_remove + kmem_free` 会触发崩溃（`k90-port/adreno8.c:338` 亦明示 `ml_io_map_wcomb` 不做 unmap）；此外，`HFI START (10)` + `DCVS (30)` 下发后 GMU 已接管 RPMh 票务，直接强塌 CX GDSC 会破坏电源域依赖。
- **决策**：HFI 视图与 `cmd-db` 保持常驻映射；`adreno8=8` 仅验 HFI 队列 + Perf/BW 表并干净回退，`adreno8=9+` 发出 `HFI START`/`DCVS` 后自动置 `retain=true` 保持 CX/SMMU/GMU 常驻，下一步经 `OOB_GPU` 唤醒 GX 3D 核心。
