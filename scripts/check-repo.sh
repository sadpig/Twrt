#!/usr/bin/env bash
#====================================================================
# Twrt 全仓库结构、安全门禁、语法与单元测试校验脚本 (scripts/check-repo.sh)
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "==> [1/5] 校验 devices.json、PassWall 公钥指纹、外企直连域名表与工作流 YAML..."
python3 - <<'PY'
import hashlib
import json
import re
from pathlib import Path

root = Path(".")

# 1. devices.json
data = json.loads((root / "devices.json").read_text(encoding="utf-8"))
assert data.get("repo") == "sadpig/Twrt", "repo must be sadpig/Twrt"
up = data.get("upstream") or {}
assert up.get("repo") == "https://github.com/openwrt/openwrt", "upstream repo must be https://github.com/openwrt/openwrt"
devices = data.get("devices")
assert isinstance(devices, list) and devices, "devices list cannot be empty"
seen = set()
for d in devices:
    did = d["id"]
    assert did not in seen, f"duplicate device id: {did}"
    seen.add(did)
    p = root / d["path"]
    assert p.is_dir(), f"missing device dir: {p}"
    assert d.get("release_prefix") == f"{did}-v", f"device {did} release_prefix must follow '<id>-v' rule, got {d.get('release_prefix')!r}"
    assert d["engine"] in ("openwrt-source", "openwrt-imagebuilder", "openf50-rootfs"), f"unknown engine: {d['engine']}"
    if d["engine"] == "openwrt-source":
        for req in ("settings.ini", ".config"):
            assert (p / req).is_file(), f"missing {p / req}"
    elif d["engine"] == "openwrt-imagebuilder":
        assert (p / "settings.ini").is_file(), f"missing {p / 'settings.ini'}"
    elif d["engine"] == "openf50-rootfs":
        assert (p / "openwrt" / "build-rootfs.sh").is_file(), f"missing {p / 'openwrt/build-rootfs.sh'}"

# 2. 官方 PassWall APK 公钥 SHA-256 指纹锁死校验
pem = root / "shared/openwrt-common/files/etc/apk/keys/openwrt-passwall-build.pem"
assert pem.is_file(), f"missing {pem}"
pem_sha = hashlib.sha256(pem.read_bytes()).hexdigest()
expected_sha = "52802b143489214e13b78f96599a147a638205cc22d9dd6d71229504e38ddc00"
assert pem_sha == expected_sha, f"PassWall APK key sha256 mismatch: {pem_sha} != {expected_sha}"

# 3. 外企直连域名表格式与防误加受阻站点门禁
ent = root / "shared/passwall/enterprise-direct.txt"
assert ent.is_file(), f"missing {ent}"
forbidden = {
    "google.com", "googleapis.com", "youtube.com", "youtu.be", "github.com",
    "githubusercontent.com", "openai.com", "chatgpt.com", "claude.ai",
    "anthropic.com", "telegram.org", "t.me", "twitter.com", "x.com", "bing.com",
}
domain_re = re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$")
ent_domains = []
for idx, raw in enumerate(ent.read_text(encoding="utf-8").splitlines(), 1):
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    assert domain_re.match(line), f"{ent}:{idx} invalid domain syntax: {line!r}"
    assert line not in forbidden, f"{ent}:{idx} blocked proxy site must not be in direct list: {line}"
    ent_domains.append(line)
assert len(ent_domains) >= 50, f"enterprise-direct.txt unexpectedly small: {len(ent_domains)}"

# 4. 工作流 YAML 基础合法性校验（如安装 PyYAML 则完整解析）
wfs = sorted((root / ".github/workflows").glob("*.yml"))
assert wfs, "no workflow files found"
try:
    import yaml  # type: ignore
    for wf in wfs:
        doc = yaml.safe_load(wf.read_text(encoding="utf-8"))
        assert isinstance(doc, dict) and "jobs" in doc, f"invalid workflow yaml: {wf}"
except ImportError:
    for wf in wfs:
        txt = wf.read_text(encoding="utf-8")
        assert "\t" not in txt, f"workflow yaml contains literal tab: {wf}"
        assert "jobs:" in txt, f"workflow yaml missing jobs section: {wf}"

# 5. 确保 shared/openwrt-common/diy.sh 的 REVISION 含 -${short_sha}，符合 OpenWrt 25.12 APK v3 base-files 版本号约束
diy_txt = (root / "shared/openwrt-common/diy.sh").read_text(encoding="utf-8")
assert "-${short_sha}" in diy_txt, "diy.sh REVISION must end with '-${short_sha}' for APK v3 base-files validity"

