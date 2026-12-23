#!/usr/bin/env bash
#====================================================================
# Twrt 多设备统一管理与构建入口 (twrt.sh)
# 支持设备清单由根目录 devices.json 统一定义（当前: r86s、openf50，易扩展新设备）
#
# 用法:
#   ./twrt.sh list                       # 列出所有支持设备及构建引擎/OTA 规则
#   ./twrt.sh check                      # 运行全仓库语法校验、配置校验与单元测试
#   ./twrt.sh build <device> [step]      # 编译指定设备 (step: clone|prepare|menuconfig|compile|all)
#   ./twrt.sh apply-live [IP]            # 将 Twrt 加固、R86S 网卡调优与共享 PassWall 同步到在线 R86S (默认 192.168.11.1)
#   ./twrt.sh fix-passwall [IP|adb]      # 推送共享 PassWall 自愈修复与国内直连基线到任意在线设备 (R86S IP 或 OpenF50 adb)
#   ./twrt.sh upgrade-router [IP] [IMG]  # 将本地 UEFI 镜像上传并保留配置刷入 R86S
#   ./twrt.sh ota [r86s [IP]|openf50] [--check|--dry-run] # 统一 OTA 升级（支持 SHA-256 强校验与干跑预演）
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_COMMON="${ROOT_DIR}/shared/openwrt-common"
SHARED_PW="${ROOT_DIR}/shared/passwall"

cmd_list() {
	python3 - "${ROOT_DIR}/devices.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
up = data.get("upstream", {})
print(f"Twrt 仓库: {data['repo']}  (上游官方 OpenWrt: {up.get('repo', 'https://github.com/openwrt/openwrt')} @ {up.get('branch', 'openwrt-25.12')})\n")
print(f"{'ID':<12} {'架构':<10} {'包管理':<8} {'构建引擎':<16} {'默认IP':<15} {'Release前缀':<12} {'状态':<6} 设备名称")
print("-" * 100)
for d in data["devices"]:
    st = "启用" if d.get("enabled", True) else "停用"
    print(f"{d['id']:<12} {d['arch']:<10} {d.get('pkg_manager','apk'):<8} {d['engine']:<16} {d.get('default_ip','-'):<15} {d['release_prefix']:<12} {st:<6} {d['name']}")
PY
}

cmd_build() {
	local dev="${1:-r86s}"
	local step="${2:-all}"
	local engine
	engine="$(python3 - "${ROOT_DIR}/devices.json" "${dev}" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for d in data["devices"]:
    if d["id"] == sys.argv[2]:
        print(d["engine"])
        sys.exit(0)
sys.exit(1)
PY
	)" || {
		echo "错误: 未知设备 ID '${dev}'，请运行 ./twrt.sh list 查看所有支持设备。" >&2
		exit 1
	}

	case "${engine}" in
		openwrt-source)
			exec "${ROOT_DIR}/scripts/build-openwrt-source.sh" "${dev}" "${step}"
			;;
		openf50-rootfs)
			echo "==> OpenF50 本地/Docker 构建请使用 devices/openf50/tools/make-release.sh <TAG> 或在 GitHub Actions 运行 release-all.yml。"
			echo "    如需仅同步在线 U30 Air / F50 的 PassWall 修复，请直接运行: ./twrt.sh fix-passwall adb"
			;;
		*)
			echo "错误: 不支持的构建引擎 '${engine}'" >&2
			exit 1
			;;
	esac
}

