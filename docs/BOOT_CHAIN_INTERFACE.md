# 启动链接口契约 — OpenDuet UEFI → XNULoader → XNU 12377 ARM64e → Darwin

状态基线：2026-12-19（A-21 启动链工程整合；无真机操作、未刷写）。
对应代码：`boot/xnuloader/`、`uefi/`、`upstream/kernel/arch/arm64/boot/`、`upstream/bootloader/Platform/OpenDuet/`、
`uefi/repo/boot/opencore/Platform/OpenDuet/`、`scripts/test-boot-interface.py`、`scripts/qemu_boot_test.py`。

> 本文件只记录经源码/产物核对的事实与自动化门禁覆盖的契约；真机行为引用既有 H-/A- 编号，不新增真机结论。

## 1. 组件与版本

| 阶段 | 源码 | 版本 / pin | 许可证 | 构建产物 |
| --- | --- | --- | --- | --- |
| UEFI（提供的模块，`uefi/`） | `oosexgang/xnu-uefi` `boot/opencore/` + `uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch`（17 文件） | tag `v0.8.0` = commit `34f62f9b00028eab92c50f7224890354f31160e0`（`upstream.lock [uefi]`） | APSL-2.0（loader/内核衍生）/ MIT（tools/docs）/ OFL-1.1（字体） | `OpenDuet.fd`（`uefi/build.sh`）、保留实测件 `uefi/logs/OpenDuet_rpmh.fd`（`e034f7da…`） |
| UEFI（稳定路径，未改） | `oosexgang/xnu-opencore` `@4a434f86` + `patches/opencore-0001..0008` | `upstream.lock [bootloader]` | 仓库 NOTICE | `OpenDuet.bin`（CI job `uefi`；本机复现 `8f26101e…` = A-20 实机件） |
| XNULoader（`boot/xnuloader/` 模块） | `oosexgang/hakios-xnu-kernel@f6255b62` 的 `arch/arm64/boot/`（原 `base/xnuloader/`，CHANGELOG） | `upstream.lock [kernel]` 与 `[xnuloader]`（别名，同一 SHA） | APSL-2.0（`NOTICE.md`、`LICENSES/other/APSL-2.0`） | `loader.efi`（`boot/xnuloader/build.sh`；本机 `fa280676…` 与 A-20 实机件一致） |
| XNU | `hakios-xnu-kernel@f6255b62` + `patches/kernel-0001..0081`（`0005` 已并入上游） | `xnu-12377`，arm64e（`CPU_SUBTYPE_ARM64E` + `__pac_keys`） | APSL-2.0 | `mach.development.bcm2837`（现有 `kernel/build.sh`，未改） |
| Darwin | `launchd`（OpenLaunchd）、`root.img`、`darwin26-arm64e/` | 现有构建，未改 | — | 现有 XNU job 产物，未改 |

### XNULoader 的实际构建流程

- 上游脚本：`arch/arm64/boot/build.sh` + `build.config.loader`：
  `tools/gen_headers.py` → `clang --target=aarch64-unknown-windows -ffreestanding … -c loader.c` → `lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /base:0xA1000000 /Brepro`（无 EDK2）。
- 本仓适配器 `boot/xnuloader/build.sh` 只做四件事：校验 pin（`[kernel]`/`[xnuloader]` 一致且 checkout HEAD 等于 pin）、
  强制 haotian 载荷参数 `-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL`、把本仓 `board.dts`/`soc.dtsi`
  经 `tools/device.py` 落到 `arch/arm64/boot/dts/haotian/`、校验生成的 `platforms.h`（含 `platform_haotian`，无 `annibale`）
  与 PE32+ AArch64/DIR64 重定位/指纹串，并写 `loader.sha256`、`loader.build.json`。**没有在本仓新增或重写任何 loader 源码。**
- 构建前后补丁会改到的 loader 文件：`patches/kernel-0003`（`dts/_template/board.dts`）、`kernel-0070`（`src/run.c` acoustic-id）、
  `kernel-0077`（`src/othercore_start.c`）；因此 XNULoader 必须在补丁栈之后构建（`kernel-macos.yml` 的 `xnuloader` job 已如此做）。

### 提供的 UEFI（`uefi/`）保留与构建

