# Twrt — 基于官方 OpenWrt 扩展的多设备固件项目

[![Twrt CI Checks](https://github.com/sadpig/Twrt/actions/workflows/ci.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/ci.yml)
[![Build & Release All Devices](https://github.com/sadpig/Twrt/actions/workflows/release-all.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/release-all.yml)
[![Upstream Watch](https://github.com/sadpig/Twrt/actions/workflows/upstream-watch.yml/badge.svg)](https://github.com/sadpig/Twrt/actions/workflows/upstream-watch.yml)

**Twrt** (`sadpig/Twrt`) 基于官方 **[OpenWrt (`https://github.com/openwrt/openwrt`)](https://github.com/openwrt/openwrt)** 进行模块化扩展，采用“**不维护官方源码分叉、以外挂扩展层动态注入**”的架构，统一支持多硬件平台：
- **上游基线**：官方 [OpenWrt](https://github.com/openwrt/openwrt)（源码构建分支 `openwrt-25.12` / Linux 6.12 LTS · 原生 `apk` 包管理；ARM64 RootFS & ImageBuilder 基线 `25.12.7`，统一由 `devices.json` 单点控制）。
- **扩展方式**：根目录 **`devices.json`** 注册全部支持设备，**`shared/`** 存放跨设备公共扩展层（PassWall 自愈、国内与外企直连规则库、多设备 `twrt-upgrade`、原版软件包同步 `twrt-pkg-upgrade`），**`devices/<id>/`** 隔离各硬件驱动与专属补丁。
- **同步发布**：每次代码或配置更新推送至 `main` 分支时，GitHub Actions（全套 Node 24 最新工作流）按 `devices.json` 自动同步编译并发布全部已启用设备的最新固件。

---

## 一、 当前支持设备

| 设备 ID | 适用硬件 | 架构 | 包管理 | 构建引擎 | 默认管理 IP | Release 标签规则 | 详细说明 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`r86s`** | R86S 软路由（N5105 + 双 10G `mlx4` + 双 2.5G `igc` + 1G `igb`） | `x86_64` | **`apk`** | `openwrt-source` (纯官方 OpenWrt 25.12 源码编译) | `192.168.11.1/24` (`root`/`root`) | `r86s-vYYYY.MM.DD` | [`devices/r86s/README.md`](devices/r86s/README.md) |
| **`cudy-tr3600`** | Cudy BE3600 / TR3600 v1 Wi-Fi 7 路由（MT7987B + MT7990 + 双 2.5G） | `aarch64_cortex-a53` | **`apk`** | `openwrt-source` (纯官方 OpenWrt 25.12 + 硬件修复补丁) | `10.10.8.1/24` (`root`/`root`) | `cudy-tr3600-vYYYY.MM.DD` | [`devices/cudy-tr3600/README.md`](devices/cudy-tr3600/README.md) |
| **`openf50`** | ZTE F50 / MU300 / U30 Air / V50 随身 Wi-Fi（Unisoc UMS9620） | `aarch64` | **`apk`** | `openf50-rootfs` (官方 OpenWrt 25.12.7 + 5.4/6.18/7.2 多内核 + Magisk) | `192.168.77.1` / `78.1` / `79.1` (`root`/`root`) | `openf50-vYYYY.MM.DD` (`Latest`) | [`devices/openf50/README.md`](devices/openf50/README.md) |

---

## 二、 仓库目录结构

```text
Twrt/
├── devices.json                     # ★ 全设备注册表（单一真相源：驱动本地脚本与 CI 全设备同步编译矩阵）
├── twrt.sh                          # ★ 统一管理入口（list / check / build / apply-live / fix-passwall / ota）
├── build.sh                         # 向后兼容入口（自动转发至 twrt.sh）
├── AGENTS.md                        # 开发维护与校验规范
│
├── shared/                          # ★ 全设备公共层（单一真相源，改一处全设备同步生效）
│   ├── passwall/                    #   PassWall 26.12 上游 6 文件缺陷自愈 + S90 开机服务 + 国内/外企直连基线
│   │   ├── twrt-passwall-fix
│   │   ├── twrt-passwall-fix.init
│   │   ├── passwall-defaults.sh
│   │   └── enterprise-direct.txt    #   外企与国内直连海外服务域名总表（Webex/Cisco/Zoom/M365/SAP 等，自动每日同步）
│   └── openwrt-common/              #   标准 OpenWrt 源码编译公共层（OpenWrt 25.12、FullCone、BBR+FQ、Nginx+Vantage、安全加固）
│       ├── settings.ini / .config / diy.sh
│       ├── patches/                 #   公共 OpenWrt 底层补丁
│       ├── overlay-src/             #   公共源码包补丁（如 netifd 掩码兜底）
│       └── files/                   #   通用注入文件（banner、99-twrt-security、twrt-upgrade、twrt-pkg-upgrade、PassWall 官方公钥）
│
├── devices/                         # ★ 所有设备统一目录（对称结构，按目录隔离硬件差异）
│   ├── r86s/                        #   设备 1：R86S (x86_64 驱动、-O2 优化、5 网口补丁、twrt-nic-tune)
│   ├── cudy-tr3600/                 #   设备 2：Cudy BE3600 / TR3600 v1 (MT7987B + MT7990 Wi-Fi 7 补丁与硬件流卸载调优)
│   ├── openf50/                     #   设备 3：ZTE F50 / U30 Air / V50（完整内核、rootfs、安装器与测试集）
│   ├── _template/                   #   ★ 源码全编译设备模板（需内核/FullCone 定制时复制即用）
│   └── _template-imagebuilder/      #   ★ ImageBuilder 极速装配模板（官方支持路由器 3 分钟出包）
│
├── scripts/                         # 模块化工具引擎
│   ├── build-openwrt-source.sh      #   标准 OpenWrt 源码编译通用引擎（支持 devices/<id>/ 任意设备）
│   ├── build-openwrt-imagebuilder.sh#   官方 OpenWrt 25.12 APK ImageBuilder 3 分钟极速构建引擎
│   ├── sync-upstream.sh             #   官方 OpenWrt / PassWall / Vantage / mu300-linux 上游追踪与缺陷检测
│   ├── bump-upstream.sh             #   单点校验并升级官方 OpenWrt 上游分支或小版本
│   └── check-repo.sh                #   全仓库结构、脚本语法与单元测试一键校验
│
└── .github/workflows/               # 精简清晰的全绿工作流
    ├── ci.yml                       #   每次 Push/PR 自动运行：注册表校验 + 全脚本语法检查 + OpenF50 全量单元测试
    ├── release-all.yml              #   ★ 全设备同步编译发布（支持 stable 正式版 & prerelease 跨版本灰度试编）
    ├── upstream-watch.yml           #   每周自动巡检官方 OpenWrt 新版本与 PassWall 缺陷修复雷达
    ├── openf50-magisk.yml           #   OpenF50 Release 发布后自动打包并挂载 Magisk 安装包
    └── openf50-pages.yml            #   手动部署 OpenF50 网页安装器到 GitHub Pages
```

---

## 三、 跨设备共享的核心能力

### 1. PassWall 26.12 上游缺陷全自动自愈（`shared/passwall/`）
所有支持设备在**构建期**、**首次开机**、**每次重启（`S90twrt-passwall-fix`，早于 PassWall `S99`）**及**在线推送**时自动生效，且即使通过 `opkg`/`apk` 升级 PassWall 也不会回退：
- **`util_xray.lua`**：禁止 `dns-direct-bootstrap` / `dns-remote-bootstrap` / `dns-in-bootstrap` 抢占 `dns.servers[1]` 并补齐 `skipFallback = true`，彻底消除 Xray DoH 被本地宽带 DNS 抢占导致的海外 DNS 污染。
- **`nftables.sh` & `iptables.sh`**：在 `PSW_OUTPUT_DNS` 放行 `$REMOTE_DNS:53`，并为链顶转发规则增加 `0xff` 标记防环，彻底修复 `tcp`/`udp` DNS 模式下的 `53 -> 11400` 无限自环。
- **`util_hysteria2.lua`**：自动为含 `pinSHA256` 证书指纹固定的自签节点启用 `insecure = true`（保留指纹校验），并修复 `disablePathMTUDiscovery` 字符串 `"0"` 误判。
- **`subscribe.lua`**：兼容机场订阅中的 `insecure=true/false` 布尔写法及 `allowInsecure` 大小写。
- **国内直连 + 海外全端口代理基线（`passwall-defaults.sh`）**：严格保留用户开关、节点与订阅；确保所有国内 IP 与国内网站（`chnroute` / `chnroute6` / `chnlist`）100% 直连宽带，海外全端口（`1:65535`）走加密 DoH + 代理，并每日 `04:30` 自动更新规则库。

### 2. 纯官方 OpenWrt 25.12 + APK 与 R86S 硬件性能调优（`shared/openwrt-common/` + `devices/r86s/`）
- **彻底去第三方大源耦合**：完全剥离 `kiddin9` / `dl.openwrt.ai` / `my-default-settings` / 旧 `opkg`，统一使用官方 OpenWrt (`https://github.com/openwrt/openwrt`, `openwrt-25.12`) + 原生 **`apk`** + 官方 PassWall / Vantage / DiskMan / PartExp，R86S 与 OpenF50 技术栈全面统一。
- **安全加固**：写入加密 `root` 默认密码哈希（`root`）；`ttyd` 仅绑定 `@lan`、Nginx 80/443 启用 `restrict_locally`、开启 `rebind_protection='1'`、默认关闭 UPnP。
- **R86S 性能调优**：独立启动服务 `S98twrt-nic-tune` + 热插拔钩子；内置 `kmod-sched` + `tc-tiny` 解锁 **BBR+FQ 原生 Pacing**；关闭 Intel `igc`/`igb` PCIe ASPM 与 EEE 根治 `eth2` 闪断掉速 100M；开启 `rx-udp-gro-forwarding`、Ring `4096`、1:1 MSI-X IRQ-XPS 绑核、CPU `powersave + balance_power` 温控与 Conntrack 宽松窗口校验。

---

## 四、 常用命令速查

```bash
# 1. 查看所有已注册的支持设备与在线全设备健康状态
./twrt.sh list
./twrt.sh status                                 # 一键巡检在线 R86S + OpenF50/U30 Air 状态

# 2. 追踪上游最新动态（官方 OpenWrt、PassWall 缺陷状态、Vantage、mu300-linux 与本仓 Release）
./twrt.sh sync-upstream

# 3. 本地一键校验（devices.json + 全脚本语法 + OpenF50 核心单测）
./twrt.sh check

# 4. 在线修复 PassWall、批量刷新外企直连规则、跟随官方原版升级 APK 软件包
./twrt.sh fix-passwall 192.168.11.1              # R86S (SSH)
./twrt.sh fix-passwall adb                       # ZTE F50 / U30 Air / V50 (USB ADB)
./twrt.sh update-rules all                       # 立即批量刷新所有在线设备的国内与外企直连规则库
./twrt.sh upgrade-pkgs all --check               # 检查双端哪些官方 APK 包 / PassWall / Vantage 可跟随原版升级
./twrt.sh upgrade-pkgs all                       # 一键安全升级所有用户态应用至官方原版最新（跳过内核保护包）

# 5. 全设备统一 OTA 升级与在线同步（内置 SHA-256 强校验、--dry-run 预演与 --backup 本地备份）
./twrt.sh apply-live 192.168.11.1                # R86S 在线同步加固、网卡调优与共享 PassWall 层
./twrt.sh ota all --check                        # 一次性检查所有在线设备是否有云端新版本
./twrt.sh ota r86s 192.168.11.1 --backup         # 导出配置到本地 backups/ 并刷入最新 R86S 固件
./twrt.sh ota openf50                            # 触发在线 F50/U30 Air 执行 openf50-update apply

# 6. 本地编译指定设备（Linux 环境）
./twrt.sh build r86s all                         # 源码编译或 ImageBuilder 极速装配（按 devices.json 引擎自动路由）
```

> 设备端直接升级命令：
> - **R86S / Cudy BE3600 / 新增标准设备**：`twrt-upgrade --check` / `twrt-upgrade`（整包固件 OTA，按 `/etc/twrt-device` 自动匹配 `<device_id>-v*` 与 SHA-256 校验）
> - **ZTE F50 / U30 Air / V50**：`openf50-update`（整包固件 OTA，自动拉取 `sadpig/Twrt` 最新 `openf50-v*` Release 并保留全部配置）
> - **全设备统一规范**：默认登录账号/密码均为 **`root` / `root`**，所有设备 Release 标签统一采用 **`<device_id>-vYYYY.MM.DD`**（灰度为 `-pre`）
> - **全端软件包与三大代理内核在线追平官方原版**：`twrt-pkg-upgrade --check` / `twrt-pkg-upgrade`（自动从官方 OpenWrt 25.12 & PassWall APK 源 + 官方 GitHub Release 升级用户态应用与 Xray/Sing-Box/Hysteria2，跳过内核保护包并自动运行 `twrt-passwall-fix`）

---

## 五、 如何新增一台支持设备（双引擎 3 步零侵入扩展）

根据硬件需求任选一种引擎，**均无需修改任何 CI 工作流或核心脚本**：
- **极速模式（推荐，约 3 分钟出包）**：官方 OpenWrt 25.12 已原生支持的路由器（NanoPi R6S/R4S、MT7986、N100 等）→ 复制 `devices/_template-imagebuilder/`，在 `devices.json` 注册 `"engine": "openwrt-imagebuilder"`。
- **全源码编译模式（约 2 小时，支持内核/FullCone 定制）**：→ 复制 `devices/_template/`，在 `devices.json` 注册 `"engine": "openwrt-source"`。

1. **复制对应模板**：`cp -r devices/_template-imagebuilder devices/<device_id>`（或 `devices/_template`）
2. **填写配置**：按需编辑 `devices/<device_id>/settings.ini` 及 `packages.txt` / `.config` / `files/`
3. **注册设备**：在根目录 `devices.json` 的 `devices` 数组中追加一条记录（`"release_prefix": "<device_id>-v"`, `"enabled": true`）

运行 `./twrt.sh check` 通过并推送至 `main` 后，`release-all.yml` 将在每次更新时自动将该设备与其他设备同步并行编译并发布独立 Release。

---

## 六、 官方 OpenWrt 大/小版本平滑演进流程

当 `./twrt.sh sync-upstream` 或每周 `upstream-watch.yml` 检测到官方 OpenWrt 发布新维护小版（如 `25.12.x`）或新一代大版本分支（如 `openwrt-26.xx`）时，可按标准 **灰度 → 实测 → 晋升** 流程零风险跨代升级：

1. **云端零侵入灰度试编（不改动 `main` 分支，不影响设备端正式 OTA）**：
   ```bash
   gh workflow run release-all.yml --repo sadpig/Twrt \
     -f device=all -f channel=prerelease \
     -f upstream_branch_override=openwrt-26.xx \
     -f upstream_rootfs_override=26.xx.0
   ```
2. **实机验证通过后单点升级仓库基线并晋升正式版**：
   ```bash
   ./twrt.sh bump-upstream --branch openwrt-26.xx --rootfs 26.xx.0 --apply
   ./twrt.sh check
   ./twrt.sh promote <prerelease_tag>
   ```
