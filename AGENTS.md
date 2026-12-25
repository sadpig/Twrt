# AGENTS.md

## 项目定位

本仓库是 **Twrt** (`sadpig/Twrt`) —— 基于官方 **[OpenWrt (`https://github.com/openwrt/openwrt`)](https://github.com/openwrt/openwrt)** 进行模块化扩展的多设备固件项目。
项目不直接 fork 维护庞大的 OpenWrt 源码树，而是在构建期/装配期向官方 OpenWrt 动态注入 `shared/` 共享扩展层与 `devices/<id>/` 设备适配层；所有支持设备在根目录 **`devices.json`** 注册，每次更新推送至 `main` 时，`.github/workflows/release-all.yml` 会按 `devices.json` 同步编译并发布全部已启用设备。

## 目录与模块说明

- `devices.json`：全设备注册表（驱动 `./twrt.sh`、`scripts/check-repo.sh` 与 `.github/workflows/release-all.yml` 动态矩阵）。
- `twrt.sh` / `build.sh`：统一管理入口（`list` / `status` / `sync-upstream` / `bump-upstream` / `promote` / `check` / `build <device> [step]` / `apply-live` / `fix-passwall [IP|adb]` / `update-rules [all|IP|adb]` / `upgrade-pkgs [all|IP|adb] [--check]` / `upgrade-router` / `ota [all|r86s|openf50]`）；`build.sh` 为向后兼容薄包装。
- `scripts/`：
  - `scripts/build-openwrt-source.sh`：标准 OpenWrt 源码编译通用引擎（组合 `shared/openwrt-common/` + `shared/passwall/` + `devices/<id>/` + 可选 `TWRT_NACRE_BUNDLE`）。
  - `scripts/build-openwrt-imagebuilder.sh`：官方 OpenWrt 25.12 APK ImageBuilder 3 分钟极速构建引擎。
  - `scripts/prepare-nacre-openwrt.sh`：`sadpig/nacre` OpenWrt 客户端统一脱敏、去 `rust/host` 依赖与三引擎装配工具（CI 使用只读 Secret `NACRE_DEPLOY_KEY` 拉取，不将私有源码提交进 Twrt）。
  - `scripts/sync-upstream.sh` / `scripts/bump-upstream.sh`：官方 OpenWrt / PassWall / Vantage / mu300-linux 上游追踪与单点版本升版校验工具。
  - `scripts/check-repo.sh`：全仓库结构校验、Bash/POSIX sh 语法全检与 OpenF50 核心单元测试。
- `shared/`：
  - `shared/passwall/`：双端共享唯一真相源（`twrt-passwall-fix`、`twrt-passwall-fix.init`、`passwall-defaults.sh`）。
  - `shared/openwrt-common/`：标准 OpenWrt 25.12 源码编译公共层（`settings.ini`、`.config`、`diy.sh`、`patches/`、`overlay-src/`、`files/`）。
- `devices/`：
  - `devices/r86s/`：R86S (`x86_64`) 硬件驱动配置、`-O2` 优化、5 网口补丁与 `twrt-nic-tune` 网卡/IRQ 调优。
  - `devices/cudy-tr3600/`：Cudy BE3600 / TR3600 v1 (`aarch64_cortex-a53`, MT7987B + MT7990 Wi-Fi 7) 设备树补丁（含 LED/PWM0/RTL8221B EEE 修复）、PPE 硬件卸载与 `99-be3600-flowtable` / `be3600-optimize` 调优。
  - `devices/openf50/`：ZTE F50 / MU300 / U30 Air / V50 (`aarch64`) 完整内核、OpenWrt 25.12.7 rootfs（自动注入 `../../shared/passwall/`）、安装器与测试集。
  - `devices/_template/` 与 `devices/_template-imagebuilder/`：新增标准 OpenWrt 设备的即用模板目录（分别对应全源码编译与 3 分钟 ImageBuilder 极速装配）。
- `.github/workflows/`：`ci.yml`（全检与单测）、`release-all.yml`（每次更新同步编译全设备 + prerelease 灰度试编）、`upstream-watch.yml`（每周上游雷达）、`openf50-magisk.yml`（Magisk 包）、`openf50-pages.yml`（手动 Pages 部署）。

## 维护规范

- 任何脚本或配置改动后，**必须**运行 `./twrt.sh check`（即 `scripts/check-repo.sh`）并确保零报错通过。
- 新增标准 OpenWrt 设备时，应基于 `devices/_template/` 创建 `devices/<id>/` 并在 `devices.json` 注册，不要把设备特定脚本混入 `shared/`。
- 全设备统一基线：所有支持设备默认 `root` 密码统一为 `root`；所有设备 Release 标签统一遵循 **`<device_id>-vYYYY.MM.DD`** 规范（`r86s-v*`、`cudy-tr3600-v*`、`openf50-v*`）。
- 涉及在线设备（R86S `192.168.11.1`、OpenF50/U30 Air `192.168.77.1`/`78.1` 或 ADB）的操作，严禁在输出中打印 Wi-Fi 密钥、订阅链接或代理节点地址/UUID/密码等敏感凭据。
