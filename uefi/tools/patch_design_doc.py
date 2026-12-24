from pathlib import Path

p = Path('E:/uefi/SM8750_M31_EUSB2_DESIGN.md')
s = p.read_text(encoding='utf-8')

s = s.replace("- PMIH010x eUSB2 repeater 的 SPMI 配置（仅检测与日志）。",
              "- PMIH010x eUSB2 repeater：第一轮仅检测/日志；**第二轮已实现 SPMI 状态读取与按需初始化（见 §11）**，但其真机事务、冷启动/recovery 路径仍待验证。")

old_r2 = "| R2 | eUSB2 repeater（PMIH010x）在 SPMI 上，OpenDuet 未驱动 | 若 ABL 未使能/未保持 repeater（冷启动、recovery 启动、或 ABL 退出时关掉），eUSB2 链路不到连接器，主机无枚举 | 构建期检测并写入 flags，运行期日志明示；**仅 `fastboot boot` 路径可能借 ABL 状态工作**（假设 L4）；后续需实现 SPMI repeater 初始化 |"
new_r2 = "| R2 | eUSB2 repeater（PMIH010x）在 SPMI 上：第二轮已实现 SPMI v7 状态读取/按需初始化（§11），但真机 SPMI 事务、冷启动/recovery 未验证；repeater 供电（vdd18/vdd3）仍依赖 bootloader/RPMh 默认状态 | 若 SPMI 访问失败或 repeater 未上电，eUSB2 链路不到连接器，主机无枚举 | SPMI 读失败时非致命、保留 bootloader 状态（不破坏已验证的 `fastboot boot` 路径）；`fastboot boot` 路径第一版已 DEVICE_VERIFIED；冷启动需按 `DEVICE_VERIFICATION.md` §10 验证 + 可能需 RPMh |"
assert old_r2 in s
s = s.replace(old_r2, new_r2)

old_tests = "**Python（`Utilities/tests/test_sm8750.py`，7 项）**：手机树识别与字段、104 字节 entry 布局、profile→config→payload→usb_lines、非 SM8750/缺 TCSR 时钟/非 GCC 复位/缺 GCC/PHY 块过小拒绝、无 repeater 提示、非法 entry 拒绝、主机 C 测试调用。"
new_tests = "**Python（`Utilities/tests/test_sm8750.py`，8 项）**：手机树识别与字段（含 SPMI/repeater 参数）、232 字节 entry（含 SPMI 体）与无 SPMI 时 104 字节旧格式、profile→config→payload→usb_lines、非 SM8750/缺 TCSR 时钟/非 GCC 复位/缺 GCC/PHY 块过小拒绝、SPMI 缺失/ee 非法时降级为无 SPMI、无 repeater 提示、非法 entry（含 SPMI 字段/Params）拒绝、主机 C 测试调用。合计 75 tests（原 67 + 8）。"
assert old_tests in s
s = s.replace(old_tests, new_tests)

