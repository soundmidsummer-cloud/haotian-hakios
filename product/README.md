# product/ — 六层产品 Profile（`port/iphone17promax` 分支）

本目录只做一件事：把「Darwin 被告知它是哪台 iPhone（L1）」与「它实际跑在哪台小米手机上（L2–L6）」写成一份可校验的数据，避免两者在代码里互相渗漏。

| 层 | 内容 | 数据位置 | 校验 |
|---|---|---|---|
| L1 Apple 产品身份 | 名称、型号 `iPhone18,2`、`V54AP` / `t8150`、CPID `0x8150`、BDID `0x0E`、逻辑屏 `1320×2868@3x` | `iphone17promax.json` → `products.<id>.apple_product` | 与脚本内固定的已批身份比对；`--identity` 时与 IDNT blob 比对 |
| L2 物理板 | Xiaomi 15 Pro / `haotian` / `2410DPN6CC` / SM8750 | `device.board` | 与仓库根 `board.dts` 比对 |
| L3 SoC | SM8750 (`sun`) | `device.soc` | 与 `soc.dtsi` 比对 |
| L4 GPU | Adreno 830 `gen80000` | `device.gpu` | 只登记，不参与生成 |
| L5 真实面板 | 1440×3200、DCS 背光 15..0x3fff/614 | `device.panel` | 与 `board.dts` 的 `touch.coordinates` / `backlight` 比对 |
| L6 OS Profile | Darwin 26 / iOS 26.6.2 (`23G90`) / XNU 12377.121.6 arm64e / `ufs_darwin2` | `device.os` | 与 `scripts/pack-darwin26-boot.sh` 默认值、`upstream.lock [kernel]` 比对 |

红线：

- **L1 可以换，L2–L6 永远不能被 Apple 数据覆盖**（面板/GPU/SoC 描述的是这台小米 15 Pro）。
- Apple 专有数据（IPSW、`identity` IDNT blob）**不入库**；本目录只存公开的标识字段。
- `iphone17promax`（目标）与 `iphone16pro`（当前基线）并存：`active` 决定生成的头文件内容，仍指向手机现在能用的身份。

## 文件

| 文件 | 作用 |
|---|---|
| `iphone17promax.json` | 唯一数据源：`active`、`target`、两个产品条目、`device` 五层 |
| `../scripts/product_profile.py` | `show` / `check` / `gen` / `loader-args` / `selftest` |
| `../tools/hakios_product_profile.h` | **生成物**（勿手改）：`HAKIOS_PRODUCT_ACTIVE_*`、`HAKIOS_PRODUCT_UI_WIDTH/HEIGHT/SCALE`、`HAKIOS_PRODUCT_TUNINGS_*`、`HAKIOS_PRODUCT_EVENT_TIMING_PROFILE` |

消费方（已收拢的硬编码）：

| 原硬编码 | 现在 |
|---|---|
| `tools/mkxpc.c` 里的 `AID8023` / `V57` / `v57` 目录与 `V57.Default.plist` | `HAKIOS_PRODUCT_TUNINGS_*` / `HAKIOS_PRODUCT_EVENT_TIMING_PROFILE` |
| `tools/inject_calls.m` `dispW = 1206, dispH = 2622` | `HAKIOS_PRODUCT_UI_WIDTH/HEIGHT` |
| 上游 loader `run.c` 的 `"MQAC2"` / `"LL/A"` / `"A1865"`（`patches/kernel-0142-product-identity-bootargs.patch`） | 保持原默认值；payload 的 cmdline 可写 `product_model_number=` / `product_region=` / `product_regulatory=`，由本 profile 的 `apple_product.loader_strings` 经 `loader-args` → `pack-darwin26-boot.sh` 追加 |
| `pack-darwin26-boot.sh` / `pack_record.py` / `export-haotian-cache.sh` 帮助文案 `V57AP IDNT blob` | 改为中性「目标产品自己的 IDNT blob」 |

## 常用命令

```sh
python3 scripts/product_profile.py show        # 打印 active / target / device 六层
python3 scripts/product_profile.py check       # 全量一致性（CI check.yml 与 verify-build-gates.sh --static 都会跑）
python3 scripts/product_profile.py selftest    # 纯函数自测（含合成 IDNT blob，不含任何 Apple 数据）
python3 scripts/product_profile.py gen         # 改了 JSON 后重生成 tools/hakios_product_profile.h
python3 scripts/product_profile.py loader-args # 打包脚本调用：打印当前 active 的 loader_strings（未设则为空）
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
