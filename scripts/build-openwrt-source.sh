#!/usr/bin/env bash
#====================================================================
# Twrt 标准 OpenWrt 源码编译通用引擎 (scripts/build-openwrt-source.sh)
# 适用设备: 所有 devices.json 中 engine="openwrt-source" 的设备（如 r86s 及任意新增设备）
# 用法:
#   scripts/build-openwrt-source.sh <device_id> {clone|prepare|menuconfig|compile|all}
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMON_DIR="${ROOT_DIR}/shared/openwrt-common"
SHARED_PW_DIR="${ROOT_DIR}/shared/passwall"

DEVICE_ID="${1:-r86s}"
ACTION="${2:-all}"
DEVICE_DIR="${ROOT_DIR}/devices/${DEVICE_ID}"
OPENWRT_DIR="${OPENWRT_DIR:-${ROOT_DIR}/openwrt}"

if [ ! -d "${DEVICE_DIR}" ]; then
	echo "错误: 找不到设备目录 ${DEVICE_DIR}，请先在 devices/ 下创建设备配置。" >&2
	exit 1
fi

# 加载公共配置、devices.json 上游定义与设备专属元数据
source "${COMMON_DIR}/settings.ini"
if [ -f "${ROOT_DIR}/devices.json" ] && command -v python3 >/dev/null 2>&1; then
	_json_branch="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("upstream",{}).get("branch",""))' "${ROOT_DIR}/devices.json" 2>/dev/null || true)"
	[ -n "${_json_branch}" ] && REPO_BRANCH="${_json_branch}"
fi
if [ -f "${DEVICE_DIR}/settings.ini" ]; then
	source "${DEVICE_DIR}/settings.ini"
fi
# 支持环境变量临时覆盖上游分支（用于 release-all.yml 的 prerelease 跨大版本灰度试编）
[ -n "${TWRT_UPSTREAM_BRANCH:-}" ] && REPO_BRANCH="${TWRT_UPSTREAM_BRANCH}"

export TWRT_ROOT="${ROOT_DIR}"
export DEVICE_ID LAN_IP

