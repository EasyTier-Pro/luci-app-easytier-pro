#!/usr/bin/env python3

import json
from pathlib import Path

root = Path(__file__).resolve().parent.parent
package_root = root / "luci-app-easytier-pro"
json_files = list((package_root / "root/usr/share/luci/menu.d").glob("*.json"))
json_files += list((package_root / "root/usr/share/rpcd/acl.d").glob("*.json"))

for path in json_files:
    with path.open(encoding="utf-8") as handle:
        json.load(handle)

rpc_script = package_root / "root/usr/libexec/rpcd/luci.easytier-pro"
text = rpc_script.read_text(encoding="utf-8")
required = {
    "status",
    "connect_token",
    "auth_start",
    "auth_poll",
    "workspace_activate",
    "network_join",
    "network_leave",
    "download_start",
    "logs",
}
missing = sorted(name for name in required if f'"{name}"' not in text)
if missing:
    raise SystemExit(f"rpc contract is missing methods: {', '.join(missing)}")

keep_file = package_root / "root/lib/upgrade/keep.d/luci-app-easytier-pro"
if keep_file.read_text(encoding="utf-8").strip() != "/etc/easytier-pro/":
    raise SystemExit("sysupgrade keep list must preserve the EasyTier Pro state directory")

download_script = (package_root / "root/usr/share/easytier-pro/download.sh").read_text(encoding="utf-8")
for fragment in (
    "https://gitee.com/EasyTier/EasyTier/releases/download/",
    "https://api.github.com/repos/EasyTier/EasyTier/releases/tags/",
    "sha256:",
):
    if fragment not in download_script:
        raise SystemExit(f"runtime downloader is missing required release source: {fragment}")

print(f"validated {len(json_files)} JSON files and the rpc contract")
