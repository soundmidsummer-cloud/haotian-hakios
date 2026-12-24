# 构建记录与底层工具

> 首次部署请从 [main 部署指南](docs/DEPLOY.md) 开始。下文保留不同阶段的主机环境与实验步骤。OpenLaunchd、Darwin 26 单镜像和 P8 驻留载荷各有用途，请勿串用。

上游 `Documentation/building.md` 是权威；这里只补本机（Windows 11 + WSL Ubuntu 24.04）的实际情况。

## 本机能力实测（2026-12-02）

| 工具 | Windows | WSL Ubuntu 24.04 | 用途 |
|---|---|---|---|
| `adb` 37.0.1 | ✅ `C:\dev\android-sdk\platform-tools` | — | 采集、`fastboot boot` |
| `fastboot` | ✅ 同上 | — | 启动 |
| `clang` / `lld` | ✅ `C:\Program Files\LLVM`（Windows 版，loader 用它编成） | ❌ **缺** | 编译 loader |
| `autoconf` / `automake` | — | ✅ `~/local/bin`（源码装，无 root） | 内核 `stage1` |
| `tcsh` | — | ✅ 解包 deb 放进 `-deps/stage1/host/bin` | 内核 `stage1`（XNU 的 doconf 是 csh） |
| `dtc` | ❌ | ✅ `/usr/bin/dtc` | 设备树 dtb↔dts |
| `python3` | ✅ 3.13.12 | ✅ 3.12.3 | 上游工具链（要求 ≥3.12） |
| `git` / `make` / `gcc` | ✅ | ✅ | 校验、`make check` |
| `shellcheck` | ❌ | ❌ | `make lint` |
| Docker | ❌ | ❌ | 上游的 UEFI 构建镜像 |
| iPhoneOS SDK / Darwin 工具链 | ❌ | ❌ | **编译内核** |

`sudo` 在 WSL 需要密码，因此 `apt install` 无法由脚本自动完成——这是 B2 里「在 WSL 装 clang/lld」这一步需要你来做的原因。
loader 已经不需要它了（Windows 的 LLVM 够用，`scripts/build-loader.sh`）；内核仍然需要，因为还差 iPhoneOS SDK。

## 1. 校验设备包（不需要编译任何东西）

```sh
bash scripts/sync-upstream.sh
mkdir -p work/pkg/haotian && cp board.dts soc.dtsi README.md work/pkg/haotian/
python3 upstream/kernel/tools/device.py add --from "$PWD/work/pkg"
cd upstream/kernel
python3 tools/boards.py check                          # 期望: 3 boards, 3 SoCs: ok (含 haotian)
python3 tools/boards.py status haotian
```

## 2. 应用补丁

```sh
bash scripts/sync-upstream.sh        # 先按 upstream.lock 取到锁定版本
bash scripts/apply-patches.sh        # patches/*.patch；--check 只验证，--revert 撤回
```

补丁名 `<检出>-NNNN-<slug>.patch` 决定它打到哪个目录（`opencore-*` → `upstream/bootloader`）。
上游是锁定到提交的，补丁打不上说明上游语义变了，应重新读代码而不是强行打。

## 3. Loader（解除 B1 后）

```sh
wsl -d Ubuntu-24.04 -- bash -lc 'sudo apt install -y clang lld shellcheck'
cd upstream/kernel
LOADER_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL' bash arch/arm64/boot/build.sh  # -> arch/arm64/boot/loader.efi
```

产物是 PE 格式的 EFI 应用；构建脚本会自己从现有设备包生成 `build/boards/platforms.h`，
所以 `haotian` 必须在 `arch/arm64/boot/dts/` 里（第 1 步已经放进去了）。

## 4. 内核、Loader、OpenDuet 与 OpenLaunchd（走 `macos-15` CI）

需要 **macOS + Xcode + iPhoneOS SDK**。Linux 上可以跑 `BUILD_CONFIG=build.config.arm64.llvm make kernel-check`
（只做编译与链接检查，产物不是能上机的镜像）。

