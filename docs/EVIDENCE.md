# 证据台账

每条证据都可在当前设备/仓库上重现。命令中的 `D="-s c6968f99"`。
`docs/*.md`、`board.dts`、`soc.dtsi` 中的每个数值都指向这里的某一条；没有指向的，标为「待验证」。

约定：
- **实证** = 从本机设备或本机上游源码直接读出，命令可复现。
- **派生** = 由实证数据按明确规则算出，规则写清。
- **待验证** = 尚无设备证据，不得写入构建产物。

---

## H-01 设备身份

```sh
adb -s c6968f99 shell "getprop ro.product.device; getprop ro.product.model; getprop ro.build.fingerprint"
# haotian / 2410DPN6CC / Xiaomi/haotian/haotian:17/CP2A.260605.016/OS4.0.4.0.XOBCNXM:user/release-keys
```
实证。`2410DPN6CC` 是小米 15 Pro 的型号。

## H-02 SoC 与板级平台

```sh
adb $D shell "getprop ro.soc.manufacturer; getprop ro.soc.model; getprop ro.board.platform"
# QTI / SM8750 / sun
```
实证。板级平台是 `sun`，**不是** `dada`（小米 15）也不是 `annibale`（K90）。

## H-03 Bootloader 解锁状态（关键）

```sh
adb $D shell "cat /proc/bootconfig" | grep verifiedbootstate
# androidboot.verifiedbootstate = "orange"
adb $D shell "getprop ro.boot.verifiedbootstate"
# green          <-- 伪装值
```
实证。`/proc/bootconfig` 由内核在启动时写入，应用层无法改写；`orange` = bootloader 已解锁。
`getprop` 的 `green` / `flash.locked=1` 是 tricky_store + PIF 为通过 Play Integrity 做的伪装，**不可用于判断启动能力**。
结论：`fastboot boot` 可用。

## H-04 Root

```sh
adb $D shell "id; ls /data/adb"
# uid=0(root) ... context=u:r:ksu:s0 ; ksu ksud modules ...
```
实证。KSU root，shell 直接 uid=0，无需 `su -c`。

## H-05 设备树获取与完整性

```sh
adb $D exec-out "cat /sys/firmware/fdt" > work/device/haotian.fdt
```
实证。949,118 字节；头部 `magic=0xd00dfeed`，`totalsize == 文件长度`，`version=17`。
反编译：
```sh
wsl -d Ubuntu-24.04 -- dtc -I dtb -O dts -o haotian.dts haotian.fdt   # 44,176 行，528 条无害 reg_format 警告
```

## H-06 GICv3

```
/soc/interrupt-controller@16000000  reg = <0x16000000 0x10000 0x16080000 0x200000>
#redistributor-regions = 1 ; redistributor-stride = <0x0 0x40000>
```
实证。→ `platform { gic-dist; gic-redist; gic-redist-size = 0x200000; gic-redist-stride = 0x40000 }`

## H-07 定时器

```
/soc/timer@16800000  reg = <0x16800000 0x1000> ; clock-frequency = <0x124F800>   (= 19,200,000)
```
实证。

## H-08 PSCI

```
/soc/psci  compatible = "arm,psci-1.0" ; method = "smc"
```
实证。→ `psci = "smc"`（不是 QEMU 的 `hvc`）。

## H-09 CPU 拓扑

```
cpu@0/100/200/300/400/500   reg 0x000..0x500   capacity-dmips-mhz 1792
cpu@10000, cpu@10100        reg 0x10000/0x10100 capacity-dmips-mhz 1894
```
实证。→ `cores = 8`、`core-shift = 8`、`small-cores = 0x3f`（0–5 号核容量最低）。

## H-10 内存

```
/memory  reg 17 段；ddr_size = <0x10>；MemTotal 15,476,196 kB
```
实证。

## H-11 面板身份

```sh
adb $D shell "cat /proc/cmdline" | tr ' ' '\n' | grep msm_drm.dsi_display0
# msm_drm.dsi_display0=qcom,mdss_dsi_o2_42_02_0a_dsc_cmd
adb $D shell "cat /proc/cmdline" | tr ' ' '\n' | grep panel_
# msm_drm.panel_cell_id=AV154BK03TBJ9 ; msm_drm.panel_build_id=Pc6
```
实证。设备树里有 42 个面板节点，生成器默认取第一个（`nt37801`）是**错的**；必须用 `--panel` 指定。

## H-12 面板时序

