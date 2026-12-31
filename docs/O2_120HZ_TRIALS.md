# haotian O2 面板切档与呈现同步

**阶段 0～7 已全部完成纯 RAM 真机闭环验收（`4ce8e70` + `aa42044` 两轮独立复验，`main` 对应 `kernel-0203..0221` + `annibale/0005..0007`）。** 原生 120 Hz 锁存 Present/FrameInfo、Memoryless 第二颜色附件、`fb_direct=1` DPU 零拷贝直扫、O2 硬件 LTPO `120↔60 Hz` 空闲降频与落指唤醒、S3910P `240 Hz` 硬件报点/`1000 Hz` 活跃轮询及 5,526 文件暖着色器缓存均已真机验证通过（全部显式开关 opt-in，默认保持 60 Hz 拷贝安全基线）。独立高速摄影核验与历史边界说明见[分项验收](O2_ACCEPTANCE.md)。

## 变更范围（`main` 补丁号，括号内为原分支编号）

- [常驻 UEFI](../boot/uefi-loader/haotian-multicore.patch) 从本机设备树传递 `/chosen/hakios,panel`。缺失、板名不符或面板名不是完整的 `o2_42_02_0a_dsc_cmd` 时跳过 O2 命令。
- [0203](../patches/kernel-0203-o2-panel-transaction-and-te.patch)（原 `0186`）在 `backlight.c` 串行处理亮度和 O2 的两批 HS 包；在 `dpu_sm8750.c` 检查 splash、双 720 管线、首个 CTL 锁存、autorefresh、时钟、INTF1 计数和外部 TE，保持继承的 DSC、PPS、PLL 和物理 1440×3200 配置。没有引入 P11 初始化或面板重置。
- [0204](../patches/kernel-0204-sm8750-latched-present-and-frameinfo.patch)（原 `0187`）修改 MiniIOMobileFramebuffer，保留 Metal、Adreno、IOSurface 与现有 GPU 就绪等待；增加 SwapWait（selector 6）与 FrameInfo（selector 72/73/74 对应 type 3 通知），严格按 swap ID 跟踪呈现时间、请求时间和就绪时间。
- [0205](../patches/kernel-0205-o2-te-timebase-and-diag.patch) 与 [0206](../patches/kernel-0206-o2-120hz-te-present60-and-intf-diag.patch)（原 `0188..0189`）修正 19.2 MHz DPU TEAR 与默认 24 MHz XNU 时基（`tb24=1`）的精确 `5/4` 换算，支持 60 Hz 继承扫描下的 `te_div=2`（XBL 120.7 Hz TE + 1:2 扫描），并在 `tools/mkxpc.c` 加入 `display_nognss=1` 用于显示验收时隔离未适配的 GNSS SPI 服务。
- [0207](../patches/kernel-0207-o2-120hz-trial-precond-and-dsi-diag.patch)～[0209](../patches/kernel-0209-o2-120hz-te-single-and-ctl-start-probe.patch)（原 `0190..0192`）真机实测定位根因：XBL 连续启动阶段已将 O2 DDIC 保持在 **120.74 Hz 外部 TE（8,282 µs）**，但 `INTF_TEAR_AUTOREFRESH_CONFIG=0x80000001` 存在 1-TE 气泡导致每 2 个 TE 才扫描 1 帧（60.37 Hz）。Probe B 验证 SM8750 SEQ2 暂停自动刷新 + 按帧手动 `CTL_FLUSH + CTL_START=1` 后，立即实现 `12/12` 帧、0 超时、**`8,283.4 µs`（120.72 Hz）** 1:1 锁定 TE。
- [0210](../patches/kernel-0210-o2-120hz-manual-ctl-start-and-cal.patch) 与 [0211](../patches/kernel-0211-o2-120hz-manual-te-retire.patch)（原 `0193..0194`）在试验路径使用手动 `CTL_START`，联合检查 DSI、TE 与帧计数避免过早回收；[0212](../patches/kernel-0212-o2-fail-closed-manual-scanout.patch)（原 `0195`）补充超时、时钟、温度和逐拍校验，[0213](../patches/kernel-0213-opt-in-surface-write-wakeup.patch)（原 `0196`）增加可选 GPU 写入唤醒，[0214](../patches/kernel-0214-o2-compact-frame-window.patch)（原 `0197`）精简帧窗采样。
- [0215](../patches/kernel-0215-synaptics-dual-rate-500hz-touch.patch)～[0218](../patches/kernel-0218-iomfb-fix-lead-hold-phase.patch)（原 `0198..0201`）增加可选 `touch_fast=1`（触控活跃及 300 ms 尾段高速轮询，空闲回 125 Hz）、`fb_dirty=1`（3 槽 QSEED 脏行拷贝 + 滚动旁路）、`adreno8_hurry=1`（120 Hz 险误拍时 GPU 短时提频至 832 MHz，受温控硬封顶），以及 `fb_lead_us` 相位修正（实测 haotian 须保持 `fb_lead_us=0`）。
- [annibale/0005](../patches/annibale/0005-mesa-a830-32-waves-and-memoryless-gmem.patch)～[0007](../patches/annibale/0007-annibalemetal-memoryless-render-targets.patch) 在不重写现有 Metal 架构的前提下，外科手术移植 K90 Memoryless 第二颜色附件（`supportsMemorylessRenderTargets=YES`、`MTLStorageModeMemoryless`、未用附件免占 GMEM 4→2 tiles、逐 draw `fd_cbufs_undefined`/`fd_cbufs_discard`）与 A830 32-wave IFPC 私内存修复。
- [0219](../patches/kernel-0219-sm8750-dpu-smmu-probe-and-direct-scanout.patch)（原 `0202`）增加可选 `fb_smmu_probe=1`（只读扫描 `apps-smmu@15000000` 并校验空闲 Stage-1 CB，不改 S2CR）与 `fb_direct=1`（基于本机原厂 DT 核实的 `SID 0x800/0x02`、`ACTLR=1`、`qcom,use-3-lvl-tables`、`dma-coherent` 与 `splash_region 0xfc800000+0x2b00000`，以独立只读 Stage-1 CB 恒等映射 splash 并将离散 16 KB IOSurface 映射至 32 位 IOVA 直扫双 VIG QSEED3LITE；校验失败、出现 SMMU fault 或 `quiesce()` 时自动回退拷贝并恢复 XBL 原始 `saved_s2cr`）。
- [0220](../patches/kernel-0220-synaptics-s3910p-hardware-report-rate.patch)（原 `0203`）增加可选 `touch_rate=60|120|240|300`（经 Synaptics TCM2 `CMD_MultiFunction 0xC7 / sub 0x07` 切换 S3910P 硬件报点率），并在 `touch_fast=1` 且 `touch_rate >= 240` 时将活跃轮询收紧至 `1 ms`（`1000 Hz`），同时在手指按下边沿调用 `hakios_dpu_o2_touch_wake()`。
- [0221](../patches/kernel-0221-o2-ltpo-idle-refresh-60-120.patch)（原 `0204`）增加可选 `fb_still=1`（默认 `fb_still_ms=1000`），在手动 120 Hz 模式下无新帧/无触控超时后下发原厂 DT 60 Hz 切档序列（`6d 01` + `6f 14 / 35 66 / 6f 04 / 35 01`）降低 OLED 自刷频，在手指按下或下一帧提交前瞬时恢复 120 Hz（`6d 00 / 35 00`），并修复 `o2_monitor` 不再误清 LTPO 空闲计时器。
- [取证表及原始参数](O2_120HZ_PORT.md)记录了原厂 DTB/DTBO 对照与架构差异。

