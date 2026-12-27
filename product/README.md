# product/ — 六层产品 Profile（`port/iphone17promax` 分支）

本目录只做一件事：把「Darwin 被告知它是哪台 iPhone（L1）」与「它实际跑在哪台小米手机上（L2–L6）」写成一份可校验的数据，避免两者在代码里互相渗漏。

| 层 | 内容 | 数据位置 | 校验 |
|---|---|---|---|
| L1 Apple 产品身份 | 当前 `iPhone18,3` / `V57AP`，目标 `iPhone18,2`、`V54AP` / `t8150`、CPID `0x8150`、BDID `0x0E`、逻辑屏 `1320×2868@3x` | `iphone17promax.json` → `products.<id>.apple_product` | 与脚本内固定的已批身份比对；`--identity` 时与 IDNT blob 比对 |
| L2 物理板 | Xiaomi 15 Pro / `haotian` / `2410DPN6CC` / SM8750；物理内存规格两档（12/16 GB，`ram_gb` 待独立核对物理规格） | `device.board`、`device.memory` | 与仓库根 `board.dts` 比对；窗口档位与 loader `MAX_MEM_SIZE` / `MAX_MEM_SIZE_LIMIT`、kernel 引导页表预算交叉校验 |
| L3 SoC | SM8750 (`sun`) | `device.soc` | 与 `soc.dtsi` 比对 |
| L4 GPU | Adreno 830 `gen80000` | `device.gpu` | 只登记，不参与生成 |
| L5 真实面板 | 1440×3200、DCS 背光 15..0x3fff/614 | `device.panel` | 与 `board.dts` 的 `touch.coordinates` / `backlight` 比对 |
| L6 OS Profile | Darwin 26 / iOS 26.6.2 (`23G90`) / XNU 12377.121.6 arm64e / `ufs_darwin2` | `device.os` | 与 `scripts/pack-darwin26-boot.sh` 默认值、`upstream.lock [kernel]` 比对 |

红线：

- **L1 可以换，L2–L6 永远不能被 Apple 数据覆盖**（面板/GPU/SoC 描述的是这台小米 15 Pro）。
- Apple 专有数据（IPSW、`identity` IDNT blob）**不入库**；本目录只存公开的标识字段。
- `iphone17promax`（目标）与 `iphone17`（当前 V57AP 基线）、`iphone16pro`（历史 D93）并存：`active` 决定生成的头文件内容，仍指向手机现在能用的身份。

## 文件

| 文件 | 作用 |
|---|---|
| `iphone17promax.json` | 唯一数据源：`active`、`target`、两个产品条目、`device` 五层 |
| `../scripts/product_profile.py` | `show` / `check` / `gen` / `loader-args` / `mem-window TIER` / `selftest` |
| `../tools/hakios_product_profile.h` | **生成物**（勿手改）：`HAKIOS_PRODUCT_ACTIVE_*`、`HAKIOS_PRODUCT_UI_WIDTH/HEIGHT/SCALE`、`HAKIOS_PRODUCT_TUNINGS_*`、`HAKIOS_PRODUCT_EVENT_TIMING_PROFILE` |

消费方（已收拢的硬编码）：

| 原硬编码 | 现在 |
|---|---|
| `tools/mkxpc.c` 里的 `AID8023` / `V57` / `v57` 目录与 `V57.Default.plist` | `HAKIOS_PRODUCT_TUNINGS_*` / `HAKIOS_PRODUCT_EVENT_TIMING_PROFILE` |
| `tools/inject_calls.m` `dispW = 1206, dispH = 2622` | `HAKIOS_PRODUCT_UI_WIDTH/HEIGHT` |
| 上游 loader `run.c` 的 `"MQAC2"` / `"LL/A"` / `"A1865"`（`patches/kernel-0149-product-identity-bootargs.patch`） | 保持原默认值；payload 的 cmdline 可写 `product_model_number=` / `product_region=` / `product_regulatory=`，由本 profile 的 `apple_product.loader_strings` 经 `loader-args` → `pack-darwin26-boot.sh` 追加 |
| `pack-darwin26-boot.sh` / `pack_record.py` / `export-haotian-cache.sh` 帮助文案 `V57AP IDNT blob` | 改为中性「目标产品自己的 IDNT blob」 |

## 常用命令

```sh
python3 scripts/product_profile.py show        # 打印 active / target / device 六层
python3 scripts/product_profile.py check       # 全量一致性（CI check.yml 与 verify-build-gates.sh --static 都会跑）
python3 scripts/product_profile.py selftest    # 纯函数自测（含合成 IDNT blob，不含任何 Apple 数据）
python3 scripts/product_profile.py gen         # 改了 JSON 后重生成 tools/hakios_product_profile.h
python3 scripts/product_profile.py loader-args # 打包脚本调用：打印当前 active 的 loader_strings（未设则为空）
python3 scripts/product_profile.py mem-window 16gb   # 打印 payload "memsize" 值（off/default 无输出）
python3 scripts/test-memory-window.py --repo .       # Phase 3 内存窗口主机回归（需先 apply-patches）
```

