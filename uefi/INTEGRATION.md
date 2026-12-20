# uefi/ — 提供的 OpenDuet UEFI 模块（保留原件 + 可复现构建）

本目录是 2026-12-19 已真机验证的 OpenDuet UEFI 工作区（`oosexgang/xnu-uefi` `v0.8.0` + 本地 SM8750
USB/SPMI/RPMh/OpenPick 补丁），按主仓要求**保留原样、不重写 UEFI**。主仓只增加了版本追踪与构建/校验适配：

| 路径 | 说明 |
| --- | --- |
| `repo/` | 提供的 xnu-uefi v0.8.0 源码快照（17 个文件改动：`Sm8750Usb.h`、`Usb.h`、`OpenDuet.c`、`OpenPick.S`、`OcUsbLib.py`、`OcRecoveryLib.py`、测试等）。原 `.git` 元数据本地保留为 `repo/.git-upstream-provided/`（不入库），上游 pin 由 `upstream.lock [uefi]` 记录。 |
| `patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch` | 对 `xnu-uefi@34f62f9b` 的完整本地补丁（17 文件，sha256 `0d756f54…`）。`logs/sm8750_usb.patch` 为交付时的同一补丁原件。 |
| `build.sh` | 构建适配器：`bash uefi/build.sh [--upstream DIR] [--out DIR] [--tests]`。调用源码自带 `Library.OcDuetLib.build`，校验 `ARMd/ODCF/SM8750/SPMI/RPMh/loader.efi` 指纹并写 `uefi.sha256`/`uefi.build.json`；不改 UEFI 源码。CI 用 `--upstream` 对锁定 pin 应用补丁后构建。 |
| `module.json` | 模块清单：上游 pin、许可证、补丁哈希、保留编译/验证产物及哈希、与主仓稳定路径的关系。 |
| `build/` | 已提供的 TWRP install 套件 `Darwin-OpenCore-TWRP-sm8750-install-{boot,diag}.zip`（待真机安装，见 `DEVICE_VERIFICATION.md` §12）。 |
| `logs/` | 真机/构建/只读取证日志、`OpenDuet.fd`（SPMI 版）、`OpenDuet_rpmh.fd`（RPMh 版，真机 cold/warm recovery 验证）、`OpenPick.new`、`real_dtb_recipe.txt` 等。 |
| `BUILD_RECORD.md`、`DEVICE_VERIFICATION.md`、`PORT_STATUS.md`、`EVIDENCE_LEDGER.md`、`HARDWARE_EVIDENCE.md`、`SM8750_M31_EUSB2_DESIGN.md`、`USB_DRIVER_AUDIT.md`、`README.md` | 交付时的构建/验证文档，保持原样。 |
| `tools/` | 交付时的构建/取证/生成工具脚本，保持原样。 |

## 仅本地保留（未入库，`.gitignore` 已排除）

- `repo/.git-upstream-provided/`：提供的上游 git 元数据（pin 已记录在 `upstream.lock`）。
- `reference/`：Linux/U-Boot/haotian DTS 参考提取物（7.4 MB，第三方参考资料，不参与 UEFI 构建）。
- `logs/install_run/dump/`、`logs/install_run/*.img`：真机分区/属性 dump 与大镜像（约 500 MB，含私有备份，**不发布到公共仓库**）。

## 验证命令

```sh
bash uefi/build.sh --check
bash uefi/build.sh --out out-uefi              # 从提供的 uefi/repo 快照构建 OpenDuet.fd
bash uefi/build.sh --upstream upstream/uefi --out out-uefi --tests   # 锁定 pin + 补丁 + 模块测试
python3 scripts/test-boot-interface.py --repo . --uefi-upstream upstream/uefi
```

