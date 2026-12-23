#!/usr/bin/env bash
#====================================================================
# Twrt 上游版本追踪与 PassWall 上游缺陷状态检测脚本 (scripts/sync-upstream.sh)
# 功能 (纯只读查询，不修改本地文件):
#   1. 追踪官方 OpenWrt (openwrt/openwrt) 当前分支提交、最新 25.12.x 正式版及新一代大版本分支 (为 Phase 4 准备)
#   2. 追踪官方 PassWall (Openwrt-Passwall) 最新组件版本，并检测上游是否仍存在 twrt-passwall-fix 所修补的缺陷
#   3. 追踪官方 Vantage 主题 (anothaDev/luci-theme-vantage) 与上游 mu300-linux (dikeckaan/mu300-linux) 最新发行版
#   4. 汇总 sadpig/Twrt 当前各设备最新 Release 版本
# 用法:
#   ./scripts/sync-upstream.sh [--json]
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JSON_MODE=0
[ "${1:-}" = "--json" ] && JSON_MODE=1

python3 - "${ROOT_DIR}" "${JSON_MODE}" <<'PY'
import json
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

root = Path(sys.argv[1])
json_mode = sys.argv[2] == "1"
cfg = json.loads((root / "devices.json").read_text(encoding="utf-8"))
up = cfg.get("upstream", {})
cur_branch = up.get("branch", "openwrt-25.12")
cur_rootfs = up.get("rootfs_release", "25.12.5")

