# Xiaomi 15 Pro 原生 120 Hz 显示移植评审

**验收范围**　[实机验收记录](O2_120HZ_TRIALS.md)已涵盖 O2 原生 120 Hz 短窗、Present 同步、Memoryless 第二颜色附件、`fb_direct=1` DPU 零拷贝直扫（`4ce8e70`），以及 **`aa42044` 两轮独立三轨联合实机闭环**：O2 硬件 LTPO `120↔60 Hz` 空闲降频（`fb_still=1`、`verified 60Hz idle TE dt_us=16564–16600`，两轮合计 15 降 15 醒含 7 次触控瞬时唤醒、0 失败、肉眼零闪烁）、S3910P 240 Hz 硬件报点 + 1 ms/1000 Hz 活跃轮询（`p50=5.23–5.36 ms`，HID `0.127–0.143 ms`）与 5,526 文件预热着色器缓存（`ir3` 命中 99.6%–100%，`backboardd` GPU fence `p95` 降 `54.9%` `31.74→14.31 ms`，TSENS 峰值 `61.9–64.2°C`）。独立光学高速摄影仍待后续核对。[逐项复核与复测步骤](O2_ACCEPTANCE.md)给出历史修复及边界。

下文保留移植前的原始取证、代码对照与方案评审记录，作为架构设计与差异溯源档案。

**真机实测证实的五项核心结论**
1. **为何继承态锁定在 60.37 Hz**：实机寄存器与 3-TE 相位抓取证实，XBL 已使 O2 DDIC 运行在 **120.74 Hz 外部 TE（8,282 µs）**，但 `INTF_TEAR_AUTOREFRESH_CONFIG=0x80000001` 在每次发送后存在 1-TE 气泡导致每 2 拍仅刷 1 帧（60.37 Hz）。参照原厂 `sde_encoder_phys_cmd.c`（SM8750 SEQ2）暂停自动刷新并按需触发 `CTL_FLUSH + CTL_START=1`，无需修改任何 PLL、DSC、PPS、DisplayDxe 或 Metal 即可 1:1 锁定 120 Hz TE，并降低静屏内存带宽与发热。
2. **手动模式的锁存判断**：在 `CTL_START` 后，`CTL_FLUSH` 可能提前清零。0194 联合检查 DSI 忙态、TE 与帧计数，实现 `estimated=0`；实测 `haotian` 须保持 `fb_lead_us=0` 与 `58/50/95°C` 温控门限。
3. **Memoryless 第二颜色附件（`annibale/0005..0007`）**：不重写 Metal，仅在固定 `c8102945` / `3b33f375` / Mesa 26.2.5 上外科手术补丁移植 `supportsMemorylessRenderTargets=YES`、未用附件免占 GMEM（4→2 tiles）与 A830 32-wave IFPC 修复。真机 A/B 实测零花屏、零报错、GPU `fence` 周期降 **18.0%**、TSENS 峰值降温 **4.6°C**。
4. **`fb_direct=1` DPU 零拷贝直扫（`main` `kernel-0219` / 原 `0202`，`4ce8e70` / `aa42044`）**：经本机原厂设备树与实机 `apps-smmu@15000000` 核实（`smr0=2 val=0x80020800 s2cr=0x2`、`ACTLR=1`、`qcom,use-3-lvl-tables`、`dma-coherent`、`splash_region 0xfc800000+0x2b00000`），以独立只读 Stage-1 `CB 6` 恒等映射 splash 并直扫离散 IOSurface（清理路径仅写 `SCTLR=0`，规避高通 EL2 禁止写 `CBAR=0` 陷阱）。真机连续 **3,684～5,176+ 帧零拷贝直扫（99.97%–99.98% 命中，`faults=0`）**，显示提交压缩至 `~37–214 µs`，`ready→taken` `p50=6.03 ms / p95=8.20 ms`，1-beat 命中率最高达 **99.8%**。
5. **O2 硬件 LTPO + S3910P 240 Hz 报点 + 5,526 预热缓存（`main` `kernel-0220..0221` / 原 `0203..0204`，`aa42044` 两轮独立复验）**：`fb_still=1` 在 1000 ms 空闲后下发原厂 DT 60 Hz 切档序列并实测验证 **`60Hz idle TE dt_us=16564–16600`（`60.24–60.37 Hz`）**，两轮合计 15 降 15 醒（含 7 次手指按下瞬时唤醒、0 失败、肉眼零闪烁）；`touch_rate=240 touch_fast=1` 经 TCM2 `0xC7/0x07` 切 240 Hz 硬件报点并收紧至 `1 ms / 1000 Hz` 活跃轮询，实测活跃报点间隔 `p50=5.23–5.36 ms`（HID `p50=0.127–0.143 ms`）；5,526 文件 `cache_seed=1` 将 `backboardd`/`SpringBoard` 预热压至 `188 / 165 ms`、`ir3` 命中 `99.6%–100%`、`backboardd` GPU fence `p95` 由 `31.74` 压至 `14.31 ms`（`-54.9%`），TSENS 峰值 **`61.9–64.2°C`**。

## 证据与版本

