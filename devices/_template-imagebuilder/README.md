# ImageBuilder 极速构建模板 (`devices/_template-imagebuilder/`)

适合 **官方 OpenWrt 25.12 已原生支持、无需自编内核补丁** 的路由器（如 NanoPi R6S / R4S、MediaTek MT7986/Filogic、树莓派 4/5、普通 N100 x86_64 软路由等）。  
相比 `openwrt-source` 全源码编译（~2 小时），本模板直接基于官方 OpenWrt 25.12 APK ImageBuilder 装配，**约 3 分钟即可在云端编译并发布完整固件**，同时完整内置：
- **`shared/passwall/`**：官方最新 PassWall + 官方最新 Xray/Sing-Box/Hysteria2 + `S90twrt-passwall-fix` 自愈服务 + 国内与外企直连基线；
- **`shared/openwrt-common/files/`**：Twrt 安全加固（统一 `root`/`root`、Nginx+Vantage 中文、BBR+FQ、`/etc/twrt-device` 多设备 `twrt-upgrade` 与 `twrt-pkg-upgrade`）。

## 3 步极速接入

1. 复制模板：`cp -r devices/_template-imagebuilder devices/<device_id>`
2. 编辑 `devices/<device_id>/settings.ini`（填入官方 `OWRT_TARGET`、`OWRT_SUBTARGET`、`OWRT_PROFILE`、`PKG_ARCH`）及 `packages.txt`（追加该设备专有驱动或应用）。
3. 在根目录 `devices.json` 注册一条记录（`"engine": "openwrt-imagebuilder"`，`"pkg_manager": "apk"`，`"release_prefix": "<device_id>-v"`，`"enabled": true`）。

运行 `./twrt.sh check` 验证后推送至 `main`，`.github/workflows/release-all.yml` 将在每次更新时自动并行极速编包并发布独立 Release。
