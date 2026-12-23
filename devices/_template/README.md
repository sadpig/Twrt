# 新设备接入模板 (`devices/_template/`)

本目录用于基于官方 **[OpenWrt (`https://github.com/openwrt/openwrt`, `openwrt-25.12`)](https://github.com/openwrt/openwrt)** 快速扩展支持新的硬件设备（如 x86_64 软路由、Rockchip / NanoPi、MediaTek MT798x 等）。新设备会自动继承：
- **`shared/openwrt-common/`**：官方 OpenWrt `25.12` + 原生 `apk` 基线、FullCone NAT、BBR+FQ、Nginx+Vantage 中文、安全加固（默认 `root`/`root`）、`/etc/twrt-device` 多设备通用 `twrt-upgrade` 与 `twrt-pkg-upgrade`；
- **`shared/passwall/`**：PassWall 26.12 上游 6 文件缺陷自愈、S90 开机防回退服务与“国内 + 外企直连 / 海外全端口代理”分流基线。

## 3 步新增一台设备

1. **复制模板目录**：
   ```bash
   cp -r devices/_template devices/<device_id>
   ```
2. **填写设备配置**：
   - `settings.ini`：修改 `DEVICE_ID`、`TARGET_ARCH`、`TARGET_KCONFIG` 与默认 `LAN_IP`。
   - `.config`：填入该设备的 OpenWrt Target / Subtarget / Profile 及专属硬件驱动。
   - `diy.sh` / `patches/` / `files/`（按需）：放置设备专属脚本、补丁和系统覆盖文件（如网卡调优脚本、网口映射补丁等）。
3. **在根目录 `devices.json` 中注册设备**：
   在 `devices` 数组新增一条记录（设置 `"engine": "openwrt-source"`、`"release_prefix": "<device_id>-v"` 与 `"enabled": true`）。

完成后执行 `./twrt.sh check` 校验，推送至 `main` 分支后，GitHub Actions（`release-all.yml`）即会自动将该设备纳入**每次更新的同步编译与 Release 发布矩阵**，无需修改任何工作流文件。
