# Twrt

[![Twrt CI Checks](https://github.com/sadpig/Twrt/actions/workflows/ci.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/ci.yml)
[![Build & Release All Devices](https://github.com/sadpig/Twrt/actions/workflows/release-all.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/release-all.yml)
[![Upstream Watch](https://github.com/sadpig/Twrt/actions/workflows/upstream-watch.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/upstream-watch.yml)

**Twrt** (`sadpig/Twrt`) 是基于官方 **[OpenWrt (`openwrt/openwrt`)](https://github.com/openwrt/openwrt)** 进行模块化扩展的多设备固件项目。

项目不维护庞大的 OpenWrt 源码分叉，而是在构建期向官方 OpenWrt `openwrt-25.12` 动态注入共享扩展层（`shared/`）与设备适配层（`devices/<id>/`）。所有支持设备统一注册在根目录 **`devices.json`** 中，每次推送代码至 `main` 时，GitHub Actions 自动并行编译并发布全部已启用设备。

## 设计原则

- **纯官方基线**：全设备统一基于官方 OpenWrt `25.12`（源码分支 `openwrt-25.12` / Linux 6.12 LTS；ARM64 RootFS & ImageBuilder 基线 `25.12.7`）与原生 **`apk`** 包管理器，零第三方综合大源耦合。
- **全端统一规范**：所有设备默认登录账号密码统一为 **`root` / `root`**；所有设备 Release 标签统一遵循 **`<device_id>-vYYYY.MM.DD`**（灰度试编为 `-pre`）。
- **跟随原版升级**：系统软件包、官方原版 PassWall、Vantage 主题以及 Xray-core / Sing-Box / Hysteria2 三大代理内核，在构建期与设备在线运行期均可自动追平官方最新稳定版。
- **三引擎对称扩展**：同一套注册表同时驱动全源码编译（`openwrt-source`）、官方 3 分钟极速装配（`openwrt-imagebuilder`）与移动蜂窝多内核装配（`openf50-rootfs`）。

---

## 支持设备

| 设备 ID | 适用硬件 | 架构 | 包管理 | 构建引擎 | 默认管理 IP | 默认凭据 | Release 标签 | 设备文档 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`r86s`** | R86S 软路由（N5105 · 双 10G `mlx4` · 双 2.5G `igc` · 1G `igb`） | `x86_64` | `apk` | `openwrt-source` | `192.168.11.1/24` | `root` / `root` | `r86s-vYYYY.MM.DD` | [`devices/r86s`](devices/r86s/README.md) |
| **`cudy-tr3600`** | Cudy BE3600 / TR3600 v1 Wi-Fi 7（MT7987B · MT7990 · 双 2.5G） | `aarch64_cortex-a53` | `apk` | `openwrt-source` | `192.168.76.1/24` | `root` / `root` | `cudy-tr3600-vYYYY.MM.DD` | [`devices/cudy-tr3600`](devices/cudy-tr3600/README.md) |
| **`openf50`** | ZTE F50 / MU300 / U30 Air / V50（Unisoc UMS9620 · 5.4/6.18/7.2 内核） | `aarch64` | `apk` | `openf50-rootfs` | `192.168.77.1` / `78.1` / `79.1` | `root` / `root` | `openf50-vYYYY.MM.DD` (`Latest`) | [`devices/openf50`](devices/openf50/README.md) |

---

## 核心特性

### 1. 跨设备共享的 PassWall 自愈与分流基线（`shared/passwall/`）

所有设备在构建期、首次开机、每次启动（`S90twrt-passwall-fix`，早于 PassWall `S99`）以及在线更新软件后自动执行幂等守卫：

- **上游 6 文件缺陷自愈（`twrt-passwall-fix`）**：
  - `util_xray.lua`：禁止 bootstrap DNS 抢占 `dns.servers[1]` 并补齐 `skipFallback = true`，避免 DoH 被本地宽带 DNS 污染。
  - `nftables.sh` / `iptables.sh`：在 `PSW_OUTPUT_DNS` 放行 `$REMOTE_DNS:53` 并增加 `0xff` 标记防环，消除 `53 -> 11400` DNS 死循环。
  - `util_hysteria2.lua`：自动为含 `pinSHA256` 的自签节点启用 `insecure = true`（保留指纹校验），并修复 `disablePathMTUDiscovery` 字符串 `"0"` 误判。
  - `subscribe.lua`：兼容订阅参数中 `true`/`false` 布尔值与 `allowInsecure` 大小写。
  - `0_default_config`：预设海外全端口代理（`1:65535`）与每日 `04:30` 自动更新规则库。
- **国内 + 外企可直连服务自动直连（`passwall-defaults.sh` & `enterprise-direct.txt`）**：
  - 保留用户代理节点与订阅配置；国内 IP 与国内域名 100% 走宽带直连，海外全端口走加密 DoH + 代理。
  - 每日 `04:30` 自动批量拉取合并 `shared/passwall/enterprise-direct.txt` 与 `v2fly` Cisco/Webex/Zoom 规则，使 Webex（`webex.com` / `wbx2.com` / `ciscospark.com`）、Zoom、Microsoft 365、Apple、SAP、Oracle、Workday 等国内可直连的外企服务默认绕过代理，并将音视频会议核心域名加入 `@psw_white` 保障 UDP 媒体流直连。

### 2. 全端软件与代理内核跟随原版在线升级（`twrt-pkg-upgrade`）

- 所有标准 OpenWrt 固件内置 `openwrt-keyring`（官方 OpenWrt 25.12 签名公钥）与 `openwrt-passwall-build.pem`（SHA-256 指纹锁定），开箱即连官方 OpenWrt 25.12 + PassWall 25.12 稳定 APK 源。
- 设备端运行 `twrt-pkg-upgrade`（或电脑端运行 `./twrt.sh upgrade-pkgs all`）可一键同步：
  1. 官方 APK 源全部用户态软件包（自动跳过 `kmod-*`、`firewall4`、`base-files`、`wifi-scripts` 等内核/补丁保护包，绝不破坏内核 ABI 与设备定制补丁）；
  2. 官方 GitHub 最新版 `luci-app-passwall`（25.12+ APK）与 `luci-theme-vantage`（校验 `SHA256SUMS`）；
  3. 官方 GitHub 最新版三大代理内核：**Xray-core**（严格校验 `.dgst` SHA2-256）、**Sing-Box**（OpenWrt 原生 `musl` 静态包）、**Hysteria2**，均经 `version` 自检通过后原子替换，并自动触发 `twrt-passwall-fix` 与热重载。

### 3. 全端内置 Nacre v1 后量子隐匿代理客户端（`sadpig/nacre`）

- CI 通过只读 Deploy Key（`NACRE_DEPLOY_KEY`）在原生 `x86_64` 与 `aarch64` Runner 上自动静态编译 `sadpig/nacre`（纯 `musl` 零动态库依赖），由 `scripts/prepare-nacre-openwrt.sh` 统一装配至全部三设备固件（同时在 R86S / Cudy BE3600 Release 中附带独立 `.apk` 包）。
- 打包时自动执行隐私脱敏与共存保护（清空测试服务器 IP，默认 `enabled='0'` / `transparent_proxy='0'` / `dns_hijack='0'`），与 PassWall 100% 零冲突共存；在 LuCI **服务 → Nacre**（纯 JS 适配 Vantage 主题 + 完整简体中文翻译）导入节点即可启用，且 `/etc/config/nacre` 与 `/etc/nacre/` 已纳入 `sysupgrade` 永久保留清单。

### 4. 硬件专属深度调优

- **R86S (`devices/r86s/`)**：`-O2` 编译优化、5 网口默认拓扑（`eth0–3` LAN / `eth4` WAN）、`S98twrt-nic-tune`（关闭 Intel `igc`/`igb` PCIe ASPM 与 EEE 根治 `eth2` 闪断掉速、BBR+FQ 原生 Pacing、`rx-udp-gro-forwarding`、Ring `4096`、1:1 MSI-X IRQ-XPS 绑核、Intel HWP `powersave + balance_power` 温控）。
- **Cudy BE3600 / TR3600 v1 (`devices/cudy-tr3600/`)**：整合官方 OpenWrt 25.12 PR `#24596` / `#25860` 与生产实机硬件修正（512MB RAM / 232MB UBI、红/白状态灯 GPIO46/48、PWM0 风扇与 GPIO6 供电、RTL8221B WAN 口 EEE 断流修复、MT7990E 识别）；精简非必需重型组件彻底释放 overlay 空间；内置 MediaTek PPE 硬件流卸载、`99-be3600-flowtable` Wi-Fi 7 AP 快速转发表热插拔守卫与 `be3600-optimize` 体检工具。
- **OpenF50 (`devices/openf50/`)**：支持 ZTE F50 / MU300 / U30 Air / V50 的 5.4 / 6.18 / 7.2 三内核、OpenWrt 25.12.7 + LuCI 控制面板、Magisk 安装包、网页安装器与保留配置 OTA（`openf50-update`）。

---

## 仓库结构

```text
Twrt/
├── devices.json                          # 全设备注册表与上游 OpenWrt 单点版本控制
├── twrt.sh                               # 统一管理、巡检、升级与构建入口（build.sh 为兼容包装）
├── AGENTS.md                             # 项目维护与校验规范
│
├── shared/                               # 跨设备唯一真相源（改一处，全设备同步生效）
│   ├── passwall/                         #   PassWall 6 文件自愈、S90 服务、分流基线与外企直连域名表
│   └── openwrt-common/                   #   OpenWrt 25.12 公共编译配置、FullCone、安全加固、twrt-upgrade / twrt-pkg-upgrade
│
├── devices/                              # 设备隔离层（按硬件独立维护驱动、补丁与专属脚本）
│   ├── r86s/                             #   R86S (x86_64)
│   ├── cudy-tr3600/                      #   Cudy BE3600 / TR3600 v1 (aarch64_cortex-a53, Wi-Fi 7)
│   ├── openf50/                          #   ZTE F50 / MU300 / U30 Air / V50 (aarch64)
│   ├── _template/                        #   源码全编译新设备模板
│   └── _template-imagebuilder/           #   官方 25.12 APK ImageBuilder 3 分钟极速新设备模板
│
├── scripts/                              # 构建、校验与上游治理引擎
│   ├── build-openwrt-source.sh           #   OpenWrt 源码通用编译引擎（自动写入 /etc/twrt-device，支持内置 Nacre）
│   ├── build-openwrt-imagebuilder.sh     #   官方 OpenWrt APK ImageBuilder 极速装配引擎
│   ├── prepare-nacre-openwrt.sh          #   sadpig/nacre OpenWrt 客户端统一脱敏与三引擎装配工具
│   ├── sync-upstream.sh                  #   全栈上游雷达（OpenWrt / PassWall / SF 镜像差 / 主题 / Go / mu300-linux）
│   ├── bump-upstream.sh                  #   单点校验并升级 devices.json 上游版本
│   └── check-repo.sh                     #   5 道全仓质量门禁（注册表、公钥指纹、域名表、YAML、ShellCheck、139 项单测）
│
└── .github/workflows/                    # Node 24 原生 Actions + Node 26 LTS 测试工作流
    ├── ci.yml                            #   Push / PR 自动运行 5 道质量门禁与 Windows 安装器校验
    ├── release-all.yml                   #   全设备同步并行编译与发布（支持 stable 正式版 & prerelease 灰度试编）
    ├── upstream-watch.yml                #   每周一自动巡检上游版本与 PassWall 缺陷修复进度
    ├── openf50-magisk.yml                #   OpenF50 Release 发布后自动打包并挂载 Magisk 安装包
    └── openf50-pages.yml                 #   手动部署 OpenF50 网页安装器到 GitHub Pages
```

---

## 常用命令

### 电脑端统一入口（`./twrt.sh`）

```bash
# 1. 查看已注册设备与全部在线设备实时健康状态
./twrt.sh list
./twrt.sh status                                     # 同步巡检 R86S (192.168.11.1) + Cudy BE3600 (192.168.76.1) + OpenF50 (ADB)

# 2. 上游动态追踪与全仓库 5 道门禁校验
./twrt.sh sync-upstream                              # 全栈上游版本与 PassWall 上游缺陷检测
./twrt.sh check                                      # devices.json + 公钥指纹 + 域名表 + ShellCheck + 111 Python + 28 JS 单测

# 3. 日常在线运维（不重刷整包固件）
./twrt.sh fix-passwall 192.168.11.1                  # 向指定 OpenWrt 设备推送 PassWall 自愈与分流基线（或传入 adb）
./twrt.sh update-rules all                           # 立即批量刷新所有在线设备的国内与外企直连规则库
./twrt.sh upgrade-pkgs all --check                   # 预览可跟随官方原版升级的 APK 软件包、PassWall、Vantage 与三大代理内核
./twrt.sh upgrade-pkgs all                           # 一键安全追平官方原版最新（跳过内核保护包）

# 4. 全设备统一整包 OTA 升级（强制 SHA-256 校验，支持本地配置备份）
./twrt.sh apply-live 192.168.11.1                    # R86S 在线同步加固、网卡调优与共享工具层
./twrt.sh ota all --check                            # 检查所有在线设备云端最新 Release
./twrt.sh ota r86s 192.168.11.1 --backup             # 导出配置至 backups/ 并 OTA 升级 R86S
./twrt.sh ota cudy-tr3600 192.168.76.1 --backup         # 导出配置至 backups/ 并 OTA 升级 Cudy BE3600
./twrt.sh ota openf50                                # 触发在线 OpenF50 执行 openf50-update apply --yes

# 5. 本地编译指定设备（Linux 环境，按 devices.json 引擎自动路由）
./twrt.sh build r86s all
./twrt.sh build cudy-tr3600 all
```

### 设备端直接执行的内置命令

| 命令 | 适用设备 | 说明 |
| :--- | :--- | :--- |
| `twrt-upgrade [--check\|--dry-run\|--backup]` | R86S / Cudy BE3600 / 新增标准设备 | 按 `/etc/twrt-device` 自动匹配 `<device_id>-v*` Release，免 API 限流，强制校验 `sha256sums` 后保留配置升级 |
| `openf50-update [check\|apply]` | ZTE F50 / U30 Air / V50 | 拉取 `sadpig/Twrt` 最新 `openf50-v*` Release 并保留全部配置升级 |
| `twrt-pkg-upgrade [--check]` | 全设备（OpenWrt 25.12+ APK） | 在线安全同步官方 APK 用户态软件包、PassWall、Vantage 与 Xray/Sing-Box/Hysteria2，并自动运行自愈守卫 |
| `be3600-optimize [-y]` | Cudy BE3600 / TR3600 v1 | Wi-Fi 7 干扰扫描、信道调优、PPE 硬件转发表校验与代理节点 TCP 延迟体检（默认只读预演） |

---

## 新增一台支持设备

按硬件需求二选一，**无需修改任何 CI 工作流或核心构建脚本**：

- **极速模式（约 3 分钟出包）**：官方 OpenWrt 25.12 已原生支持、无需自编内核补丁的设备 → 复制 `devices/_template-imagebuilder/`，在 `devices.json` 注册 `"engine": "openwrt-imagebuilder"`。
- **全源码模式（支持 DTS 补丁、自定义内核与 FullCone NAT）**：→ 复制 `devices/_template/`，在 `devices.json` 注册 `"engine": "openwrt-source"`。

```bash
cp -r devices/_template-imagebuilder devices/<device_id>   # 或 devices/_template
# 1. 编辑 devices/<device_id>/settings.ini 及 packages.txt / .config / files/
# 2. 在 devices.json 注册设备（release_prefix 必须为 "<device_id>-v"）
./twrt.sh check
```

推送至 `main` 后，`release-all.yml` 即会自动将该设备纳入每次更新的同步编译矩阵并发布独立 Release。

---

## 官方 OpenWrt 跨版本平滑演进

当 `./twrt.sh sync-upstream` 或每周 `upstream-watch.yml` 检测到官方 OpenWrt 发布新维护小版（如 `25.12.x`）或新大版本分支（如 `openwrt-26.xx`）时，按 **灰度 → 实测 → 晋升** 流程零风险升级：

```bash
# 1. 云端零侵入灰度试编（不修改 main 分支，不影响线上设备正式 OTA）
gh workflow run release-all.yml --repo sadpig/Twrt \
  -f device=all -f channel=prerelease \
  -f upstream_branch_override=openwrt-26.xx \
  -f upstream_rootfs_override=26.xx.0

# 2. 实机验证通过后单点升级仓库基线，并将灰度版本晋升为正式 Release
./twrt.sh bump-upstream --branch openwrt-26.xx --rootfs 26.xx.0 --apply
./twrt.sh check
./twrt.sh promote <prerelease_tag>
```
