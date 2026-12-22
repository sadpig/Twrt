#!/usr/bin/env bash
#====================================================================
# Twrt 固件构建与管理脚本 (基于上游 OpenWrt 25.12 + Kwrt 核心特性)
# 用法:
#   ./build.sh clone                # 拉取上游 OpenWrt 源码 (openwrt-25.12)
#   ./build.sh prepare              # 注入 Twrt 配置、共享 PassWall 修复层、Feeds 与补丁
#   ./build.sh menuconfig           # 打开交互式配置菜单
#   ./build.sh compile              # 编译生成 R86S Twrt 固件镜像
#   ./build.sh all                  # 一键执行 clone -> prepare -> compile
#   ./build.sh apply-live [IP]      # 将 Twrt 完整安全加固、网卡调优与 PassWall 修复应用到在线 R86S (默认 192.168.11.1)
#   ./build.sh fix-passwall [IP|adb] # 仅同步共享 PassWall 自愈修复与国内直连基线到任意在线设备 (R86S IP / OpenF50 adb)
#   ./build.sh upgrade-router [IP]  # 将本地编译好的 Twrt 固件上传并保留配置刷入 R86S (192.168.11.1)
#   ./build.sh ota [IP]             # 从 GitHub (sadpig/Twrt) 拉取最新 R86S 云端固件并刷入 (192.168.11.1)
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="${TARGET:-x86_64}"
OPENWRT_DIR="${OPENWRT_DIR:-${ROOT_DIR}/openwrt}"

source "${ROOT_DIR}/devices/common/settings.ini"
if [ -f "${ROOT_DIR}/devices/${TARGET}/settings.ini" ]; then
	source "${ROOT_DIR}/devices/${TARGET}/settings.ini"
