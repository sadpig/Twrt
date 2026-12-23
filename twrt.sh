#!/usr/bin/env bash
#====================================================================
# Twrt 多设备统一管理、巡检与构建入口 (twrt.sh)
# 支持设备清单由根目录 devices.json 统一定义（当前: r86s、openf50，易扩展新设备）
#
# 用法:
#   ./twrt.sh list                                         # 列出所有支持设备、包管理器与构建引擎
#   ./twrt.sh status [r86s_ip]                             # 一键巡检全部在线设备状态（R86S + OpenF50/U30 Air）
#   ./twrt.sh sync-upstream [--json]                       # 追踪官方 OpenWrt / PassWall / Vantage / mu300-linux 上游更新与补丁状态
#   ./twrt.sh bump-upstream [--branch X] [--rootfs Y] [--apply] # 校验并单点升级官方 OpenWrt 上游分支/小版本
#   ./twrt.sh promote <tag>                                # 将验证通过的 prerelease 灰度版本晋升为正式 Release
#   ./twrt.sh check                                        # 运行全仓库结构、语法与单元测试校验
#   ./twrt.sh build <device> [step]                        # 编译指定设备 (openwrt-source / openwrt-imagebuilder)
#   ./twrt.sh apply-live [IP]                              # 将 Twrt 加固、R86S 网卡调优与共享 PassWall 同步到在线 R86S
#   ./twrt.sh fix-passwall [IP|adb]                        # 推送共享 PassWall 自愈修复与国内直连基线到任意在线设备
#   ./twrt.sh update-rules [all|IP|adb]                    # 立即触发在线设备批量拉取最新国内与外企直连规则库 (chnlist/chnroute)
#   ./twrt.sh upgrade-pkgs [all|IP|adb] [--check]          # 在线跟随官方原版升级所有用户态 APK 软件包、PassWall 与 Vantage 主题
#   ./twrt.sh upgrade-router [IP] [IMG]                    # 将本地 UEFI 镜像上传并保留配置刷入 R86S
#   ./twrt.sh ota [all|r86s [IP]|openf50] [--check|--dry-run|--backup] # 全设备统一 OTA 升级（含 SHA-256 校验与本地配置备份）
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
print(f"{'ID':<12} {'架构':<10} {'包管理':<8} {'构建引擎':<20} {'默认IP':<15} {'Release前缀':<12} {'状态':<6} 设备名称")
print("-" * 104)
for d in data["devices"]:
    st = "启用" if d.get("enabled", True) else "停用"
    print(f"{d['id']:<12} {d['arch']:<10} {d.get('pkg_manager','apk'):<8} {d['engine']:<20} {d.get('default_ip','-'):<15} {d['release_prefix']:<12} {st:<6} {d['name']}")
PY
}

