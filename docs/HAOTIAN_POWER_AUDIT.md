# haotian / SM8750 性能与功耗审计

基线为 port/iphone17promax 的 cb9235e。下文驱动行号以 f6255b6 上顺序应用 kernel-0001…0149 的 upstream/kernel 为准。所有真机结果均为 **PENDING_DEVICE_TEST**。假定使用 AnnibaleMetal，保留原 governor、启动配置及固件表。未接入第二个用户态调度器。

## 风险与决策

|优先级|证据与边界|处置|
|---|---|---|
|P0|尚未复现新的不可启动、DMA 生命周期破坏或热保护失效。loader 的 0143 身份、0144 引导页表、0145 内存窗口保持原样。|宿主通过不能证明设备启动，未放开内存窗口。|
|P1|drivers/board/scmi_perf.c 中 governor 先采样 cap 再获取锁，原热控遇到事务中的 UINT32_MAX 会跳过写入，旧投票可能覆盖新 cap。LIMITS_GET 成功分支未保存 firmware 下限。|0148 在 373、778–785、821–826 保存下限、串行发布上限并在 LEVEL_SET 与 FastChannel 前统一重夹。未知状态重试。通道错误时 FastChannel 写入仍不能证明硬件实际频率，见 282–305。|
|P1|thermal_core.h 的 th_next_step 在每次达到 trip 时累加一级。脚本 scripts/pack-darwin26-boot.sh:1501–1538 的 metal=2 设 580/500/950、500 ms、grace=0。固定 580 时最终到最深档，短表域还会先见底。历史 busy 见 EVIDENCE_LEDGER.md H-171.4。|0149 可选 th_ladder 采用有界目标和按域比例映射。72% 是最忙 CPU 的采样值，无法单独证明热因果或升频可降低能耗。|
|P1|drivers/iokit/BoardGPU.cpp:2128–2177 在等显示读完和公平等待时释放锁，期间 clientClose 可置 fClosed。|0148 两处重验关闭、故障、ready 状态，走统一 out 释放四个数组。回收自身已有 1315 和 1479 的关闭保护。|
|P2|0146 对一次等待直接除 NSEC_PER_MSEC，并在第二遍清掉第一遍计数。24 MHz 下 50 ms 的 120 万 ticks 被报告为 1 ms。|0148 的 BoardGPU.cpp:1416–1508 先换纳秒、累计两遍释放量，客户数保留最后快照。实际超时判断在 306–379 已经换算，无需加长等待。|
|P2|drivers/board/adreno_gen8.c:2319–2340、2498–2595 原 16 ms 窗口内仅触控能提前投票。HFI ACK 泵也可消费退休消息。|0149 可选 adreno8_early，长提交用实际 SOP/EOP 提前选择 OPP，保留快速触控投票期间的样本，更紧的 cap 在下次可投票回调先处理。|
|P2|drivers/board/net.c:336–379 原每个接口空闲仍每 2 ms 轮询。arch/arm64/kernel/psci_smp.c:78–81、326–394 的 Prime CL5 最小驻留 9144 µs。|net_idle=1 保持活动期八批 drain，静默后线程阻塞 0.5/2/15 ms。15 ms 取自本机 wifi_sm8750.c 原有退避，首包可能变慢。|
|P2|wifi_sm8750.c:918–936 的 plat_log 将 mgmt rx 经 hakios_say 送日志。K90 annibalemetal_commandbuffer.inc:105–188 每进程心跳、250 ms 看门狗。|wifi_quiet=1 保留前四次及二次幂次日志，仍执行恢复回调。metal_quiet=1 只把心跳与 timing dump 聚合到 10 秒，不改变故障监视。kern.bootargs 不可读时保持原行为。|
|P2|annibale/0003 遇到 CHIP_ID 0 和 UUID none 仍生成键。|0004 在 annibalemetal_stitch.inc 的 rw_air_cache_key 返回 nil，无法确认身份时绕开共享 AIR 缓存。|
|P3|0066 的早期参数与 adreno_gen8.c:2118–2125 的旧注释已过时。|以 2042–2069、2231–2287 实际宏和解析结果为准。|

### 吞吐与持续功耗边界

