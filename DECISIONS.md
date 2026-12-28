# DECISIONS — 架构决策、路线取舍与已排除方案记录

**双网回归决策**　[0178、0179 与用户态变更](docs/FULL_RETEST.md)。Full 以显式参数启用双网，保留独立对照。未锁存的 DPU 槽位不得复用。120 Hz 试验须核实扫描周期，不增加未知面板写入。温度预判与交互保底在既有单 SCMI 环内执行，不放开临界保护。仅使用已确认的连续内存，保持 iphone17 身份。

> 记录每一次关键架构判断的证据与原因，防止后续研发重复踩入已证伪或低性价比的死胡同。

## D-01 · 坚守 `hakios-xnu-kernel@common` + `xnu-opencore` 核心主线，不回退旧血缘

- **背景**：旧血缘（基于 K90 分支的 `haotian-port`）虽已在本机跑通桌面（H-83..H-85），但其代码结构与上游当前主线 `common` 无共同祖先，机型常量硬编码在源码内，无法随上游演进。
- **决策**：严格以 `oosexgang/hakios-xnu-kernel@common`（纯数据驱动 `board.dts` + `soc.dtsi` + 主机 `workbench` 硬件模型测试）和 `oosexgang/xnu-opencore` 为唯一开发主线；参考仓（`dada`、`k90`、`dodge`）仅作为协议与寄存器序列来源，所有迁入驱动必须按 `upstream/kernel/Documentation/writing-a-driver.md` 数据化并补齐主机测试。

## D-02 · 叫停 `OpenDuet` 裸机 DWC3 USB 设备栈研发（归档 H-50..H-64）

> **2026-12-18 更新（见 D-26）**：用户要求修复 USB；`opencore-0008` 已在 OpenDuet 内实现 SPMI v7 + PMIH010x eUSB2 中继器 + M31 eUSB2 PHY + DWC3 设备模式（USB2 High-Speed）+ UEFI 设备协议。下方「停研」保留为历史背景，当前以 D-26 为准。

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


## D-12 · SM8750 UFS 4.0 退出 ABL `UFS-PowerDown` 硬件唤醒序列与 `< 4 GiB` 纯只读 DMA 约束（H-129..H-132）

- **背景**：在 `OpenDuet` 纯裸机引导下（无驻留 `UFSDxe`），真机转储 ABL 遗留的末条 Command UPIU（`abl_upiu=62d00001 ... 0000001b 00000030`，H-131）证实高通 `UFSDxe`（`UEFIExitUfsSSURequired=1`）在 `ExitBootServices` 前对 `WLUN 0xD0` 下发了 `START STOP UNIT (PC=3 = UFS-PowerDown)`。依据 JEDEC JESD220F，器件处于 `UFS-PowerDown` 时无法响应任何软件 UPIU（`NOP OUT`、`SSU_ACTIVE`、`TUR` 全部超时）；同时 `apps-smmu@0x15000000` CB0 处于 `M=0, tcr=0` 低位直通态，ABL 自身 DMA 始终位于 `< 4 GiB`。
- **决策**：
  1. 唤醒序列严格遵循主线 `ufs-qcom` / `pinctrl-sm8750` / JEDEC 规范：先经 RPMh 投票开启 UFS 与 QMP PHY 全部 8 路电源轨（`ldob17` 2504mV VCC、`ldod1` 1200mV VCCQ、`smpi7` 1256mV、`ldoi2` 1200mV、`ldoj1/ldof1/ldog3/ldoi3`），再对 SM8750 专用 `UFS_RESET`（Pin 215：`ctl=0x0f1e2004, io=0x0f1e3000`）施加 50 µs 低脉冲 + 3 ms 释放延时，随后切换 `HCE 0→1`（保留 QMP PHY 校准与 `SYS1CLK_1US=0x193` / `REG_UFS_DEBUG_SPARE_CFG=0x41`）、关闭 TX LCC 并执行 `DME_LINKSTARTUP (0x16)` + `NOP_OUT` + `fDeviceInit` 易失握手。
  2. DMA 缓冲固定使用 `< 4 GiB` 物理地址（经 `ml_io_map_wcomb` 映射，全程 32-bit 对齐 `volatile` 访问），并继续执行硬白名单纯只读策略（仅允许 LUN 0 `TUR / REQUEST SENSE / INQUIRY / READ CAPACITY(10) / READ(10)`，严禁开启 `ufs_write` 或任何闪存介质写命令）；其中 `ufs_probe=4` 活体块设备 DMA 已按 D-13 迁至 `0xBD000000`。


## D-13 · Phase 8A/8B/8C：UFS 活体 DMA 迁至 `0xBD000000`、`sda35` `flash_root_mode=2` 与 `AnnibaleGPU`/`metal=2` 双栈兼容

- **背景**：
  1. `OpenDuet` 64 MiB 载荷窗口固定在 `0xB9000000..0xBD000000`。此前 `ufs_probe` 使用 `0xBC000000`（距起点 48 MiB），在装载 48–64 MiB 的 Darwin 26 RAM 引导卷（含 `libannibaleair.dylib` 与固件）时会与 `md0` 载荷重叠；同时 `ufs_serve` 缺少 `buf_map()` 回退无法服务 Cluster I/O 无 KVA 页，`ufs_probe` 裸机代码未以 `!FAKEKERNEL_H` 隔离导致 `workbench/ufs_driver_test` 无法编译。
  2. 手机闪存 `sda35` 上的 iOS 26.6.2 (`23G90`) 系统卷入口为 `/sbin/launchd.ios`，且可能已存在 `/hakios` 目录，不能无条件失败于 `EEXIST` 或硬编码根路径绑定。
  3. 本机旧血缘实证通过的 `AnnibaleMetal.bundle` + `libannibaleair.dylib`（H-84/H-85）要求 `AnnibaleGPU`（继承 `IOGPU`）服务、24 字节 `annibale_gem_new`（`handle + iova`）、`type==1` RunningBoard 控制客户端、`GPU_ID=830` / `GMEM_BASE=0x04000000` 及 `IOAcceleratorES` 的 `AnnibaleMetal` / `AnnibaleMetalDevice` 属性；同时必须保持主线 `HakiosGPU` 与 `metal=1`（`HakiosMetal`）零回归。