**主推工作流**：`.github/workflows/kernel-macos.yml` 在 `macos-15`（Apple silicon，Xcode 16.4 + iPhoneOS 18.5 SDK）上：
1. 自动检出锁定版本的 `hakios-xnu-kernel` 与 `xnu-opencore` 并顺序打齐 `patches/*.patch`；
2. 注入本仓 `haotian` 设备包，编译 `mach.development.bcm2837`、`loader.efi`（`PAYLOAD_BASE=0xB9000000`）、`OpenDuet.bin`、`launchd`（`OpenLaunchd`）与带 `0755` LF manifest 的 `root.img`；
3. 在 CI 内直接运行 `qemu-system-aarch64` 端到端启动门禁，验证进入 `OpenLaunchd` Shell 且无 `errno 13` / Panic 后再上传 artifact。

```sh
# 本地 macOS 手动构建（参考）
bash scripts/setup-macos.sh --check
bash kernel/build.sh -j$(sysctl -n hw.logicalcpu)
LOADER_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL' bash arch/arm64/boot/build.sh
```

## 5. 笔记本一键拉取 CI 产物并打包 `boot.img`

确保手机曾在 Android（USB 调试 + KSU Root）下采集过一次 `upstream/bootloader/out/haotian/dump`（若尚未采集，按脚本提示执行一次 `./opencore dump --root`），随后直接运行：

```sh
bash scripts/fetch-ci-and-pack.sh
```

脚本会自动同步上游、应用全部补丁、拉取当前分支最近一次成功的 `kernel-macos.yml` 产物、校验 SHA-256、强制写入最新 `board.dts` / `soc.dtsi`（含 `tlmm = 0x0f100000`）与 `0755` `root.img`、执行 `opencore validate` 并打出 Header v4 + AVB 的 `upstream/bootloader/out/haotian/boot.img`。

打包完成后脚本在镜像旁写 **构建记录**（`scripts/pack_record.py`）：

- `boot.img.sha256`：`<sha256>  boot.img`（可在该目录 `shasum -a 256 -c boot.img.sha256` 或 `sha256sum -c` 复核）
- `boot.img.build.json`：`boot_img` 的 SHA256/字节数、`kernel`/`loader`/`OpenDuet`/`launchd`/`root.img` 输入哈希、artifact `build-manifest.json` 的 sha256 / `git.head` / `ci_run_id` / 补丁数、打包时的 repo HEAD 与 `cmdline`/`pack_args`

信任检查：下载的 CI 产物必须带 `build-manifest.json`，其 `git.head` 必须等于 workflow run 的 `headSha`、`build.ci_run_id` 必须等于 run id；`OpenDuet.bin`/`launchd`/`root.img` 缺失直接报错（不再保留旧的本地 EFI 文件）。`git.head` 与 repo HEAD 不同时仍可打包取产物，但记录会标 `head_matches_repo=false`、`allow_different_head=true` 并打印说明。脚本可单独复查：`bash scripts/verify-build-gates.sh --pack upstream/bootloader/out/haotian`（校验 `.sha256`/`.build.json`/输入/manifest/repo HEAD 新鲜度，全部 `ok` 才 PASS）。

直接由本机 `scripts/pack-darwin26-boot.sh` 打包（`--artifact-dir` 或 `--run-id`）时同样先做 artifact 信任检查（`mach.development.bcm2837`/`loader.efi`/`OpenDuet.bin` 必须等于 manifest `build.artifact_file_sha256`，`git.head != repo HEAD` 默认中止、`--allow-different-head` 才放行并记录），打包前删除旧镜像与旧 sidecar，打包后写同样的 `.sha256`/`.build.json`。新增选项 `--fb-console-keep 1`：在 `--extra-args` 未设置 `fb_console_keep=` 时追加 `fb_console_keep=1`（诊断用：保持内核控制台留在屏上——`keep=1` 时 `show()` 跳过用户态帧的绘制/翻转，用户态画面不被呈现，并非盖在 UI 之上；默认 0 不改变原 boot-args）。Darwin 26 载荷新增必需文件 `darwin26-arm64e/haptic_check`（复制到 `/hakios/bin/haptic_check`），缺少它的旧 CI 产物会在预检阶段明确失败。

## 6. 临时加载已经校验的镜像

