# haotian 桌面、能耗与 GPS 分项验证

适用 `port/iphone17promax`，`kernel-0180..0183`，182 个 kernel + 8 个 OpenCore 补丁，清单共 204 项。新增路径均为 **PENDING_DEVICE_TEST**。继续使用 V57AP、1206×2622、AnnibaleMetal、原 splash 映射、单一 SCMI 调频器。只做 RAM 启动，退出实验用原 baseline 冷启动。未使用任何私有 Apple 文件构建公共产物。

## 实测指向什么

证据取自 [83a1b3d 的 fefed35 复测表](FULL_RETEST.md#fefed35-实机复测汇总脱敏2026-12-28)，最新原始日志未随仓库发布。四轮日志摘要中的面板周期 16557–16586 µs，对应 60.29–60.40 Hz。四轮慢等待均为 0，六开关实验曾记录一次 `stale_shown=4`。运动窗峰值 89.5 fps 不能证明 120 Hz。较早 bb8269c 日志第 109、112 行显示 `autoref=80000001` 和 7066 µs 读出。后者比 8333 µs 短，仍不能证明面板已切档。需要区分 DSI 发送、INTF1 扫描计数、窗口服务器节奏、实际光学刷新。

A/B/C 运动窗口分别为 131、80、40、104，时长、缓存和热起点各异。直接比较 170、118、62、128 次长帧会误导。B→C 的 SpringBoard IR3 命中/存储从 99/93 到 231/25，但 backboardd 回放 275 条用了 2743 ms，TSENS 峰值 79.2→86.9 °C。不能单凭这两次启动判定因果。优先验证减少现场编译与同步回放，再试 120 Hz。固定网络、亮度、环境和操作次数，用相近电量计起温交错跑 A/B、B/A。不要把 GPS 冷启动并入功耗对照。

## 独立实验

以下路径相对于按序打完补丁的 `upstream/kernel/`。参数缺省均为 0。每行均可移除该组参数回退。命令中 `--enable` 会替换默认六开关实验集。

|目标|传给 scripts/power-kit.py 的附加参数|实现、观察与停止条件|
|---|---|---|
|排查定位进程冷页退出|虚拟内存单项 `--enable vm_usercopy`|0183 向 XNU `osfmk/arm64/loose_ends.c` 的 `bcopy_phys_internal` 加入独立分支，用户页读写与每 CPU 物理窗口分离，单块 ≤256 B 且不跨任一页。直接映射与物理互拷保持原路径。比较同样启动及地图操作下的 SIGABRT、文件错误、桌面长帧。|
|独立基带搜星|室外明确同意启动接收器后用 `--enable gnss_probe`|0182 `drivers/board/mpss.c:6848–6879` 在 LOC 可用后申请一次约 120 秒的会话，沿用既有 modem tick。只报计数。需要开始、位置报告、有效卫星 fix、结束和引擎关闭证据。已有客户端仍可继续持有会话。仅有 XTRA、请求发送或 GNSS yes 不计成功。|
|真实 gpsd 路径|先 `--enable gnss_live`，与 VM 单独验证后再试 `--enable vm_usercopy gnss_live`|0182 `drivers/board/loc.c:219–275` 和 `components/location/gnss_device.cpp:312–358,651–713`。在原 sysctl 上显式请求 80 B 扩展样本，保留 64 B v2 接口。只接受本会话有效定位、合法 UTC、未重复且年龄 ≤3 秒的报告。仅传 TLV 0x2c 中可确认为 GPS 的 PRN 1–32，无测试文件回退。不构造原始测量。gpsd 现有 1 Hz 计时器每 3 次续约，异常失联 10 秒后撤销请求，正常停止保留原 60 秒热启动宽限。|
|减少开机编译|先 `--cache-trial leaf --shader-cache-dir "$CACHE"`，再单独 `--cache-trial full --shader-cache-dir "$CACHE"`|0181 `init/init.c:1456–1489,1570–1579`。两镜像带相同 HTCACHE1，实验镜像才用 `cache_seed=1` 解包。leaf 仅 AIR/NIR/IR3，full 另含 harvest。用原导出应见 5130 / 5139 个文件和新增 init 检查通过。缺目录、截断、软链、越界或启动失败即退。|
|验证 CA 步长|先 `--enable fb_match fb_step`|0180 `drivers/iokit/MiniIOMobileFramebuffer.cpp:896–897`。步长分别为 32.32 秒和 mach ticks，固定在匹配后的刷新率；不会单独拉高面板频率。|
|物理切档候选|最后 `--panel-sync`|0180 `drivers/board/dpu_sm8750.c:792–850,1085`。实验组 `dpu_sync=1 dpu_hz=120 fb_hz=120 fb_match=1`。绕开旧四轮试写，在 CTL 首次锁存后复用 0174 的 O2 HS 包，正常提交已有 splash 帧。先测 60，再测两窗 120，按实际时间允许 ±1 个计数。失败尝试恢复 60；`restore60=0`、黑屏、闪烁或异常触控立即停止并冷启。|

**定位验收**。保留系统授权流程，开阔处先看 `probe end` 和 `position report`，再单独启动 live 组，授权地图并观察蓝点是否随实际移动，复核天气、拒绝授权、撤销、停止和再打开。依次检查 `hkgnss: device`、`start`、`pvtm-submit-gps`、地图和 `stop`。回调提交不保证 CoreLocation 接受。23G90 实验跳过旧 24B119 二进制和步数偏移，记录当前 PID 主程序范围。崩溃行里的 slide 属于共享缓存，不能用它直接还原主程序。没有匹配映像时只保留数字 PC。参考 [K90 cd05547](https://github.com/iola1999/hackios-xnu-kernel/commit/cd05547fefbb174bd60eb919476e5ac323576c52)、[PLQ110 同版 EFAULT 记录](https://github.com/iidamie/hakios-oneplus-ace6/blob/0cb6e78e/docs/analysis/apfs-cold-page-copy.md)、[libqmi LOC 0x24](https://github.com/linux-mobile-broadband/libqmi/blob/1cad48593c8335b9b18992f97bf5320b110a112a/data/qmi-service-loc.json#L150-L325)。haotian 当前只有各轮 2/2/1/0 次 SIGABRT 摘要，未证实为同一冷页错误。

**显示验收**。[小米同平台 dsi_panel_switch](https://github.com/dada-aosp/kernel_xiaomi_sm8750-modules/blob/63a82bf942eb6eb2a3fcda36998852005e8335f0/qcom/opensource/display-drivers/msm/dsi/dsi_panel.c#L5915-L5966) 将 O3 特殊处理和通用 timing switch 分开。[K90 CA 时基](https://github.com/iola1999/hackios-xnu-kernel/blob/aca2995634d41e904a43d13a478317468e32c2a4/xnu/files/iokit/Kernel/MiniFramebufferPacing.inc#L9-L47) 仅供单位与属性参考。未照搬面板参数、写 PLL 或裸发 0x2c。旧探测 mask 含跳过项，不能视为面板确认。只有两窗计数、三次连续单帧周期 7.917–8.750 ms 和 `fb_match published 120 Hz` 同时成立才记为启动扫描候选。独立核对持续滑动的运动帧、外部高速录像或 TE 实测。若仅软件节奏翻倍或随后掉回 60，撤回。启动匹配不提供运行中 LTPO 调档。仍为 60 时优先回收本机 stock 的 timing-switch / post-switch、面板模式与 TE 对照后再改时序。

**功耗验收**。每次只比较相同动作的 120/180/300/180 秒四阶段。检查每千运动帧迟到数、最长间隔、TSENS 与电量计温升、同供电条件下电流、SCMI cap/busy、timer trap 与 cputop 时间相关性。60 Hz 阈值 20/34 ms，120 Hz 阈值 12/17 ms，分桶比较，不合并多个累计日志。不同刷新率用同一外部帧间隔标准复核。不能从摘要推导逐帧 P99、IFPC 驻留或陷入归因。建议同档两组重复均减少长帧且稳态温升、放电电流及恢复不恶化才保留。TSENS ≥95°C、持续高 busy 锁底、旧帧、GPU/SMMU 错误、定位异常重启或双网/通话退化都要停止并回退。保持 [D-01 至 D-10](../IPHONE17PROMAX_MIGRATION_STATUS.md) 检查。

## 可复建与回传

在已同步并应用补丁的 Linux/WSL 源码目录，使用同 SHA 绿色构建和本机私有文件。将 494 文件传感器树放入 `work/sensors-dump`，各轮核对 `bl_auto=1`。不要把超大缓存放在自动读取的 `work/haotian-shader-cache` 下。显式 CACHE 指向归档解包后含四个 annibale 目录的父目录。每轮用新 OUT 并只替换表中附加参数。

```bash
export IDNT="$HOME/haotian/identity.bin" FW="$HOME/haotian/fw" CACHE="$HOME/haotian/repack"
export OUT="$PWD/work/gnss-live-$(date +%s)"
python3 scripts/power-kit.py --full --mem-window 16gb --identity "$IDNT" --fw-dir "$FW" --out "$OUT" --enable vm_usercopy gnss_live
(cd "$OUT" && sha256sum -c SHA256SUMS)
# 以下只在有 USB 的主机执行。每次从 bootloader 冷启动，先跑 baseline
bash scripts/run-power.sh baseline
# 重新进入 bootloader 并恢复相近起温后再跑
bash scripts/run-power.sh experiment
```

Windows 可直接在日志目录运行，无需上传原始日志。CMD 里的 `LOG` 改成最后一份完整日志。只回传脱敏结果、配置、操作时间和是否实际定位，保留原文供本机排查。

```bat
set "LOG=Full_post_user.txt"
py -3 scripts\review-boot.py "%LOG%" > summary.json
py -3 scripts\collect-location.py --log "%LOG%" > location.txt
```

`scripts/test-trials.py` 在 GCC/Clang 下执行实际补丁函数，合成 5,139 文件、56,457,228 B 原始数据，核对模式、内容与负例。压缩率和启动耗时取决于真实缓存。归档含头最多 64 MiB、8192 项，最终 APFS 加内核等仍需通过 0x3fff000 字节 XNUP 检查。保留旧逐项模式的 32 MiB 和 256 KiB 限额。内核按 `kernel/UPSTREAM` 锁定 Apple 开源 XNU，运行 `bash upstream/kernel/kernel/assemble.sh /tmp/haotian-xnu` 后用 `CC=gcc python3 scripts/test-usercopy.py /tmp/haotian-xnu` 和 Clang 对照。只测代码语义，真机项目均待复测。
