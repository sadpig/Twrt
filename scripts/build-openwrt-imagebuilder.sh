#!/usr/bin/env bash
#====================================================================
# Twrt 极速 ImageBuilder 构建引擎 (scripts/build-openwrt-imagebuilder.sh)
# 适用设备: devices.json 中 engine="openwrt-imagebuilder" 的官方支持路由器
# 特性:
#   - 基于官方 OpenWrt 25.12.x ImageBuilder (APK) 3 分钟极速装配完整可刷机固件
#   - 自动校验官方 sha256sums，自动集成官方 PassWall APK 源 (固定公钥指纹) + Vantage 主题
#   - 自动注入 shared/openwrt-common/files + shared/passwall (含 S90twrt-passwall-fix) + devices/<id>/files
# 用法:
#   scripts/build-openwrt-imagebuilder.sh <device_id> [work_dir]
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMON_FILES="${ROOT_DIR}/shared/openwrt-common/files"
SHARED_PW="${ROOT_DIR}/shared/passwall"

DEVICE_ID="${1:?用法: $0 <device_id> [work_dir]}"
DEVICE_DIR="${ROOT_DIR}/devices/${DEVICE_ID}"
WORK_DIR="${2:-${ROOT_DIR}/work-ib-${DEVICE_ID}}"

if [ ! -d "${DEVICE_DIR}" ] || [ ! -f "${DEVICE_DIR}/settings.ini" ]; then
	echo "错误: 找不到 ImageBuilder 设备配置 ${DEVICE_DIR}/settings.ini" >&2
	exit 1
fi

# 从 devices.json 读取默认官方 OpenWrt release 版本
DEFAULT_OWRT_VER="$(python3 - "${ROOT_DIR}/devices.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
print(data.get("upstream", {}).get("rootfs_release", "25.12.7"))
PY
)"
[ -n "${TWRT_UPSTREAM_ROOTFS:-}" ] && DEFAULT_OWRT_VER="${TWRT_UPSTREAM_ROOTFS}"

# 加载设备参数 (必填: OWRT_TARGET, OWRT_SUBTARGET, OWRT_PROFILE, PKG_ARCH)
OWRT_VER="${DEFAULT_OWRT_VER}"
OWRT_TARGET=""
OWRT_SUBTARGET=""
OWRT_PROFILE=""
PKG_ARCH=""
LAN_IP="192.168.11.1"
ROOTFS_PARTSIZE=""
INCLUDE_PASSWALL="1"
INCLUDE_VANTAGE="1"

# shellcheck source=/dev/null
source "${DEVICE_DIR}/settings.ini"

for req in OWRT_TARGET OWRT_SUBTARGET OWRT_PROFILE PKG_ARCH; do
	if [ -z "${!req}" ]; then
		echo "错误: ${DEVICE_DIR}/settings.ini 缺少必填项 ${req}" >&2
		exit 1
	fi
done

mkdir -p "${WORK_DIR}"
IB_BASE_URL="https://downloads.openwrt.org/releases/${OWRT_VER}/targets/${OWRT_TARGET}/${OWRT_SUBTARGET}"
IB_NAME="openwrt-imagebuilder-${OWRT_VER}-${OWRT_TARGET}-${OWRT_SUBTARGET}.Linux-x86_64"
IB_TAR="${WORK_DIR}/${IB_NAME}.tar.zst"
IB_DIR="${WORK_DIR}/${IB_NAME}"
OUT_DIR="${WORK_DIR}/out"

echo "==> [1/5] 下载并校验官方 OpenWrt ${OWRT_VER} ImageBuilder (${OWRT_TARGET}/${OWRT_SUBTARGET})..."
curl -fsSL "${IB_BASE_URL}/sha256sums" -o "${WORK_DIR}/ib.sha256sums"
WANT_SHA="$(awk -v f="${IB_NAME}.tar.zst" '{ n=$2; sub(/^\*/, "", n); if (n == f) { print $1; exit } }' "${WORK_DIR}/ib.sha256sums")"
if [ -z "${WANT_SHA}" ]; then
	echo "错误: 未在官方 sha256sums 中找到 ${IB_NAME}.tar.zst" >&2
	exit 1