```sh
bash scripts/boot-now.sh                     # 默认镜像 upstream/bootloader/out/haotian/boot.img
bash scripts/boot-now.sh --img /path/boot.img  # 指定其它已记录镜像
```

`boot-now.sh` 在接触 `adb`/`fastboot` **之前**校验构建记录：`<img>.sha256` 与 `<img>.build.json` 缺失 → 拒绝启动（exit 1）；存在则必须通过 `python3 scripts/pack_record.py verify --img <img>`（镜像实际 SHA256 同时等于 `.sha256` 与 `build.json boot_img.sha256`，输入与 artifact manifest 一致），否则中止；通过后打印 `boot.img sha256`、`manifest_head`、`ci_run_id`、`recorded_at`。仅在调试时用 `--allow-unrecorded` 跳过该门禁（打印 WARNING；任何真机首启都不应使用）。

Phase 1 真机验收判据，按顺序：

1. `OpenDuet` 四色条纹后，`loader.efi` 在屏幕打印 `DISPLAY 1440 X 3200 AT FC800000`、`PLATFORM HAOTIAN` 及 8 核 MPIDR（H-79/H-81 已通过）
2. XNU 内核以 `console_scale=2`（16×32 大字体）滚动启动日志，打印 `board: haotian (Xiaomi 15 Pro, sm8750)`
3. PID 1 `OpenLaunchd` 正常拉起（无 `errno 13`），显示 `OpenCore Boot Menu` 5 秒倒计时后进入 `OC: OpenCore HakiOS 0.7.5`
4. 自动执行 `OC/Tools/startup.sh`（输出 `hw.board.*`、`uptime`、`ls /`、`df`、`ps`）并停留在 `#` 提示符
5. **Phase 1 闭环后，才按 `PORT_STATUS.md` 进入 Phase 2 逐项测试 `cpus=8`、`buttons=1`、`thermal=1`、`backlight=1`。**

## 7. 关于 `work/` 与固件

`scripts/capture-device.sh` 写 `work/device/`，其中含厂商设备树，**不进版本库**（`.gitignore` 已排除）。
厂商固件同理：需要时从手机 `/vendor/firmware*` 拉取，只在本机使用，不提交、不发布。

## 8. 两个必须自备的构建输入

GPU 服务与 Metal 各自要一个文件才能工作。两个都不在仓库里，也都不属于设备树：少了它们，内核照常启动、
桌面永远不出现，构建日志一句提示都没有（H-84/H-85）。

| 文件 | 从哪来 | 放哪 | 缺了会怎样 |
|---|---|---|---|
| `gen80000_zap.mbn` | 手机 `/odm/firmware/`，12,088 字节，sha256 `e8890669…` | 启动卷 `fw/`（主线 `fw-gpu/`） | `adreno8: 18: FAILED`，不注册 `AnnibaleGPU`，只报 `no AnnibaleGPU service` |
| `libannibaleair.dylib` | `tools/mk-mesa.sh` 的 arm64e 产物，安装名 `/annibale/lib/libannibaleair.dylib` | 启动卷 `lib/`（主线 `/annibale/lib/`） | Metal 无编译器，只报 `no compiler library` |

自检：

```sh
# zap：ELF32、字节数与哈希
file gen80000_zap.mbn && sha256sum gen80000_zap.mbn

# AIR：arm64e 与安装名
lipo -archs libannibaleair.dylib          # 期望: arm64e
otool -D  libannibaleair.dylib            # 期望: /annibale/lib/libannibaleair.dylib
```

旧血缘的 `userland/build.sh` 已把这两条检查写成硬失败（`patches/legacy-haotian/kernel-0002`）；
新主线请把同样的检查放在打包之前，不要依赖“有就拷、没有就跳过”。

---

## 2026-12-16 补充：构建完整性门禁（A-03）