- 源码快照：`uefi/repo/`（`xnu-uefi v0.8.0` 工作树 + 17 个文件改动）。补丁 `uefi/patches/0001-sm8750-usb-spmi-rpmh-diagnostic.patch`
  已实测可干净应用到 `34f62f9b`，且打补丁后 17 个文件与 `uefi/repo` 逐字节一致（忽略 CRLF）；`scripts/test-boot-interface.py --uefi-upstream`
  在 CI 中重复该验证。
- 构建适配器 `uefi/build.sh` 只调用源码自带的 `Library.OcDuetLib.build`（`clang aarch64-none-elf` + `ld.lld -pie` +
  `llvm-objcopy -O binary`），校验 `ARMd@56`、`ODCF@64`、4K 对齐与 `SM8750/SPMI/RPMh/loader.efi` 指纹，并可 `--tests`
  运行上游 75 个 Python 测试与 SM8750 主机 C harness；不改写 UEFI 源码。
- 保留的编译/验证成果（`uefi/build/*.zip`、`uefi/logs/OpenDuet*.fd`、设备日志、`uefi/BUILD_RECORD.md`、
  `uefi/DEVICE_VERIFICATION.md`、`uefi/PORT_STATUS.md`、`uefi/EVIDENCE_LEDGER.md`）与 `uefi/module.json` 记录的 SHA-256 绑定。
- 真机已验证范围以 `uefi/PORT_STATUS.md` 为准：USB 2 HS + ADB 在 `fastboot boot` 与 `boot_a` 双启动 recovery 路径通过；
  USB3、Type-C、RPMh CX/互连投票、repeater 写/初始化分支与失败回退未真机触发，不在此处扩大结论。

## 2. 接口契约与核对结果

自动化覆盖：`python3 scripts/test-boot-interface.py --repo . [--artifacts DIR --strict] [--uefi-upstream DIR]`。
当前源码态：CI `check` job 171/171、`uefi` job 178/178（含 UEFI 上游快照 = pin + 补丁 17 文件比对）、最终严格 artifacts 模式 207/207 全过（run 50490142855 / 50490142876）；artifacts 模式覆盖本文第 3 节的二进制断言。