## 内存窗口档位（Phase 3，`device.memory.window`）

`memory 7935 MB` 来自 loader 的 `MAX_MEM_SIZE`（7.75 GiB 窗口减去 1 MiB panic 日志区），不是总 RAM。
默认**开关关闭**：payload 不带 `memsize` 条目，窗口与基线一致。扩窗由打包器的独立开关
`--mem-window TIER` 写入 XNUP 的 `memsize` 条目（32 MiB 对齐文本），loader（`patches/kernel-0151`）取
`min(最大空闲块, memsize)` 并卡在 `MAX_MEM_SIZE_LIMIT = 0x480000000`（18 GiB）；kernel
（`patches/kernel-0150`）把 4K 引导页表从 20 页升到 40 页（2 L1 + 每 GiB 两条映射各 1 张 L2，18 GiB 用 38 页）。

| 档位 | `memsize` | 窗口上限 | memSize（窗口 − 1 MiB） | 说明 |
|---|---|---|---|---|
| 关（`off` / 默认） | 不写条目 | `0x1F0000000`（7.75 GiB） | 7935 MB | 与基线逐字节一致 |
| `12gb` | `0x2C0000000` | 11 GiB | 11263 MB | 12 GB 机型，留 1 GiB 顶边；空闲块更小时以空闲块为准 |
| `16gb` | `0x3C0000000` | 15 GiB | 15359 MB | 16 GB 机型，同上；需 32/40 页 |
| 硬上限 | — | `0x480000000`（18 GiB） | 18431 MB | 40 页引导页表；超过会被 loader 截断并打印 |

不伪造 `hw.memsize`（它始终是 XNU 按窗口自己算的），不改 16 GiB 的 zone VA，不引入 `owned_memory_size` /
`darwinboot-memory-size`。等核实实机物理内存规格（D-01）后，把 `device.memory.ram_gb` 填为 12 或 16，
再决定是否把默认档位锁定到对应档。

使用示例：

```sh
# 真机读数确认 16 GB 后，临时打包（fastboot boot 只读试验）
scripts/pack-darwin26-boot.sh ... --mem-window 16gb
# 启动日志应出现：memsize 3c0000000: window capped to 3c0000000 / memory 15359 MB
```

`check` 的退出码非 0 即失败；`verify-build-gates.sh --static` 会把每一行 `ok` / `fail` / `skip` 计入门禁。

## 切换到 iPhone 17 Pro Max 身份的步骤（等 IDNT 就绪后）

1. 本地从 **iPhone 17 Pro Max 自己的 IPSW** 生成 IDNT（Apple 数据只留本机，不提交），并在新系统卷上确认 `/Library/Audio/Tunings/` 的实际目录名与 `EventTimingProfiles/*.plist` 名称。
2. 把 `product/iphone17promax.json` 里 `products.iphone17promax.audio_tunings` 填成实际值（四个字段：`acoustic_dir`、`legacy_dir_upper`、`legacy_dir_lower`、`event_timing_profile`）；若拿到该产品的 `model_number` / `region_info` / `regulatory_model_number`，一并填入 `apple_product.loader_strings`。
3. 把 `"active"` 改为 `"iphone17promax"`。
4. `python3 scripts/product_profile.py gen`，然后跑 `check`、`selftest` 与 `verify-build-gates.sh --static`。
5. 打包时 `--identity identity.bin`；启动后核对日志 `identity: from the payload (t8150, 1320x2868)` 与 `sysctl hw.machine`。

只校验手里已有的 blob 是否属于某个产品（不改 `active`）：

```sh
python3 scripts/product_profile.py check --identity /path/to/identity.bin --product iphone17promax
```

期望结果：`platform t8150, 1320x2868@3`，root `model` 为 `iPhone18,2`。若文件其实是 D93 的，会明确报 `does not match product iphone17promax` 并提示它匹配 `iphone16pro`。

### 本机证据预检（只读）

用实际挂载的目标系统卷及已核对来源的目标 IDNT。参数来自该卷的实际名称，不猜测机型对应值。以下环境变量由机主在本地设置。

```bash
python3 scripts/product_profile.py preflight-target \
  --identity "$TARGET_IDNT" --volume "$TARGET_VOLUME" \
  --acoustic "$ACOUSTIC_DIR" --legacy "$LEGACY_UPPER" --timing "$TIMING_PLIST"
```

程序要求 IDNT 平台、逻辑屏和 root model 匹配，核对两个调音目录和时间配置文件名称、大小写、非空及卷内路径。输出候选字段，不改 active 或生成头文件。路径检查无法证明文件来源、配置内容或真机兼容性。不要把 IDNT、系统卷或调音文件提交到仓库。缺证据时保留当前基线。显示对照可独立按 [D-05 手册](../docs/POWER_HANDOFF.md) 进行。