- `bash scripts/verify-build-gates.sh --static`：每次 push（`check.yml`）与 kernel 构建补丁应用后运行；检查补丁编号/重号/允许空位（`kernel-0005` 已并入上游）、kernel 构建清单含关键驱动（`cs35l43.c`、`BoardHaptics.cpp` 等）、workflow 触发路径与产物字样、pack 默认 `cs35l43=5`、loaders `acoustic_id=8023`。
- `python3 scripts/build_manifest.py --out build-manifest.json ...`（或 `scripts/build-manifest.sh`）：CI 在 macOS 构建与 QEMU 冒烟后生成 `out-artifacts/build-manifest.json`（分支/HEAD/工作区、`upstream.lock` sha256、全部补丁 SHA256、XNU 版本/架构、编译器/SDK、构建命令、CI run id、产物及目录全部 SHA256），并随 artifact 上传 14 天；`--check FILE` 校验源码状态与构建时一致。
- `bash scripts/verify-build-gates.sh --built out-artifacts`：校验产物非空/Mach-O/PE magic、内核二进制含 haptics/GPU/BT/触控等关键驱动字符串、`HakiosAudio` 含 Actuator I/O 标记、manifest 与磁盘 SHA256 及 `SHA256SUMS` 一致；失败则 CI 不上传。
- 完整缺陷清单与 schema：见 [`docs/BUILD_INTEGRITY.md`](docs/BUILD_INTEGRITY.md)。
- 本地（无工具链）只可跑 `--static` 与生成源码 manifest；`--built` 需 macOS CI 或等价的真实产物目录。

## 2026-12-16 补充（A-12 Round-2）：boot.img 构建记录 / 信任检查 / `--pack` 门禁

- `python3 scripts/pack_record.py selftest`（`check.yml` 新增步骤）：临时目录内合成镜像/产物/manifest/临时 git 仓，正向 + 反向（镜像改字节、`.sha256` 缺失/错误/文件名不符、manifest 产物哈希被改、输入被改/缺失、repo HEAD 前进、head 不同时 write 拒绝/放行）。
- `bash scripts/verify-build-gates.sh --pack DIR`：校验 `DIR/boot.img` + `DIR/boot.img.sha256` + `DIR/boot.img.build.json`，逐项 `ok`/`FAIL`，任一失败 exit 1。
- `pack-darwin26-boot.sh` 增加 `--fb-console-keep 0|1`、`--allow-different-head`，要求 `darwin26-arm64e/haptic_check`，删除旧镜像+sidecar 并用临时文件 + `os.replace` 原子写镜像。
- `fetch-ci-and-pack.sh` 校验 manifest `git.head == gh run view headSha`、`ci_run_id == RUN_ID`，`OpenDuet.bin`/`launchd`/`root.img`/（新产物）`haptic_check` 必须存在；`boot-now.sh` 拒绝无构建记录的镜像（`--allow-unrecorded` 仅供调试）。
- `--static` / `--built` 新增字面量：`tools/haptic_check.c`（`/dev/hakios-haptic`、`haptic_check: PASS`）、内核 `cs40l26: tap write failed`（0074）/`cs40l26: vibration write failed`/`cs40l26: actuator waveform below threshold`/`cs40l26: ...` 源码 `ENXIO`（0076）、`audio_plugin.c` `sink_open(void)`（0075）与 `hakios: audio: actuator write failed (errno %d)`（0076）、`HakiosAudio` `actuator write failed`、`kernel-macos.yml` 含 `tools/haptic_check.c` 与 `haptic_check`、`gpu2-metal-macos.yml` paths 含 `patches/gpu2/*.patch`。合并 `kernel-0076` 与 haptics/GPU 代理改动后整树通过。
- 完整字段/流程/同步清单：见 [`docs/BUILD_INTEGRITY.md`](docs/BUILD_INTEGRITY.md) §7、§8。


---

## 2026-12-19 A-21 补充：统一启动链工程（OpenDuet UEFI → XNULoader → XNU → Darwin）

接口契约与核对表见 [`docs/BOOT_CHAIN_INTERFACE.md`](docs/BOOT_CHAIN_INTERFACE.md)。本轮不重写 UEFI/XNULoader、不改
`patches/kernel-*.patch`（80 个）与 `patches/opencore-*.patch`（8 个），也不更换真机稳定路径的 `OpenDuet.bin` 构建。

### 两个 UEFI 入口（稳定路径 vs 提供的 UEFI 模块）

