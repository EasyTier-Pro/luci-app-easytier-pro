#!/usr/bin/env python3

import json
import re
from pathlib import Path

root = Path(__file__).resolve().parent.parent
package_root = root / "luci-app-easytier-pro"
json_files = list((package_root / "root/usr/share/luci/menu.d").glob("*.json"))
json_files += list((package_root / "root/usr/share/rpcd/acl.d").glob("*.json"))

for path in json_files:
    with path.open(encoding="utf-8") as handle:
        json.load(handle)

menu_path = package_root / "root/usr/share/luci/menu.d/luci-app-easytier-pro.json"
with menu_path.open(encoding="utf-8") as handle:
    menu = json.load(handle)
for route, entry in menu.items():
    if route == "admin/vpn/easytier-pro":
        continue
    if entry.get("depends", {}).get("acl") != ["luci-app-easytier-pro"]:
        raise SystemExit(f"LuCI route {route} must activate the application ACL")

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

for fragment in (
    '. "$ETP_LIB_DIR/console.sh"',
    "update-transaction.json",
    "ETP_RUNTIME_MUTATION_LOCK",
    "etp_transaction_owner_active",
    "etp_update_service_healthy",
):
    if fragment not in download_script:
        raise SystemExit(f"runtime downloader is missing recovery or health logic: {fragment}")
if not re.search(
    r"etp_download_status_write completed 'done' 100[^\n]*\n\s*exit 0",
    download_script,
):
    raise SystemExit("runtime downloader must clean up before success leaves its scope")

init_script = (package_root / "root/etc/init.d/easytier-pro").read_text(encoding="utf-8")
if "procd_set_param stdout 1" in init_script or "procd_set_param stderr 1" in init_script:
    raise SystemExit("procd must not forward EasyTier core output containing enrollment URLs")
if "procd_open_instance main" not in init_script:
    raise SystemExit("procd instance must match the main service-status contract")

runner = (package_root / "root/usr/libexec/easytier-pro-run").read_text(encoding="utf-8")
for fragment in (
    '. "$ETP_LIB_DIR/console.sh"',
    "etp_recover_connection_state",
    "ET_CONSOLE_LOG_LEVEL='off'",
    '>/dev/null 2>&1 &',
):
    if fragment not in runner:
        raise SystemExit(f"runtime runner is missing secret-safe logging behavior: {fragment}")

console_script = (package_root / "root/usr/share/easytier-pro/console.sh").read_text(
    encoding="utf-8"
)
for fragment in ("session.lock", "connection-transaction.json", "invalid_grant"):
    if fragment not in console_script:
        raise SystemExit(f"Console client is missing serialized state handling: {fragment}")

api_module = (
    package_root / "htdocs/luci-static/resources/easytier-pro/api.js"
).read_text(encoding="utf-8")
for fragment in ("'require baseclass';", "return baseclass.extend({"):
    if fragment not in api_module:
        raise SystemExit("LuCI API helper must export a baseclass constructor")

for asset in (package_root / "htdocs").rglob("*"):
    if asset.is_file() and asset.stat().st_mode & 0o444 != 0o444:
        raise SystemExit(f"public LuCI asset is not world-readable: {asset}")

app_styles = (
    package_root / "htdocs/luci-static/resources/easytier-pro/app.css"
).read_text(encoding="utf-8")
for fragment in (
    ".etp-page-header {\n\tdisplay: block;",
    ".etp-log-controls select",
):
    if fragment not in app_styles:
        raise SystemExit(f"EasyTier Pro styles are missing the responsive rule: {fragment}")

for view_name in ("overview.js", "networks.js"):
    view_text = (
        package_root / f"htdocs/luci-static/resources/view/easytier-pro/{view_name}"
    ).read_text(encoding="utf-8")
    if "].filter(Boolean));" not in view_text:
        raise SystemExit(f"{view_name} must omit conditional empty fragment children")
    if re.search(r"E\('[^']+',\s*E\(", view_text):
        raise SystemExit(f"{view_name} passes a child element as an attribute map")

print(f"validated {len(json_files)} JSON files and the rpc contract")
