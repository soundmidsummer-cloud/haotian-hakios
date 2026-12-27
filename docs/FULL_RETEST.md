# haotian 双网桌面回归

适用于解锁的 Xiaomi 15 Pro、23G90、已有 darwin2 系统卷。分支 `port/iphone17promax` 从 `114e630` 继续，新增 kernel-0178 和 0179。现有 178 个内核和 8 个 OpenCore 补丁。含独立栈与存档时 [校验清单](PATCHES.sha256) 共 200 项。新版本的所有上机结论均为 **PENDING_DEVICE_TEST**。每包具体版本、各次 Actions 运行号、原始 ZIP 大小和 SHA-256 以随包 `ci.json`、`SHA256SUMS` 及交付报告为准。

## 这份日志实际说明了什么

复核命令为 `python3 scripts/review-boot.py /path/to/Full_bb8269c_post_user.txt`。输入 SHA-256 为 `56b2df90aea28b8a61190855a9ed6f9072799aaa457a3f65bb7d938a71f06ad7`。行号指用户原始文件。日志有串行输出交错，统计仅覆盖可完整解析的字段，不拼接多个累计快照。

|证据|结论与处理|
|---|---|
|55–56、71、244，另见 [HANDOFF](HANDOFF.md) 的旧 UEFI 记录|IDNT 为 t8150，1206×2622。XNU 报 `memory 13279 MB, page size 16384, 7 cpu`。旧 UEFI 可用总量 15,235 MiB，最大连续区约 13,293 MiB，按 32 MiB 对齐实际预留 13,280 MiB。16gb 参数给 15 GiB 上限。该次已接近这块连续区的上限，未用到全部标称 16 GB。余下区域分散，不能跨保留洞扩大映射。真实 `sysctl hw.memsize`、当前占用和空闲量待另采。|
|75、1921|只有 `wifi_sm8750=4`，缺 `modem_sm8750=1`。这轮不能判定基带损坏。Full 现在强制双网和麦克风，拒绝无 IPA、重复或漏参。验证注册、数据、短信和通话仍需实卡。|
|112、2457、5341–5345、6523–6528|16585 µs 约 60.30 Hz，应用输出经 QSEED3LITE 缩放。197–200 秒附近计数 641 次翻页、640 次硬件缩放、0 次慢等待，未见该窗口旧表面上屏。优先修复运营商叠层生命周期，另为缩放槽切回原生局部更新提供可选保护。不能据此断定拖影全部来自 DPU。|
|3037–3046、3057、3505、6644、8553|约 162.679 秒 TSENS 6 达 101.1°C，触发 rows 0 0。四条完整电量计记录为 27.4–30.0°C，电流 −1213 至 −436 mA。它们是离散样本，不能用作持续功耗。SpringBoard IR3 stores 同期增长，不能据此断言编译是唯一热源。|
|5041、5229–5438、6438、6703|197–200 秒可见 39.0–45.1 fps，附近 TSENS 71.5–74.9°C，随后两个域均 busy 100%，cap 9/5。全日志 72 个可解析移动窗口，最长间隔 85 ms，timer trap 峰值 194472/s。无逐帧 P99 或逐进程陷入归因。保留 24 MHz 模拟计时契约，结合 cputop 复查。|
|5626、6316、6387、6777、7007、7049|GeneralMapsWidget 六次 signal 5。单独测试 `maps_quiet=1` 对 chronod 扩展启动的影响，不改变地图应用和定位权限。|
|9265、9277|最后 IR3 累计计数为 SpringBoard 127 hits / 129 stores、backboardd 59 / 197。3057 的 107 stores 是中间采样。不同驱动 UUID 的缓存不可强行改名复用。|

## 修复、假设和独立开关

- `tools/line_ui.m:426–449,508–558` 去掉布局回调中排队的 160 ms 延迟刷新。离开控制中心、移除或隐藏祖先视图时同步还原原生内容。缺少运营商锚点时停止绘制。保留单卡、双卡逻辑。验证时分别慢拉、快速撤回、切换桌面、切卡、飞行模式，记录原生内容丢失、重复和残影。
- `tools/inject_cellular.m:1771–1805,1827,1878` 扩充数据状态选择器，分开处理对象回调与对象返回加 NSError 输出参数。仍由实际开关和注册状态产生数据。设置首页 SwiftUI 是否走该代理待采样，未按猜测改写私有 C 接口 ABI。
- `tools/cache_dump.c:179–241` 每层单独保存目录记录，避免递归覆盖尚未遍历的兄弟目录。用 `python3 scripts/test-cache-dump.py` 比对四类 512 个合成文件，旧提交在本次宿主目录顺序下只导出 44 个，修复后 512 个逐字节匹配。旧归档中缺失的文件需重新采集。
- `scripts/test-session.py` 中布局、接口源码断言及 `scripts/verify-build-gates.sh` 的二进制字符串检查只能证明接线。宿主 `scripts/test-power.py` 编译补丁后的实际函数，覆盖槽位超时、不覆盖前台、首尾像素、热上限、退档与时序样本。UIKit 生命周期、扫描硬件和 SCMI 实际响应须实测。

