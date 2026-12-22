# AGENTS.md

## 项目定位

本目录是 **Twrt** 定制路由器固件项目（目标设备：**R86S**，`x86_64` 架构，默认 LAN IP `192.168.11.1/24`，默认用户 `root` / 密码 `root`）。
基于官方上游 OpenWrt (`openwrt-25.12`) 源码构建，参考并保留了 Kwrt 的核心性能与实用插件特性（FullCone NAT、流量卸载、BBR+FQ、Nginx+LuCI、Vantage 主题、PassWall、DiskMan、PartExp 等），同时内置安全加固、R86S 硬件深度调优以及 PassWall 26.12 上游缺陷自愈与“国内直连 / 海外全端口代理”基线。

## 关键文件说明

- `build.sh`：核心构建、在线同步与刷机脚本（支持 `clone`、`prepare`、`menuconfig`、`compile`、`all`、`apply-live`、`upgrade-router`、`ota`）。
- `devices/common/`：Twrt 通用定制层，包含 `settings.ini`、`.config`、`diy.sh`、`patches/` 以及 `diy/package/base-files/files/` 下的独立系统脚本：
  - `etc/uci-defaults/99-twrt-security`：首次启动与 `apply-live` 安全加固、内核 sysctl 调优与 PassWall 分流基线脚本。
  - `usr/sbin/twrt-passwall-fix` 与 `etc/init.d/twrt-passwall-fix`：PassWall 26.12 上游 DNS/防火墙/Hysteria2/订阅缺陷的幂等修补与 `START=90` 开机自愈服务。
  - `usr/sbin/twrt-nic-tune` 与 `etc/hotplug.d/net/50-twrt-nic-tuning`：R86S 多队列网卡 ASPM/EEE/Ring/UDP GRO/BBR+FQ/1:1 IRQ-XPS 绑核与 CPU HWP 调优。
  - `usr/sbin/twrt-upgrade`：从 GitHub `sadpig/Twrt` Release 拉取最新 UEFI 固件的 OTA 升级工具。
- `devices/x86_64/`：R86S (`x86_64`) 硬件驱动配置、`-O2` 编译优化及 5 网口自动分配补丁（`eth0-eth3` 为 `br-lan`，`eth4` 为 `wan`）。
- `.github/workflows/build-twrt.yml`：GitHub Actions 云端编译与 Release 发布工作流（启用 `concurrency` 并发取消旧构建）。

## 维护规范

- 所有脚本改动后必须通过语法检查：
  - `bash -n build.sh devices/common/diy.sh devices/x86_64/diy.sh`
  - `sh -n devices/common/diy/package/base-files/files/etc/uci-defaults/99-twrt-security devices/common/diy/package/base-files/files/usr/sbin/twrt-passwall-fix devices/common/diy/package/base-files/files/usr/sbin/twrt-nic-tune devices/common/diy/package/base-files/files/usr/sbin/twrt-upgrade devices/common/diy/package/base-files/files/etc/init.d/twrt-passwall-fix devices/common/diy/package/base-files/files/etc/hotplug.d/net/50-twrt-nic-tuning`
- 涉及在线路由器（`192.168.11.1`）的操作，请勿在输出中打印 Wi-Fi 密钥、订阅链接或代理节点地址/UUID/密码等敏感凭据。