| 证据 | 本次核对范围 |
|---|---|
| [K90 指定树 d334b07][k90] | 读取 gitlink 所指的 [kernel 817bbefa][kk] 和 [userland 9e637a2][ku]，另按 [UEFI 构建记录][build] 核对 Mu-Silicium [loader-v17 33dcffa][mu]。本仓库 `upstream.lock` 的 K90 参考 `aca29956` 不是本次对照版本。 |
| haotian 源码 | [锁定内核](../upstream.lock) `f6255b62` 顺序叠加本分支 kernel 补丁至 0185。下文 C/C++ 行号均按叠加后的树。原厂 Android DT 与 [board.dts](../board.dts)、[soc.dtsi](../soc.dtsi) 分开使用，后两者是精简的 HakiOS 描述。 |
| 本机原始材料 | 从本地 `vendor_boot_a.img` 识别 8 个 DTB，Sun v2 是第 3 个，偏移 38,395,679，长度 520,653，SHA-256 前 16 位 `b399501a41756d0c`。另核对 949,118 B 的 haotian FDT 快照 `091c9eb50fd86dbc`，其 `/chosen/bootargs` 的 display0 明选 O2。参见 [H-11～13、H-88、H-110](EVIDENCE.md)。没有找到与此 vendor_boot 成对的本机原始 DTBO 分区镜像。 |
| 同机型预编译原厂树 | [cdfb2b1c][stock] 的 `dtb/03_*Sun_v2_SoC.dtb`（`1e057d34ae94f6b8`）和 `dtbo.img`（`c259f5b440c4f359`）。DT table v0 仅一项，偏移 64，长度 546,159，SHA 前缀 `979ea0018793a9f9`。**overlay 根**为 Haotian、board-id `<0x40008 0>`，合并后根仍可能是 Sun v2。两份 base 分别合并该 overlay 得到相同的 O2 普通模式审计结果。交叉合并仅作对照，不作启动输入。 |
| Android 侧 | [H-12](EVIDENCE.md#h-12-面板时序) 记录原机 dmesg 的 1440×3200、120、1,286,000,000、7300。对照 [同平台小米显示源码][vendor] 的 O2 分支，未取得本机同版本的完整 DMS 运行时 trace。日志表中的 HakiOS 读数来自本地原始启动记录。 |

### 两个容易混淆的 120 Hz

- K90 的 [DXE 清单][dxe] 和 [APRIORI][apriori] 引用预编译 DisplayDxe，来自构建时映射的 dodge 二进制目录。[RAW.inc][raw] 把 [P11 XML][xml] 装进固件。可审计范围为装配、输入与后续寄存器状态，不能由此断言闭源 DXE 内部执行了哪条指令。
- [K90 FDT][kfdt] 的 chosen 选普通 P11。本次将 XML 的类型、载荷和延时逐包比对，339 条全部对应 **P10 变体 60 Hz**，XML 的 `DSIRefreshRate=0x3c0000` 是 16.16 表示的 60。普通 P11 仅 97 条。详见 [命令表逐项比较][p10]。K90 [运动实测][clock] 给出的约 120.56 Hz 是运行时节拍。首次从固件交接到高速状态的完整总线记录仍缺失。
- 内核 [UEFI 维护副本 BASE][mubase] 所指的 [5e3fafb 配置][oldpcd] 还保留 1440×3168 的 Simple Frame Buffer PCD。[loader-v17 配置][pcd] 为 1156×2510。两版 XML 的 Git blob 均为 `d745b7cc`。因此要逐项区分构建默认值、固件资源和真机输出。
- 内核 [Still][still] 和 [触摸回调][touched] 提供可见的动态路径。默认 `fb_still=2`，满足翻页、DSI 和空闲条件后，末帧约 25 ms 后可停 autorefresh，约 1 s 无密集更新后降 60。触摸或两帧间隔不足 50 ms 时可回高速，下一次提交前恢复自动送帧。P11 DT 的 `6c` 切档用 0x39，运行时 `panel_rate()` 用 0x15。初始 `still.slow=false`，同状态直接返回，不能据此推定开机主动发过高速命令。停送像素和面板降频是两项操作。
- [K90 120 Hz 基线][baseline] 使用 `fb_hz=120 fb_ca_hz=120`。前者用于 presenter 节奏，后者用于发布 CA 属性。它们都不能独立证明 DDIC 切档。K90 在特定翻页稳定段测到 119.5～120.0 fps，不对其他负载或 haotian 作性能承诺。

## 1. K90 → haotian 复用清单

| 层 | 直接保留或可独立复用 | 需要适配 | 禁止带入或本轮排除 |
|---|---|---|---|
| 固件与 GOP | 保留 [现有 loader](../uefi/repo/arch/arm64/boot/loader.c#L97-L105) 取 GOP 地址、宽高、像素步幅乘 4，沿用 RAM 驻留和回退 | 如需冷初始化，先取得本机 DisplayDxe 的面板选择、供电、DSC profile 与实际命令记录 | 换 Mu 启动链、dodge 二进制、K90 内存表、P11 XML/GUID、其它项目的 staging XML |
| XML 与面板 | 可复用“从精确节点提取并逐项校验”的办法 | [dts2panelxml.py][convert] 用首个正则命中、默认 lane/porch，长度只取低字节，第 5 下标还参与 delay。O2 按具体 timing、7 字节头、完整长度和批次解析 | 默认选首节点、按名字猜 index、拼接多档命令、复制 on/off、亮度、复位、睡眠、MAFR、TE 参数 |
| SM8750 DSI | 复用本地已验证的 `backlight.c` DCS 0x51、`backlight_core.h` 短包编码与 FIFO 发送基础 | 对照 [DCS][dcs] 的 busy、TPG 占用、FIFO 错误、现场保存和恢复。板级核对电源域、时钟、HS/LP、锁范围 | 不复制 P11 的寄存器写序列、未知 0x390 位、亮度上下限或厂商页 |
| SDE / DSC | 保留本地 [0066][p66]、[0068][p68] 的双 VIG、QSEED3LITE、CTL_FLUSH、splash 映射与继承的 DSC 链 | 对照 [Flip][flip] 的 pending → taken 一次性消费和 [DpuScale][scale] 的分割方法。核对 LM、DSC、pingpong、INTF 路由及片宽，按本机尺寸计算 | P11 的 578 分割、缩放相位、PPS、PHY、PLL、SMMU 页表和 SID 授权假设 |
| TE 与刷新 | 复用 19.2 MHz 时基换算、帧间隔单位、[FrameInfo][fi] 的时钟估计思路、[Pacing][pacing] 的等待语义 | 将计数采样、异常过滤、锁存事件接到本地 DPU。用本机测量的相位和提前量 | 硬编码 K90 的 59、2510、4.87 ms、5000 µs、120.56 Hz 或依赖 TEAR 高 16 位作帧号 |
| Present | 保留本机 Metal → IOSurface、GPU 完成等待、拷贝环和多层回退。复用 selector 编号、字段名、位图、时间编码与测试场景 | [UserClient][uc] 的 72/73/74、[presenter][present] 的 swap 记录、终态和唤醒需要接入现有一体式 IOMFB | 不整体移植 K90 内核，不移植 `adreno8_speed_frame`、未完成帧上屏策略或 [Direct][direct] 的零拷贝 SMMU 路径 |

两边的 framebuffer 实现组织不同。可原样保留的是本机已有 SM8750 实现和已核对的 ABI 常量。K90 的 `.inc` 依赖其类成员、锁、生命周期和全局状态，无整文件替换项。

## 2. 面板差异和 O2 原厂模式

下表取 P11、O2 的普通 120 Hz 节点，明确标记固件值和运行值。参数相同也应分别从各自的树取得。

| 项目 | REDMI K90 annibale | Xiaomi 15 Pro haotian |
|---|---|---|
| display0，省略 `qcom,mdss_dsi_` | `p11_42_0d_0a_dsc_cmd`，XML 比对另看 `..._p10_dsc_cmd` | `o2_42_02_0a_dsc_cmd`，不能选默认 NT37801 |
| mi,panel-id 两个 32 位单元 | `00503131 50420d0a` | `00004f32 0042020a`，匹配 [O2_PANEL_PA][id] |
| 物理 / 本次逻辑画布 | 1156×2510 / 1206×2622 | 1440×3200 / 1206×2622 |
| 模式、lane、源 bpp | CMD，4，30 | CMD，4，30，lane_map_0123 |
| H 前肩 / 后肩 / 脉宽 | 64 / 64 / 32 | 16 / 16 / 16 |
| V 前肩 / 后肩 / 脉宽 | 64 / 64 / 32 | 16 / 20 / 4 |
| panel-clockrate / transfer-time-us | 1,205,000,000 / 7300 | 1,286,000,000 / 7300 |
| PHY 字节 | `00 28 0a 0b 1b 1a 0a 0b 0a 02 04 00 21 0f` | `00 2a 0a 0b 1b 1a 0b 0b 0a 02 04 00 22 10` |
| DSC 版本 / SCR / BPC / 压缩 bpp | 1.2 / 0 / 10 / 8 | 1.2 / 0 / 10 / 8 |
| DSC slice 宽×高 / 每包 / block prediction | 578×10 / 2 / 开 | 720×20 / 2 / 开 |
| display-topology / 默认索引 | 2 2 1 / 0 | 2 2 1 / 0，两个 LM、两个压缩器、一个接口 |
| MDP / DMA trigger，TE | none / trigger_sw，pin-select 1 | none / trigger_sw，pin-select 1，TE check、专用 TE pin、TE DCS 均启用 |
| reset 电平与延时 ms，背光范围 | 1/5 → 0/5 → 1/10，5～16383 | 1/1 → 0/1 → 1/10，15～16383，0x51 双字节 MSB 在前 |
| 普通模式 | 120 / 90 / 60 | 60 / 120 / 90 / 40 / 30 / 24，另有 idle、test、auto 共 11 个节点 |
| 冷启动 on | 普通 97 包 1057 B，P10 339 包 5802 B | 221 包 3506 B，LP。第 152 包退出睡眠后等 120 ms，第 211 包开显示 |
| TE 运行快照 | 分频 59，init/start 2510 | `vsync=00180031` 低 19 位 49，init/start 3200，`thr=00040004 autoref=80000001` |
| splash / 缩放输出 | 0xfc800000，43 MiB，578+578 | 同地址与大小，720+720，原生行 5760 B，逻辑源行 4864 B |

**O2 的普通 60 和 120 两档，节点名后缀和 cell-index 顺序相反。** 精确路径为 `/soc/qcom,mdss_mdp@ae00000/qcom,mdss_dsi_o2_42_02_0a_dsc_cmd/qcom,mdss-dsi-display-timings/`。选择时同时核验面板 ID、节点名、framerate 和模式类型，不能按遍历次序或仅按 120 选中 auto。

| timing 后缀 | cell-index | HS timing-switch 两批，竖线表示提交边界 | 切档表 SHA-256 前 16 位 | live on / 同机型 on 前 16 位 |
|---|---:|---|---|---|
| `wqhd_normal_60hz_index_00` | 1 | `6d 01 │ 6f 14, 35 66, 6f 04, 35 01` | `34124f293f3bdbf8` | `206066b9553b66b7` / `7c2d60b11b6092c8` |
| `wqhd_normal_120hz_index_01` | 0 | `6d 00 │ 6f 14, 35 66, 6f 04, 35 00` | `8374c9aa62defd06` | `e3cc300a634a0df2` / `7aae7efaf9122418` |

- 以上为解析结果。每档 45 B、5 包，类型均为 0x15，VC 0，flags 为 `00 40 40 40 00`，等待均为 0。依据 [解析器][parse]，第 3 下标为 flags，第 4 为等待 ms，第 5、6 为大端长度。独立的 0x6d 后跟一批四包。0180 的 FIFO 长度为 4 和 16 B，第一批用于对齐的空 word 不计入长度。
- 两棵树各自比较 60→120，差异仅有 cell-index、framerate、on 第 105/109 包、switch 第 1/5 包、退出低功耗 nolp 第 6/10 包（序号从 1 起）。nolp 为 HS、10 包、97 B，带亮度更新描述。两档都未见 `qcom,mdss-dsi-post-mode-switch-on-command`。普通切档、冷启动和出低功耗不能混用。无证据要求为这两档改 PLL、DSC PPS 或裸发 0x2c。
- 同一档横向比较，本机 on 第 31 包是 `53 20`，同机型 overlay 是 `53 28`。后者另有 `single_roi` 与 `1440 20 1440 20 1440 20` 对齐限制，本机该 timing 无这两个属性。**禁止用公开包覆盖本机初始化。** 本次只确认普通切档表逐字节一致。冷初始化仍需同版本 DTBO、面板 build、供电和实际命令回放依据。
- [小米 DMS 路径][dms] 在 DMS 下先走 post-switch 调用点，再进入 [timing switch][switch]。专用命令改写分支匹配 O3。O2 在 [ROI 更新][roi] 另有 build、MAFR 开关及 modeupdated 条件。需要观察原机是否命中，不能因存在调用点而补写 post 命令或强制关闭 MAFR。

## 3. 现有链路与缺失环节

### 3.1 哪些已经跑通

```text
固件点亮 O2 → GOP → loader SCREEN → XNU vinfo → 继承 DPU / DSC / DSI
AnnibaleMetal → GPU 提交 → IOSurface.drawn → MiniIOSurfaceDrawn → presenter
  → 全屏单层复制到 splash 槽 → VIG0/1 + QSEED → CTL_FLUSH → INTF1 → O2
  → 其他图层或格式走原有合成路径
待补回程：swap ID ↔ slot ↔ CTL 取走 ↔ TE 时刻 → FrameInfo / SwapWait → CA
```

[用户态 DRM 桥][drm] 处理提交和同步对象。GPU 完成表示源 Surface 可读。合成器可能在相关 GPU 提交到达内核前就送来 swap，本机 IOMFB L2491–2551 已等待同一 SID 的新 drawn 和 GPU 完成，超时丢帧。保留这一保护，另记 stale 和超时原因。它不说明 DPU 已取走新帧。L2690–2786 对合格单层 BGRA/l10r 复制并缩放。三块 13 MiB 的源槽共 39 MiB，足以容纳每帧 4864×2622 B。**三块完整 1440×3200×4 需要 55,296,000 B，超出 43 MiB**。CA 三个源 Surface、DPU 三槽与原生双缓冲各有不同的所有权。

[0174][p74] 的 `adreno.c:4706` 已把 scan 转发给 `dpu_sm8750.c:715`。后者读取 INTF1 的 LINE_COUNT +0xb0 和 FRAME_COUNT +0xac。MDSS 基址 0x0ae00000、INTF1 0x0ae36000、DSI0 0x0ae94000。实机日志可见 DPU 12、CTL0、双 VIG，DSI v2.9 和 0x51 调亮已有 [H-110](EVIDENCE.md) 验证。寄存器可读、亮度可调与普通模式切档成功属不同证据。

### 3.2 真机基线

下表重新读取本地原始日志，仅列脱敏数据与文件 SHA-256 前缀。前四轮均取启动 L110、113，后二轮 L109、112。它们是基线或其他试验，不能作为 0180 的执行结果。

| 版本 / 文件 | SHA 前 16 位 | scan 周期 µs | 读出 µs | 推算 Hz |
|---|---|---:|---:|---:|
| fefed35 A / live-baseline.log | `6783ef9d81704f1d` | 16586 | 7066 | 60.29 |
| fefed35 A / live-experiment.log | `4d24fce2a57723b8` | 16570 | 7200 | 60.35 |
| fefed35 B / live-als-experiment.log | `ccc48f7a9fb5d9d6` | 16577 | 7200 | 60.32 |
| fefed35 C / boot-t65.log | `13135f14907ef49d` | 16557 | 7066 | 60.40 |
| d6a0660 baseline / startup.log | `f009e86f09a51bc2` | 16601 | 7200 | 60.24 |
| d6a0660 trial-vm / startup.log | `db23e8780ae39ce7` | 16602 | 7200 | 60.23 |

A 基线 L101–104、112、2680 记录了原生 stride 0x1680、槽位 0xfc800000 / 0xfd500000 / 0xfe200000、1206×2622 → 720+720×3200。100 ms 窗出现 6 或 7 次计数，单窗显示的“70 Hz”有量化误差。读出 7.066～7.200 ms 在 8.333 ms 内，仅说明存在传输余量。以上是控制器扫描估计，缺少外部 TE 边沿和逐帧光学记录。[复测表](FULL_RETEST.md) 另有 89.5 fps 峰值及一次 stale_shown=4，均不能推导面板刷新率。

### 3.3 代码差距与可证伪判断

| 环节 | 本机现状 | 必须补的闭环 |
|---|---|---|
| 切档事务 | [0174][p74]、[0175][p75]、[0176][p76] 的旧探测混有 page、MAFR、2f、5a、8c 与 HS/LP 变体。[既有台账](HANDOFF.md) 记载 mask=0x3ff 仍约 60 Hz。L643–669 连跳过项也置位。 | 只评估普通模式。L474–551 的 `backlight.c` 每次发送单独加锁，原亮度 `dcs_send` 不走同一把锁。MDP busy 等待到期后仍可继续提交。两批和亮度要串行，检查 DMA/MDP busy、TPG、错误、超时与恢复。不能由 DMA_DONE 推断 DDIC 已接受。 |
| O2 模式状态 | [0180][p80] L792–850、1073–1086 先验证 CTL，测 60，发两批 HS，正常 kickoff，再测两个 120 窗。失败尝试恢复 60。 | 缺面板身份与当前模式的强绑定，几何相同不能充分证明 O2。跳过和成功均可返回 true。候选之后校准失败没有回接 DDIC 恢复，恢复失败时单纯禁用 DPU 不能证明面板安全。需要明确区分跳过、候选、确认、失败、恢复。 |
| TE 相位 | [0178][p78]、0180 的 `scanCalibrate` L1935–2007 用行和帧估周期。TEAR_COUNT 只打印快照。 | 单独维护 TE 时钟，采样时检验读数一致、跨帧、计数回绕、停钟和失效。FRAME_COUNT 加一、数据送完及 TE 边沿有相位差。不能把瞬时行号当外部中断。 |
| 模式发布 | L330、890–898、1000–1014、1071 通过 `refreshHz()` 发布属性。`fb_match=1` 先取 60，请求 120 并通过连续三个单帧周期才能升档。`fb_step` 仅改步长。 | `fb_match=0` 时可直接采用请求值。校准没有强制依赖 0180 两窗结果。`scanObserve` 的长期异常分支仅清 `gPanel.ok`，不会撤销 `gMeasuredHz` 或重发模式。须把持续监测、降级和 CA 重同步接在一起。 |
| 真正锁存 | `dpu_sm8750.c:728–785,1201–1245,1344–1366` 会等待、退休 pending 槽，但默认 async 在 kick 后就增加 shows。普通三槽的 `prepare()` 也不会像 wide 那样先等待。 | 每次提交记录 swap、slot、帧号、flush 时间和预计 TE。只在对应 flush 位清零后报告已取走，确认新帧后才能释放旧扫描槽。超时不得把待取槽当空闲。末帧即使没有下一次 swap 也要收尾。 |
| VSync 与 Present | L2592 的逐行避撕裂分支要求 `!fSm8750Dpu`。L3243 的 `armVSync` 是定时回调。L3442–3480 的 SwapWait 和 73 直接成功，74 返回零项。 | 23G90 的 K90 记录显示 CA 依靠 type 3 更新时间页，未订阅 type 5。必须实查 haotian 订阅行为、补齐 FrameInfo 和 SwapWait。仅调定时器、开 120 属性或新增 TE 中断均不足以形成反馈。 |

### 3.4 K90 的回程怎样适配

1. [UserClient L250–350][uc] 记录 swap 请求中的 requested time。74 按索引返回字段数量、索引及 64 B 名称，72 注册 type 3，73 设置掩码。校验输出大小、客户端关闭与注销，type 7 的注册不能当已实现。
2. GPU 就绪后，在目标刷新之前保留必要的等待。[FrameInfo L53–99、164–190][fi] 在受保护的极短采样内读取 TEAR_VSYNC(+0x288) 低 19 位、INIT(+0x294)、COUNT(+0x298) 低 16 位和 START(+0x2a0)。仅当时基匹配、外部 TE 有效且 count ≥ init 时，用 `edge = sample − (count − init) × divider` 还原边沿，另加起始行偏移。O2 的 49 对应约 2.552 µs 一计数，需由连续实测验证。K90 对相隔 1～8 拍且误差小于标称周期 1/16 的样本做 1/16 平滑。真正切档必须重建时钟，不能靠平滑跨越倍频。
3. [Flip L278–310][flip] 与 [presenter L754–790、909–930][present] 在 flush 时预测，取走后按 ID 消费一次。分离硬件锁存时刻与提供给 CA 的相位补偿时刻。K90 的 `Presentation_time` 经过提前量修正且不晚于当前时间，`Requested_presentation` 来自请求，`Last_Fence_or_Event_Time` 来自就绪记录。通知时间是 continuous time，内部采样用 absolute time，睡眠前后显式转换。type 3 携带掩码、swap ID 和按位序的低/高 32 位。丢弃、无变化也要结束请求，不能计作新内容上屏。
4. [Pacing L121–181][pacing] 的 selector 6 按 bit31 查询，未满足返回 Busy。bit0 等该帧已显示，清 bit0 等该帧已离屏，bit1 配合 ID 0 等队列排空。阻塞等待必须有截止时间。拷贝路径可在读完后结束源内存读取，但仍要按真实显示事件回答 swap 查询。不得拿 DPU 槽号代替 CA 的 swap ID。
5. 显示固定档对外提供 `displayMin/MaxRefreshInterval` 和 `displayRefreshStep` 的 32.32 秒值，MachTime 字段用转换后的 ticks。19.2 MHz 下标称 120 Hz 为 160000 ticks、60 Hz 为 320000 ticks。不要给 CA 填 DSI bit clock。独立记录 GPU ready、flush、taken、离屏和新内容数，才能定位晚帧来自 GPU、拷贝、排队或显示。

## 4. 最小修改文件清单

**取证与实现分开复核。** [只读提取工具](../scripts/audit-o2-panel.py) 核对原厂数据。[主机回归](../scripts/test-trials.py) 与 [LTPO/触控回归](../scripts/test-o2-ltpo-touch.py) 抽取 `kernel-0203`、`0204`、`0220`、`0221` 的生产函数，用模拟寄存器和客户端验证。实际寄存器写入、回退和上机结果见[实验说明](O2_120HZ_TRIALS.md)。

| 后续最小范围 | 职责和边界 |
|---|---|
| `patches/kernel-<下一可用号>-*.patch` → `drivers/board/dpu_sm8750.c` | 唯一硬件模式状态、TE 采样、双窗与运行监测、flush 序号、slot 退休和退出恢复。沿用原映射、`dpu_kick`、`dpu_retire_pending`，不重复实现 SDE。 |
| 同组补丁 → `drivers/board/backlight.c` | 共用 DSI 事务锁与忙超时处理，让亮度、两批切档、恢复互斥。继续用现有短包编码。退出路径须检查可否睡眠，避免持锁等待 presenter。 |
| 独立补丁 → `drivers/iokit/MiniIOMobileFramebuffer.cpp` | 接入锁存与 swap 生命周期，完成 selector 6/72/73/74、type 3、定相、失锁撤销和模式发布。仅在接口扩大时另抽小型共享头。 |
| 板级身份，条件项 | 优先使用已有 haotian 板匹配和经核验的启动信息。若 loader 不传实际 panel/build，在 `board.dts`、对应板解析与 loader 交接处补只读身份，无法确认时禁用试验。板名、fb-base 或几何单独都不足以放行。 |
| 实验及测试 | 新增参数时同步 [power-kit.py](../scripts/power-kit.py)、[validate-session.py](../scripts/validate-session.py)、必要时 [打包白名单](../scripts/pack-darwin26-boot.sh)。[review-boot.py](../scripts/review-boot.py) 增加按 ID 去重的锁存/丢弃统计，扩展 [test-power.py](../scripts/test-power.py)、[test-trials.py](../scripts/test-trials.py) 和 [参数边界测试](../scripts/test-port-boundaries.py)。新增补丁后更新 [PATCHES.sha256](PATCHES.sha256)。 |

首轮无需改 `adreno_gen8.c`、`adreno.c`、BoardGPU、AnnibaleMetal、Mesa、产品身份、`soc.dtsi`、`uefi/repo` 或 GPU SMMU。若证实固件交付的主机链路无法在原配置运行 120，才单列固件工作，要求同版本原机面板资源、上电/复位、时钟与 PPS 可核对且有独立 RAM 退路。现有证据支持优先做运行时接管，不能声称已实现从断电开始的原生冷初始化。

## 5–6. 实施顺序与各步真机验收

以下为移植前制定的分步工程验收门限存档（当时在 [d6a0660 基线](BASELINE_D6A0660.md) 阶段曾因 95°C 停测线暂停；后续已在 `4ce8e70` / `aa42044` 完成阶段 0～7 纯 RAM 真机实测闭环，最新实测成绩见页首与 [O2_120HZ_TRIALS.md](O2_120HZ_TRIALS.md)）。所有真机变更只走既有 RAM 试验流程，保留已验证的冷启入口。

| 步骤及依赖 | 实施 | 真机通过条件与失败处理 |
|---|---|---|
| 0 · 基线与退路 | 单独复核热异常，冻结 1206×2622、亮度、环境、缓存、网络与手势。默认 `fb_hz=60`，不请求 DCS 切档，去掉 sync 与旧试写。 | 同条件两轮低负载启动、亮度调节、滑动、锁解和冷退，均无热越线、桌面异常退出、黑屏或 GPU/SMMU fault。出现异常先修基线。 |
| 1 · 原厂对照，依赖 0 的热条件 | 在原厂 Android 采集同一 build 的 vendor_boot、DTBO、live FDT 与普通 60→120→60 的模式、TE/面板读数、主机时钟、DMS、kickoff、ROI/MAFR 日志。区分请求档和活动档。 | 绑定 O2，三段分别记录至少 10 s 持续运动，实际边沿或独立光学对照约 16.67 / 8.33 / 16.67 ms，记录 DSI 速率和切换顺序。版本差异未解释时不放行初始化写入。 |
| 2 · 只读时钟，依赖 0 | 在 60 基线记录 `FRAME, LINE, FRAME` 一致样本、TEAR、autorefresh、flush 及计时器。跨帧重采样。锁屏、停钟或寄存器不可访问时失效。 | 连续 30 s 运动与静止各一段，统计相邻 TE、FRAME_COUNT 相对 TE 的延迟及 flush 相位。基线约 60，时间单调，无跨帧伪样本。无有效 TE 时保持 60 且不宣告硬件同步。 |
| 3 · Present 生命周期，依赖 2 | 先只在 60 建立 `swap_id, sid, drawn, ready, slot, flush, taken, released, reason`。接入 SwapWait、丢弃和末帧排空。 | 至少 1000 个 swap，单层、多层、晚帧、停滑、截图、退出各覆盖。每个已接收 ID 只有一次终态，未完成 GPU 帧上屏、pending 复用、错误成功、死等、stale_shown 增量均为零。轮询忙返回 Busy，超时有原因。 |
| 4 · CA 反馈，依赖 3 | 60 下单独启用 FrameInfo，记录 74 枚举、72 注册、73 掩码、type 3 发送和 CA 消费。用同一时钟域比较 requested、ready、taken。 | 真实客户端请求字段且回调被消费，计数能按 ID 闭合，无未来时间、重复通知或持续相位漂移，连续 60 s 滑动和停滑后首帧正常。只见 type 5 或仅发布属性不足以通过。 |
| 5 · O2 物理切档，依赖 1、2、0 | 先补互斥、超时、身份、事务状态和独立恢复，再以 [0180][p80] 为唯一候选。首个 CTL 锁存后验证 60，按原表发两批 HS，提交已有帧。诊断阶段保持合成上限 60，单独测硬件。 | 切前 60 和切后两个 120 窗各 95–125 ms、按实际时长允许 ±1 帧。再测连续 3 个单帧 7.917–8.750 ms，持续运动 60 s 每秒边沿接近 120，无长段回落，并用独立 TE 或可区分内容的高速光学证据复核。验证 120→60 及再次切档。仅有发送成功、计数翻倍或请求值均不通过。 |
| 6 · 联动，依赖 4、5 | 只有身份、切档、双窗、校准和运行时监测共同满足才发布 120。对齐 CA、presenter 与 TE，先固定档。 | 120 Hz 下分别用 30、60、120 fps 编号测试图，理想每张占 4、2、1 拍，允许迟帧但单列原因。轻载 120 源连续 60 s 的目标为新内容锁存 ≥118/s。逐秒比较源、ready、taken、光学编号与重复/丢弃，报告 P50/P95/P99、超期率和功耗。重负载不足 120 fps 时仍须保持无撕裂和正确背压。 |
| 7 · 失锁与回归，依赖 6 | 测 idle→触摸、锁屏恢复、亮度变化、多层、热限频、退出和失锁回退。固定档通过后才评估 LTPO 或停送。 | 10 轮切换和锁解，短时重复与长时运动均无闪烁、触控异常、越界、慢等待累积或旧帧。丢时钟后停止发布高速、清理在途帧、恢复并重新测得 60；不能证明恢复则中止并冷启。热、GPU、SMMU 或系统回归一律停止。 |

现有 [`--panel-sync` 配置](../scripts/power-kit.py#L164-L166) 同时给 `fb_match=1 fb_hz=120 dpu_hz=120 dpu_sync=1`，要求 `dpu_flip=1 dpu_scale=1`、扫描打开、非 wide。它会尝试自动发布匹配结果，**还不具备第 5 步的独立 60 合成上限**。应在保留试验互锁的前提下分开“面板目标”和“CA 允许发布值”。单传 `dpu_hz=120` 且 sync 为 0 会进入旧多轮探测。不要将该路径当作对照。

### 故障定位与判定

- DMA 成功但 TE 仍约 60 时，核对 DDIC 当前页、build、前置状态、MAFR、实际批次与 DMS 相对 kickoff 时序。缺少证据时停止扩写命令。
- TE 约 120 而 INTF 约 60 时，核对外部 TE 选择、autorefresh 分频、CTL 启动方式和带宽。若两者均约 120 而 CA 约 60，查属性、订阅及反馈时间域。
- CA 约 120 而新内容不足时，按 ID 分解 GPU 完成、复制、展示队列、重复及丢弃。60 fps 图像在 120 Hz 面板可正常连显两拍。单独拍到每秒 60 张不同图像无法判定面板扫描频率。
- 任一档切换后若出现 `restore60=0`、黑屏、持续闪烁、触控异常、GPU/SMMU 错误或 TSENS ≥95°C，中止试验并冷退基线。禁止以调高温控门限验证刷新率。

## 离线复核

Linux / WSL 安装 dtc 工具集（含 fdtget、fdtoverlay），在仓库根目录运行。三个输入变量分别指向 Sun v2 base、原厂 Android 格式 dtbo.img 和带 chosen 的本机 FDT。输出重定向到本地工作目录，避免提交原始设备材料。

```sh
python3 scripts/audit-o2-panel.py "$BASE_DTB" "$DTBO_IMG" "$LIVE_FDT" > /tmp/o2-audit.json
# 下两项需要 upstream/kernel 已按本分支顺序打完补丁
CC=gcc CXX=g++ python3 scripts/test-trials.py
CC=clang CXX=clang++ python3 scripts/test-trials.py
```

工具核验 overlay 型号、board-id、chosen 和面板 ID，多条目须明确 `--index`。输出的是差异报告，退出成功只表示完成解析。检查两档的 `different_properties`、`different_packets`、`*_60_to_120` 和 SHA，不要将其当作允许硬件写入的判据。工具不导出完整 on 表、序列号或 bootargs。

本轮对两份 base 完成对照，另检验短头、载荷截断、未闭合批次、错误 DTBO 索引及超过 255 字节的包。GCC、Clang 均通过 [test-trials.py](../scripts/test-trials.py)。新增测试编译真实的 `dpu_o2_timing`、`dpu_dcs_short1_ex` 和短包编码，用模拟 FIFO 重建两档命令并比对原厂哈希，检查 kickoff 在两批之后。它没有测量物理 DSI 总线或面板应答。

另独立运行 [K90 原测试][fitest]。默认 LeakSanitizer 报 9 次分配共 36 B 未释放，测试桩 `IOLockAlloc` 使用 new。仅关闭泄漏检查后，400 个 selector 74 场景、4000 次模拟 swap 的功能断言通过。该结果只覆盖参考实现，不能替代 haotian 端测试。

[k90]: https://github.com/iola1999/hackios-redmi-k90-annibale/tree/d334b078d52bf12e639ae7c63a76e32f9d9a4df5
[kk]: https://github.com/iola1999/hackios-xnu-kernel/tree/817bbefac4279ca40a6c10d0e6c5428a2bffae0f
[ku]: https://github.com/iola1999/hackios-xnu-userland/tree/9e637a235ce25c0922206cdbbc30157377d1a5d0
[mu]: https://github.com/iola1999/hackios-mu-silicium/tree/33dcffa431c0af815b239a11bc3660890c765f7c
[build]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/docs/analysis/annibale-uefi-build.md
[stock]: https://github.com/xiaomi-haotian-devs/android_device_xiaomi_haotian-kernel/tree/cdfb2b1c264b385f1cecfc1c1d0902a1a733f3c1
[vendor]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/tree/63a82bf942eb6eb2a3fcda36998852005e8335f0
[dxe]: https://github.com/iola1999/hackios-mu-silicium/blob/33dcffa431c0af815b239a11bc3660890c765f7c/Platforms/Xiaomi/annibalePkg/Include/DXE.inc#L75
[apriori]: https://github.com/iola1999/hackios-mu-silicium/blob/33dcffa431c0af815b239a11bc3660890c765f7c/Platforms/Xiaomi/annibalePkg/Include/APRIORI.inc#L95
[raw]: https://github.com/iola1999/hackios-mu-silicium/blob/33dcffa431c0af815b239a11bc3660890c765f7c/Platforms/Xiaomi/annibalePkg/Include/RAW.inc#L458-L460
[xml]: https://github.com/iola1999/hackios-mu-silicium/blob/33dcffa431c0af815b239a11bc3660890c765f7c/Platforms/Xiaomi/annibalePkg/RawFiles/Panel_xiaomi_p11_42_0d_0a_dsc_cmd.xml#L28-L57
[kfdt]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/docs/analysis/data/annibale.fdt
[p10]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/docs/plan/2026-12-21-power-sleep-usb-design.md#L206-L214
[clock]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/docs/analysis/2026-12-22-display-clock-and-scroll-power.md
[baseline]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/docs/analysis/2026-12-09-ui-gestures-120hz-baseline.md
[convert]: https://github.com/iola1999/hackios-redmi-k90-annibale/blob/d334b078d52bf12e639ae7c63a76e32f9d9a4df5/tools/dts2panelxml.py#L17-L64
[id]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/mi_disp/mi_panel_id.h#L21-L74
[parse]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_panel.c#L2564-L2574
[dms]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_display.c#L9677-L9746
[switch]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_panel.c#L5915-L5982
[roi]: https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_display.c#L9403-L9410
[drm]: https://github.com/iola1999/hackios-xnu-userland/blob/9e637a235ce25c0922206cdbbc30157377d1a5d0/tools/mesa/annibale-drm/annibale_drm.c#L686-L714
[present]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniIOMobileFramebuffer.cpp#L754-L938
[fitest]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/tools/tests/test-fb-frame-info.py
[still]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferStill.inc
[touched]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferSysctls.inc
[dcs]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferDCS.inc
[flip]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferFlip.inc
[scale]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferDpuScale.inc
[fi]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferFrameInfo.inc
[pacing]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferPacing.inc
[uc]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferUserClient.inc
[direct]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/xnu/files/iokit/Kernel/MiniFramebufferDirect.inc
[mubase]: https://github.com/iola1999/hackios-xnu-kernel/blob/817bbefac4279ca40a6c10d0e6c5428a2bffae0f/uefi/annibale/BASE
[oldpcd]: https://github.com/iola1999/hackios-mu-silicium/blob/5e3fafb466449bb35c31345e4ec4dd83dfa9abf6/Platforms/Xiaomi/annibalePkg/annibale.dsc#L58-L64
[pcd]: https://github.com/iola1999/hackios-mu-silicium/blob/33dcffa431c0af815b239a11bc3660890c765f7c/Platforms/Xiaomi/annibalePkg/annibale.dsc#L58-L64
[p66]: ../patches/kernel-0066-sm8750-dpu-flip-and-touch-boost.patch
[p68]: ../patches/kernel-0068-sm8750-dpu-qseed-triple-buf-nonstall-dcvs-and-cs40l26-haptics.patch
[p74]: ../patches/kernel-0174-sm8750-120hz-te-scan-and-dcs-switch.patch
[p75]: ../patches/kernel-0175-sm8750-120hz-tear-and-dcs-page0.patch
[p76]: ../patches/kernel-0176-sm8750-120hz-dcs-lp-and-mafr-probe.patch
[p78]: ../patches/kernel-0178-sm8750-scanout-ownership-and-refresh-match.patch
[p80]: ../patches/kernel-0180-o2-latched-timing-and-ca-step.patch
