# haotian 四阶段功耗验证

仅适用于解锁的 Xiaomi 15 Pro，设备已有 23G90 的 darwin2 系统卷。当前 active 为 iphone16pro / d93ap。目标身份缺本机 IDNT 和系统卷 audio_tunings 证据，禁止切换。所有设备结果均为 **PENDING_DEVICE_TEST**。

## 版本与证据

原 cb9235e 的 154 个历史补丁保留，现为 149 个 kernel 和 8 个 opencore（共 157 个），独立 Annibale 栈 4 个。0148 修正回收换算、关闭重入和 SCMI 竞态，0149 提供可选功耗策略，0150 提供独立宽帧双槽模式，0004 在芯片或 UUID 不明时跳过共享 AIR 缓存并提供心跳开关。默认命令行摘要见 scripts/test-port-boundaries.py。使用同一内核与 Metal 对照，可隔离六个策略的差异。若需撤回正确性修复，请整套回到 cb9235e。

首次修绿的代码版本为 `aca9bc5bc821f1ec859ca8b8484806a3bff2e583`。以下运行均为历史证据。每次交付的确切 HEAD、三个运行号和原 ZIP SHA-256 由 scripts/power-kit.py 在运行结束后写入随包 ci.json，不将上一版数字沿用于新 HEAD。

|版本|check|kernel-macos|annibale-metal-macos|
|---|---|---|---|
|f6c6dc3|51966237078 成功|51966237072 失败，LLVM 下载截断与宿主 SDK 头文件|51966237060 成功|
|aca9bc5|51966883824 成功|51966883867 成功|51966883884 成功|
|15506ed|52013051600 成功|52013051631 成功|52013051605 成功|

aca9bc5 的 kernel.zip 与 metal.zip SHA-256 依次为 `7b807ceabd851e905dec2ec58958e93a2a2fa5309d662f317657e7a99aacbc55`、`665b6802c017273dddec2af271e74d259a7a18bfdeb52c32f3d3e12f99c729e4`。push 不包含定时 pins 比较，参考仓与 kernel 浮动分支已前进，锁不变。主线专用任务按条件跳过。

## 对照与开关

|boot-arg|默认|设为 1 的目标|撤销|
|---|---|---|---|
|scmi_scene|0|用 CPU 忙度、换帧、退休工作量和触控给单个 scmi-gov 提供场景信息，限温优先|省略或 0|
|th_ladder|0|按域映射热阶梯，迟滞退档，显式宽限期线性收回，临界保护不变|省略或 0|
|adreno8_early|0|长提交最早 4 ms 评估，轻载回落等待缩至 150 ms，依赖回调|省略或 0|
|net_idle|0|静默退避至 15 ms，考察首包成本|省略或 0|
|wifi_quiet|0|减少 mgmt rx 重复日志，观察须启用 Wi-Fi|省略或 0|
|dpu_wide|0|在已验证的双 VIG 位置复用两个原生缓冲区，允许 1320×2868 全帧。独立试验，不随六项功耗开关开启|省略或 0|
|metal_quiet|0|可读 kern.bootargs 时聚合为 10 秒心跳，保留故障监视|省略或 0|

继承 gpu_ib256=0、gpu_reclaim=1、adreno8_ifpc=1、adreno8_preempt=0、adreno8_dcvs_drain=0、th_boot_grace=0，窗口 off。实验不自动改这些值。独立试验用 `--enable th_ladder` 等，一键撤销全部新增策略用同套 baseline 冷启动。手工调用打包器时用 `--extra-args "th_ladder=1"`。不启用其他调度器。

## 主机操作

Linux Bash、Python 3.10+、git、gh、unzip、Android platform-tools。先核验交付 ZIP 的外部 SHA-256，解压到新目录。以下 KIT 指向含 ci.json 和 loader.efi 的目录。仅新检出执行同步与打补丁，已应用锁定序列时跳过。默认下载同一提交三条绿灯对应的内核与 Metal 包。离线复用已校验交付物时给 power-kit.py 加 `--offline --archives "$KIT"`，此时信任包内 ci.json，跳过实时 GitHub 查询。脚本不操作设备。

