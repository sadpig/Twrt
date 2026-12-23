#!/bin/bash
#=================================================
# Twrt 标准 OpenWrt 源码编译公共定制脚本 (shared/openwrt-common/diy.sh)
# 上游基线: 官方 OpenWrt (https://github.com/openwrt/openwrt, openwrt-25.12, APK 包管理器)
# 架构原则: 零第三方综合大源 (无 kiddin9 / 无 dl.openwrt.ai / 无 opkg)，仅叠加官方上游扩展
#=================================================
set -e
shopt -s extglob

LAN_IP="${LAN_IP:-192.168.11.1}"
LAN_SUBNET="${LAN_IP%.*}"
PASSWALL_FIX_SCRIPT="${TWRT_ROOT:-}/shared/passwall/twrt-passwall-fix"

# 1. 配置软件源 Feeds（官方 OpenWrt 25.12 GitHub 镜像 + 官方 PassWall + 官方 Vantage）
sed -i "/telephony/d" feeds.conf.default
sed -i "s?git.openwrt.org/\(project\|feed\)?github.com/openwrt?g" feeds.conf.default
cat >> feeds.conf.default << 'EOF'
src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main
src-git passwall_luci https://github.com/Openwrt-Passwall/openwrt-passwall.git;main
src-git vantage https://github.com/anothaDev/luci-theme-vantage.git;main
EOF

./scripts/feeds update -a

# 移除官方 packages 中较旧的代理引擎包，统一由官方 passwall_packages 提供最新版
rm -rf feeds/packages/net/{xray-core,sing-box,smartdns,v2ray-geodata,chinadns-ng,hysteria,geoview}

# 优先安装官方 PassWall 与 Vantage，再安装其余官方包
./scripts/feeds install -a -p passwall_packages -f
./scripts/feeds install -a -p passwall_luci -f
./scripts/feeds install -a -p vantage -f
./scripts/feeds install -a

# 2. 同步最新 Golang 工具链 (Go 1.27+)，满足 Xray-core 26.12 / Sing-Box 1.14 编译要求
rm -rf feeds/packages/lang/golang
git clone --depth 1 https://github.com/sbwml/packages_lang_golang feeds/packages/lang/golang

# 3. 注入独立干净的实用插件（DiskMan 磁盘管理 + PartExp 分区扩容）
mkdir -p package/twrt-extras
rm -rf package/twrt-extras/luci-app-diskman package/twrt-extras/luci-app-partexp applications luci-app-partexp
git_clone_path master https://github.com/lisaac/luci-app-diskman applications/luci-app-diskman
mv applications/luci-app-diskman package/twrt-extras/luci-app-diskman
rmdir applications 2>/dev/null || true
git_clone_path main https://github.com/sirpdboy/luci-app-partexp luci-app-partexp
mv luci-app-partexp package/twrt-extras/luci-app-partexp

# 4. 集成纯净 FullCone NAT（版本严格对齐官方 OpenWrt 25.12 的 libnftnl 1.3.1 / nftables 1.1.6 / firewall4）
mkdir -p target/linux/generic/hack-6.12 package/libs/libnftnl/patches package/network/utils/nftables/patches package/network/config/firewall4/patches package/firmware/wireless-regdb/patches
wget -N https://raw.githubusercontent.com/immortalwrt/immortalwrt/openwrt-25.12/target/linux/generic/hack-6.12/952-net-conntrack-events-support-multiple-registrant.patch -P target/linux/generic/hack-6.12/
rm -rf package/network/utils/fullconenat-nft
git_clone_path openwrt-25.12 https://github.com/immortalwrt/immortalwrt package/network/utils/fullconenat-nft
wget -N https://raw.githubusercontent.com/immortalwrt/immortalwrt/openwrt-25.12/package/libs/libnftnl/patches/001-libnftnl-add-fullcone-expression-support.patch -P package/libs/libnftnl/patches/
wget -N https://raw.githubusercontent.com/immortalwrt/immortalwrt/openwrt-25.12/package/network/utils/nftables/patches/002-nftables-add-fullcone-expression-support.patch -P package/network/utils/nftables/patches/
wget -N https://raw.githubusercontent.com/immortalwrt/immortalwrt/openwrt-25.12/package/network/config/firewall4/patches/001-firewall4-add-support-for-fullcone-nat.patch -P package/network/config/firewall4/patches/
sed -i 's/+kmod-nft-nat \\/+kmod-nft-nat +kmod-nft-fullcone \\/' package/network/config/firewall4/Makefile
wget -N https://raw.githubusercontent.com/immortalwrt/immortalwrt/openwrt-25.12/package/firmware/wireless-regdb/patches/600-custom-change-txpower-and-dfs.patch -P package/firmware/wireless-regdb/patches/

# 5. Twrt 品牌、默认 LAN IP (${LAN_IP})、APK v3 兼容版本号与基础系统优化
# OpenWrt 25.12+ APK 模式下 package/base-files/Makefile 取 $(lastword $(subst -, ,$(REVISION))) 作为 ~<hex> 后缀，
# apk-tools v3 强制要求 ~ 后必须为纯小写十六进制串，因此 REVISION 必须为 YYYY.MM.DD-<hex_sha>
short_sha="$(git rev-parse --short=10 HEAD 2>/dev/null | tr 'A-F' 'a-f' | grep -E '^[0-9a-f]{7,12}$' || echo '0000000000')"
date_rev="$(date +%Y.%m.%d)-${short_sha}"
sed --follow-symlinks -i "s#%C\"#%C by Twrt\"#" package/base-files/files/etc/os-release
sed -i "s/192\.168\.1/${LAN_SUBNET}/g" package/base-files/files/bin/config_generate
sed -i "s/OpenWrt/Twrt/g" package/base-files/files/bin/config_generate package/base-files/image-config.in package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc config/Config-images.in Config.in include/u-boot.mk include/version.mk || true
sed -i -E "s|^(# )?REVISION:=.*|REVISION:=$date_rev|" include/version.mk
sed -i 's/option timeout 30/option timeout 120/g' package/system/rpcd/files/rpcd.config
sed -i "s/tty\(0\|1\)::askfirst/tty\1::respawn/g" target/linux/*/base-files/etc/inittab

# 6. 编译期直接调用共享层 shared/passwall/twrt-passwall-fix 修补官方 PassWall 26.12 上游缺陷
if [ -f "${PASSWALL_FIX_SCRIPT}" ] && [ -d "feeds/passwall_luci/luci-app-passwall" ]; then
	sh "${PASSWALL_FIX_SCRIPT}" "feeds/passwall_luci/luci-app-passwall"
fi

# 7. 默认 Wi-Fi 国家码设为 CN 并默认启用
sed -i -e "s/set \${s}.country='\${country || ''}'/set \${s}.country='\${country || \"CN\"}'/g" -e "s/set \${s}.disabled=.*/set \${s}.disabled='0'/" package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc
