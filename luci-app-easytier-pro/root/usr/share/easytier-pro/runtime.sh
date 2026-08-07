#!/bin/sh

ETP_LIB_DIR="${ETP_LIB_DIR:-/usr/share/easytier-pro}"
. "$ETP_LIB_DIR/common.sh"

etp_service_running() {
	local service_json running
	service_json="$(ubus call service list '{"name":"easytier-pro"}' 2>/dev/null)" || return 1
	running="$(jsonfilter -s "$service_json" -e '@["easytier-pro"].instances.main.running' 2>/dev/null)"
	[ "$running" = true ] || [ "$running" = 1 ]
}

etp_binary_version() {
	local binary="$1" version
	[ -x "$binary" ] || return 1
	version="$("$binary" --version 2>/dev/null | etp_first_line)"
	[ -n "$version" ] || return 1
	printf '%.160s' "$version"
}

etp_runtime_status() {
	local running=0 token_present=0 core_installed=0 cli_installed=0
	local core_version='' cli_version='' machine_id=''
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_load_config
	etp_service_running && running=1
	[ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ] && token_present=1
	[ -x "$ETP_INSTALL_DIR/easytier-core" ] && core_installed=1
	[ -x "$ETP_INSTALL_DIR/easytier-cli" ] && cli_installed=1
	core_version="$(etp_binary_version "$ETP_INSTALL_DIR/easytier-core")"
	cli_version="$(etp_binary_version "$ETP_INSTALL_DIR/easytier-cli")"
	machine_id="$(etp_ensure_machine_id 2>/dev/null)"

	json_init
	json_add_boolean ok 1
	json_add_boolean enabled "$ETP_ENABLED"
	json_add_boolean running "$running"
	json_add_boolean token_present "$token_present"
	json_add_boolean core_installed "$core_installed"
	json_add_boolean cli_installed "$cli_installed"
	[ -n "$core_version" ] && json_add_string core_version "$core_version"
	[ -n "$cli_version" ] && json_add_string cli_version "$cli_version"
	[ -n "$machine_id" ] && json_add_string machine_id "$machine_id"
	[ -n "$ETP_ACTIVE_WORKSPACE_ID" ] && json_add_string workspace_id "$ETP_ACTIVE_WORKSPACE_ID"
	[ -n "$ETP_CONFIG_SERVER" ] && json_add_string config_server "$ETP_CONFIG_SERVER"
	json_add_string install_dir "$ETP_INSTALL_DIR"
	json_dump
	json_cleanup
}

etp_cli_capture() {
	local output="$1"
	shift
	if "$ETP_INSTALL_DIR/easytier-cli" -p "$ETP_RPC_PORTAL" -o json "$@" >"$output" 2>/dev/null && [ -s "$output" ]; then
		return 0
	fi
	printf 'null\n' >"$output"
	return 1
}

etp_local_summary() {
	local node peers stats devices dev separator=''
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_load_config
	if [ ! -x "$ETP_INSTALL_DIR/easytier-cli" ] || ! etp_service_running; then
		etp_json_error service_not_running 'EasyTier Pro is not running.'
		return
	fi
	node="$(mktemp "$ETP_RUN_DIR/.node.XXXXXX")" || { etp_json_error state_unavailable; return; }
	peers="$(mktemp "$ETP_RUN_DIR/.peers.XXXXXX")" || { rm -f "$node"; etp_json_error state_unavailable; return; }
	stats="$(mktemp "$ETP_RUN_DIR/.stats.XXXXXX")" || { rm -f "$node" "$peers"; etp_json_error state_unavailable; return; }
	etp_cli_capture "$node" node info || true
	etp_cli_capture "$peers" peer || true
	etp_cli_capture "$stats" stats || true
	devices="$(etp_runtime_devices_from_info "$node" 2>/dev/null)"
	printf '{"ok":true,"node":null,"interfaces":['
	for dev in $devices; do
		printf '%s"%s"' "$separator" "$dev"
		separator=','
	done
	printf '],"peers":'; cat "$peers"
	printf ',"stats":'; cat "$stats"
	printf '}\n'
	rm -f "$node" "$peers" "$stats"
}