print(f"OK: validated {len(devices)} devices ({', '.join(d['id'] for d in devices)}), "
      f"PassWall APK key SHA-256, {len(ent_domains)} enterprise-direct domains, {len(wfs)} workflows")
PY

echo "==> [2/5] 校验全仓库 Bash / POSIX sh 脚本语法与 ShellCheck 静态检查..."
bash -n \
	twrt.sh \
	build.sh \
	scripts/build-openwrt-source.sh \
	scripts/build-openwrt-imagebuilder.sh \
	scripts/prepare-nacre-openwrt.sh \
	scripts/sync-upstream.sh \
	scripts/bump-upstream.sh \
	scripts/check-repo.sh \
	shared/openwrt-common/diy.sh \
	devices/r86s/diy.sh \
	devices/cudy-tr3600/diy.sh \
	devices/_template/diy.sh

sh -n \
	shared/passwall/twrt-passwall-fix \
	shared/passwall/twrt-passwall-fix.init \
	shared/passwall/passwall-defaults.sh \
	shared/openwrt-common/files/etc/uci-defaults/99-twrt-security \
	shared/openwrt-common/files/usr/sbin/twrt-upgrade \
	shared/openwrt-common/files/usr/sbin/twrt-pkg-upgrade \
	devices/r86s/files/usr/sbin/twrt-nic-tune \
	devices/r86s/files/etc/init.d/twrt-nic-tune \
	devices/r86s/files/etc/hotplug.d/net/50-twrt-nic-tuning \
	devices/cudy-tr3600/files/etc/hotplug.d/net/99-be3600-flowtable \
	devices/cudy-tr3600/files/etc/uci-defaults/99-z-cudy-tr3600 \
	devices/cudy-tr3600/files/usr/sbin/be3600-optimize \
	devices/openf50/openwrt/build-rootfs.sh \
	devices/openf50/openwrt/luci-overlay/etc/uci-defaults/91-openf50-luci \
	devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall \
	devices/openf50/tools/make-release.sh \
	devices/openf50/install.sh \
	devices/openf50/uninstall.sh \
	devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update

if command -v shellcheck >/dev/null 2>&1; then
	echo "    运行 ShellCheck (error 级) 静态分析..."
	shellcheck -S error \
		twrt.sh \
		build.sh \
		scripts/build-openwrt-source.sh \
		scripts/build-openwrt-imagebuilder.sh \
		scripts/prepare-nacre-openwrt.sh \
		scripts/sync-upstream.sh \
		scripts/bump-upstream.sh \
		scripts/check-repo.sh \
		shared/passwall/twrt-passwall-fix \
		shared/passwall/passwall-defaults.sh \
		shared/openwrt-common/files/etc/uci-defaults/99-twrt-security \
		shared/openwrt-common/files/usr/sbin/twrt-upgrade \
		shared/openwrt-common/files/usr/sbin/twrt-pkg-upgrade \
		devices/r86s/files/usr/sbin/twrt-nic-tune \
		devices/cudy-tr3600/files/etc/hotplug.d/net/99-be3600-flowtable \
		devices/cudy-tr3600/files/etc/uci-defaults/99-z-cudy-tr3600 \
		devices/cudy-tr3600/files/usr/sbin/be3600-optimize
fi

echo "==> [3/5] 校验 OpenF50 核心静态与安全单元测试..."
(
	cd devices/openf50/tests
	OPENF50_TEST_SHELLS="${OPENF50_TEST_SHELLS:-bash,sh}" python3 -m unittest \
		test_static \
		test_magisk_zip \
		test_web_installer \
		test_early_dhcp \
		test_openf50cell.Relay.test_first_boot_selects_relay \
		test_openf50cell.Relay.test_an_update_keeps_the_users_choices_and_still_removes_ndp_relay
)

echo "==> [4/5] 校验 OpenF50 网页安装器 JS 单元测试..."
if command -v node >/dev/null 2>&1; then
	node --test devices/openf50/tests/web/logic.test.mjs devices/openf50/tests/web/mirror.test.mjs
else
	echo "跳过 Node 测试（未安装 node）"
fi

echo "==> [5/5] 校验共享 PassWall 自愈脚本在空根目录的幂等安全性..."
TMP_PW_CHK="$(mktemp -d)"
trap 'rm -rf "${TMP_PW_CHK}"' EXIT
sh shared/passwall/twrt-passwall-fix "${TMP_PW_CHK}"

echo "==> 全部仓库校验通过！"
