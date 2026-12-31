# IPHONE17PROMAX_MIGRATION_STATUS — iPhone 17 Pro Max 迁移状态

**GNSS 原厂对照已通过**　[截图读数与 Hakios 失败边界](docs/GNSS_ENGINE_LOCK.md#android-control) 已核对。无需重复 Android 采样。Hakios 的 LOC 会话状态为 7，具体锁策略未知，系统定位仍为 PENDING_DEVICE_TEST。

**d6a0660 基线停测**　[热峰、桌面换 PID、定位退出与离线回放](docs/BASELINE_D6A0660.md) 已更新。TSENS 两次越过 95°C，四阶段采集未完成。暂缓下方上机实验，不升温控阈值。

**下一轮分项实验**　[O2 切档、RAM 缓存与 GPS](docs/O2_GNSS_TRIALS.md) 覆盖 kernel-0180..0183。该阶段开关默认关闭，当时为 182 kernel + 8 OpenCore。后续 kernel-0184、0185 为独立诊断补丁。新增实验路径均为 PENDING_DEVICE_TEST。

**当前进度**　[双网桌面回归](docs/FULL_RETEST.md) 的 `fefed35`（`kernel-0178..0179`，178 kernel + 8 OpenCore，200 项校验）已完成 4 轮纯 RAM 实机复测与 1 轮 `--cache-export 300`（**5,139 文件 / 56.46 MB**），确认控制中心运营商叠层与 `cache_dump.c` 递归修复 PASS，设备持续报告 `13279 MB`（`set aside 13280 MB`），补齐 `sensors-dump` 后自动亮度恢复正常；仍待解决全量缓存 `var.skel` 256 KiB / `32 MiB` 暂存上限、设置首页 `_CTServerConnectionGetCellularDataSettings`、`locationd` `SIGABRT` 与 `~60.3 Hz` 物理 TE。当前产品仍为 iPhone 17 / V57AP；`V54AP` / `1320×2868` IDNT 切换与 `dpu_wide=1` 仍为 `PENDING_DEVICE_TEST`。下方早期阶段数字仅对应各自提交。

- **合并主线更新（2026-12-27）**：已将 `origin/main` = `afa9097`（真机验收基线 `16dde6e` / `kernel-0167..0171`）合入 `port/iphone17promax`；本分支独有的显示双缓冲与驻留窗口保护补丁顺延为 `kernel-0172..0173`（共计 `172 kernel + 8 OpenCore = 180 patches`）。
- 整合分支 `port/haotian-offline`。见[离线交棒](docs/OFFLINE.md)。以下沿革记录源分支。
- 源分支：`port/iphone17promax`（自 `origin/main` = `6d8ef39` 派生；Phase 3 前合入 `8d357e4`；Phase 4 合入 `origin/main` = `02ae7da`，合并提交 `28757da`；`main` 未被改写）
- **最近真机验收基线：`main` 的 `16dde6e`（`kernel-0170..0171`）**（见 [分支交接](docs/HANDOFF.md)；更早为 `fd5d99a`、`063ffc2`、`dfa4c21` / `H-171`）；本分支 `kernel-0172..0173` 与 Phase 3/4/5 可选实验项仍为 `PENDING_DEVICE_TEST`
- 状态词：`DONE(Pn)` 已完成并有可复现证据；`READY` 方案就绪待实施；`PENDING_DEVICE_TEST` 必须真机验证；`BLOCKED` 缺前置条件
- 所有真机指标（FPS、温控、内存实测、120 Hz 等）在本轮**尚未采集**，一律 `PENDING_DEVICE_TEST`

---

## 1. 六层产品 Profile（不可混淆）

| 层 | 内容 | 当前 active（`iphone17`） | 目标 target（`iphone17promax`） | 数据/校验位置 |
|---|---|---|---|---|
| L1 Apple 产品身份 | Darwin 被告知它是哪台 iPhone | `iPhone 17` / `iPhone18,3` / `t8150` / `V57AP` / 逻辑屏 `1206×2622@3` | `iPhone 17 Pro Max` / `iPhone18,2` / `V54AP` / `t8150` / CPID `0x8150` / BDID `0x0E` / 逻辑屏 `1320×2868@3` | `product/iphone17promax.json` → `products.*`；与脚本内固定已批身份比对；`--identity` 时与 IDNT blob 比对 |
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
| `model-number` / `region-info` / `regulatory-model-number` | loader `run.c`，原为硬编码 `"MQAC2"` / `"LL/A"` / `"A1865"` | 本分支改为可用 payload 的 cmdline 覆盖（`product_model_number=` / `product_region=` / `product_regulatory=`，`kernel-0149`），默认值不变；profile 的 `apple_product.loader_strings` 目前为 `null`，待目标产品真实值 |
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
| 硬编码收拢（loader） | `patches/kernel-0149-product-identity-bootargs.patch` | `run.c` 新增 `cmdline_word()`，`model-number`/`region-info`/`regulatory-model-number` 支持 boot-arg 覆盖、默认值保持 `"MQAC2"`/`"LL/A"`/`"A1865"`；补丁由 `git diff` 生成、经完整序列 `--check` 验证 |
| 打包钩子 | `scripts/pack-darwin26-boot.sh` | `CMDLINE` 在 `--extra-args` 之后追加 `product_profile.py loader-args` 的输出（当前为空）；`--identity` 帮助文案改为中性（`export-haotian-cache.sh`、`pack_record.py` 同步） |
| 门禁与 CI | `scripts/verify-build-gates.sh` §4d、`.github/workflows/check.yml`、`kernel-macos.yml`、`cellular-dylib.yml`、`annibale-metal-macos.yml`、`gpu2-metal-macos.yml` | 静态门禁新增产品 Profile 检查与 literal 断言；`check.yml` 新增 Profile 检查步骤；`port/**` 加入各 workflow 推送分支触发；新增 `product/**`、`scripts/product_profile.py` 路径触发 |
| 文档 | 本文件、`HAOTIAN_BASELINE_AUDIT.md`、`REFERENCE_AUDIT_AND_DECISIONS.md`、`PORT_STATUS.md`、`HARDWARE_MATRIX.md`、`DRIVER_AUDIT.md`、`EVIDENCE_LEDGER.md`、`RESEARCH_LOG.md`、`DECISIONS.md`、`README.md`、`docs/HANDOFF.md` | 统一“最新 main / 最近真机验收基线”口径与补丁计数口径 |

本机可复现验证（沙盒，见 `HAOTIAN_BASELINE_AUDIT.md` §3）：`apply-patches --check` PASS（149 个补丁）、应用后 `verify-build-gates --static` PASS、`product_profile.py selftest` 14/14、`build_manifest --numbering` PASS、YAML/bash/py 语法通过、`test-boot-interface` 178/179（1 项为 `uefi/repo` 快照非 git 的环境限制）。**Phase 2 当时未做**：macOS 编译、真机测试、CI 运行（API 配额耗尽无法查询；推送本分支后由 GitHub Actions 产生）。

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
| loader 扩窗开关 | `patches/kernel-0151-loader-memsize-window-cap.patch`（`arch/arm64/boot/src/{conventions.h,payload.c,window.c}`） | 新 XNUP 条目 `memsize`（十六进制文本，NUL 结尾）：向下对齐 32 MiB、超过 `MAX_MEM_SIZE_LIMIT` 截到 18 GiB 并打印；`choose_window()` 用 `min(最大空闲块, memsize 上限)`，未带条目时 `max_mem = MAX_MEM_SIZE`；`MAX_MEM_SIZE` 默认值未改 |
| 引导页表 | `patches/kernel-0150-bootstrap-page-tables-40-for-window.patch`（改上游 `kernel/patches/0002-platform-arm64.patch`） | `BOOTSTRAP_TABLE_SIZE` 20 → 40 页（4 KiB，+80 KiB 静态 BSS）：18 GiB 需 38 页 ≤ 40，15 GiB 需 32 页，7.75 GiB 仍只需 18 页；默认窗口不触达新增额度 |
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

## 4. GPU / Metal（Phase 4，DONE-P4 代码与主机测试；真机 `PENDING_DEVICE_TEST`）

- 主线不变：AnnibaleMetal（K90 钉版 `c8102945` / `3b33f375` + Mesa 26.2.5 + `patches/annibale/0001..0003`），AIR→NIR→IR3→freedreno/PM4 直通；**不引入 Turnip / metal2vulkan**，不换 NativeMetal，不整体升级 K90。
- 原 D-40 编号已由整合编号取代。main 保留至 0148，Profile、内存、GPU 和功耗顺延至 0149–0155。
- 各 Phase 4 实验改动均为独立 boot-arg，默认值保持既有行为。

### 4.1 缓存体系与 Cache Key 矩阵

| 缓存 | 位置 | 机制 / 现状 | Key 组成（Phase 4 后） |
|---|---|---|---|
| AIR（stitch / 特化位码） | `/private/var/db/annibale-aircache/<sha256>.air` | AnnibaleMetal `rw_air_cache_key`；`patches/annibale/0003` 升级为 `annibale-air-v3-chip-abi-features` | 版本标签 + **GPU Chip ID**（新 `-annibaleChipId` = 内核 MSM PARAM 0x03 低 32 位）+ **驱动 bundle LC_UUID**（编译器/Shader ABI）+ **Driver Feature Bits**（`RW_AIR_CACHE_DRIVER_FEATURES`）+ 基础函数 `bitCodeHash` + 函数名/特化名 + **Function Constants** 序列化字节 + 描述符 compiler inputs（options/pipelineOptions 等）+ 编译环境标志 |
| IR3 着色器磁盘缓存 | `/private/var/db/annibale-ir3cache/<libannibaleair LC_UUID>/mesa_shader_cache/` | Mesa 26.2.5 `-Dshader-cache=enabled` + K90 0015 补丁（跨 UID 权限 `0777`/`0666` + `fchmod`，Mach-O UUID 命名空间，命中/存储日志）；haotian `build-annibale-metal.sh` 新增 step 2a 校验这些标记，缺一即构建失败（钉版 `3b33f375` 已含该修复，本轮不再改 Mesa 补丁） | **libannibaleair Mach-O UUID**（编译器/IR/Shader ABI）+ `renderer = fd_dev_name(compiler->dev_id)`（GPU 芯片）+ Mesa 着色器键（**Function Constants / Resource Layout / Attachment Format / Sample Count**）+ `driver_flags`（ir3 debug/特性位）+ `uche_trap_base` |
| NIR 缓存 | `/private/var/db/annibale-nircache/<libannibaleair LC_UUID>/...` | Mesa AIR→NIR 转换缓存；纯 IR，不含机器码 | 输入 AIR 位码 BLAKE3 + entry + options（imageblock/split/常量/链接函数）+ 库 UUID 路径；NIR 与芯片无关，设备机器码归 IR3 缓存 |
| 管线 harvest / prewarm | `/private/var/db/annibale-pipeharvest/<prog>.harvest` | `annibalemetal_prewarm.inc` 记录输入并在后台 QoS 重建进进程内 `annibalemetal_pipecache`（a12.8 已做） | 输入侧（AIR 模块 / entry / shape / linked），非跨进程缓存键 |
| ramfs mmap 落盘 | 内核 `fs/ramfs/ramfs.c` | 已验证上游 `f6255b62` 已含 `rn_mapped_write` + `ramfs_sync_mapping()`（`ubc_msync(vp, 0, size, NULL, UBC_PUSHDIRTY \| UBC_SYNC)`），haotian 无需新增内核改动；`test-gpu-phase4.py` 守护这些标记 | — |

macOS CI 只构建 `libannibaleair.dylib` / `AnnibaleMetal.bundle`（`annibale-metal` 工作流），不生成设备 shader 机器码缓存；`--shader-cache-dir` 只打包从真机导出的缓存集合（a12.8）。

### 4.2 已交付

| 交付 | 文件 | 说明 |
|---|---|---|
| 地址空间回收重试 + `NO_RANGE` 诊断 | `patches/kernel-0152-gpu-address-reclaim-retry-and-no-range.patch`（`drivers/iokit/BoardGPU.cpp`） | boot-arg `gpu_reclaim` 经 0160 默认 0（`=1` 试验）：`hakios_gpu_address()` 失败时 `reclaimAddress()` 先释放所有客户端 kept 缓冲并 reap 已完成的 given-back 缓冲 → 重试；若仍有 given-back 缓冲在 GPU 上，等一个 pending fence 至多 `GPU_RECLAIM_WAIT_MS` = 50 ms（`gpuWait` 放锁）→ 最后一次扫描（不再等待）；仍失败则 1 秒至多一行 `HakiosGPU: NO_RANGE:` 诊断（size、释放的 kept MB / given-back 数、clients、等待 ms、`hakios_gpu_space` 的 used/live/largest/holes/lost/refused）。`newBuffer()` 先取地址后选 handle，等待后重验 `fClosed`，无 handle 时释放地址。机制取自 K90 `AnnibaleGPUMemory.inc reclaimSpace()` 的 finalRecheck 与 `adreno8_bo_report_final_no_range`，适配到 haotian `BoardGPU.cpp` |
| 256-IB 动态提交 | `patches/kernel-0153-gpu-ib256-dynamic-submit.patch`（`BoardGPU.cpp`） | boot-arg `gpu_ib256` 默认 0（128 上限不变）；`=1` 时上限 256（`GPU_SUBMIT_CMDS_MAX`），`addresses[]`/`words[]` 由栈数组改为 `IONew` 按 `nr_cmds` 分配并在所有出口释放；后端现有 `adreno8_gpu_submit_prio()` 已把 >64 IB 按 `ADRENO8_HWCTX_MAX_IBS`(=64) 分块到同一 FIFO slot，ring 路径 256 IB 需 64+4×256=1088 words ≤ `ADRENO8_RING_WORDS`(8192)。机制取自 PKR110 stage 58e–58h（256 上限 + 动态数组），无 Turnip/metal2vulkan 代码 |
| AIR 缓存键加固 | `patches/annibale/0003-air-cache-key-chip-abi-features.patch`、`patches/annibale/README.md`、`scripts/build-annibale-metal.sh` | 见 §4.1；`-p1 --fuzz=0` 可干净应用到固定版 K90 源码；构建脚本新增 0003 路由、应用标记检查，以及 Mesa step 2a 的 0777/0666、`get_darwin_macho_uuid`、`renderer` 检查 |
| 主机回归 / CI | `scripts/test-gpu-phase4.py`（36 项）、`verify-build-gates.sh` §4d、`check.yml` 新步骤 | 补丁契约；打补丁后 `BoardGPU.cpp`/`adreno_gen8.c`/`ramfs.c` 契约；256-IB 分块与 ring 算术模型；回收策略模型（一次修剪、一次有界等待、一次最终扫描，绝不等两次）；BO 池默认值不变；断言新增行不含 Turnip/metal2vulkan |
| BO 池评估（结论：保持现状，不在 Phase 4 启用 spare 池） | D-44；本节 | haotian 现为每客户端 kept 池：`GPU_KEPT` 512 槽、`GPU_KEPT_BYTES` 256 MiB（单缓冲上限 cap/4 = 64 MiB）、`GPU_KEPT_SECONDS` 60 s、`GPU_KEEP_FROM` 4 KiB、`gpu_keep=1`，另有 `hakios_gpu_trim_all()` 内存压力全清。PKR110 的 spare 池（8 尺寸×3、192 MiB、后台线程预分配 1–48 MiB）与 640 MiB kept 数值不照搬：12/16 GB RAM（D-01）与 wired 占用未量测，先保留 256 MiB 与现有 trim；待 D-08 / `kern.hakios.gpu_memory` 真机数据后再决定是否立项原型 |

### 4.3 真机验证（全部 `PENDING_DEVICE_TEST`）

- 显式实验（基线关闭）：`gpu_reclaim=1` 仅在地址分配失败时生效，正常日志无 `NO_RANGE` / `address reclaim` 行；`gpu_ib256=0` 时 >128 cmd 的提交仍被拒绝。
- 异常/压力观察：`sysctl kern.hakios.gpu_memory`、`kern.hakios.gpu_kept_seconds`，日志中 `HakiosGPU: address reclaim` / `NO_RANGE` / `buffers: ... kept ... MB` 计数；`gpu_keep=0` 对照。
- 缓存：首次开机后 `/private/var/db/annibale-aircache` 出现 v3 key 文件（旧 v2 文件不再命中）；`ir3 cache[<proc> <pid>]: <hits> hits, <stores> stores`；跨进程（uid 501/254）无 EACCES；重启后 `annibale-ir3cache/<UUID>/mesa_shader_cache` 命中上升。
- 256-IB 开关（可选实验）：`--extra-args "gpu_ib256=1"` 下控制中心 / 大绘制不再因 `>128 command buffers` 被拒；对比 FPS、GPU 时间与默认 128 的差异，无改善或异常即去掉。

---

## 5. 刷新率与显示（Phase 5，READY）

- 物理输出固定 1440×3200；`1320×2868` 只来自 L1 逻辑屏（换 IDNT 后生效），当前 active 仍为 1206×2622。
- 待验证：QSEED3LITE 对 1320→1440（12:11）缩放与触摸坐标；再参考 Chiron `NativeLegacyDisplay` 的 vsync/DRR/AutoRefresh 单次保护与 PKR110 的 TE 相位锁 + `zc reaper` 优先级做 Phase 5。
- 目标指标（平均 FPS、P50/P95/P99、1% Low、Deadline Miss、GPU wait）全部 `PENDING_DEVICE_TEST`；当前基线为 60 FPS 节奏（H-168/H-170 口径）。

---

## 6. 温控与调度（Phase 5，宿主回归完成）

[验证手册、开关表与 CI 证据](docs/POWER_HANDOFF.md) 覆盖 kernel-0148/0149/0150、Annibale 0004、157 个顺序补丁和独立的 4 个 Metal 补丁。交付版本以包内 ci.json 的 head、runs 和 archives 为准。以下数值是历史排查线索。

- 现状（`docs/HANDOFF.md`、H-171 日志口径，`PENDING_DEVICE_TEST` 复核）：`scmi-gov` `dom0=0/15(cap=0 busy=19%) dom1=0/11(cap=0 busy=72%) changes=98`；`th_trip=580/th_clear=500` 长期锁 `cap=0`；`timer reads trapped: 51k–95k/s`；放电 -780..-1073 mA，电芯 37.3–40.5 °C。
- 顺序：先用 `cputop=10`/采样定位 CPU0/1 70% busy 与 timer trap 来源 → 降噪 `ath12k mgmt rx`、`annibalemetal tl: cnt` 高频日志 → 复核 `th_trip/th_clear` 与 boot-grace，解除“锁 cap=0 仍 70% busy”的矛盾态 → 四阶段（冷机/升温/热稳态/恢复）测试方案。
- 禁止同时启用 `scmi-gov` 与 Chiron 式 `xuanyuan-schedd`；禁止照搬 K90/PKR110/Chiron/Fuxi 的阈值/频率。

---

## 7. 真机验证清单（全部 `PENDING_DEVICE_TEST`）

常驻 ADB loader 只提供自己的命令，在宿主运行 `adb -s UEFI000001 shell info` 和 `adb -s UEFI000001 shell log`。以下命令仅在另有 Darwin 终端和工具时执行，不能发给 loader。

```bash
sysctl hw.memsize hw.ncpu hw.machine hw.model hw.board.name hw.board.soc vm.pagesize
vm_stat
ls /System/Library/EventTimingProfiles /Library/Audio/Tunings
```

| # | 待验证项 | 判据 | 阶段 |
|---|---|---|---|
| D-01 | 真机 DRAM 规格与 `hw.memsize`（12 还是 16 GB；默认窗口下 `memory 7935 MB`） | `sysctl hw.memsize`、`vm_stat`、`physmem`、loader `largest free block`/`phys window`；回传后填 `device.memory.ram_gb` 并锁定默认档 | P3 |
| D-02 | `MiniIOSurface` OOM 在最新载荷是否归零 | 启动+滑动 10 分钟 OOM 计数 = 0（`kernel-0109` 之后首次真机计数） | P3 |
| D-03 | 扩窗补丁（Phase 3）后 XNU 启动、无 `BOOTSTRAP_TABLE_SIZE too small` / `kmem_range_init` panic | 带 `--mem-window 12gb`（或 `16gb`）时日志 `memsize <cap>: window capped to <cap>`、`memory` 新值 = 窗口 − 1 MiB、0 panic；去掉开关回退 `7935 MB` | P3 |
| D-04 | 新 IDNT 下 `hw.machine`、`hw.model`、display-size/scale | `sysctl hw.machine` → `iPhone18,2`；`display-size 1320×2868@3`；桌面正常 | P2 后续 |
| D-05 | 1320×2868 → 1440×3200 QSEED3LITE 缩放与触摸坐标 | 默认三槽拒绝目标全帧。用 `--display-test` 验证 0150 双槽锁存、中心缝、叠层、退回与九点触控。D-04 独立待证 | P2 后续 / P5 |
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
| P4 | GPU/Metal：AIR/IR3 缓存键与权限校验、地址回收重试 + `NO_RANGE`、256-IB 开关、BO 池评估 | **完成（代码 + 主机回归 + 开关默认保持原行为；待用户确认与真机验证）**；本文件 §4 |
| P5 | 刷新率/长帧/温控/调度 | 宿主模型及策略完成，真机待测 |
| P6 | 架构整理、CI 回归、交付包（`fastboot boot` + SHA256 + 只读诊断 + 回退） | 公开产物与脚本就绪，私有输入本机组装 |

---

## 9. 诚实口径

- **AI 已完成并可复现**：Phase 1 审计；Phase 2 分支、六层 Profile、硬编码收拢、loader `kernel-0149`、门禁/CI 接入、文档同步；Phase 3 内存窗口开关（`kernel-0150` 40 页引导页表、`kernel-0151` loader `memsize`、profile 档位、两个打包器的 `--mem-window`、`scripts/test-memory-window.py`）；Phase 4 GPU（`kernel-0152` 回收重试 + `NO_RANGE`、`kernel-0153` `gpu_ib256`、`patches/annibale/0003` AIR 缓存键、`scripts/test-gpu-phase4.py`、构建脚本缓存权限校验），以及各 Phase 报告列出的沙盒/CI 验证（见 `phase4/PHASE4_REPORT.md`）。
- **未做 / 待确认**：真机验证（D-01..D-10）；默认窗口仍为 7.75 GiB；`gpu_reclaim=0`/`gpu_ib256=0` 为默认，256-IB 与 BO spare 池未上真机；K90 未整体升级，NativeMetal 未启动。
- **`PENDING_DEVICE_TEST`**：D-01..D-10 全部；任何 FPS / 温控 / 内存实测值均不存在；§3.3 的 KVA 数字与 §4 的 256-IB 分块/回收模型是源码常量算术/策略模型，不是真机测量。
