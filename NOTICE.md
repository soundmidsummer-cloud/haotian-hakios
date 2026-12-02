# NOTICE

本仓只含**设备描述与工具**，不含任何厂商或 Apple 的二进制文件。

## 来源

| 内容 | 来源 | 许可 |
|---|---|---|
| `board.dts` / `soc.dtsi` 的格式、以及生成它们的工具 | [HakiOS](https://github.com/oosexgang/hakios-xnu-kernel)（`tools/boards.py`、`tools/device.py`、`arch/arm64/boot/dts/_template/`） | APSL 2.0 |
| `scripts/*.sh`、`docs/*` | 本项目 | MIT |
| `.github/workflows/check.yml` | 改写自 HakiOS `samples/device-repo/.github/workflows/check.yml`（修正了失效的仓库名） | APSL 2.0 |

## 数值的来源与归属

`board.dts` / `soc.dtsi` 里的地址来自**这台手机自己的设备树**（`/sys/firmware/fdt`），
即厂商在其产品中分发的数据。仓内保存的是从中读取的具体数值（地址、尺寸、时序），
不是设备树文件本身；`work/` 下的原始 dtb/dts 已在 `.gitignore` 中排除，不随仓发布。

第三方移植仓（`superboyyy/hakios-arm64e-dada`、`iola1999/hackios-xnu-kernel`）只作为**交叉参考**，
用于指出哪些常量不在设备树里（H-18）。发生冲突时以本机设备树为准，冲突本身记录在
`docs/EVIDENCE.md`，不做静默取舍。

## 商标

HakiOS 是独立研究项目，与 Apple Inc.、Qualcomm、Xiaomi 均无关联，也未获其认可。
iOS、iPhone、Apple 是 Apple Inc. 的商标；Snapdragon、Adreno 是 Qualcomm 的商标；
Xiaomi、Redmi 是小米公司的商标。
