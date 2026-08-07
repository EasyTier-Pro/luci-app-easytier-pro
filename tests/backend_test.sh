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

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

assert_eq() {
	[ "$1" = "$2" ] || fail "expected '$2', got '$1'"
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

PID_SEQUENCE_FILE="$TEST_ROOT/service-pids"
etp_update_service_pid() {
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
	ETP_HTTP_STATUS=400
	return 0
}
if etp_refresh_session; then fail 'OAuth refresh rejection unexpectedly succeeded'; fi
[ ! -f "$ETP_SESSION_FILE" ] || fail 'OAuth refresh rejection kept an invalid Console session'

printf 'backend tests passed\n'
