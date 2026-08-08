#!/bin/sh

set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT INT TERM

ETP_STATE_DIR="$TEST_ROOT/state"
ETP_RUN_DIR="$TEST_ROOT/run"
ETP_BOOTSTRAP_TOKEN_FILE="$ETP_STATE_DIR/bootstrap-token"
ETP_SESSION_FILE="$ETP_STATE_DIR/console-session.json"
ETP_MACHINE_ID_FILE="$ETP_STATE_DIR/machine-id"
ETP_DEVICE_AUTH_FILE="$ETP_RUN_DIR/device-auth.json"
ETP_DOWNLOAD_STATUS_FILE="$ETP_RUN_DIR/download-status.json"
ETP_FUNCTIONS_LIB=/dev/null
ETP_JSHN_LIB=/dev/null
ETP_LIB_DIR="$PROJECT_ROOT/luci-app-easytier-pro/root/usr/share/easytier-pro"

. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"
. "$ETP_LIB_DIR/runtime.sh"
. "$ETP_LIB_DIR/download.sh"
. "$ETP_LIB_DIR/firewall.sh"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

assert_eq() {
	[ "$1" = "$2" ] || fail "expected '$2', got '$1'"
}

ucode() {
	local input_file
	for input_file in "$@"; do :; done
	python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$input_file"
}

etp_valid_console_url 'https://api.console.easytier.net' 0 || fail 'HTTPS Console URL rejected'
if etp_valid_console_url 'http://console.example.test' 0; then fail 'HTTP accepted without opt-in'; fi
etp_valid_console_url 'http://console.example.test' 1 || fail 'HTTP opt-in rejected'
if etp_valid_console_url 'file:///etc/passwd' 1; then fail 'non-HTTP Console URL accepted'; fi

etp_valid_config_server 'tcp://config.example.test:22020' || fail 'valid configuration server URL rejected'
if etp_valid_config_server 'tcp://'; then fail 'configuration server URL without an endpoint accepted'; fi

etp_valid_install_dir '/usr/lib/easytier-pro' || fail 'default install directory rejected'
if etp_valid_install_dir '/'; then fail 'filesystem root accepted as install directory'; fi
if etp_valid_install_dir '/usr/lib/../bin'; then fail 'parent traversal accepted'; fi

etp_prepare_dirs || fail 'unable to create state directories'
etp_save_bootstrap_token 'etk_test-token_123' || fail 'unable to store token'
assert_eq "$(etp_read_bootstrap_token)" 'etk_test-token_123'
assert_eq "$(stat -c '%a' "$ETP_BOOTSTRAP_TOKEN_FILE")" '600'
assert_eq "$(stat -c '%a' "$ETP_STATE_DIR")" '700'

machine_id="$(etp_ensure_machine_id)"
etp_valid_uuid "$machine_id" || fail 'generated machine ID is not a UUID'
assert_eq "$(etp_ensure_machine_id)" "$machine_id"

assert_eq "$(etp_map_arch x86_64)" 'x86_64'
assert_eq "$(etp_map_arch aarch64)" 'aarch64'
assert_eq "$(etp_map_arch armv7l)" 'armv7'
assert_eq "$(etp_map_arch mipsel)" 'mipsel'
if etp_map_arch riscv64 >/dev/null 2>&1; then fail 'unsupported architecture accepted'; fi

redacted="$(printf '%s\n' 'Authorization: Bearer secret-value etk_abcdef012345 eyJhbGciOiJIUzI1NiJ9.abcdefghijklmnop.qrstuvwxyzABCDEF' | etp_redact_log)"
case "$redacted" in *secret-value*|*etk_abcdef012345*|*eyJhbGci*) fail 'log redaction leaked a credential' ;; esac

jsonfilter() {
	case "$*" in
		*'@[0].id'*) printf '%s\n' '11111111-1111-4111-8111-111111111111' ;;
		*'@[0].machine_id'*) printf '%s\n' 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' ;;
		*'@[1].id'*) printf '%s\n' '22222222-2222-4222-8222-222222222222' ;;
		*'@[1].machine_id'*) printf '%s\n' 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' ;;
	esac
}
assert_eq "$(etp_find_machine_node /dev/null 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')" '22222222-2222-4222-8222-222222222222'
if etp_find_machine_node /dev/null 'cccccccc-cccc-4ccc-8ccc-cccccccccccc' >/dev/null; then
	fail 'unknown machine ID resolved to a node'
