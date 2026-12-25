#!/usr/bin/env bash
#====================================================================
# Twrt 多设备统一管理、巡检与构建入口 (twrt.sh)
# 支持设备清单由根目录 devices.json 统一定义（当前: r86s、openf50，易扩展新设备）
#
# 用法:
#   ./twrt.sh list                                         # 列出所有支持设备、包管理器与构建引擎
#   ./twrt.sh status [r86s_ip]                             # 一键巡检全部在线设备状态（R86S + OpenF50/U30 Air）
#   ./twrt.sh sync-upstream [--json]                       # 追踪官方 OpenWrt / PassWall / Vantage / Aurora / mu300-linux 上游状态
#   ./twrt.sh bump-upstream [--branch X] [--rootfs Y] [--apply] # 校验并单点升级官方 OpenWrt 上游分支/小版本
#   ./twrt.sh promote <tag>                                # 将验证通过的 prerelease 灰度版本晋升为正式 Release
#   ./twrt.sh check                                        # 运行全仓库结构、安全门禁、语法与单元测试校验
#   ./twrt.sh build <device> [step]                        # 编译指定设备 (openwrt-source / openwrt-imagebuilder)
#   ./twrt.sh apply-live [IP]                              # 将 Twrt 加固、R86S 网卡调优与共享层全套工具同步到在线 R86S
#   ./twrt.sh fix-passwall [IP|adb]                        # 推送共享 PassWall 自愈修复与国内/外企直连基线到任意在线设备
#   ./twrt.sh update-rules [all|IP|adb]                    # 立即触发在线设备批量拉取最新国内与外企直连规则库 (chnlist/chnroute)
#   ./twrt.sh upgrade-pkgs [all|IP|adb] [--check]          # 在线跟随官方原版升级所有用户态 APK 软件包、PassWall 与 Vantage 主题
#   ./twrt.sh upgrade-router [IP] [IMG]                    # 将本地 UEFI 镜像上传并保留配置刷入 R86S
#   ./twrt.sh ota [all|r86s [IP]|openf50] [--check|--dry-run|--backup] # 全设备统一 OTA 升级（含 SHA-256 校验与本地配置备份）
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_COMMON="${ROOT_DIR}/shared/openwrt-common"
SHARED_PW="${ROOT_DIR}/shared/passwall"

#--------------------------------------------------------------------
# 通用远程通信辅助函数（避免密码明文出现在子进程参数，统一错误处理）
#--------------------------------------------------------------------
adb_ready() {
	command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{found=1} END{exit !found}'
}

r_ssh() {
	local host="$1" timeout_sec="$2" cmd="$3"
	local pass="${ROUTER_PASS:-root}"
	TWRT_SSH_HOST="$host" TWRT_SSH_PASS="$pass" TWRT_SSH_TIMEOUT="$timeout_sec" TWRT_SSH_CMD="$cmd" expect -c '
		set timeout $env(TWRT_SSH_TIMEOUT)
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new "root@$env(TWRT_SSH_HOST)" $env(TWRT_SSH_CMD)
		expect {
			"*assword:*" { send "$env(TWRT_SSH_PASS)\r"; exp_continue }
			eof
		}
		lassign [wait] pid spawnid os_error value
		exit $value
	'
}

r_scp_put() {
	local host="$1" timeout_sec="$2" remote_path="$3"
	shift 3
	local pass="${ROUTER_PASS:-root}"
	local srcs
	srcs="$(printf '%s\n' "$@")"
	TWRT_SSH_PASS="$pass" TWRT_SSH_TIMEOUT="$timeout_sec" TWRT_SCP_SRCS="$srcs" TWRT_SCP_DST="root@${host}:${remote_path}" expect -c '
		log_user 0
		set timeout $env(TWRT_SSH_TIMEOUT)
		set files [split [string trimright $env(TWRT_SCP_SRCS) "\n"] "\n"]
		set cmd [concat [list scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new] $files [list $env(TWRT_SCP_DST)]]
		spawn {*}$cmd
		expect {
			"*assword:*" { send "$env(TWRT_SSH_PASS)\r"; exp_continue }
			eof
		}
		lassign [wait] pid spawnid os_error value
		exit $value
	'
}

