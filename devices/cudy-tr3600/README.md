# Twrt Cudy BE3600 / TR3600 v1 (`aarch64_cortex-a53`)

本目录是 **Twrt** 基于官方 **[OpenWrt (`https://github.com/openwrt/openwrt`, `openwrt-25.12`)](https://github.com/openwrt/openwrt)** 面向 **Cudy BE3600 / TR3600 v1** Wi-Fi 7 路由器的设备扩展层。

## 硬件规格与核心修复

- **硬件平台**：MediaTek **MT7987B**（双核 Cortex-A53 2.0GHz）+ **MT7990AN** Wi-Fi 7（`mt7996e` + `kmod-mt7990-firmware`）+ **双 2.5G 网口**（`eth0` WAN / `eth1` LAN）+ **512MB DDR4** + **256MB SPI-NAND**（232MB UBI）+ USB-A 3.0 + PWM 温控风扇。
- **默认管理信息**：LAN IP **`192.168.76.1/24`**（与 R86S `192.168.11.1`、OpenF50 `192.168.77.1` 零网段冲突），主机名 `Twrt-BE3600`，用户名 `root`，默认密码 `root`。
- **硬件级补丁（`patches/001-add-cudy-tr3600-v1.patch`）**：
  - 整合官方 OpenWrt `openwrt-25.12` PR `#24596` 与 `#25860` 的生产实机硬件修正：
    - 修正生产版状态灯：**GPIO46 红灯**（启动/恢复/升级）、**GPIO48 白灯**（运行中）；
    - 修正温控风扇：**GPIO13 `PWM0`**（`&pwm_pins`）+ **GPIO6 3.3V 供电使能**；
    - 根治 **RTL8221B WAN 2.5G 口在 OpenWrt 25.12 下与 1G EEE 对端断流 Bug**（`eee-broken-100tx` / `eee-broken-1000t`）；
    - 对齐原厂 MAC 偏移（LAN `base+0` / WAN `base+1` / 2.4G `base+0` / 5G `base+0x10`）与 `wifi_devices.json` MT7990E 识别。
- **空间与无线专项优化**：
  - **彻底告别旧 Kwrt 92% overlay 爆满**：剥离全部第三方推广包、Ruby 与非便携路由必需的 NAS 重型插件，纯官方 APK 架构保留宽裕剩余空间。
  - **MediaTek PPE 硬件流卸载 + AP 快速转发表守卫**（`files/etc/hotplug.d/net/99-be3600-flowtable`）：Wi-Fi 7 改信道/DFS 重建 AP 接口 5 秒后自动检查并重载 `fw4`，确保 5G 无线流量永不跌回 CPU 慢速路径。
  - **内置 `be3600-optimize` 体检提速脚本**：默认预演不改配置，支持 `-y` 应用、Wi-Fi 干扰扫描与节点延迟体检。

## 刷机指南

1. **从原厂 Cudy 固件首次刷入**：
   - 先在 Cudy 原厂 Web 界面刷入官方中间过渡固件（[Cudy TR3600 下载中心](https://www.cudy.com/zh-cn/pages/download-center/tr3600-1-0)）；
   - 进入过渡固件后，上传本仓 Release 的 `*-cudy_tr3600-v1-squashfs-sysupgrade.bin`（**不要勾选保留配置**）。
2. **从旧版 Kwrt / OpenWrt 迁移至 Twrt（建议先备份）**：
   - 由于旧版 Kwrt 使用 `opkg` 且包含第三方魔改配置，建议先导出 PassWall 订阅/配置备份，然后上传 `*-cudy_tr3600-v1-squashfs-sysupgrade.bin` 并**不保留旧 Kwrt 系统配置**全新切入纯官方 APK 底座。
3. **后续日常升级**：
   - **整包固件 OTA**：路由器终端执行 `twrt-upgrade --check` / `twrt-upgrade`（自动匹配 `cudy-tr3600-v*` 与 SHA-256 校验）；
   - **应用与代理内核追平原版**：路由器终端执行 `twrt-pkg-upgrade`（或在 Mac 运行 `./twrt.sh upgrade-pkgs 192.168.76.1`）；
   - **无线与转发表体检调优**：路由器终端执行 `be3600-optimize`（预演）或 `be3600-optimize -y`（应用）。
