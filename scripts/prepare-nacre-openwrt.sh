#!/usr/bin/env bash
#====================================================================
# Twrt Nacre v1 OpenWrt 客户端统一装配工具 (scripts/prepare-nacre-openwrt.sh)
# 作用:
#   - 将 sadpig/nacre 私有仓库编出的纯静态 musl 二进制与 openwrt/{nacre,luci-app-nacre}
#     装配为不含 Rust 源码、不含私有服务器 IP、与 PassWall 100% 零冲突共存的标准物料包
#   - 统一服务于 Twrt 三大构建引擎: openwrt-source / openwrt-imagebuilder / openf50-rootfs
#
# 用法:
#   scripts/prepare-nacre-openwrt.sh bundle        <nacre_repo_dir> <static_bin> <out_bundle_dir>
#   scripts/prepare-nacre-openwrt.sh inject-source <bundle_dir>     <openwrt_dir>
#   scripts/prepare-nacre-openwrt.sh inject-rootfs <bundle_dir>     <rootfs_dir> [po2lmo_py]
#====================================================================
set -euo pipefail

sanitize_nacre_config() {
	local cfg="$1"
	[ -f "$cfg" ] || return 0
	# 1. 清空所有节中任何私有测试服务器 IP/端口，避免公开固件默认写入私有节点地址
	# 2. 仅将主控节 config nacre 'main' 中的 enabled / transparent_proxy / dns_hijack / tun_enabled 设为 '0'
	#    确保与 PassWall 100% 零冲突共存，同时完整保留 shunt_rule 预设分流规则的启用状态
	python3 - "$cfg" <<'PY'
import re
import sys
from pathlib import Path

p = Path(sys.argv[1])
out = []
in_main = False
for line in p.read_text(encoding="utf-8").splitlines(keepends=True):
    if re.match(r"^config\s+", line):
        in_main = bool(re.match(r"^config\s+nacre\s+['\"]?main['\"]?", line))
    line = re.sub(r"^(\s*option\s+server\s+)'[^']*'", r"\1''", line)
    if in_main:
        line = re.sub(r"^(\s*option\s+(?:enabled|transparent_proxy|dns_hijack|tun_enabled)\s+)'1'", r"\1'0'", line)
    out.append(line)
p.write_text("".join(out), encoding="utf-8")
PY
}

cmd_bundle() {
	local repo_dir="${1:?缺少 nacre_repo_dir}"
	local bin_path="${2:?缺少 static_bin}"
	local out_dir="${3:?缺少 out_bundle_dir}"

	[ -d "${repo_dir}/openwrt/nacre" ] || { echo "错误: 找不到 ${repo_dir}/openwrt/nacre" >&2; exit 1; }
	[ -d "${repo_dir}/openwrt/luci-app-nacre" ] || { echo "错误: 找不到 ${repo_dir}/openwrt/luci-app-nacre" >&2; exit 1; }
	[ -s "${bin_path}" ] || { echo "错误: 找不到 Nacre 静态二进制 ${bin_path}" >&2; exit 1; }

	local ver="1.0.0" commit="unknown"
	[ -s "${repo_dir}/VERSION" ] && ver="$(tr -d '[:space:]' < "${repo_dir}/VERSION")"
	commit="$(git -C "${repo_dir}" rev-parse --short=8 HEAD 2>/dev/null || echo 'unknown')"

	rm -rf "${out_dir}"
	mkdir -p "${out_dir}/bin" "${out_dir}/packages"
	printf '%s\n' "${ver}" > "${out_dir}/VERSION"
	printf '%s\n' "${commit}" > "${out_dir}/COMMIT"
	cp -f "${bin_path}" "${out_dir}/bin/nacre"
	chmod 0755 "${out_dir}/bin/nacre"

	cp -Rf "${repo_dir}/openwrt/nacre" "${out_dir}/packages/nacre"
	cp -Rf "${repo_dir}/openwrt/luci-app-nacre" "${out_dir}/packages/luci-app-nacre"
	printf '{"version":"%s","commit":"%s"}\n' "${ver}" "${commit}" > "${out_dir}/packages/nacre/files/version.json"

	# 脱敏与共存默认配置处理
	sanitize_nacre_config "${out_dir}/packages/nacre/files/nacre.config"

	# 同步版本、移除 PKG_BUILD_DEPENDS:=rust/host，并自动安装 version.json 供 nacre-upgrade.sh 读取
	python3 - "${out_dir}/packages/nacre/Makefile" "${out_dir}/packages/luci-app-nacre/Makefile" "${ver}" <<'PY'
import re
import sys
from pathlib import Path

nacre_mk = Path(sys.argv[1])
luci_mk = Path(sys.argv[2])
ver = sys.argv[3]

txt = nacre_mk.read_text(encoding="utf-8")
txt = re.sub(r"^PKG_VERSION:=.*$", f"PKG_VERSION:={ver}", txt, flags=re.M)
txt = re.sub(r"^PKG_BUILD_DEPENDS:=.*rust/host.*\n?", "", txt, flags=re.M)
txt = re.sub(
    r"define Build/Compile\n.*?\nendef",
    "define Build/Prepare\n\tmkdir -p $(PKG_BUILD_DIR)/bin\nendef\n\n"
    "define Build/Compile\n\tcp -f ./files/nacre.bin $(PKG_BUILD_DIR)/bin/nacre\n\tchmod 0755 $(PKG_BUILD_DIR)/bin/nacre\nendef",
    txt,
    flags=re.S,
)
if "version.json" not in txt:
    txt = re.sub(
        r"(\$\(INSTALL_DIR\)\s+\$\(1\)/usr/share/nacre\n)",
        r"\1\t$(INSTALL_DATA) ./files/version.json $(1)/usr/share/nacre/version.json\n",
        txt,
        count=1,
    )
nacre_mk.write_text(txt, encoding="utf-8")

ltxt = luci_mk.read_text(encoding="utf-8")
ltxt = re.sub(r"^PKG_VERSION:=.*$", f"PKG_VERSION:={ver}", ltxt, flags=re.M)
luci_mk.write_text(ltxt, encoding="utf-8")
PY

	cp -f "${out_dir}/bin/nacre" "${out_dir}/packages/nacre/files/nacre.bin"
	chmod 0755 "${out_dir}/packages/nacre/files/nacre.bin"

	echo "==> Nacre OpenWrt 物料包准备完成: ${out_dir} (version=${ver}, commit=${commit})"
}