r_scp_get() {
	local host="$1" timeout_sec="$2" remote_path="$3" local_path="$4"
	local pass="${ROUTER_PASS:-root}"
	TWRT_SSH_HOST="$host" TWRT_SSH_PASS="$pass" TWRT_SSH_TIMEOUT="$timeout_sec" TWRT_SCP_SRC="root@${host}:${remote_path}" TWRT_SCP_DST="$local_path" expect -c '
		log_user 0
		set timeout $env(TWRT_SSH_TIMEOUT)
		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new $env(TWRT_SCP_SRC) $env(TWRT_SCP_DST)
		expect {
			"*assword:*" { send "$env(TWRT_SSH_PASS)\r"; exp_continue }
			eof
		}
		lassign [wait] pid spawnid os_error value
		exit $value
	'
}

#--------------------------------------------------------------------
# 1. 设备清单与在线全设备健康巡检
#--------------------------------------------------------------------
cmd_list() {
	python3 - "${ROOT_DIR}/devices.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
up = data.get("upstream", {})
print(f"Twrt 仓库: {data['repo']}  (上游官方 OpenWrt: {up.get('repo', 'https://github.com/openwrt/openwrt')} @ {up.get('branch', 'openwrt-25.12')} / RootFS {up.get('rootfs_release', '-')})\n")
print(f"{'ID':<12} {'架构':<10} {'包管理':<8} {'构建引擎':<20} {'默认IP':<15} {'Release前缀':<12} {'状态':<6} 设备名称")
print("-" * 106)
for d in data["devices"]:
    st = "启用" if d.get("enabled", True) else "停用"
    print(f"{d['id']:<12} {d['arch']:<10} {d.get('pkg_manager','apk'):<8} {d['engine']:<20} {d.get('default_ip','-'):<15} {d['release_prefix']:<12} {st:<6} {d['name']}")
PY
}

