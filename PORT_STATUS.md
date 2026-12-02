# PORT_STATUS — Xiaomi 15 Pro (haotian) / SM8750 / Adreno 830

**本文件只记录当前版本经得起复查的状态。** 状态词汇严格取以下六种，含义固定：

| 状态 | 含义 |
|---|---|
| 未实现 | 没有代码 |
| 已实现 | 有代码/配置，逻辑完整，但未经编译 |
| 已编译 | 本版本产物真实存在，路径与哈希可查 |
| 已通过设备测试 | 在 `$SERIAL` 上运行并留有日志 |
| 已完成验收 | 设备测试通过且功能符合验收标准，有日志+截图 |
| 存在阻塞 | 缺少本机无法获得的前置条件，已写明是什么 |

最后更新：2026-12-02 20:55 GMT+8 ｜ 基线：`hakios-xnu-kernel@d07af09`、`xnu-opencore@4a434f8`

---

## 0. 一句话结论

**HackiOS 在这台手机上还没有启动成功过。**

已经有的：经真机设备树逐值验证的设备包、可复现的 loader、**一个真实的内核二进制**
（CI 上由 Apple 工具链链出，H-30）、以及 `validate` 无 error 的 EFI 目录（H-32）。

**内核已经真的运行过了——在 QEMU 里**（H-41）：整条链跑到 `exec /sbin/launchd` 才因缺 Apple 用户态而
panic，`errno 13`。这证明产物自洽，也证明"零输出立刻复位"不是构建问题。

还没做到的：**真机启动**。`fastboot boot` 后手机约 20-23 秒回到 Android，OpenDuet 没有任何可观测输出
（无串口、无 USB 枚举、pstore 空、XBL 日志无 ABL 记录，H-38）。手机每次自行恢复，未留不良状态。

`features` 仍为空，Darwin 用户态仍受阻（B5）。「在 QEMU 里跑起来」与「在这台手机上跑起来」是两件事，本文件分开记。

---

> **与本仓主线并行的旧血缘**：另有一条 K90 旧血缘（`hackios-xnu-kernel@haotian-port`）的移植在同一台手机上走到了**主屏完整显示**（时钟从 00:44 走到 00:53、电量 97%→96%、SpringBoard 崩溃 0 条），三条实证见 H-83..H-85 与 [`docs/FINDINGS-2026-11-28.md`](docs/FINDINGS-2026-11-28.md)。
>
> 那一份与本仓主线**没有共同祖先**：可写 APFS、GPU 使能与 Metal 的接线都不在 `common` 里，不能直接合。它的价值是**判据**——证明这台手机的屏、GPU 与 Metal 链路能工作，主线卡在真机启动时可以拿它对照。

## 1. 基础设施

| 项 | 状态 | 证据 |
|---|---|---|
| 硬件档案（真机采集） | 已完成验收 | `docs/HARDWARE_PROFILE.md`，证据 H-01..H-17 |
| 设备树获取与完整性校验 | 已完成验收 | H-05，949,118 B，magic/size 双校验 |
| 上游版本锁定 | 已完成验收 | `upstream.lock`，V-02 |
| 设备包 `board.dts` + `soc.dtsi` | 已完成验收 | `tools/boards.py check` → `2 boards, 2 SoCs: ok` |
| 设备包 vs 真机树逐值对照 | 已完成验收 | V-01：29 项一致、1 项有意差异、0 项错误 |
| 上游同步机制 | 已实现 | `scripts/sync-upstream.sh`，`--check` 实跑退出 0 |
| CI（设备包校验） | 已实现 | `.github/workflows/check.yml`，三条命令已在本机按 CI 的调用方式实测通过；未推送、未在 Actions 实跑 |
| CI（macOS 内核构建） | 已实现 | `.github/workflows/kernel-macos.yml`，YAML 已解析校验；未推送、**未在 runner 实跑** |

## 2. 启动链