etp_service_action_locked() {
	local action="$1"
	etp_load_config
	case "$action" in
		start)
			[ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ] || { etp_json_error no_bootstrap_token 'Connect this router first.'; return; }
			etp_valid_config_server "$ETP_CONFIG_SERVER" || { etp_json_error invalid_config_server; return; }
			[ -x "$ETP_INSTALL_DIR/easytier-core" ] || { etp_json_error core_not_installed 'Install the EasyTier runtime first.'; return; }
			uci -q set "$ETP_CONFIG.main.enabled=1" && uci -q commit "$ETP_CONFIG"
			"$ETP_INIT_SCRIPT" enable >/dev/null 2>&1 || true
			"$ETP_INIT_SCRIPT" start >/dev/null 2>&1 || { etp_json_error service_start_failed; return; }
			;;
		stop)
			uci -q set "$ETP_CONFIG.main.enabled=0" && uci -q commit "$ETP_CONFIG"
			"$ETP_INIT_SCRIPT" stop >/dev/null 2>&1 || true
			"$ETP_INIT_SCRIPT" disable >/dev/null 2>&1 || true
			"$ETP_LIB_DIR/firewall.sh" clear >/dev/null 2>&1 || true
			;;
		restart)
			[ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ] || { etp_json_error no_bootstrap_token; return; }
			[ -x "$ETP_INSTALL_DIR/easytier-core" ] || { etp_json_error core_not_installed; return; }
			uci -q set "$ETP_CONFIG.main.enabled=1" && uci -q commit "$ETP_CONFIG"
			"$ETP_INIT_SCRIPT" enable >/dev/null 2>&1 || true
			"$ETP_INIT_SCRIPT" restart >/dev/null 2>&1 || { etp_json_error service_restart_failed; return; }
			;;
		*) etp_json_error invalid_action; return ;;
	esac
	etp_json_ok
}

etp_service_action() {
	local rc
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 45; then
		etp_json_error state_unavailable 'Another runtime change is still in progress.'
		return
	fi
	etp_service_action_locked "$1"
	rc=$?
	etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
	return "$rc"
}

etp_apply_settings_locked() {
	etp_load_config
	etp_valid_console_url "$ETP_CONSOLE_URL" "$ETP_ALLOW_INSECURE_CONSOLE" || { etp_json_error invalid_console_url; return; }
	etp_valid_install_dir "$ETP_INSTALL_DIR" || { etp_json_error invalid_install_dir; return; }
	[ -z "$ETP_CONFIG_SERVER" ] || etp_valid_config_server "$ETP_CONFIG_SERVER" || { etp_json_error invalid_config_server; return; }
	case "$ETP_LAN_ZONE" in ''|*[!A-Za-z0-9_-]*) etp_json_error invalid_lan_zone; return ;; esac
	if [ "$ETP_ENABLED" = 1 ] && [ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ] && [ -x "$ETP_INSTALL_DIR/easytier-core" ]; then
		"$ETP_INIT_SCRIPT" restart >/dev/null 2>&1 || { etp_json_error service_restart_failed; return; }
	else
		"$ETP_LIB_DIR/firewall.sh" sync >/dev/null 2>&1 || true
	fi
	etp_json_ok
}

etp_apply_settings() {
	local rc
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 45; then
		etp_json_error state_unavailable 'Another runtime change is still in progress.'
		return
	fi
	etp_apply_settings_locked
	rc=$?
	etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
	return "$rc"
}

etp_disconnect_locked() {
	if command -v etp_recover_connection_state >/dev/null 2>&1 &&
		! etp_recover_connection_state 1 0; then
		etp_json_error state_unavailable 'Unable to recover the previous connection transaction.'
		return
	fi
	"$ETP_INIT_SCRIPT" stop >/dev/null 2>&1 || true
	"$ETP_INIT_SCRIPT" disable >/dev/null 2>&1 || true
	"$ETP_LIB_DIR/firewall.sh" clear >/dev/null 2>&1 || true
	if ! uci -q set "$ETP_CONFIG.main.enabled=0" || ! uci -q commit "$ETP_CONFIG"; then
		uci -q revert "$ETP_CONFIG" >/dev/null 2>&1 || true
		etp_json_error uci_write_failed
		return
	fi
	if ! rm -f "$ETP_BOOTSTRAP_TOKEN_FILE"; then
		etp_json_error state_unavailable 'The enrollment token could not be removed.'
		return
	fi
	etp_json_ok 'Router disconnected. The Console session was kept.'
}

etp_disconnect() {
	local rc
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 45; then
		etp_json_error state_unavailable 'Another runtime change is still in progress.'
		return
	fi
	etp_disconnect_locked
	rc=$?
	etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
	return "$rc"
}

etp_redact_log() {
	sed -E \
		-e 's/([Aa]uthorization:[[:space:]]*[Bb]earer)[[:space:]]+[^[:space:]]+/\1 [REDACTED]/g' \
		-e 's/etk_[A-Za-z0-9._~-]+/[ENROLLMENT TOKEN REDACTED]/g' \
		-e 's/[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}/[JWT REDACTED]/g'
}

etp_runtime_logs() {
	local lines="${1:-200}" log_file logs
	case "$lines" in ''|*[!0-9]*) lines=200 ;; esac
	[ "$lines" -ge 20 ] || lines=20
	[ "$lines" -le 500 ] || lines=500
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	log_file="$(mktemp "$ETP_RUN_DIR/.logs.XXXXXX")" || { etp_json_error state_unavailable; return; }
	logread 2>/dev/null | grep -E 'easytier-pro|easytier[_-]core|easytier_core' | tail -n "$lines" | etp_redact_log | tail -c 65536 >"$log_file"
	logs="$(cat "$log_file")"
	rm -f "$log_file"
	json_init; json_add_boolean ok 1; json_add_string logs "$logs"; json_dump; json_cleanup
}