真机结论边界以 `PORT_STATUS.md` 为准：USB 2 HS + ADB 已在 `fastboot boot` 与 `boot_a` 双启动 recovery 路径
DEVICE_VERIFIED；USB3/Type-C/RPMh CX/互连投票、repeater 写/初始化分支等未真机触发，不扩大结论。
新 UEFI 模块在 `kernel-macos.yml` 中构建为 `OpenDuet.fd` 并进入统一载荷/QEMU 接口测试；稳定真机启动路径继续使用
`upstream/bootloader`（xnu-opencore + `patches/opencore-*.patch`）构建的 `OpenDuet.bin`。
2026-12-19 H-153 / A-22（用户授权「真机启动」）：以 `OpenDuet.fd`（`856f10dd…`）+ 统一 `haotian-unified.xnup`（`8007e204…`）
构造的 v4 RAM 镜像经 `fastboot boot` 在 Xiaomi 15 Pro 真机一次启动到 XNU 12377 arm64e → OpenLaunchd `#` Shell
（`board haotian`、8 核、7935 MB、`PID 1 launchd`）；**仅 RAM 引导，未刷写任何分区/未改 `boot_a`**。
2026-12-19 H-154 / A-23（用户反馈 `no USB driver for this phone`）：统一载荷原先漏掉 OpenDuet 所需的 232 B
`usb-driver` 配方条目（驱动代码在 `OpenDuet.fd` 内）；`pack_boot_payload.py` 已补回该条目（sha256 `667461ae…`）。
提供的 loader（ADB 模式，无 kernel 条目的 `boot-xnuuefi-adb.img`：`OpenDuet.fd` + `cccfe6fa…` 257,536 B + `usb-driver`）
已真机 `fastboot boot` 验证 `adb devices` → `UEFI000001 device`，SM8750 USB 全套上电，ADB `info/log` 正常；主仓
XNULoader 自动启动镜像不启用 USB/ADB（其 `usb.c` 为 fastboot 协议且带 kernel 时不调用）。详见 `EVIDENCE_LEDGER.md` H-154。
2026-12-20 H-155 / A-24：H-154.4 的未打通项已解决——`boot/uefi-loader/haotian-multicore.patch` + `build.sh`（提供 loader 258,048 B `8504f428…`：`hakios,secondary-entry` 属性名 + SM8750 Aff2=1 大核探测）；ADB 镜像 `78af295c…` 真机 `adb shell start` → 7 核 Darwin `#` Shell 且 `UEFI000001` ADB 常驻（`adb shell log` 实时可读）。

2026-12-20 H-157 / A-26：新增 `uefi/patches/0002-opendu-hand-ufs-to-the-os.patch`（sha256 `8701cf23…`）——`duet_main` 仅在
`payload == NULL` 时调用 `ufs_start()`，让带载荷启动的 OpenDuet 把 UFS 控制器按 ABL 留下的 UFS-PowerDown 状态交给内核
`ufs_sm8750`（修复 H-156.4 的 `stage2: controller not ready/idle`）。本地 LLVM 新 `OpenDuet.fd` 1,708,032 B `b99abba0…`
（`uefi/repo` 快照与 `v0.8.0 + 0001 + 0002` 逐字节一致；CI 以 macOS 工具链重建为准）。真机验证：Phase 8 载荷在提供 UEFI
ADB 模式下挂上 sda35（40 checks 0 failed）并经 `backboardd`/`PosterBoard`/`SpringBoard` 运行 iOS 26 桌面（`metal=0`），
ADB `UEFI000001` 全程在线；详见 `EVIDENCE_LEDGER.md` H-157 / A-26。
CI（commit `845e2b5`）：`uefi` job（`uefi/build.sh --upstream ... --tests`）顺序应用 0001+0002、75 tests OK、接口 `190/190`，
macOS 工具链重建 `OpenDuet.fd` 1,708,032 B sha256 `a706606243ad4c5ec3cfa1ca909aee8d54b43e98a55b9a9cd0edc36a93647be3`；
`check` run `50564966325` 与 `kernel` run `50564966337` 均 success。