| 项 | 状态 | 说明 |
|---|---|---|
| 手机侧 dump | 已完成验收 | `out/haotian/dump`：固件 1138 个文件 / 275 MiB、stock 设备树 4016 KiB、AVB footer、分区表、iomem（只读，H-23 起） |
| OpenDuet / opencore 生成 EFI | **已实现** | `out/haotian/EFI`（58 MB）已生成；`validate` 只剩 1 个 error（缺内核）。`PayloadBase` 已按 H-24 改为 `0xB9000000` |
| loader 编译 | **已编译** | `87,040 B`，PE32+ / aarch64 / subsystem 10；按新 payload 基址重编，sha256 `5f9224e7e38e1791dfe51b48b70d1cb6a5284141bdd9fe5331d61e62d21e034b`（H-24） |
| loader 真机运行 | 未实现 | **被内核阻塞**：opencore 的 `boot` 在 validate 有 error 时直接拒绝 |
| `fb-base` 实测确认 | 已实现（待运行复核） | 候选 `0xFC800000` 现获第二方独立佐证：opencore 自己报 `framebuffer 0xfc800000`（H-13 更新）。仍缺 loader 的 `display W x H at` 打印 |
| 内核编译 | **已编译** | GitHub Actions `macos-15`：`Mach-O 64-bit executable arm64`，20,798,432 B，sha256 `f8b449a3…`，`linked with apple's tools`；头已独立解析复核（H-30） |
| 镜像被 ABL 接受 | **已解决** | 原打包为 header v1，被拒（`Failed to load/authenticate boot image`）；改 v4 后 `Booting OKAY`（H-35，补丁 0002） |
| **内核运行（QEMU）** | **已验证** | 整条链在 QEMU 里跑通：`payload at 0xb9000000` → `XNULOADER v3` → `jumping to c154e4a8` → `Darwin Kernel Version` → `vm_page_bootstrap` → panic 于 `exec /sbin/launchd failed, errno 13`（B5 的预期终点）。H-41 |
| **OpenDuet 在真机上启动** | **已证实** | 静止照片显示四条阶段条纹（白/蓝/绿/黄）全部出现，即 OpenDuet 从建立屏幕到准备调用 loader 的每一步都成功（H-47） |
| 屏幕内容可读 | 待解决 | 条纹下方无文字；视频里的满屏文字在 720p 下不可读（H-46） |
| 屏幕内容可读 | **存在阻塞** | 绘制内容不可读、整体偏紫：Output 用了 Android 的逻辑分辨率 1080x2400，而面板原生 1440x3200（H-43）。已改为 1440x3200/1440 待复验 |
| 内核启动（真机） | 未实现 | 屏幕仍花屏，尚未读到 OpenDuet 打印的失败点 |

> **loader 的已编译不等于可启动。** 本次构建没有 iPhone 设备树（`$IOS/DeviceTree.bin`），
> `build.sh` 明确警告 "the loader is built with a placeholder identity, and Darwin will not start"。
> 这个 loader 能证明板级数据与工具链是通的，不能证明它能带起 Darwin。

## 3. 内核子系统

| 子系统 | 状态 | 阻塞点 |
|---|---|---|
| ARM64e / PAC | 未实现 | 设备为 arm64e 原生 PAC（SM8750 Oryon），但未编译验证 |
| SMP（8 核） | 存在阻塞 | `core-shift=8` 只能寻址 0–5 号核，超大核在 `Aff2=1`，需扩展 loader 核心模型（H-20） |
| GICv3 / 定时器 | 已实现（数据） | 地址已实证（H-06/H-07），驱动为上游通用代码，未编译 |
| 内存管理 | 已实现（数据） | 内存映射已实证（H-10） |
| 电源 / RPMh / 时钟 | 未实现 | RPMh 命令库地址未从设备树提取，`clocks` 三个偏移缺失（H-18） |
| 显示 | 存在阻塞 | 面板已确认 1440×3200@120（H-11/H-12）；`backlight type="soft"`，DCS 背光缺三个时钟偏移（H-18） |
| 触摸 | 未实现 | 控制器型号与总线地址未确认，`touch { }` 段为空 |
| 存储（UFS） | 已实现（数据） | `ufs = 0x1d84000`（H-15） |
| USB | 未实现 | `ssusb@a600000` 地址已知，驱动未适配 |
| 网络（Wi-Fi/BT） | 未实现 | `wcn7850`/`cnss-peach@b0000000` 地址已知，`ipc { }` 缺 `smem`/`smem-size` |
| GPU（Adreno 830） | 未实现 | `adreno { }` 缺 `gmu`/`pdc`（设备树不含），驱动未适配 |
| 音频 | 未实现 | `lpass { }` 段被生成器留空 |
| 基带 | 未实现 | 未开始 |

## 4. Darwin 用户态

| 项 | 状态 | 说明 |
|---|---|---|
| iOS 26 用户态镜像 | 存在阻塞 | 上游 `Documentation/darwin26-boot.md` 明示：`darwin/` 下脚本需要团队**未公开**的工作树（`darwin-renoir`）与解包的 IPSW |
| SpringBoard | 存在阻塞 | 依赖上一行 |

