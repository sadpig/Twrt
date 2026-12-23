#!/bin/sh
#====================================================================
# Twrt 共享 PassWall 分流与安全基线脚本 (passwall-defaults.sh)
# 适用设备: R86S (x86_64) / ZTE OpenF50·U30 Air·V50 (aarch64) 等所有 OpenWrt 设备
# 作用:
#   - 严格保留用户当前的开关、代理节点与订阅列表
#   - 固化「国内 IP 与国内网站 100% 直连 + 外企可直连服务自动直连 + 海外全端口 (1:65535) 走代理」基线
#   - 自动接入 Twrt enterprise-direct.txt 与上游 v2fly Cisco/Webex/Zoom 直连规则源（每日 04:30 自动批量更新）
#   - 将 Webex/Zoom 实时音视频核心域名幂等加入 direct_host (@psw_white)，确保 UDP 3478/5349/443 媒体流零绕行
#====================================================================

[ -f /etc/config/passwall ] || exit 0
command -v uci >/dev/null 2>&1 || exit 0

uci -q set passwall.@global[0].chn_list='direct'
uci -q set passwall.@global[0].tcp_proxy_mode='proxy'
uci -q set passwall.@global[0].udp_proxy_mode='proxy'
uci -q set passwall.@global[0].use_direct_list='1'
uci -q set passwall.@global[0].use_proxy_list='1'
uci -q set passwall.@global[0].use_gfw_list='0'
uci -q set passwall.@global[0].chinadns_ng_default_tag='none'
uci -q set passwall.@global[0].filter_proxy_ipv6='1'

if [ -z "$(uci -q get passwall.@global[0].dns_mode)" ]; then
	uci -q set passwall.@global[0].dns_mode='sing-box'
	uci -q set passwall.@global[0].v2ray_dns_mode='doh'
	uci -q set passwall.@global[0].remote_dns_doh='https://1.1.1.1/dns-query'
fi

uci -q set passwall.@global_forwarding[0].tcp_redir_ports='1:65535'
uci -q set passwall.@global_forwarding[0].udp_redir_ports='1:65535'
uci -q set passwall.@global_forwarding[0].ipv6_tproxy='0'
uci -q set passwall.@global_forwarding[0].ipv6_leak_guard='1'
uci -q set passwall.@global_forwarding[0].webrtc_leak_guard='1'
uci -q set passwall.@global_forwarding[0].udp_proxy_drop_ports='443'

uci -q set passwall.@global_rules[0].chnlist_update='1'
uci -q set passwall.@global_rules[0].chnroute_update='1'
uci -q set passwall.@global_rules[0].chnroute6_update='1'
uci -q set passwall.@global_rules[0].gfwlist_update='1'
uci -q set passwall.@global_rules[0].update_week_mode='7'
uci -q set passwall.@global_rules[0].update_time_mode='04:30'

# 幂等追加外企与音视频直连规则源到 chnlist_url（每日 04:30 自动批量拉取合并）
cur_chnlist_urls="$(uci -q get passwall.@global_rules[0].chnlist_url 2>/dev/null || true)"
for u in \
	"https://cdn.jsdelivr.net/gh/felixonmars/dnsmasq-china-list/accelerated-domains.china.conf" \
	"https://cdn.jsdelivr.net/gh/felixonmars/dnsmasq-china-list/apple.china.conf" \
	"https://raw.githubusercontent.com/sadpig/Twrt/main/shared/passwall/enterprise-direct.txt" \
	"https://raw.githubusercontent.com/v2fly/domain-list-community/master/data/cisco" \
	"https://raw.githubusercontent.com/v2fly/domain-list-community/master/data/webex" \
	"https://raw.githubusercontent.com/v2fly/domain-list-community/master/data/zoom"; do
	case " ${cur_chnlist_urls} " in
		*" ${u} "*) ;;
		*)
			uci -q add_list passwall.@global_rules[0].chnlist_url="${u}"
			cur_chnlist_urls="${cur_chnlist_urls} ${u}"
			;;
	esac
done

# 将 Webex / Zoom 实时音视频会议核心域名幂等加入 direct_host (@psw_white)，
# 确保连 UDP 3478/5349 (STUN/Media) 与 UDP 443 都优先直连，绕过 WebRTC 代理拦截
DIRECT_HOST_FILE=""
if [ -f /etc/passwall/rules/direct_host ]; then
	DIRECT_HOST_FILE="/etc/passwall/rules/direct_host"
elif [ -f /usr/share/passwall/rules/direct_host ]; then
	DIRECT_HOST_FILE="/usr/share/passwall/rules/direct_host"
fi

if [ -n "$DIRECT_HOST_FILE" ]; then
	for d in webex.com wbx2.com ciscospark.com webexapis.com webexcontent.com zoom.us; do
		if ! grep -qxF "$d" "$DIRECT_HOST_FILE" 2>/dev/null; then
			printf '%s\n' "$d" >> "$DIRECT_HOST_FILE"
		fi
	done
fi

uci -q commit passwall
exit 0
