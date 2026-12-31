# haotian GNSS 接收器追踪

2026-12-29 用户提供的两次 e20a2f2 摘要中，082834 为 interrupted，无可判读的接收器记录。082849 的事务 1、2、3、4、6 分别为 XTRA 有效期、来源、注册、模式、停止，均收到成功响应。模式指示为 0。事务 5 的 START 本地发送成功，记录两条失败响应 46 和 3，无法选定唯一错误码。唯一位置报告会话状态 7、无有效定位。没看到引擎 ON/OFF，停止 ACK 不证明引擎状态。gpsd 未运行，系统定位 PENDING_DEVICE_TEST。

[LOC v02 头文件 L420–422](https://github.com/xdtianyu/android-4.2_r1/blob/bbf7345911f49df00a4d95964fac0d644afc7151/hardware/qcom/gps/loc_api/loc_api_v02/location_service_v02.h#L420-L422) 将会话状态 7 定义为 ENGINE_LOCKED，6 为 PHONE_OFFLINE。只对 LOC_POSITION_REPORT 的会话状态字段使用这个枚举。不能按状态 7 确定加锁方、持久性或锁类型。头文件 L2992–2996、L3052–3091、L5776–5778 定义锁类型、空请求及独立指示。

kernel-0185 仅在 gnss_probe=1、gnss_qmi_diag=1、gnss_lock_read=1 且 gnss_live 未启用时，在首次注册事件前附加一次空载 GET_ENGINE_LOCK (0x003b)。不等待该应答，不修改策略，不发 SET。仅在查询应答成功且独立指示状态为 0 时解析类型。1 无锁，2 移动端发起，3 网络发起（MT），4 全部。缺失、异常或不支持均为 unknown。查询是瞬时快照，不能外推整段会话。删除新参数即可恢复旧行为。

测试前可在原厂 Android 正常开定位，允许可信应用在使用期间精确定位，在户外确认 GNSS 卫星参与定位。保持开关打开，退出应用，正常重启至 bootloader。此步骤仅建立参照，无法保证策略跨重启保留。若 Android 也不能取得卫星定位，先记录该结果，勿写入基带配置。用新工具做一次受看护的临时测试，结束或异常时手动重启。只分享经检查的摘要，不上传坐标、系统日志或固件。

若锁类型 2 或 4 并伴随状态 7，需追踪正常定位授权及基带策略同步。若类型 1 或 3 仍有状态 7，检查策略时序与其他限制。若收到有效卫星位置还需另验 23G90 gpsd 接口，禁止把接收器成功直接计为系统定位成功。

应用全部补丁后执行 python3 scripts/test-gnss-qmi.py 和 python3 scripts/test-gps-probe.py。前者以 GCC、Clang 编译实际 LOC 客户端并校验消息序列，后者复现错误冲突和指示缺失。

## 085549 对照与 Android 采样

32847ff 的 085549 摘要中，事务 3 的 GET_ENGINE_LOCK 收到 ACK，observations 中没有 engine_lock。kernel-0185 的 loc_receive 只在通过帧长、TLV 长度、唯一状态字段等检查后打印指示。没有记录无法区分未收到指示、输入被丢弃和日志未被捕获。锁类型保持 unknown。事务 6 的 START 再次有两种失败码 46 和 3。单次位置报告状态仍为 7，0 次有效定位。事务 2 的 XTRA 来源查询新增错误 1 和 3。082849 同一请求成功但定位仍失败，无法用该错误单独解释两次失败。72 小时为返回的有效期长度，不能推出剩余时长。

无需重复同样的临时启动。在原厂 Android 上开启定位，确认可信 GNSS 应用具有使用期间精确定位权限。电脑连接一台已授权 USB 调试的 haotian，先在户外打开该应用，开始实时卫星定位并保持前台，再运行 `python -X utf8 gps_android.py --adb`。工具仅在手机端筛选 GNSS_KPI，比较同一统计周期的两次计数，分享文件仅含结果类别和计数差等固定字段。不会修改设置或主动请求定位。系统未开放统计、计数重置、无增量均不能证明硬件故障。

Android 15 [GnssLocationProvider.java L1388–1396](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssLocationProvider.java#1388) 在运行中且有经纬度和精度时记录精度样本。[GnssMetrics.java L324–387](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssMetrics.java#324) 给出计数格式。只有精度样本和参与定位的卫星状态计数同时增长才标记 android-gnss-evidence。used 是事件计数，不能作为独立卫星数量。不能由 Android 统计推断临时系统的具体锁策略，或证明 gpsd 正常。

## 090651 Android 对照

用户提供的 schema 1 摘要在 90 秒窗口中 reports、accuracy、sv、used 的增量分别是 0、0、45、0。依据 [AOSP GnssMetrics.java L200–223](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssMetrics.java#200)，sv 累加具有载频信息的卫星状态条目，同一卫星可以多次计入。未观察到参与定位条目或位置报告增量。旧版缺少运行状态及信号样本，无法断定 Android 在整个窗口中持续请求定位，也无法由这些数据判断硬件故障或基带锁类型。

schema 2 每隔 10 秒读一次，最多 19 个快照，另计 ADB 耗时。连续四个起始快照均 inactive 且所有已知计数不变时提前退出。精度样本与参与定位条目均增长时也提前结束。samples 记录 [GnssLocationProvider.java L1656–1664](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssLocationProvider.java#1656) 输出的运行状态，不能证明两个采样点之间一直运行。未知格式保留 unknown。可选 cn0 为 [GnssMetrics.java L162–188](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssMetrics.java#162) 最强四个条目的载噪比均大于零时新增的样本数，不表示信号强度值。ttff 为首次定位计数增量，不表示秒数。厂商实现可能不同。仅分享新摘要即可。

## Android 对照 091304 与 091647

091304 四次采样均为 inactive，约 30 秒后工具提前结束。091647 前七次采样为 started，从第八次到第十九次均为 inactive。用户提供的逐次输出显示第八次开始 sv=3040、cn0=64，随后无增长。两轮 reports、accuracy、used、ttff 增量均为零。不能把 19 个采样点当成 180 秒连续搜星，不能将 64 当作 dB-Hz。没有证据说明 Android 返回了 Hakios 的会话状态 7。

[AOSP Android 15 GnssLocationProvider.java L1287–1296](https://android.googlesource.com/platform/frameworks/base/+/android-15.0.0_r1/services/core/java/com/android/server/location/gnss/GnssLocationProvider.java#1287) 在不支持硬件调度且请求间隔至少 60000 ms 时才设置该处的无定位超时。缺少能力和实际请求间隔，不能把这次停机归因于该定时器。

### 主动前台对照

scripts/android-gnss/Probe.java 通过 Android LocationManager.GPS_PROVIDER 以 1000 ms 请求间隔和 0 m 最小距离运行。间隔是请求值，实际由系统调度。必须由用户在前台点击并授予精确位置权限。只申请粗略和精确定位，不申请网络或后台定位。系统向进程提供位置对象，程序只读取提供者、模拟标记及时间戳，不读取经纬度，不写文件。屏幕保持唤醒，离开前台、关闭定位、配对完成或 180 秒到时均移除监听器。测试结束后可直接卸载。

运行时请在室外开阔区域保持应用前台，勿与其他导航应用同时运行。只需报告屏幕上的结论与计数。Window.java 排除模拟、重复、窗口前、未来及超过 5 秒的位置，在接受的 GPS 位置时间戳和使用卫星的状态回调相距不超过 5 秒时记为配对。该 5 秒为观测容差，不证明属于同一解算历元。阈值在 WindowTest.java 中覆盖。回调启动和停止通知为实际收到的事件，缺少启动通知不必然等于引擎未运行。未配对不等于天线损坏。配对成功也仅支持原厂 Android 路径可用，Hakios 的引擎锁类型、gpsd ABI 和端到端定位仍待验证。

使用 Android 12 或更新系统。Linux 上设定 ANDROID_HOME，安装 SDK Platform 35、Build Tools 35.0.0、JDK 17 或 21、zip 和 OpenSSL，运行以下命令。可选 ECJ_JAR 指向本地 Eclipse ECJ 3.39.0。测试签名密钥每次临时生成并清理，自建版本须先移除另一签名的同包名测试应用。

```sh
bash scripts/android-gnss/build.sh /tmp/haotian-gnss-control.apk
adb install /tmp/haotian-gnss-control.apk
adb shell am start -n org.haotian.gnsscontrol/.Probe
# 测试结束后移除
adb uninstall org.haotian.gnsscontrol
```

<a id="android-control"></a>
## 原厂前台对照通过，停止重复 Android 采样

用户提供的 Haotian GNSS 01 结果照片（ca801b0 工具）显示用时 13 秒、启动 / 停止通知 1 / 0、卫星状态回调 11 次、正载噪比条目峰值 12、参与定位条目峰值 7、新鲜 GPS 位置 3、忽略 0、首个新位置 270 ms、5 秒内配对成功。仅记录读数，不归档原图。

[Window.java](../scripts/android-gnss/Window.java#L23-L36) 对位置时间戳与应用开始时间作差。270 ms 不代表冷启动 TTFF，13 秒是 [Probe.java](../scripts/android-gnss/Probe.java#L115-L140) 最终渲染时的整秒计时。配对发生在某次有效位置与一次有卫星参与的状态回调之间，未必是第一个位置。峰值为条目数。应用在移除监听后显示结果，停止通知为零不能说明硬件未关机。

与 082849、085549 两份接收器摘要对照，原厂系统具备 GPS 定位能力。Hakios 的 START 本地提交成功，但每份记录的两条 START 响应均为 result=1，错误码分别为 46 和 3。脚本 schema 5 的 session_summary 仅总结可见响应，保留 transactions 的 ambiguous 及全部错误码。085549 的锁查询为 ack-without-observed-indication，不能据此选择或更改锁策略。

32847ff 应用补丁后的 drivers/board/loc.c:419–455 在同一调用内连续提交读锁、注册、模式和 START，running 只跟随本地发送返回值。085549 的发送记录也早于相应 ACK。不能由此判定时序为根因。后续应对照注册与模式完成后再发 START 的顺序，保留发送、响应、指示三类独立证据，确认锁指示在哪一层缺失。禁止凭 Android 配对成功推断 Hakios 获得定位授权。23G90 的 gpsd 接口版本断言仍需独立验证。原厂对照不改变 Hakios 的 PENDING_DEVICE_TEST。