fi

sanitized_nodes="$({
	etp_load_config() {
		ETP_ACTIVE_WORKSPACE_ID='11111111-1111-4111-8111-111111111111'
	}
	etp_console_request() {
		ETP_HTTP_STATUS=200
		printf '%s\n' '[{"id":"22222222-2222-4222-8222-222222222222","tenant_id":"tenant-secret","machine_id":"33333333-3333-4333-8333-333333333333","hostname":"branch-router","ipv4_addr":"10.20.0.8","dns_name":"branch","os":"linux","os_version":"24.10.8","os_distribution":"OpenWrt","version":"2.6.4","status":"online","lifecycle_state":"active","provisioning_state":"running","runtime_health_status":"healthy","runtime_credential_id":"credential-secret","last_seen":"2026-08-08T01:02:03Z","is_exit_node":false,"is_subnet_router":true,"config_apply_status":"applied","config_drift_status":"in_sync","device":{"display_name":"Branch router","connectivity_state":"online"}}]' >"$4"
	}
	jsonfilter() {
		case "$*" in
			*'@[0].id'*) printf '%s\n' '22222222-2222-4222-8222-222222222222' ;;
			*'@[0].machine_id'*) printf '%s\n' '33333333-3333-4333-8333-333333333333' ;;
			*'@[0].hostname'*) printf '%s\n' 'branch-router' ;;
			*'@[0].ipv4_addr'*) printf '%s\n' '10.20.0.8' ;;
			*'@[0].dns_name'*) printf '%s\n' 'branch' ;;
			*'@[0].os_distribution'*) printf '%s\n' 'OpenWrt' ;;
			*'@[0].os_version'*) printf '%s\n' '24.10.8' ;;
			*'@[0].os'*) printf '%s\n' 'linux' ;;
			*'@[0].version'*) printf '%s\n' '2.6.4' ;;
			*'@[0].status'*) printf '%s\n' 'online' ;;
			*'@[0].lifecycle_state'*) printf '%s\n' 'active' ;;
			*'@[0].provisioning_state'*) printf '%s\n' 'running' ;;
			*'@[0].runtime_health_status'*) printf '%s\n' 'healthy' ;;
			*'@[0].last_seen'*) printf '%s\n' '2026-08-08T01:02:03Z' ;;
			*'@[0].is_exit_node'*) printf '%s\n' 'false' ;;
			*'@[0].is_subnet_router'*) printf '%s\n' 'true' ;;
			*'@[0].config_apply_status'*) printf '%s\n' 'applied' ;;
			*'@[0].config_drift_status'*) printf '%s\n' 'in_sync' ;;
			*'@[0].device.display_name'*) printf '%s\n' 'Branch router' ;;
			*'@[0].device.connectivity_state'*) printf '%s\n' 'online' ;;
		esac
	}
	mock_json_fields=''
	mock_json_add() {
		local name="$1" value="$2"
		value="$(printf '%s' "$value" | sed 's/\\/\\\\/g; s/"/\\"/g')"
		[ -z "$mock_json_fields" ] || mock_json_fields="$mock_json_fields,"
		mock_json_fields="$mock_json_fields\"$name\":\"$value\""
	}
	json_init() { mock_json_fields=''; }
	json_add_string() { mock_json_add "$1" "$2"; }
	json_add_boolean() {
		[ -z "$mock_json_fields" ] || mock_json_fields="$mock_json_fields,"
		mock_json_fields="$mock_json_fields\"$1\":$([ "$2" = 1 ] && printf true || printf false)"
	}
	json_dump() { printf '{%s}\n' "$mock_json_fields"; }
	json_cleanup() { :; }
	etp_network_nodes '44444444-4444-4444-8444-444444444444'
})"
assert_eq "$(printf '%s' "$sanitized_nodes" | python3 -c 'import json,sys; print(json.load(sys.stdin)["nodes"][0]["hostname"])')" 'branch-router'
assert_eq "$(printf '%s' "$sanitized_nodes" | python3 -c 'import json,sys; print(json.load(sys.stdin)["nodes"][0]["display_name"])')" 'Branch router'
assert_eq "$(printf '%s' "$sanitized_nodes" | python3 -c 'import json,sys; print(json.load(sys.stdin)["nodes"][0]["is_subnet_router"])')" 'True'
case "$sanitized_nodes" in
	*tenant-secret*|*credential-secret*|*runtime_credential_id*) fail 'network node response exposed an internal Console field' ;;
