#!/usr/bin/env bash
#====================================================================
# 向后兼容入口脚本 (build.sh) -> 统一转发至 ./twrt.sh
# 保留旧用法兼容: clone / prepare / menuconfig / compile / all / apply-live / fix-passwall / upgrade-router / ota
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVICE="${DEVICE:-${TARGET:-r86s}}"
[ "${DEVICE}" = "x86_64" ] && DEVICE="r86s"

case "${1:-help}" in
	clone|prepare|menuconfig|compile|all)
		exec "${ROOT_DIR}/twrt.sh" build "${DEVICE}" "$1"
		;;
	*)
		exec "${ROOT_DIR}/twrt.sh" "$@"
		;;
esac