|开关，均默认 0|开启条件与边界|
|---|---|
|`dpu_clean=1`|0178，三槽与原生缓冲切换须等锁存，超时保留 pending 并放弃危险写入。局部更新先展开上一帧。复用原映射。|
|`fb_match=1`|0178，配合 `fb_hz=120`，仅双 VIG 初始化且连续三个独立扫描周期在 8.333 ms 的 ±5% 内才发布 120 Hz。计数缺失或不匹配发布 60。仅启动时校准，不证明持续 120。|
|`th_guard=1`|0179，依赖 `th_ladder=1`。温度在恢复区间上半段且按上一采样斜率下一拍会跨 trip 时，提前一步，已有降档时不叠加。零值或断读不用于解限。|
|`scmi_pace=1`|0179，依赖 `scmi_scene=1`。受限且触摸有效并连续两个窗口有帧时，非 Prime 域保底为剩余行程的四分之一。绝不越过热上限，满 cap 时无额外提频。|
|`maps_quiet=1`|仅在 chronod 识别到目标小组件时阻止启动。可能导致地图小组件暂不可用，单独 A/B。|
|`scmi_scene=1 th_ladder=1 adreno8_early=1`|已有的独立开关，分别控制单调频器场景分类、分域热阶梯、长提交提前评估。|
|`net_idle=1 wifi_quiet=1 metal_quiet=1`|网络静默退避、Wi-Fi 日志限流、Metal 心跳聚合。按需拆分。|
|`dpu_wide=1`|0172，独立宽帧试验。默认三槽装不下 1320×2868，双槽复用原生缓冲。详见 [D-05](POWER_HANDOFF.md#d-05-独立显示对照)。|

各项省略或设 0 回退。Full 为显式测试档，双方均用本机上一轮 75/65°C、临界 95°C、500 ms，取消旧 120 秒宽限期。Full 实验只加 scmi_scene、th_ladder、th_guard、scmi_pace、dpu_clean、adreno8_early。保留原生打包器无参数默认值，保留 AnnibaleMetal K90 钉版和 Mesa 26.2.5，不启用第二个调度器。可用 `--enable dpu_clean` 等隔离。更换为上一次完整镜像方能撤销用户态修复。

## Linux 主机与 RAM 启动

本机自备 V57AP 的 identity.bin 和固件目录，至少含 gen80000_zap.mbn、gen80000_gmu.bin、gen80000_sqe.fw、gen80000_aqe.fw。不要上传这些文件。安装 git、Python 3.10+、Bash、platform-tools、gh。在线方式要求 gh 有仓库 Actions 读取权限。使用交付包时先核验外层 SHA-256，再将解压目录赋给 KIT，脚本会离线校验三份 CI 归档。锁定源码首次同步仍需网络。

```bash
set -euo pipefail
umask 077
export IDNT="$HOME/private/identity.bin" FW="$HOME/private/fw"
# 有离线包时设置 KIT 指向含 ci.json 的解压目录
git clone --branch port/iphone17promax https://github.com/soundmidsummer-cloud/haotian-hakios.git haotian-retest
cd haotian-retest
sources=()
if [[ -n "${KIT:-}" ]]; then
  (cd "$KIT" && sha256sum -c SHA256SUMS)
  git checkout --detach "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["head"])' "$KIT/ci.json")"
  sources=(--offline --archives "$KIT")
else
  gh auth status
fi
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
sha256sum -c docs/PATCHES.sha256
prepare_full() {
  export OUT="$PWD/work/$1-$(date +%Y%m%d-%H%M%S)"
  shift
  python3 scripts/power-kit.py "${sources[@]}" --out "$OUT" --full --mem-window 16gb \
    --identity "$IDNT" --fw-dir "$FW" "$@"
  (cd "$OUT" && sha256sum -c SHA256SUMS && cat baseline.cmdline experiment.cmdline)
}
prepare_full desktop
export DESKTOP_OUT="$OUT"
bash scripts/run-power.sh baseline
```

手机仅连接一台 haotian 并手动进入 fastboot。脚本执行 `fastboot boot boot-p8-adb.img`，读取 UEFI memory，推送所选七核 XNUP 到 RAM，核对 images 后启动并自动调用只读采集器。每次更换组别须重新冷启动。八核独立镜像可单独 `fastboot boot "$OUT/baseline.img"`，不与驻留日志混算。不执行 flash。先完成对照，冷却并回到 fastboot 后执行以下命令。

```bash
export OUT="$DESKTOP_OUT"
bash scripts/run-power.sh experiment
```

单项独立生成新目录，生成后分别执行同一对启动命令。已有相同驱动的缓存可在 prepare_full 后附加 `--shader-cache-dir "$HOME/private/cache"`。注意工作区若已有 work/haotian-shader-cache，底层会自动使用。冷缓存对照请用新工作树。

```bash
prepare_full slot --enable dpu_clean
# 或 prepare_full widget --enable maps_quiet
# 或 prepare_full thermal --enable th_ladder th_guard
# 或 prepare_full panel --panel-probe
# 或 prepare_full cache --cache-export 300
```

面板实验仅在有意复测旧 0174–0176 DCS 命令时使用。该实验沿用已有探测，不增加未知写入。黑屏、闪烁、持续慢等待或错误即冷启动回 baseline。启动输出、稳定运动和实际物理 TE 均需成立。历史四组命令仍约 60.3 Hz，需同面板厂商模式表、TE、DSI 时钟及切换前后时序才能继续。仅修改应用帧率无法证明物理 120 Hz。

缓存专用轮待日志出现 `cache_dump: PASS`，完成采集并确认手动结束本次 RAM 会话返回驻留 UEFI 后再读取 out。以下命令只读取回传区，不结束系统。不要对普通系统执行。

```bash
adb -s UEFI000001 exec-out out > "$OUT/cache.outbox"
python3 scripts/cache_archive.py unpack --in "$OUT/cache.outbox" --out "$OUT/raw"
bash scripts/collect-annibale-cache.sh --from "$OUT/raw" --out "$OUT/repack"
prepare_full warmed --shader-cache-dir "$OUT/repack"
```

## 验收和回传

- 冷机 120 秒、升温 180 秒、稳态 300 秒、冷却 180 秒。两组统一环境、亮度、网络和供电，固定相同的控制中心与桌面手势序列。每组各做 20 次展开和收起，20 次左右切页。每个方向至少三轮。若手感异常烫、TSENS ≥95°C、电量计告警、死机、花屏或故障立即停载冷却回退。只读采集间隔 30 秒，无法主动保护设备。启动脚本已采集，不要重复运行。独立重采用 `python3 scripts/collect-power.py "$OUT/logs-extra" --serial UEFI000001`。
- D-01…03 对照 memory.txt、images.txt、XNU memory 行和独立 Darwin 终端的 `sysctl hw.memsize`、`vm_stat`。16 GB 机预留应复查约 13280 MiB，若仅 7936 则停止检查 loader。滑动十分钟零 OOM、零 bootstrap panic。D-04 缺 V54AP 真实身份和音频目录，保持 iphone17。D-05 独立宽帧试验要求两边缘及中缝正确，九点触控无漂移。
- D-06…07 比较相同有效运动时长的 >34 ms 间隔率、驱动和 GPU 等待、热档/忙度、TSENS、电芯温度、放电电流及每秒陷入。三轮中位数不劣化，拖影为零，无持续双域 cap=0 且高忙。若缺逐帧时间戳，P99、1% Low、deadline miss 仍待测。cputop 仅用于关联，定位 timer trap 调用者仍需采样。IFPC 实际驻留、实际硬件频率不能从请求行号推算。
- D-08…10 零 GPU/SMMU fault、NO_RANGE、HFI 超时、吞帧或桌面崩溃。冷热缓存核对四类计数、启动耗时与跨 UID 命中。验证 Wi-Fi、NAS 注册、WDS 数据建立、实际联网、双卡切换、设置首页开关、电话、短信、麦克风、双扬、触觉、截图。任一退化撤回实验。完整项目见 [迁移清单](../IPHONE17PROMAX_MIGRATION_STATUS.md)。
- 回传每轮 `logs-baseline-*/`、`logs-experiment-*/` 的脱敏副本及 ci.json、session.json、两份 cmdline 和操作时间点，故障时保留启动日志。可先对每份日志运行 `python3 scripts/review-boot.py 文件名`，仅回传聚合 JSON。不要传 IMEI、ECID、手机号、地址、位置、私有缓存或系统卷。

未解决项还包括定位链、壁纸冷启、充电协商、蓝牙用户态、NFC、相机、指纹、Apple 服务与残余进程退出。具体前提见 [子系统清单](HANDOFF.md#未解决子系统与后续攻关总清单下次接手速查)。这份日志未证实旧版 locationd 的 SIGABRT 仍在发生，3794、3799 只说明空指针保护命中。没有匹配的崩溃栈、传感器/总线证据或安全硬件契约，不能从这份日志推出修复，更不应放开未知供电、寄存器或私有服务。