- **决策**：
  1. **`patches/kernel-0044`**：将 `ufs_probe>=4` 活体 DMA 迁至 `0xBD000000`（严格位于 `0xB9000000..0xBD000000` 载荷窗之后，仍在 134 MiB `< 4 GiB` 空闲 RAM 内）；`ufs_sm8750_read` 对 4 KiB 整块对齐读直写目标缓冲免 bounce `memcpy`；`ufs_serve` 补 `buf_map()` 回退；以 `!FAKEKERNEL_H` 隔离裸机探测恢复 `workbench/ufs_driver_test` 52 项全绿；`init/init.c` `sda35` `launchd.ios` 分支设 `flash_root_mode=2`（`run_command` 自动将 `/sbin/launchd.darwin` 映射为 `/sbin/launchd.ios`）、`/flash/hakios` 幂等创建、并用 `in_image()` 可选绑定 `LaunchDaemons/empty/xpc/hal/fw`。
  2. **`patches/kernel-0045`**：`adreno8_gpu_parameter` 返回 `GPU_ID=830`、`GMEM_BASE=0x04000000`；`BoardGPU.cpp` 为 Adreno 830 (`0x44050001`) 同步注册 `AnnibaleGPU` (`IOGPU`) 别名并兼容 24B `annibale_gem_new` 与 `type==1` RunningBoard 控制客户端；`MiniIOMobileFramebuffer.cpp` 保留 `metal=1` (`HakiosMetal`) 并新增 `metal=2` (`AnnibaleMetal` / `AnnibaleMetalDevice`)。
  3. **CI 与打包门禁**：`.github/workflows/kernel-macos.yml` 在 `darwin26-arm64e/` 同步编译签名 `libhakios-console.dylib`、`rwtouch`、`child`、`var_store` 与 `HakiosAudio.plist`；新增 `scripts/pack-darwin26-boot.sh` 固化 H-84/H-85 硬校验、LF `0100755` manifest、64 MiB 载荷红线检查与 `--metal` 模式切换。


## D-14 · 上游 `hakios-xnu-kernel@f6255b62` 变基同步与全仓系统性代码审计修复（2026-12-13）

- **背景**：上游 `oosexgang/hakios-xnu-kernel` (`common`) 推进至 `f6255b62`，合入了 `recount` 修复（`0bec4f51`，取代本仓 `kernel-0005`）、`ufs.c` `buf_map_range()` / `buf_unmap_range()`（修复多 UPL 并发下的 `pmap_assert_free`）、`MiniIOMobileFramebuffer` `ArcturusDevice` 以及 `inj26.sh`（`inject_shader_hud.m` + `cb_barrier.c`）。同时系统性代码审计在内核驱动、`init.c`、`mkxpc.c`、打包脚本与测试工具中发现了多处潜在故障（如 `pack-darwin26-boot.sh` 内置 `var.skel` 目录倒置导致 `/private/var/mobile/**` 截断、`init.c` `failed[64]` 悬垂栈指针、`mkxpc.c` 日志路径冲突与截断、`adreno_gen8.c` DCVS 在 RB1 忙时误排空、`ufs.c` 超时清槽写 `0u`、以及 `fetch-ci-and-pack.sh` 覆盖 CI `root.img` 丢失测试工具等）。
- **决策**：
  1. 升级 `upstream.lock` 与 `.github/workflows/kernel-macos.yml` 至 `f6255b62`；移除已合入上游的 `kernel-0005`，将其余 54 个内核补丁顺序变基并保留上游 `buf_map_range` / `ArcturusDevice` / `inj26.sh` 改进，在 `patches/kernel-0056-systematic-audit-bugfixes.patch` 中集中落地全部内核/驱动/`init.c` 审计修复。
  2. 同步修复 `opencore-0004/0005/0007`（OpenDuet GOP 清屏与动态分辨率、WCN7861 固件分组、Phase 7C 安全默认 `first_bootargs`）、`tools/mkxpc.c`（并纳入 CI `HOST_TEST`）、`tools/gpu_render.c` / `gpu_check.c` / `pac_check.c` / `var-skel-from-ipsw.sh`、`scripts/pack-darwin26-boot.sh` / `fetch-ci-and-pack.sh` / `sync-upstream.sh` / `build-loader.sh` / `capture-device.sh` / `boot-now.sh` / `watch-boot.sh` / `watch-screen.py` 与板级/文档描述。



---

## 2026-12-16 新增决策

### D-15 补丁编号唯一且连续，空位只允许"已并入上游"的历史项
`patches/<group>-NNNN-*.patch` 的 NNNN 在同组内不得重复；新补丁递增分配；`kernel-0005`（`recount_track_cpu_kind` UAF，H-91）已并入上游 `hakios-xnu-kernel@0bec4f51/f6255b62`，其编号永不复用并在 `scripts/build_manifest.py` 的 `ALLOWED_GAPS` 中登记。原重号 `kernel-0071-boardgpu-…` 更名为 `kernel-0072-boardgpu-answer-the-ntnl-tunnel-probe-quietly.patch`（应用顺序不变）。

### D-16 每次构建必须产出 `build-manifest.json`，并以符号/产物门禁作为上传前置
CI 的 `kernel` 工作流在 QEMU 冒烟之后运行 `scripts/build_manifest.py` 写入 `out-artifacts/build-manifest.json`（commit/补丁 SHA256/工具链/run id/全部产物 SHA256）并执行 `scripts/verify-build-gates.sh --built out-artifacts`；门禁失败则不上传 artifact。`verify-build-gates.sh --static` 在 `check.yml` 与 `kernel` 补丁应用后必须通过。这一决策的直接原因是：历史已多次出现"修复未编入/被旧包覆盖"（任务书；视频 A-01 也显示录制包仍带 `d5c95ff` 前的 `libhakios-mad` 注入崩溃）。

### D-17 证据编号职责分离：`H-*` 只记录真机实测，`A-*` 记录审计/视频/代码轮次
`H-01..H-146` 原文不改；下一条真机测试从 **H-147** 开始。审计、视频取证、构建门禁结论使用 `A-00..A-09`，避免把静态/视频分析伪装成真机测试。

### D-18 `upstream.lock` 不自动跟随上游前进
`sync-upstream.sh --check` 报 `kernel@common -> e0a081ab`、`k90-port` 前移时只作提示（`pins` 定时任务失败属设计内信号）；须人工审阅 diff（BoardGPU/Arcturus/mescal 3 个提交）并单独提交更新后在最新 lock 上重跑 `apply-patches --check`、`--static` 与 macOS CI `--built`。

### D-18 补充 · 上游 `e0a081ab` diff 人工审阅结论（2026-12-17，A-12.1.8）

D-18 要求的"人工审阅 diff"已执行，结论为**维持 `kernel@f6255b62` / `bootloader@4a434f86` 不变，不吸收本轮上游前进**。依据：

1. **漂移实测**：`git ls-remote` 显示 `oosexgang/hakios-xnu-kernel` 的 `refs/heads/common` 已到 `e0a081abc507…`（pin `f6255b626910…`）、`iola1999/hackios-xnu-kernel` 的 `refs/heads/k90-port` 已到 `c8102945b3dd…`（pin `aca2995634d4…`）；`bootloader`（`4a434f86b9`，main）与 `sm8750-sibling`（`f1ae906fcc4`，main）仍相同。目标分支上直接运行 `bash scripts/sync-upstream.sh --check` 报 `kernel MOVED`、`sm8750-k90 MOVED`，退出码 1 —— 与 `check.yml` 的 `pins` 定时任务语义一致。
2. **上游 3 个提交的范围**（`f6255b62..e0a081ab`，`609 insertions / 53 deletions`，仅 3 文件）：
   - `ca471628` `components/apple-id/src/inject_mescal.m` —— Weather 的 `+[AMSMescal signatureFromData:type:bag:error:]` 同步签名形态改走 sapd；提交说明自述 **"Not run on the phone yet"**。与本项目触觉/桌面/GPU 主链路无关。
   - `2d101f8c` `graphics/arcturus/runtime/ArcturusEngineCA.m` —— `CAMetalLayer` drawable 死锁恢复（`-nextDrawable` ≥400 ms 时切 `textureUsage` 强制队列 flush，避免 `0x8badf00d`/黑帧），以及客户端 gating 重构（`HM_POSTERS`、`metal_not=/arcturus_not=`、`metal_apps=0`、已安装 app bundle 判定）。作用于上游 Arcturus 图形运行时，**不是** gpu2-metal / nativemetal bundle。
   - `e0a081ab` `drivers/iokit/BoardGPU.cpp` —— 内核 `HakiosGPU` 侧：`GPU_BUFFER_MAX` 由 256 MiB 放宽到 `4ull << 30`、`hang blame`（重复 GPU hang 的 pid 归责与终止）、预分配 spare buffers（1..32 MiB 后台线程，`gpu_spare=0` 可关）。