| 用途 | 源 / pin | 构建 | 产物 |
| --- | --- | --- | --- |
| 稳定真机路径（未改） | `upstream/bootloader` = `oosexgang/xnu-opencore@4a434f86` + `patches/opencore-0001..0008` | `OcDuetLib.build`（CI job `uefi` 第一步） | `OpenDuet.bin`（本机/CI 复现 `8f26101e…`，与 A-20 实机件一致） |
| 提供的 UEFI 模块（`uefi/`，保留原件） | `uefi/repo` = `oosexgang/xnu-uefi` `v0.8.0`（`34f62f9b`）+ `uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch`（17 文件） | `bash uefi/build.sh --upstream upstream/uefi --out out-uefi --tests` | `OpenDuet.fd`（1,708,032 B；CI macOS `856f10dd…`；交付实测件 `uefi/logs/OpenDuet_rpmh.fd e034f7da…`） |

`uefi/` 保留交付时的源码快照、配置、TWRP install 套件（`uefi/build/*.zip`）、实测 OpenDuet/OpenPick 文件与日志；
`uefi/repo/.git-upstream-provided/`、`uefi/reference/`、`uefi/logs/install_run/{dump,*.img}` 仅本地保留（`.gitignore` 已排除，
含私有分区 dump/大镜像）。模块说明见 [`uefi/INTEGRATION.md`](uefi/INTEGRATION.md)。

### XNULoader 模块（`boot/xnuloader/`）

- 源：`upstream/kernel/arch/arm64/boot/`（`upstream.lock [xnuloader]` 与 `[kernel]` 同 SHA `f6255b62…`；CHANGELOG 记录
  前身 `base/xnuloader/`；NOTICE/`LICENSES/other/APSL-2.0`）。版本串 `XNULOADER v3`；上游构建 `arch/arm64/boot/build.sh`。
- 适配器：`boot/xnuloader/build.sh [--kernel DIR] [--out DIR] [--check]`（清单 `boot/xnuloader/module.json`）：
  校验 pin 与 `[xnuloader]` 别名 → 强制 haotian 载荷参数 `-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL`
  （非 QEMU 默认 `0xF0000000`，也非 K90 的 `0xF0000000/0x03700000`）→ 将本仓 `board.dts`/`soc.dtsi` 落到
  `arch/arm64/boot/dts/haotian/` → 调上游 `build.sh` → 校验生成的 `platforms.h`（`platform_haotian` 的 `fb_base=0xfc800000`、
  `io_base=0x00100000`、`cores=8`、`core_shift=8`、`small_cores=0x3f`，且无 `annibale`）与 PE32+ AArch64/DIR64 重定位/指纹串，
  写 `loader.efi`、`loader.sha256`、`loader.build.json`。不复制、不重写 loader 源码。
- `scripts/build-loader.sh` 改为 Windows Git Bash 的薄启动器（定位 LLVM for Windows 后转调 `boot/xnuloader/build.sh`）；
  本机复现 `loader.efi 92,672 B sha256 fa280676…`，与 CI/真机件 A-20 完全一致。

### 启动链接口测试 / QEMU / 统一载荷

```sh
python3 scripts/test-boot-interface.py --repo .                                  # 源码契约（含 haotian 板级/许可证/接口）
python3 scripts/test-boot-interface.py --repo . --uefi-upstream upstream/uefi    # + 校对 UEFI 快照 = pin + 补丁
python3 scripts/test-boot-interface.py --repo . --artifacts out-artifacts --strict --json out-artifacts/boot-interface.json
python3 scripts/pack_boot_payload.py --selftest
python3 scripts/pack_boot_payload.py --artifacts out-artifacts --arch arm64e --out out-artifacts
python3 scripts/pack_boot_payload.py --verify out-artifacts/boot-payload
python3 scripts/make_qemu_chain_image.py --kind stable|uefi --artifacts out-artifacts --libs <boot/opencore> --kernel upstream/kernel --out /tmp/qemu-chain
python3 scripts/qemu_boot_test.py --image /tmp/qemu-chain/qemu-duet-<kind>.img --arch arm64e --label <kind>
```