cmd_status() {
	local r86s_ip="${1:-192.168.11.1}"
	local router_pass="${ROUTER_PASS:-root}"

	echo "===================================================================="
	echo " Twrt 全设备在线健康巡检"
	echo "===================================================================="

	echo "[1] R86S (${r86s_ip})"
	if ping -c 1 -W 1000 "${r86s_ip}" >/dev/null 2>&1; then
		local r86s_out
		r86s_out="$(expect -c "
			set timeout 20
			spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${r86s_ip}\" {
				rev=\$(grep '^DISTRIB_REVISION=' /etc/openwrt_release 2>/dev/null | cut -d\"'\" -f2 || echo unknown)
				kern=\$(uname -r)
				pkg=\$(command -v apk >/dev/null 2>&1 && echo apk || echo opkg)
				cca=\$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo -)
				qd=\$(sysctl -n net.core.default_qdisc 2>/dev/null || echo -)
				epp=\$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null || echo -)
				pw_fix=\$([ -x /etc/rc.d/S90twrt-passwall-fix ] && echo S90_ON || echo OFF)
				pw_cnt=\$(ps w | grep -E '/tmp/etc/passwall/bin/' | grep -v grep | wc -l)
				echo \"STATUS_LINE|rev=\${rev}|kern=\${kern}|pkg=\${pkg}|net=\${cca}+\${qd}|epp=\${epp}|pw_fix=\${pw_fix}|pw_procs=\${pw_cnt}\"
			}
			expect \"*assword:*\" { send \"${router_pass}\r\" }
			expect eof
		" 2>/dev/null | tr -d '\r' | grep '^STATUS_LINE|' | tail -n 1 || true)"
		if [ -n "${r86s_out}" ]; then
			printf '%s\n' "${r86s_out}" | sed 's/^STATUS_LINE|/    在线 | /; s/|/  |  /g'
		else
			echo "    在线（SSH 采集超时）"
		fi
	else
		echo "    离线（${r86s_ip} 不可达）"
	fi

	echo "[2] OpenF50 / U30 Air / V50 (USB ADB)"
	if command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'; then
		adb shell '
			ver=$(cat /etc/openf50/image-version 2>/dev/null || echo unknown)
			kern=$(uname -r)
			pkg=$(command -v apk >/dev/null 2>&1 && echo apk || echo opkg)
			pw_fix=$([ -x /etc/rc.d/S90twrt-passwall-fix ] && echo S90_ON || echo OFF)
			pw_cnt=$(ps w | grep -E "/tmp/etc/passwall/bin/" | grep -v grep | wc -l)
			echo "    在线 | ver=${ver}  |  kern=${kern}  |  pkg=${pkg}  |  pw_fix=${pw_fix}  |  pw_procs=${pw_cnt}"
		' 2>/dev/null || echo "    ADB 已连接（命令采集失败）"
	else
		echo "    未连接（未检测到 ADB 设备）"
	fi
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
		openwrt-imagebuilder)
			exec "${ROOT_DIR}/scripts/build-openwrt-imagebuilder.sh" "${dev}"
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

backup_router_config() {
	local router_ip="$1"
	local router_pass="${ROUTER_PASS:-root}"
	local bkp_dir="${ROOT_DIR}/backups"
	local ts bkp_local
	mkdir -p "${bkp_dir}"
	ts="$(date +'%Y%m%d-%H%M%S')"
	bkp_local="${bkp_dir}/r86s-config-${ts}.tar.gz"
	echo "==> 正在从 root@${router_ip} 导出并拉取升级前配置备份至 ${bkp_local} ..."
	expect -c "
		log_user 0
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"sysupgrade -b /tmp/twrt-pre-ota-backup.tar.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}:/tmp/twrt-pre-ota-backup.tar.gz\" \"${bkp_local}\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"rm -f /tmp/twrt-pre-ota-backup.tar.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	[ -s "${bkp_local}" ] && echo "==> 配置备份完成: ${bkp_local} ($(du -h "${bkp_local}" | awk '{print $1}'))"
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
	local mode="upgrade"
	local do_backup=0
	shift 2>/dev/null || true

	case "${first}" in
		all|r86s|openf50)
			target_dev="${first}"
			;;
		--check)
			target_dev="r86s"
			mode="check"
			;;
		--dry-run)
			target_dev="r86s"
			mode="dry-run"
			;;
		--backup)
			target_dev="r86s"
			do_backup=1
			;;
		*)
			target_dev="r86s"
			router_ip="${first}"
			;;
	esac

	for arg in "$@"; do
		case "${arg}" in
			--check)   mode="check" ;;
			--dry-run) mode="dry-run" ;;
			--backup)  do_backup=1 ;;
			*)         router_ip="${arg}" ;;
		esac
	done

	if [ "${target_dev}" = "all" ]; then
		echo "==> 正在对所有已启用设备执行统一 OTA (${mode})..."
		local flag=""
		[ "${mode}" = "check" ] && flag="--check"
		[ "${mode}" = "dry-run" ] && flag="--dry-run"
		cmd_ota openf50 ${flag:+"${flag}"} || true
		echo ""
		cmd_ota r86s "${router_ip}" ${flag:+"${flag}"} $([ "${do_backup}" = "1" ] && echo "--backup")
		return 0
	fi

	if [ "${target_dev}" = "openf50" ]; then
		echo "==> [OpenF50] 检查/升级在线 ZTE F50 / U30 Air / V50 (ADB)..."
		if ! (command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'); then
			echo "    跳过: 未检测到已连接的 ADB 设备。"
			return 0
		fi
		case "${mode}" in
			check)
				adb shell "openf50-update check"
				;;
			dry-run)
				adb shell "openf50-update check && echo '[dry-run] 未执行刷机'"
				;;
			*)
				adb shell "openf50-update apply"
				;;
		esac
		return 0
	fi

	echo "==> [R86S] 从 sadpig/Twrt 获取最新 R86S x86_64 Release 固件..."
	local r86s_tag
	r86s_tag="$(gh api "repos/sadpig/Twrt/releases?per_page=30" --jq '[.[] | select(.draft == false and .prerelease == false) | select(.assets[]?.name | endswith("combined-efi.img.gz"))] | .[0].tag_name // empty')"
	if [ -z "${r86s_tag}" ]; then
		echo "错误: 未在 sadpig/Twrt 中找到 R86S (*-combined-efi.img.gz) 正式发布版本。" >&2
		exit 1
	fi
	echo "    云端最新 R86S 版本: ${r86s_tag}"
	if [ "${mode}" = "check" ]; then
		if ping -c 1 -W 1000 "${router_ip}" >/dev/null 2>&1; then
			local cur_rev
			cur_rev="$(expect -c "
				set timeout 15
				spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"grep '^DISTRIB_REVISION=' /etc/openwrt_release 2>/dev/null\"
				expect \"*assword:*\" { send \"${ROUTER_PASS:-root}\r\" }
				expect eof
			" 2>/dev/null | tr -d '\r' | sed -n "s/^DISTRIB_REVISION='\([^']*\)'$/\1/p" | tail -n 1 || true)"
			[ -n "${cur_rev}" ] && echo "    当前在线 R86S 版本: ${cur_rev}"
		fi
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

	if [ "${mode}" = "dry-run" ]; then
		echo "==> [dry-run] 已完成 R86S (${r86s_tag}) 下载与 SHA-256 校验，未上传刷机。"
		return 0
	fi

	[ "${do_backup}" = "1" ] && backup_router_config "${router_ip}"
	cmd_upgrade_router "${router_ip}" "${img_file}"
}

