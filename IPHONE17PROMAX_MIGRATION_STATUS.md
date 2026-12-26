# IPHONE17PROMAX_MIGRATION_STATUS — iPhone 17 Pro Max 迁移状态

- 分支：`port/iphone17promax`（自 `origin/main` = `6d8ef39` 派生；Phase 3 前合并了 `origin/main` 的 `8d357e4` CI 修复，合并提交 `f412eb5`；`main` 未被改写）
- **最近真机验收基线：`dfa4c21`（`kernel-0135` / `H-171`）**；`dfa4c21..6d8ef39` 的提交未见真机验收记录
- 状态词：`DONE(Pn)` 已完成并有可复现证据；`READY` 方案就绪待实施；`PENDING_DEVICE_TEST` 必须真机验证；`BLOCKED` 缺前置条件
- 所有真机指标（FPS、温控、内存实测、120 Hz 等）在本仓库**均不存在**，一律 `PENDING_DEVICE_TEST`

---

## 1. 六层产品 Profile（不可混淆）

| 层 | 内容 | 当前 active（`iphone16pro`） | 目标 target（`iphone17promax`） | 数据/校验位置 |
|---|---|---|---|---|
| L1 Apple 产品身份 | Darwin 被告知它是哪台 iPhone | `iPhone 16 Pro` / `iPhone17,1` / `t8140` / `d93ap` / 逻辑屏 `1206×2622@3` | `iPhone 17 Pro Max` / `iPhone18,2` / `V54AP` / `t8150` / CPID `0x8150` / BDID `0x0E` / 逻辑屏 `1320×2868@3` | `product/iphone17promax.json` → `products.*`；与脚本内固定已批身份比对；`--identity` 时与 IDNT blob 比对 |
| L2 物理板 | 真实手机板级 | `haotian` / `2410DPN6CC` / `Xiaomi 15 Pro` / `sm8750` | 同左（**永不取 Apple 值**） | 与根 `board.dts` 比对 |
| L3 SoC | SM8750 (`sun`) | 同左 | 同左 | 与 `soc.dtsi` 比对 |
| L4 GPU | Adreno 830 `gen80000` | `0x44050001`、`speed_bin=232`、12 MiB GMEM | 同左 | `device.gpu`（登记） |
| L5 真实面板 | 1440×3200、DCS 背光 15..0x3fff / restore 614 | 同左 | 同左 | 与 `board.dts` 的 `touch.coordinates`、`backlight.*`、`loader.fb-base` 比对 |
| L6 OS Profile | Darwin 26 / iOS 26.6.2 (`23G90`) / XNU 12377.121.6 / arm64e / `ufs_darwin2` | 同左 | 同左（**不升 iOS 27**） | 与 `pack-darwin26-boot.sh` 默认值、`upstream.lock [kernel]` 比对 |

**现有身份的源码级来源（DONE-P1）**

| 属性 | 写入者 | 对 iPhone 17 Pro Max 的影响 |
|---|---|---|
| `model` / `compatible` / `target-type` 等根属性、`/product/*` | loader `dt_identity()`（IDNT blob；`arch/arm64/boot/src/identity_given.c` 解析 `magic "IDNT", version 1, size, platform[32], width, height, scale, count[4], props`） | `hw.machine` 取设备树 `model`（`drivers/iokit/GenericARMPE.cpp`）→ 换 17 Pro Max 必须换成 `t8150/V54AP` 的 IDNT（机主本地生成，不入库） |
| `display-size` / `display-scale` | loader 取自 IDNT 的 `width/height/scale`（`run.c`） | 切 17 Pro Max 后内核报给 Darwin 的逻辑屏变为 1320×2868@3 → 必须验证 `MiniIOMobileFramebuffer` / `BoardGPU` / QSEED3LITE 对 1320→1440 的缩放与触摸映射（`PENDING_DEVICE_TEST`） |
| `model-number` / `region-info` / `regulatory-model-number` | loader `run.c`，原为硬编码 `"MQAC2"` / `"LL/A"` / `"A1865"` | 本分支改为可用 payload 的 cmdline 覆盖（`product_model_number=` / `product_region=` / `product_regulatory=`，`kernel-0143`），默认值不变；profile 的 `apple_product.loader_strings` 目前为 `null`，待目标产品真实值 |
| `darwin-board` | loader（`plat->name` = `haotian`） | 保持 `haotian`；内核 `drivers/board/board.c` 依此查 `board_table.h` |
| `hw.board.*` | 内核 `board.c` + `board_table.h`（`tools/boards.py gen`） | 保持现状 |
| `hw.memsize` | XNU，来自 `boot_args.memSize` | 见 §3（窗口治理，Phase 3） |