| 接口 | OpenDuet 侧 | XNULoader 侧 | 结论 |
| --- | --- | --- | --- |
| **EFI 入口参数** | PE 加载器校验 `MZ`/`PE\0\0`/`0xaa64`/`PE32+ (0x20b)`，按 `SizeOfImage` 分配 `EfiLoaderCode`，复制段、处理 `IMAGE_REL_BASED_DIR64` 重定位，填 `LoadedImage`（含 UTF-16 `LoadOptions`），以 `(image_handle, system_table)` 调入口（`OpenDuet.c:load_pe`） | `efi_main(efi_handle image, efi_system_table *st)`，`ST`/`BS`/`IMAGE` 取自参数；`IMAGE` 用于返回/日志上下文 | 一致 |
| **UEFI 服务集** | 提供的 OpenDuet 实现 `bs.*` 40+ 服务（含事件、timer、protocol registry、`create_event_ex`、`locate_handle_buffer` 等）、`rt.reset_system/get_time`、GOP、RNG、配置表（DTB/RT properties/log） | 实际使用 14 个 Boot Service、2 个 Runtime Service、`ST->con_out`、`ST->tables/nr_tables`；逐项存在（测试自动比对） | 一致 |
| **XNUP 载荷** | `OcBootImageLib.payload` 写 `magic 0x50554E58` + 24B 条目头（`16s name + u32 size + u32 reserved`）+ 16B 对齐；OpenDuet 在 `payload_base` 处查找 `loader.efi` 条目 | `parse_payload` 直接从 `PAYLOAD_BASE` 读取同格式；读取 `kernel`/`ramdisk`/`cmdline`/`resident`/`rdres`/`identity`/`bootlogo`/`usb` 等条目 | 一致 |
| **载荷基址** | `duet_config.payload_base`（haotian 由打包传入 `0xB9000000`，size `0x04000000`）；OpenDuet 将 `[base, base+max)` 标为 `EfiLoaderData` 并拷贝载荷；不采用 QEMU 默认 `0xF0000000`，也不是 K90 的 `0xF0000000/0x03700000` | 编译期 `PAYLOAD_BASE=0xB9000000`、`PAYLOAD_MAX_SIZE=0x04000000`（`boot/xnuloader/build.sh` 强制校验） | 一致（H-54 的静默挂死条件已由两侧同值消除） |
| **内存映射** | `bs_get_memory_map` 返回 OpenDuet 的内存描述；`map_take(payload_base, max/PAGE, EfiLoaderData)` 预留载荷；GOP 帧缓冲/保留区被排除 | `choose_window`：`GetMemoryMap` → 只取 `EfiConventionalMemory`，排除 `[PAYLOAD_BASE, +MAX)`，按 `BASE_ALIGN=32 MiB` 对齐选最大块，`AllocateAddress/EfiLoaderData` 认领；`MAX_MEM_SIZE=0x1F0000000` | 一致 |
| **FDT** | UEFI 向 loader 提供固件 DTB 配置表（EFI_DTB_TABLE_GUID）；QEMU/真机由 ABL/OpenDuet 传入 | 自建 Apple 格式 DT：`/chosen` 含 `darwin-board=platform name`（haotian）、`dram-base/size`、`random-seed`（256 B，Darwin 26 需 4×SHA512）、`display-scale/size`、`psci-method=smc`、`boot-epoch`、identity/unit 字段；`/cpus` 按 MPIDR/Aff2 与 `small-core` 分类；尾部 `boot_args.deviceTreeP = dt_pa - slide`、`deviceTreeLength` | 一致；XNU `drivers/board/board.c` 按 `/chosen/darwin-board` 查 `haotian` 行 |
| **Framebuffer** | GOP `mode->fb_base`/`info->width/height/pixels_per_scanline`；haotian `fb_base=0xFC800000`（1440×3200，32bpp，来自 `board.dts loader { fb-base }`） | `locate_protocol(EFI_GOP_GUID)`，按 `platforms[i]->fb_base == SCREEN.base` 选 `platform_haotian`（否则回退 `platform_qemu_virt`）；填 `boot_args.video.v_baseAddr/v_display/v_rowBytes/v_width/v_height/v_depth=32` | 一致；haotian 平台值全来自本机/SM8750 树（`io_base=0x100000`、`io_size=0x7ff00000`、GIC `0x16000000/0x16080000`、`cores=8`、`core_shift=8`、`small_cores=0x3f`），`platforms.h` 无 `annibale` |
| **Kernel Image** | payload 打包 XNU Mach-O 到 `kernel` 条目（不解析内容） | `kernel_layout` 校验 `MH_MAGIC_64`、段/命令边界、`LC_UNIXTHREAD` pc 位于段内；`LC_SEGMENT_64` 按 `slide = phys_base - KERNEL_VIRT_BASE` 复制并清 bss；要求 `vm_lo >= KERNEL_VIRT_BASE+KERNEL_LINK_OFFSET`（`0xFFFFFFF007000000`）；`kernel_pac_setup` 处理 arm64e PAC keys/指针签名；跳转 `entry_va+slide` | 一致；产物门禁检查 Mach-O 64、arm64e cpusubtype=2、`__pac_keys`、`xnu-12377`、entry 落入段内 |
| **Boot Args** | `cmdline` 条目传入 OpenDuet（同时作为 `boot-args` 变量与 `LoadOptions`） | `boot_args`（`src/xnu.h`）：`revision=2, version=2, virtBase=0xFFFFFFF004000000, physBase=win_base, memSize=win_size-0x100000(panic reserve), memSizeActual, topOfKernelData, video, deviceTreeP/Length, commandLine[1024], bootFlags`；默认前缀 `debug=0x8`（有 PL011 时 `serial=3`）、`cpus=1`（载荷带 `cpus=`/`cpumask=` 则不追加）、`rd=md0`（有 ramdisk 时）、`ufs_shared_pa=` 等，并转发载荷 `cmdline`；超长明确报错不静默截断 | 一致；`BOOT_LINE_LENGTH=1024` 已对齐 xnu-12377 peek 布局（注释所述 608→1024 历史问题已修） |
| **ExitBootServices** | 提供 `bs_exit_boot_services` 以兼容其他 loader/OS | **从不调用** `BS->exit_boot_services`（全源码仅 `efi.h` 声明）；保留 UEFI 常驻：`loader_save_ctx` 保存 EL1 寄存环境，`jump_to_kernel` 关 MMU/Cache（清 SCTLR_EL1 bit0/2/12），`x0=boot_args_pa`，`br entry`；内核 panic/回跳经 `loader_return_stub` 恢复 UEFI 上下文，日志/USB/存储服务继续可用 | **有意偏离标准 ExitBootServices 流程**，为当前已验证设计；未改动。若未来接入会收回 Boot Services 的 UEFI，需先调整该契约（测试会显式失败，避免静默重复实现） |
| **arm64e PAC** | `OcConfigurationLib` 传入 haotian bootargs；不参与签名 | `pac.c` 设置 TTBR1/PAC keys 并对内核指针签名；`/sbin/pac_check` 在 QEMU 门禁中两轮验证 `ROUNDTRIP-OK`/`KEYMEM mism=0` | 保持现状（H-142 已真机验收） |

