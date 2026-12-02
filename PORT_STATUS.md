# PORT_STATUS — Xiaomi 15 Pro (haotian) / SM8750 / Adreno 830

**本文件只记录当前版本经得起复查的状态。** 状态词汇严格取以下六种，含义固定：

| 状态 | 含义 |
|---|---|
| 未实现 | 没有代码 |
| 已实现 | 有代码/配置，逻辑完整，但未经编译 |
| 已编译 | 本版本产物真实存在，路径与哈希可查 |
| 已通过设备测试 | 在 `c6968f99` 上运行并留有日志 |
| 已完成验收 | 设备测试通过且功能符合验收标准，有日志+截图 |
| 存在阻塞 | 缺少本机无法获得的前置条件，已写明是什么 |

最后更新：2026-12-02 10:45 GMT+8 ｜ 基线：`hakios-xnu-kernel@d07af09`、`xnu-opencore@4a434f8`

---

## 0. 一句话结论

**这台手机目前还启动不了 HackiOS。** 已完成的是「可维护移植架构 + 经真机设备树验证的设备包 + 上游版本锁定」；
内核与 loader 尚未编译出产物，启动链未打通，所有 `features` 为空。任何「已移植/已适配」的说法目前都不成立。

---

## 1. 基础设施

| 项 | 状态 | 证据 |
|---|---|---|
| 硬件档案（真机采集） | 已完成验收 | `docs/HARDWARE_PROFILE.md`，证据 H-01..H-17 |
| 设备树获取与完整性校验 | 已完成验收 | H-05，949,118 B，magic/size 双校验 |
| 上游版本锁定 | 已完成验收 | `upstream.lock`，V-02 |
| 设备包 `board.dts` + `soc.dtsi` | 已完成验收 | `tools/boards.py check` → `2 boards, 2 SoCs: ok` |
| 设备包 vs 真机树逐值对照 | 已完成验收 | V-01：29 项一致、1 项有意差异、0 项错误 |
| 上游同步机制 | 已实现 | `scripts/sync-upstream.sh`，未在 CI 实跑 |
| CI（设备包校验） | 已实现 | `.github/workflows/check.yml`，未推送、未实跑 |

## 2. 启动链

| 项 | 状态 | 说明 |
|---|---|---|
| OpenDuet / opencore 生成 EFI | 未实现 | 上游 `xnu-opencore` 已分析，未在本机运行 |
| loader 编译 | **已编译** | `87,040 B`，PE32+ / aarch64 / subsystem 10（EFI 应用），两次构建 SHA256 一致：`59ca992d140cfeecfd171a3bf272f2c60b4705dd42e17c88087b904ce603079d`。命令：`scripts/build-loader.sh`。二进制内含 `platform_haotian` |
| loader 真机运行 | 未实现 | 依赖 opencore 生成 EFI；未做过任何 `fastboot boot` |
| `fb-base` 实测确认 | 存在阻塞 | 候选 `0xFC800000`（H-13），须由 loader 打印 `display W x H at` 确认 |
| 内核编译 | 存在阻塞 | 需 iPhoneOS SDK + Darwin Mach-O 工具链；本机 Windows/WSL 均无，见 `docs/PORT_PLAN.md` §2 |
| 内核启动 | 未实现 | 依赖上一行 |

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
| ~~B1~~ | ~~WSL 缺 `clang`/`lld`~~ **已绕过** | 不必装：用 LLVM-for-Windows 的 `clang` + `lld-link`，加一个只改写链接器参数的包装器（MSYS 会把 `/nodefaultlib` 当成路径）。`scripts/build-loader.sh` 已封装，见 H-21 |
| B2 | 缺 iPhoneOS SDK 与 Darwin 工具链 | 在 macOS 上构建，或接入自带 SDK 的构建机；GitHub Actions 的 macOS runner 可用 |
| B3 | 缺厂商 `gcc-sm8750.c` / `dispcc-sm8750.c` | 取小米开源的 SM8750 内核源码，读出三个时钟偏移并在真机读回验证（H-18） |
| B4 | `adreno { }` 的 `gmu`/`pdc` 不在设备树 | 自 `gpucc`/`gmu` 相关节点与厂商源码补齐 |
| B5 | Darwin 用户态依赖**未公开**工作树与 iPhone 设备树 | 只能由上游团队公开；本项目不绕过。这也是 loader 只能用占位 identity 的原因 |
| B6 | 无 GitHub 凭据 | 用户在 `git remote` 配置后推送；本机 `gh` 未安装、`git config` 为空 |

## 6. 下一步（按依赖顺序）

1. ~~解除 B1 → 编译 `loader.efi`~~ ✅ 已完成（`scripts/build-loader.sh`，H-21）
2. `opencore` 生成 EFI → `fastboot boot` → 读 `display W x H at`，确认或修正 `fb-base`（H-13）
3. 解除 B3 → 填 `clocks` 三项 → `backlight type="dcs"` → 重新 `check`/`compare`
4. 解除 B2 → 编译内核 → 首次 `cpus=1` 启动 → 日志中应出现 `board: haotian (Xiaomi 15 Pro, sm8750): no features listed`
5. 逐项开 `features`，每项都要有真机日志才改状态