s += r'''

---

## 11. 第二轮：SPMI eUSB2 repeater（PMIH010x）状态读取与按需初始化

### 11.1 背景与证据

- 手机 DTB：`/soc/hsphy@88e3000` 的 `usb-repeater` 指向 `/soc/qcom,spmi@c42d000/qcom,pmih010x@7/eusb2-repeater@fd00`（`qcom,pmic-eusb2-repeater`，reg 0xfd00；父 PMIC `reg=<7 0>` → SID 7）；repeater 的 `qcom,param-override-seq` 为 12 组 `(value, offset)`：device 调优序列（offset 0x50..0x5b）。
- 手机 DTB SPMI：`qcom,spmi-pmic-arb`，reg-names `cnfg`(0xc42d000,0x4000)、`core`(0xc400000,0x3000)、`chnls`(0xc500000,0x400000)、`obsrvr`(0xc440000,0x80000)、`intr`(0xc4c0000,0x10000)；`qcom,ee=0`、`qcom,channel=0`、`qcom,bus-id=0`。
- 真机只读 `peek`：core VERSION `0x70020000`（v7）、FEATURES `0x80060380`（896 APIDs）；PPID `0x7fd` 在 APID 579（owner 3=EE3）与 651（owner 0=EE0）；observer 通道 `0xc440000+0x20*651=0xc445160` 与 RW 通道 `0xc500000+0x1000*651=0xc78b000` 可读且 STATUS=1（`logs/device_peek_spmi.txt`）。
- Linux 参照：`drivers/spmi/spmi-pmic-arb.c`（v7 `offset = 0x20*apid`（OBS）/`0x1000*apid`（RW），APID map 在 `core+0x2000+4*apid`，owner 表在 `cnfg+4*apid`，命令 `(opcode<<27)|((addr&0xff)<<4)|byte_count`，opcode `EXT_WRITEL=0`、`EXT_READL=1`，STATUS bit0 DONE、bit1 FAILED、bit2 DENIED、bit3 DROPPED，timeout 1 ms）、`drivers/base/regmap/regmap-spmi.c`（16 位地址 >0xFF 用 EXT_READL/EXT_WRITEL）、`drivers/phy/qualcomm/phy-qcom-eusb2-repeater.c`（`STATUS 0x08 bit7 RPTR_OK`、`EN_CTL1 0x46 bit7 RPTR_EN`、host force `0xE8/0xED` bit6 在 device 模式清零）。

### 11.2 配方扩展（向后兼容）

`SM8750` 配方 flags 新增 bit1 `SM8750_FLAG_SPMI`（=2）；置位时在 64 字节 `struct sm8750_usb` 之后追加 128 字节 `struct sm8750_spmi`（`<II8Q6I32s`），总 entry 232 字节；旧 recipe（无 SPMI 体）仍为 104 字节并被接受（模块日志说明 repeater 留给 bootloader）。

| 偏移（body 内） | 字段 | 值（haotian） |
| --- | --- | --- |
| 0 | present / param_count | 1 / 12 |
| 8..71 | core,core_size, chnls,chnls_size, obsrvr,obsrvr_size, cnfg,cnfg_size | 0xc400000,0x3000; 0xc500000,0x400000; 0xc440000,0x80000; 0xc42d000,0x4000 |
| 72..95 | sid, ee, channel, reg_base, reserved0, reserved1 | 7, 0, 0, 0xfd00, 0, 0 |
| 96..127 | params[16][2]（offset,value） | (0x50,0x00)(0x51,0x0e)(0x52,0x01)(0x53,0x07)(0x54,0x03)(0x55,0x03)(0x56,0x00)(0x57,0x06)(0x58,0x02)(0x59,0x03)(0x5a,0x01)(0x5b,0x02) |

构建期 `OcUsbLib.sm8750_spmi()` 逐项校验；config.plist 以 `UEFI > Usb > Spmi` 子字典承载；`entry()` 校验地址对齐/最小尺寸（core≥0x3000、chnls≥0x400000、obsrvr≥0x8000、cnfg≥0x1000）、EE/SID/Channel 范围、RegBase 256 字节窗口与 Params（≤16 对，0..0xff）。

### 11.3 运行期流程（`sm8750_repeater_ensure`，位于 5 路门控之后、M31 复位之前）

1. **PPID** = `((sid & 0xf) << 8) | ((reg_base >> 8) & 0xff)` = `0x7fd`。
2. **APID 发现**：`touch` core 首读；要求 VERSION ∈ [0x70000000,0x80000000)；读 FEATURES，`count = FEATURES & 0x7ff`（896），校验 map/owner 表不越界；遍历 `core+0x2000+4i` 找 PPID 0x7fd，读 `cnfg+4i` owner，`(owner & 7)==ee` 时记录（取最后一项，等价 Linux 选择规则；haotian 选 **651**）。
3. **读 repeater 状态**（OBS 通道，`0xc445160`）：`EXT_READL` opcode=1、low=`(reg_base+offset)&0xff`、bc=0；轮询 STATUS DONE（≤2 ms，10 µs 步长），检查 FAILED/DENIED/DROPPED，读 `RDATA0` 低字节。读 `0x08`(STATUS)、`0x46`(EN_CTL1)。
4. **判定**：
   - `RPTR_OK(bit7)` 且 `RPTR_EN(bit7)` 已置位：`already enabled and OK, left as the bootloader set it`，**零写**（`fastboot boot` 预期分支）。
   - 否则视为未启用：进入初始化（见 5）。
   - **读阶段失败（APID 发现/状态读错误/超时）**：日志 `eUSB2 repeater could not be read (SPMI APID)…` 或 `status could not be read over SPMI…`，返回成功并保留 bootloader 状态——不破坏已验证的 fastboot 路径；冷启动时该日志即诊断线索。
5. **初始化**（RW 通道，`0xc78b000`，每次写后都经 OBS 读回校验，`SM8750_ERR_SPMI_READBACK`）：
   - 写 `EN_CTL1(0x46)=0x80`；
   - 按 `params` 写 12 组 device 调优寄存器（0x50..0x5b）；
   - 写 `0xE8=0`、`0xED=0`（device 模式清 host workaround）；
   - 轮询 `RPTR_STATUS(0x08).bit7` ≤10 ms（100 µs 步长）；超时 → `SM8750_ERR_REPEATER(21)`；
   - 读回 `EN_CTL1` bit7 必须为 1；
   - 成功日志 `eUSB2 repeater initialized and OK, EN_CTL1|STATUS`。
6. **失败策略**：初始化阶段任何失败返回错误码，由 `sm8750_usb_bringup` 执行既有回退（PHY 复位、关本次开的门控/RCG/GDSC/TCSR）；repeater 自身不回滚（共享板级资源，保持使能更安全）。

### 11.4 新增错误码

`16 ERR_SPMI_VERSION`（非 v7 / FEATURES 不可用）、`17 ERR_SPMI_APID`（无本 EE 所有的 APID）、`18 ERR_SPMI_TIMEOUT`（通道 DONE 超时）、`19 ERR_SPMI_FAIL`（FAILED/DENIED/DROPPED）、`20 ERR_SPMI_READBACK`（repeater 写后读回不符）、`21 ERR_REPEATER`（RPTR_OK 超时/EN_CTL1 未使能）。读阶段错误码记录在日志但按 §11.3-4 非致命。

### 11.5 测试与状态

- 主机模拟（`test_sm8750_usb.c`）：v7 core/map/owner/通道模型；已启用零写；未启用初始化（EN_CTL1、调优选通、force 清零、RPTR_OK 轮询、APID 651 而非 579）；非 v7/无 APID/超时/失败（读阶段非致命 + 日志 + PHY 仍上电）；读回失败与 RPTR_OK 超时（初始化阶段致命 + 回退）；旧 104 字节无 SPMI 配方；SPMI 参数非法零写。
- 构建：OpenDuet 1,703,936 B，0 warnings，sha256 `5a354f89454a34d638f9318d680cf36742e8aa8f425e525308598173652e4ede`；75 tests OK；套件 `build/Darwin-OpenCore-TWRP-sm8750-spmi.zip`（sha256 `d9017f51…`，`prebuilt/OpenDuet` 哈希一致）。
- **状态：IMPLEMENTED / BUILD_VERIFIED；DEVICE_VERIFIED 待按 `DEVICE_VERIFICATION.md` §10 用第二版套件验证。** 冷启动/recovery 路径仍 NOT_DEVICE_VERIFIED；RPMh 供电投票未实现。
'''
p.write_text(s, encoding='utf-8')
print('design doc updated', len(s))