3. **与 A-12 根因不是同一问题，不构成对既有结论的反驳**：A-12/A-12.1 定位的 `OutOfMemory(Heap)` 是**用户态 nativemetal/Metal heap**（客户端 `MTLHeapDescriptor.size=131072`、查询与分配同为 `69,632 B @4096`、`patches/gpu2/0003` 诊断）；`e0a081ab` 改的是**内核 `HakiosGPU::gemNew` 的 GEM buffer 上限**与 hang 归责。二者层次不同，吸收该提交**不会**修复 A-12 的 131,072 B 堆拒绝，也未改变 `docs/GPU_HEAP_BRINGUP.md` 的结论。
4. **吸收代价的实测证据**：把当前 75 个内核补丁按序 `git apply --check` 到 `e0a081ab` 导出的树上，**仅 62 个可应用、13 个被拒**，首个为 `kernel-0041-adreno-gen8-hwsched-preempt.patch`（H-146 真机验收的 GMU HWSCHED/CB3 双环抢占）。被拒清单还包括 `kernel-0045`（AnnibaleMetal 兼容）、`kernel-0056`（系统性审计修复）、`kernel-0067`、`kernel-0068`、`kernel-0069`、`kernel-0071`、`kernel-0074`、`kernel-0076` 等。即吸收新 pin 需要对至少 13 个补丁变基，其中含多项已真机验收成果，且 `BoardGPU.cpp` 被 `e0a081ab` 改动 402 行。按"严格保护已能进入桌面的启动链/图形/触控/蓝牙成果不回归"，本轮**不执行**变基。
5. **后续触发条件**：如需吸收，必须单独开轮次：先更新 `upstream.lock` 与两个 workflow 的 `KERNEL_SHA`，逐项审阅 13 个补丁的变基语义，重跑 `apply-patches --check`、`--static`、macOS `kernel` CI 与 `--built`，并在真机复测 H-146 相关 GPU 抢占后再合并。在此之前，`pins` 定时任务持续报红属**设计内告警**，不得据此判定目标分支回归。

### D-19 定时 `check` 失败必须与目标分支回归区分（2026-12-17，A-12.1.8）
`check.yml` 的 `pins` job 带 `if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'`，且定时事件默认检出**默认分支 `main`**，不是 `haotian/phase1-shell-bringup`。因此 schedule run `49818071333`（`4a961ba`，`main`）的两个失败 job 均非本分支回归：
- `upstream commits vs upstream.lock`：`sync-upstream.sh --check` 报 `kernel pinned d07af09f92 → e0a081abc5`、`sm8750-k90 pinned aca2995634 → c8102945b3`；`main` 分支 env 的 `KERNEL_SHA=d07af09f92`（ref main），与本分支 `[kernel] ref=common / sha=f6255b62` 是**不同 pin 集**。
- `patches, device package, OpenDuet & scripts`：`apply-patches.sh --check` 在 `main` 的 `d07af09` 上于 `kernel-0067-sm8750-scmi-fastchannel-and-adreno8-1100mhz.patch` 失败（`drivers/board/adreno.c`、`adreno_gen8.c`、`drivers/iokit/BoardGPU.cpp`、`include/board/input.h` 均 `patch does not apply`），属 `main` 分支补丁栈与上游漂移的独立问题。
判定目标分支健康度只看该分支 push/dispatch 触发的 `check`/`kernel`/`gpu2-metal` runs 与本地 `--static`/`--built`/`--pack`，不得把 `main` 的 schedule 失败记为目标分支回归。


## 2026-12-18 新增决策（a12.8 / A-13）

### D-20 着色器缓存以 var.skel `f` 行进 RAM `/private/var`，不启用 var_apfs/var_store
- **背景**：K90 的缓存跨开机是因为 `/private/var` 持久（APFS 或 var_store）；haotian 的 `ufs_probe=4` 严格只读，`--var-apfs` 被脚本阻断、`var_store` 也写 flash 分区。`init.c` 每次开机把 `/private/var` 挂成新 RAM fs，再按 `etc/var.skel` 建目录、按 `f` 行从镜像复制文件。
- **决策**：不改存储路径、不写闪存；把 AnnibaleMetal 缓存（`annibale-{pipeharvest,aircache,ir3cache,nircache}`）以只读镜像文件形式放在 `/etc/hakios-varcache/...`，在 `var.skel` 写 `d 777 0 0` 与 `f 666 0 0 <target> <image source>`，由 `init.c` 每次启动复制到 `/private/var/db/...`（`kernel-0081` 另在 `init.c` 补建 nircache/pipeharvest 两目录）。打包入口 `--shader-cache-dir`（默认 `work/haotian-shader-cache`），收集入口 `scripts/collect-annibale-cache.sh`；缓存文件总大小 ≤32 MiB、路径 <200 B、var.skel <32768 B。

### D-21 开机宽限只抬 trip/clear，critical 与稳态策略不变
- **决策**：`th_boot_grace=SEC`（默认 180）内使用 `th_boot_policy()`：trip+15 °C（850→1000）、clear=trip−3 °C（970），trip 不超过 critical−2 °C、不低于原值，critical 不变（1020）；窗口结束恢复 `th_trip/th_clear/th_critical`。不做"取消温控"，不提高 critical 上限（TH_THRESHOLD_MOST=1250 不动）。稳态行为不变，`th_boot_grace=0` 可关。

### D-22 编译线程降为后台 QoS（draw 侧 steal 保留）
- **决策**：`patches/annibale/0001` 把 K90 prewarm 回放线程从 `UTILITY` 降为 `BACKGROUND`；`0002` 把 K90 `ir3-compile-steal` 设置的 ir3 compile-queue 线程从 `USER_INITIATED` 降为 `BACKGROUND`。`ir3_get_shader()` 的 steal 机制不变：等 shader 的 draw 线程仍以自身 QoS 直接运行该 job，前台不因后台队列排队。补丁由 `build-annibale-metal.sh` 在 K90 序列后 `--fuzz=0` 套用并 grep 校验，`annibale-metal-macos.yml` 触发路径含 `patches/annibale/*.patch`。