## 3. 产物断言（`test-boot-interface.py --artifacts DIR --strict`）

- `OpenDuet.bin`：`ARMd@56`、`ODCF@64`、4K 对齐（稳定路径 xnu-opencore 产物，未改构建）。
- `OpenDuet.fd`：同上，且含 `SM8750`/`SPMI`/`RPMh`/`loader.efi` 指纹，与 `uefi.sha256` 一致（提供模块的 xnu-uefi 产物）。
- `loader.efi`：PE32+ AArch64、subsystem 10、DIR64 重定位表存在、含 `XNULOADER v3`/`haotian`/`darwin-board`，与 `loader.sha256`/`loader.build.json` 一致。
- `mach.development.bcm2837`：Mach-O 64 LE、cputype ARM64、arm64e cpusubtype=2、`__pac_keys`、`xnu-12377`、段最低 VA ≥ `0xFFFFFFF007000000`、`LC_UNIXTHREAD` pc 落在段内。
- `boot-payload/`：`MANIFEST.json`（stages: uefi/xnuloader/xnu/darwin/unified_payload）、`SHA256SUMS` 全量校验、`payload/haotian-unified.xnup` 的 `loader.efi`/`kernel`/`ramdisk` 哈希与顶层产物一致。
- `haotian-boot-payload-<arch>.tar.gz` + `.sha256`：确定性归档（mtime=0、gid/uid=0、排序），CI 用 `shasum -a 256 -c` 复验。

## 4. QEMU 可行性测试

- 镜像装配 `scripts/make_qemu_chain_image.py`（纯 Python 库，不编译）：OpenDuet（配置 `payload_base=0xB9000000`、`uart=0x09000000`）+
  XNUP 载荷（`loader.efi` + XNU + 80×25 OpenLaunchd `root.img`），`-M virt,gic-version=3 -cpu cortex-a710 -smp 2 -m 6G -accel tcg,tb-size=384`。
- 两条链路各跑一次 `scripts/qemu_boot_test.py`：
  1. `stable-opendu`：`OpenDuet.bin`（xnu-opencore + opencore-0001..0008）→ XNULoader → XNU → OpenLaunchd，防回归；
  2. `uefi-module`：`OpenDuet.fd`（xnu-uefi v0.8.0 + uefi/patches）→ XNULoader → XNU → OpenLaunchd，验证新 UEFI 模块与 XNULoader/XNU 真实兼容。
- 阶段断言：`OpenDuet: started at` → `OpenDuet: MMU on, page tables` + `payload at` → `OpenDuet: loader.efi at` → `XNULOADER v3` →
  `platform …` + `device tree` → `jumping to` → `OC: Handing over to the shell`；禁止 `PANIC:`/`errno 13`；arm64e 额外断言
  `ROUNDTRIP-OK`、`KEYMEM mism=0`、`pac_check: ALL 4 ARM64E HARDWARE PAC TESTS PASSED!` 至少两次。结果写入
  `out-artifacts/qemu-boot-{stable,uefi}.{json,log}` 并随 artifact 归档。