esac

etp_update_service_pid() {
	printf '42'
}
ETP_INSTALL_DIR="$TEST_ROOT/runtime"
mkdir -p "$ETP_INSTALL_DIR"
printf '#!/bin/sh\nexit 1\n' >"$ETP_INSTALL_DIR/easytier-cli"
chmod 755 "$ETP_INSTALL_DIR/easytier-cli"
if etp_update_service_healthy; then fail 'unavailable runtime API passed the health check'; fi
printf '#!/bin/sh\nprintf "Error: no running instances found\\n" >&2\nexit 1\n' >"$ETP_INSTALL_DIR/easytier-cli"
assert_eq "$(etp_update_service_healthy)" '42'
printf '#!/bin/sh\nexit 0\n' >"$ETP_INSTALL_DIR/easytier-cli"
assert_eq "$(etp_update_service_healthy)" '42'
printf '#!/bin/sh\nprintf '\''{"ipv4_addr":"127.0.0.1/8"}\\n'\''\n' >"$ETP_INSTALL_DIR/easytier-cli"

fallback_firewall_device="$({
	jsonfilter() {
		case "$*" in
			*ipv4_addr*) printf '%s\n' '127.0.0.1/8' ;;
		esac
	}
	ip() {
		printf '%s\n' '1: lo inet 127.0.0.1/8 scope host lo'
	}
	etp_firewall_devices
})"
assert_eq "$fallback_firewall_device" 'lo'

sanitized_summary="$({
	etp_service_running() {
		return 0
	}
	etp_load_config() {
		ETP_INSTALL_DIR="$TEST_ROOT/runtime"
	}
	etp_cli_capture() {
		local output="$1"
		shift
		case "$*" in
			'node info') printf '%s\n' '{"ipv4_addr":"127.0.0.1/8","config":"credential_secret=browser-leak"}' >"$output" ;;
			peer|stats) printf '%s\n' '[]' >"$output" ;;
		esac
	}
	jsonfilter() {
		case "$*" in
			*ipv4_addr*) printf '%s\n' '127.0.0.1/8' ;;
		esac
	}
	ip() {
		printf '%s\n' '1: lo inet 127.0.0.1/8 scope host lo'
	}
	etp_local_summary
})"
case "$sanitized_summary" in
	*credential_secret*|*browser-leak*) fail 'local summary exposed raw runtime configuration' ;;
esac
assert_eq "$(printf '%s' "$sanitized_summary" | python3 -c 'import json,sys; print(json.load(sys.stdin)["interfaces"][0])')" 'lo'

PID_SEQUENCE_FILE="$TEST_ROOT/service-pids"
etp_update_service_healthy() {
	local pid remaining
	IFS= read -r pid <"$PID_SEQUENCE_FILE" || return 1
	remaining="$PID_SEQUENCE_FILE.remaining"
	sed '1d' "$PID_SEQUENCE_FILE" >"$remaining"
	mv "$remaining" "$PID_SEQUENCE_FILE"
	[ "$pid" != stopped ] || return 1
	printf '%s' "$pid"
}
sleep() {
	:
}
etp_sync_state() {
	:
}

export ETP_HEALTH_ATTEMPTS_FILE="$TEST_ROOT/health-attempts"
printf '0\n' >"$ETP_HEALTH_ATTEMPTS_FILE"
printf '%s\n' '#!/bin/sh' \
	'count="$(cat "$ETP_HEALTH_ATTEMPTS_FILE")"' \
	'count=$((count + 1))' \
	'printf "%s\n" "$count" >"$ETP_HEALTH_ATTEMPTS_FILE"' \
	'[ "$count" -ge 31 ]' >"$ETP_INSTALL_DIR/easytier-cli"
chmod 755 "$ETP_INSTALL_DIR/easytier-cli"
etp_wait_for_connection_service || fail 'runtime recovery after 30 seconds was rejected'
assert_eq "$(cat "$ETP_HEALTH_ATTEMPTS_FILE")" '31'