### D-23 5 分钟 diag 版用内核采样线程 + `--diag` 打包预设，不新增用户态工具
- **决策**：`diag=1`（`diag_sec=300`、`diag_period_ms=5000`）在 `thermal.c` 起内核线程，打印 `diag:` 行（temp/step/gpu/swap/grace/scmi busy）+ 结束总结；`swap` 来自 `MiniIOMobileFramebuffer.cpp` 的 `gSwapsShownTotal`（keep=1 时也计数）。`pack-darwin26-boot.sh --diag` 追加 `diag=1 diag_sec=300 diag_period_ms=5000 tl_console=1` 并默认 `fb_console_keep=1`（可用 `--fb-console-keep 0` 覆盖）；`--diag` 不用于判 UI（keep=1 不呈现用户态帧），只判 slow（swap 增长/CPU 忙）vs stuck（swap 冻结+stuck 日志）。

### D-24 证据编号 A-13（a12.8），避免与 A-12.8 verifier 冲突
- **决策**：任务称 a12.8；因 `EVIDENCE_LEDGER.md` 的 `A-12.8` 已是 A-12 独立复核行，本轮工程证据编为 **A-13.1–A-13.6**，文档标题同时保留 a12.8。仍遵守 H-* 只记真机：本轮无 H-147。


## 2026-12-18 A-13.8 新增决策

### D-25 haotian 出站复用 `/dev/hakios-out` + loader `oem sound`，不新增内核 sysctl，不改闪存只读策略
- **背景**：K90 的缓存跨开机靠持久 `/private/var`（`darwin_var` APFS）+ 自带 USB 的 loader；haotian 的 `/private/var` 是 RAM fs，UFS 只读（D-13/D-20），OpenDuet 无 USB（H-48/H-62/H-64、D-02）。按 K90 仓库把 outbox 机制移植到 haotian 时，**不新增 `kern.annibale.outbox` 之类内核驱动**，直接复用上游已有 `/dev/hakios-out`（boot-arg `out_mb=N`，写 `loader_sound`，上限 256 MB，与 `rec_sound` 互斥）。
- **决策**：
  1. 新增 freestanding libmini 工具 `tools/cache_dump.c`（CI 编入 `darwin26-arm64e/cache_dump`，53,824 B），等待 `SECS` 后把 `/private/var/db/annibale-{pipeharvest,aircache,ir3cache,nircache}` 以 `HTCACHE1` 自描述流（`{u16 path_len; u32 data_len; path; data}` + 0/0 终止符，设备前缀 `RWOUT001`）写入 `/dev/hakios-out`。
  2. `pack-darwin26-boot.sh` 增 `--cache-export SECS`（`/etc/rc` 首行 `/hakios/bin/cache_dump SECS &`，与 `--rc-cmd` 互斥；cmdline 追加 `out_mb=N`，1..256 MB）、`--emit-run-files DIR` + `--run-secs N`（`resident.img`=loader+`usb=1`；`run.payload`=kernel+ramdisk(+identity)+cmdline+`loader_return_after=N`）。`pack_args` 记录 `cache_export_secs`/`outbox_mb`/`run_secs`。
  3. `scripts/export-haotian-cache.sh` 按 OpenCore `run_resident` 的顺序编排：`boot resident.img` → 等 `getvar board` → `stage run.payload` → `oem run` → 轮询 `getvar result` → `oem sound` → `get_staged cache.outbox` → `oem log`/`get_staged run.log` → `reboot`；`cache_archive.py` 严格解包（路径不得越界/重复/截断）→ `collect-annibale-cache.sh`。
  4. **边界不变**：不启用 `ufs_write=1`/`var_store`/`var_apfs`，不改 `board.dts storage { }`，不写任何分区；缓存回填仍走 a12.8 的 `--shader-cache-dir` → `var.skel f` 行（RAM `/private/var`）。
  5. **已知阻塞与后续**：取回步骤需要带 USB 的 UEFI/loader；当前 OpenDuet 无 USB，故本轮只验证编译/门禁/夹具/mock，**真机取回未打通、无 H-147**。路径 A：按 D-02 本地评估 K90 体系带 USB DXE 的 UEFI（Mu-Silicium/原厂 DXE）；路径 B：经用户明确授权且拿到分区表后开放 haotian 自有数据分区写（上游 `ufs_write` + `storage { }`）。两条路都不得擅自启用。
  6. 这些缓存只对 `--metal 2`（AnnibaleMetal + libannibaleair）有效；`--metal 1`（HakiosMetal/gpu2）不产生也不读取 `annibale-*` 目录。

## 2026-12-18 A-14 新增决策

### D-26 OpenDuet 自带 USB2 设备栈（`opencore-0008`），替代 D-02 的停研决定
- **背景**：A-13.8 的 haotian 缓存导出依赖 resident loader 的 USB fastboot 取回，而 `upstream/bootloader@4a434f86` 的 OpenDuet 没有任何 USB 代码（H-48/H-62/H-64；D-02 曾因「SPMI + PMIC eUSB2 中继器 + M31 PHY + QMP SS PHY + DWC3 全栈」风险停研）。用户明确要求「把 USB 修复了」，并要求按 K90 仓库移植。
- **决策**：
  1. 在 `Platform/OpenDuet/` 新增 `DuetUsbHw.c` + `DuetUsbGadget.c` 并修改 `OpenDuet.c`（`patches/opencore-0008-opendu-usb-device-stack.patch`）：SPMI v7（`0x0c400000/0x0c42d000/0x0c440000/0x0c500000`，EE 0，通道 `ppid=0x7fd`）→ PMIH010x eUSB2 中继器（`0xfd00`，`EN_CTL1=0x80`、主线/厂商调参、`RPTR_STATUS` bit7）→ M31 eUSB2 PHY（`hsphy@88e3000`，主线 `phy-qcom-m31-eusb2.c` 的 setup/override/reset 序列；`tcsrcc` USB2 clkref `0x0f206008` bit0、`gcc` `QUSB2PHY_PRIM_BCR` `0x00112000` bit0）→ DWC3（`0x0a600000` 软复位、device 模式、`DCFG` HS/地址 0/清 LPMCap、4 KiB 事件环、`DEVTEN=0x0f`、先停 200 ms 再 `RUN_STOP`）；gadget EP0 + bulk OUT 0x01 / IN 0x81，发布 `HAKIOS_USB_DEVICE_GUID` 协议（`start_ex/send/handle_event/...`）。
  2. **只做 USB2 High-Speed 设备模式**：不启用 QMP/combo SS PHY，不做 SuperSpeed/BOS/LPM。
  3. **DTB 驱动**：`read_tree` 从 ABL 提供的 DTB 解析 `snps,dwc3`、`*-m31-eusb2-phy`、`*-eusb2-repeater`（SPMI 总线 `#address-cells=2` 取首格为 slave，PMIC 节点 `#address-cells=1` 取首格为外设基址）与调参属性（`qcom,tune-usb2-preem/amplitude/disc-thres`、`qcom,tune-res-fsdif`、`qcom,squelch-detector-bp`、`qcom,param-override-seq`）；缺省回退 haotian 实测值 `preem=3/amplitude=0xa/squelch=-2000`；SPMI 基址按 haotian 固定值。
  4. **安全边界**：仅写 USB 链路寄存器（SPMI 中继器外设、M31 PHY、DWC3）与上述 2 个 clk/reset 位；不写其它 PMIC 寄存器/GPIO/闪存/分区，不启用 `ufs_write`，不改 `var_store`；继续只支持 RAM `fastboot boot`。
  5. **验证**：本机 clang `-Werror` 编译 OpenDuet + 本地链接；主机自测 `tools/duet_usb_selftest.c`（模拟 DWC3，包含真实 `DuetUsbGadget.c`）覆盖枚举/控制/批量/STALL/HALT/reset/disconnect，经 `scripts/test-duet-usb.sh` 在本机 wasm32+node 实跑 PASS；`--static` §4b、`apply-patches --check`（88 补丁）PASS；CI 结果记入 `EVIDENCE_LEDGER.md` A-14。**无设备，未上机、无 H-147**；失败阶段码 stage 1..7 与真机步骤见 `docs/USB_DEVICE_STACK.md`。