fi
if [ ! -f "${IB_TAR}" ] || [ "$( (sha256sum "${IB_TAR}" 2>/dev/null || shasum -a 256 "${IB_TAR}") | awk '{print $1}' )" != "${WANT_SHA}" ]; then
	curl -fL "${IB_BASE_URL}/${IB_NAME}.tar.zst" -o "${IB_TAR}"
	HAVE_SHA="$( (sha256sum "${IB_TAR}" 2>/dev/null || shasum -a 256 "${IB_TAR}") | awk '{print $1}' )"
	[ "${HAVE_SHA}" = "${WANT_SHA}" ] || { echo "错误: ImageBuilder SHA-256 校验失败！" >&2; exit 1; }
fi

rm -rf "${IB_DIR}" "${OUT_DIR}"
tar --zstd -xf "${IB_TAR}" -C "${WORK_DIR}"

echo "==> [2/5] 配置官方 PassWall APK 软件源与 Vantage 离线包..."
mkdir -p "${IB_DIR}/packages" "${IB_DIR}/keys"
REPOS_FILE="${IB_DIR}/repositories"
[ -f "${IB_DIR}/repositories.conf" ] && REPOS_FILE="${IB_DIR}/repositories.conf"

if [ "${INCLUDE_PASSWALL}" = "1" ]; then
	PW_PEM="${WORK_DIR}/openwrt-passwall-build.pem"
	PW_PEM_SHA="52802b143489214e13b78f96599a147a638205cc22d9dd6d71229504e38ddc00"
	if [ ! -s "${PW_PEM}" ]; then
		curl -fL "https://master.dl.sourceforge.net/project/openwrt-passwall-build/apk.pub" -o "${PW_PEM}"
	fi
	HAVE_PW_SHA="$( (sha256sum "${PW_PEM}" 2>/dev/null || shasum -a 256 "${PW_PEM}") | awk '{print $1}' )"
	[ "${HAVE_PW_SHA}" = "${PW_PEM_SHA}" ] || { echo "错误: PassWall APK 公钥指纹不匹配！" >&2; exit 1; }
	cp -f "${PW_PEM}" "${IB_DIR}/keys/openwrt-passwall-build.pem"
	PW_SERIES="${OWRT_VER%.*}"
	if ! grep -q "openwrt-passwall-build" "${REPOS_FILE}" 2>/dev/null; then
		{
			echo "https://master.dl.sourceforge.net/project/openwrt-passwall-build/releases/packages-${PW_SERIES}/${PKG_ARCH}/passwall_luci/packages.adb"
			echo "https://master.dl.sourceforge.net/project/openwrt-passwall-build/releases/packages-${PW_SERIES}/${PKG_ARCH}/passwall_packages/packages.adb"
		} >> "${REPOS_FILE}"
	fi
	# 追平官方 Openwrt-Passwall GitHub 最新 Release (25.12+ APK)，避免 SourceForge 镜像滞后
	PW_TAG="$(curl -fsSI "https://github.com/Openwrt-Passwall/openwrt-passwall/releases/latest" 2>/dev/null | tr -d '\r' | sed -n 's|^[Ll]ocation:.*/tag/\([^[:space:]]*\).*|\1|p' | head -n 1 || true)"
	if [ -n "${PW_TAG}" ]; then
		PW_HTML="$(curl -fsSL "https://github.com/Openwrt-Passwall/openwrt-passwall/releases/expanded_assets/${PW_TAG}" 2>/dev/null || true)"
		for pat in "25\.12(\+|%2B)_luci-app-passwall-[^\"]+\.apk" "25\.12(\+|%2B)_luci-i18n-passwall-zh-cn-[^\"]+\.apk"; do
			rel_path="$(printf '%s' "${PW_HTML}" | grep -oE "/Openwrt-Passwall/openwrt-passwall/releases/download/${PW_TAG}/${pat}" | head -n 1 || true)"
			if [ -n "${rel_path}" ]; then
				fname="$(basename "${rel_path}" | sed 's/^25\.12[^_]*_//')"
				curl -fsSL "https://github.com${rel_path}" -o "${IB_DIR}/packages/${fname}" || true
			fi
		done
	fi