---

## 2. Phase 2 已交付（DONE-P2）

| 交付 | 文件 | 说明 |
|---|---|---|
| 六层 Profile 数据 | `product/iphone17promax.json`、`product/README.md` | `active`=`iphone16pro`（当前手机仍可用）；`target`=`iphone17promax` 已按已批身份固定，`audio_tunings` 为 `null` 且列 `pending`，不会误激活 |
| 一致性检查/生成器 | `scripts/product_profile.py` | `show` / `check` / `gen` / `loader-args` / `selftest`；`check` 覆盖：schema、已批目标身份、active 完整性、L2/L3/L5 对 `board.dts`/`soc.dtsi`、L6 对打包脚本默认值与 `upstream.lock`、生成头文件同步、硬编码泄漏（去注释后扫描）、可选 `--identity` 校验 IDNT blob 与产品匹配、可选 `--upstream-kernel` 校验 loader 补丁已应用 |
| 生成头文件 | `tools/hakios_product_profile.h` | 由 `gen` 生成，勿手改：`HAKIOS_PRODUCT_ACTIVE_*`、`HAKIOS_PRODUCT_UI_WIDTH/HEIGHT/SCALE`、`HAKIOS_PRODUCT_TUNINGS_{ACOUSTIC_DIR,LEGACY_UPPER,LEGACY_LOWER}`、`HAKIOS_PRODUCT_EVENT_TIMING_PROFILE` |
| 硬编码收拢（用户态） | `tools/mkxpc.c`、`tools/inject_calls.m` | `AID8023`/`V57`/`v57`/`V57.Default.plist` → Profile 宏；`dispW = 1206, dispH = 2622` → `HAKIOS_PRODUCT_UI_WIDTH/HEIGHT`。当前 active 生成的宏值与旧字面量逐字节相同 → 行为不变 |
| 硬编码收拢（loader） | `patches/kernel-0143-product-identity-bootargs.patch` | `run.c` 新增 `cmdline_word()`，`model-number`/`region-info`/`regulatory-model-number` 支持 boot-arg 覆盖、默认值保持 `"MQAC2"`/`"LL/A"`/`"A1865"`；补丁由 `git diff` 生成、经完整序列 `--check` 验证 |
| 打包钩子 | `scripts/pack-darwin26-boot.sh` | `CMDLINE` 在 `--extra-args` 之后追加 `product_profile.py loader-args` 的输出（当前为空）；`--identity` 帮助文案改为中性（`export-haotian-cache.sh`、`pack_record.py` 同步） |
| 门禁与 CI | `scripts/verify-build-gates.sh` §4d、`.github/workflows/check.yml`、`kernel-macos.yml`、`cellular-dylib.yml`、`annibale-metal-macos.yml`、`gpu2-metal-macos.yml` | 静态门禁新增产品 Profile 检查与 literal 断言；`check.yml` 新增 Profile 检查步骤；`port/**` 加入各 workflow 推送分支触发；新增 `product/**`、`scripts/product_profile.py` 路径触发 |
| 文档 | 本文件、`HAOTIAN_BASELINE_AUDIT.md`、`REFERENCE_AUDIT_AND_DECISIONS.md`、`PORT_STATUS.md`、`HARDWARE_MATRIX.md`、`DRIVER_AUDIT.md`、`EVIDENCE_LEDGER.md`、`RESEARCH_LOG.md`、`DECISIONS.md`、`README.md`、`docs/HANDOFF.md` | 统一“最新 main / 最近真机验收基线”口径与补丁计数口径 |

