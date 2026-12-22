# AGENTS.md

## 项目定位

本仓库是 **Twrt** 统一多设备路由器固件 Monorepo（`sadpig/Twrt`），同时维护两套设备并共享唯一一套 PassWall 修复与分流基线：
1. **R86S (`x86_64`)**：位于 `devices/` + `build.sh`，基于官方 OpenWrt `openwrt-25.12`（Linux 6.12 LTS）源码全编译，默认 LAN IP `192.168.11.1/24`（`root` / `root`），Release 标签格式 `r86s-vYYYY.MM.DD`（`make_latest: false`）。
2. **OpenF50 (`aarch64`)**：位于 `openf50/`（ZTE F50 / MU300 / U30 Air / V50），基于 OpenWrt `25.12.5` (`apk`) + Linux 5.4 / 6.18 / 7.2 内核 + Ubuntu + Magisk，Release 标签格式 `vYYYY.MM.DD`（`--latest`）。

## 关键文件说明

- `shared/passwall/`：**双设备共享唯一真相源**，修改此处即可同步生效于 R86S 与 OpenF50：
  - `twrt-passwall-fix`：PassWall 26.12 上游 DNS/防火墙/Hysteria2/订阅/`0_default_config` 缺陷幂等修补工具（带 `sh -n` / `lua loadfile` 语法回滚）。
  - `twrt-passwall-fix.init`：`START=90` 开机自愈服务（早于 PassWall `START=99`，防止 `opkg`/`apk` 升级回退）。
  - `passwall-defaults.sh`：国内直连 / 海外全端口 (`1:65535`) 代理 / 加密 DoH / 每日 `04:30` 规则更新基线脚本（严格保留用户开关、节点与订阅）。
- `build.sh`：R86S 构建、在线同步与双设备 PassWall 推送脚本（支持 `clone`、`prepare`、`menuconfig`、`compile`、`all`、`apply-live`、`fix-passwall`、`upgrade-router`、`ota`）。
- `devices/`：R86S (`x86_64`) 配置、补丁与独立系统脚本（`99-twrt-security`、`twrt-nic-tune`、`50-twrt-nic-tuning`、`twrt-upgrade`）。
- `openf50/`：OpenF50 完整构建与测试树；`openf50/openwrt/build-rootfs.sh` 自动挂载并执行 `../shared/passwall/`，`openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall` 负责开机/升级后收口。
- `.github/workflows/`：路径与标签完全隔离的 CI/CD 工作流（`build-twrt.yml` 与 `openf50-*.yml`）。

## 维护规范

- 所有脚本改动后必须通过语法检查：
  - `bash -n build.sh devices/common/diy.sh devices/x86_64/diy.sh`
  - `sh -n shared/passwall/twrt-passwall-fix shared/passwall/twrt-passwall-fix.init shared/passwall/passwall-defaults.sh devices/common/diy/package/base-files/files/etc/uci-defaults/99-twrt-security devices/common/diy/package/base-files/files/usr/sbin/twrt-nic-tune devices/common/diy/package/base-files/files/usr/sbin/twrt-upgrade devices/common/diy/package/base-files/files/etc/hotplug.d/net/50-twrt-nic-tuning openf50/openwrt/build-rootfs.sh openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall openf50/tools/make-release.sh`
- 修改 `openf50/` 或 `shared/passwall/` 后，应运行 OpenF50 相关单元测试验证无回归（如 `python3 -m unittest discover -s openf50/tests -p 'test_static.py'` 与 `node --test openf50/tests/web/logic.test.mjs`）。
- 涉及在线路由器（`192.168.11.1` / `192.168.77.1`）的操作，请勿在输出中打印 Wi-Fi 密钥、订阅链接或代理节点地址/UUID/密码等敏感凭据。
