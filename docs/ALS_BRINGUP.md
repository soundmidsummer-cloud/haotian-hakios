# ALS_BRINGUP — 自动亮度（环境光传感器）Phase B

> 证据：**A-05（审计）**。当前状态：**未实现**。
> 重要区分：`backlight=2` 已通过 MIPI DCS `0x51` 写 15..0x3fff（H-110/H-114）证明**手动/内核背光控制**可用；这不等于自动亮度。

## 已知
- 手动背光：`drivers/board/backlight.c`（DCS DSI 0x20090000、dispcc/gcc 时钟、`backlight=2`），真机已验证。
- 本仓库**没有任何 haotian 环境光传感器（ALS）代码/配置/证据**：`grep -i "ambient|als=|lux|light sensor"` 在文档、补丁、board.dts/soc.dtsi 均无命中；`board.dts` 无 ALS 节点；上游 `drivers/board/ssc.c`（传感器 hub）为通用代码，haotian 未配置 `sensors=`。
- 视频 A-01 未出现 ALS/lux 日志；boot-args 无 `sensors=`。

## 必须先做的只读定位（下次真机/ADB 可用时）
1. Android 侧（只读）：`dumpsys sensorservice` 找 ambient light / RGB sensor 型号、bus、地址；`/sys/bus/iio/devices`、`/sys/class/sensors/*`、`vendor` sensor 配置（`/vendor/etc/sensors/*.json` 或 `/persist/sensors`）；dmesg 中 ALS 驱动名。
2. FDT：`/sys/firmware/fdt` 中 `qcom,` 传感器节点（SSC/SEE/PMIC AMOLED/OLEDB/`qcom,spmi-adc` 等）、中断、供电。
3. 判断挂载点：SPMI PMIC ADC/AMOLED 通道、I2C、还是 SSC（ADSP/Sensor Core）QMI 服务。**不得猜测型号或套用他机节点**。
4. 确认硬件能力：屏幕下 ALS 是否只支持显示/背光控制、是否存在独立 ALS 芯片。

## 实现路线（定位后）
1. 驱动：按真实总线实现只读 lux 采样（`als_read`）；中断/轮询、电源、时钟。
2. IOKit 服务：注册环境光传感器 IOKit 服务/事件（`IOHIDEventCreateAmbientLightSensorEvent` 路径，参考上游/其他端口如何喂给 SpringBoard）。
3. iOS 接口：确认自动亮度设置调用链、`/var/mobile/Library/Preferences` 自动亮度开关、CoreBrightness/`backboardd` 消费接口。
4. 映射：lux → 背光曲线（与 `backlight.c` DCS 15..0x3fff 对接）、平滑/滞回/变化延迟、遮挡与强光响应。
5. 验收：遮挡/强光下亮度合理变化、多次明暗切换不闪烁、锁屏/解锁/息屏/重启正常。

## 验收判据
必须由真实传感器读数驱动屏幕亮度变化；不得用固定值或仅手动滑动代替。
