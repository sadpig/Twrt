# Twrt (R86S 定制版 OpenWrt 固件项目)

**Twrt** 是基于官方上游 [OpenWrt `openwrt-25.12`](https://github.com/openwrt/openwrt)（Linux 6.12 LTS 内核）构建的轻量、高性能、安全加固型定制路由器固件，吸收了 **Kwrt** 的核心网络加速与实用功能，同时彻底剔除了冗余推广组件，完成了 R86S 硬件深度调优，并内置了 **PassWall 26.12 全链路缺陷自愈与“国内直连 / 海外全端口代理”标准分流基线**。

---

## 一、 核心特性

1. **品牌与基础网络预设**
   - **发行版标识**：`Twrt 25.12`
   - **默认管理地址**：`192.168.11.1/24`（用户名：`root`，默认密码：`root`，主机名：`Twrt`，本地域名：`twrt.lan` / `pw`）
   - **R86S 网口自动拓扑**：`eth0`、`eth1`（2× 2.5G `igc`）+ `eth2`（1× 1G `igb`）+ `eth3`（10G SFP+ `mlx4`）默认桥接为 `br-lan`，`eth4`（10G SFP+ `mlx4`）默认作为 `wan` / `wan6`

2. **R86S 硬件驱动与内核转发调优**
   - **编译与拥塞控制**：`-O2` 性能优化 + Zlib 速度优化、**FullCone NAT**（`kmod-nft-fullcone`）、软件流量卸载（`kmod-nft-offload`）、**BBR + FQ 原生 Pacing**（`kmod-tcp-bbr` + `kmod-sched` + `tc-tiny`）、ZRAM 内存压缩（`zram-swap`）
   - **有线与无线驱动**：Intel `igc` / `igb` / `e1000e` / `ixgbe`、Mellanox `mlx4` / `mlx5`、Realtek `r8125` / `r8126` / `r8168`、Intel AX200 / AX201 / AX210 (`iwlwifi`，默认 CN 功率表)
   - **存储与平台支持**：eMMC / NVMe / F2FS / EXT4 / BTRFS / NTFS3 (UTF-8) / exFAT、Intel 微码、`i915` 核显固件、CPU 调频与温控监控 (`cpupower` / `lm-sensors` / `luci-app-fan`)

3. **精选 Web 与核心组件**
   - **Web 与主题**：`luci-nginx`（Nginx + SSL + uWSGI）+ `luci-theme-vantage` / `luci-app-vantage` 现代控制台主题
   - **核心应用**：`luci-app-passwall`（`xray-core` + `sing-box` + `hysteria` + `chinadns-ng` + Nftables 透明代理）、`luci-app-diskman`、`luci-app-partexp`、`luci-app-samba4`、`luci-app-ttyd`、`luci-app-wizard`、`luci-app-sysctl`

4. **PassWall 开箱即用最佳分流基线**
   - **国内 100% 直连**：`chn_list='direct'` + `chinadns_ng_default_tag='none'`（智能匹配），`chnlist` 国内域名走本地宽带 DNS 并将解析 IP 写入 `@psw_chn`，国内纯 IP 与 CIDR 网段（`chnroute` / `chnroute6`）在 `PSW_NAT` / `PSW_MANGLE` 前端直接 `return` 放行，不经代理。
   - **海外全端口走代理**：`tcp_proxy_mode='proxy'`、`udp_proxy_mode='proxy'`、`tcp_redir_ports='1:65535'`、`udp_redir_ports='1:65535'`（国内流量已前置放行，海外自定义端口无遗漏走代理）；默认禁用海外 AAAA 并开启双栈防漏与 WebRTC 防漏。
   - **加密 DoH 与每日规则自更新**：默认使用加密 DoH（`https://1.1.1.1/dns-query`）防污染解析，每日 `04:30` 自动更新 `chnroute` / `chnroute6` / `chnlist` / `gfwlist`。

---

## 二、 相比原版 Kwrt 的修复、加固与调优总览

| 问题项 | 原版 Kwrt / 上游状态 | Twrt 修复与固化方案 |
| :--- | :--- | :--- |
| **PassWall 26.12 上游 5 文件多处缺陷** | ① `util_xray.lua` 将 `dns-direct-bootstrap` / `dns-remote-bootstrap` / `dns-in-bootstrap` 错插到 `servers[1]` 且缺 `skipFallback`，导致 DoH 被本地 DNS 抢占污染；② `nftables.sh` / `iptables.sh` 的 `PSW_OUTPUT_DNS` 漏放行 `REMOTE_DNS:53`（且链顶转发漏判 `0xff` 标记），致 `tcp/udp` DNS 死循环打爆 `dnsmasq_default`；③ `util_hysteria2.lua` 含 `pinSHA256` 自签节点漏设 `insecure=true` 且 MTU 误判 `"0"`；④ `subscribe.lua` 漏识别 `insecure=true/false` 布尔写法 | 独立幂等自愈脚本 `/usr/sbin/twrt-passwall-fix`（原子覆盖 + `sh -n` / `lua loadfile` 语法校验回滚）+ 开机服务 `/etc/init.d/twrt-passwall-fix`（`START=90`，早于 PassWall `START=99`）；覆盖编译期 (`diy.sh`)、首次启动 (`99-twrt-security`)、每次开机与 `apply-live`，`opkg` 升级 PassWall 也不会回退 |
| **PassWall 默认分流与规则老化** | 默认仅代理 16 个常见 TCP 端口，海外非标端口直连漏出；缺少定时规则更新导致国内新 IP 段失效 | `0_default_config` 与 `99-twrt-security` 固化国内直连 + 海外 `1:65535` 全端口代理 + 每日 `04:30` 自动更新国内 IP/域名库 |
| **`eth2`（Intel I211 `igb`）闪断与降速 100M** | PCIe ASPM L1 + 链路震荡触发 `igb: exceed max 2 second`，反复掉线并降至 100Mb/s | 独立脚本 `/usr/sbin/twrt-nic-tune` + 热插拔钩子 `50-twrt-nic-tuning` 持久化关闭 Intel 网卡 PCIe ASPM L0s/L1、EEE 与 WoL |
| **多队列网卡 IRQ 与 XPS 错位** | `eth1`/`mlx4` MSI-X 中断核心与 TX XPS 队列错位，转发存在跨核缓存抖动 | `twrt-nic-tune` 将多队列网卡 MSI-X 中断 1:1 绑核至 CPU 0–3，并关闭冗余软件 RPS 释放硬件 4 队列 RSS |
| **BBR+FQ 队列、UDP GRO 与 Conntrack 丢包** | 缺 `sch_fq`；全网口 `rx-udp-gro-forwarding=off`、`txqueuelen=1000`；Conntrack 严格窗口校验误丢 `INVALID` 包 | 内置 `kmod-sched` + `tc-tiny` 解锁 **BBR+FQ 原生 Pacing**；开启 `rx-udp-gro-forwarding`、Ring `4096`、`txqueuelen` (`4096`/`2048`)、中断聚合 `16us`；开启 `nf_conntrack_tcp_be_liberal=1` + `tcp_no_window_check=1` |
| **R86S 待机高温与 LAN 掩码缺失** | 满频 HWP 致待机 63°C；`network.lan.ipaddr` 缺 `/24` 掩码 | CPU HWP 设为 `balance_power`；规范 `192.168.11.1/24` 与 `netifd` 掩码兜底补丁；诊断默认域名改为国内可达地址 |
| **`root` 空密码与冗余推广组件** | `/etc/shadow` 空密码裸奔；后台每天 `04:49` 静默升级复活 `fastnet` / `linkease-app-entry` / `haproxy` / `istorex` 等风险或推广包 | 写入加密默认密码哈希（`root`）；禁用后台静默升级并从编译源和在线环境彻底清理推广与孤立包；`hold` 锁定 `base-files`/`my-default-settings`/`firewall4` 并修补 `package-manager.js` |
| **SSH / `ttyd` / Nginx / DNS / UPnP 加固** | `ttyd` 监听 `0.0.0.0`、Nginx 80 未限制内网、`rebind_protection=0`、UPnP 无 ACL 默认开启 | `ttyd` 仅绑定 `@lan`、Nginx 80/443 统一启用 `restrict_locally`、`dropbear` 由 `fw4` 拦截 WAN 入站（保持 `Interface` 为空避免 procd 启动异常）、开启 `rebind_protection='1'`、默认关闭 UPnP |

---

## 三、 目录结构

```text
.
├── build.sh                                              # 构建、在线同步 (apply-live)、本地/云端 OTA 刷机脚本
├── AGENTS.md                                             # 项目维护规范与脚本校验要求
├── .github/workflows/build-twrt.yml                      # GitHub Actions 云端自动编译与 Release 发布（含 concurrency 并发去重）
└── devices/
    ├── common/
    │   ├── settings.ini                                  # 上游 OpenWrt 仓库与分支定义 (openwrt-25.12)
    │   ├── .config                                       # Twrt 公共软件包与内核特性配置
    │   ├── diy.sh                                        # 公共定制脚本 (Feeds、FullCone、品牌重塑、编译期 PassWall/LuCI 修补)
    │   ├── patches/                                      # 公共底层源码补丁集 (dnsmasq、nftables、luci 等)
    │   └── diy/package/
    │       ├── network/config/netifd/patches/            # LAN IP 缺省 /24 掩码兜底补丁
    │       └── base-files/files/
    │           ├── etc/banner                            # Twrt SSH 欢迎横幅
    │           ├── etc/hotplug.d/net/50-twrt-nic-tuning  # 网卡热插拔自动调优钩子
    │           ├── etc/init.d/twrt-passwall-fix          # PassWall 开机自愈服务 (START=90)
    │           ├── etc/uci-defaults/99-twrt-security     # 首次启动安全加固、内核调优与 PassWall 分流基线脚本
    │           ├── usr/sbin/twrt-nic-tune                # R86S 网卡 ASPM/EEE/Ring/UDP GRO/BBR+FQ/IRQ 调优脚本
    │           ├── usr/sbin/twrt-passwall-fix            # PassWall 26.12 全量上游缺陷幂等修补工具
    │           └── usr/sbin/twrt-upgrade                 # 路由器端一键拉取 GitHub Release OTA 升级工具
    └── x86_64/
        ├── .config                                       # R86S / x86_64 硬件驱动、文件系统与镜像配置
        ├── diy.sh                                        # x86_64 -O2 优化与内核配置脚本
        └── patches/                                      # R86S 5 网口自动分配 (eth0-3 LAN / eth4 WAN) 等补丁
```

---

## 四、 使用与运维指南

### 1. 在线同步当前仓库所有修复与调优到 R86S (`192.168.11.1`)

无需重刷固件，一键下发最新脚本、补丁与加固配置（自动保留你的代理节点与订阅）：

```bash
./build.sh apply-live 192.168.11.1
```

### 2. 云端编译与一键 OTA 固件升级

* **自动编译**：推送改动至 `main` 分支（或每周一凌晨 04:00 定时任务 / 手动在 Actions 触发），GitHub Actions 自动编译并发布最新 Release 至 `sadpig/Twrt`。
* **本地执行 OTA 刷机**（保留配置）：
  ```bash
  ./build.sh ota 192.168.11.1
  ```
* **路由器终端内直接升级**：
  ```bash
  twrt-upgrade --check   # 检查云端最新版本
  twrt-upgrade           # 下载最新 UEFI 镜像并保留配置升级
  ```

### 3. 路由器内置运维工具

| 命令 | 作用 |
| :--- | :--- |
| `twrt-passwall-fix` | 手动校验并幂等修补 PassWall 26.12 上游缺陷（`opkg` 升级 PassWall 后可立即运行，开机也会由 `S90twrt-passwall-fix` 自动执行） |
| `twrt-nic-tune` | 重新执行 R86S 网卡 ASPM/EEE/Ring/UDP GRO/FQ Pacing/IRQ 绑核与 CPU 温控调优 |
| `twrt-upgrade` | 从 GitHub Release 拉取最新 Twrt UEFI 固件并执行 `sysupgrade` 保留配置升级 |

### 4. Linux 本地编译机从源码构建

> OpenWrt 源码编译需在区分大小写的 Linux 文件系统下执行（推荐 Ubuntu 22.04 / 24.04）。

```bash
./build.sh prepare     # 拉取 openwrt-25.12 并注入 Twrt 定制层与全部补丁
./build.sh menuconfig  # (可选) 交互式微调编译配置
./build.sh compile     # 开始编译（产物位于 openwrt/bin/targets/x86/64/）
```