* 0067、0079、0084、0087、0101、0110、0123 叠加后，gen80000 固件见 adreno_gen8.c:776–778，芯片和 12 MiB GMEM 见 1953–1954。0x04 参数优先使用 g_a8_opp_count，832 MHz 只是基础表顶及异常回退。仅已识别扩展表允许 14 档。投票为 HFI 30 的 OPP 和匹配 DDR bus，ACK 失败停止后续调频。未改变电压或硬件频表。
* 0147 的 gpu_ib256 默认关。BoardGPU.cpp:2104–2125、2279–2310、2415–2431 与 adreno_gen8.c 的 adreno8_gpu_submit_prio 同槽按 64 拆包，每包最多 200 dwords，长度字段 8 位。失败前缀保留 fence，不重放已发布内容。脚本 1432–1453 在 metal=2 下 IFPC=1、preempt=0、drain=0；显式 drain 可等约 20 ms。队列满 2 秒和深度无进展 30 秒是故障上界，仍可能占用全局锁。没有硬件队列并发证据前不在半发布时解锁。
* GPU_PUSH_AGAIN_MS=16 只适用于 seed 未变且未被该客户端映射的普通表面，快照按写入标志刷新，保留 barrier。BoardGPU.cpp:710–712 为每客户 256 MiB/512/60 s，另有 847–882 的动态清理。adreno_gen8.c:2872–2910 默认跳过映射全 ASID 刷新，解除映射仍要求范围同步。失败时 dropKept 保留引用和 VA。最大连续空洞、lost、refused 由 NO_RANGE 输出，不用池总字节推断连续可用空间。
* XNU 的 EL0 时间读取模拟及近似计数见 kernel/patches/0002-platform-arm64.patch:1096–1102、1330–1333，drivers/board/cpufreq.c:731–744 输出差分。用户态 rw_now_us 和 rw_ticks_us 是计时调用点，未获得按进程陷入归因。cputop.c:115–128 只报告 CPU 时间。不同步修改 EL0 时钟比例或关闭陷入。adsp_sm8750.c:2295–2297、modem_sm8750.c:9182、synaptics.c:999 分别存在音频短周期、4/16 ms、8 ms 轮询，cell.c:568–571 由 net_thread 驱动 IPA。音频、触控与基带协议时限待实测，保持原值。
* scripts/build-annibale-metal.sh:24–30、65–136 固定 c8102945、3b33f375 和 Mesa 26.2.5。0001/0002 降低重放与编译队列 QoS，前台仍可接手编译。实际补丁后 Mesa src/freedreno/ir3/ir3_disk_cache.c:82–134、145–187 使用 renderer、Mach-O UUID、driver flags、序列化 NIR、波宽、options、stream output、variant key 与 binning。AIR 键另含 bitcode、函数名、常量、descriptor 和环境选项。0777/0666 是既有跨 UID 共享约定，构建 grep 不能证明有效权限、写入完整性或命中率。未知来源缓存不作为可靠输入。

## 试验开关与回退

所有新策略仅值 1 启用。逐个通过原打包脚本的 --extra-args 加入，每次只改变一项。先以相同调试启动方式验证基线。不要重复已有参数。新策略关闭后 0148 的正确性修复和 0004 的无身份缓存保护仍在。完全回退可使用 cb9235e 的成套内核、Metal 与载荷。

|场景|输入与控制|
|---|---|
|A 待机|scmi_scene=1，最忙 CPU 小于 150‰、无连续换帧且触控过期，下一次 governor 采样直接回域下限。IFPC 仍由原 adreno8_ifpc 控制，冒烟通过后 GMU_HOST2GMU_SET bit31 释放 OOB。空队列是进入机会，不承诺驻留。|
|B 轻载|沿用 750‰ 目标，Prime 在 375–450‰ 轻载段限制为半跨度。|
|C 触控|input.c:209–215 的最后事件启动原 300 ms CPU 窗口，非 Prime/Prime 下限 25%/30%。GPU 原 350 ms、OPP 7，adreno8_boost_ms 可从 0 到 350 逐步试验。窗口按最后事件续期。|
|D 渲染|MiniIOMobileFramebuffer.cpp:1557、2937 的 swap ACK 连续两个 30 ms 采样窗达到每 33 ms 一次，且 CPU 峰值或 19.2 MHz 退休工作量达到 450‰，非 Prime 供给下限提高至跨度 75%。这是送帧代理量，fb_console_keep=1 时无效。adreno8_early 独立使用 4 ms 最小评估间隔、原 7500 µs 目标，轻载回落等待从 300 改为 150 ms，仍须有回调。|
|E 热恢复|th_ladder=1 在 SCMI 热控启用时有效。设 B=trip−clear，trip 起按 (T−clear)/(2B) 向上取整，通常每次加一级，在 trip+B 或 critical 立即全限，窄表取整可能更早全限。冷却迟滞 B/4，连续两个有效样本才退一级。无读数保持，传感器失联禁止放宽。grace 如显式配置则线性收回原增量，critical 不插值。scmi_scene 检测到限频即撤销 CPU 场景下限。|

