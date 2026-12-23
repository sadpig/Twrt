#!/usr/bin/env bash
#====================================================================
# Twrt 全仓库结构、语法与单元测试校验脚本 (scripts/check-repo.sh)
#====================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "==> [1/4] 校验 devices.json 注册表结构与设备目录完整性..."
python3 - <<'PY'
import json
from pathlib import Path

root = Path(".")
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
    assert d["engine"] in ("openwrt-source", "openwrt-imagebuilder", "openf50-rootfs"), f"unknown engine: {d['engine']}"
    if d["engine"] == "openwrt-source":
        for req in ("settings.ini", ".config"):
            assert (p / req).is_file(), f"missing {p / req}"
    elif d["engine"] == "openwrt-imagebuilder":
        assert (p / "settings.ini").is_file(), f"missing {p / 'settings.ini'}"
    elif d["engine"] == "openf50-rootfs":
        assert (p / "openwrt" / "build-rootfs.sh").is_file(), f"missing {p / 'openwrt/build-rootfs.sh'}"
print(f"OK: validated {len(devices)} registered devices: {', '.join(d['id'] for d in devices)}")
PY

echo "==> [2/4] 校验全仓库 Bash / POSIX sh 脚本语法..."
bash -n \
	twrt.sh \
	build.sh \
	scripts/build-openwrt-source.sh \
	scripts/build-openwrt-imagebuilder.sh \
	scripts/sync-upstream.sh \
	scripts/bump-upstream.sh \
	scripts/check-repo.sh \
	shared/openwrt-common/diy.sh \
	devices/r86s/diy.sh \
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
	devices/openf50/openwrt/build-rootfs.sh \
	devices/openf50/openwrt/luci-overlay/etc/uci-defaults/91-openf50-luci \
	devices/openf50/openwrt/luci-overlay/etc/uci-defaults/92-openf50-passwall \
	devices/openf50/tools/make-release.sh \
	devices/openf50/install.sh \
	devices/openf50/uninstall.sh \
	devices/openf50/rootfs/overlay/opt/openf50/bin/openf50-update

echo "==> [3/4] 校验 OpenF50 核心静态与安全单元测试..."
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

echo "==> [4/4] 校验 OpenF50 网页安装器 JS 单元测试..."
if command -v node >/dev/null 2>&1; then
	node --test devices/openf50/tests/web/logic.test.mjs devices/openf50/tests/web/mirror.test.mjs
else
	echo "跳过 Node 测试（未安装 node）"
fi

echo "==> 全部仓库校验通过！"