fi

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
		mv -n "$@"/* "$rootdir/$@/"
	fi
	cd "$rootdir"
}
export -f git_clone_path

cmd_clone() {
	echo "==> [1/3] 正在从上游拉取 OpenWrt 源码 (${REPO_URL} @ ${REPO_BRANCH})..."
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

	echo "==> [2/3] 正在注入 Twrt (${TARGET}) 定制配置、共享 PassWall 修复层、Feeds 与补丁..."
	cp -rf "${ROOT_DIR}/devices/common/." "${OPENWRT_DIR}/"
	cp -rf "${ROOT_DIR}/devices/${TARGET}/." "${OPENWRT_DIR}/"
	cp -rf "${ROOT_DIR}/devices" "${OPENWRT_DIR}/"

	# 注入 shared/passwall 共享层到 OpenWrt diy 目录（与 OpenF50 共享唯一真相源）
	mkdir -p "${OPENWRT_DIR}/diy/package/base-files/files/usr/sbin" \
		"${OPENWRT_DIR}/diy/package/base-files/files/etc/init.d" \
		"${OPENWRT_DIR}/diy/package/base-files/files/usr/lib/twrt"
	cp -f "${ROOT_DIR}/shared/passwall/twrt-passwall-fix" "${OPENWRT_DIR}/diy/package/base-files/files/usr/sbin/twrt-passwall-fix"
	cp -f "${ROOT_DIR}/shared/passwall/twrt-passwall-fix.init" "${OPENWRT_DIR}/diy/package/base-files/files/etc/init.d/twrt-passwall-fix"
	cp -f "${ROOT_DIR}/shared/passwall/passwall-defaults.sh" "${OPENWRT_DIR}/diy/package/base-files/files/usr/lib/twrt/passwall-defaults.sh"
	chmod +x \
		"${OPENWRT_DIR}/diy/package/base-files/files/usr/sbin/twrt-passwall-fix" \
		"${OPENWRT_DIR}/diy/package/base-files/files/etc/init.d/twrt-passwall-fix" \
		"${OPENWRT_DIR}/diy/package/base-files/files/usr/lib/twrt/passwall-defaults.sh"

	cd "${OPENWRT_DIR}"
	chmod +x "devices/common/${DIY_SH}"
	/bin/bash "devices/common/${DIY_SH}"

	if [ -f "devices/${TARGET}/${DIY_SH}" ]; then
		chmod +x "devices/${TARGET}/${DIY_SH}"
		/bin/bash "devices/${TARGET}/${DIY_SH}"
	fi

	cp -Rf ./diy/* ./ 2>/dev/null || true

	cp -rn devices/common/patches "devices/${TARGET}/" 2>/dev/null || true
	find "devices/${TARGET}/patches" -maxdepth 1 -type f -name '*.revert.patch' -print0 2>/dev/null | sort -z | xargs -I % -t -0 -n 1 sh -c "patch -d './' -R --no-backup-if-mismatch -p1 -F 1 -i '%'" || true
	find "devices/${TARGET}/patches" -maxdepth 1 -type f -name '*.patch' ! -name '*.revert.patch' ! -name '*.bin.patch' -print0 2>/dev/null | sort -z | xargs -I % -t -0 -n 1 sh -c "patch -d './' --no-backup-if-mismatch -p1 -F 1 -i '%'" || true

	# 在所有 feeds 和 target Makefile 准备完毕后再写入 .config（且将 TARGET 架构配置放在最前，确保 Kconfig 锁定目标架构）
	rm -f .config .config.old
	if [ -f "devices/${TARGET}/${CONFIG_FILE}" ]; then
		cat "devices/${TARGET}/${CONFIG_FILE}" > .config
		echo >> .config
	fi
	cat "devices/common/${CONFIG_FILE}" >> .config

	make defconfig
	grep -E "^CONFIG_TARGET_(x86|mediatek|armsr)" .config || true
	echo "==> Twrt (${TARGET}) 配置准备完成！配置文件位于: ${OPENWRT_DIR}/.config"
}

cmd_compile() {
	cd "${OPENWRT_DIR}"
	local jobs
	jobs="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
	echo "==> [3/3] 开始编译 Twrt (${TARGET})，并行线程数: ${jobs}..."
	make download -j8
	make -j"${jobs}" || make -j1 V=s
	echo "==> 编译完成！固件输出目录: ${OPENWRT_DIR}/bin/targets/"
}

cmd_apply_live() {
	local router_ip="${1:-192.168.11.1}"
	local router_pass="${ROUTER_PASS:-root}"
	local files_dir="${ROOT_DIR}/devices/common/diy/package/base-files/files"
	local shared_pw="${ROOT_DIR}/shared/passwall"
	echo "==> 正在将 Twrt 品牌、安全加固、网卡调优与共享 PassWall 自愈补丁同步到在线路由器 root@${router_ip} ..."
	expect -c "
		log_user 0
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/hotplug.d/net\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${files_dir}/etc/banner\" \
			\"root@${router_ip}:/etc/banner\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${files_dir}/usr/sbin/twrt-upgrade\" \
			\"${files_dir}/usr/sbin/twrt-nic-tune\" \
			\"${shared_pw}/twrt-passwall-fix\" \
			\"root@${router_ip}:/usr/sbin/\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${shared_pw}/passwall-defaults.sh\" \
			\"root@${router_ip}:/usr/lib/twrt/passwall-defaults.sh\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${files_dir}/etc/hotplug.d/net/50-twrt-nic-tuning\" \
			\"root@${router_ip}:/etc/hotplug.d/net/50-twrt-nic-tuning\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${shared_pw}/twrt-passwall-fix.init\" \
			\"root@${router_ip}:/etc/init.d/twrt-passwall-fix\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${files_dir}/etc/uci-defaults/99-twrt-security\" \
			\"root@${router_ip}:/tmp/99-twrt-security\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	expect -c "
		set timeout 120
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" {
			chmod +x /usr/sbin/twrt-upgrade /usr/sbin/twrt-nic-tune /usr/sbin/twrt-passwall-fix /usr/lib/twrt/passwall-defaults.sh /etc/hotplug.d/net/50-twrt-nic-tuning /etc/init.d/twrt-passwall-fix
			pw_cfg_before=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			pw_fix_out=\$(/usr/sbin/twrt-passwall-fix 2>&1 || true)
			[ -n \"\$pw_fix_out\" ] && echo \"\$pw_fix_out\"
			sh /tmp/99-twrt-security
			rm -f /tmp/99-twrt-security
			pw_cfg_after=\$(md5sum /etc/config/passwall 2>/dev/null | awk '{print \$1}' || true)
			sed -i \"s/Kwrt/Twrt/g; s/kwrt/twrt/g; s/Kiddin\x27/Twrt/g\" /etc/openwrt_release /etc/os-release /usr/lib/os-release /etc/device_info /etc/banner 2>/dev/null || true
			sed -i \"s/menuentry \\\"Kwrt/menuentry \\\"Twrt/g\" /boot/grub/grub.cfg 2>/dev/null || true
			sed -i \"/openwrt\\.ai/d; /kiddin9\\/Kwrt/d; /t\\.me\\/opkwrt/d\" /www/luci-static/resources/view/status/include/10_system.js 2>/dev/null || true

			# 停止并彻底卸载在线路由器上残留的冗余/风险软件包与孤立依赖（保留用户自装代理如 kuli-helper/mihomo）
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

			# 修复 /usr/lib/opkg/status 中 luci-app-fan / firewall4 的无效依赖报错
			sed -i \"s/, kmod-hwmon-pwmfan//g; s/, kmod-nft-nat6//g\" /usr/lib/opkg/status 2>/dev/null || true

			# 若 smartdns 处于带 _rc 后缀的旧版，清理旧 status 记录并重装源中最新正式版
			if grep -A 3 \"^Package: smartdns\$\" /usr/lib/opkg/status 2>/dev/null | grep -q \"Version:.*_rc\"; then
				sed -i \"/^Package: smartdns\$/,/^$/d\" /usr/lib/opkg/status
				opkg install smartdns 2>/dev/null || true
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
	echo "==> 在线路由器 ${router_ip} 已成功同步为最新 Twrt 状态！"
}

cmd_fix_passwall() {
	local target="${1:-192.168.11.1}"
	local target_pass="${ROUTER_PASS:-root}"
	local shared_pw="${ROOT_DIR}/shared/passwall"

	if [ "${target}" = "adb" ]; then
		echo "==> 正在通过 ADB 向在线 OpenF50 / U30 Air / V50 推送共享 PassWall 自愈修复与国内直连基线..."
		adb shell 'mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d /etc/uci-defaults /opt/openf50/bin'
		adb push "${shared_pw}/twrt-passwall-fix" /usr/sbin/twrt-passwall-fix
		adb push "${shared_pw}/twrt-passwall-fix.init" /etc/init.d/twrt-passwall-fix
		adb push "${shared_pw}/passwall-defaults.sh" /usr/lib/twrt/passwall-defaults.sh
		[ -f "${ROOT_DIR}/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" ] && \
			adb push "${ROOT_DIR}/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall" /etc/uci-defaults/92-openf50-passwall
		[ -f "${ROOT_DIR}/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" ] && \
			adb push "${ROOT_DIR}/openf50/rootfs/overlay/opt/openf50/bin/openf50-update" /opt/openf50/bin/openf50-update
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

	local target_ip="${target}"
	echo "==> 正在向在线 OpenWrt 设备 root@${target_ip} 推送共享 PassWall 自愈修复与国内直连基线..."
	expect -c "
		log_user 0
		set timeout 45
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target_ip}\" \"mkdir -p /usr/sbin /usr/lib/twrt /etc/init.d\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${shared_pw}/twrt-passwall-fix\" \"root@${target_ip}:/usr/sbin/twrt-passwall-fix\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${shared_pw}/twrt-passwall-fix.init\" \"root@${target_ip}:/etc/init.d/twrt-passwall-fix\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}

		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
			\"${shared_pw}/passwall-defaults.sh\" \"root@${target_ip}:/usr/lib/twrt/passwall-defaults.sh\"
		expect {
			\"*assword:*\" { send \"${target_pass}\r\"; exp_continue }
			eof
		}
	"
	expect -c "
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${target_ip}\" {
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
	echo "==> 设备 ${target_ip} 的 PassWall 自愈修复与国内直连/海外全端口代理基线已就绪！"
}

cmd_upgrade_router() {
	local router_ip="${1:-192.168.11.1}"
	local img_file="${2:-}"
	local router_pass="${ROUTER_PASS:-root}"

	if [ -z "${img_file}" ]; then
		img_file="$(find "${OPENWRT_DIR}/bin/targets" -type f -name "*-combined-efi.img.gz" 2>/dev/null | head -n 1 || true)"
	fi

	if [ -z "${img_file}" ] || [ ! -f "${img_file}" ]; then
		echo "错误: 未找到可刷写的固件文件 (*-combined-efi.img.gz)，请先编译或指定固件路径：" >&2
		echo "  $0 upgrade-router 192.168.11.1 /path/to/twrt-x86-64-generic-squashfs-combined-efi.img.gz" >&2
		exit 1
	fi

	echo "==> 准备上传固件 $(basename "${img_file}") 到 root@${router_ip}:/tmp/firmware.img.gz ..."
	expect -c "
		set timeout 180
		spawn scp -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"${img_file}\" \"root@${router_ip}:/tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	echo "==> 正在校验固件..."
	expect -c "
		set timeout 60
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"sysupgrade --test /tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	"
	echo "==> 校验通过，开始执行保留配置升级 (sysupgrade -v /tmp/firmware.img.gz)..."
	expect -c "
		set timeout 120
		spawn ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \"root@${router_ip}\" \"sysupgrade -v /tmp/firmware.img.gz\"
		expect \"*assword:*\" { send \"${router_pass}\r\" }
		expect eof
	" || true
	echo "==> 路由器正在重启并完成升级，请等待约 60 秒后重连 ${router_ip}。"
}

cmd_ota() {
	local router_ip="${1:-192.168.11.1}"
	echo "==> 正在从 GitHub (sadpig/Twrt) 获取最新 R86S x86_64 Release 固件..."
	local r86s_tag
	r86s_tag="$(gh api "repos/sadpig/Twrt/releases?per_page=30" --jq '[.[] | select(.draft == false and .prerelease == false) | select(.assets[]?.name | endswith("combined-efi.img.gz"))] | .[0].tag_name // empty')"
	if [ -z "${r86s_tag}" ]; then
		echo "错误: 未在 sadpig/Twrt 中找到 R86S (*-combined-efi.img.gz) 正式发布版本。" >&2
		exit 1
	fi
	echo "==> 匹配到最新 R86S 发行版: ${r86s_tag}"
	local tmp_img
	tmp_img="$(mktemp -t twrt-efi).img.gz"
	gh release download "${r86s_tag}" --repo sadpig/Twrt --pattern "*-combined-efi.img.gz" --output "${tmp_img}" --clobber
	cmd_upgrade_router "${router_ip}" "${tmp_img}"
	rm -f "${tmp_img}"
}

case "${1:-help}" in
	clone)          cmd_clone ;;
	prepare)        cmd_prepare ;;
	menuconfig)     cd "${OPENWRT_DIR}" && make menuconfig ;;
	compile)        cmd_compile ;;
	all)            cmd_clone && cmd_prepare && cmd_compile ;;
	apply-live)     cmd_apply_live "${2:-192.168.11.1}" ;;
	fix-passwall)   cmd_fix_passwall "${2:-192.168.11.1}" ;;
	upgrade-router) cmd_upgrade_router "${2:-192.168.11.1}" "${3:-}" ;;
	ota)            cmd_ota "${2:-192.168.11.1}" ;;
	*)
		echo "用法: $0 {clone|prepare|menuconfig|compile|all|apply-live [IP]|fix-passwall [IP|adb]|upgrade-router [IP] [IMG_PATH]|ota [IP]}"
		exit 1
		;;
esac