参数来自当前板级代码的 150/750‰、GPU 450‰、SWAP_NEW_MS=33 和现有热带宽。75% 供给、半跨度、两窗以及四分之一带宽均为试验选择，未经标定。先对比开关 0/1，若需再调，可在宿主模型中试 2–4 窗、供给 50–75%、迟滞 B/4–B/2，复测后再考虑设备。禁止为消除 cap=0 而绕过临界保护。

## 回归与证据

按仓库根目录执行，前两步要求新同步的干净锁定树。已应用补丁且加入设备包的工作目录可直接执行最后两步。

```sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
python3 scripts/test-gpu-phase4.py --repo . --upstream-kernel upstream/kernel
python3 scripts/test-power.py
```

* 本地重放 check.yml 主任务，原 154 和新 156 个补丁均通过顺序检查及应用。历史 workbench/run.sh 有 100755/100644 模式警告。产品 39/39、自测 25/25、启动接口 193/193、内存 36/36、GPU 36/36、载荷与记录、缓存、USB 两套、ShellCheck、设备生成、loader.efi 反汇编与产物接口 204/204、OpenDuet -Werror 均通过。定时 pins 独立失败，kernel f6255b6269 → af2c28996a，参考 K90 aca2995634 → 9c4ad31dae，未改锁。当时尚未执行 macOS 构建，后续三项绿灯见 [验证手册](POWER_HANDOFF.md)。
* verify-build-gates.sh:37、190–201 和 test-gpu-phase4.py:102–132 主要查字符串。后者 70–89、169–175 有独立 Python 模型，无法捕获真实计时或二次扫描丢计数。新增脚本抽取实际 C/C++ 函数和头文件，GCC、Clang 均通过。12 级固定 580 的宿主测试得到 legacy step=12、ladder=6，示例 8 级域 cap=4。另测 1–64 级、阈值噪声、静默、冷却、旧投票竞争、两套 GPU 表、负 ACK、1–256 IB 每个失败位置、24 MHz 回收、关闭重入、解除映射失败。硬件、并发交错与 IFPC 资格用模型替代，未执行真实 XNU 线程或固件。
* Mesa tar SHA256 通过，构建脚本至第 136 行（含所有零 fuzz 补丁）通过。采集器用模拟 loader 验证 780 秒、30 次快照，仅 info/log。未连接 adb 设备。

## 四阶段只读采集

已有 UEFI000001 在线且已运行 Darwin 时使用，见 docs/BOOT_CHAIN_INTERFACE.md:149–156。调试载荷预置 `diag=1 diag_sec=1800 diag_period_ms=1000 cputop=10`。先等首条 diag。相同七核调试形态对比，不能与八核自动启动混算。原始日志仅留本地，分享前脱敏。

```sh
adb -s UEFI000001 shell info
adb -s UEFI000001 shell log | grep -Ei 'diag:|scmi-|cputop:|timer reads trapped|batt8750|mgmt rx|tl: cnt|ir3 cache|NO_RANGE|adreno8:|panic'
python3 scripts/collect-power.py "work/power-$(date +%Y%m%d-%H%M%S)"
```

按终端提示执行 120 s 冷机静置及阅读滑动、180 s 固定负载升温、300 s 同一负载、180 s 退出恢复。脚本只读日志，负载由测试者操作，出现异常应立即手动停载。快照可能重叠，按启动时间和日志顺序去重。温度仍明显上涨时不能把第三阶段标为稳态。

验收门槛为预先拟定的工程标准，均 **PENDING_DEVICE_TEST**。同亮度、环境、网络、缓存和供电条件各重复至少三次。