- **后果**：D-02 的「路径 A（本地 Mu-Silicium/原厂 USB DXE）」与「路径 B（持久 var，需授权）」继续保留为备选；A-13.8 的 `export-haotian-cache.sh` 取回步骤在 OpenDuet 下不再缺 USB 栈，待真机验证。


## 2026-12-18 A-15 / H-147 新增决策

### D-27 真机 DTB 优先：`qcom,param-override-seq` 以真机长度为准，容量做编译期断言并加硬件层主机自测
- **背景**：H-147 首次在本轮拿到真机（`c6968f99`，Android 侧 root adb），只读核对 `opencore-0008` 的全部硬件假设。全部一致，唯独真机 `eusb2-repeater@fd00` 的 `qcom,param-override-seq` 是 **96 B = 24 u32 = 12 对**（覆盖 `0x50..0x5b`），而 A-14 按「K90/主线常见长度」写了 `overrides[16]`，`read_tree`（`override_count+2<=16`）与 `usb_repeater_init`（`i<16`）双重截断到 7 对，漏写 `0x58..0x5b`。厂商 `repeater-qti-pmic-eusb2.c` 的 `eusb2_repeater_update_seq()` 不设上限（动态分配，仅要求偶数），故 16 不是任何上游约束。
- **决策**：
  1. `DuetUsbHw.c` 用 `#define USB_OVERRIDE_MAX 32` + `typedef char usb_override_capacity_check[(USB_OVERRIDE_MAX >= 24) ? 1 : -1]`，把「至少容纳真机 24 u32」变成 OpenDuet `-Werror` 编译期要求；`read_tree`/`usb_repeater_init` 上限统一用该宏，`read_tree` 另加 `depth >= 1` 保护。
  2. 不引入动态分配、不改 DTB 解析的 `(value, register)` 语义、不改设备模式只用 `qcom,param-override-seq`（不用 host 序列）的既有决定；无调参属性时的 haotian 回退值保留但真机 DT 有 override 序列，不会触发。
  3. 新增 `DUET_USB_HW_TEST` 守卫（仅排除 5 个 MMIO/时延/cache 维护函数），让 `tools/duet_usb_hw_selftest.c` 以稀疏 SPMI v7 模型 include **真实** `DuetUsbHw.c`，断言 12 对全部写入；`scripts/test-duet-usb-hw.sh` 进 `check.yml` 与 `--static` §4b。**不得**用「模拟等价解析逻辑」替代真代码测试。
  4. H-147 只记真机只读取证（DTB/iomem/sysfs），**不**据此宣称 USB 枚举、HakiOS RAM 启动或缓存取回验收；`/dev/mem` 不存在，未直接读 SPMI 通道表/中继器寄存器当前值。真机证据下一次从 **H-148** 起，仍只做 RAM `fastboot boot`，零闪存写入。

---

## 2026-12-26 `port/iphone17promax`：Phase 1/2 决策（A-38）

用户确认 `REFERENCE_AUDIT_AND_DECISIONS.md` §9 全部 25 项照此执行；要点与新增决策如下（D-28 起）。

### D-28 参考技术清单按 25 项结论锁定，不逐仓移植
- **背景**：Phase 1 对 10 个参考仓做源码级审计（`REFERENCE_AUDIT_AND_DECISIONS.md`），PyPI/文档不能替代源码。
- **决策**：`Adopt/Adapt` 仅进本仓并按 Phase 3–6 排期；`Prototype` 一律独立开关且默认关；`Reject` 不再讨论整仓迁移（UniXNU 框架、ios-hyper、Turnip/m2v、Chiron NativeAdreno、16K/4K 混合页表）。`AnnibaleMetal` 主线不动，K90 从 `c8102945/3b33f375` 到 `bcc3590/4b1cd7d` 的差异按项 backport，不整体升级。
- **后果**：Phase 3 先做内存窗口；Phase 4 才动 GPU；Phase 5 才动显示/温控；NativeMetal 仅登记不启动。

### D-29 内存窗口与 KVA：默认保持 7.75 GiB，扩窗只走独立开关
- **背景**：`memory 7935 MB = MAX_MEM_SIZE 0x1F0000000 (7.75 GiB) - PANIC_LOG_RESERVE (1 MiB)`；4 KiB 引导页表 `ARM_PGBYTES*20` 只覆盖 8 GiB（上游 `kernel/patches/0002`）。`kernel-0109` 已有 K90 的 KVA 修复（`ZONE_MAP_VA_SIZE 16 GiB`、compressor ≤4 GiB、`VMGO_MAX_KDATA_SIZE=0`）。
- **决策**：
  1. 不把 `ZONE_MAP_VA_SIZE` 从 16 GiB 直改 12 GiB；Chiron 的 `vm_kern` 5/8 只作备选，需先量化；
  2. 扩窗实现为 boot-arg / 打包选项（默认关），打开时同步引导页表 20→40 页并复核 KVA；
  3. 不引入 UniXNU/ADT 的 `owned_memory_size` / `/chosen/darwinboot-memory-size` 字段（haotian 无 ADT，机制由 `boot_args.memSize` 表达）；
  4. 真机 DRAM 规格先按 12 GB / 16 GB 两档参数化，等 `sysctl hw.memsize` 与 `oem memmap` 读数再定默认值；不伪造 `hw.memsize`。
- **后果**：Phase 3 交付窗口开关 + 引导页表 + Host 不变量测试；真机 D-01..D-03。