fi

if [ "${INCLUDE_VANTAGE}" = "1" ]; then
	VTAG="$(curl -fsSI "https://github.com/anothaDev/luci-theme-vantage/releases/latest" 2>/dev/null | tr -d '\r' | sed -n 's|^[Ll]ocation:.*/tag/\([^[:space:]]*\).*|\1|p' | head -n 1 || true)"
	if [ -n "${VTAG}" ]; then
		VBASE="https://github.com/anothaDev/luci-theme-vantage/releases/download/${VTAG}"
		curl -fsSL "${VBASE}/SHA256SUMS" -o "${WORK_DIR}/vantage.sha256sums"
		for vf in "luci-theme-vantage-${VTAG#v}-r1.apk" "luci-app-vantage-${VTAG#v}-r1.apk" "luci-i18n-vantage-zh-cn-${VTAG#v}-r1.apk"; do
			curl -fsSL "${VBASE}/${vf}" -o "${IB_DIR}/packages/${vf}"
			vwant="$(awk -v f="${vf}" '$2 == f || $2 == "*" f {print $1; exit}' "${WORK_DIR}/vantage.sha256sums")"
			vhave="$( (sha256sum "${IB_DIR}/packages/${vf}" 2>/dev/null || shasum -a 256 "${IB_DIR}/packages/${vf}") | awk '{print $1}' )"
			[ -n "${vwant}" ] && [ "${vhave}" = "${vwant}" ] || { echo "错误: Vantage 校验失败 (${vf})" >&2; exit 1; }
		done
	fi
fi

echo "==> [3/5] 组装 Twrt 共享层 + 设备专属根文件系统覆盖层 (FILES)..."
OVERLAY_DIR="${WORK_DIR}/files"
rm -rf "${OVERLAY_DIR}"
mkdir -p "${OVERLAY_DIR}/usr/sbin" "${OVERLAY_DIR}/usr/lib/twrt" "${OVERLAY_DIR}/etc/init.d" "${OVERLAY_DIR}/etc/rc.d" "${OVERLAY_DIR}/etc/apk/keys"

cp -Rf "${COMMON_FILES}/." "${OVERLAY_DIR}/"
cp -f "${SHARED_PW}/twrt-passwall-fix" "${OVERLAY_DIR}/usr/sbin/twrt-passwall-fix"
cp -f "${SHARED_PW}/twrt-passwall-fix.init" "${OVERLAY_DIR}/etc/init.d/twrt-passwall-fix"
cp -f "${SHARED_PW}/passwall-defaults.sh" "${OVERLAY_DIR}/usr/lib/twrt/passwall-defaults.sh"
ln -sf ../init.d/twrt-passwall-fix "${OVERLAY_DIR}/etc/rc.d/S90twrt-passwall-fix"
[ -f "${IB_DIR}/keys/openwrt-passwall-build.pem" ] && cp -f "${IB_DIR}/keys/openwrt-passwall-build.pem" "${OVERLAY_DIR}/etc/apk/keys/"