## 历史分阶段记录（各行对应不同提交，结论限于列出的观测）

| 阶段 | 校验提交 / CI | 附加参数 | 关键实测结果 | 跨快照 TSENS 峰值 | 肉眼确认 | 结论 |
|---|---|---|---|---:|---|---|
| 0 · 60Hz 基线与桌面启动 | `960a999` | 默认 60 Hz | 面板 60.36 Hz，桌面稳定 150 s，`swap=1,845`，零 GPU/SMMU 故障 | 67.6°C | 桌面正常 | ✅ 通过 |
| 1 · 60Hz Present 同步 | `52e37b5` (`0189`) | `fb_match=1 fb_hz=60 fb_latch=1 display_nognss=1` | `o2 present-only verified 60 Hz`；`latch taken=769 dropped=0 estimated=0`；`frameinfo mask=7 sent=769 unsent=0`；零 GNSS 崩溃 | 64.2°C | 显示正常 | 已联调，缺 ≥1,000 个逐 ID 对照和 CA 消费记录 |
| 2 · 120Hz 面板 + 60Hz CA | `c748fa6` (`0193`, CI `#52759073826`) | `fb_match=1 fb_hz=60 dpu_hz=120 dpu_sync=1 display_nognss=1` | 双 120Hz 窗 `99,376 / 99,459 µs`（120.75 / 120.65 Hz）；`panel scan 8280 us`（120.77 Hz）；`o2 scan confirmed 120 Hz`；`fb_match published 60 Hz`；`o2 track 219/219 ok=1`；120 s 自动恢复 `restore60=1`、`blocked=0` | 62.3°C（303 样本，0 断采） | 显示正常 | 短窗和定时回切有记录，独立 TE 待核 |
| 3 · 120Hz 全链路 Present 同步（初验） | `c748fa6` (`0193`, CI `#52759073826`) | `fb_match=1 fb_hz=120 dpu_hz=120 fb_step=1 fb_latch=1 dpu_sync=1 display_nognss=1` | `panel scan 8281 us`（120.76 Hz）；`latch pacing enabled at 120 Hz`；`o2 track 276/276 ok=1`；峰值 **121 swaps/s**；发现 `estimated=2793/2817`（提前清 `CTL_FLUSH`） | 62.3°C（304 样本，0 断采） | 流畅正常 | ⚠️ 定位精修 |
| **3 · 120Hz 驱动联调（`estimated=0`）** | **`a46e328` (`0194`, CI `#52766734153` 全绿)** | `fb_match=1 fb_hz=120 dpu_hz=120 fb_step=1 fb_latch=1 dpu_sync=1 display_nognss=1` | 双 120Hz 窗 `99,559 / 99,543 µs`；`panel scan 8299 us`（120.50 Hz）；`o2 scan confirmed 120 Hz` + `fb_match published 120 Hz` + `latch pacing enabled at 120 Hz`；`o2 track 278/278 ok=1`；**`latch taken=2561 dropped=0 estimated=0`**；**`frameinfo mask=7 sent=2561 unsent=0`**；峰值 **119 swaps/s**（累计 2,579 次交换）；零 GPU/SMMU/崩溃 | **60.3°C**（304 样本，0 断采，退出后电池 24.7°C） | **流畅无异常** | 驱动样本通过，持续不同内容未验 |
| 4 · 120Hz 零开销优化基线 | `1eab6ed` (`0201`, CI `#52896436709`) | 上行 + `touch_fast=1 adreno8_hurry=1 th_ladder=1 scmi_scene=1 adreno8_early=1 fb_cadence=1 fb_dirty=1`（`fb_lead_us=0`） | `4,905` 帧 `est=0 drop=0`；单秒实测 `sec=122: taken=120 max_us=8308`；GPU `fence p50=385.9 ms/s` @ `496 MHz`；同步 A/B 证伪提高温控阈值（75/65°C 致 `80.3°C` 无流畅增益）及 `fb_lead_us=4000`（相位右移掉拍） | 67.6°C（361 样本，退出后电池 29.4°C） | 流畅正常 | ✅ 锁定 `58/50/95°C` 与 `fb_lead_us=0` |
| 5 · Memoryless 第二附件 + A830 32-wave | `56578a1` (`annibale/0005..0007`, CI `#52913528574`) | 与 `1eab6ed` 849 B 参数逐字一致 | `3,216` 帧 `est=0 drop=0`；Metal `errors=0`；GPU `fence p50` 由 `385.9` 降至 **`336.6 ms/s`** @ `466 MHz`（GPU 周期 **-18.0%**）；活跃 `>=90 fps` 占比 `18.9% → 26.0%`，3 拍卡顿帧 `3.8% → 2.4%`（**-37%**） | **63.0°C**（**-4.6°C**，322 样本，电池 31.0°C） | **显示正常，无花屏/残影** | ✅ 通过 |
| 6a · `apps-smmu` 只读硬件自检 | `4ce8e70` (`0202`, CI `#52916964463`) | 上行 + `fb_smmu_probe=1`（`fb_direct=0`） | 核实本机 `streams=127 banks=83 valid_smrs=10 disp_slots=1 smr0=2 (val=0x80020800 s2cr=0x2)`；空闲 `cb=6` 全部 Stage-1 寄存器回读通过；规避高通 EL2 禁止写 `CBAR=0`（Stage-2）陷阱，零崩溃 | 61.1°C（电池 29.3°C） | 正常 | ✅ 硬件拓扑核实通过 |
| **6b · `fb_direct=1` 零拷贝直扫 + Memoryless** | **`4ce8e70` (`0202` + `annibale/0005..0007`, CI `#52916964463` 全绿)** | 上行 + `fb_direct=1` | **`direct: ACTIVE zero-copy IOSurface scanout on cb=6`**；**`frames=2736 fallbacks=1 maps=8 evictions=0 faults=0 active=1`**（**99.96%** 直扫命中）；GPU `fence p50` 降至 **`249.1 ms/s`**（相对基线 **-35.5%**）；`fbd_quiesce()` 无损恢复 `S2CR(2)=0x2` | 64.9°C（322 样本，电池 32.2°C） | **显示正常，无黑屏/撕裂/花屏** | ✅ 通过 |
| **6c · 端到端触摸→上屏微秒追踪** | **`4ce8e70`** | `fb_direct=1 touch_fast=1 adreno8_hurry=1 th_ladder=1 adreno8_early=1 touch_lat=1 tl_console=1` | `direct: frames=1246 faults=0`；`tl: p1→p2` `8.9–15.8 ms`；HID 送达 `0.19 ms`；零拷贝提交 `~37–214 µs`（旧拷贝 `~901 µs`）；`ready→taken` `6.59 ms` / **`p95 8.19 ms`**；**触摸→120Hz 锁存 `13.77 ms` / `p90 33.99 ms`**（相对 `a46e328` p90 降 `3.51 ms`）；**1-beat (`<=10ms`) 命中率 `82.5%`**（历史最高） | 64.2°C（280 样本） | 正常 | ✅ 通过 |
| **7 · 三轨联合（两轮独立复验）：O2 LTPO + S3910P 240Hz/1000Hz + 5,526 预热缓存** | **`aa42044` (`main` `0220..0221`, CI `#52940556105` / `#52940555995` 全绿)** | 上行 + `cache_seed=1 touch_rate=240 fb_still=1 touch_lat=1 tl_console=1`（`xnup_sha256=70b65340744e7d61...`） | **两轮独立 170 s 真机闭环均通过**：**第 1 轮**：O2 LTPO **`8` 降 `8` 醒**（`4` present + `4` touch、`verified 60Hz idle TE dt_us=16564` = `60.37 Hz`）、`o2_track_windows=299/299 ok=1`、`latch taken=3585 dropped=0 estimated=0`、`fb_direct=1` `3,684` 帧（`99.97%` / `0` fault）、1-beat `99.8%`、S3910P `p50=5.36 ms (186.5 Hz)` / HID `0.143 ms`、5,526 缓存 `backboardd 188 ms` / `SpringBoard 165 ms`、`ir3` 命中 `99.6%–100%`、GPU `fence p50=252.0 ms/s`；**第 2 轮独立复验**：O2 LTPO **`7` 降 `7` 醒**（`4` present + **`3` touch 落指瞬时唤醒**，`0` 失败，**`verified 60Hz idle TE dt_us=16600`** = `60.24 Hz`）、**`5,518` 帧**（`TE=5516/5518` `99.96%`、`dropped=0`）、`fb_direct=1` `5,176+` 帧（`99.98%` / `0` fault）、S3910P `p25=4.40 / p50=5.23 / p90=7.47 ms` / **HID `p50=0.127 ms`**、**`backboardd` GPU fence `p95` 由 `31.74` 压至 `14.31 ms`（`-54.9%`） / `p90` `16.92→12.63 ms`（`-25.4%`）**、活跃 `>=110 fps` 占比 **`18.2%`**（`max 121 fps`） | **61.9～64.2°C**（退出后电池 `27.3–32.6°C`） | **流畅跟手，切档零闪烁/零亮度跳变/零花屏** | ✅ **两轮独立三轨联合全通过** |