```
/soc/qcom,mdss_mdp@ae00000/qcom,mdss_dsi_o2_42_02_0a_dsc_cmd/qcom,mdss-dsi-display-timings/
  timing@wqhd_normal_120hz_index_01  1440x3200 @120
```
运行时交叉验证：
```sh
adb $D shell "dmesg | grep dsi_display_set_mode"
# mdp_transfer_time=7300, clk_rate=1286000000, hactive=1440, vactive=3200, fps=120
```
实证 ×2（设备树 + dmesg 一致）。

## H-13 Framebuffer 候选

```
/reserved-memory/splash_region  reg = <0x0 0xfc800000 0x0 0x2b00000>
```
实证（保留区存在），但「UEFI 从这里出 GOP」是**待验证**——需 loader 首次运行打印 `display W x H at ADDRESS` 才能确认。

## H-14 UART

```
/soc/qcom,qupv3_1_geni_se@ac0000/qcom,qup_uart@a9c000  reg = <0xa9c000 0x4000>
/chosen stdout-path = "serial0:115200n8"
```
实证。GENI/QUP 而非 PL011 → 内核早期日志依靠 loader 的日志通道。

## H-15 UFS / USB / TLMM / SPMI / SMMU / TSENS

来自同一设备树，见 `docs/HARDWARE_PROFILE.md` 第 7 节；`tools/boards.py compare` 已逐项核对（H-19）。

## H-16 GPU 地址

```
qcom,kgsl-3d0@3d00000     reg = <0x3d00000 0x40000 0x3d50000 0x10000>
kgsl-smmu@3da0000         reg = <0x3da0000 0x40000>
gpu_microcode_region@9B09A000
```
实证（地址）。**驱动未移植**。

## H-17 面板背光参数

```
qcom,mdss-dsi-bl-pmic-control-type = "bl_ctrl_dcs"
qcom,mdss-dsi-bl-min-level = 15 ; qcom,mdss-dsi-bl-max-level = 0x3fff ; qcom,mdss-brightness-init-level = 614
mi,max-brightness-normal = 5460 ; mi,mdss-dsi-fac-bl-max-level = 5460
```
实证。`compare --panel` 结果：`min/max/restore` 三项均「as in the tree」。

---

## H-18 时钟寄存器偏移：**来源冲突，未采用**

`dispcc-mdss-gdscr` 需要 `disp_cc_mdss_core_gdsc` 的偏移：

| 来源 | 值 | 性质 |
|---|---|---|
| 本机设备树 `/soc/qcom,gdsc@af09000`（`reg = <0xaf09000 0x4>`，`regulator-name = "disp_cc_mdss_core_gdsc"`） | dispcc base `0xaf00000` → 偏移 **`0x9000`** | 本设备实证 |
| `superboyyy/hakios-arm64e-dada` `base/xnu/files/bsd/dev/redwood_adreno.c` | `DISPCC_MDSS_CORE_GDSCR = 0x1004` | 同 SoC 第三方移植 |
| 同上，`gcc-disp-ahb-cbcr` | `0x27004`（另一处补丁写作 `0x127004`） | 同 SoC 第三方移植 |
| 同上，`disp_cc_mdss_ahb_clk` | `0x80b0` | 同 SoC 第三方移植 |

**0x9000 与 0x1004 不能同时成立。** 按「不允许猜测寄存器地址」的最高原则，这三项**不写入 soc.dtsi**，
`backlight { type = "soft" }` 使用上游文档给出的安全默认值，软件调暗。解除条件：
拿到 `gcc-sm8750.c` / `dispcc-sm8750.c`（厂商内核开源release）并在真机上读回验证。

## H-19 I/O 窗口：派生，不照抄

上游文档说 7 系列用 `io-base = 0x00400000`、`io-size = 0x3FC00000`（覆盖到 `0x40000000`）。
**该值对 SM8750 不成立**：本机 GCC 时钟控制器在 `0x100000`，低于 `0x400000`，会被排除。
`arch/arm64/boot/src/run.c:382` 写入 `ranges = { 0, io_base, io_size }`，且 `run.c:666` 把 GIC 寄存器写成
`gic_dist - io_base` —— 即子节点地址是相对 `io_base` 的偏移，窗口必须覆盖内核要访问的每个外设。

派生规则（与 7 系列同构）：**从最低外设到 DRAM 基址**。

