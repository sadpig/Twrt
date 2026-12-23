#!/usr/bin/env bash
#====================================================================
# Twrt 上游官方 OpenWrt 单点版本升级工具 (scripts/bump-upstream.sh)
# 作用:
#   - 校验官方 openwrt/openwrt 目标分支及 downloads.openwrt.org RootFS 资产存在性
#   - 默认以 --dry-run 预览变更；传入 --apply 时原子更新 devices.json 及所有引用点
#   - 支持先在云端用 prerelease 灰度试编新大版本:
#       gh workflow run release-all.yml -f device=all -f channel=prerelease -f upstream_branch_override=openwrt-26.xx
# 用法:
#   ./scripts/bump-upstream.sh [--branch openwrt-26.xx] [--rootfs 25.12.7] [--apply]
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEW_BRANCH=""
NEW_ROOTFS=""
APPLY=0

while [ $# -gt 0 ]; do
	case "$1" in
		--branch) NEW_BRANCH="${2:?缺少分支名}"; shift 2 ;;
		--rootfs) NEW_ROOTFS="${2:?缺少版本号}"; shift 2 ;;
		--apply)  APPLY=1; shift ;;
		-h|--help)
			echo "用法: $0 [--branch openwrt-XX.XX] [--rootfs XX.XX.X] [--apply]"
			exit 0
			;;
		*)
			echo "错误: 未知参数 '$1'" >&2
			exit 1
			;;
	esac
done

python3 - "${ROOT_DIR}" "${NEW_BRANCH}" "${NEW_ROOTFS}" "${APPLY}" <<'PY'
import json
import re
import sys
import urllib.request
from pathlib import Path

root = Path(sys.argv[1])
new_branch = sys.argv[2].strip()
new_rootfs = sys.argv[3].strip().lstrip("v")
apply_flag = sys.argv[4] == "1"

dj_path = root / "devices.json"
data = json.loads(dj_path.read_text(encoding="utf-8"))
up = data["upstream"]
cur_branch = up["branch"]
cur_rootfs = up["rootfs_release"]

target_branch = new_branch or cur_branch
target_rootfs = new_rootfs or cur_rootfs

def url_ok(url):
    try:
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "Twrt-Bump"})
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status == 200
    except Exception:
        return False

def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "Twrt-Bump"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read().decode("utf-8", errors="replace")

print(f"当前上游基线: branch={cur_branch}  rootfs_release={cur_rootfs}")
print(f"目标上游基线: branch={target_branch}  rootfs_release={target_rootfs}")

# 1. 验证分支存在于官方 openwrt/openwrt
if not url_ok(f"https://raw.githubusercontent.com/openwrt/openwrt/{target_branch}/feeds.conf.default"):
    sys.exit(f"错误: 官方 openwrt/openwrt 不存在分支 '{target_branch}'")

# 2. 验证官方 armsr/armv8 rootfs 正式镜像存在于 downloads.openwrt.org
sums_url = f"https://downloads.openwrt.org/releases/{target_rootfs}/targets/armsr/armv8/sha256sums"
try:
    sums = fetch(sums_url)
except Exception as e:
    sys.exit(f"错误: 无法访问 {sums_url} ({e})")
if f"openwrt-{target_rootfs}-armsr-armv8-rootfs.tar.gz" not in sums:
    sys.exit(f"错误: {sums_url} 中未找到 openwrt-{target_rootfs}-armsr-armv8-rootfs.tar.gz")

print("==> 官方上游校验通过（源码分支与 ARM64 RootFS 均真实存在）！")

if target_branch == cur_branch and target_rootfs == cur_rootfs:
    print("当前已是目标版本，无需修改。")
    sys.exit(0)

if not apply_flag:
    print("\n[dry-run] 如确认写入仓库，请附加 --apply 参数重新运行。")
    print(f"如想先在云端零风险灰度试编新版本（不修改 main），可运行:")
    print(f"  gh workflow run release-all.yml --repo sadpig/Twrt -f device=all -f channel=prerelease -f upstream_branch_override={target_branch} -f upstream_rootfs_override={target_rootfs}")
    sys.exit(0)

# Apply updates atomically across single-source files
up["branch"] = target_branch
up["rootfs_release"] = target_rootfs
dj_path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

series = target_branch.replace("openwrt-", "")

# shared/openwrt-common/settings.ini
s_ini = root / "shared/openwrt-common/settings.ini"
txt = s_ini.read_text(encoding="utf-8")
txt = re.sub(r'^REPO_BRANCH=".*"$', f'REPO_BRANCH="{target_branch}"', txt, flags=re.M)
txt = re.sub(r'^DIST_VERSION=".*"$', f'DIST_VERSION="{series}"', txt, flags=re.M)
s_ini.write_text(txt, encoding="utf-8")

# shared/openwrt-common/.config
s_cfg = root / "shared/openwrt-common/.config"
txt = s_cfg.read_text(encoding="utf-8")
txt = re.sub(
    r'^CONFIG_VERSION_REPO="https://downloads\.openwrt\.org/releases/[^"]+"$',
    f'CONFIG_VERSION_REPO="https://downloads.openwrt.org/releases/{series}-SNAPSHOT"',
    txt,
    flags=re.M,
)
s_cfg.write_text(txt, encoding="utf-8")

# devices/openf50/install.sh & install.ps1
ish = root / "devices/openf50/install.sh"
ish.write_text(re.sub(r'^OWRT_VER=.*$', f'OWRT_VER={target_rootfs}', ish.read_text(encoding="utf-8"), flags=re.M), encoding="utf-8")

ips = root / "devices/openf50/install.ps1"
ips.write_text(ips.read_text(encoding="utf-8").replace(f"'{cur_rootfs}'", f"'{target_rootfs}'"), encoding="utf-8")

print(f"==> 已完成全仓库上游版本更新: branch={target_branch}, rootfs_release={target_rootfs}")
print("    下一步建议运行: ./twrt.sh check")
PY
