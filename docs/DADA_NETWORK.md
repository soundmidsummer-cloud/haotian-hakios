# 小米 15 Pro 无线和蜂窝联合验证

以 haotian 的 e889a39 为基线。参考 [小米 15 dada V97i](https://drive.google.com/file/d/1t5vUOPNpAHzflbBnh8gwPRzOg80c8Phz/view) 的 current/wifi/nw_sta.c、wmi.c 和 versions/dada-port97i/hakios_nx789j_modem.c。下载归档 SHA256 为 6ce70c41555937d01c8f8828f75af6bb34576187fcfe8c13753bd36f7f5d9533。保留 haotian 板级供电、PCIe、IPA 端点、固件选择和触摸配置。未导入 dada 的固件、校准数据、二进制文件或 CommCenter 桥接。参考项目的独立注册结果不能证明 iOS 数据连通。

## 从源码构建

执行仓库原有的 kernel 工作流。0093、0094 和 tools/mk-ath12k-haotian.sh 的站点及首扫补丁需一起构建。使用本分支相同提交的产物和自己已验证的身份、显示、根卷配置。不要复用旧内核。默认关闭两路无线。可用 bash scripts/pack-darwin26-boot.sh --print-radio-args 加下表的参数预览，正式打包时去掉 --print-radio-args。不要重复在 --extra-args 中指定同名开关。

|顺序|额外参数|真机通过条件|
|---|---|---|
|桌面| `--wifi-stage 0 --cellular off` |锁屏可见，滑动响应，桌面可打开应用|
|WLAN| `--wifi-stage 4 --cellular off` |en0 首扫、WPA2 关联、DHCP ACK、网关、DNS 和 HTTPS，关闭重开后可重连|
|独立注册| `--wifi-stage 0 --cellular register` |不启用 IPA，记录 SIM READY、NAS 注册、信号和持续在线状态|
|移动数据| `--wifi-stage 0 --cellular data` |可产生流量费用。验证 IPA 就绪、DPM 打开、WDA raw IP/QMAP、WDS 有效 IPv4、en1 DHCP 和实际 DNS/HTTPS 收发|
|共存| `--wifi-stage 4 --cellular data` |关闭 Wi-Fi 后新连接走蜂窝，重新开启后切回 Wi-Fi，检查路由、DNS、温度和重连|

只做 RAM 临时启动。不要刷写分区或修改 EFS/NV。异常发热或无线固件反复重启立即停止。画面卡住先排查桌面。日志删去身份、密钥、运营商标识及网络地址。移动数据模式使用已有 en1 路径，不含通话、短信、IMS 和 VoNR。外部回显与 DNS 探测仅在开启 modem_ipa_data_trace 时运行。

## 离线检查

- 在补丁已应用的环境执行 bash scripts/verify-build-gates.sh --static。内核 workbench/run.sh 覆盖 modem_sm8750_test wds、cell_driver_test、nas_test、wifi_sm8750_test、station_test、apple80211_test。
- 在 Linux 对生成目录执行 CC=gcc bash scripts/test-wifi-station.sh work/ath12k-build。模拟第一次扫描返回 -EAGAIN，等待 1.5 秒后仅重试一次。覆盖两种封装和重连。故障恢复最多执行两次固件重启，超时日志增加 HTC 端点和剩余 credits。
- 蜂窝测试模拟错误端点、过期响应、重复结果、截断应答、NO_EFFECT、WDS 服务撤销与重开、IPv4 和 DNS 更新。主机测试不覆盖真实射频、基带固件、运营商策略或实际路由。