```sh
# 本机 331 个带 reg 的 /soc 子节点：最低 0x100000（clock-controller@100000），DRAM 基址 0x80000000
```
→ `io-base = 0x00100000`，`io-size = 0x7FF00000`（`0x100000`..`0x80000000`）。
验证：该窗口覆盖全部 331 个低于 DRAM 的外设节点；起点非 0（loader 要求）。

## H-20 核心编号模型限制

MPIDR `0x10000`/`0x10100` 无法用 `core-shift = 8` 表达（该移位只取 Aff1）。上游 loader 的核心模型是单移位，
因此**初期只能启动 0–5 号核**。`superboyyy/hakios-arm64e-dada` 的 `dada.platform.c` 独立记录了同一约束
（"SMP across both clusters will need the loader's single-shift core model extended"）。列为已知限制，不是缺陷。

---

## H-21 loader 在 Windows 上的编译（本机实证）

上游假定 Unix。在 Windows + Git Bash 上 `arch/arm64/boot/build.sh` 会在链接阶段失败：

```
lld-link: error: could not open 'C:/Program Files/.../nodefaultlib': no such file or directory
lld-link: error: could not open 'C:/Program Files/.../Brepro': no such file or directory
```

原因：MSYS 把以 `/` 开头的参数当路径改写。全局关闭转换（`MSYS_NO_PATHCONV=1`）会连带破坏脚本自身的
`$TOP/tools/gen_headers.py` 路径，报 `F:\f\haotian-ios\...`。可行解：只改写**链接器**的参数，
因为 lld-link 同时接受 `/option` 与 `-option`。

```sh
bash scripts/build-loader.sh          # 内含该包装器
```

结果：

```
loader.efi  87040 bytes  machine=0xAA64  PE32+=True  subsystem=10  OK
board present in the build: 2          # platforms.h 里的 platform_haotian
sha256  59ca992d140cfeecfd171a3bf272f2c60b4705dd42e17c88087b904ce603079d
```

两次连续构建 SHA256 完全相同（`/Brepro` 生效）。

**限制**：没有 `$IOS/DeviceTree.bin` 时 `build.sh` 用占位 identity，并明确输出
"the loader is built with a placeholder identity, and Darwin will not start"。
所以这条证据只证明**工具链与板级数据是通的**，不证明能带起 Darwin。

## H-22 `device.py add --from` 不要指向含上游检出的目录

在本仓根执行 `tools/device.py add --from .` 会遍历 `upstream/`（4 个仓库、200 MB+，9p 挂载），
五分钟未完成。CI 里 `--from` 指向干净的 checkout，不受影响。本机验证请用只含
`board.dts` + `soc.dtsi` 的暂存目录（`scripts/build-loader.sh` 的用法与此一致）。

## V-01 设备包与真机设备树逐值对照（本项目核心验证）

```sh
wsl -d Ubuntu-24.04 -- bash -lc 'cd upstream/hakios && \
  python3 tools/boards.py compare haotian \
    --dts /mnt/f/haotian-ios/work/device/haotian.dts \
    --panel qcom,mdss_dsi_o2_42_02_0a_dsc_cmd'
```

结果（2026-12-02）：

```
29 values as in the tree, 1 differ, 5 the tree does not say
  backlight { } type    "soft"      THE TREE SAYS "dcs"     <- 有意为之，见 H-18
```

唯一差异是 `H-18` 的主动取舍；`5 the tree does not say` 为 `io-base`、`io-size`、`gic-redist-size`、
`gic-redist-stride`、`loader { }` —— 前者是派生值（H-19），后者需 loader 实测（H-13）。

`tools/boards.py check`：`2 boards, 2 SoCs: ok`

## V-02 上游仓库真实性

```sh
git ls-remote --symref https://github.com/oosexgang/hakios-xnu-kernel.git HEAD
# ref: refs/heads/common  HEAD d07af09f92ab284d73f00969803dbda04d59b796
git ls-remote https://github.com/oosexgang/xnu-kernel-qcom.git HEAD
# (空)  <- 样例 CI 里的仓库名已失效
```
实证。样例 `samples/device-repo/.github/workflows/check.yml` 引用的 `oosexgang/xnu-kernel-qcom` **不存在**；
本项目 CI 改用 `hakios-xnu-kernel`。若照抄样例，CI 会在 checkout 步骤直接失败。

## V-03 尚不存在的证据（不得声称）

- 任何一次 `loader.efi` 在真机上的运行日志
- 任何一次 XNU 内核在本机上的启动日志
- 任何一项 `features` 的硬件验证
- GPU / 触摸 / 音频 / Wi-Fi / 基带 的任何真机结果