- 接口测试覆盖：EFI 入口/PE 加载、XNULoader 实际调用的 14 个 Boot Service + 2 个 Runtime Service 逐项存在、XNUP 载荷格式、
  内存映射/载荷预留、FDT（`darwin-board` 等）/GOP framebuffer（`fb_base=0xFC800000`）、Mach-O/`boot_args`（`BOOT_LINE_LENGTH=1024`）、
  **ExitBootServices 契约（XNULoader 有意不调用，UEFI 常驻以支持内核回跳）**、未复制 K90 参数、UEFI 快照可复现。
- 统一载荷 `out-artifacts/boot-payload/`：`MANIFEST.json`（`hakios.boot-payload/1`）+ `SHA256SUMS` + `uefi/OpenDuet.fd`、
  `uefi/OpenDuet-stable.bin`、`xnuloader/loader.efi`、`xnu/mach.development.bcm2837`、`darwin/{launchd,root.img,darwin26-arm64e,…}`、
  `payload/haotian-unified.xnup`（loader+kernel+ramdisk+haotian boot-args，cmdline 取补丁后 `Devices.json` 的 `haotian`
  `DEFAULT_ARGS + first_bootargs`）；并生成确定性 `haotian-boot-payload-<arch>.tar.gz` + `.sha256`。
- `scripts/qemu_boot_test.py` 在 QEMU `virt` 上分别对 **stable OpenDuet.bin** 与 **提供的 OpenDuet.fd** 跑完整
  OpenDuet → XNULoader → XNU → OpenLaunchd 链，断言各阶段串口标记、无 `PANIC:`/`errno 13`、arm64e loader PAC 自测
  （`ROUNDTRIP-OK`/`KEYMEM mism=0`）与两次 `pac_check` 全过；结果写 `qemu-boot-{stable,uefi}.{json,log}`。

### 工作流与稳定路径

`.github/workflows/kernel-macos.yml` 现为 4 个 `macos-15` job：`uefi`（稳定 `OpenDuet.bin` + 提供模块 `OpenDuet.fd` + 模块测试）、
`xnuloader`（XNULoader）、`xnu`（XNU 12377 arm64e + Darwin 26 用户态 + OpenLaunchd root.img，步骤主体沿用原工作流）、
`boot-payload`（下载三组件 artifact → 打包统一载荷/SHA256 → 严格接口测试 → 两条 QEMU 门禁 → manifest/`--built` 门禁 →
上传最终 `haotian-kernel-<sha>`；组件 artifact 分别归档）。最终 artifact 仍含顶层同名文件与 `SHA256SUMS`/`build-manifest.json`，
`fetch-ci-and-pack.sh` / `pack-darwin26-boot.sh` / `boot-now.sh` 稳定路径不变（`fetch-ci-and-pack.sh` 仅增加在多 artifact 运行中定位
`build-manifest.json` 的查找，兼容旧布局）。`check.yml` 增加接口契约测试与统一载荷打包自测，并检出/校验 `xnu-uefi` 固定 tag。
`upstream.lock` 新增 `[xnuloader]`（kernel 别名）与 `[uefi]`（`xnu-uefi` `v0.8.0`）；`scripts/sync-upstream.sh --check` 支持 tag ref。

CI 验证（commit `8c2bd48`）：`check` run `50490142855` **success**；`kernel` run `50490142876` **success**（`uefi`/`xnuloader`/`xnu`/
`boot-payload` 全过；两条 QEMU 门禁 PASS；最终 artifact `17311005824` 41,377,641 B，上传 sha256 `11c4eab5…`）。详见
`EVIDENCE_LEDGER.md` A-21。全程未连接/刷写手机，未改任何原厂分区。

## 2026-12-19 H-153 / A-22：真机 RAM 启动验证（提供的 OpenDuet.fd + 统一载荷）

本轮经用户授权做了一次真机 `fastboot boot`（**仅 RAM 引导，未 flash/erase/写任何分区**；设备 `c6968f99`，haotian，slot a，已解锁）。
被测对象是 A-21 的统一链：提供 UEFI `OpenDuet.fd 856f10dd…` + 统一 `payload/haotian-unified.xnup 8007e204…`
（`loader.efi fa280676…` + `kernel fedc1444…` + `ramdisk a77c94d6…`）。