git_clone_path() {
	local branch="$1" rurl="$2" mv_flag="$3"
	if [ "$mv_flag" != "mv" ]; then
		shift 2
	else
		shift 3
	fi
	local rootdir="$PWD"
	local tmpdir
	tmpdir="$(mktemp -d)"
	trap 'rm -rf "$tmpdir"' RETURN

	if [ "${#branch}" -lt 10 ]; then
		git clone -b "$branch" --depth 1 --filter=blob:none --sparse "$rurl" "$tmpdir"
		cd "$tmpdir"
	else
		git clone --filter=blob:none --sparse "$rurl" "$tmpdir"
		cd "$tmpdir"
		git checkout "$branch"
	fi
	git sparse-checkout init --cone
	git sparse-checkout set "$@"
	if [ "$mv_flag" != "mv" ]; then
		cp -rn ./* "$rootdir/"
	else
		local p
		for p in "$@"; do
			mkdir -p "$rootdir/$p"
			mv -n "$p"/* "$rootdir/$p/"
		done
	fi
	cd "$rootdir"
}
export -f git_clone_path

apply_patches_from() {
	local pdir="$1" p
	[ -d "$pdir" ] || return 0
	while IFS= read -r -d '' p; do
		if patch -d './' -R --dry-run -s -p1 -i "$p" >/dev/null 2>&1; then
			echo "==> 应用回滚补丁: $(basename "$p")"
			patch -d './' -R --no-backup-if-mismatch -p1 -F 1 -i "$p"
		fi
	done < <(find "$pdir" -maxdepth 1 -type f -name '*.revert.patch' -print0 2>/dev/null | sort -z)
	while IFS= read -r -d '' p; do
		if patch -d './' -R --dry-run -s -p1 -i "$p" >/dev/null 2>&1; then
			echo "==> 跳过已应用的补丁: $(basename "$p")"
		else
			echo "==> 应用补丁: $(basename "$p")"
			patch -d './' --no-backup-if-mismatch -p1 -F 1 -i "$p"
		fi
	done < <(find "$pdir" -maxdepth 1 -type f -name '*.patch' ! -name '*.revert.patch' ! -name '*.bin.patch' -print0 2>/dev/null | sort -z)
}

cmd_clone() {
	echo "==> [1/3] 拉取上游 OpenWrt 源码 (${REPO_URL} @ ${REPO_BRANCH})..."
	if [ -d "${OPENWRT_DIR}/.git" ]; then
		echo "==> 检测到已有源码目录 ${OPENWRT_DIR}，正在同步更新..."
		git -C "${OPENWRT_DIR}" fetch origin "${REPO_BRANCH}"
		git -C "${OPENWRT_DIR}" reset --hard "origin/${REPO_BRANCH}"
	else
		git clone --depth 1 -b "${REPO_BRANCH}" "${REPO_URL}" "${OPENWRT_DIR}"
	fi
}

cmd_prepare() {
	if [ ! -d "${OPENWRT_DIR}/.git" ]; then
		cmd_clone
	fi

	echo "==> [2/3] 注入 Twrt 公共层 + 共享 PassWall 层 + 设备 [${DEVICE_ID}] 专属配置..."
	cd "${OPENWRT_DIR}"

	# 1. 执行公共 diy.sh 与设备专属 diy.sh
	chmod +x "${COMMON_DIR}/${DIY_SH}"
	/bin/bash "${COMMON_DIR}/${DIY_SH}"

	if [ -f "${DEVICE_DIR}/${DIY_SH}" ]; then
		chmod +x "${DEVICE_DIR}/${DIY_SH}"
		/bin/bash "${DEVICE_DIR}/${DIY_SH}"
	fi

	# 2. 注入源码级覆盖包（如 netifd 掩码兜底补丁）
	if [ -d "${COMMON_DIR}/overlay-src" ]; then
		cp -Rf "${COMMON_DIR}/overlay-src/." "${OPENWRT_DIR}/package/"
	fi

	# 3. 注入根文件系统覆盖文件：公共文件 -> 共享 PassWall 层 -> 设备专属文件（后覆盖前）
	mkdir -p "${OPENWRT_DIR}/package/base-files/files/usr/sbin" \
		"${OPENWRT_DIR}/package/base-files/files/usr/lib/twrt" \
		"${OPENWRT_DIR}/package/base-files/files/etc/init.d"

	[ -d "${COMMON_DIR}/files" ] && cp -Rf "${COMMON_DIR}/files/." "${OPENWRT_DIR}/package/base-files/files/"

	cp -f "${SHARED_PW_DIR}/twrt-passwall-fix" "${OPENWRT_DIR}/package/base-files/files/usr/sbin/twrt-passwall-fix"
	cp -f "${SHARED_PW_DIR}/twrt-passwall-fix.init" "${OPENWRT_DIR}/package/base-files/files/etc/init.d/twrt-passwall-fix"
	cp -f "${SHARED_PW_DIR}/passwall-defaults.sh" "${OPENWRT_DIR}/package/base-files/files/usr/lib/twrt/passwall-defaults.sh"

	# 写入多设备 OTA 身份元数据 /etc/twrt-device（供 twrt-upgrade 精确匹配本设备 Release）
	if [ -f "${ROOT_DIR}/devices.json" ] && command -v python3 >/dev/null 2>&1; then
		python3 - "${ROOT_DIR}/devices.json" "${DEVICE_ID}" "${OPENWRT_DIR}/package/base-files/files/etc/twrt-device" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for d in data["devices"]:
    if d["id"] == sys.argv[2]:
        suf = d.get("asset_pattern", "*-combined-efi.img.gz").lstrip("*-")
        with open(sys.argv[3], "w", encoding="utf-8") as f:
            f.write(f"TWRT_DEVICE_ID='{d['id']}'\n")
            f.write(f"TWRT_RELEASE_PREFIX='{d.get('release_prefix', d['id'] + '-v')}'\n")
            f.write(f"TWRT_ASSET_SUFFIX='{suf}'\n")
        break
PY
	fi

	if [ -d "${DEVICE_DIR}/files" ]; then
		cp -Rf "${DEVICE_DIR}/files/." "${OPENWRT_DIR}/package/base-files/files/"
		rm -f "${OPENWRT_DIR}/package/base-files/files/.gitkeep"
	fi

	chmod +x \
		"${OPENWRT_DIR}"/package/base-files/files/etc/uci-defaults/* \
		"${OPENWRT_DIR}"/package/base-files/files/etc/init.d/* \
		"${OPENWRT_DIR}"/package/base-files/files/etc/hotplug.d/net/* \
		"${OPENWRT_DIR}"/package/base-files/files/usr/sbin/* \
		"${OPENWRT_DIR}"/package/base-files/files/usr/lib/twrt/* 2>/dev/null || true

	# 3b. 若传入 Nacre OpenWrt 物料包 (TWRT_NACRE_BUNDLE)，自动注入原生 nacre + luci-app-nacre 包
	if [ -n "${TWRT_NACRE_BUNDLE:-}" ] && [ -d "${TWRT_NACRE_BUNDLE}/packages/nacre" ]; then
		/bin/bash "${ROOT_DIR}/scripts/prepare-nacre-openwrt.sh" inject-source "${TWRT_NACRE_BUNDLE}" "${OPENWRT_DIR}"
	fi

	# 4. 依次应用公共补丁与设备专属补丁
	apply_patches_from "${COMMON_DIR}/patches"
	apply_patches_from "${DEVICE_DIR}/patches"

	# 5. 生成合并后的 .config（公共配置在前，设备专属配置在后覆盖生效，允许 ARM 路由裁剪重型包）
	rm -f .config .config.old
	cat "${COMMON_DIR}/${CONFIG_FILE}" > .config
	if [ -f "${DEVICE_DIR}/${CONFIG_FILE}" ]; then
		echo >> .config
		cat "${DEVICE_DIR}/${CONFIG_FILE}" >> .config
	fi
	if [ -n "${TWRT_NACRE_BUNDLE:-}" ] && [ -d "${TWRT_NACRE_BUNDLE}/packages/nacre" ]; then
		cat >> .config <<'EOF'

# Twrt 内置 sadpig/nacre OpenWrt 客户端与纯 JS LuCI 管理套件
CONFIG_PACKAGE_kmod-tun=y
CONFIG_PACKAGE_nacre=y
CONFIG_PACKAGE_luci-app-nacre=y
CONFIG_PACKAGE_luci-i18n-nacre-zh-cn=y
EOF
	fi

	make defconfig
	if [ -n "${TARGET_KCONFIG:-}" ] && ! grep -qxF "${TARGET_KCONFIG}" .config; then
		echo "错误: make defconfig 后未能锁定目标配置 ${TARGET_KCONFIG}" >&2
		exit 1
	fi
	grep -E "^CONFIG_TARGET_(x86|rockchip|mediatek|armsr|bcm27xx)" .config | head -n 10 || true
	echo "==> Twrt [${DEVICE_ID}] 配置准备完成: ${OPENWRT_DIR}/.config"
}

cmd_compile() {
	cd "${OPENWRT_DIR}"
	local jobs
	jobs="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
	echo "==> [3/3] 开始编译 Twrt [${DEVICE_ID}]，并行线程数: ${jobs}..."
	make download -j8
	make -j"${jobs}" || make -j1 V=s
	echo "==> 编译完成！固件输出目录: ${OPENWRT_DIR}/bin/targets/"
}

case "${ACTION}" in
	clone)      cmd_clone ;;
	prepare)    cmd_prepare ;;
	menuconfig) cd "${OPENWRT_DIR}" && make menuconfig ;;
	compile)    cmd_compile ;;
	all)        cmd_clone && cmd_prepare && cmd_compile ;;
	*)
		echo "用法: $0 <device_id> {clone|prepare|menuconfig|compile|all}" >&2
		exit 1
		;;
esac