本机可复现验证（沙盒，见 `HAOTIAN_BASELINE_AUDIT.md` §3）：`apply-patches --check` PASS（149 个补丁）、应用后 `verify-build-gates --static` PASS、`product_profile.py selftest` 14/14、`build_manifest --numbering` PASS、YAML/bash/py 语法通过、`test-boot-interface` 178/179（1 项为 `uefi/repo` 快照非 git 的环境限制）。**未做**：macOS 编译、真机测试、CI 运行（API 配额耗尽无法查询；推送本分支后由 GitHub Actions 产生）。

### 2.1 身份切换到 iPhone 17 Pro Max 的步骤（等 IDNT 就绪）

1. 本地用 **iPhone 17 Pro Max 自己的 IPSW** 生成 `identity.bin`（Apple 数据只留本机）；
2. 从该系统卷确认 `/Library/Audio/Tunings/` 的 `AID*` / 目录名与 `/System/Library/EventTimingProfiles/*.plist` 名，填入 `products.iphone17promax.audio_tunings`（4 个字段）；有真实 `model_number`/`region`/`regulatory` 时填入 `loader_strings`；
3. `python3 scripts/product_profile.py check --identity identity.bin --product iphone17promax` 验证 blob 属该产品；
4. 把 `active` 改为 `iphone17promax` → `gen` → `check` → `selftest` → `verify-build-gates.sh --static`；
5. 打包 `--identity identity.bin`；真机核对 `identity: from the payload (t8150, 1320x2868)`、`sysctl hw.machine`、显示/触摸（D-04/D-05）。

未完成上述 1–2 前，切换会被脚本拒绝（`gen` 退出码 1：`active product iphone17promax is incomplete: ... audio_tunings is null`；`check` 同报 fail），这是有意设计。

---

## 3. 内存治理（Phase 3，DONE-P3 代码与主机测试；真机 `PENDING_DEVICE_TEST`）

执行口径（用户确认）：**“默认保持 7.75 GiB 窗口、扩窗走独立开关；不把 zone VA 16 GiB 直改 12 GiB；K90 按项 backport 不整体升级；不替换 AnnibaleMetal；不引入 ADT/`owned_memory_size`”**；真机 DRAM 规格先按 12 GB / 16 GB 两档参数化，默认值等 D-01 读数再锁。

### 3.1 两个问题的根因（源码级，已核对上游 loader 与 XNU 12377 源码）

- **A. `memory 7935 MB`**：不是总 RAM，也不是可用 RAM。上游 `arch/arm64/boot/src/conventions.h:18` `MAX_MEM_SIZE = 0x1F0000000ULL`（7.75 GiB）；`window.c choose_window()` 取最大 EfiConventionalMemory 块（32 MiB 对齐、避开 payload 区）再截到 `MAX_MEM_SIZE`；`run.c` 写 `boot_args.memSize = win_size - PANIC_LOG_RESERVE(1 MiB)` → `0x1F0000000 - 0x100000 = 7935 MiB`。7.75 GiB 的天花板来自 4 KiB 页引导页表：XNU `osfmk/arm64/start.s` 为 V=P 与 KVA 两个映射各分配 1 张 L1 页 + 每 GiB 一张 L2 页（合计 `2 + 2*ceil(memSize/1 GiB)`）；上游把 `osfmk/arm/pmap/pmap.h` 的 `BOOTSTRAP_TABLE_SIZE` 从 Apple 的 8 页（2 GB）改为 `ARM_PGBYTES*20`（8 GiB：2+2×8=18 ≤ 20）。
- **B. `MiniIOSurface: no memory for ... (19 surfaces, 78 MB in use)`**：`MiniIOSurface` 走 `kmem_alloc(KMA_DATA_SHARED)`；旧 `VMGO_MAX_KDATA_SIZE=128 MiB` 时 16 KB–1 MB 分配切 8–16 slot 守卫块把共享 VA 区切碎（是 VA 碎片/耗尽，不是物理 RAM 不足）。`kernel-0086` 与 `kernel-0109` 已套用 K90 方案（`VMGO_MAX_KDATA_SIZE=0`、`ZONE_MAP_VA_SIZE=16 GiB`、compressor 池 ≤4 GiB、`vm_pressure_response` 用 `sane_size`、`GPU_KEPT_BYTES=256 MiB`）；本阶段不改这些值，是否归零待 D-02 真机计数。