cmd_inject_source() {
	local bundle_dir="${1:?缺少 bundle_dir}"
	local openwrt_dir="${2:?缺少 openwrt_dir}"

	[ -d "${bundle_dir}/packages/nacre" ] || { echo "错误: 无效的 bundle_dir (${bundle_dir})" >&2; exit 1; }
	[ -d "${openwrt_dir}/package" ] || { echo "错误: 无效的 openwrt_dir (${openwrt_dir})" >&2; exit 1; }

	mkdir -p "${openwrt_dir}/package/twrt-extras"
	rm -rf "${openwrt_dir}/package/twrt-extras/nacre" "${openwrt_dir}/package/twrt-extras/luci-app-nacre"
	cp -Rf "${bundle_dir}/packages/nacre" "${openwrt_dir}/package/twrt-extras/nacre"
	cp -Rf "${bundle_dir}/packages/luci-app-nacre" "${openwrt_dir}/package/twrt-extras/luci-app-nacre"
	chmod 0755 "${openwrt_dir}/package/twrt-extras/nacre/files/nacre.bin" \
		"${openwrt_dir}/package/twrt-extras/nacre/files/nacre.init" \
		"${openwrt_dir}/package/twrt-extras/nacre/files/"*.sh

	echo "==> 已注入 Nacre + luci-app-nacre 原生 OpenWrt 包到 ${openwrt_dir}/package/twrt-extras/"
}

cmd_inject_rootfs() {
	local bundle_dir="${1:?缺少 bundle_dir}"
	local rootfs_dir="${2:?缺少 rootfs_dir}"
	local po2lmo_py="${3:-}"

	[ -s "${bundle_dir}/bin/nacre" ] || { echo "错误: 找不到 ${bundle_dir}/bin/nacre" >&2; exit 1; }

	mkdir -p \
		"${rootfs_dir}/usr/bin" \
		"${rootfs_dir}/etc/config" \
		"${rootfs_dir}/etc/init.d" \
		"${rootfs_dir}/etc/rc.d" \
		"${rootfs_dir}/usr/share/nacre" \
		"${rootfs_dir}/usr/share/luci/menu.d" \
		"${rootfs_dir}/usr/share/rpcd/acl.d" \
		"${rootfs_dir}/usr/share/ucitrack" \
		"${rootfs_dir}/www/luci-static/resources/view/nacre" \
		"${rootfs_dir}/usr/lib/lua/luci/i18n"

	cp -f "${bundle_dir}/bin/nacre" "${rootfs_dir}/usr/bin/nacre"
	chmod 0755 "${rootfs_dir}/usr/bin/nacre"

	cp -f "${bundle_dir}/packages/nacre/files/nacre.config" "${rootfs_dir}/etc/config/nacre"
	chmod 0600 "${rootfs_dir}/etc/config/nacre"

	cp -f "${bundle_dir}/packages/nacre/files/nacre.init" "${rootfs_dir}/etc/init.d/nacre"
	chmod 0755 "${rootfs_dir}/etc/init.d/nacre"

	for s in "${bundle_dir}/packages/nacre/files/"*.sh; do
		[ -f "${s}" ] || continue
		cp -f "${s}" "${rootfs_dir}/usr/share/nacre/$(basename "${s}")"
		chmod 0755 "${rootfs_dir}/usr/share/nacre/$(basename "${s}")"
	done
	if [ -f "${bundle_dir}/packages/nacre/files/version.json" ]; then
		cp -f "${bundle_dir}/packages/nacre/files/version.json" "${rootfs_dir}/usr/share/nacre/version.json"
		chmod 0644 "${rootfs_dir}/usr/share/nacre/version.json"
	fi

	cp -Rf "${bundle_dir}/packages/luci-app-nacre/root/usr/share/." "${rootfs_dir}/usr/share/"
	cp -Rf "${bundle_dir}/packages/luci-app-nacre/htdocs/luci-static/resources/view/nacre/." \
		"${rootfs_dir}/www/luci-static/resources/view/nacre/"

	if [ -n "${po2lmo_py}" ] && [ -f "${po2lmo_py}" ] && [ -s "${bundle_dir}/packages/luci-app-nacre/po/zh_Hans/nacre.po" ]; then
		python3 "${po2lmo_py}" "${bundle_dir}/packages/luci-app-nacre/po/zh_Hans/nacre.po" \
			"${rootfs_dir}/usr/lib/lua/luci/i18n/nacre.zh-cn.lmo"
	fi

	echo "==> 已注入 Nacre + luci-app-nacre 到根文件系统 ${rootfs_dir}"
}

case "${1:-help}" in
	bundle)        shift; cmd_bundle "$@" ;;
	inject-source) shift; cmd_inject_source "$@" ;;
	inject-rootfs) shift; cmd_inject_rootfs "$@" ;;
	*)
		echo "用法: $0 {bundle <nacre_repo> <bin> <out_dir>|inject-source <bundle_dir> <openwrt_dir>|inject-rootfs <bundle_dir> <rootfs_dir> [po2lmo_py]}" >&2
		exit 1
		;;
esac
