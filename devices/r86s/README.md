# Twrt R86S (`x86_64`)

本目录是 **Twrt** 基于官方 **[OpenWrt (`https://github.com/openwrt/openwrt`, `openwrt-25.12`)](https://github.com/openwrt/openwrt)** 面向 **R86S (`x86_64`)** 软路由的设备扩展层，包含硬件驱动、`-O2` 编译优化、5 网口拓扑补丁与多队列网卡调优脚本。

## 硬件与网络预设

- **处理器与内存**：Intel N5105 / N6005（`x86_64`，开启 `-O2` 编译优化 + Intel 微码 + ZRAM 压缩交换）
- **默认管理信息**：LAN IP `192.168.11.1/24`，用户名 `root`，默认密码 `root`，Release 标签 `r86s-vYYYY.MM.DD`，纯官方 OpenWrt 25.12 + 原生 `apk` 包管理。
- **默认 5 网口拓扑**（`patches/def_set_interfaces_lan_wan.patch`）：
  - `br-lan`：`eth0`、`eth1`（Intel `igc` 2.5GbE）+ `eth2`（Intel `igb` 1GbE）+ `eth3`（Mellanox `mlx4` 10G SFP+）
  - `wan` / `wan6`：`eth4`（Mellanox `mlx4` 10G SFP+）

## R86S 专属性能调优 (`files/usr/sbin/twrt-nic-tune`)

- **根治 `eth2` (`igb`) 闪断与掉速 100M**：关闭 Intel `igc` / `igb` 网卡 PCIe ASPM L0s/L1、EEE 与 WoL。
- **BBR + FQ 原生 Pacing & UDP GRO 转发**：内置 `kmod-sched` (`sch_fq`) 与 `tc-tiny`，全网口开启 `rx-udp-gro-forwarding on`，多队列刷新 `mq + fq`。
- **队列与中断调优**：RX/TX Ring Buffer 扩容至 `4096`，`txqueuelen` 设为 `4096`（10G）/ `2048`（2.5G/1G），`igc`/`igb` 中断聚合 `16us`，关闭冗余软件 RPS 并 1:1 绑定多队列 MSI-X IRQ 与 TX XPS 至 CPU 0–3。
- **温控与睿频平衡**：CPU Intel HWP 设为 `balance_power`，降低待机温度同时保留 2.9GHz 突发睿频。

## 常用运维命令

```bash
# 本地构建 R86S 固件
./twrt.sh build r86s all

# 在线同步安全加固、网卡调优与共享 PassWall 自愈补丁至 192.168.11.1
./twrt.sh apply-live 192.168.11.1

# 仅同步共享 PassWall 修复与国内/外企直连基线
./twrt.sh fix-passwall 192.168.11.1

# 立即批量刷新国内与外企直连规则库（含 Webex / Cisco / Zoom / M365 / SAP 等）
./twrt.sh update-rules 192.168.11.1

# 在线跟随官方原版升级所有用户态 APK 软件包、PassWall 与 Vantage（跳过内核保护包）
./twrt.sh upgrade-pkgs 192.168.11.1 --check
./twrt.sh upgrade-pkgs 192.168.11.1

# 备份配置到本地 backups/ 并拉取云端最新 r86s-v* Release 固件保留配置 OTA 升级
./twrt.sh ota r86s 192.168.11.1 --backup
```
