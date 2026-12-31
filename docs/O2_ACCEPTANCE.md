# 小米 15 Pro 的 GPU、120 Hz 与 LTPO 验收

**整体验收未通过。** [f9a8e52 六轮上机复核与定向复测](O2_DEVICE_F9A8E52.md)更新了以下历史状态。 复核起点为 `port/iphone17promax` 的 `a71f8c4`。以下真机数字仅转录[历史分阶段记录](O2_120HZ_TRIALS.md#历史分阶段记录各行对应不同提交结论限于列出的观测)，本次未取得这些轮次的原始逐帧文件或独立仪器数据。本表保留 0195、0196 首次上机前的判据。

| 验收项 | 现有证据 | 还需要什么 |
|---|---|---|
| GPU 与 Metal | Adreno 830、AnnibaleMetal、DCVS、回收、IB 分批和 QSEED 的宿主回归。旧版 `a46e328` 观察期未报 GPU/SMMU 错误 | 同一负载下 GPU 提交至完成分布、IFPC 驻留、实际电流和热稳态，验证 GPU 供帧能力 |
| 普通 120 Hz | `a46e328` 两个 12 间隔窗口为 99,559 和 99,543 µs，扫描校准 8,299 µs，约 120.50 Hz。`c748fa6` 单独测过面板 120、CA 60 和定时恢复 60 | 新版需重测校准、独立 TE 和恢复。默认仍为 60 Hz |
| 60 Hz 同步 | `52e37b5` 记录 769 次锁存 | 原要求至少 1,000 个编号 swap，逐 ID 对照及 CA 消费未证实 |
| 120 Hz 呈现 | `a46e328` 记录 2,561 次锁存，打印时丢弃与估算回退均为 0，FrameInfo 发送 2,561，峰值 119 swaps/s | 累计 2,579 个交换与最后一次锁存打印相差 18，差值不直接计为丢帧。须补连续 60 秒每秒 ≥118 张不同内容，至少 7,080 张。单秒峰值不能外推 |
| 流畅度与拖影 | 有主观流畅记录。手动模式 278 个监测窗口正常，允许静止时 0 帧 | 同场景逐帧间隔、P99、重复及迟到率、输入至光学响应，独立观察拖影与撕裂 |
| LTPO | [O2 原厂对照](O2_120HZ_PORT.md)中对过普通 60/120 切档表。面板单测 120 秒后回切，联合模式按需发送 | **自动变刷未实现、未验收**。停发 CTL_START 不能证明面板降频。还缺本机 idle/auto、MAFR、ROI、亮度和唤醒时序证据 |

## 代码核查与修复

行号相对于锁定内核应用至 0196 后的 `upstream/kernel/`。补丁按顺序生成，旧补丁保留。未改变 GPU 频表、GMEM、Panel DCS 表、显存映射、产品身份或默认启动参数。

| 风险 | 代码位置与验证 |
|---|---|
| P1 未确认空闲就提交或释放 | [0195](../patches/kernel-0195-o2-fail-closed-manual-scanout.patch) 的 `drivers/board/dpu_sm8750.c:732,919,1003,1282` 处理不可读状态、MDP/DMA 忙、CTL_START 残留、时钟丢失和暂停失败。超时不再继续 kick。验证单帧推进、32 位回绕、跳变和 TE 后启动。TX 故障锁止后冷启，不能保证恢复画面 |
| P1 退出卡住、失温未察觉 | `drivers/board/backlight.c:622` 与 `dpu_sm8750.c:2139` 在停核退出阶段走只读路径，避免等待可能由已停 CPU 持有的互斥锁。常规路径仍串行访问。`drivers/board/thermal.c:288,313` 和 `dpu_sm8750.c:1515` 检查样本年龄、零值与首次采样宽限。500 ms 采样时，达到 1,500 ms 未更新触发保护。温控线程有更新但传感器固定常数仍需独立复核 |
| P2 平均值掩盖长间隔 | `dpu_sm8750.c:1328` 在启动的两个手动窗口中逐拍检查约 0.5～1.5 个 120 Hz 周期。宿主注入 14 ms 与 2.6 ms，平均 8.3 ms 仍拒绝。该保护仅检查校准，未测长期物理刷新 |
| P2 新图层等待与卡顿归因 | [0196](../patches/kernel-0196-opt-in-surface-write-wakeup.patch) 的 `drivers/iokit/BoardGPU.cpp:390–411,2376` 与 `MiniIOMobileFramebuffer.cpp:2711` 在新图层写入标记未推进时，可用同一 GPU 锁检查条件、释放锁睡眠并按 surface 唤醒。每层使用原 33 ms 预算，误唤醒不延长截止时间，保留 GPU 完成与缓存同步。锁竞争、调度延迟仍可超出预算。多层可叠加，效果需 A/B |
| P2 验收误判 | `MiniIOMobileFramebuffer.cpp:2574–2646` 统计闭合秒内实际锁存、估算、丢弃、入队超时、等待和等待后仍未更新的图层。跨桶间隔计入后一桶。下一次事件才打印，静止不增设定时器。原累计值约每 256 次才打印，FrameInfo 发送成功不能证明 CA 已消费 |

`BoardGPU.cpp:2131` 的 256 IB 路径和 `drivers/board/adreno_gen8.c:2231` 的 GMU 参数保持原开关。没有提交队列、GPU 忙时与温控的同窗实测，无法把帧抖动归因到频点。`dpu_sm8750.c:845` 是历史探针，不作为 LTPO 控制器使用。动态切档前须从本机运行树及原厂切换记录核对模式、命令与回退，独立观测静止降频、触摸升频、亮度变化、锁屏唤醒和热回退。面板 TE 也可能固定，需同步面板侧测量。

## 可复现回归

仓库根目录，锁定源码已同步。测试提取实际驱动函数，寄存器、锁交接与时钟由宿主模拟。

```bash
sha256sum -c docs/PATCHES.sha256
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
bash scripts/verify-build-gates.sh --static
python3 scripts/test-gpu-phase4.py --repo . --upstream-kernel upstream/kernel
CC=gcc CXX=g++ python3 scripts/test-trials.py
CC=clang CXX=clang++ python3 scripts/test-trials.py
POWER_SANITIZE=1 CC=gcc CXX=g++ python3 scripts/test-trials.py
python3 scripts/test-power.py
python3 scripts/test-port-boundaries.py
```

[O2 故障注入](../scripts/power/o2.c)、[GPU 写入等待](../scripts/power/surface-write.cpp)和[锁存回放](../scripts/power/present.cpp)分别检查发送失败、提前发布与唤醒、7,200 个间隔和跨秒空闲。[日志负例](../scripts/test-trials.py)覆盖缺秒、错序、重复、估算、队列超时、旧图层、热回退和混合 TE/观察时间。构建标记仅检查编入情况。

## 上机交接

| 可选参数 | 默认 | 用法与回退 |
|---|---|---|
| `fb_cadence=1` | 0 | `--cadence` 仅给同步实验组增加逐秒统计。不能与短时 `--display-trace` 混用，移除即停 |
| `fb_fence_wait=1` | 0 | `--fence-wait` 仅给同步实验组启用写入通知。移除恢复 200 µs 轮询。两项均要求 `fb_latch=1` |
| `display_nognss=1` | 未传 | 既有隔离开关，新增 `--display-nognss` 在两组使用。只用于隔离 GNSS 的显示实验，移除后单独复测正常服务 |

使用已配置的 Linux 打包环境和同一提交的三份绿色 CI 产物。Windows 可在 WSL 中准备载荷，运行 `run-power.sh` 的环境须能直接访问 fastboot 和 ADB。仅使用本机私有输入，输出目录须全新。下列命令只打包，未连接手机。

```bash
export PRIVATE="$HOME/haotian-private"
export KIT="$HOME/o2-$(git rev-parse --short HEAD)"
prepare_o2() {
    python3 scripts/power-kit.py --identity "$PRIVATE/identity.bin" --fw-dir "$PRIVATE/fw" \
      --display-nognss --out "$KIT/$1" "${@:2}" && (cd "$KIT/$1" && sha256sum -c SHA256SUMS)
}
prepare_o2 trace60 --present-sync --display-trace
prepare_o2 panel --panel-only
prepare_o2 sync --panel-sync --cadence
prepare_o2 wake --panel-sync --cadence --fence-wait
```

每轮先冷启到 fastboot，确认仅一部 haotian。一次执行一行。先做基线，满足[分阶段门槛](O2_120HZ_TRIALS.md#按依赖顺序验证)后再进入下一阶段。短时 trace 留足编号 swap 即可结束采集。面板单测要求确认约 120 秒后物理恢复 60 Hz。若基线不稳或有热异常，停止高刷试验。

```bash
OUT="$KIT/sync" bash scripts/run-power.sh baseline
OUT="$KIT/trace60" bash scripts/run-power.sh experiment
OUT="$KIT/panel" bash scripts/run-power.sh experiment
OUT="$KIT/sync" bash scripts/run-power.sh experiment
OUT="$KIT/wake" bash scripts/run-power.sh experiment
```

脚本核验 SHA、提交和参数，临时 `fastboot boot` 驻留镜像，校验 RAM 内 XNUP 后启动，自动运行[只读四阶段采集](../scripts/collect-power.py)。回退时退出试验、冷启原系统，或重新运行 baseline。遇到黑屏、闪屏、触控异常、TX 故障、锁存超时、GPU/SMMU 错误、TSENS 无效或达到 95°C 立即停测。停采本身不会关机或恢复面板。

仅在已运行的 UEFI 会话中，Windows CMD 可单独采集与复核。使用本轮脚本，输出目录不可已存在。

```bat
python -X utf8 scripts\collect-power.py o2-local --once
for %F in (o2-local\*.log) do python -X utf8 scripts\review-boot.py "%F" > "%F.review.json"
```

- 取同一次启动的单份完整日志，检查 `o2_cadence`。缺记录为 null。每秒 118～126 次锁存，最大间隔 ≤12,500 µs，零估算、丢弃、排队超时和等待后旧图层，连续 60 个闭合秒才可能产生 `latch_window_candidate=true`。还要核对启动标志、FrameInfo、故障和回退。缺秒断开，重复、乱序或损坏拒绝判定。禁止拼接重叠快照。它只筛选驱动窗口，不能替代内容验收。
- 用 30/60/120 fps 编号源、独立 TE 与高速摄影交叉核对内容。在固定亮度、网络和相近起始温度下，复现控制中心下拉、连续切桌面和持续渲染。短时 `present_trace.adjacent_te_us` 只统计相邻编号的有效 TE。核对缺失、重复、释放错序和 P99，另报光学重复、迟到及拖影。逐帧日志有开销，不能与低开销长测混算。
- 比较 sync 与 wake 的 120/180/300/180 秒冷机、升温、稳态、恢复。若未触发图层等待则无法评估唤醒收益。若同负载下出现新增错帧、卡顿、热降频或电流恶化，保持新策略关闭。保留 `logs-*`、版本、SHA、动作时间轴及光学计数。原始日志仅留本机，交回脱敏的 review JSON 和复现说明，勿上传身份、固件、私有镜像或定位数据。