### 3.2 已交付（独立开关默认关，off 时 payload 条目逐字节不变）

| 交付 | 文件 | 说明 |
|---|---|---|
| Profile 窗口档位 | `product/iphone17promax.json` → `device.memory`；`scripts/product_profile.py`（`mem-window TIER`） | 默认 `0x1F0000000`（7.75 GiB，开关关）；档位 `12gb=0x2C0000000`（11 GiB）、`16gb=0x3C0000000`（15 GiB）；硬上限 `0x480000000`（18 GiB）；对齐 `0x02000000`；引导页表 40 页；`ram_gb` 为 `null`（`PENDING_DEVICE_TEST`） |
| loader 扩窗开关 | `patches/kernel-0145-loader-memsize-window-cap.patch`（`arch/arm64/boot/src/{conventions.h,payload.c,window.c}`） | 新 XNUP 条目 `memsize`（十六进制文本，NUL 结尾）：向下对齐 32 MiB、超过 `MAX_MEM_SIZE_LIMIT` 截到 18 GiB 并打印；`choose_window()` 用 `min(最大空闲块, memsize 上限)`，未带条目时 `max_mem = MAX_MEM_SIZE`；`MAX_MEM_SIZE` 默认值未改 |
| 引导页表 | `patches/kernel-0144-bootstrap-page-tables-40-for-window.patch`（改上游 `kernel/patches/0002-platform-arm64.patch`） | `BOOTSTRAP_TABLE_SIZE` 20 → 40 页（4 KiB，+80 KiB 静态 BSS）：18 GiB 需 38 页 ≤ 40，15 GiB 需 32 页，7.75 GiB 仍只需 18 页；默认窗口不触达新增额度 |
| 打包开关 | `scripts/pack-darwin26-boot.sh --mem-window TIER`、`scripts/pack_boot_payload.py --mem-window TIER` | `off`/`default`（默认）不写 `memsize` 条目；`12gb`/`16gb`/`0xHEX` 经 `product_profile.py mem-window` 解析校验后写入 XNUP（`--emit-run-files` 的 `run.payload` 同步）；未知档位、未对齐、超 18 GiB 直接退出码 2 |
| 主机回归 | `scripts/test-memory-window.py`（36 项）、`scripts/test-boot-interface.py`（新增 9 项）、`product_profile.py selftest`（25 项）、`pack_boot_payload.py --selftest`、`verify-build-gates.sh` §4d、`check.yml` 新步骤 | 覆盖 常量一致性（profile ↔ loader ↔ kernel 补丁）、loader/kernel 源码契约、合成内存图的窗口策略（off=7935 MB、12gb=11263 MB、16gb=15359 MB、空闲块更小服从空闲块、越界截断、未对齐向下取整）、引导页表算术、KVA 静态估算下界 |
| 文档 | 本文件、`product/README.md`、`DECISIONS.md`（D-35..D-39）、`EVIDENCE_LEDGER.md`（A-39）、`RESEARCH_LOG.md`、`HAOTIAN_BASELINE_AUDIT.md` §7、`REFERENCE_AUDIT_AND_DECISIONS.md` §11 | 口径与实现一致；Phase 2 重复追加的 DECISIONS/RESEARCH_LOG/EVIDENCE_LEDGER 段落已去重 |