printf '#!/bin/sh\nprintf "Error: no running instances found\\n" >&2\nexit 1\n' >"$ETP_INSTALL_DIR/easytier-cli"
chmod 755 "$ETP_INSTALL_DIR/easytier-cli"
etp_wait_for_connection_service || fail 'an enrolled runtime without network instances was rejected'

RUNTIME_TEST_LOCK="$ETP_RUN_DIR/runtime-test.lock"
ln -s '999999:1' "$RUNTIME_TEST_LOCK"
etp_lock_acquire "$RUNTIME_TEST_LOCK" 1 || fail 'stale process lock was not reclaimed'
if etp_lock_acquire "$RUNTIME_TEST_LOCK" 1; then
	fail 'an active process lock was acquired twice'
fi
etp_lock_release "$RUNTIME_TEST_LOCK" || fail 'owned process lock was not released'

printf '%s\n' 42 42 42 42 42 >"$PID_SEQUENCE_FILE"
etp_wait_for_stable_service || fail 'stable service PID was rejected'
printf '%s\n' 1 2 1 2 1 2 1 2 1 2 1 2 1 2 1 2 1 2 1 2 >"$PID_SEQUENCE_FILE"
if etp_wait_for_stable_service; then fail 'restarting service PID was accepted as stable'; fi

etp_session_value() {
	printf 'router-refresh-token'
}

printf '%s\n' '{"refresh_token":"router-refresh-token"}' >"$ETP_SESSION_FILE"
etp_console_public_request() {
	return 1
}
if etp_refresh_session; then fail 'network refresh failure unexpectedly succeeded'; fi
[ -f "$ETP_SESSION_FILE" ] || fail 'network refresh failure cleared the Console session'

etp_console_public_request() {
	ETP_HTTP_STATUS=502
	return 0
}
if etp_refresh_session; then fail 'server refresh failure unexpectedly succeeded'; fi
[ -f "$ETP_SESSION_FILE" ] || fail 'server refresh failure cleared the Console session'

etp_console_public_request() {
	ETP_HTTP_STATUS=503
	return 0
}
if etp_refresh_session; then fail 'temporary OAuth refresh failure unexpectedly succeeded'; fi
[ -f "$ETP_SESSION_FILE" ] || fail 'temporary OAuth refresh failure cleared the Console session'

MOCK_OAUTH_ERROR='invalid_request'
jsonfilter() {
	case "$*" in *'@.error'*) printf '%s\n' "$MOCK_OAUTH_ERROR" ;; esac
}
etp_console_public_request() {
	ETP_HTTP_STATUS=400
	return 0
}
if etp_refresh_session; then fail 'non-terminal OAuth refresh failure unexpectedly succeeded'; fi
[ -f "$ETP_SESSION_FILE" ] || fail 'non-terminal OAuth refresh failure cleared the Console session'

MOCK_OAUTH_ERROR='invalid_grant'
if etp_refresh_session; then fail 'OAuth refresh rejection unexpectedly succeeded'; fi
[ ! -f "$ETP_SESSION_FILE" ] || fail 'OAuth refresh rejection kept an invalid Console session'

RECOVERY_DIR="$TEST_ROOT/recovery-runtime"
mkdir -p "$RECOVERY_DIR"
printf 'new-core\n' >"$RECOVERY_DIR/easytier-core"
printf 'old-core\n' >"$RECOVERY_DIR/.easytier-core.previous.123"
printf 'old-cli\n' >"$RECOVERY_DIR/easytier-cli"
etp_restore_update_file "$RECOVERY_DIR/easytier-core" "$RECOVERY_DIR/.easytier-core.previous.123" 1 || \
	fail 'unable to restore a backed-up core'
etp_restore_update_file "$RECOVERY_DIR/easytier-cli" "$RECOVERY_DIR/.easytier-cli.previous.123" 1 || \
	fail 'an untouched previous CLI was not preserved'
assert_eq "$(cat "$RECOVERY_DIR/easytier-core")" 'old-core'
assert_eq "$(cat "$RECOVERY_DIR/easytier-cli")" 'old-cli'
printf 'new-cli\n' >"$RECOVERY_DIR/easytier-cli"
etp_restore_update_file "$RECOVERY_DIR/easytier-cli" "$RECOVERY_DIR/.easytier-cli.previous.456" 0 || \
	fail 'unable to remove a partially installed CLI'
