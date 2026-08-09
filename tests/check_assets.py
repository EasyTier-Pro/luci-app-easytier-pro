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
    "workspace_enrollment_options",
    "workspace_activate",
    "connection_change_status",
    "network_nodes",
    "network_join",
    "network_leave",
    "download_start",
    "logs",
}
missing = sorted(name for name in required if f'"{name}"' not in text)
if missing:
    raise SystemExit(f"rpc contract is missing methods: {', '.join(missing)}")

acl_path = package_root / "root/usr/share/rpcd/acl.d/luci-app-easytier-pro.json"
with acl_path.open(encoding="utf-8") as handle:
    acl = json.load(handle)["luci-app-easytier-pro"]
read_methods = acl["read"]["ubus"]["luci.easytier-pro"]
write_methods = acl["write"]["ubus"]["luci.easytier-pro"]
if "network_nodes" not in read_methods or "network_nodes" in write_methods:
    raise SystemExit("network_nodes must be exposed as a read-only LuCI RPC")
if (
    "workspace_enrollment_options" not in read_methods
    or "workspace_enrollment_options" in write_methods
):
    raise SystemExit("workspace_enrollment_options must be a read-only LuCI RPC")
if "connection_change_status" not in read_methods or "connection_change_status" in write_methods:
    raise SystemExit("connection_change_status must be exposed as a read-only LuCI RPC")

keep_file = package_root / "root/lib/upgrade/keep.d/luci-app-easytier-pro"
if keep_file.read_text(encoding="utf-8").strip() != "/etc/easytier-pro/":
    raise SystemExit("sysupgrade keep list must preserve the EasyTier Pro state directory")

download_script = (package_root / "root/usr/share/easytier-pro/download.sh").read_text(encoding="utf-8")
for fragment in (
    "'/api/v1/releases/latest'",
    'https://gitee.com/EasyTier/EasyTier/releases/download/$version/$asset',
    'https://github.com/EasyTier/EasyTier/releases/download/$version/$asset',
):
    if fragment not in download_script:
        raise SystemExit(f"runtime downloader is missing required release source: {fragment}")

for fragment in (
    "https://api.github.com/repos/EasyTier/EasyTier/releases",
    "/releases/download/latest/",
):
    if fragment in download_script:
        raise SystemExit(f"runtime downloader bypasses the Console release channel: {fragment}")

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
for fragment in ("ETP_CONNECTION_HEALTH_ATTEMPTS", "etp_runtime_api_healthy"):
    if fragment not in runner:
        raise SystemExit(f"runtime runner is missing shared health behavior: {fragment}")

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
if "networkNodes: callNetworkNodes" not in api_module:
    raise SystemExit("LuCI API helper must expose the network_nodes RPC")
if "workspaceEnrollmentOptions: callWorkspaceEnrollmentOptions" not in api_module:
    raise SystemExit("LuCI API helper must expose enrollment key choices")
if "connectionChangeStatus: callConnectionChangeStatus" not in api_module:
    raise SystemExit("LuCI API helper must expose background connection progress")

connection_worker = package_root / "root/usr/libexec/easytier-pro-connection-change"
worker_text = connection_worker.read_text(encoding="utf-8")
for fragment in (
    "etp_connection_change_run",
    "ETP_CONNECTION_CHANGE_OPERATION_ID",
    "etp_recover_connection_state 1 1",
    ">/dev/null 2>&1",
):
    if fragment not in worker_text:
        raise SystemExit(f"connection worker is missing detached transaction logic: {fragment}")

for asset in (package_root / "htdocs").rglob("*"):
    if asset.is_file() and asset.stat().st_mode & 0o444 != 0o444:
        raise SystemExit(f"public LuCI asset is not world-readable: {asset}")

for legacy_asset in (
    package_root / "htdocs/luci-static/resources/easytier-pro/app.css",
    package_root / "htdocs/luci-static/resources/easytier-pro/ui.js",
):
    if legacy_asset.exists():
        raise SystemExit(f"LuCI-native views must not load a private design system: {legacy_asset}")

for view_path in (package_root / "htdocs/luci-static/resources/view/easytier-pro").glob("*.js"):
    view_text = view_path.read_text(encoding="utf-8")
    if "easytier-pro.ui" in view_text or "etui." in view_text or re.search(r"class[^\n]*etp-", view_text):
        raise SystemExit(f"{view_path.name} must use LuCI theme classes instead of etp-* components")

for view_name in ("overview.js", "networks.js"):
    view_text = (
        package_root / f"htdocs/luci-static/resources/view/easytier-pro/{view_name}"
    ).read_text(encoding="utf-8")
    if re.search(r"E\('[^']+',\s*E\(", view_text):
        raise SystemExit(f"{view_name} passes a child element as an attribute map")

print(f"validated {len(json_files)} JSON files and the rpc contract")