真机 RAM 镜像的构造（本机，可复现；脚本在 `work/realdevice/build_ram_boot.py`，`work/` 不入库）：

```python
import sys, pathlib
sys.path.insert(0, 'uefi/repo/boot/opencore')
from Library import OcDuetLib, OcAvbLib
duet  = pathlib.Path('work/tmp/ci_final/x/OpenDuet.fd').read_bytes()                   # 提供 UEFI（CI 产物）
pay   = pathlib.Path('work/tmp/ci_final/x/boot-payload/payload/haotian-unified.xnup').read_bytes()
stock = pathlib.Path('uefi/logs/install_run/boot_a_twrp_backup.img').read_bytes()      # 原厂 boot_a（取 AVB footer 参数）
fw    = OcAvbLib.read_footer(stock)
raw   = OcDuetLib.boot_image(duet, pay, b'', (0xFC800000, 1440, 3200, 1440),
                             header_version=4, payload_base=0xB9000000, os_version=0, cmdline='', page=4096)
img   = OcAvbLib.hash_footer(raw, fw['partition_size'], fw['properties'], fw['kernel_cmdline'])
pathlib.Path('work/realdevice/boot-xnuuefi-unified.img').write_bytes(img)
```

- 产出 `boot-xnuuefi-unified.img` 100,663,296 B，sha256 `b72a56b8873a50b8568b5046b5945ff9c9026ed67a289009dd5a84de8cfa7772`
  （v4 头、`kernel_size=7,967,267`、gzip 解压 28,192,432 B = 配置后 `OpenDuet.fd` 1,708,032 B + XNUP 26,484,400 B；
  `ODCF` 配置 `payload_base=0xb9000000`/`payload_max=0x04000000`/fb `0xFC800000×1440×3200`；AVB footer 同 `boot_a` 原厂属性）。
- 发送：`fastboot boot work/realdevice/boot-xnuuefi-unified.img` → `Sending 'boot.img' (98304 KB) OKAY [ 2.068s]`、
  `Booting OKAY [ 0.157s]`。发送后设备离开 fastboot；进入 Darwin 后无 ADB（与既有 runbook 一致）。
- 用户屏幕实拍（21:14）：`OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6: Sat Dec 19 12:59:07 UTC 2026` →
  `board haotian (Xiaomi 15 Pro)` / `processors 8` / `memory 7935 MB` / `machine arm64` → `hw.board.name: haotian`、`hw.ncpu: 8`、
  `PID 1 launchd` → `OC: Handing over to the shell`，`#` 提示符；同时 `thermal: hottest sensor 33.0 C`、`buttons: … 1256 reads … 0 failed`、
  `scmi-gov: dom0=0/15 … dom1=0/13`。照片归档 `docs/assets/ram-boot-2026-12-19/00_opendu-fd-unified-shell.jpg`
  （sha256 `8a4dd322a5dd203647d9c3663669018a06076fc33c0ff1c429b179ff637258eb`）。
- 退出：长按电源键强制重启（或等电量耗尽自动关机）即回 Android；`boot_a` 未被改写（原双启动镜像保持），无持久状态。
- 证据与边界见 `EVIDENCE_LEDGER.md` H-153、`PORT_STATUS.md` A-22、`docs/BOOT_CHAIN_INTERFACE.md` §6。**仅 RAM 启动，不是刷机**；
  未验证 USB3/Type-C、GPU/Metal 用户态、触觉/音频/蓝牙功能；`pack-darwin26-boot.sh`/`boot-now.sh` 的稳定 `OpenDuet.bin` 打包路径未改。


## 2026-12-19 H-154 / A-23：`usb-driver` 配方（USB 枚举 + ADB 恢复）

提供的 OpenDuet 的 SM8750 USB 驱动代码在 `OpenDuet.fd` 内，但 232 B 的机型配方必须作为 XNUP 载荷条目 `usb-driver` 随镜像传入
（`OcUsbLib.entry()`；缺失时屏幕显示 `no USB driver for this phone`）。`scripts/pack_boot_payload.py` 现已从
`uefi/logs/install_run/EFI/OC/config.plist` 的 `UEFI > Usb` 生成并写入该条目（sha256 `667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5`，
与 `uefi/logs/real_dtb_recipe.txt` 逐字节一致）；`scripts/test-boot-interface.py` 断言其存在与哈希。**统一载荷 `haotian-unified.xnup` 现在为
`loader.efi + kernel + ramdisk + usb-driver (+ cmdline)`**。