cmd_apply_live() {
	local router_ip="${1:-192.168.11.1}"
	local router_pass="${ROUTER_PASS:-root}"
	local common_files="${SHARED_COMMON}/files"
	local r86s_files="${ROOT_DIR}/devices/r86s/files"

	echo "==> 正在将 Twrt 安全加固、R86S 网卡调优与共享 PassWall 自愈层同步至 root@${router_ip} ..."
	expect -c "
		log_user 0
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/hotplug.d/net\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${common_files}/etc/banner\" \
			\"root@${router_ip}:/etc/banner\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${common_files}/usr/sbin/twrt-upgrade\" \
			\"${r86s_files}/usr/sbin/twrt-nic-tune\" \
			\"${SHARED_PW}/twrt-passwall-fix\" \
			\"root@${router_ip}:/usr/sbin/\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${SHARED_PW}/passwall-defaults.sh\" \
			\"root@${router_ip}:/usr/lib/twrt/passwall-defaults.sh\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${r86s_files}/etc/hotplug.d/net/50-twrt-nic-tuning\" \
			\"root@${router_ip}:/etc/hotplug.d/net/50-twrt-nic-tuning\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${SHARED_PW}/twrt-passwall-fix.init\" \
			\"root@${router_ip}:/etc/init.d/twrt-passwall-fix\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${r86s_files}/etc/init.d/twrt-nic-tune\" \
			\"root@${router_ip}:/etc/init.d/twrt-nic-tune\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${common_files}/etc/uci-defaults/99-twrt-security\" \
			\"root@${router_ip}:/tmp/99-twrt-security\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	expect -c "
		set timeout 120
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" {
			chmod +x /usr/sbin/twrt-upgrade /usr/sbin/twrt-nic-tune /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/hotplug.d/net/50-twrt-nic-tuning /etc/init.d/twrt-nic-tune /etc/init.d/twrt-passwall-fix
			pw_cfg_before=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			pw_fix_out=\$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
			[ -n \"\$pw_fix_out\" ] && echo \"\$pw_fix_out\"
			sh /tmp/99-twrt-security
			rm -f /tmp/99-twrt-security
			pw_cfg_after=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			sed -i \"s/Kwrt/Twrt/g; s/kwrt/twrt/g; s/Kiddin\x27/Twrt/g\" /etc/openwrt_release /etc/os-release /usr/lib/os-release /etc/device_info /etc/banner 2>/dev/null || true
			sed -i \"s/menuentry \\\"Kwrt/menuentry \\\"Twrt/g\" /boot/grub/grub.cfg 2>/dev/null || true
			sed -i \"/openwrt\\.ai/d; /kiddin9\\/Kwrt/d; /t\\.me\\/opkwrt/d\" /www/luci-static/resources/view/status/include/10_system.js 2>/dev/null || true

			if command -v opkg >/dev/null 2>&1; then
				for svc in haproxy fastnet kulicloud linkease-app-entry quickstart startdhns upnpd miniupnpd aria2; do
					/etc/init.d/\$svc stop 2>/dev/null || true
					/etc/init.d/\$svc disable 2>/dev/null || true
				done
				opkg remove --force-depends \
					app-meta-fastnet luci-i18n-fastnet-zh-cn luci-app-fastnet fastnet \
					linkease-app-entry luci-lib-linkeaseauth \
					luci-app-kulicloud \
					luci-app-quickstart quickstart luci-app-istorex luci-app-store luci-mod-dashboard \
					haproxy luci-app-gpsysupgrade aria2-openssl \
					ruby-bigdecimal ruby-date ruby-digest ruby-enc ruby-io-nonblock ruby-io-wait \
					ruby-ipaddr ruby-openssl ruby-pstore ruby-psych ruby-socket ruby-stringio ruby-yaml \
					ruby libruby3.4 2>/dev/null || true
				rm -rf /etc/config/fastnet /etc/config/kulicloud /etc/config/quickstart /etc/config/istore /etc/config/istorex /etc/config/linkease_app_entry /etc/config/*-opkg /etc/config/*.backup /etc/nginx/*-opkg 2>/dev/null || true
				sed -i \"s/, kmod-hwmon-pwmfan//g; s/, kmod-nft-nat6//g\" /usr/lib/opkg/status 2>/dev/null || true
				if grep -A 3 \"^Package: smartdns\$\" /usr/lib/opkg/status 2>/dev/null | grep -q \"Version:.*_rc\"; then
					sed -i \"/^Package: smartdns\$/,/^$/d\" /usr/lib/opkg/status
					opkg install smartdns 2>/dev/null || true
				fi
			fi

			/etc/init.d/sysctl restart 2>/dev/null || true
			/etc/init.d/zram start 2>/dev/null || true
			/etc/init.d/system reload 2>/dev/null || true
			/etc/init.d/cron restart 2>/dev/null || true
			/etc/init.d/dropbear reload 2>/dev/null || true
			/etc/init.d/nginx reload 2>/dev/null || true
			/etc/init.d/dnsmasq reload 2>/dev/null || true
			/etc/init.d/firewall reload 2>/dev/null || true
			if { [ -n \"\$pw_fix_out\" ] || [ \"\$pw_cfg_before\" != \"\$pw_cfg_after\" ]; } && [ \"\$(uci -q get passwall.@global[0].enabled)\" = \"1\" ] && [ -x /etc/init.d/passwall ]; then
				/etc/init.d/passwall restart 2>/dev/null || true
			fi
			rm -rf /tmp/luci-*
		}
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	echo "==> 在线路由器 ${router_ip} 已同步为最新 Twrt 状态！"
}

cmd_fix_passwall() {
	local target="${1:-192.168.11.1}"
	local target_pass="${ROUTER_PASS:-root}"

	if [ "${target}" = "adb" ]; then
		echo "==> 正在通过 ADB 向在线 OpenF50 / U30 Air / V50 推送共享 PassWall 自愈修复与国内直连基线..."
		adb shell 'mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/uci-defaults /opt/openf50/bin'
		adb push "${SHARED_PW}/twrt-passwall-fix" /usr/sbin/twrt-passwall-fix
		adb push "${SHARED_PW}/twrt-passwall-fix.init" /etc/init.d/twrt-passwall-fix
		adb push "${SHARED_PW}/passwall-defaults.sh" /usr/lib/twrt/passwall-defaults.sh
		[ -f "${ROOT_DIR}/devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" ] && \
			adb push "${ROOT_DIR}/devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" /etc/uci-defaults/92-openf50-passwall
		[ -f "${ROOT_DIR}/devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" ] && \
			adb push "${ROOT_DIR}/devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" /opt/openf50/bin/openf50-update
		adb shell '
			chmod 755 /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix /etc/uci-defaults/92-openf50-passwall /opt/openf50/bin/openf50-update 2>/dev/null || true
			pw_cfg_before=$(md5sum /etc/config/passwall 2>/dev/null | awk "{print \$1}" || true)
			pw_fix_out=$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
			[ -n "$pw_fix_out" ] && echo "$pw_fix_out" || echo "[twrt-passwall-fix] PassWall 源码已是最新修复状态"
			/etc/init.d/twrt-passwall-fix enable 2>/dev/null || true
			/usr/lib/twrt/passwall-defaults.sh
			pw_cfg_after=$(md5sum /etc/config/passwall 2>/dev/null | awk "{print \$1}" || true)
			if { [ -n "$pw_fix_out" ] || [ "$pw_cfg_before" != "$pw_cfg_after" ]; } && [ "$(uci -q get passwall.@global[0].enabled)" = "1" ] && [ -x /etc/init.d/passwall ]; then
				/etc/init.d/passwall restart 2>/dev/null || true
			fi
		'
		echo "==> ADB 设备 PassWall 自愈修复与国内直连/海外全端口代理基线已就绪！"
		return 0
	fi

	echo "==> 正在向在线 OpenWrt 设备 root@${target} 推送共享 PassWall 自愈修复与国内直连基线..."
	expect -c "
		log_user 0
		set timeout 45
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target}\" \"mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${SHARED_PW}/twrt-passwall-fix\" \"root@${target}:/usr/sbin/twrt-passwall-fix\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${SHARED_PW}/twrt-passwall-fix.init\" \"root@${target}:/etc/init.d/twrt-passwall-fix\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${SHARED_PW}/passwall-defaults.sh\" \"root@${target}:/usr/lib/twrt/passwall-defaults.sh\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}
	"
	expect -c "
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target}\" {
			chmod +x /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix
			pw_cfg_before=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			pw_fix_out=\$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
			[ -n \"\$pw_fix_out\" ] && echo \"\$pw_fix_out\" || echo \"[twrt-passwall-fix] PassWall 源码已是最新修复状态\"
			/etc/init.d/twrt-passwall-fix enable 2>/dev/null || true
			/usr/lib/twrt/passwall-defaults.sh
			pw_cfg_after=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			for p in /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix; do
				grep -qxF \"\$p\" /etc/sysupgrade.conf 2>/dev/null || echo \"\$p\" >> /etc/sysupgrade.conf
			done
			if { [ -n \"\$pw_fix_out\" ] || [ \"\$pw_cfg_before\" != \"\$pw_cfg_after\" ]; } && [ \"\$(uci -q get passwall.@global[0].enabled)\" = \"1\" ] && [ -x /etc/init.d/passwall ]; then
				/etc/init.d/passwall restart 2>/dev/null || true
			fi
		}
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}
	"
	echo "==> 设备 ${target} 的 PassWall 自愈修复与国内直连/海外全端口代理基线已就绪！"
}

cmd_upgrade_router() {
	local router_ip="${1:-192.168.11.1}"
	local img_file="${2:-}"
	local router_pass="${ROUTER_PASS:-root}"
	local openwrt_dir="${OPENWRT_DIR:-${ROOT_DIR}/openwrt}"

	if [ -z "${img_file}" ]; then
		img_file="$(find "${openwrt_dir}/bin/targets" -type f -name "*-combined-efi.img.gz" 2>/dev/null | head -n 1 || true)"
	fi
	if [ -z "${img_file}" ] || [ ! -f "${img_file}" ]; then
		echo "错误: 未找到可刷写的固件文件 (*-combined-efi.img.gz)，请先编译或指定镜像路径。" >&2
		exit 1
	fi

	echo "==> 上传固件 $(basename "${img_file}") 到 root@${router_ip}:/tmp/firmware.img.gz ..."
	expect -c "
		set timeout 180
		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"${img_file}\" \"root@${router_ip}:/tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	echo "==> 校验固件完整性..."
	expect -c "
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"sysupgrade --test /tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	echo "==> 开始保留配置升级 (sysupgrade -v /tmp/firmware.img.gz)..."
	expect -c "
		set timeout 120
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"sysupgrade -v /tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	" || true
	echo "==> 路由器正在重启并完成升级，请等待约 60 秒后重连 ${router_ip}。"
}

cmd_ota() {
	local first="${1:-r86s}"
	local target_dev="r86s"
	local router_ip="192.168.11.1"
	local extra_flag=""

	case "${first}" in
		r86s)
			target_dev="r86s"
			router_ip="${2:-192.168.11.1}"
			extra_flag="${3:-}"
			;;
		openf50)
			target_dev="openf50"
			extra_flag="${2:-}"
			;;
		--check|--dry-run)
			target_dev="r86s"
			extra_flag="${first}"
			;;
		*)
			# 向后兼容 ./twrt.sh ota 192.168.11.1 [--dry-run]
			target_dev="r86s"
			router_ip="${first}"
			extra_flag="${2:-}"
			;;
	esac

	if [ "${target_dev}" = "openf50" ]; then
		echo "==> 正在通过 ADB 检查/升级在线 OpenF50 (ZTE F50 / U30 Air / V50)..."
		case "${extra_flag}" in
			--check)
				adb shell "openf50-update check"
				;;
			--dry-run)
				adb shell "openf50-update check && echo '[dry-run] 未执行刷机'"
				;;
			*)
				adb shell "openf50-update apply"
				;;
		esac
		return 0
	fi

	echo "==> 从 sadpig/Twrt 获取最新 R86S x86_64 Release 固件..."
	local r86s_tag
	r86s_tag="$(gh api "repos/sadpig/Twrt/releases?per_page=30" --jq '[.[] | select(.draft == false and .prerelease == false) | select(.assets[]?.name | endswith("combined-efi.img.gz"))] | .[0].tag_name // empty')"
	if [ -z "${r86s_tag}" ]; then
		echo "错误: 未在 sadpig/Twrt 中找到 R86S (*-combined-efi.img.gz) 正式发布版本。" >&2
		exit 1
	fi
	echo "==> 匹配到最新 R86S 发行版: ${r86s_tag}"
	if [ "${extra_flag}" = "--check" ]; then
		return 0
	fi

	local tmp_dir img_file sums_file img_name want_sha have_sha
	tmp_dir="$(mktemp -d -t twrt-ota)"
	trap 'rm -rf "${tmp_dir}"' RETURN

	gh release download "${r86s_tag}" --repo sadpig/Twrt --pattern "*-combined-efi.img.gz" --pattern "sha256sums" --dir "${tmp_dir}" --clobber
	img_file="$(find "${tmp_dir}" -maxdepth 1 -type f -name "*-combined-efi.img.gz" | head -n 1 || true)"
	sums_file="${tmp_dir}/sha256sums"
	if [ -z "${img_file}" ] || [ ! -f "${img_file}" ]; then
		echo "错误: 下载 *-combined-efi.img.gz 失败。" >&2
		exit 1
	fi
	img_name="$(basename "${img_file}")"
	if [ -f "${sums_file}" ]; then
		want_sha="$(awk -v f="${img_name}" '{ n=$2; sub(/^\*/, "", n); if (n == f) { print $1; exit } }' "${sums_file}")"
		have_sha="$( (shasum -a 256 "${img_file}" 2>/dev/null || sha256sum "${img_file}") | awk '{print $1}' )"
		if [ -z "${want_sha}" ] || [ "${have_sha}" != "${want_sha}" ]; then
			echo "错误: 本地 SHA-256 校验失败 (期望 ${want_sha:-NONE}，实际 ${have_sha})！" >&2
			exit 1
		fi
		echo "==> 本地 SHA-256 校验通过: ${have_sha}"
	fi

	if [ "${extra_flag}" = "--dry-run" ]; then
		echo "==> [dry-run] 已完成 R86S (${r86s_tag}) 下载与 SHA-256 校验，未上传刷机。"
		return 0
	fi

	cmd_upgrade_router "${router_ip}" "${img_file}"
}

case "${1:-help}" in
	list)           cmd_list ;;
	check)          exec "${ROOT_DIR}/scripts/check-repo.sh" ;;
	build)          cmd_build "${2:-r86s}" "${3:-all}" ;;
	apply-live)     cmd_apply_live "${2:-192.168.11.1}" ;;
	fix-passwall)   cmd_fix_passwall "${2:-192.168.11.1}" ;;
	upgrade-router) cmd_upgrade_router "${2:-192.168.11.1}" "${3:-}" ;;
	ota)            cmd_ota "${2:-r86s}" "${3:-}" "${4:-}" ;;
	*)
		echo "Twrt 多设备统一管理脚本"
		echo "用法: $0 {list|check|build <device> [step]|apply-live [IP]|fix-passwall [IP|adb]|upgrade-router [IP] [IMG]|ota [r86s [IP]|openf50] [--check|--dry-run]}"
		exit 1
		;;
esac
