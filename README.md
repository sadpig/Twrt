# Twrt — R86S (`x86_64`) & OpenF50 (`aarch64`) 统一固件仓库

**Twrt** 现已整合为多设备单仓库（Monorepo），同时维护你的两套主力 OpenWrt 设备，并在 **`shared/passwall/`** 下共享唯一一份 **PassWall 26.12 上游缺陷自愈脚本与“国内直连 / 海外全端口代理”分流基线**，改一处同时惠及双端：

| 设备目标 | 目录位置 | 硬件与系统基线 | Release 标签与 OTA |
| :--- | :--- | :--- | :--- |
| **Twrt R86S** (`x86_64`) | `devices/` + `build.sh` | Intel N5105 + 双 10G (`mlx4`) + 双 2.5G (`igc`) + 1G (`igb`)，OpenWrt `25.12` 源码全编译 (`opkg`，Linux 6.12 LTS)，默认 `192.168.11.1/24`（`root`/`root`） | 标签 **`r86s-vYYYY.MM.DD`**（`make_latest: false`），通过 `twrt-upgrade` 或 `./build.sh ota` 按 `combined-efi.img.gz` 精确匹配升级 |
| **OpenF50** (`aarch64`) | `openf50/` | ZTE F50 / MU300 / U30 Air / V50（Unisoc UMS9620），OpenWrt `25.12.5` (`apk`) + Linux 5.4 / 6.18 / 7.2 内核 + Ubuntu + Magisk 安装器，默认 `192.168.77.1` / `78.1` / `79.1` | 标签 **`vYYYY.MM.DD`**（`--latest`），原生兼容 `openf50-update`、`install.sh`、`install.ps1` 与 Magisk / 网页安装器 |

---

## 一、 双设备共享层：`shared/passwall/`（单一真相源）

只需维护一份代码，自动接入 **R86S 编译期 (`devices/common/diy.sh`) + 首次启动 (`99-twrt-security`)** 与 **OpenF50 镜像构建期 (`openf50/openwrt/build-rootfs.sh`) + 首次启动/升级 (`92-openf50-passwall`)**：

1. **`twrt-passwall-fix`（PassWall 26.12 全量上游缺陷幂等自愈）**
   - **`util_xray.lua`**：为 `dns-direct-bootstrap`、`dns-remote-bootstrap`、`dns-in-bootstrap` 全部补齐 `skipFallback = true` 并禁止插到 `dns.servers[1]`，彻底根治 Xray DoH 被本地宽带 DNS 抢占导致的海外 DNS 污染。
   - **`nftables.sh` / `iptables.sh`**：在 `PSW_OUTPUT_DNS` 中补充 `$REMOTE_DNS:53` 放行，并为链顶转发规则增加 `0xff` 标记防环保护，彻底根治 `tcp`/`udp` DNS 模式下的 `53 -> 11400` 无限自环打爆 `dnsmasq_default`。
   - **`util_hysteria2.lua`**：为带 `pinSHA256` 证书指纹固定的自签节点自动启用 `tls.insecure = true`（对齐 `util_sing-box.lua` 逻辑且保留指纹校验），并修复 `disablePathMTUDiscovery` 字符串 `"0"` 误判。
   - **`subscribe.lua`**：统一兼容机场订阅中的 `insecure=true/false` 布尔写法与 `allowInsecure` 大小写。
   - **`0_default_config`**：预设海外全端口代理（`1:65535`）与每日 `04:30` 规则更新。
   - 具备原子替换与 `sh -n` / `lua loadfile` 语法校验回滚机制。
2. **`twrt-passwall-fix.init`（开机自愈服务 `START=90`）**
   - 早于 PassWall（`START=99`）执行，即使日后通过 `opkg`（R86S）或 `apk`（OpenF50）升级 PassWall 插件，重启后仍自动防回退。
3. **`passwall-defaults.sh`（国内直连 / 海外全端口代理基线）**
   - 严格保留用户当前的开关、节点与订阅；收口 `chn_list='direct'`、`tcp_proxy_mode='proxy'`、`udp_proxy_mode='proxy'`、`chinadns_ng_default_tag='none'`（ChinaDNS-NG 智能分流）、`tcp_redir_ports='1:65535'`、`udp_redir_ports='1:65535'`、双栈/WebRTC 防漏与每日 `04:30` 自动更新 `chnroute` / `chnroute6` / `chnlist` / `gfwlist`，实现 **国内 IP 与国内网站 100% 直连，海外全端口走代理**。

---

## 二、 R86S (`devices/`) 专属优化与加固总览