1. 启动、换帧、触控、音频、联网正常。panic、GPU/SMMU fault、HFI NACK、NO_RANGE、显示损坏或热保护失效任一出现立即停载并回退新增项。
2. 同负载比较 diag 的 step、cap、busy 与 scmi-scene 差值。超过一整个热采样周期仍高于 cap，或低于 clear 且传感器正常超过 2×most+2 个采样仍未清零，回退 th_ladder。达到 critical 必须立即进入全限。稳定在 trip 附近时，连续 30 s 最低档且 busy≥70% 视为未解决，先查 cputop 与真实热源。
3. 以相同帧时间跟踪源比较 P99 不高于基线、1% Low 不低于基线，交互触控结束后不应持续无负载 boost。swap、心跳及投票不能代替呈现时间，缺帧跟踪就不判通过。静置比较 c4/cl5 增量、trap/s 和 battery_sm8750.c:249 的有效放电电流绝对值、电芯温度，要求静态电流与稳态温升均不高于对照，不能用 TSENS 代替电芯。缺数据保留待测。
4. net_idle 首包 P99 增量超过 15 ms 或丢包、语音异常即关闭。wifi_quiet 与 metal_quiet 应降低对应日志量且保留错误。跨 UID 冷热启动比较 ir3 hits/stores、首帧及渲染一致性，禁止用采集脚本清缓存。UID 不可读写、缓存错图或冷启动回退时停用试验包。

## 第二轮静态复查

以下仍按顺序补丁后的 upstream/kernel 定位，优先用相同七核启动及 cputop 对齐时间窗。候选调用次数与耗电均待测。

|级别|调用位置与观察|上机核对|
|---|---|---|
|P1 默认三槽限制（0150 前）|drivers/board/dpu_sm8750.c:129–133、335–420、856–899 和 drivers/iokit/MiniIOMobileFramebuffer.cpp:2638–2729。目标 Q21 计算可分 660+660、每侧重叠 2 列，但最小帧 15,143,040 B 超过 13,631,488 B，三帧超出 43 MiB 共 340,352 B。硬件入口会返回 NULL。|核对合成回退、DPU scaled 计数、中心缝和帧时间。保留槽位保护。|
|P2 待核|drivers/board/synaptics.c:488–505、752–763、989–999 和 userland/userland/src/inject26.c:396–397。固件上限优先，归一化除以 65535。|两逻辑尺寸宿主逐轴单调，截断误差至多一个逻辑单位。物理边缘、抬手和长按仍需定位。|
|P2 待核|drivers/board/adreno_gen8.c:2631、3082、3108、3205、3426、3431 可见 100 µs 延迟。BoardGPU.cpp:306–379 校正等待时间。|按 HFI、队列背压和 fence 等待分组，区分启动和稳态，避免把超时上界当平均开销。|
|P2 待核|userland/userland/src/inject.c:1221、1271、1309、1330、2095、2163 和 inject_sb.c:100、inject_media.c:368–376、eagl.c:207 读取绝对时钟。|分开静置、触摸、媒体与渲染，对齐 cpufreq.c:731–744 和 cputop。读取、自身忙度与陷入来源不是一一对应关系。|

复现入口为 `python3 scripts/test-port-boundaries.py` 和 `CC=clang CXX=clang++ python3 scripts/test-power.py`。静态门禁仅证明路由和标志存在，不能验证实际频率、能耗或设备时序。

## 0150 后的显示路径

本节行号以应用 0150 后的 upstream/kernel 为准。旧三槽的容量结论依然适用于默认路径。新路径已在宿主验证可提交完整帧，未验证真实上屏。

|位置|边界与证据|
|---|---|
|drivers/board/dpu_sm8750.c:673–678、775–839|固定 0xFC800000、1440×3200、5760 B 行宽、双 VIG 和受管内存排除检查。复用 0xFC800000、0xFDA00000，后者映射 18 MiB，结束于 0xFEC00000。单帧以实际 18,432,000 B 为界。|
|同文件 883–941、1019–1100|仅在上一帧 CTL_FLUSH 清除后交出另一槽。超过 40,000 µs 预算丢弃交换，不写正扫描或待生效的槽。原生局部更新先展开上一个缩放帧。|
|同文件 1148–1212|退出不睡眠。若原生 0 仍显示缩放帧，先把完整画面展开到 1 并等待接管，再恢复 0。超时保留待处理状态。|
|drivers/iokit/MiniIOMobileFramebuffer.cpp:117–118、2438–2448、2573–2577、2674–2687|已有逻辑尺寸覆盖参数。呈现线程在显示锁外等待。丢帧沿用队列归还，未计作已显示。行末无完整填充或超出双槽容量时逐行紧凑复制。|

宿主复现用 `POWER_SANITIZE=1 CC=gcc CXX=g++ python3 scripts/test-power.py`。连续 256 次交替格式与步长只证明状态机与寄存器写入顺序。实际 VSYNC、带宽、扫描完整性、触摸和能耗见 [D-05 试验](POWER_HANDOFF.md)。