### 3.3 两档参数与 KVA 静态估算（算术，不是真机测量）

| 档位 | `memsize` | 窗口上限 | memSize（窗口 − 1 MiB） | 引导页表需求 | 估算 shared data KVA |
|---|---|---|---|---|---|
| off（默认） | 无条目 | `0x1F0000000`（7.75 GiB） | 7935 MB | 18 / 20（旧预算也够） | ≈5.32 GiB |
| `12gb` | `0x2C0000000` | 11 GiB | 11263 MB | 24 / 40 | ≈4.39 GiB |
| `16gb` | `0x3C0000000` | 15 GiB | 15359 MB | 32 / 40 | ≈3.25 GiB |
| 硬上限 | — | `0x480000000`（18 GiB） | 18431 MB | 38 / 40 | ≈2.39 GiB |

估算方法：kernel VA 上限 `0xFFFFFFFBFFFFFFFF` − 内核基址 `0xFFFFFFF004000000` = 47.94 GiB；减去窗口、0.5 GiB 内核映像/参数/PTOV/随机滑移余量、以及 16 GiB zone VA + 1 GiB kmem_io + 4.02 GiB compressor 固定占用；剩余按 XNU `osfmk/vm/vm_kern.c kmem_add_extra_claims` 的 3 个 ptr 区（各 1/7）与 private/shared 对半分，shared = 2/7。15 GiB 窗口下共享区仍 ≈3.25 GiB（> 3 GiB 下界），故**保持 zone VA 16 GiB、不启用 Chiron 的 12 GiB zone VA 或 5/8 分配**；若真机扩窗后 `vm_stat` / KMA_DATA_SHARED OOM 显示压力，再把二者作为独立备选另立决策（需真机数据支持）。

### 3.4 安全红线与真机验证入口（全部 `PENDING_DEVICE_TEST`）

- 不伪造 `hw.memsize`（它由 XNU 按 `memSize` 自算）；`memSizeActual` 语义不变；不改 `ZONE_MAP_VA_SIZE`；不引入 `owned_memory_size` / `darwinboot-memory-size`；扩窗失败/不合法由打包器在生成镜像前拒绝，真机失败可去掉 `--mem-window` 回退默认窗口。
- 默认启动（不带开关）：日志仍为 `largest free block ...` → `phys window ... size 1f0000000` → `memory 7935 MB`，且不出现 `memsize` 行。
- 扩窗启动（`--mem-window 12gb|16gb`）：loader 多打一行 `memsize <cap>: window capped to <cap>`；`phys window` 的 size = min(最大空闲块, 档位)；内核 `memory <N> MB` = 窗口 − 1 MiB；不得出现 `BOOTSTRAP_TABLE_SIZE too small for memory config`、`Unsupported memory configuration` 或 `kmem_range_init` panic。
- 只读采集：`sysctl hw.memsize`、`vm_stat`、`dmesg | grep -E "largest free block|phys window|memsize|memory [0-9]+ MB"`、启动后滑动 10 分钟 `MiniIOSurface: no memory` 计数（D-01..D-03）。

---

## 4. GPU / Metal（Phase 4，READY）

- 保持 AnnibaleMetal 主线（K90 钉版 `c8102945` / `3b33f375` + Mesa 26.2.5 + `patches/annibale/0001..0002`）；不整体升级 K90、不换 NativeMetal。
- Phase 4 候选（逐项、独立开关、独立提交）：IR3/AIR 缓存 `0777/0666` 跨 UID 权限与 ramfs `msync` 落盘（Adapt）；GPU 回收“等待失败再扫一次 + `NO_RANGE` 诊断”（Adapt，带 K90 宿主夹具）；256-IB 动态分块（Adapt）；BO 保留/备用池（Prototype，默认保持 `GPU_KEPT_BYTES=256 MiB`）。
- NativeMetal / `xpool=2048` 仅登记，不启动；Cache Key 需覆盖 GPU Chip ID、编译器/IR/Shader ABI、Function Constants、Resource Layout、Attachment Format、Sample Count、Driver Feature Bits。
- 全部真机指标 `PENDING_DEVICE_TEST`。