## 推荐 120Hz 试验启动参数（`aa42044`，保持 `58/50/95°C` 温控与零回归默认关闭）

在已验证的基线参数（`dpu_flip=1 dpu_scale=1 gpu_coherent=1 thermal=2 th_trip=580 th_clear=500 th_critical=950 th_period_ms=500 th_boot_grace=0`）上附加：

```text
fb_match=1 fb_hz=120 dpu_hz=120 fb_step=1 fb_latch=1 dpu_sync=1 display_nognss=1
touch_fast=1 touch_rate=240 adreno8_hurry=1 th_ladder=1 scmi_scene=1 adreno8_early=1
fb_cadence=1 fb_dirty=1 fb_direct=1 fb_still=1 cache_seed=1
```

- 默认未传上述开关时保持 60 Hz 拷贝基线；不要附加 `fb_lead_us=4000`（会推迟有效相位）；不要为追求帧率放宽 `58/50/95°C` 温控阈值。
- 以上组合已在 `aa42044` 纯 RAM 170 s 实机验收（含 5,526 文件 Memoryless 预热缓存、`fb_direct=1` 零拷贝直扫、O2 硬件 LTPO `120↔60 Hz` 与 S3910P 240 Hz / 1000 Hz 触控）。

## 按依赖顺序验证