| 模块 | 核心优化与安全加固 |
| :--- | :--- |
| **网卡与内核转发** | 独立脚本 `/usr/sbin/twrt-nic-tune` + 热插拔钩子 `50-twrt-nic-tuning`：关闭 Intel `igc`/`igb` PCIe ASPM L0s/L1、EEE 与 WoL（根治 `eth2` 闪断降速 100M）；全网口开启 `rx-udp-gro-forwarding`、Ring `4096`、`txqueuelen` (`4096`/`2048`)；内置 `kmod-sched` + `tc-tiny` 解锁 **BBR+FQ 原生 Pacing**；1:1 绑定多队列 MSI-X IRQ 与 TX XPS 至 CPU 0–3；开启 `nf_conntrack_tcp_be_liberal=1` + `tcp_no_window_check=1` 消除 `INVALID` 误丢包 |
| **系统安全与精简** | 写入加密默认 `root` 密码哈希（`root`）；剔除 `fastnet` / `linkease-app-entry` / `haproxy` / `kulicloud` / `istorex` 等冗余推广包并禁用后台静默升级；`ttyd` 仅绑定 `@lan`、Nginx 80/443 开启 `restrict_locally`、开启 `rebind_protection='1'`、默认关闭 UPnP；`hold` 锁定核心系统包并修补 `package-manager.js` |

---

## 三、 仓库目录结构

```text
.
├── build.sh                                              # R86S 构建/OTA + 双设备在线 PassWall 同步工具
├── AGENTS.md                                             # 项目架构与维护校验规范
├── shared/
│   └── passwall/                                         # ★ R86S 与 OpenF50 共享唯一 PassWall 修复与分流基线层
│       ├── twrt-passwall-fix
│       ├── twrt-passwall-fix.init
│       └── passwall-defaults.sh
├── devices/                                              # R86S (x86_64) OpenWrt 25.12 源码构建层
│   ├── common/                                           #   公共配置、diy.sh、底层补丁与 R86S 系统脚本 (twrt-nic-tune / twrt-upgrade / 99-twrt-security)
│   └── x86_64/                                           #   R86S 驱动配置、-O2 优化与 5 网口自动分配补丁
├── openf50/                                              # ZTE F50 / MU300 / U30 Air / V50 (aarch64) 完整构建层
│   ├── openwrt/                                          #   OpenWrt 25.12.5 rootfs 构建器（自动注入 shared/passwall/）与 luci-app-openf50
│   ├── kernel/  upstream/  boot/  rootfs/  android/      #   5.4/6.18/7.2 内核、启动镜像、Ubuntu 与 Magisk 打包
│   ├── tools/   tests/     site/   docs/   wiki/         #   发布审计、跨 Shell 自动化测试与网页安装器
│   └── install.sh / install.ps1 / uninstall.sh           #   一键安装与卸载脚本（默认指向 sadpig/Twrt）
└── .github/workflows/                                    # 路径隔离的统一 CI/CD 工作流
    ├── build-twrt.yml                                    #   R86S 编译与 r86s-v* 发布
    ├── openf50-release.yml                               #   OpenF50 全量构建与 v* 发布
    ├── openf50-magisk.yml                                #   OpenF50 Magisk 安装包（仅响应 v* Release）
    ├── openf50-tests.yml                                 #   shared/passwall + OpenF50 自动化测试
    ├── openf50-installer.yml / openf50-mainline.yml / openf50-pages.yml
```

---

## 四、 常用命令速查

### 1. 一键在线修复任意设备上的 PassWall（R86S & OpenF50 通用）

```bash
./build.sh fix-passwall 192.168.11.1   # 仅同步共享 PassWall 修复与国内直连基线至 R86S
./build.sh fix-passwall 192.168.77.1   # 仅同步共享 PassWall 修复与国内直连基线至在线 ZTE F50
```

### 2. R86S 完整在线同步与 OTA 固件升级

```bash
./build.sh apply-live 192.168.11.1     # 同步 Twrt 全量安全加固、网卡调优与共享 PassWall 修复
./build.sh ota 192.168.11.1            # 从 sadpig/Twrt 拉取最新 r86s-v* UEFI 固件并保留配置升级
```

在 R86S 终端内也可直接执行：`twrt-upgrade --check` / `twrt-upgrade`、`twrt-passwall-fix`、`twrt-nic-tune`。

### 3. OpenF50 安装、升级与本地测试

* 设备安装 / 升级：进入 `openf50/` 执行 `./install.sh --check` / `./install.sh`；设备端执行 `openf50-update`（自动从 `sadpig/Twrt` 的 `v*` Release 拉取最新镜像，已内置 `shared/passwall/` 修复与 `S90twrt-passwall-fix` 自愈）。
* 详细 OpenF50 硬件与刷机说明见 [`openf50/README.md`](openf50/README.md)。