### D-30 身份六层分离：`product/iphone17promax.json` 单一数据源 + 生成头文件 + 一致性检查
- **背景**：现有身份实际是 iPhone 16 Pro（IDNT `t8140/1206x2622 → d93ap`），而身份与物理板（`/chosen/darwin-board=haotian`、`board.dts`）本来就分层；散落硬编码 5 处（`run.c` 三个产品字符串、`mkxpc.c` 的 `AID8023/V57/v57` 与 `V57.Default.plist`、`inject_calls.m` 的 `1206/2622`、三处 `V57AP` 帮助文案）。
- **决策**：
  1. 数据：`product/iphone17promax.json` 的 `active`（当前 `iphone16pro`）与 `target`（`iphone17promax`，已按已批身份固定：`iPhone18,2`、`V54AP`/`t8150`、CPID `0x8150`、BDID `0x0E`、逻辑屏 `1320×2868@3`）；`device` 五层为真实 haotian（板/SoC/GPU/面板/OS）。
  2. 生成：`scripts/product_profile.py gen` → `tools/hakios_product_profile.h`（`HAKIOS_PRODUCT_UI_*`、`HAKIOS_PRODUCT_TUNINGS_*`、`HAKIOS_PRODUCT_EVENT_TIMING_PROFILE`）；生成物随仓提交并由 `check` 校验同步。
  3. 目标产品缺 `audio_tunings`（其系统卷的目录名/plist 名未知）时 `active` 不可切换（`gen`/`check` 直接失败）；`loader_strings` 为 `null` 时 `loader-args` 输出为空（行为不变）。
  4. Apple 专有数据（IPSW、IDNT blob）不入库；`check --identity FILE --product ID` 只做本地比对（解析规则与 loader `identity_given.c` 一致）。
  5. L1 逻辑屏与 L5 真实面板必须不相等（校验项）；`1320×2868` 只用于身份/UI 布局，物理仍 `1440×3200`。
- **后果**：切换 17 Pro Max 身份只剩“填 `audio_tunings`/`loader_strings` → 改 `active` → `gen` → 真机 D-04/D-05”；相关文档同为 `DECISIONS.md` D-30 与 `IPHONE17PROMAX_MIGRATION_STATUS.md` §2.1。

### D-31 硬编码收拢方式：用户态宏 + loader cmdline 覆盖；默认值逐字节等价
- **背景**：`mkxpc.c`、`inject_calls.m` 与 loader `run.c` 的产品名/尺寸散落且与 `active` 产品绑定。
- **决策**：
  1. `mkxpc.c` 的 `/Library/Audio/Tunings/<dir>` 与 `/System/Library/EventTimingProfiles/<name>.plist` 改由生成头文件宏拼接；`inject_calls.m` 的 `dispW/dispH` 回退值改 `HAKIOS_PRODUCT_UI_WIDTH/HEIGHT`；
  2. loader `run.c` 新增 `cmdline_word()`，`model-number`/`region-info`/`regulatory-model-number` 可由 `product_model_number=` / `product_region=` / `product_regulatory=` 覆盖，未设置时默认仍为 `"MQAC2"`/`"LL/A"`/`"A1865"`（`patches/kernel-0149-product-identity-bootargs.patch`，`git diff` 生成）；`pack-darwin26-boot.sh` 在 `--extra-args` 之后追加 `product_profile.py loader-args` 的输出（当前为空）；
  3. `V57AP` 帮助文案在三处改为中性（`pack-darwin26-boot.sh`、`export-haotian-cache.sh`、`pack_record.py`）。
- **后果**：`verify-build-gates.sh` §4d 以“去注释后的代码扫描”防止回潮；当前 active 的宏值与旧字面量相同，行为不变。

### D-32 补丁编号顺延：`kernel-0143`
- **背景**：Phase 2 期间 `origin/main` 前进到 `6d8ef39`，占用 `kernel-0140`（SSC sensors/barometer）与 `kernel-0141`（NFC）；本分支自 `6d8ef39` 派生。
- **决策**：本分支 loader 补丁用 `kernel-0149-product-identity-bootargs.patch`；不重排、不改写他人补丁，保持 D-15 的唯一连续编号；`build_manifest --numbering` 通过（149 个序列补丁）。
- **后果**：后续 Phase 3+ 新补丁从 `kernel-0144` 起；`patches/{annibale,gpu2,archived-experiments,legacy-haotian}` 仍为 out-of-series。

### D-33 换行与编码：仓库 `.gitattributes` LF + 本工作区 `core.autocrlf=false`
- **背景**：Windows 宿主系统级 `core.autocrlf=true`，但本仓 `.gitattributes` 为 `* text=auto eol=lf`（`.bat` 例外由上游快照自身 `eol=crlf` 属性控制）；本轮工作区已设 `core.autocrlf=false`、`core.eol=lf`。
- **决策**：所有新文件（JSON/Python/C 头/补丁/Markdown/工作流）必须 LF + 无 BOM UTF-8；修改 `.sh` 保持可执行位；补丁必须由源码树 `git diff` 生成并 `git apply --check`/`apply-patches --check` 验证；本轮实测工作树中仅 `uefi/repo/boot/opencore/{Darwin,opencore}.bat` 按属性为 CRLF（索引内为 LF），不视为违规。

### D-34 状态口径：每份文档同时写“最新 main/分支基线”与“最近真机验收基线”
- **背景**：`dfa4c21`（H-171）后 main 已前进 8 个提交到 `6d8ef39`，旧 README/HANDOFF 只写单一“最新”，易把未验收提交当已验证；补丁计数也存在 142/143 的模糊表述。
- **决策**：文档统一两行口径（最新基线 vs 最近真机验收基线）与补丁计数口径（`kernel-*` + `opencore-*`，当前 141 + 8 = 149）；`dfa4c21..6d8ef39` 未验收提交逐条列在 `HAOTIAN_BASELINE_AUDIT.md` §4；任何未真机项标 `PENDING_DEVICE_TEST`。

---

## 2026-12-26 `port/iphone17promax`：Phase 3 内存治理决策（A-39）

### D-35 扩窗开关：payload `memsize` 条目（默认不写），由打包器 `--mem-window` 写入
- **背景**：窗口必须在进入内核前由 loader 的 `choose_window()` 决定；haotian 的 XNUP 已有 `cmdline`/`physbase` 等条目，K90 用 `memsize` 条目让 payload 指定窗口上限（`loader_01_base_log_dt.inc` / `loader_04_fault_payload_nvram.inc`）。
- **决策**：Adapt 该机制（不照搬数值）：`patches/kernel-0145` 让 loader 读取 XNUP `memsize`（十六进制文本，NUL 结尾），向下对齐 `BASE_ALIGN`（32 MiB），超过 `MAX_MEM_SIZE_LIMIT = 0x480000000`（18 GiB）截断并打印；`choose_window()` 取 `min(最大空闲块, memsize 上限)`，无条目时为 `MAX_MEM_SIZE`（`0x1F0000000`，7.75 GiB）。开关只在打包器：`pack-darwin26-boot.sh --mem-window TIER` / `pack_boot_payload.py --mem-window TIER`，默认 `off`（不写条目，payload 条目集与基线相同）。未用 cmdline boot-arg 携带窗口（那是内核 boot-args，窗口决定早于内核；且避免污染 `boot-args` 字符串）。
- **后果**：默认构建行为逐字节不变；扩窗是一个 XNUP 条目 + 一个打包参数，可单独 revert 或去掉参数回退。