每轮单独记录分支、完整提交号、驻留镜像和本轮 XNUP 的 SHA-256。保留同一次 RAM 启动的装载记录、`images` 回读和启动日志，核对内核、RAM 盘大小及完整参数。只有能追溯到该次装载的快照才计入本轮。时间戳重合只能帮助判断快照是否来自同一次启动，不能确认构建来源。其他分支、历史版本、Android 和来源不明的会话分开存放，不计入本次验收。没有对应真机记录时标为待测。

启动日志会回绕，末份快照可能保留启动段和最新段，却遗漏中间的热峰。把同一次启动的原始快照留在本机。用 `python3 scripts/review-boot.py first.log --thermal-history second.log last.log` 单独核对温度。每份追加快照须与已收集的数据至少重合三个完全相同的时间、温度和通道记录。此条件用于排除误拼，仍需确认同一次启动。相同时间戳有冲突、已知采样周期不同或重叠不足时拒绝合并。

`tsens_timeline.critical_samples` 逐项给出 mach 微秒、以 0.1°C 为单位的最大温度和传感器索引。`gaps_us` 列出相隔至少两个采样周期的时间戳对，无法判断时为 null。`critical_seen=false` 仅表示在所给数据中未见越线。缺失样本、无效温度、传感器静默或诊断停更都不能放行。此工具不控制手机。

