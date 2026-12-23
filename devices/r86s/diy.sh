#!/bin/bash
#=================================================
# Twrt R86S (x86_64) 专属编译定制脚本 (devices/r86s/diy.sh)
# 在 shared/openwrt-common/diy.sh 之后于 OpenWrt 源码根目录执行
#=================================================
set -e

# 1. 启用 -O2 编译优化，提升 x86_64 转发与加解密吞吐性能
sed -i 's/Os/O2/g' include/target.mk

# 2. 同步 LEDE x86 6.12 内核扩展补丁与多网口识别脚本
git_clone_path master https://github.com/coolsnowwolf/lede target/linux/x86/files target/linux/x86/patches-6.12

wget -N https://raw.githubusercontent.com/coolsnowwolf/lede/master/target/linux/x86/base-files/etc/board.d/02_network -P target/linux/x86/base-files/etc/board.d/
wget -N https://github.com/coolsnowwolf/lede/raw/refs/heads/master/target/linux/x86/Makefile -P target/linux/x86/
sed -i -e "s/ autocore-x86//" \
	   -e "s/kmod-usb-net-rtl8152-vendor/kmod-usb-net-rtl8152/" \
	   -e "s/kmod-usb-audio/kmod-usb-audio luci-app-diskman/" \
	   -e "s/ automount//" \
	   -e "/=7.3/d" \
	   -e "s/6.18/6.12/" target/linux/x86/Makefile

# 3. Realtek 驱动切换为 r8168，并将默认镜像 RootFS 分区扩容至 1024MB
sed -i 's/kmod-r8169/kmod-r8168/' target/linux/x86/image/64.mk
sed -i 's/256/1024/g' target/linux/x86/image/Makefile