cmd_status() {
	local r86s_ip="${1:-192.168.11.1}"
	local cudy_ip="${2:-192.168.76.1}"

	echo "===================================================================="
	echo " Twrt 全设备在线健康巡检"
	echo "===================================================================="

	_probe_openwrt_ssh() {
		local label="$1" ip="$2"
		echo "${label} (${ip})"
		if ping -c 1 -W 1000 "${ip}" >/dev/null 2>&1; then
			local probe out
			probe='
				rev=$(grep "^DISTRIB_REVISION=" /etc/openwrt_release 2>/dev/null | cut -d"'"'"'" -f2 || echo unknown)
				kern=$(uname -r)
				pkg=$(command -v apk >/dev/null 2>&1 && echo apk || echo opkg)
				if [ "$pkg" = "apk" ]; then
					pw_ver=$(apk list --installed --manifest luci-app-passwall 2>/dev/null | awk "NR==1{print \$2}")
				else
					pw_ver=$(opkg list-installed luci-app-passwall 2>/dev/null | awk "{print \$3}")
				fi
				chn=$(wc -l < /usr/share/passwall/rules/chnlist 2>/dev/null || echo 0)
				cca=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo -)
				qd=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo -)
				epp=$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null || echo -)
				pw_fix=$([ -x /etc/rc.d/S90twrt-passwall-fix ] && echo S90_ON || echo OFF)
				pw_cnt=$(ps w | grep -E "/tmp/etc/passwall/bin/" | grep -v grep | wc -l)
				nacre_st=$([ -x /usr/bin/nacre ] && { pgrep -f "/usr/bin/nacre" >/dev/null 2>&1 && echo "ON" || echo "OFF"; } || echo "-")
				echo "STATUS_LINE|rev=${rev}|kern=${kern}|pkg=${pkg}|pw=${pw_ver:-none}(${pw_cnt})|nacre=${nacre_st}|chn=${chn}|net=${cca}+${qd}|epp=${epp}|fix=${pw_fix}"
			'
			out="$(r_ssh "${ip}" 20 "${probe}" 2>/dev/null | tr -d '\r' | grep '^STATUS_LINE|' | tail -n 1 || true)"
			if [ -n "${out}" ]; then
				printf '%s\n' "${out}" | sed 's/^STATUS_LINE|/    在线 | /; s/|/  |  /g'
			else
				echo "    在线（SSH 采集超时）"
			fi
		else
			echo "    离线或不在当前网段（${ip} 不可达）"
		fi
	}

	_probe_openwrt_ssh "[1] R86S" "${r86s_ip}"
	_probe_openwrt_ssh "[2] Cudy BE3600 / TR3600 v1" "${cudy_ip}"

	echo "[3] OpenF50 / U30 Air / V50 (USB ADB)"
	if adb_ready; then
		adb shell '
			ver=$(cat /etc/openf50/image-version 2>/dev/null || echo unknown)
			kern=$(uname -r)
			pkg=$(command -v apk >/dev/null 2>&1 && echo apk || echo opkg)
			pw_ver=$(apk list --installed --manifest luci-app-passwall 2>/dev/null | awk "NR==1{print \$2}")
			chn=$(wc -l < /usr/share/passwall/rules/chnlist 2>/dev/null || echo 0)
			pw_fix=$([ -x /etc/rc.d/S90twrt-passwall-fix ] && echo S90_ON || echo OFF)
			pw_cnt=$(ps w | grep -E "/tmp/etc/passwall/bin/" | grep -v grep | wc -l)
			nacre_st=$([ -x /usr/bin/nacre ] && { pgrep -f "/usr/bin/nacre" >/dev/null 2>&1 && echo "ON" || echo "OFF"; } || echo "-")
			echo "    在线 | ver=${ver}  |  kern=${kern}  |  pkg=${pkg}  |  pw=${pw_ver:-none}(${pw_cnt})  |  nacre=${nacre_st}  |  chn=${chn}  |  fix=${pw_fix}"
		' 2>/dev/null || echo "    ADB 已连接（命令采集失败）"
	else
		echo "    未连接（未检测到 ADB 设备）"
	fi
}

#--------------------------------------------------------------------
# 2. 本地多引擎构建调度
#--------------------------------------------------------------------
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