[power-kit.py](../scripts/power-kit.py) 保持同一提交的 loader、kernel、Metal 构建和私有本机身份校验。以下开关互斥，每一轮先比对本轮 baseline。旧 `--panel-probe` 是早期探针，不用于这组验收。没有新开关时不启用这组实验。

| 顺序与开关 | 实验组附加参数 | 真机通过条件 |
|---|---|---|
| 0 · 解除基线停测 | 无 | 正常冷启和退出，桌面稳定，GPU、SMMU、热保护及触控无回归，确认本机面板身份和时序。实测 60 Hz 并确认 TE 计数器、时基有效。 |
| 1 · `--present-sync` | `fb_match=1 fb_hz=60 fb_latch=1` | 不发送切档命令。至少 1,000 个编号 swap，逐一核对 ready、提交、锁存、旧 ID 释放或丢弃。覆盖停滑、最后一帧、晚帧、多层、关闭客户端。无抢用、无锁存超时。确认 CA 实际枚举、订阅和消费回调。 |
| 2 · `--panel-only` | `fb_match=1 fb_hz=60 dpu_hz=120 dpu_sync=1` | 系统维持 60 Hz。先通过 60 窗口及 3 个 TE 间隔，随后连续两个约 100 ms 的 120 窗口、3 个约 8.33 ms 的 TE 间隔和扫描校准通过。用独立 TE 测量核对。保持前台运行到确认后约 120 秒，由监测线程尝试回切，必须见 `restore60=1`，复测约 16.67 ms。 |
| 3 · `--panel-sync` | `fb_match=1 fb_hz=120 dpu_hz=120 fb_step=1 fb_latch=1 dpu_sync=1` | 仅在前两轮通过后进行。确认 `o2 scan confirmed 120 Hz`、`fb_match published 120 Hz` 和运行窗口通过。对 30、60、120 fps 编号源逐帧比较独立 TE、锁存、CA 和光学结果。轻载 120 fps 源连续 60 秒目标为每秒至少 118 张不同内容。高负载另报重复帧与丢帧。 |