---

## 5. 刷新率与显示（Phase 5，READY）

- 物理输出固定 1440×3200；`1320×2868` 只来自 L1 逻辑屏（换 IDNT 后生效），当前 active 仍为 1206×2622。
- 待验证：QSEED3LITE 对 1320→1440（12:11）缩放与触摸坐标；再参考 Chiron `NativeLegacyDisplay` 的 vsync/DRR/AutoRefresh 单次保护与 PKR110 的 TE 相位锁 + `zc reaper` 优先级做 Phase 5。
- 目标指标（平均 FPS、P50/P95/P99、1% Low、Deadline Miss、GPU wait）全部 `PENDING_DEVICE_TEST`；当前基线为 60 FPS 节奏（H-168/H-170 口径）。

---

## 6. 温控与调度（Phase 5，READY）

- 现状（`docs/HANDOFF.md`、H-171 日志口径，`PENDING_DEVICE_TEST` 复核）：`scmi-gov` `dom0=0/15(cap=0 busy=19%) dom1=0/11(cap=0 busy=72%) changes=98`；`th_trip=580/th_clear=500` 长期锁 `cap=0`；`timer reads trapped: 51k–95k/s`；放电 -780..-1073 mA，电芯 37.3–40.5 °C。
- 顺序：先用 `cputop=10`/采样定位 CPU0/1 70% busy 与 timer trap 来源 → 降噪 `ath12k mgmt rx`、`annibalemetal tl: cnt` 高频日志 → 复核 `th_trip/th_clear` 与 boot-grace，解除“锁 cap=0 仍 70% busy”的矛盾态 → 四阶段（冷机/升温/热稳态/恢复）测试方案。
- 禁止同时启用 `scmi-gov` 与 Chiron 式 `xuanyuan-schedd`；禁止照搬 K90/PKR110/Chiron/Fuxi 的阈值/频率。

---

## 7. 真机验证清单（全部 `PENDING_DEVICE_TEST`）

只读采集命令（不写分区、不刷写；`$SERIAL` 按机主环境替换）：

```bash
adb devices -l
# 当前 main / 分支载荷启动日志（loader + 内核早期）检索：
#   largest free block / phys window / low DMA memory / identity: from the payload
#   memory <N> MB / boot_args memSize
adb -s $SERIAL shell 'sysctl hw.memsize hw.ncpu hw.machine hw.model hw.board.name hw.board.soc vm.pagesize'
adb -s $SERIAL shell 'sysctl -a | grep -E "kern\.hakios|hw\.mem|vm\.page"'
adb -s $SERIAL shell 'vm_stat'
adb -s $SERIAL shell 'sysctl -a | grep -iE "annibale|gpu|scmi|thermal|cpufreq"'   # 只读观察
# 当前系统卷上 EventTimingProfiles / Audio Tunings 目录名（为切换到 17 Pro Max 的 audio_tunings 取证）：
adb -s $SERIAL shell 'ls /System/Library/EventTimingProfiles /Library/Audio/Tunings' 2>/dev/null
# loader 侧只读命令：oem memmap / getvar result
```

