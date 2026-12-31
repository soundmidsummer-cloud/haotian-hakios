# boot/uefi-loader — 提供的 xnu-uefi loader（ADB 模式）haotian 构建适配器

提供的 UEFI（`uefi/repo`，`oosexgang/xnu-uefi` `v0.8.0`）自带一个有 ADB 的 loader
（`uefi/repo/arch/arm64/boot/`：`XNULOADER v3` + `src/adb.c` / `adb_push.c` + 常驻 other-core 启动）。
主仓 XNULoader（`boot/xnuloader`，`upstream/kernel/arch/arm64/boot/`）没有 ADB 协议，且带 `kernel`
载荷时不调用 `usb_start()`，所以 **USB 枚举 + ADB shell** 的路径用本 loader（无 kernel 条目 → ADB 模式）。

`uefi/repo` 本身不改；构建在 `work/xuefi-loader-build/` 的临时副本上进行。

## 为什么需要补丁 `haotian-multicore.patch`

xnu-uefi `v0.8.0` 的 loader 早于锁定内核（`hakios-xnu-kernel@f6255b62`）当前的 loader 约定，缺两处：

1. **PAC / 次核入口属性名**：内核 `arch/arm64/kernel/psci_smp.c` 读 `/chosen/hakios,secondary-entry`，
   而快照写的是旧名 `darwin,secondary-entry`。内核找不到 loader 的 `secondary_cpu_entry` PAC-key stub，
   次核从裸入口启动，首个签名返回即 `PAC failure from kernel with IB key`（H-155.1）。
2. **SM8750 Oryon 6+2 大核的 `Aff2=1`（MPIDR 0x10000 / 0x10100）**：快照的 `bootcpu=N` 与 `/cpus`
   列表直接 `wanted << core_shift`，不探测 Aff2，导致 `adb shell start` 默认 `bootcpu=7` 落到 0x700：
   `core 700 did not start: PSCI error 6`（H-154.4）。

补丁移植主仓 loader（pinned kernel `arch/arm64/boot`，含 `kernel-0003` 等）已有的行为，包括
`bootcpu=` 的 Aff2 探测、`/cpus` 列表的 Aff2 探测与 `small-core`/`cluster-type` 分类、
`hakios,secondary-entry` 属性名、`secondary_cpu_entry` dcache clean 范围 0x100→0x200。

从 0186 起，[O2 切档](../../docs/O2_120HZ_TRIALS.md) 还使用 `/chosen/hakios,panel`。常驻 loader 每次启动先清空上次面板名称，再传递本次从手机设备树检测到的 display0 名称。没有名称时不写该属性。下文固定散列对应旧构建，当前补丁和 EFI 的散列见各自的 `loader.build.json`。

## 构建

```sh
bash boot/uefi-loader/build.sh --check
bash boot/uefi-loader/build.sh     # → work/xuefi-loader-out/{loader.efi,loader.sha256,loader.build.json}
```

适配器步骤：复制 `uefi/repo` → LF 规范化被补丁触碰的 `run.c`/`othercore_start.c` → `patch -p1` →
用 `tools/device.py add` 导入 `board.dts`/`soc.dtsi`（去掉 v0.8.0 `boards.py` 不认识的
`touch-synaptics` feature id）→ `tools/boards.py check` → 上游 `arch/arm64/boot/build.sh`，固定
`LOADER_CFLAGS='-DPAYLOAD_BASE=0xB9000000ULL -DPAYLOAD_MAX_SIZE=0x04000000ULL'`。

本机 LLVM 23.1.4 产出 `loader.efi` **258,048 B，sha256 `8504f4285b83fd388bad7e2810d6a53fec7a5ad69fa764bc72afa03ae2f2e3a7`**
（`/Brepro` 确定性）。产物校验为 PE32+ AArch64 EFI application，含 `XNULOADER v3`/`adb: connected`/
`hakios,secondary-entry`，不含旧 `darwin,secondary-entry`。

## 真机 ADB 镜像与用法（2026-12-20 H-155 / A-24）

镜像 `work/realdevice/boot-xnuuefi-adb.img`（100,663,296 B，sha256 `78af295c…`）= 提供 `OpenDuet.fd`
（`856f10dd…`）+ XNUP `[loader.efi=本 loader 258,048 B, usb-driver=232 B 667461ae…]`（v4，`payload_base=0xB9000000`，
fb `0xFC800000`，原厂 `boot_a` AVB footer；无 kernel 条目 → ADB 模式）。构造脚本 `work/realdevice/build_adb_boot.py`。

```sh
fastboot boot work/realdevice/boot-xnuuefi-adb.img          # 仅 RAM，未写任何分区
# 等 adb devices -l 出现 UEFI000001
MSYS_NO_PATHCONV=1 adb -s UEFI000001 push <boot-payload>/payload/haotian-unified.xnup /ram/
adb -s UEFI000001 shell start      # 默认 bootcpu=7 → Aff2 0x10100；UEFI/loader 留 core 0
adb -s UEFI000001 shell log        # 内核运行期间仍可读实时日志（loader_return / running_live）
adb -s UEFI000001 shell reboot     # 回 Android
```

实测（H-155）：`hakios: psci_smp_init: secondary-entry found, size 8, 0xbfeff1240` → CPU_ON cpu 1..6 经
`secondary_cpu_entry`（PAC keys）→ `GenericARMPE: all 7 processors are running (RRRRRRR)` → OpenCore Boot Menu
→ `OC: OpenCore HakiOS 0.7.5` → `Darwin Kernel Version 12377.121.6`（kernel `fedc1444…`）→ `OC/Tools/startup.sh`
→ PID 1 `launchd` → `#`；期间 `UEFI000001` 保持在线，`adb shell log` 可连续读取（283 → 297 行）。
ADB 常驻模式按设计把 loader 留在 core 0，所以是 **7 个处理器**（自动启动镜像 `boot-xnuuefi-unified.img` 用主仓
XNULoader 在 core 0 启动内核，8 核直达 Darwin、无 ADB）。