cmd_update_rules() {
	local target="${1:-all}"
	local router_pass="${ROUTER_PASS:-root}"

	if [ "${target}" = "all" ]; then
		cmd_update_rules 192.168.11.1 || true
		echo ""
		cmd_update_rules adb || true
		return 0
	fi

	if [ "${target}" = "adb" ]; then
		if ! (command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'); then
			echo "==> [OpenF50] 跳过规则更新: 未检测到 ADB 设备。"
			return 0
		fi
		echo "==> [OpenF50] 正在触发 ADB 设备批量更新 PassWall 国内与外企直连规则库..."
		adb shell 'lua /usr/share/passwall/rule_update.lua log "chnlist,chnroute,chnroute6,gfwlist" 1 && /etc/init.d/passwall restart >/dev/null 2>&1'
		echo "==> [OpenF50] 规则库更新与热重载完成！"
		return 0
	fi

	echo "==> [R86S] 正在触发 root@${target} 批量更新 PassWall 国内与外企直连规则库..."
	expect -c "
		set timeout 120
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target}\" {
			lua /usr/share/passwall/rule_update.lua log \"chnlist,chnroute,chnroute6,gfwlist\" 1
			/etc/init.d/passwall restart >/dev/null 2>&1
			wc -l /usr/share/passwall/rules/chnlist /usr/share/passwall/rules/chnroute
		}
		expect {
			\"*assword:*\" { send \"${router_pass}\r\"; exp_continue }
			eof
		}
	"
	echo "==> [R86S] 规则库更新与热重载完成！"
}

