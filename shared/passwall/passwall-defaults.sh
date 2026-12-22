#!/bin/sh
#====================================================================
# Twrt 共享 PassWall 分流与安全基线脚本 (passwall-defaults.sh)
# 适用设备: R86S (x86_64) / ZTE OpenF50·U30 Air·V50 (aarch64) 等所有 OpenWrt 设备
# 作用:
#   - 严格保留用户当前的开关、代理节点与订阅列表
#   - 固化「国内 IP 与国内网站 100% 直连 + 海外全端口 (1:65535) 走代理」基线
#   - 默认加密 DoH 防 DNS 污染（未设置 dns_mode 时启用）+ 每日 04:30 自动更新国内规则库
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

uci -q commit passwall
exit 0