```bash
set -euo pipefail
export KIT="$HOME/haotian-kit"
export IDNT="$HOME/private/identity.bin" FW="$HOME/private/fw"
(cd "$KIT" && sha256sum -c SHA256SUMS)
git clone -b port/iphone17promax https://github.com/soundmidsummer-cloud/haotian-hakios.git haotian-test
cd haotian-test
git checkout --detach "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["head"])' "$KIT/ci.json")"
bash scripts/sync-upstream.sh
bash scripts/apply-patches.sh --check
bash scripts/apply-patches.sh
export OUT="$PWD/work/ab-$(date +%Y%m%d-%H%M%S)"
gh auth status
python3 scripts/power-kit.py --out "$OUT" --loader "$KIT/loader.efi" --identity "$IDNT" --fw-dir "$FW"
(cd "$OUT" && sha256sum -c SHA256SUMS && cat ci.json baseline.cmdline experiment.cmdline)
```

IDNT 须为现有 d93ap 基线 52b8a19b…，固件必须来自本机，至少含 gen80000_zap.mbn、gen80000_gmu.bin、gen80000_sqe.fw、gen80000_aqe.fw。先在可信来源核验固件，H-84 只查基本格式。不能提供时同时去掉 --identity 与 --fw-dir，只验证公开产物和常驻镜像，停止上机。work/darwin26 与 OUT 均按私有数据处理，勿并发打包。默认不用蜂窝和 Wi-Fi。独立 Wi-Fi 对照两组一同加 --wifi，需另备 WCN7861 固件。检查 work/haotian-shader-cache 是否存在，缓存条件两组保持一致。

## D-05 独立显示对照

先在默认尺寸冒烟，再开新目录。下列命令使用已下载并校验的交付包。在同一工作树中运行，保留上文 KIT、IDNT、FW。先保存常规组输出路径，出现异常时切回。

```bash
export NORMAL_OUT="$OUT"
export OUT="$PWD/work/display-$(date +%Y%m%d-%H%M%S)"
python3 scripts/power-kit.py --offline --archives "$KIT" --loader "$KIT/loader.efi" \
  --out "$OUT" --identity "$IDNT" --fw-dir "$FW" --display-test
(cd "$OUT" && sha256sum -c SHA256SUMS && cat baseline.cmdline experiment.cmdline)
```

两组都用已有的 `fbwidth=1320 fbheight=2868` 请求帧缓冲逻辑尺寸，只有 experiment 加 `dpu_wide=1`。六个功耗策略全部关闭。若只想在默认逻辑尺寸验证双槽，用新输出目录及 `--enable dpu_wide` 替换 `--display-test`。这两种试验都不改 IDNT、产品头文件或系统卷。D-04 仍需独立证据。

按下节方法每组独立冷启动。只回退双槽时用同组 baseline。若尺寸本身异常，先执行 `export OUT="$NORMAL_OUT"`，再冷启动常规 baseline。不要在显示组与常规组之间混用镜像和载荷。

采集后检查日志。

```bash
grep -hE 'display [0-9]+x|QSEED3LITE|wide pair|hw-scaled|slow waits' "$OUT"/logs-*/*.log | sort -u
```

1. 两组应报告 `display 1320x2868 on a panel of 1440x3200`。基线 13 MiB 槽会拒绝该全帧。实验组需出现 `wide pair ready` 和 `wide pair latched 1320x2868`。后者意味着提交后观察到 CTL_FLUSH 已清除，仍需视觉验收。若系统只提交 1206×2622 或未抓到证据，目标保持 PENDING_DEVICE_TEST。
2. 核对中心竖缝、四角、渐变、横竖线、触摸九点、连续拖动、通知叠层、局部更新和退出。黑屏、撕裂、残影、错色、错触、`wide pair blocked` 或新增慢等待即停测回退。比较实际 P99、漏帧率与电流，不能用寄存器模型代替。
3. 双槽须等前一帧退休。若发生持续等待，先回到默认布局。不可通过放宽槽界或关闭保护强行通过。

## 上机与回退

