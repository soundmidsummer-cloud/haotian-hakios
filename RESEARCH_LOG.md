# RESEARCH_LOG — 开源社区追踪与技术方案研究记录

## 2026-12-03 · 首轮全仓离线审计与外部开源调查

### 1. 核心主线仓库动态

- **`oosexgang/hakios-xnu-kernel` (`common`)**：
  - 本仓当前锁定 `d07af09f92`（2026-12-02）；上游 `common` 至 `e72c3edd61`（2026-12-03）新增 13 个提交：系统睡眠 (`syssleep=1`)、`MiniIOReport` (`IOReportHub`)、Metal 完成等待队列交互优先级、GNSS XTRA 星历与 SM4350 设备包，**均不破坏当前板级 schema，可在 Phase 1 真机 Shell 验证通过后择机同步升级**。
  - 上游 `origin/opencore` 分支包含提交 `d09910e2`（`console: console_scale=2, the video console's font at 16 x 32`），专门解决高分屏下 XNU 8×16 字体过小不可读问题，已干净回移为 `patches/kernel-0004`。
  - **发现上游工具缺陷**：`tools/devicetree.py:352` 提取 `pins { tlmm }` 时未排除 `qcom,lpi-pinctrl` 且假设厂商 `tlmm` 块 `>= 16 MiB`（SM8750 `qcom,sun-tlmm` 为 `0x202000`），导致把 LPASS 音频岛内的 `0x07760000` 误写进 `soc.dtsi`。已在 `patches/kernel-0002` 修复（具备向上游提 PR 的价值）。
- **`oosexgang/xnu-opencore` (`main@4a434f86b9`)**：
  - **发现跨平台构建缺陷**：`Library/OcRamDiskLib.py:99` 调用 `mkapfs.py` 时未传权限 `manifest`，导致在 Windows NTFS 上打包出的 `root.img` 内 `/sbin/launchd` 模式为 `0100666`（无 `+x`），直接导致 XNU PID 1 报 `errno 13 (EACCES)` panic（H-41/H-90）。已在 `patches/opencore-0004` 通过显式 `manifest` 彻底修复并在 QEMU 实测通过。
  - **发现 SM8750 固件正则遗漏**：`OpenCoreBuild.py:33` 仅匹配 `gen7_.*` 与 `.mdt/.bNN`，漏掉 SM8750 的 `gen80000_*` 与 `gen80000_zap.mbn`、`cs35l43`、`synaptics` 固件，已在 `patches/opencore-0006` 补齐。

### 2. 三个 SM8750 参考项目横向对比结论

| 仓库 | 机型 | 核心可复用技术资产 | 不可直接照搬之处 |
|---|---|---|---|
| `superboyyy/hakios-arm64e-dada` | 小米 15 (`dada`) | 1) `base/docs/ARM64E.md` + `xnu-12377.121.6-dada.patch`：`HAS_STD_PAC` 原生 `arm64e` 完整方案；<br/>2) `hakios_dada_cpu.c`：SM8750 `qcom,cpucp-v2` SCMI 双字门铃协议与 `MEMLAT`；<br/>3) `hakios_dada_amp.c`：双 `CS35L43` (`@40/@42` on `i2c@980000`, `gpio107/108`) 与 `haotian` 完全同构；<br/>4) `hakios_dada_touch.c`：Synaptics TouchComm SPI 状态机 | 面板为 `1200×2670`（`haotian` 为 `1440×3200`）；触控在 `gpio40..43` + `ldob16`（`haotian` 在 `qup1_se0` `gpio32..35` + `gpio114`）；`DISPCC_MDSS_CORE_GDSCR=0x1004` 系误植 |
| `iola1999/hackios-xnu-kernel` (`k90-port`) | REDMI K90 (`annibale`) | 模块化最完整的 `adreno8/`（HWSCHED、SMMU、BO、PAS 13 zap、挂起转储）、`ath12k` Wi-Fi LinuxKPI、以及配套的 `iola1999/hackios-mu-silicium` (`annibalePkg` / `PakalaPkg`) | 旧内核树布局，无 `board.dts` 数据层；面板无 GOP 需 `-DDIRECT_PHONE_PLAT` |
| `wuxianlin/hakios_devices_dodge` | 一加 13 (`dodge`) | 1) `drivers/input/hakios.synaptics.c`：同款 **Synaptics S3910** TouchCom 驱动；<br/>2) SPMI v7 按键与 **PMIH010x `hv-haptics`** 驱动；<br/>3) WCN7850 `peach` / `peach_v2` 自动识别与 MHI 引导；<br/>4) Android `/data` 固定文件持久化数据卷 | 基于 `legacy-hackios` 补丁栈，GPIO 与供电为 OnePlus 板级配置 |

### 3. 外部主动发掘的关键资源

1. **`xiaomi-haotian-devs/android_device_xiaomi_haotian-kernel` & `lolipuru/device_xiaomi_haotian`**：
   - 包含 `haotian` 原厂 `03_dtbdump_..._Sun_v2_SoC.dtb`、`dtbo.img`（`board-id = 0x40008`）、`vendor_dlkm/modules.load` 与 `proprietary-files.txt`。
   - 直接确认了 `haotian` 的 `synaptics_tcm2.ko`（**Synaptics S3910P**）、`cs35l43_dlkm.ko`、`qcom-hv-haptics.ko`、`phy-qcom-ufs-qmp-v4-sun.ko` 等板级真相。
2. **社区同机型尝试 `1527183723/xnu-touch-build` & `1527183723/haotian-kernel`**：
   - 发现曾有开发者在 `haotian` 上尝试用 `goodix.c` 驱动 `qup1_se0` (`gpio32-35` + `gpio114`) 连跑 8 版失败——根因是 `haotian` 实际搭载 `Synaptics S3910P` (`synaptics,tcm-spi`) 而非 Goodix GT9916。该反面案例为我们节省了整轮盲试成本。
3. **Linux 主线 7.4-rc (`torvalds/linux`) & Mesa 26.x**：
   - 2026 年 8–9 月已正式合入 `drivers/gpu/drm/msm/adreno/a8xx_gpu.c` 与 `a8xx_catalog.c`（原生支持 Adreno 830）以及 `arch/arm64/boot/dts/qcom/sm8750.dtsi`；Mesa 26.0+ Freedreno/Turnip 原生支持 Gen8 Adreno 830。注意 Linux 主线 `sm8750.dtsi` 将 GMU 拆在 `0x3d6c000`，而高通厂商固件/DT 在 `0x3d37000`（本移植对接厂商固件，严格采用厂商树地址 `0x3d37000`，见 H-67/H-68）。
4. **`code002-2/Linux-6.6.y-StrelitziaApus-Xiaomi-SM8750`**：
   - 基于 ACK 6.6.144 的小米 SM8750 内核开源仓（弥补 `MiCode/Xiaomi_Kernel_OpenSource` Issue #39171 尚未单独开放 `haotian` 分支的缺口），可用于核查 `synaptics_tcm2`、`qts` trusted-touch 与 `qcom-cpucp-mbox` 细节。