def gh_api(path):
    try:
        r = subprocess.run(["gh", "api", path], capture_output=True, text=True, timeout=20)
        if r.returncode == 0:
            return json.loads(r.stdout)
    except Exception:
        pass
    try:
        req = urllib.request.Request(
            f"https://api.github.com/{path}",
            headers={"User-Agent": "Twrt-Sync-Upstream", "Accept": "application/vnd.github+json"},
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None

def fetch_text(url):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Twrt-Sync-Upstream"})
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.read().decode("utf-8", errors="replace")
    except Exception:
        return ""

report = {
    "openwrt": {"current_branch": cur_branch, "current_rootfs_release": cur_rootfs},
    "passwall": {},
    "vantage": {},
    "mu300_linux": {},
    "twrt_releases": {},
}

# 1. Official OpenWrt (openwrt/openwrt)
br = gh_api(f"repos/openwrt/openwrt/branches/{cur_branch}")
if isinstance(br, dict) and "commit" in br:
    report["openwrt"]["branch_head_sha"] = br["commit"]["sha"][:10]
    report["openwrt"]["branch_head_date"] = br["commit"]["commit"]["committer"]["date"][:10]

branches = gh_api("repos/openwrt/openwrt/branches?per_page=100")
if isinstance(branches, list):
    rel_branches = sorted(
        [b["name"] for b in branches if re.fullmatch(r"openwrt-\d+\.\d+", b.get("name", ""))]
    )
    report["openwrt"]["release_branches"] = rel_branches[-4:]
    newer = [b for b in rel_branches if b > cur_branch]
    report["openwrt"]["newer_major_branches"] = newer

tags = gh_api("repos/openwrt/openwrt/tags?per_page=50")
if isinstance(tags, list):
    prefix = "v" + cur_branch.replace("openwrt-", "") + "."
    series_tags = [t["name"] for t in tags if t.get("name", "").startswith(prefix) and "-rc" not in t["name"]]
    if series_tags:
        report["openwrt"]["latest_series_tag"] = series_tags[0]
        report["openwrt"]["rootfs_update_available"] = (series_tags[0].lstrip("v") != cur_rootfs)

# 2. Official PassWall versions + live upstream bug check
pw_mk = fetch_text("https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall/main/luci-app-passwall/Makefile")
m = re.search(r"^PKG_VERSION:=(.+)$", pw_mk, re.M)
report["passwall"]["luci_app_passwall"] = m.group(1).strip() if m else "unknown"

for pkg in ("xray-core", "sing-box", "hysteria"):
    mk = fetch_text(f"https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall-packages/main/{pkg}/Makefile")
    m = re.search(r"^PKG_VERSION:=(.+)$", mk, re.M)
    report["passwall"][pkg] = m.group(1).strip() if m else "unknown"

util_hy2 = fetch_text("https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall/main/luci-app-passwall/luasrc/passwall/util_hysteria2.lua")
util_xray = fetch_text("https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall/main/luci-app-passwall/luasrc/passwall/util_xray.lua")
report["passwall"]["upstream_bugs_still_present"] = {
    "hy2_pinsha256_missing_insecure": 'insecure = (node.tls_allowInsecure == "1") and true or false,' in util_hy2 if util_hy2 else None,
    "hy2_mtu_truthy_bug": "disablePathMTUDiscovery = (node.hysteria2_disable_mtu_discovery) and true or false," in util_hy2 if util_hy2 else None,
    "xray_bootstrap_missing_skipFallback": ('new_dns_server.tag = "dns-in-bootstrap"' in util_xray and "skipFallback" not in util_xray) if util_xray else None,
}

# 3. Official Vantage theme
vrel = gh_api("repos/anothaDev/luci-theme-vantage/releases/latest")
if isinstance(vrel, dict):
    report["vantage"]["latest_tag"] = vrel.get("tag_name", "unknown")
    report["vantage"]["published_at"] = (vrel.get("published_at") or "")[:10]

# 4. Upstream mu300-linux (OpenF50 upstream)
mrel = gh_api("repos/dikeckaan/mu300-linux/releases/latest")
if isinstance(mrel, dict):
    report["mu300_linux"]["latest_tag"] = mrel.get("tag_name", "unknown")
    report["mu300_linux"]["published_at"] = (mrel.get("published_at") or "")[:10]

# 5. Current sadpig/Twrt Releases per registered device
trels = gh_api("repos/sadpig/Twrt/releases?per_page=30")
if isinstance(trels, list):
    for d in cfg["devices"]:
        pref = d["release_prefix"]
        pat = d["asset_pattern"].lstrip("*")
        matched = None
        for rel in trels:
            if rel.get("draft") or rel.get("prerelease"):
                continue
            tag = rel.get("tag_name", "")
            names = [a.get("name", "") for a in rel.get("assets", [])]
            if tag.startswith(pref) and any(n.endswith(pat) for n in names):
                matched = {"tag": tag, "published_at": (rel.get("published_at") or "")[:10]}
                break
        report["twrt_releases"][d["id"]] = matched or {"tag": "none"}

if json_mode:
    print(json.dumps(report, indent=2, ensure_ascii=False))
    sys.exit(0)

print("====================================================================")
print(" Twrt 上游组件与双端 Release 同步状态报告")
print("====================================================================")
ow = report["openwrt"]
print(f"[1] 官方 OpenWrt ({up.get('repo')})")
print(f"    当前追踪分支 : {ow['current_branch']}  (HEAD: {ow.get('branch_head_sha','?')} @ {ow.get('branch_head_date','?')})")
print(f"    RootFS 基线  : v{ow['current_rootfs_release']}  |  官方同系最新: {ow.get('latest_series_tag','?')}"
      + ("  <-- 可升级!" if ow.get("rootfs_update_available") else "  (已是最新)"))
print(f"    近期官方分支 : {', '.join(ow.get('release_branches', []))}")
if ow.get("newer_major_branches"):
    print(f"    发现新大版本 : {', '.join(ow['newer_major_branches'])}  (可规划 Phase 4 跨代演进)")
else:
    print("    新大版本分支 : 暂无更新大版本（当前 25.12 即最新稳定分支）")

pw = report["passwall"]
print("\n[2] 官方 PassWall (Openwrt-Passwall)")
print(f"    luci-app-passwall : {pw.get('luci_app_passwall')}  |  xray-core: {pw.get('xray-core')}  |  sing-box: {pw.get('sing-box')}  |  hysteria: {pw.get('hysteria')}")
bugs = pw.get("upstream_bugs_still_present", {})
still_needed = [k for k, v in bugs.items() if v is True]
print(f"    twrt-passwall-fix : {'仍需保留 (' + ', '.join(still_needed) + ')' if still_needed else '上游已修复检测项（请复核）'}")

print("\n[3] 官方 Vantage & OpenF50 上游")
print(f"    luci-theme-vantage : {report['vantage'].get('latest_tag','?')} ({report['vantage'].get('published_at','?')})")
print(f"    mu300-linux 上游   : {report['mu300_linux'].get('latest_tag','?')} ({report['mu300_linux'].get('published_at','?')})")

print("\n[4] sadpig/Twrt 当前各设备最新云端 Release")
for did, info in report["twrt_releases"].items():
    print(f"    {did:<12} -> {info.get('tag','none')} ({info.get('published_at','-')})")
PY
