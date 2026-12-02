# haotian-hakios — HakiOS 移植：Xiaomi 15 Pro

小米 15 Pro（`haotian` / `2410DPN6CC`）的 HakiOS 设备移植仓。本仓是**设备包 + 证据 + 工具**，
内核、loader 与驱动不在这里——它们在 [hakios-xnu-kernel](https://github.com/oosexgang/hakios-xnu-kernel)，
按 `upstream.lock` 锁定到具体提交。

仓库：<https://github.com/soundmidsummer-cloud/haotian-hakios>

SoC：Qualcomm SM8750（Snapdragon 8 Elite）｜GPU：Adreno 830｜16 GB / 512 GB｜Bootloader 已解锁｜KSU root

CI：`check`（设备包校验，每次推送）｜`kernel`（macOS 上编内核 + loader，手动或改动板级文件时触发）

---

## 现在到哪一步了

**还不能启动。** 内核和 loader 都已经编出来、EFI 目录校验无 error，但 3 次真机 `fastboot boot` 都没进到内核。
已完成的是一件更基础的事：把「这台具体手机的硬件事实」变成可复查、可校验、不靠记忆的数据。

| 已做到 | 怎么证明 |
|---|---|
| 真机硬件档案（28 项，含 GPU / 面板 / 存储 / 中断） | [`docs/HARDWARE_PROFILE.md`](docs/HARDWARE_PROFILE.md)，证据 H-01..H-17 |
| 设备树从真机取得并双校验（949,118 B，magic + 总长） | H-05，`scripts/capture-device.sh` 可重跑 |
| 设备包 `board.dts` + `soc.dtsi`，通过内核自身校验 | `tools/boards.py check` → `2 boards, 2 SoCs: ok` |
| 设备包与真机设备树**逐值对照** | **29 项一致，0 项错误**，1 项有意差异（见下） |
| 上游 4 个仓库版本锁定并在线校验 | [`upstream.lock`](upstream.lock)，`scripts/sync-upstream.sh --check` |
| loader 编译出真实产物，且跨平台逐字节一致 | `loader.efi` 87,040 B，Windows 与 macOS 编出同一 SHA256（H-21/H-24/H-30） |
| **内核二进制**（本项目第一个可上机产物） | `Mach-O 64-bit executable arm64`，20,798,432 B，`linked with apple's tools`（H-30） |
| 手机侧 dump + EFI 目录 | `out/haotian/dump`（固件 1138 文件 / 275 MiB）→ `EFI` 58 MB，`validate` **无 error**（H-32） |
| macOS CI 产出内核与 loader | `.github/workflows/kernel-macos.yml`（`macos-15`，Xcode 16.4 + iPhoneOS18.5.sdk） |
| **内核在 QEMU 里运行** | 整条链跑通到 `exec /sbin/launchd` 才 panic（errno 13，缺 Apple 用户态）：`payload at 0xb9000000` → `XNULOADER v3` → `Darwin Kernel Version` → `vm_page_bootstrap`（H-41） |
| **真机启动尝试** | **失败**：`fastboot boot` 后 20-23 秒回到 Android，OpenDuet 无可观测输出（H-33/H-38） |
| 镜像被 ABL 接受 | 需 boot header **v4**，v1 会被拒（H-35，补丁 0002） |
| 发现并绕开八个上游/环境陷阱 | 见下方「实证发现」 |

完整状态（含 8 个阻塞项与解除方式）：[`PORT_STATUS.md`](PORT_STATUS.md)

## 实证发现

**1. 样例 CI 的仓库名是死的。** 内核仓 `samples/device-repo/.github/workflows/check.yml` 里写
`oosexgang/xnu-kernel-qcom`，`git ls-remote` 返回空——该仓库不存在。照抄会让 CI 在 checkout 就失败。
本仓 CI 用 `hakios-xnu-kernel`（V-02）。

**2. 7 系列的 I/O 窗口不能照抄。** 上游文档给 7 系列 `io-base=0x00400000`，但 SM8750 的
GCC 时钟控制器在 `0x100000`，会被排除在窗口外；而 loader 把子节点地址写成 `地址 - io-base`
（`arch/arm64/boot/src/run.c:382,666`）。本仓按同一条规则重新派生为 `0x00100000 + 0x7FF00000`
（最低外设 → DRAM 基址），覆盖全部 331 个外设节点（H-19）。

还有一处**没有**解决的冲突：`dispcc-mdss-gdscr`，设备树说 `0x9000`，同 SoC 第三方移植说 `0x1004`。
两者不能同时成立，所以三项时钟偏移**不写入构建产物**，背光用上游文档的安全默认 `type="soft"`（H-18）。

**3. Windows 上直接编译 loader 会被 MSYS 打断。** lld-link 的 `/nodefaultlib`、`/Brepro`
会被 Git Bash 当成路径改写，链接报 "could not open"；全局关掉路径转换又会破坏脚本自身的
`gen_headers.py` 路径。解药是只改写链接器参数（lld-link 两种写法都接受），已封装进
`scripts/build-loader.sh`（H-21）。

**4. opencore 把小米的占位值当成了机型代号。** 它优先读 `ro.product.vendor.device`，而小米在那里写的是
`mivendor`，真实代号在 `ro.product.device`（`haotian`）。结果 dump 目录叫 `mivendor`，按 `haotian`
编译的 loader 认不出它。已改为把占位值回退掉，补丁留档在 `patches/`（H-23）。

**5. `0xF0000000` 这个默认 payload 地址在本机被占用。** 它落在 `trust_ui_vm_region`
（`0xF3800000` + `0x50_00000`）里。按 `/proc/iomem` 的"System RAM 减去 reserved"重算，选了
`0xB9000000`（134 MiB 空闲块内），并且必须在 loader 编译期与 config.plist 两处同时改（H-24）。

**6. `macos-14` 在本仓库直接不可用。** 第一次跑内核流水线，任务在**零步骤**下被 cancelled，注解写着
`The configuration 'macos-14-arm64-us-default' is not supported`。用一次性探针实测五个标签后改用
`macos-15`（arm64 / Xcode 16.4 / iPhoneOS18.5.sdk），见 H-27。

**7. `setup-macos.sh` 的检查清单不完整。** 它查 `gawk llvm python@3.12 xz`，但 `stage1.sh` 还要
`autoreconf` 和 `automake`；而 `ld64.lld` 也不在 `llvm` 的 bin 里、要另装 `lld`。
两个缺口都是靠跑一次 CI 才暴露的，见 H-28。

**8. 数据卷写满、GPU 固件、AIR 库：三件都在构建与启动的边界上。** 数据卷只剩 MB 级时 `tzinit` 以
SIGTRAP 退出、内核按「关键进程异常退出」直接 panic——症状是启动停在早期，不是「桌面画不出来」（H-83）。
GPU 服务要先有 `gen80000_zap.mbn`（H-84），Metal 要先有 `libannibaleair.dylib`（H-85）；两者都是
构建输入，缺了内核照常启动、桌面永远不出现，日志只有一句 `no AnnibaleGPU service` / `no compiler library`。
三者的命令与实测见 [`docs/FINDINGS-2026-11-28.md`](docs/FINDINGS-2026-11-28.md)。

## 目录

| 路径 | 内容 |
|---|---|
| `board.dts` | 这台手机有什么、在哪（面板、按键、RTC、loader 的 fb-base） |
| `soc.dtsi` | SM8750 的块地址（GIC、定时器、UFS、SPMI、TLMM、I/O 窗口…） |
| `docs/HARDWARE_PROFILE.md` | 真机硬件档案 |
| `docs/EVIDENCE.md` | 证据台账：每条数值的出处与复现命令 |
| `docs/PORT_PLAN.md` | 分期计划与每期的验收判据 |
| `PORT_STATUS.md` | 六态进度表 + 阻塞清单 |
| `scripts/capture-device.sh` | 从手机重采全部证据（只读） |
| `scripts/sync-upstream.sh` | 按 `upstream.lock` 取上游 / 检查是否移动 |
| `scripts/build-loader.sh` | 编译 `loader.efi`（Windows + LLVM，含 MSYS 参数修正） |
| `scripts/apply-patches.sh` | 把 `patches/` 应用到锁定版本的上游检出（`--check` / `--revert`） |
| `patches/` | 对上游的最小改动，附理由；每个补丁名对应一个检出 |

## 先复现，再谈移植

```sh
scripts/capture-device.sh                    # 只读采集，写 work/device/
scripts/sync-upstream.sh                     # 取上游到 upstream/，锁定提交
scripts/sync-upstream.sh --check             # 上游有没有动
```

把设备包交给内核的工具校验（需要内核检出）：

```sh
bash scripts/sync-upstream.sh
cd upstream/kernel
python3 tools/device.py add --from ../../device/haotian   # 或用本仓根目录
python3 tools/boards.py check
python3 tools/boards.py compare haotian --dts ../../work/device/haotian.dts \
        --panel qcom,mdss_dsi_o2_42_02_0a_dsc_cmd
```

构建：[`BUILDING.md`](BUILDING.md)。

## 边界

- 不提交厂商的固件与设备树（`work/`、`*.dtb` 已忽略）。
- 不提交 Apple 的任何文件（IPSW、系统镜像、由其生成的身份）。
- 只做只读采集；启动一律用 `fastboot boot` 从 RAM 运行，不写手机存储。

## 许可

设备包与工具按 MIT。`board.dts` / `soc.dtsi` 的格式与工具来自 HakiOS（APSL 2.0），来源见 `NOTICE.md`。
HakiOS 是独立研究项目，与 Apple、Qualcomm、Xiaomi 均无关联。