> 这一条是**上游文档写明**的限制，不是本项目没做。任何声称「可复现启动到 SpringBoard」的说法，
> 在只有公开仓库的条件下都不成立。

## 5. 阻塞清单（按解除难度排序）

| # | 阻塞 | 解除方式 |
|---|---|---|
| ~~B1~~ | ~~WSL 缺 `clang`/`lld`~~ **已解除** | 用 LLVM-for-Windows 的 `clang` + `lld-link`，加一个只改写链接器参数的包装器（MSYS 会把 `/nodefaultlib` 当成路径）。`scripts/build-loader.sh` 已封装（H-21） |
| ~~B2~~ | ~~缺 iPhoneOS SDK 与 Darwin 工具链~~ **已解除** | 走 GitHub Actions 的 `macos-15`：Xcode 16.4 自带 iPhoneOS18.5.sdk，内核已产出（H-30） |
| ~~B6~~ | ~~无 GitHub 凭据~~ **已解除** | 仓库已建并推送：`soundmidsummer-cloud/haotian-hakios` |
| **B7** | **OpenDuet 启动失败（镜像已被接受之后）** | 除屏幕外**所有观测通道已试尽**（H-38）：无串口、loader 的 USB 起不来、USB 枚举零变化、pstore 空、XBL 日志无 ABL 记录、QEMU 未能取得。唯一出口是人工观察屏幕条纹（白=OpenDuet 启动、蓝=MMU 开、绿=载荷就位）。已排除：header 版本（H-35 已修）、AVB 回滚（H-37） |
| **B8** | 日志拿不出来（USB 架构上不可用；分区路线失败） | USB：`usb.c` 要 UEFI 提供设备协议，OpenDuet 一行 USB 代码都没有，`install_protocol_interface` 是空桩（H-48）——需实现 DWC3 设备驱动。分区：改写 `rawdump` 已核实进了镜像，但日志未落盘且手机挂住（H-49），已回退 |
| ~~B3~~ | ~~缺厂商 `gcc-sm8750.c` / `dispcc-sm8750.c`~~ **已解除** | 不需要厂商私有源码：两个驱动都是 SoC 级、已在 Linux 主线。三值定为 `0x9000` / `0x80b0` / `0x27004`，各有两处独立来源（H-65），第三方的 `0x1004` 与 `0x127004` 为错值。真机读回作为验证 |
| ~~B4~~ | ~~`adreno { }` 的 `gmu`/`pdc` 不在设备树~~ **已解除** | 七个键全部落地（`gpu`/`gmu`/`gpucc`/`smmu`/`cx-misc`/`rscc`/`qfprom`），键名取自内核模板、地址取自本机 `reg-names`（H-67/H-68）。`pdc` 确认本机不存在该寄存器（GMU 的 reg-names 只有 `gmu` 与 `gmu_ao_blk_dec0`），不是缺项而是不适用 |
| B5 | Darwin 用户态依赖**未公开**工作树与 iPhone 设备树 | 只能由上游团队公开；本项目不绕过。这也是 loader 只能用占位 identity 的原因 |

## 6. 下一步（按依赖顺序）

1. ~~解除 B1 → 编译 `loader.efi`~~ ✅（H-21）
2. ~~opencore 生成 EFI 目录~~ ✅（H-23/H-24）
3. ~~解除 B2 → 编译内核~~ ✅ CI 产出，`validate` 零 error（H-30/H-32）
4. **定位启动失败点（B7）**：`opencore boot out/haotian/EFI --secs 180` 后**看屏幕**——
   记下条纹颜色（白/蓝/绿）与是否有文字、卡在哪一屏。这一条只需要眼睛，不需要再改代码
5. 若屏幕无信息 → 把 loader 的 `LOG_PARTITION` 与 opencore 的读取路径一起改到 `logfs`，
   重编 loader 再跑一次（注意会覆盖厂商日志，需先确认可接受）
6. 启动成功后：日志应出现 `board: haotian (Xiaomi 15 Pro, sm8750): no features listed`，
   并确认 loader 打印的 `display W x H at ADDRESS` 与 `board.dts` 的 `fb-base` 一致（H-13 才算闭环）
7. 解除 B3 → 填 `clocks` 三项 → `backlight type="dcs"` → 重新 `check`/`compare`
8. 逐项开 `features`，每项都要有真机日志才改状态