| # | 待验证项 | 判据 | 阶段 |
|---|---|---|---|
| D-01 | 真机 DRAM 规格与 `hw.memsize`（12 还是 16 GB；默认窗口下 `memory 7935 MB`） | `sysctl hw.memsize`、`vm_stat`、`physmem`、loader `largest free block`/`phys window`；回传后填 `device.memory.ram_gb` 并锁定默认档 | P3 |
| D-02 | `MiniIOSurface` OOM 在最新载荷是否归零 | 启动+滑动 10 分钟 OOM 计数 = 0（`kernel-0109` 之后首次真机计数） | P3 |
| D-03 | 扩窗补丁（Phase 3）后 XNU 启动、无 `BOOTSTRAP_TABLE_SIZE too small` / `kmem_range_init` panic | 带 `--mem-window 12gb`（或 `16gb`）时日志 `memsize <cap>: window capped to <cap>`、`memory` 新值 = 窗口 − 1 MiB、0 panic；去掉开关回退 `7935 MB` | P3 |
| D-04 | 新 IDNT 下 `hw.machine`、`hw.model`、display-size/scale | `sysctl hw.machine` → `iPhone18,2`；`display-size 1320×2868@3`；桌面正常 | P2 后续 |
| D-05 | 1320×2868 → 1440×3200 QSEED3LITE 缩放与触摸坐标 | 无黑边/拉伸、触摸落点正确 | P2 后续 / P5 |
| D-06 | 桌面/滑动/动画 FPS、P50/P95/P99、1% Low、Deadline Miss、GPU wait | 基线（60 FPS）先记录；120 Hz 可用后另测 | P5 |
| D-07 | 温控四阶段温度、频率、`cap`、busy、电流 | 日志 + 采样表 | P5 |
| D-08 | GPU 回收 / `AnnibaleGPU: buffers:` 统计、`gpu_keep` 对照、`NO_RANGE` 计数 | 0 失败/0 崩溃 | P4 |
| D-09 | Shader 冷/热启动耗时（`ir3 cache` 命中） | 用 haotian 自己读数，对照仅作参考 | P4 |
| D-10 | 功能回归总表（桌面、Metal 2、触控、双扬、震动、Wi-Fi、5G、短信、录音、截图、关机 GUI 等） | 与 `dfa4c21` 基线逐项对照 | P6 |

---

## 8. 阶段路线

| Phase | 内容 | 状态 |
|---|---|---|
| P1 | 基线与 10 个参考仓审计、25 项决策表 | **完成**（用户已确认 25 项照此执行）；见 `HAOTIAN_BASELINE_AUDIT.md`、`REFERENCE_AUDIT_AND_DECISIONS.md` |
| P2 | 派生分支、文档落库、六层 Profile、硬编码收拢、一致性检查、CI 触发 | **完成（待用户确认）**；本文件 §2 |
| P3 | 内存窗口开关（`memsize` + 40 页引导页表）、`12gb`/`16gb` 档位参数化、KVA 静态复核、OOM 观测入口 | **完成（代码 + 主机回归 + 默认关；待用户确认与真机 D-01..D-03）**；本文件 §3 |
| P4 | GPU/Metal：IR3 缓存、回收重试、256-IB、BO 池评估 | 未开始（READY） |
| P5 | 刷新率/长帧/温控/调度 | 未开始（READY） |
| P6 | 架构整理、CI 回归、交付包（`fastboot boot` + SHA256 + 只读诊断 + 回退） | 未开始 |

---

## 9. 诚实口径

- **AI 已完成并可复现**：Phase 1 审计；Phase 2 分支、六层 Profile、硬编码收拢、loader `kernel-0143`、门禁/CI 接入、文档同步；Phase 3 内存窗口开关（`kernel-0144` 40 页引导页表、`kernel-0145` loader `memsize`、profile 档位、两个打包器的 `--mem-window`、`scripts/test-memory-window.py` 与门禁/CI），以及 `HAOTIAN_BASELINE_AUDIT.md` §3 与 Phase 3 报告列出的沙盒验证。
- **未做 / 待确认**：macOS 真实编译与 GitHub Actions 结果以推送后 Actions 为准（见 Phase 3 报告）；任何真机操作；默认窗口仍为 7.75 GiB（等 D-01）。
- **`PENDING_DEVICE_TEST`**：D-01..D-10 全部；任何 FPS / 温控 / 内存实测值均不存在（§3.3 的 KVA 数字是源码常量算术，不是测量）。