真机验证（仅 RAM `fastboot boot`，未 flash）：`work/realdevice/boot-xnuuefi-adb.img`（提供 `OpenDuet.fd 856f10dd…` +
提供的 xnu-uefi loader `cccfe6fa…`（由 `uefi/repo/arch/arm64/boot/build.sh` 在临时副本构建：加入 haotian 设备包、
`LOADER_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL'`）+ `usb-driver 667461ae…`）
→ `adb devices -l` = `UEFI000001 device`，`adb shell info`/`log` 正常（SM8750 GCC/TCSRCC/M31/RPMh 5 LDO/SPMI/DWC3/`adb: a computer`）。
镜像 sha256 `7b676005945912a72c617e49ded9c22ddc4bb6464ff47ea68791aa177e4c4c61`（100,663,296 B）。

边界：主仓 XNULoader 的自动启动镜像（`work/realdevice/boot-xnuuefi-unified.img`）仍不启用 USB（其 `usb.c` 只在无载荷或
载荷带 `usb` 条目时启动，且为 fastboot 协议、无 ADB）；ADB/USB 枚举使用提供 UEFI 自带的 loader（ADB 模式，无 kernel 条目）。
提供的 loader `adb shell start` 默认 `bootcpu=7` 在 haotian Aff2 大核上报 `PSCI error 6`，`start bootcpu=0` 后内核 nested panic（未继续），
因此经 ADB 运行 Darwin 尚未打通，自动启动继续用主仓 XNULoader 镜像。详见 `EVIDENCE_LEDGER.md` H-154。


## 2026-12-20 H-155 / A-24：ADB 常驻路径打通（`adb shell start` → Darwin `#` Shell）

H-154.4 的两处未打通已解决：提供的 xnu-uefi loader v0.8.0 写旧 `/chosen` 属性 `darwin,secondary-entry`（内核只认 `hakios,secondary-entry`）
且 `bootcpu=`/`/cpus` 缺 SM8750 大核 Aff2=1 探测。`boot/uefi-loader/haotian-multicore.patch` 移植主仓 loader 的对应逻辑，
`bash boot/uefi-loader/build.sh` 在临时副本构建（`uefi/repo` 不改）：`loader.efi` 258,048 B sha256 `8504f4285b83fd388bad7e2810d6a53fec7a5ad69fa764bc72afa03ae2f2e3a7`。

真机流程（RAM only；手机可停在 `#` Shell 且 `UEFI000001` 在线，`adb -s UEFI000001 shell reboot` 回 Android）：

```sh
adb reboot bootloader
fastboot boot work/realdevice/boot-xnuuefi-adb.img     # 78af295c… = OpenDuet.fd 856f10dd… + loader 8504f428… + usb-driver 667461ae…
# 等 adb devices -l 出现 UEFI000001（ADB 模式，loader 留 core 0）
MSYS_NO_PATHCONV=1 adb -s UEFI000001 push work/tmp/repack2/boot-payload/payload/haotian-unified.xnup /ram/
adb -s UEFI000001 shell start        # 默认 bootcpu=7 → Aff2 MPIDR 0x10100；7 processors（all but loader core）
adb -s UEFI000001 shell log          # 运行期间实时日志（可与屏幕 # 同时）
```

实测：`secondary-entry found, size 8, 0xbfeff1240` → `CPU_ON cpu1..6` 经 loader `secondary_cpu_entry` → `GenericARMPE: all 7 processors are running (RRRRRRR)`
→ `OpenCore Boot Menu` → `OC: OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6` → `OC/Tools/startup.sh` → PID 1 `launchd` → `#`；
`UEFI000001` 全程在线，`adb shell log` 283→297 行。证据 `EVIDENCE_LEDGER.md` H-155 / A-24、`docs/EVIDENCE.md` H-155。

