#!/bin/bash
#=================================================
# Twrt Cudy BE3600 / TR3600 v1 专属编译定制脚本 (devices/cudy-tr3600/diy.sh)
# 说明:
#   - 基于官方 OpenWrt 25.12 (Linux 6.12) + 设备层 patches/001-add-cudy-tr3600-v1.patch
#   - 保持 ARM64 默认 -Os 体积优化，确保双核 A53 I-Cache 命中率与 SPI-NAND 剩余空间充足
#=================================================
set -e

echo "==> [cudy-tr3600] 硬件平台: MediaTek MT7987B + MT7990 Wi-Fi 7 (LAN=${LAN_IP:-192.168.76.1})"