- 本机（2026-12-19，WSL QEMU 8.2 + 本机构建产物）已做只到 UEFI→loader 的可行性探针：串口依次出现 `OpenDuet: started at`、`MMU on, page tables`、
  `payload at 0x00000000b9000000`、`loader.efi at 0x…`、`XNULOADER v3`、`platform qemu-virt`、payload 条目解析（`loader.efi`/`kernel`/`ramdisk`/`cmdline`），
  证明提供的 UEFI 能以 0xB9000000 载荷基址加载并启动主仓 XNULoader。macOS CI（run 50490142876）随后两条完整链均 PASS：`stable-opendu` 3.24 s、`uefi-module` 3.26 s，7 阶段 + PAC 断言全过，详见 `EVIDENCE_LEDGER.md` A-21.6。

## 5. 明确不变更的稳定路径

- `patches/kernel-*.patch`（80 个）、`patches/opencore-*.patch`（8 个）、GPU/Metal/触控/音频/蓝牙/壳体/触觉驱动与 XNU 构建参数均未改。
- `fetch-ci-and-pack.sh` / `pack-darwin26-boot.sh` / `boot-now.sh` 仍消费同名顶层产物（`mach.development.bcm2837`、`loader.efi`、`OpenDuet.bin`、
  `launchd`、`root.img`、`darwin26-arm64e/`、`SHA256SUMS`、`build-manifest.json`）；`fetch-ci-and-pack.sh` 仅新增在多个归档 artifact 中定位
  `build-manifest.json` 的兼容逻辑（旧的单 artifact 布局同样匹配）。
- 提供的新 UEFI 模块作为 `OpenDuet.fd` 进入统一载荷与 QEMU 测试，不替换真机 `boot.img` 打包所用的 `OpenDuet.bin`；未获新授权前不把它刷入/推到手机。

## 6. 真机 RAM 启动验证（2026-12-19 H-153 / A-22）

> 用户授权后执行的一次 `fastboot boot`（**仅 RAM 引导，未 flash/erase/set-active、未写任何分区**）；设备 `c6968f99`
> （haotian / 2410DPN6CC，slot a，已解锁）。证据照片 `docs/assets/ram-boot-2026-12-19/00_opendu-fd-unified-shell.jpg`，
> 台账 `EVIDENCE_LEDGER.md` H-153。

- 真机镜像 `work/realdevice/boot-xnuuefi-unified.img`（100,663,296 B，sha256 `b72a56b8…`）：提供 UEFI `OpenDuet.fd 856f10dd…`
  + 统一 `haotian-unified.xnup 8007e204…`（`loader.efi fa280676…` + `kernel fedc1444…` + `ramdisk a77c94d6…` + cmdline），
  由提供 UEFI 的 `OcDuetLib.boot_image`（v4、`payload_base=0xB9000000`、fb `0xFC800000/1440×3200`）生成并按原厂 `boot_a` AVB footer 封装。
- 结果：`fastboot boot` 成功发送（`OKAY [ 2.068s]` / `OKAY [ 0.157s]`）；屏幕实拍显示
  `OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6: Sat Dec 19 12:59:07 UTC 2026` → `board haotian` / `processors 8` /
  `memory 7935 MB` / `machine arm64` → `hw.board.name: haotian`、`hw.ncpu: 8` → `PID 1 launchd` → `OC: Handing over to the shell` → `#`，
  并有 `thermal`、`buttons`（1256 读 0 错）、`scmi-gov`（dom0=0/15、dom1=0/13）输出。
- 边界：本次仅验证「提供 UEFI + 主仓 XNULoader + 新编 XNU + OpenLaunchd root.img」可经 RAM 启动到 `#` Shell；
  未验证 USB3/Type-C、GPU/Metal 用户态、触觉/音频/蓝牙；未改稳定 `OpenDuet.bin` 打包与 `boot-now.sh`/`pack-darwin26-boot.sh` 路径；
  设备重启即回 Android，无持久改动。


### `usb-driver` 驱动配方与 ADB/USB 枚举（2026-12-19 H-154 / A-23 补）

- 提供的 OpenDuet 在载荷里查找 `usb-driver` 条目并调用 `usb_find(usb, usb_size)` 注册每台手机的 USB 驱动配方
  （SM8750 为 232 B：`ODUS` + 控制器/GCC/TCSRCC/M31 PHY/DWC3/IOMMU + SPMI repeater 配方）。A-21 的 `haotian-unified.xnup`
  漏掉该条目时，真机 loader 报 `no USB driver for this phone`、无 USB 枚举。