# 写入多设备 OTA 身份元数据 /etc/twrt-device（供 twrt-upgrade 精确匹配本设备 Release）
if [ -f "${ROOT_DIR}/devices.json" ] && command -v python3 >/dev/null 2>&1; then
	python3 - "${ROOT_DIR}/devices.json" "${DEVICE_ID}" "${OVERLAY_DIR}/etc/twrt-device" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for d in data["devices"]:
    if d["id"] == sys.argv[2]:
        suf = d.get("asset_pattern", "*.img.gz").lstrip("*-")
        with open(sys.argv[3], "w", encoding="utf-8") as f:
            f.write(f"TWRT_DEVICE_ID='{d['id']}'\n")
            f.write(f"TWRT_RELEASE_PREFIX='{d.get('release_prefix', d['id'] + '-v')}'\n")
            f.write(f"TWRT_ASSET_SUFFIX='{suf}'\n")
        break
PY
fi

if [ -d "${DEVICE_DIR}/files" ]; then
	cp -Rf "${DEVICE_DIR}/files/." "${OVERLAY_DIR}/"
	rm -f "${OVERLAY_DIR}/.gitkeep"
fi

# 若传入 Nacre OpenWrt 物料包 (TWRT_NACRE_BUNDLE)，注入静态二进制与纯 JS LuCI 界面
if [ -n "${TWRT_NACRE_BUNDLE:-}" ] && [ -s "${TWRT_NACRE_BUNDLE}/bin/nacre" ]; then
	/bin/bash "${ROOT_DIR}/scripts/prepare-nacre-openwrt.sh" inject-rootfs \
		"${TWRT_NACRE_BUNDLE}" "${OVERLAY_DIR}" "${ROOT_DIR}/devices/openf50/tools/po2lmo.py"
fi

# 追平官方 GitHub 最新三大代理内核（Xray-core / Sing-Box musl / Hysteria2），避免 SourceForge 源滞后
if [ "${INCLUDE_PASSWALL}" = "1" ]; then
	_ib_xray=""; _ib_sb=""; _ib_hy2=""
	case "${PKG_ARCH}" in
		aarch64_*) _ib_xray="Xray-linux-arm64-v8a.zip"; _ib_sb="arm64"; _ib_hy2="hysteria-linux-arm64" ;;
		x86_64)    _ib_xray="Xray-linux-64.zip";        _ib_sb="amd64"; _ib_hy2="hysteria-linux-amd64" ;;
	esac
	if [ -n "${_ib_xray}" ]; then
		mkdir -p "${OVERLAY_DIR}/usr/bin"
		_xtag="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/XTLS/Xray-core/releases/latest" 2>/dev/null | sed -n 's|.*/tag/\([^/?#]*\).*|\1|p' || true)"
		if [ -n "${_xtag}" ] && curl -fsSL "https://github.com/XTLS/Xray-core/releases/download/${_xtag}/${_ib_xray}" -o "${WORK_DIR}/${_ib_xray}" \
		   && curl -fsSL "https://github.com/XTLS/Xray-core/releases/download/${_xtag}/${_ib_xray}.dgst" -o "${WORK_DIR}/${_ib_xray}.dgst"; then
			_xw="$(awk -F'= ' '/^SHA2-256=/{print $2; exit}' "${WORK_DIR}/${_ib_xray}.dgst" | tr -d '\r ')"
			_xh="$( (sha256sum "${WORK_DIR}/${_ib_xray}" 2>/dev/null || shasum -a 256 "${WORK_DIR}/${_ib_xray}") | awk '{print $1}' )"
			[ -n "${_xw}" ] && [ "${_xh}" = "${_xw}" ] && unzip -oq "${WORK_DIR}/${_ib_xray}" xray -d "${OVERLAY_DIR}/usr/bin" && chmod 0755 "${OVERLAY_DIR}/usr/bin/xray" || true
		fi
		_stag="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/SagerNet/sing-box/releases/latest" 2>/dev/null | sed -n 's|.*/tag/\([^/?#]*\).*|\1|p' || true)"
		if [ -n "${_stag}" ]; then
			_sver="${_stag#v}"
			if curl -fsSL "https://github.com/SagerNet/sing-box/releases/download/${_stag}/sing-box-${_sver}-linux-${_ib_sb}-musl.tar.gz" -o "${WORK_DIR}/sb.tar.gz"; then
				tar -xzf "${WORK_DIR}/sb.tar.gz" -C "${OVERLAY_DIR}/usr/bin" --strip-components=1 "sing-box-${_sver}-linux-${_ib_sb}-musl/sing-box" && chmod 0755 "${OVERLAY_DIR}/usr/bin/sing-box" || true
			fi
		fi
		_htag="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/HyNetworks/hysteria/releases/latest" 2>/dev/null | sed -n 's|.*/tag/\([^?#]*\).*|\1|p' || true)"
		if [ -n "${_htag}" ]; then
			_hver="$(printf '%s' "${_htag}" | sed 's|%2[Ff]|/|g; s|^app/||; s|^v||')"
			curl -fsSL "https://github.com/HyNetworks/hysteria/releases/download/app%2Fv${_hver}/${_ib_hy2}" -o "${OVERLAY_DIR}/usr/bin/hysteria" && chmod 0755 "${OVERLAY_DIR}/usr/bin/hysteria" || true
		fi
	fi