[ ! -e "$RECOVERY_DIR/easytier-cli" ] || fail 'partial CLI survived rollback without a previous version'

ACTIVE_TRANSACTION_OWNER="$(etp_process_identity)"
printf '{}\n' >"$ETP_UPDATE_TRANSACTION_FILE"
jsonfilter() {
	case "$*" in *'@.owner'*) printf '%s\n' "$ACTIVE_TRANSACTION_OWNER" ;; esac
}
etp_recover_update_files || fail 'active runtime update recovery returned an error'
[ -e "$ETP_UPDATE_TRANSACTION_FILE" ] || fail 'active runtime update was rolled back by its restarting service'
rm -f "$ETP_UPDATE_TRANSACTION_FILE"

FIREWALL_CLI="$TEST_ROOT/runtime/easytier-cli"
jsonfilter() {
	return 1
}
ip() {
	printf '%s\n' '1: lo inet 127.0.0.1/8 scope host lo'
}
printf '#!/bin/sh\nprintf "{not-json\\n"\n' >"$FIREWALL_CLI"
chmod 755 "$FIREWALL_CLI"
if etp_firewall_devices >/dev/null 2>&1; then
	fail 'malformed runtime device data was accepted as an empty device set'
fi
printf '#!/bin/sh\nprintf "{}trailing-garbage\\n"\n' >"$FIREWALL_CLI"
if etp_firewall_devices >/dev/null 2>&1; then
	fail 'runtime device data with a valid JSON prefix was accepted'
fi
printf '#!/bin/sh\nprintf "Error: no running instances found\\n" >&2\nexit 1\n' >"$FIREWALL_CLI"
empty_firewall_devices="$(etp_firewall_devices)" || \
	fail 'the explicit no-running-instances state was treated as discovery failure'
assert_eq "$empty_firewall_devices" ''

uci() {
	case "$*" in
		'-q get firewall.easytier_pro') return 0 ;;
		'-q get firewall.'*) return 1 ;;
		'-q delete firewall.easytier_pro') return 1 ;;
	esac
	return 1
}
etp_firewall_reload() {
	fail 'firewall reloaded after a section deletion failure'
}
if etp_firewall_clear; then fail 'firewall section deletion failure was ignored'; fi

uci() {
	case "$*" in
		'-q get firewall.easytier_pro') return 0 ;;
		'-q get firewall.'*) return 1 ;;
		'-q delete firewall.easytier_pro') return 0 ;;
		'-q commit firewall') return 1 ;;
	esac
	return 1
}
etp_firewall_reload() {
	fail 'firewall reloaded after a UCI commit failure'
}
if etp_firewall_clear; then fail 'firewall UCI commit failure was ignored'; fi

uci() {
	case "$*" in
		'-q get firewall.easytier_pro') return 0 ;;
		'-q get firewall.'*) return 1 ;;
		'-q delete firewall.easytier_pro'|'-q commit firewall') return 0 ;;
	esac
	return 1
}
etp_firewall_reload() {
	return 1
}
if etp_firewall_clear; then fail 'firewall reload failure was ignored'; fi

etp_load_config() {
	ETP_INSTALL_DIR="$TEST_ROOT/runtime"
	ETP_ALLOW_ROUTER_ACCESS=1
	ETP_FORWARD_TO_LAN=0
	ETP_FORWARD_FROM_LAN=0
	ETP_LAN_ZONE=lan
}
etp_firewall_devices() {
	return 1
}
uci() {
	fail 'firewall state changed while runtime device discovery was unavailable'
}
if etp_firewall_sync; then fail 'unknown firewall device state was accepted as empty'; fi

EMPTY_FIREWALL_MARKER="$TEST_ROOT/empty-firewall-cleared"
etp_firewall_devices() {
	return 0
}
etp_firewall_clear() {
	: >"$EMPTY_FIREWALL_MARKER"
}
uci() {
	fail 'an empty runtime device set created a firewall zone'
}
etp_firewall_sync || fail 'empty runtime device set did not clear the firewall state'
[ -e "$EMPTY_FIREWALL_MARKER" ] || fail 'empty runtime device set left stale firewall state'