- 现 `scripts/pack_boot_payload.py` 从 `uefi/logs/install_run/EFI/OC/config.plist` 的 `UEFI > Usb` 经提供的
  `OcUsbLib.entry()` 生成 232 B 配方（sha256 `667461ae4396191c71f54bfb1860497e1cdc5af5de883d04981fdb9dd39f5fd5`，与
  `uefi/logs/real_dtb_recipe.txt` 的真机 DTB 配方一致）写入 `usb-driver` 条目；`test-boot-interface.py` 断言其存在与哈希。
  **统一 XNUP 条目为 `loader.efi / kernel / ramdisk / usb-driver / cmdline`**。
- 真机 ADB 模式镜像 `work/realdevice/boot-xnuuefi-adb.img`（100,663,296 B，sha256 `7b676005945912a72c617e49ded9c22ddc4bb6464ff47ea68791aa177e4c4c61`）=
  提供 `OpenDuet.fd 856f10dd…` + 提供的 xnu-uefi loader（由 `uefi/repo/arch/arm64/boot/build.sh` 在临时副本以
  `-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL` 构建，257,536 B `cccfe6fa…`；`loader.efi` 条目）+ `usb-driver`；
  经 `fastboot boot` 后 `adb devices -l` → `UEFI000001 device`，`adb shell info/log` 正常（完整 SM8750 USB 上电、`USB: on the bus. DSTS 0x820001`、
  `adb: a computer, version 1000001`）。主仓 XNULoader 自动启动镜像 (`boot-xnuuefi-unified.img`) 不调用 USB（带 kernel 载荷路径 + 无 ADB 协议），
  USB/ADB 能力由提供 loader 的 ADB 模式提供；`adb shell start` 在 haotian Aff2 大核上仍受提供 loader v0.8.0 的 `bootcpu=7` 限制
  （`PSCI error 6`；`bootcpu=0` 后 nested panic），未继续。


## 7. ADB 常驻路径（H-154 / H-155 / A-23、A-24）

- 提供的 xnu-uefi loader v0.8.0（`uefi/repo/arch/arm64/boot`，适配 `boot/uefi-loader/build.sh`）在 payload 无 kernel 时进入 ADB 模式：
  `usb_start(1)` + `adb.c`；`adb push <XNUP> /ram/` 写入 `PAYLOAD_BASE`，`adb shell start` 以 `bootcpu=cores-1` 把内核放到另一个核，
  UEFI/loader 留在 core 0 维持 USB/ADB（`running_live` 日志）。
- H-154.4 的未打通项已在 H-155 修复：`boot/uefi-loader/haotian-multicore.patch`（sha256 `9d2a2986…`）把 `/chosen`
  属性名改为内核读取的 `hakios,secondary-entry`，并在 `bootcpu=`/`/cpus` 加 SM8750 Aff2=1 大核探测；loader 258,048 B `8504f428…`；
  ADB 镜像 `boot-xnuuefi-adb.img` 100,663,296 B `78af295c…`。
- 真机结果：`adb shell start` 默认成功 → core 10100 起核、次核经 loader `secondary_cpu_entry` 设 PAC keys、`GenericARMPE: all 7 processors are running (RRRRRRR)`、
  OpenLaunchd `#` Shell，ADB `UEFI000001` 运行期间保持在线（`adb shell log` 实时 283→297 行）。
- 两种真机 RAM 形态互补：自动启动 `boot-xnuuefi-unified.img` = 提供 OpenDuet.fd + 主仓 XNULoader + 统一载荷（8 核、无 ADB）；
  ADB 常驻 `boot-xnuuefi-adb.img` = 提供 OpenDuet.fd + 提供 loader（ADB 模式）+ 同一统一载荷推送/启动（7 核、ADB 在线）。

## 8. Phase 8 之后的 ADB（H-156 / A-25）