### D-36 引导页表 20 → 40 页：无条件编译提升，仅扩窗时用到
- **背景**：`osfmk/arm64/start.s` 为 V=P 与 KVA 各建 1 张 L1 + 每 GiB 1 张 L2（4 KiB 页），即 `2 + 2*ceil(memSize/1 GiB)` 页；上游 `pmap.h` 的 `BOOTSTRAP_TABLE_SIZE` 被 0002 补丁改为 20 页（只够 8 GiB）。K90 用 32 页覆盖 14 GB、Chiron 用 40 页覆盖 18 GiB，机制相同、数值随窗口上限重算。
- **决策**：`patches/kernel-0144` 把 0002 补丁中该常量改为 `ARM_PGBYTES * 40`（+80 KiB 静态 BSS）：18 GiB 需 38 页、15 GiB 需 32 页、7.75 GiB 仍需 18 页（旧 20 页也够）。常量是编译期静态数组大小，无法运行期切换；因默认窗口不触达新增额度，提升本身不改变默认行为，扩窗仍由 D-35 的独立开关控制。`arm_vm_init.c` 的 `pages_used` 调试断言（`2*(l1_entries+1)`）远小于 40。
- **后果**：默认关时无行为差异；若未来把窗口上限再抬高，必须先复核 40 页覆盖（`hard_limit ≤ 19 GiB − 安全余量`）。

### D-37 两档窗口：`12gb`=11 GiB、`16gb`=15 GiB，硬上限 18 GiB；等 D-01 读数再锁默认
- **背景**：Xiaomi 15 Pro 有 12 GB / 16 GB 两档，真机 `sysctl hw.memsize` 未回传；窗口实际值 = `min(最大空闲块, 档位上限)`，空闲块由 UEFI 内存图决定。
- **决策**：`device.memory.window`：默认 `0x1F0000000`（开关关）；档位 `12gb = 0x2C0000000`（11 GiB）、`16gb = 0x3C0000000`（15 GiB），各留 1 GiB 顶边；硬上限 `0x480000000`（18 GiB）；对齐 `0x02000000`。校验：档位必须对齐、≤ 18 GiB、≤ 对应 RAM 档容量、> 默认值；18 GiB 所需页数 ≤ 40。`ram_gb` 保持 `null` 并标 `PENDING_DEVICE_TEST`，回传后填 12 或 16 再决定是否把默认档锁定到对应档（改动另立决策）。
- **后果**：不伪造 `hw.memsize`（XNU 按 `memSize` 自算）；12 GB 机上误用 `16gb` 档也不会超过物理空闲块（`min` 兜底）。

### D-38 保持 `ZONE_MAP_VA_SIZE = 16 GiB`、compressor ≤4 GiB；不启用 Chiron 12 GiB / 5-8 分配
- **背景**：XNU 4 KiB `!ARM_LARGE_MEMORY` 内核 VA 约 47.94 GiB（`0xFFFFFFFBFFFFFFFF − 0xFFFFFFF004000000`）；物理映射随窗口增大占用更多 VA，剩余才分给 kmem 区（`vm_kern.c kmem_add_extra_claims`：3 个 ptr 区各 1/7、private/shared 对半分 → shared = 2/7）。
- **决策**：按源码常量做静态估算（窗口 7.75/11/15/18 GiB → shared ≈5.32/4.39/3.25/2.39 GiB），15 GiB 档仍 >3 GiB，**不**改 16 GiB zone VA、**不**预设 Chiron 的 5/8 分配（其 12 GiB zone VA 是针对 16 GiB 窗口的取舍，需真机压力证据）。若真机扩窗后 `vm_stat` 或 `KMA_DATA_SHARED` OOM 显示压力，才把 5/8 与降 zone VA 作为独立备选提案（带真机数据、独立开关）。
- **后果**：Phase 3 不触碰 `kernel-0109` 的既有 KVA 值；`test-memory-window.py` 把估算下界（12gb ≥4 GiB、16gb ≥3 GiB shared）写进回归。

### D-39 `MiniIOSurface` OOM 只观测不改代码；Host 回归形态
- **背景**：`kernel-0109` 已改 `VMGO_MAX_KDATA_SIZE=0` 并限流 OOM 日志；其效果需真机计数（D-02），本机无法验证。
- **决策**：Phase 3 不再改 `MiniIOSurface.cpp` / `vm_map_store.c`；新增 `scripts/test-memory-window.py`（常量一致性 + 源码契约 + 合成内存图策略 + 引导页表算术 + KVA 下界），扩展 `test-boot-interface.py` 与 `pack_boot_payload.py --selftest`，接入 `verify-build-gates.sh` §4d 与 `check.yml`。
- **后果**：窗口相关改动全部有主机回归；真机 OOM 归零仍为 `PENDING_DEVICE_TEST`。另：Phase 2 追加文档时 `DECISIONS.md` / `RESEARCH_LOG.md` / `EVIDENCE_LEDGER.md` 各出现一次重复段落，本阶段文档提交已去重。

---

## 2026-12-26 `port/iphone17promax`：Phase 4 GPU / Metal 决策（A-40）

### D-40 合并 main 到 `02ae7da`；本分支三个补丁顺延为 `kernel-0143..0145`
- **背景**：`origin/main` 前进到 `02ae7da`（`kernel-0142-dsds-dual-voice-clients`、`a004c42` statusbar/cc、`423ff4b` thermal+freeze/xpc-sink/chronod、H-172 文档）；main 的 `kernel-0142` 与本分支的 `0142-product-identity-bootargs` 编号冲突；`README.md` / `README_EN.md` / `cellular-dylib.yml` 冲突，`pack-darwin26-boot.sh` / `mkxpc.c` / `inject_calls.m` 自动合并。
- **决策**：合并 main；本分支三个补丁顺延：`kernel-0142-product-identity-bootargs` → `kernel-0149-product-identity-bootargs`，`kernel-0149-bootstrap-page-tables-40-for-window` → `kernel-0144-...`，`kernel-0150-loader-memsize-window-cap` → `kernel-0145-...`；全部引用同步更新；序列 146 kernel + 8 opencore = 154；最近真机验收基线更新为 main 的 `423ff4b`（`kernel-0142` / H-172），更早为 `dfa4c21`。
- **后果**：编号保持唯一连续；Phase 2/3 期间引用旧编号的文档同步改为新编号。

### D-41 缓存键加固：AIR v3（chip id + bundle UUID + feature bits）；Mesa IR3 既有覆盖
- **背景**：核对 K90 钉版 `3b33f375`/`c8102945`（2026-12-16）：Mesa 0015 的跨 UID `0777`/`0666` + `fchmod`、Mach-O UUID 命名空间、`renderer` 与上游 ramfs `msync` 均已在钉版中；但 AnnibaleMetal AIR 缓存键只含基础 `bitCodeHash`、函数/特化名、常量字节、描述符 compiler inputs 与编译环境标志，缺 GPU Chip ID / 驱动 ABI / Driver Feature Bits。
- **决策**：`patches/annibale/0003` 将 AIR 键升为 `annibale-air-v3-chip-abi-features`：加入 `-annibaleChipId`（内核 MSM PARAM 0x03 低 32 位）、AnnibaleMetal bundle LC_UUID、`RW_AIR_CACHE_DRIVER_FEATURES`，保留原全部输入。NIR 缓存为与芯片无关的纯 IR（路径带 libannibaleair UUID）；机器码只进 IR3 磁盘缓存（libannibaleair UUID + renderer + Mesa shader key + driver_flags）。`build-annibale-metal.sh` 新增 step 2a：校验 Mesa 0015 的权限/UUID/renderer 标记与 0003 应用标记，缺失即构建失败。
- **后果**：旧 AIR v2 缓存自然失效；写缓存与读缓存的芯片/驱动 ABI 不一致时不命中；不改 Mesa 补丁与 K90 钉版。