#--------------------------------------------------------------------
# 3. 在线同步加固、PassWall 自愈、规则刷新与原版软件包升级
#--------------------------------------------------------------------
cmd_apply_live() {
	local first="${1:-r86s}"
	local dev_id="r86s"
	local router_ip="192.168.11.1"
	local common_files="${SHARED_COMMON}/files"

	case "${first}" in
		r86s)
			dev_id="r86s"
			router_ip="${2:-192.168.11.1}"
			;;
		cudy-tr3600)
			dev_id="cudy-tr3600"
			router_ip="${2:-192.168.76.1}"
			;;
		*)
			dev_id="r86s"
			router_ip="${first}"
			;;
	esac

	local dev_files="${ROOT_DIR}/devices/${dev_id}/files"
	echo "==> 正在将 Twrt 安全加固、设备 [${dev_id}] 专属优化与共享层全套工具同步至 root@${router_ip} ..."
	r_ssh "${router_ip}" 30 "mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/hotplug.d/net /etc/apk/keys" >/dev/null
	r_scp_put "${router_ip}" 30 "/etc/banner" "${common_files}/etc/banner"
	r_scp_put "${router_ip}" 30 "/etc/apk/keys/openwrt-passwall-build.pem" "${common_files}/etc/apk/keys/openwrt-passwall-build.pem"
	r_scp_put "${router_ip}" 30 "/usr/sbin/" \
		"${common_files}/usr/sbin/twrt-upgrade" \
		"${common_files}/usr/sbin/twrt-pkg-upgrade" \
		"${SHARED_PW}/twrt-passwall-fix"
	r_scp_put "${router_ip}" 30 "/usr/lib/twrt/passwall-defaults.sh" "${SHARED_PW}/passwall-defaults.sh"
	r_scp_put "${router_ip}" 30 "/etc/init.d/twrt-passwall-fix" "${SHARED_PW}/twrt-passwall-fix.init"
	r_scp_put "${router_ip}" 30 "/tmp/99-twrt-security" "${common_files}/etc/uci-defaults/99-twrt-security"

	local dev_rel_pref="r86s-v"
	local dev_asset_suf="combined-efi.img.gz"
	local extra_uci=""
	if [ "${dev_id}" = "cudy-tr3600" ]; then
		dev_rel_pref="cudy-tr3600-v"
		dev_asset_suf="cudy_tr3600-v1-squashfs-sysupgrade.bin"
		r_scp_put "${router_ip}" 30 "/usr/sbin/be3600-optimize" "${dev_files}/usr/sbin/be3600-optimize"
		r_scp_put "${router_ip}" 30 "/etc/hotplug.d/net/99-be3600-flowtable" "${dev_files}/etc/hotplug.d/net/99-be3600-flowtable"
		r_scp_put "${router_ip}" 30 "/tmp/99-z-cudy-tr3600" "${dev_files}/etc/uci-defaults/99-z-cudy-tr3600"
		extra_uci="sh /tmp/99-z-cudy-tr3600; rm -f /tmp/99-z-cudy-tr3600;"
	else
		r_scp_put "${router_ip}" 30 "/usr/sbin/twrt-nic-tune" "${dev_files}/usr/sbin/twrt-nic-tune"
		r_scp_put "${router_ip}" 30 "/etc/hotplug.d/net/50-twrt-nic-tuning" "${dev_files}/etc/hotplug.d/net/50-twrt-nic-tuning"
		r_scp_put "${router_ip}" 30 "/etc/init.d/twrt-nic-tune" "${dev_files}/etc/init.d/twrt-nic-tune"
	fi

	local apply_cmd="
		chmod +x /usr/sbin/twrt-upgrade /usr/sbin/twrt-pkg-upgrade /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix /usr/sbin/twrt-nic-tune /usr/sbin/be3600-optimize /etc/hotplug.d/net/* /etc/init.d/twrt-nic-tune 2>/dev/null || true
		printf \"TWRT_DEVICE_ID='${dev_id}'\nTWRT_RELEASE_PREFIX='${dev_rel_pref}'\nTWRT_ASSET_SUFFIX='${dev_asset_suf}'\n\" > /etc/twrt-device
		pw_cfg_before=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
		pw_fix_out=\$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
		[ -n \"\$pw_fix_out\" ] && echo \"\$pw_fix_out\"
		sh /tmp/99-twrt-security
		rm -f /tmp/99-twrt-security
		${extra_uci}
		pw_cfg_after=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)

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
	"
	r_ssh "${router_ip}" 120 "${apply_cmd}"
	echo "==> 在线设备 [${dev_id}] (${router_ip}) 已同步为最新 Twrt 状态！"
}

cmd_fix_passwall() {
	local target="${1:-192.168.11.1}"

	if [ "${target}" = "adb" ]; then
		if ! adb_ready; then
			echo "错误: 未检测到已连接的 ADB 设备。" >&2
			exit 1
		fi
		echo "==> 正在通过 ADB 向在线 OpenF50 / U30 Air / V50 推送共享 PassWall 自愈修复与国内/外企直连基线..."
		adb shell 'mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/uci-defaults /opt/openf50/bin'
		adb push "${SHARED_PW}/twrt-passwall-fix" /usr/sbin/twrt-passwall-fix >/dev/null
		adb push "${SHARED_PW}/twrt-passwall-fix.init" /etc/init.d/twrt-passwall-fix >/dev/null
		adb push "${SHARED_PW}/passwall-defaults.sh" /usr/lib/twrt/passwall-defaults.sh >/dev/null
		adb push "${SHARED_COMMON}/files/usr/sbin/twrt-pkg-upgrade" /usr/sbin/twrt-pkg-upgrade >/dev/null
		[ -f "${ROOT_DIR}/devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" ] && \
			adb push "${ROOT_DIR}/devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" /etc/uci-defaults/92-openf50-passwall >/dev/null
		[ -f "${ROOT_DIR}/devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" ] && \
			adb push "${ROOT_DIR}/devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" /opt/openf50/bin/openf50-update >/dev/null
		adb shell '
			chmod 755 /usr/sbin/twrt-passwall-fix /usr/sbin/twrt-pkg-upgrade /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix /etc/uci-defaults/92-openf50-passwall /opt/openf50/bin/openf50-update 2>/dev/null || true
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
		echo "==> ADB 设备 PassWall 自愈修复与国内/外企直连基线已就绪！"
		return 0
	fi

	echo "==> 正在向在线 OpenWrt 设备 root@${target} 推送共享 PassWall 自愈修复与国内/外企直连基线..."
	r_ssh "${target}" 30 "mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d" >/dev/null
	r_scp_put "${target}" 30 "/usr/sbin/twrt-passwall-fix" "${SHARED_PW}/twrt-passwall-fix"
	r_scp_put "${target}" 30 "/etc/init.d/twrt-passwall-fix" "${SHARED_PW}/twrt-passwall-fix.init"
	r_scp_put "${target}" 30 "/usr/lib/twrt/passwall-defaults.sh" "${SHARED_PW}/passwall-defaults.sh"

	local fix_cmd='
		chmod +x /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix
		pw_cfg_before=$(md5sum /etc/config/passwall 2>/dev/null | awk "{print \$1}" || true)
		pw_fix_out=$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
		[ -n "$pw_fix_out" ] && echo "$pw_fix_out" || echo "[twrt-passwall-fix] PassWall 源码已是最新修复状态"
		/etc/init.d/twrt-passwall-fix enable 2>/dev/null || true
		/usr/lib/twrt/passwall-defaults.sh
		pw_cfg_after=$(md5sum /etc/config/passwall 2>/dev/null | awk "{print \$1}" || true)
		for p in /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/init.d/twrt-passwall-fix; do
			grep -qxF "$p" /etc/sysupgrade.conf 2>/dev/null || echo "$p" >> /etc/sysupgrade.conf
		done
		if { [ -n "$pw_fix_out" ] || [ "$pw_cfg_before" != "$pw_cfg_after" ]; } && [ "$(uci -q get passwall.@global[0].enabled)" = "1" ] && [ -x /etc/init.d/passwall ]; then
			/etc/init.d/passwall restart 2>/dev/null || true
		fi
	'
	r_ssh "${target}" 60 "${fix_cmd}"
	echo "==> 设备 ${target} 的 PassWall 自愈修复与国内/外企直连基线已就绪！"
}

cmd_update_rules() {
	local target="${1:-all}"

	if [ "${target}" = "all" ]; then
		ping -c 1 -W 1000 192.168.11.1 >/dev/null 2>&1 && { cmd_update_rules 192.168.11.1 || true; echo ""; }
		ping -c 1 -W 1000 192.168.76.1 >/dev/null 2>&1 && { cmd_update_rules 192.168.76.1 || true; echo ""; }
		cmd_update_rules adb || true
		return 0
	fi

	if [ "${target}" = "adb" ]; then
		if ! adb_ready; then
			echo "==> [OpenF50] 跳过规则更新: 未检测到 ADB 设备。"
			return 0
		fi
		echo "==> [OpenF50] 正在触发 ADB 设备批量更新 PassWall 国内与外企直连规则库..."
		adb shell 'lua /usr/share/passwall/rule_update.lua log "chnlist,chnroute,chnroute6,gfwlist" 1 && /etc/init.d/passwall restart >/dev/null 2>&1 && wc -l /usr/share/passwall/rules/chnlist /usr/share/passwall/rules/chnroute'
		echo "==> [OpenF50] 规则库更新与热重载完成！"
		return 0
	fi

	echo "==> [R86S] 正在触发 root@${target} 批量更新 PassWall 国内与外企直连规则库..."
	r_ssh "${target}" 120 'lua /usr/share/passwall/rule_update.lua log "chnlist,chnroute,chnroute6,gfwlist" 1 && /etc/init.d/passwall restart >/dev/null 2>&1 && wc -l /usr/share/passwall/rules/chnlist /usr/share/passwall/rules/chnroute'
	echo "==> [R86S] 规则库更新与热重载完成！"
}

cmd_upgrade_pkgs() {
	local target="${1:-all}"
	local extra_flag="${2:-}"
	local pkg_script="${SHARED_COMMON}/files/usr/sbin/twrt-pkg-upgrade"

	case "${target}" in
		--check|-c)
			extra_flag="--check"
			target="all"
			;;
	esac

	if [ "${target}" = "all" ]; then
		ping -c 1 -W 1000 192.168.11.1 >/dev/null 2>&1 && { cmd_upgrade_pkgs 192.168.11.1 "${extra_flag}" || true; echo ""; }
		ping -c 1 -W 1000 192.168.76.1 >/dev/null 2>&1 && { cmd_upgrade_pkgs 192.168.76.1 "${extra_flag}" || true; echo ""; }
		cmd_upgrade_pkgs adb "${extra_flag}" || true
		return 0
	fi

	if [ "${target}" = "adb" ]; then
		if ! adb_ready; then
			echo "==> [OpenF50] 跳过官方软件包升级: 未检测到 ADB 设备。"
			return 0
		fi
		echo "==> [OpenF50] 正在向 ADB 设备同步 twrt-pkg-upgrade 并跟随官方原版检查/升级软件包..."
		adb push "${pkg_script}" /usr/sbin/twrt-pkg-upgrade >/dev/null
		adb shell "chmod +x /usr/sbin/twrt-pkg-upgrade && /usr/sbin/twrt-pkg-upgrade ${extra_flag}"
		return 0
	fi

	echo "==> [R86S] 正在向 root@${target} 同步 twrt-pkg-upgrade 并跟随官方原版检查/升级软件包..."
	r_scp_put "${target}" 30 "/usr/sbin/twrt-pkg-upgrade" "${pkg_script}"
	r_ssh "${target}" 180 "chmod +x /usr/sbin/twrt-pkg-upgrade && /usr/sbin/twrt-pkg-upgrade ${extra_flag}"
}

#--------------------------------------------------------------------
# 4. 配置备份、本地镜像刷机、全设备统一 OTA 与灰度晋升
#--------------------------------------------------------------------
backup_router_config() {
	local router_ip="$1"
	local bkp_dir="${ROOT_DIR}/backups"
	local ts bkp_local
	mkdir -p "${bkp_dir}"
	ts="$(date +'%Y%m%d-%H%M%S')"
	bkp_local="${bkp_dir}/twrt-config-${router_ip}-${ts}.tar.gz"
	echo "==> 正在从 root@${router_ip} 导出并拉取升级前配置备份至 ${bkp_local} ..."
	r_ssh "${router_ip}" 60 "sysupgrade -b /tmp/twrt-pre-ota-backup.tar.gz" >/dev/null
	r_scp_get "${router_ip}" 60 "/tmp/twrt-pre-ota-backup.tar.gz" "${bkp_local}"
	r_ssh "${router_ip}" 30 "rm -f /tmp/twrt-pre-ota-backup.tar.gz" >/dev/null || true
	[ -s "${bkp_local}" ] && echo "==> 配置备份完成: ${bkp_local} ($(du -h "${bkp_local}" | awk '{print $1}'))"
}

cmd_upgrade_router() {
	local router_ip="${1:-192.168.11.1}"
	local img_file="${2:-}"
	local openwrt_dir="${OPENWRT_DIR:-${ROOT_DIR}/openwrt}"

	if [ -z "${img_file}" ]; then
		img_file="$(find "${openwrt_dir}/bin/targets" -type f -name "*-combined-efi.img.gz" 2>/dev/null | head -n 1 || true)"
	fi
	if [ -z "${img_file}" ] || [ ! -f "${img_file}" ]; then
		echo "错误: 未找到可刷写的固件文件 (*-combined-efi.img.gz)，请先编译或指定镜像路径。" >&2
		exit 1
	fi

	local remote_img="/tmp/$(basename "${img_file}")"
	echo "==> 上传固件 $(basename "${img_file}") 到 root@${router_ip}:${remote_img} ..."
	r_scp_put "${router_ip}" 180 "${remote_img}" "${img_file}"
	echo "==> 校验固件完整性..."
	r_ssh "${router_ip}" 60 "sysupgrade --test \"${remote_img}\""
	echo "==> 开始保留配置升级 (sysupgrade -v ${remote_img})..."
	r_ssh "${router_ip}" 120 "sysupgrade -v \"${remote_img}\"" || true
	echo "==> 路由器正在重启并完成升级，请等待约 60 秒后重连 ${router_ip}。"
}

cmd_ota() {
	local first="${1:-r86s}"
	local target_dev="r86s"
	local router_ip=""
	local mode="upgrade"
	local do_backup=0
	shift 2>/dev/null || true

	case "${first}" in
		all|r86s|cudy-tr3600|openf50) target_dev="${first}" ;;
		--check)          target_dev="r86s"; mode="check" ;;
		--dry-run)        target_dev="r86s"; mode="dry-run" ;;
		--backup)         target_dev="r86s"; do_backup=1 ;;
		*)                target_dev="r86s"; router_ip="${first}" ;;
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
		local extra_flags=()
		[ "${mode}" = "check" ] && extra_flags+=(--check)
		[ "${mode}" = "dry-run" ] && extra_flags+=(--dry-run)
		[ "${do_backup}" = "1" ] && extra_flags+=(--backup)
		echo "===================================================================="
		echo " Twrt 全设备统一 OTA（模式: ${mode}）"
		echo "===================================================================="
		echo ""
		echo ">>> [1/3] OpenF50 / U30 Air / V50 (ADB)"
		if adb_ready; then
			cmd_ota openf50 "${extra_flags[@]}" || true
		else
			echo "    跳过: 未检测到已连接的 ADB 设备。"
		fi
		echo ""
		echo ">>> [2/3] R86S (${router_ip:-192.168.11.1})"
		if ping -c 1 -W 1000 "${router_ip:-192.168.11.1}" >/dev/null 2>&1; then
			cmd_ota r86s "${router_ip:-192.168.11.1}" "${extra_flags[@]}" || true
		else
			echo "    跳过: ${router_ip:-192.168.11.1} 当前不可达。"
		fi
		echo ""
		echo ">>> [3/3] Cudy BE3600 / TR3600 v1 (192.168.76.1)"
		if ping -c 1 -W 1000 "192.168.76.1" >/dev/null 2>&1; then
			cmd_ota cudy-tr3600 "192.168.76.1" "${extra_flags[@]}" || true
		else
			echo "    跳过: 192.168.76.1 当前不可达（不在当前网段）。"
		fi
		return 0
	fi

	if [ "${target_dev}" = "openf50" ]; then
		if [ "${mode}" = "check" ] || [ "${mode}" = "dry-run" ]; then
			echo "==> 正在检查在线 OpenF50 (ADB) 更新状态..."
			adb shell "openf50-update check"
		else
			echo "==> 正在触发在线 OpenF50 (ADB) 拉取 sadpig/Twrt 最新 Release 并执行保留配置升级..."
			adb shell "openf50-update apply --yes"
		fi
		return 0
	fi

	# 从 devices.json 动态解析目标 OpenWrt 设备的默认 IP、Release 前缀与镜像匹配模式
	local dev_meta dev_ip dev_pref dev_pat dev_suf
	dev_meta="$(python3 - "${ROOT_DIR}/devices.json" "${target_dev}" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for d in data["devices"]:
    if d["id"] == sys.argv[2]:
        print(f"{d.get('default_ip','192.168.11.1')}\t{d['release_prefix']}\t{d['asset_pattern']}")
        sys.exit(0)
sys.exit(1)
PY
	)" || {
		echo "错误: devices.json 中未注册设备 '${target_dev}'。" >&2
		exit 1
	}
	dev_ip="$(printf '%s' "${dev_meta}" | awk -F '\t' '{print $1}')"
	dev_pref="$(printf '%s' "${dev_meta}" | awk -F '\t' '{print $2}')"
	dev_pat="$(printf '%s' "${dev_meta}" | awk -F '\t' '{print $3}')"
	dev_suf="${dev_pat#\*}"
	router_ip="${router_ip:-${dev_ip}}"

	echo "==> 正在查询 sadpig/Twrt 设备 [${target_dev}] 最新 Release (前缀=${dev_pref}, 资产=${dev_pat})..."
	local rel_tag
	rel_tag="$(gh api "repos/sadpig/Twrt/releases?per_page=30" 2>/dev/null | jq -r --arg p "${dev_pref}" --arg s "${dev_suf}" '[.[] | select((.draft|not) and (.prerelease|not) and (.tag_name | startswith($p)) and ([.assets[].name | endswith($s)] | any))][0].tag_name' 2>/dev/null || true)"
	if [ -z "${rel_tag}" ] || [ "${rel_tag}" = "null" ]; then
		echo "错误: 未找到可用的 [${target_dev}] Release（需含 ${dev_pat} 资产）。" >&2
		exit 1
	fi
	echo "==> 云端最新 [${target_dev}] Release: ${rel_tag}"

	if [ "${mode}" = "check" ]; then
		r_ssh "${router_ip}" 20 'echo "    路由器当前版本: $(grep ^DISTRIB_REVISION= /etc/openwrt_release 2>/dev/null | cut -d"'\''" -f2 || echo unknown)"' || true
		return 0
	fi

	local tmpdir img_file sums_file img_name want_sha have_sha
	tmpdir="$(mktemp -d)"
	trap 'rm -rf "${tmpdir}"' EXIT

	echo "==> 正在下载 ${rel_tag} 固件镜像与 sha256sums..."
	gh release download "${rel_tag}" --repo sadpig/Twrt -D "${tmpdir}" -p "${dev_pat}" -p "sha256sums"
	img_file="$(find "${tmpdir}" -maxdepth 1 -type f -name "${dev_pat}" | head -n 1 || true)"
	sums_file="${tmpdir}/sha256sums"
	if [ -z "${img_file}" ] || [ ! -s "${img_file}" ]; then
		echo "错误: 下载 [${target_dev}] 固件失败。" >&2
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
		echo "==> [dry-run] 已完成 [${target_dev}] (${rel_tag}) 下载与 SHA-256 校验，未上传刷机。"
		return 0
	fi

	[ "${do_backup}" = "1" ] && backup_router_config "${router_ip}"
	cmd_upgrade_router "${router_ip}" "${img_file}"
}

cmd_promote() {
	local tag="${1:?用法: $0 promote <release_tag>}"
	echo "==> 正在核查 sadpig/Twrt Release: ${tag} ..."
	gh release view "${tag}" --repo sadpig/Twrt --json tagName,isPrerelease,name >/dev/null
	local args=(--repo sadpig/Twrt --prerelease=false)
	case "${tag}" in
		openf50-v[0-9]*|v[0-9]*)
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
	apply-live)     shift; cmd_apply_live "$@" ;;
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