fi

chmod +x \
	"${OVERLAY_DIR}"/etc/uci-defaults/* \
	"${OVERLAY_DIR}"/etc/init.d/* \
	"${OVERLAY_DIR}"/usr/sbin/* \
	"${OVERLAY_DIR}"/usr/lib/twrt/* 2>/dev/null || true

echo "==> [4/5] 汇总软件包列表..."
PKG_LIST="luci-nginx nginx-ssl nginx-ssl-util nginx-mod-luci uwsgi-luci-support -uhttpd -dnsmasq dnsmasq-full nftables-json kmod-nft-tproxy kmod-nft-socket kmod-nft-offload kmod-tun kmod-tcp-bbr kmod-sched-core kmod-sched tc-tiny luci-app-firewall luci-app-package-manager luci-app-ttyd luci-app-upnp luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn luci-i18n-package-manager-zh-cn luci-i18n-ttyd-zh-cn luci-i18n-upnp-zh-cn curl wget-ssl ca-bundle bash htop nano jq unzip ip-full openssh-sftp-server zram-swap ethtool"

if [ "${INCLUDE_PASSWALL}" = "1" ]; then
	PKG_LIST="${PKG_LIST} luci-app-passwall luci-i18n-passwall-zh-cn xray-core sing-box hysteria chinadns-ng geoview"
fi
if [ "${INCLUDE_VANTAGE}" = "1" ]; then
	PKG_LIST="${PKG_LIST} luci-theme-vantage luci-app-vantage luci-i18n-vantage-zh-cn"
fi
if [ -f "${DEVICE_DIR}/packages.txt" ]; then
	EXTRA_PKGS="$(grep -vE '^[[:space:]]*(#|$)' "${DEVICE_DIR}/packages.txt" | tr '\n' ' ')"
	PKG_LIST="${PKG_LIST} ${EXTRA_PKGS}"
fi

echo "==> [5/5] 开始极速装配固件 (PROFILE=${OWRT_PROFILE})..."
MAKE_ARGS=(
	image
	"PROFILE=${OWRT_PROFILE}"
	"PACKAGES=${PKG_LIST}"
	"FILES=${OVERLAY_DIR}"
	"BIN_DIR=${OUT_DIR}"
)
[ -n "${ROOTFS_PARTSIZE}" ] && MAKE_ARGS+=("ROOTFS_PARTSIZE=${ROOTFS_PARTSIZE}")

make -C "${IB_DIR}" "${MAKE_ARGS[@]}"
echo "==> Twrt ImageBuilder [${DEVICE_ID}] 构建完成！输出目录: ${OUT_DIR}"
ls -lh "${OUT_DIR}"