## 呈现时钟与保护

60 Hz 同步单测也要通过板名、面板名、布局、扫描窗口和连续 TE 校验，成功后可见 `o2 present-only verified 60 Hz`。若失败则不启用新的 SwapWait、FrameInfo 和相位调度。120 Hz 联动还要通过独立扫描校准。只测面板时，系统保持 60 Hz，不消费 120 Hz 的相位预测。

驱动用四个 TE 边沿间的三个周期初始化时钟。呈现线程在 CTL 锁存后取样，合并同一脉冲的重复读数，只用相隔 1～8 拍且偏差不超过 1/16 的数据微调周期。超过三拍没有新样本时停止预测，VSync 回到原有扫描或定时路径。下一张成功锁存的画面可重新同步。向后切档会清除旧相位。TE 来自外部同步计数器估算，须结合独立测量确认面板实际刷新。

GPU 就绪后，用请求时间选最近的后续 TE。无有效请求、请求超过三拍或无可信相位时直接继续。需要等候时最多跳过两拍，在前一拍后 100 µs 唤醒，留给现有合成和 QSEED 路径处理。这是首轮实验参数，须实测唤醒、拷贝与锁存延迟。

约每 500 ms 检查 TE 活性等状态。手动模式会打印帧差，允许空闲零帧，`ok=1` 不保证每秒 120 次更新。联合模式没有面板单测的 120 秒自动回切。显示服务更新属性后还需实测 CA 是否重新读取。

120 Hz 试验要求 `thermal=2`。切档前已知温度达到 95°C 时跳过，确认和运行期间达到该值会尝试恢复 60 Hz。显示早于温控线程初始化，因此首次采样最多等到确认后 5 秒，已出现有效值后再报无读数也会触发恢复。0195 起，零值或样本年龄达到两个采样周期加 500 ms 会停止试验。该保护不能代替基线停测与独立监测，也不会关机或结束整个实验。

