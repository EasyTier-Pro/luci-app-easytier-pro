#!/bin/sh

set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

for script in \
	luci-app-easytier-pro/root/usr/share/easytier-pro/common.sh \
	luci-app-easytier-pro/root/usr/share/easytier-pro/console.sh \
	luci-app-easytier-pro/root/usr/share/easytier-pro/runtime.sh \
	luci-app-easytier-pro/root/usr/share/easytier-pro/download.sh \
	luci-app-easytier-pro/root/usr/share/easytier-pro/firewall.sh \
	luci-app-easytier-pro/root/usr/libexec/easytier-pro-run \
	luci-app-easytier-pro/root/usr/libexec/rpcd/luci.easytier-pro \
	luci-app-easytier-pro/root/etc/init.d/easytier-pro \
	luci-app-easytier-pro/root/etc/hotplug.d/net/99-easytier-pro \
	luci-app-easytier-pro/root/etc/uci-defaults/99-easytier-pro; do
	sh -n "$PROJECT_ROOT/$script"
done

for script in "$PROJECT_ROOT"/luci-app-easytier-pro/htdocs/luci-static/resources/easytier-pro/*.js \
	"$PROJECT_ROOT"/luci-app-easytier-pro/htdocs/luci-static/resources/view/easytier-pro/*.js; do
	node --check "$script"
done

python3 "$PROJECT_ROOT/tests/check_assets.py"
node "$PROJECT_ROOT/tests/ui_behavior_test.mjs"
node --check "$PROJECT_ROOT/tests/e2e/luci_pages.mjs"
node --check "$PROJECT_ROOT/tests/e2e/luci_enrollment.mjs"
node --check "$PROJECT_ROOT/tests/e2e/luci_runtime_update.mjs"
sh "$PROJECT_ROOT/tests/backend_test.sh"
sh "$PROJECT_ROOT/tests/download_backend_test.sh"
sh "$PROJECT_ROOT/tests/enrollment_backend_test.sh"
sh "$PROJECT_ROOT/tests/connection_job_test.sh"

ETP_LIB_DIR="$PROJECT_ROOT/luci-app-easytier-pro/root/usr/share/easytier-pro" \
	sh "$PROJECT_ROOT/luci-app-easytier-pro/root/usr/libexec/rpcd/luci.easytier-pro" list | python3 -m json.tool >/dev/null

if command -v msgfmt >/dev/null 2>&1; then
	msgfmt --check --output-file=/dev/null "$PROJECT_ROOT/luci-app-easytier-pro/po/zh_Hans/easytier-pro.po"
fi

printf 'all checks passed\n'