### D-42 GPU 地址空间回收重试 + `NO_RANGE` 诊断（默认开，boot-arg 可关）
- **背景**：haotian `BoardGPU.cpp` 在 `hakios_gpu_address()` 失败即返回，不释放其它客户端 kept 缓冲，也不等待 given-back 缓冲被 GPU 用完；K90 `AnnibaleGPUMemory.inc reclaimSpace()` 有 finalRecheck 与 `adreno8_bo_report_final_no_range` 诊断。
- **决策**：`patches/kernel-0146`：boot-arg `gpu_reclaim` 默认 1；`reclaimAddress()` 先释放所有客户端 kept 缓冲并 reap 已完成的 given-back 缓冲后重试；若仍有 pending fence，等一个 fence 至多 `GPU_RECLAIM_WAIT_MS` = 50 ms（`gpuWait` 放锁），第二遍最终扫描不再等待；失败打印限频（1 秒至多一行）`HakiosGPU: NO_RANGE:` 诊断（含 `hakios_gpu_space()` 状态）。`newBuffer()` 先取地址后选 handle，等待后重验 `fClosed`，无 handle 时释放地址。
- **后果**：正常路径零变化；仅地址耗尽时多一轮释放与最长 50 ms 等待；`gpu_reclaim=0` 恢复旧行为。

### D-43 256-IB 提交：boot-arg `gpu_ib256` 默认 0；开启时上限 256 + 动态数组
- **背景**：haotian `GPU_SUBMIT_CMDS 128` 硬上限 + 栈数组；PKR110 stage 58e–58h 提到 256 并动态分配；haotian 后端 `adreno8_gpu_submit_prio()` 已把 >64 IB 按 `ADRENO8_HWCTX_MAX_IBS`(=64) 分块到同一 FIFO slot，ring 容量 8192 words 足够 256 IB（需 1088）。
- **决策**：`patches/kernel-0147`：`gpu_ib256=0` 保持 128 上限（数组改为 `IONew` 但上限不变）；`=1` 时上限 256，`addresses[]`/`words[]` 按 `nr_cmds` 分配并在所有出口释放。不引入 Turnip/metal2vulkan 代码。
- **后果**：默认行为不变；实验开关由真机 D-08 对比后再决定是否提升默认。

### D-44 BO 池：评估后保持 kept 256 MiB / 512 槽 / 60 s，不启用 spare 池原型
- **评估**：haotian 已有每客户端 kept 池（`GPU_KEPT 512`、`GPU_KEPT_BYTES 256 MiB`、单缓冲上限 64 MiB、`GPU_KEEP_FROM 4 KiB`、60 s、`gpu_keep=1/0/2`）与内存压力 `hakios_gpu_trim_all()`；PKR110 的 spare 池（8 尺寸×3、192 MiB、后台线程预分配 1–48 MiB）与 640 MiB kept 面向 12 GB 机 + m2v 路径，数值不能照搬；haotian 12/16 GB（D-01）与 wired/内存压力实测未回传，启用会增加 wired 内存与驱动复杂度。
- **决策**：Phase 4 不新增 spare 池代码，保留 `kernel-0109` 的 256 MiB（D-24）；重访条件为 D-08 真机 `kern.hakios.gpu_memory` 与 kept 命中/裁剪计数；届时单独开关原型。
- **后果**：BO 池行为零变化；`test-gpu-phase4.py` 锁定默认值（256 MiB / 512 / 60 s / `gpu_keep=1`，无 `gpu_spare`）。

### D-45 真机与编译口径
- 新开关默认保持原行为：`gpu_reclaim=1`（仅失败路径）、`gpu_ib256=0`（128 上限）、AIR v3 只影响缓存键（旧缓存自然不命中）、BO 池不变。
- Phase 4 的编译由 `kernel` 工作流（BoardGPU 改动进 XNU 编译）与 `annibale-metal` 工作流（0003 ObjC 补丁进 AnnibaleMetal 构建）验证；真机验证项归入 D-08/D-09，全部 `PENDING_DEVICE_TEST`。

### D-46 单一 SCMI 调度与显示边界

保留 scmi-gov。0148 修复计时与竞态，0149 的五个策略和 Annibale 0004 的心跳策略默认关闭，独立回退。1320×2868×4 的三帧总量超出 43 MiB 保留区，不扩大映射或复用扫描中的缓冲。D-05 需单独验证布局、硬件路径和落点。active 保持 iphone16pro。

### D-47 验证版本与调试形态

[验证手册](docs/POWER_HANDOFF.md) 给出首次绿灯与开关表。每次发布将最终 SHA、运行号与归档摘要写入独立 ci.json，避免提交后更改版本。八核自动启动与七核常驻 ADB 分开评估。无本机私有输入只交付公开部分。设备性能均为 PENDING_DEVICE_TEST。

### D-48 全帧缩放使用显式双槽，独立于身份激活

0150 提供 `dpu_wide=1`。默认仍为三槽。实验组在 haotian 1440×3200、每行 5760 B、双 VIG 和合法 splash 地址条件下，使用现有两块原生帧缓冲，单块可写 18,432,000 B。等待前一帧退休后才交出另一块。超时丢弃该次交换并归还队列项。代价是少一个可并行复制的槽，帧时间、温升和视觉效果均 PENDING_DEVICE_TEST。

D-05 的 `--display-test` 复用 fbwidth 和 fbheight，只在实验组打开双槽，不启用六项功耗策略。D-04 要求本机 IDNT 与目标卷的目录证据，`preflight-target` 不自动切换产品。回退见 [交接文档](docs/HANDOFF.md)。

## 离线整合决策（取代 D-32、D-40 的编号与原回收默认值）

保留 main 到 0148，原移植分支 0143–0149 加六。0156–0162 在锁定源码顺序应用后由 git diff 生成。回收等待改为显式开启，保留旧拒绝路径。NAS 单客户端只接受与绑定事务、信号轮询匹配的响应，不复制第二份信号。原生与传统语音互斥。历史段落中的短编号指当时分支，现行表见 [OFFLINE](docs/OFFLINE.md)。

## 83a1b3d 后的 O2、RAM 缓存、GNSS 与用户页实验

[实验方案和证据](docs/O2_GNSS_TRIALS.md) 记录 fefed35 的四轮实测与独立回退。0180 在首次 CTL 锁存后试切，0181 用单流恢复可选三级或四级缓存，0182 分离接收器探测和 gpsd 新鲜数据，0183 只在 vm_usercopy=1 时分离用户访问与物理窗口。没有本机冷页故障栈，未认定 SIGABRT 根因。所有新增结果 PENDING_DEVICE_TEST。