cmd_upgrade_pkgs() {
	local target="${1:-all}"
	local extra_flag="${2:-}"
	local router_pass="${ROUTER_PASS:-root}"
	local pkg_script="${ROOT_DIR}/shared/openwrt-common/files/usr/sbin/twrt-pkg-upgrade"

	case "${target}" in
		--check|-c)
			extra_flag="--check"
			target="all"
			;;
	esac

	if [ "${target}" = "all" ]; then
		cmd_upgrade_pkgs 192.168.11.1 "${extra_flag}" || true
		echo ""
		cmd_upgrade_pkgs adb "${extra_flag}" || true
		return 0
	fi

	if [ "${target}" = "adb" ]; then
		if ! (command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'); then
			echo "==> [OpenF50] 跳过官方软件包升级: 未检测到 ADB 设备。"
			return 0
		fi
		echo "==> [OpenF50] 正在向 ADB 设备同步 twrt-pkg-upgrade 并跟随官方原版检查/升级软件包..."
		adb push "${pkg_script}" /usr/sbin/twrt-pkg-upgrade >/dev/null
		adb shell "chmod +x /usr/sbin/twrt-pkg-upgrade && /usr/sbin/twrt-pkg-upgrade ${extra_flag}"
		return 0
	fi

	echo "==> [R86S] 正在向 root@${target} 同步 twrt-pkg-upgrade 并跟随官方原版检查/升级软件包..."
	expect -c "
		log_user 0
		set timeout 30
		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"${pkg_script}\" \"root@${target}:/usr/sbin/twrt-pkg-upgrade\"
		expect {
			\"*assword:*\" { send \"${router_pass}\r\"; exp_continue }
			eof
		}
	"
	expect -c "
		set timeout 180
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target}\" \"chmod +x /usr/sbin/twrt-pkg-upgrade && /usr/sbin/twrt-pkg-upgrade ${extra_flag}\"
		expect {
			\"*assword:*\" { send \"${router_pass}\r\"; exp_continue }
			eof
		}
	"
}

cmd_promote() {
	local tag="${1:?用法: $0 promote <release_tag>}"
	echo "==> 正在核查 sadpig/Twrt Release: ${tag} ..."
	gh release view "${tag}" --repo sadpig/Twrt --json tagName,isPrerelease,name >/dev/null
	local args=(--repo sadpig/Twrt --prerelease=false)
	case "${tag}" in
		v[0-9]*)
			echo "==> 识别为 OpenF50 发行版 (${tag})，晋升正式版并设为 Latest..."
			args+=(--latest)
			;;
		*)
			echo "==> 识别为单设备发行版 (${tag})，晋升正式版（不覆盖 OpenF50 Latest 指针）..."
			args+=(--latest=false)
			;;
	esac
	gh release edit "${tag}" "${args[@]}"
	echo "==> Release ${tag} 已正式晋升发布！"
}

case "${1:-help}" in
	list)           cmd_list ;;
	status)         cmd_status "${2:-192.168.11.1}" ;;
	sync-upstream)  exec "${ROOT_DIR}/scripts/sync-upstream.sh" "${2:-}" ;;
	bump-upstream)  shift; exec "${ROOT_DIR}/scripts/bump-upstream.sh" "$@" ;;
	promote)        cmd_promote "${2:-}" ;;
	check)          exec "${ROOT_DIR}/scripts/check-repo.sh" ;;
	build)          cmd_build "${2:-r86s}" "${3:-all}" ;;
	apply-live)     cmd_apply_live "${2:-192.168.11.1}" ;;
	fix-passwall)   cmd_fix_passwall "${2:-192.168.11.1}" ;;
	update-rules)   cmd_update_rules "${2:-all}" ;;
	upgrade-pkgs)   shift; cmd_upgrade_pkgs "$@" ;;
	upgrade-router) cmd_upgrade_router "${2:-192.168.11.1}" "${3:-}" ;;
	ota)            shift; cmd_ota "$@" ;;
	*)
		echo "Twrt 多设备统一管理脚本"
		echo "用法: $0 {list|status [IP]|sync-upstream [--json]|bump-upstream [--branch X] [--rootfs Y] [--apply]|promote <tag>|check|build <device> [step]|apply-live [IP]|fix-passwall [IP|adb]|update-rules [all|IP|adb]|upgrade-pkgs [all|IP|adb] [--check]|upgrade-router [IP] [IMG]|ota [all|r86s [IP]|openf50] [--check|--dry-run|--backup]}"
		exit 1
		;;
esac