- 默认 Phase 8 路径（稳定 `OpenDuet.bin` + 主仓 XNULoader + `darwin26-root.apfs`）**没有 ADB**：主仓 XNULoader 的 USB 栈是 fastboot 协议（`loader.c` 仅在无 kernel 载荷或 `pi.usb_mode` 时进 `usb_command_loop()`），进入内核后不提供 USB 服务；Darwin 用户态也没有 `adbd`。可用观测：屏幕、`boot_log=1` → `/private/var/log/hakios-boot.log`、`boot_log_dump=1`、`--console-log` 注入、`--diag`/`--rc-cmd`。
- **ADB 常驻调试路径**：用提供的 `OpenDuet.fd` + 修好的 ADB loader（`boot/uefi-loader/build.sh`，`8504f428…`；ADB 在 `uefi/repo/arch/arm64/boot/src/adb.c`）的 ADB 模式跑 Phase 8 载荷：
  - `boot-p8-adb.img`（`OpenDuet.fd` + ADB loader + `usb-driver`）→ `UEFI000001` 枚举；
  - `adb push p8-adb.xnup /ram/`（loader + kernel + `darwin26-root.apfs` + `usb-driver` + Phase 8 cmdline，`ufs_probe=4 root_apfs=ufs_darwin2 …`）→ `adb shell start`；
  - loader 留 1 核应答 ADB（`cores … 7 个`、`running_live` 日志）；运行中可用 `adb shell log`（loader+内核实时日志）、`stop`、`reboot`、`poweroff`；内核停机后 ADB 仍在线。
- **H-156.4 阻塞（已在 H-157 / §9 修复）**：提供的 OpenDuet 启动时已初始化 UFS（`OpenDuet's list at 0xff7f0000`、`a command not done in 10 s, LUN 0`），内核 `ufs_probe=4` 的 stage2 见到 `controller not ready/idle (hce=0x1 hcs=0x10f dbr=0x1 is=0x400)` 拒绝 → `/dev/ufs_darwin2` 未注册 → `init` 报 `mount /dev/ufs_darwin2: No such file or directory`、36 checks 1 failed → `/hakios` 未挂 → `exec /hakios/bin/mkxpc: No such file or directory` → 内核 PowerOff。修复方向：提供 OpenDuet 退出前停回 UFS，或内核 `ufs_sm8750` 探测时强制 HCE 复位接管。

## 9. Phase 8 桌面路径打通（H-157 / A-26）

- **修复 H-156.4**：提供的 OpenDuet 在 `duet_main` 中改为 `if (payload == NULL) ufs_start();`（`uefi/patches/0002-opendu-hand-ufs-to-the-os.patch`，`8701cf23…`）：带 loader/OS 载荷时 UFS 控制器保持 ABL 留下的 UFS-PowerDown 状态，内核 `ufs_probe=4` 的 `ufs_sm8750` 正常唤醒、读通 `SAMSUNG KLUFG4NHHB-F0G1` 并注册 `/dev/ufs_darwin*`（`init` `40 checks, 0 failed`，sda35 APFS 只读挂载、切根、`/hakios` bind、`mkxpc`）。
- **XNUP `identity`**：Darwin 26 的 real iOS `launchd` 里 `libignition` 需要 `identity` 条目（IDNT blob，来自 IPSW 的 DeviceTree，`mkidentity.py --blob` 生成，7,192 B `52b8a19b…`，Apple 数据只留本地）。加上后 `identity: from the payload (t8140, 1206x2622)` → `hardware target d93ap` → ignition complete → `backboardd`/`PosterBoard`/`SpringBoard` 运行，`fps` 30–60、触控 `input: DOWN/UP` 正常上报。
- **ADB 调试形态**：`boot-p8-adb.img`（提供 `OpenDuet.fd` + ADB loader + `usb-driver`）+ `p8-adb.xnup`（loader + kernel + `darwin26-root.apfs` + `usb-driver` + `identity` + Phase 8 cmdline）：`fastboot boot` → `UEFI000001` → `adb push p8-adb.xnup /ram/` → `adb shell start`；运行中 `adb shell log` 实时读内核/用户态日志；内核 7 核。
- 注意：`adb shell start` 后若不冷启动再 `start`，上一轮内核留下的 UFS 状态（`UTRLA=0:bd000000`/`IS=0x404`）会被 stage2 拒绝（`controller not ready/idle`）；需 `adb shell reboot` 重新走 ABL 复位。
- CI（commit `845e2b5`）：`uefi` job 以 macOS 工具链按 `0001`+`0002` 重建 `OpenDuet.fd` 1,708,032 B `a7066062…`（75 tests、接口 `190/190`）；`check` run `50564966325`、`kernel` run `50564966337` 均 success。