OLD_WORKSPACE='11111111-1111-4111-8111-111111111111'
NEW_WORKSPACE='22222222-2222-4222-8222-222222222222'
printf 'old-bootstrap-token\n' >"$ETP_BOOTSTRAP_TOKEN_FILE"
etp_load_config() {
	ETP_ACTIVE_WORKSPACE_ID="$OLD_WORKSPACE"
	ETP_CONFIG_SERVER='tcp://old-config.example.test:22020'
	ETP_ENABLED=1
}
etp_ensure_machine_id() {
	printf '33333333-3333-4333-8333-333333333333'
}
etp_console_request() {
	case "$2" in
		*/machines/*) ETP_HTTP_STATUS=404; return 0 ;;
		*) ETP_HTTP_STATUS=200; return 0 ;;
	esac
}
etp_latest_release() {
	: >"$1"
	return 0
}
jsonfilter() {
	case "$*" in
		*'@.owner'*) printf '%s\n' "$MOCK_TRANSACTION_OWNER" ;;
		*'@.backup_token'*) printf '%s\n' "$MOCK_BACKUP_TOKEN" ;;
		*'@.had_token'*) printf '%s\n' "$MOCK_HAD_TOKEN" ;;
		*'@.previous_workspace'*) printf '%s\n' "$MOCK_PREVIOUS_WORKSPACE" ;;
		*'@.previous_config_server'*) printf '%s\n' "$MOCK_PREVIOUS_CONFIG_SERVER" ;;
		*'@.previous_enabled'*) printf '%s\n' "$MOCK_PREVIOUS_ENABLED" ;;
		*'@.previous_running'*) printf '%s\n' "$MOCK_PREVIOUS_RUNNING" ;;
		*tenants*) printf '%s\n' "$NEW_WORKSPACE" ;;
		*web_config_server*) printf '%s\n' 'tcp://new-config.example.test:22020' ;;
		*bootstrap_token*) printf '%s\n' 'new-bootstrap-token' ;;
	esac
}
etp_write_connection_transaction() {
	MOCK_BACKUP_TOKEN="$1"
	MOCK_HAD_TOKEN="$2"
	MOCK_PREVIOUS_WORKSPACE="$3"
	MOCK_PREVIOUS_CONFIG_SERVER="$4"
	MOCK_PREVIOUS_ENABLED="$5"
	MOCK_PREVIOUS_RUNNING="$6"
	MOCK_TRANSACTION_OWNER="$(etp_process_identity)"
	printf '{}\n' >"$ETP_CONNECTION_TRANSACTION_FILE"
}
json_init() { :; }
json_add_string() { :; }
json_add_boolean() { :; }
json_add_int() { :; }
json_dump() { printf '{}\n'; }
json_cleanup() { :; }
etp_json_error() { :; }
MOCK_COMMIT_COUNT=0
uci() {
	case "$*" in
		*commit*)
			MOCK_COMMIT_COUNT=$((MOCK_COMMIT_COUNT + 1))
			[ "$MOCK_COMMIT_COUNT" -gt 1 ]
			;;
		*) return 0 ;;
	esac
}
etp_workspace_activate_execute "$NEW_WORKSPACE"
assert_eq "$(cat "$ETP_BOOTSTRAP_TOKEN_FILE")" 'old-bootstrap-token'
[ ! -e "$ETP_CONNECTION_TRANSACTION_FILE" ] || fail 'failed UCI update left a connection transaction behind'
assert_eq "$MOCK_COMMIT_COUNT" '2'

MOCK_CURRENT_WORKSPACE="$OLD_WORKSPACE"
MOCK_CURRENT_CONFIG_SERVER='tcp://old-config.example.test:22020'
MOCK_CURRENT_ENABLED=1
MOCK_PENDING_WORKSPACE="$MOCK_CURRENT_WORKSPACE"
MOCK_PENDING_CONFIG_SERVER="$MOCK_CURRENT_CONFIG_SERVER"
MOCK_PENDING_ENABLED="$MOCK_CURRENT_ENABLED"
etp_load_config() {
	ETP_ACTIVE_WORKSPACE_ID="$MOCK_CURRENT_WORKSPACE"
	ETP_CONFIG_SERVER="$MOCK_CURRENT_CONFIG_SERVER"
	ETP_ENABLED="$MOCK_CURRENT_ENABLED"
}
uci() {
	[ "${1:-}" != -q ] || shift
	case "${1:-}" in
		set)
			case "$2" in
				*.active_workspace_id=*) MOCK_PENDING_WORKSPACE="${2#*=}" ;;
				*.config_server=*) MOCK_PENDING_CONFIG_SERVER="${2#*=}" ;;
				*.enabled=*) MOCK_PENDING_ENABLED="${2#*=}" ;;
			esac
			;;
		commit)
			MOCK_CURRENT_WORKSPACE="$MOCK_PENDING_WORKSPACE"
			MOCK_CURRENT_CONFIG_SERVER="$MOCK_PENDING_CONFIG_SERVER"
			MOCK_CURRENT_ENABLED="$MOCK_PENDING_ENABLED"
			;;
		revert)
			MOCK_PENDING_WORKSPACE="$MOCK_CURRENT_WORKSPACE"
			MOCK_PENDING_CONFIG_SERVER="$MOCK_CURRENT_CONFIG_SERVER"
			MOCK_PENDING_ENABLED="$MOCK_CURRENT_ENABLED"
			;;
	esac
}
ETP_INIT_SCRIPT=/bin/false
etp_start_runtime_if_ready() {
	return 1
}
printf 'old-bootstrap-token\n' >"$ETP_BOOTSTRAP_TOKEN_FILE"
if etp_replace_connection 'new-bootstrap-token' 'tcp://new-config.example.test:22020' "$NEW_WORKSPACE" 1; then
	fail 'connection replacement succeeded while the new runtime failed to start'
fi
assert_eq "$(cat "$ETP_BOOTSTRAP_TOKEN_FILE")" 'old-bootstrap-token'
assert_eq "$MOCK_CURRENT_WORKSPACE" "$OLD_WORKSPACE"
assert_eq "$MOCK_CURRENT_CONFIG_SERVER" 'tcp://old-config.example.test:22020'
assert_eq "$MOCK_CURRENT_ENABLED" '1'
[ ! -e "$ETP_CONNECTION_TRANSACTION_FILE" ] || fail 'startup rollback left a connection transaction behind'
[ ! -e "$MOCK_BACKUP_TOKEN" ] || fail 'startup rollback left the old token backup behind'

MOCK_BACKUP_TOKEN="$ETP_STATE_DIR/.bootstrap-token.previous.987654"
MOCK_HAD_TOKEN=1
MOCK_PREVIOUS_WORKSPACE="$OLD_WORKSPACE"
MOCK_PREVIOUS_CONFIG_SERVER='tcp://old-config.example.test:22020'
MOCK_PREVIOUS_ENABLED=1
MOCK_PREVIOUS_RUNNING=0
MOCK_TRANSACTION_OWNER="$(etp_process_identity)"
MOCK_CURRENT_WORKSPACE="$NEW_WORKSPACE"
MOCK_CURRENT_CONFIG_SERVER='tcp://new-config.example.test:22020'
MOCK_CURRENT_ENABLED=1
MOCK_PENDING_WORKSPACE="$MOCK_CURRENT_WORKSPACE"
MOCK_PENDING_CONFIG_SERVER="$MOCK_CURRENT_CONFIG_SERVER"
MOCK_PENDING_ENABLED="$MOCK_CURRENT_ENABLED"
printf 'old-bootstrap-token\n' >"$MOCK_BACKUP_TOKEN"
printf 'new-bootstrap-token\n' >"$ETP_BOOTSTRAP_TOKEN_FILE"
printf '{}\n' >"$ETP_CONNECTION_TRANSACTION_FILE"
etp_recover_connection_state || fail 'active connection transaction check failed'
assert_eq "$(cat "$ETP_BOOTSTRAP_TOKEN_FILE")" 'new-bootstrap-token'
[ -e "$ETP_CONNECTION_TRANSACTION_FILE" ] || fail 'active connection transaction was rolled back'
MOCK_TRANSACTION_OWNER='999999:1'
etp_recover_connection_state || fail 'stale connection transaction was not recovered'
assert_eq "$(cat "$ETP_BOOTSTRAP_TOKEN_FILE")" 'old-bootstrap-token'
assert_eq "$MOCK_CURRENT_WORKSPACE" "$OLD_WORKSPACE"
assert_eq "$MOCK_CURRENT_CONFIG_SERVER" 'tcp://old-config.example.test:22020'
[ ! -e "$ETP_CONNECTION_TRANSACTION_FILE" ] || fail 'recovered connection transaction was not removed'

printf 'backend tests passed\n'