每轮手机冷却至相同起点后手动进入 fastboot，确认唯一设备及板型。八核标准形态单独运行 `fastboot boot "$OUT/baseline.img"` 或 `fastboot boot "$OUT/experiment.img"`，不接 ADB 采集。下面是可采集的七核形态。启动部分只向 RAM 加载，不刷写。每轮重新经过 ABL，禁止在同一次 UEFI 里再次 start。只读阶段仅用 info、log，UEFI shell 不支持 sysctl。

```bash
run_haotian_profile() (
  set -euo pipefail
  case "$1" in baseline|experiment) ;; *) exit 2 ;; esac
  cd "$OUT"
  sha256sum -c SHA256SUMS
  test "$(fastboot devices | awk '$2=="fastboot"{n++} END{print n+0}')" = 1
  fastboot getvar product 2>&1 | grep -w haotian
  fastboot boot boot-p8-adb.img
  serial=UEFI000001
  timeout 90 adb -s "$serial" wait-for-device
  timeout 120 adb -s "$serial" push "$1.xnup" /ram/
  adb -s "$serial" shell info | grep -E 'kernel +[1-9][0-9]* bytes, its RAM disk [1-9]'
  adb -s "$serial" shell start | grep 'starting:'
  cd - >/dev/null
  logs="$OUT/logs-$1-$(date +%Y%m%d-%H%M%S)"
  for i in {1..60}; do
    if timeout 10 adb -s "$serial" shell log | grep -E 'diag: t=[0-9]+s temp=[0-9.-]+ C' >/dev/null; then
      python3 scripts/collect-power.py "$logs" --serial "$serial"
      exit 0
    fi
    sleep 2
  done
  timeout 10 adb -s "$serial" shell log > "$logs-startup.log"
  exit 1
)
run_haotian_profile baseline
# 对照结束，手动冷却、重新进入 fastboot 后单独执行下一行
# run_haotian_profile experiment
```

异常发热、95°C、故障、显示或功能退化立刻人工停载，重启回原系统。采集器检测错误时退出，无法替代保护或主动关机。下次回退执行 `run_haotian_profile baseline`。无分区刷写命令。

## 取证与判定

按提示执行冷机 120 秒（最后 30 秒阅读滑动）、升温 180 秒、持续负载 300 秒、退出冷却 180 秒。相同亮度、环境、网络及供电至少各三轮。温度仍上升则标记未稳态。快照包含重复的环形日志，按启动时间去重。回传脱敏后的 logs-*、ci.json、两份 cmdline、SHA256SUMS、环境与操作时间表、外部帧时间及电流记录。不要回传私有文件、镜像、载荷、设备标识或整份打包记录。

- D-01…03 在独立 Darwin 终端核对 hw.memsize、vm_stat 和 loader 窗口，另跑 10 分钟滑动，MiniIOSurface OOM 必须为 0。仅确认 DRAM 和可用连续区后在标准 loader 单测 --mem-window 12gb 或 16gb，核对实际窗口扣 1 MiB，无引导页表或 kmem panic，off 恢复默认。常驻 loader 不验证扩窗。
- D-04 需新身份与目录证据。D-05 按独立显示对照验证。需确认实际路径、边缘、中心缝、触摸九点和连续滑动。
- D-06…07 记录 FPS、P50/P95/P99、1% Low、deadline miss、GPU wait、TSENS、电芯温度、电流、域频率与 cap/busy、空闲与陷入计数。P99、漏帧率、静置电流绝对值和稳态温升不高于对照，1% Low 不低于对照。临界立即全限，健康传感器低于 clear 后 2×most+2 个采样内恢复。trip 附近连续 30 秒 cap=0 且 busy≥70% 判未解决。对齐 cputop 和 trap/s，以单项 A/B 辅助定位。缺进程陷入跟踪时不输出占比，缺真实呈现或 IFPC 数据时不以 swap/空队列替代。
- D-08…10 回收无 NO_RANGE、HFI 失败、GPU/SMMU fault 或崩溃，冷热缓存比较命中、首帧与跨 UID 画面，逐项复核桌面、触控、音频、震动、无线、蜂窝、录音、截图和关机。网络首包 P99 增量超过 15 ms、丢包、语音或缓存错图立即回退。未启用的功能另测。完整判据见 [审计](HAOTIAN_POWER_AUDIT.md) 和 [迁移清单](../IPHONE17PROMAX_MIGRATION_STATUS.md)。