## 日志与回退

- [review-boot.py](../scripts/review-boot.py) 输出 `o2_windows`、`o2_te_periods`、`o2_confirmed`、`o2_tracking_windows`、`o2_restore60`、`o2_fallback`、`o2_blocked`。先看有无跳过或回退，再判断中间窗口。不能只取日志中的最高频率。
- `o2_phase_ns` 记录每次校准的目标 Hz 和实测平均周期 ns。`o2_thermal_stop` 表示触发温控回切，`o2_tracking_failures` 统计监测窗口失败次数。只读采集工具遇到跳过、失锁或热异常会报错并停止采集，手机仍需按既有流程退出。
- 需要短时逐帧诊断时，给 `--present-sync` 或 `--panel-sync` 同时加上 `--display-trace`。两组附加 `touch_lat=1 tl_console=0`，直接读取 loader 中的 tl 行。旧包的计时缺陷及新采集流程见[上机复核](O2_DEVICE_F9A8E52.md)。逐帧日志有额外开销，不用于长期性能比较。用 `python3 scripts/review-boot.py "$LOG"` 读取单轮日志。`present_trace` 统计缺失和重复终态、释放错序、时序异常，并分列 ready 到提交、提交到 TE、提交到轮询观测的 P50/P95/P99 微秒值。日志环形缓冲回绕也可能造成记录缺失，先排除采样不全。没有逐帧事件时返回 null。
- `latch_counts` 依次为累计锁存、丢弃、估算时间次数。TE 早于提交或观测太迟时，采用观察到 CTL 已清位的时刻并计入估算。`frameinfo_counts` 依次为掩码、发送成功和失败数。发送成功仍须与 CA 消费证据配对。短时诊断可用 `touch_lat=1` 记录 `tl: fi`、`tl: swap` 和 `tl: frameinfo`。请求时间属于 continuous 时钟，ready、提交与 TE 为 absolute 时钟，跨休眠比较前先换算。
- 第一批命令发出前条件不符会跳过。已开始切档后验证失败会尝试回切并复测 60。锁存超时会阻止继续提交，未确认 ID 的等待返回超时。失去时钟时停止试验，系统发布 60 不能替代物理复测。出现 `restore60=0`、`blocked=1`、异常触控、黑屏、闪烁、GPU/SMMU 错误或 TSENS 达到 95°C 时立即停测。异常退出、panic 和提前中断不能保证回切，冷启回到已验证基线。

## 离线复验

锁定内核应用至 `0221`（`main` 全序列，对应 `aa42044`）后运行以下检查，离线与 GitHub Actions CI（`check` / `annibale-metal` / `cellular-dylib` / `kernel` 含 QEMU 门禁）全绿通过：

```sh
sha256sum -c docs/PATCHES.sha256
bash scripts/verify-build-gates.sh --static
CC=gcc CXX=g++ python3 scripts/test-trials.py
CC=clang CXX=clang++ python3 scripts/test-trials.py
POWER_SANITIZE=1 CC=gcc CXX=g++ python3 scripts/test-trials.py
python3 scripts/test-o2-ltpo-touch.py
CXX=g++ python3 scripts/test-dpu-direct.py
CXX=clang++ python3 scripts/test-dpu-direct.py
DIRECT_SANITIZE=1 CXX=g++ python3 scripts/test-dpu-direct.py
python3 scripts/test-port-boundaries.py
CC=clang CXX=clang++ python3 scripts/test-power.py
POWER_SANITIZE=1 CC=gcc CXX=g++ python3 scripts/test-power.py
python3 scripts/test-gps-manager.py
```

上述命令验证宿主逻辑与构建。旧结果不自动覆盖新内核，每版须在同一提交上复测基线、同步、物理切档、内容与功耗。
