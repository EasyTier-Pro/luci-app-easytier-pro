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
ETP_FUNCTIONS_LIB=/dev/null
ETP_JSHN_LIB=/dev/null
ETP_LIB_DIR="$PROJECT_ROOT/luci-app-easytier-pro/root/usr/share/easytier-pro"

. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

assert_eq() {
	[ "$1" = "$2" ] || fail "expected '$2', got '$1'"
}

assert_eq "$(etp_rfc3339_epoch '2026-08-08T12:34:56Z')" '1786192496'
assert_eq "$(etp_rfc3339_epoch '2026-08-08T12:34:56.987654321Z')" '1786192496'
assert_eq "$(etp_rfc3339_epoch '2026-08-08T12:34:56+08:00')" '1786163696'
assert_eq "$(etp_rfc3339_epoch '2026-08-08T12:34:56-05:30')" '1786212296'
if etp_rfc3339_epoch '2026-02-31T12:34:56Z' >/dev/null 2>&1; then
	fail 'an invalid RFC3339 calendar date was accepted'
fi
if etp_rfc3339_epoch '2026-08-08 12:34:56Z' >/dev/null 2>&1; then
	fail 'a non-RFC3339 timestamp was accepted'
fi

WORKSPACE_ID='11111111-1111-4111-8111-111111111111'
MACHINE_ID='22222222-2222-4222-8222-222222222222'
ENROLLMENT_KEY_ID='33333333-3333-4333-8333-333333333333'
REQUEST_LOG="$TEST_ROOT/requests"
REPLACEMENT_LOG="$TEST_ROOT/replacement"

mkdir -p "$ETP_STATE_DIR" "$ETP_RUN_DIR"

etp_load_config() {
	ETP_ACTIVE_WORKSPACE_ID=''
	ETP_CONFIG_SERVER=''
	ETP_ENABLED=0
}

etp_ensure_machine_id() {
	printf '%s\n' "$MACHINE_ID"
}

etp_console_request() {
	printf '%s %s\n' "$1" "$2" >>"$REQUEST_LOG"
	case "$2" in
		'/api/v1/auth/me') ETP_HTTP_STATUS=200 ;;
		*/devices)
			ETP_HTTP_STATUS=200
			printf '[{"machine_id":"%s","enrollment_key_id":"%s"}]\n' \
				"$MACHINE_ID" "$ENROLLMENT_KEY_ID" >"$4"
			;;
		*/device-enrollment-keys/*/secret)
			ETP_HTTP_STATUS=200
			printf '{"bootstrap_token":"restored-device-token"}\n' >"$4"
			;;
		*) ETP_HTTP_STATUS=201 ;;
	esac
}

etp_latest_release() {
	printf '{"web_config_server_url":"tcp://config.example.test:22020"}\n' >"$1"
}

jsonfilter() {
	case "$*" in
		*'@.tenants[*].id'*) printf '%s\n' "$WORKSPACE_ID" ;;
		*'@[0].machine_id'*) printf '%s\n' "$MACHINE_ID" ;;
		*'@[0].enrollment_key_id'*) printf '%s\n' "$ENROLLMENT_KEY_ID" ;;
		*'@[1].machine_id'*) : ;;
		*'@.web_config_server_url'*) printf '%s\n' 'tcp://config.example.test:22020' ;;
		*'@.bootstrap_token'*) printf '%s\n' 'restored-device-token' ;;
	esac
}

etp_replace_connection() {
	printf '%s\n%s\n%s\n' "$1" "$2" "$3" >"$REPLACEMENT_LOG"
	ETP_CONNECTION_NEEDS_DOWNLOAD=0
}

json_init() { :; }
json_add_string() { :; }
json_add_boolean() { :; }
json_dump() { printf '{"ok":true}\n'; }
json_cleanup() { :; }
etp_json_error() { fail "unexpected error: $1"; }

etp_workspace_activate_execute "$WORKSPACE_ID" recover '' >/dev/null

assert_eq "$(sed -n '1p' "$REPLACEMENT_LOG")" 'restored-device-token'
assert_eq "$(sed -n '2p' "$REPLACEMENT_LOG")" 'tcp://config.example.test:22020'
assert_eq "$(sed -n '3p' "$REPLACEMENT_LOG")" "$WORKSPACE_ID"
grep -Fq "GET /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys/$ENROLLMENT_KEY_ID/secret" "$REQUEST_LOG" || \
	fail 'the current device enrollment key secret was not recovered'
if grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG"; then
	fail 'recovering an existing device created a new enrollment key'
fi

: >"$REQUEST_LOG"
etp_workspace_activate_execute "$WORKSPACE_ID" auto '' >/dev/null
assert_eq "$(sed -n '1p' "$REPLACEMENT_LOG")" 'restored-device-token'
if grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG"; then
	fail 'automatic enrollment ignored the current device key'
fi

: >"$REQUEST_LOG"
etp_console_request() {
	printf '%s %s\n' "$1" "$2" >>"$REQUEST_LOG"
	case "$2" in
		'/api/v1/auth/me') ETP_HTTP_STATUS=200 ;;
		*/devices) ETP_HTTP_STATUS=200; printf '[]\n' >"$4" ;;
		*/device-enrollment-keys)
			ETP_HTTP_STATUS=200
			printf '[{"id":"%s","reusable":true,"pre_approved":true,"revoked":false,"used_count":2,"lifecycle_state":"active","desired_state":"present"}]\n' "$ENROLLMENT_KEY_ID" >"$4"
			;;
		*/device-enrollment-keys/*/secret)
			ETP_HTTP_STATUS=200
			printf '{"bootstrap_token":"shared-device-token"}\n' >"$4"
			;;
		*) ETP_HTTP_STATUS=500 ;;
	esac
}

jsonfilter() {
	case "$*" in
		*'@.tenants[*].id'*) printf '%s\n' "$WORKSPACE_ID" ;;
		*'@.web_config_server_url'*) printf '%s\n' 'tcp://config.example.test:22020' ;;
		*'@[0].id'*) printf '%s\n' "$ENROLLMENT_KEY_ID" ;;
		*'@[0].reusable'*) printf '%s\n' 'true' ;;
		*'@[0].pre_approved'*) printf '%s\n' 'true' ;;
		*'@[0].revoked'*) printf '%s\n' 'false' ;;
		*'@[0].used_count'*) printf '%s\n' '2' ;;
		*'@[0].lifecycle_state'*) printf '%s\n' 'active' ;;
		*'@[0].desired_state'*) printf '%s\n' 'present' ;;
		*'@[0].expires_at'*) : ;;
		*'@[1].id'*) : ;;
		*'@.bootstrap_token'*) printf '%s\n' 'shared-device-token' ;;
	esac
}

etp_workspace_activate_execute "$WORKSPACE_ID" existing "$ENROLLMENT_KEY_ID" >/dev/null

assert_eq "$(sed -n '1p' "$REPLACEMENT_LOG")" 'shared-device-token'
grep -Fq "GET /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG" || \
	fail 'the reusable enrollment key list was not validated'
grep -Fq "GET /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys/$ENROLLMENT_KEY_ID/secret" "$REQUEST_LOG" || \
	fail 'the selected reusable enrollment key secret was not loaded'
if grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG"; then
	fail 'selecting a reusable enrollment key created a new key'
fi

: >"$REQUEST_LOG"
JSON_BOOLEAN_LOG="$TEST_ROOT/json-booleans"
: >"$JSON_BOOLEAN_LOG"
etp_console_request() {
	printf '%s %s\n' "$1" "$2" >>"$REQUEST_LOG"
	case "$1 $2" in
		'GET /api/v1/auth/me') ETP_HTTP_STATUS=200 ;;
		GET\ */devices) ETP_HTTP_STATUS=200; printf '[]\n' >"$4" ;;
		POST\ */device-enrollment-keys)
			ETP_HTTP_STATUS=201
			printf '{"bootstrap_token":"new-shared-token"}\n' >"$4"
			;;
		*) ETP_HTTP_STATUS=500 ;;
	esac
}

jsonfilter() {
	case "$*" in
		*'@.tenants[*].id'*) printf '%s\n' "$WORKSPACE_ID" ;;
		*'@.web_config_server_url'*) printf '%s\n' 'tcp://config.example.test:22020' ;;
		*'@.bootstrap_token'*) printf '%s\n' 'new-shared-token' ;;
	esac
}

json_add_boolean() {
	printf '%s=%s\n' "$1" "$2" >>"$JSON_BOOLEAN_LOG"
}

etp_workspace_activate_execute "$WORKSPACE_ID" shared '' >/dev/null

assert_eq "$(sed -n '1p' "$REPLACEMENT_LOG")" 'new-shared-token'
grep -Fqx 'reusable=1' "$JSON_BOOLEAN_LOG" || fail 'a shared enrollment key was not reusable'
grep -Fqx 'pre_approved=1' "$JSON_BOOLEAN_LOG" || fail 'a shared enrollment key was not pre-approved'
grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG" || \
	fail 'the shared enrollment key was not created'

: >"$REQUEST_LOG"
: >"$JSON_BOOLEAN_LOG"
etp_workspace_activate_execute "$WORKSPACE_ID" dedicated '' >/dev/null
grep -Fqx 'reusable=0' "$JSON_BOOLEAN_LOG" || fail 'a dedicated enrollment key was reusable'
grep -Fqx 'pre_approved=1' "$JSON_BOOLEAN_LOG" || fail 'a dedicated enrollment key was not pre-approved'
grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG" || \
	fail 'the dedicated enrollment key was not created'

SHARED_KEY_ID='44444444-4444-4444-8444-444444444444'
REVOKED_KEY_ID='55555555-5555-4555-8555-555555555555'
: >"$REQUEST_LOG"
etp_console_request() {
	printf '%s %s\n' "$1" "$2" >>"$REQUEST_LOG"
	case "$2" in
		'/api/v1/auth/me') ETP_HTTP_STATUS=200 ;;
		*/devices)
			ETP_HTTP_STATUS=200
			printf '[{"machine_id":"%s","enrollment_key_id":"%s"}]\n' \
				"$MACHINE_ID" "$ENROLLMENT_KEY_ID" >"$4"
			;;
		*/device-enrollment-keys)
			ETP_HTTP_STATUS=200
			printf '[{"id":"%s"},{"id":"%s"},{"id":"%s"}]\n' \
				"$ENROLLMENT_KEY_ID" "$SHARED_KEY_ID" "$REVOKED_KEY_ID" >"$4"
			;;
		*) ETP_HTTP_STATUS=500 ;;
	esac
}

jsonfilter() {
	case "$*" in
		*'@.tenants[*].id'*) printf '%s\n' "$WORKSPACE_ID" ;;
		*'@[0].machine_id'*) printf '%s\n' "$MACHINE_ID" ;;
		*'@[0].enrollment_key_id'*) printf '%s\n' "$ENROLLMENT_KEY_ID" ;;
		*'@[0].id'*) printf '%s\n' "$ENROLLMENT_KEY_ID" ;;
		*'@[0].display_name'*) printf '%s\n' 'This router' ;;
		*'@[0].key_code'*) printf '%s\n' 'ET-LOCAL' ;;
		*'@[0].reusable'*) printf '%s\n' 'false' ;;
		*'@[0].pre_approved'*) printf '%s\n' 'true' ;;
		*'@[0].revoked'*) printf '%s\n' 'false' ;;
		*'@[0].used_count'*) printf '%s\n' '1' ;;
		*'@[0].lifecycle_state'*) printf '%s\n' 'active' ;;
		*'@[0].desired_state'*) printf '%s\n' 'present' ;;
		*'@[0].expires_at'*) : ;;
		*'@[1].id'*) printf '%s\n' "$SHARED_KEY_ID" ;;
		*'@[1].display_name'*) printf '%s\n' 'OpenWrt routers' ;;
		*'@[1].key_code'*) printf '%s\n' 'ET-SHARED' ;;
		*'@[1].reusable'*) printf '%s\n' 'true' ;;
		*'@[1].pre_approved'*) printf '%s\n' 'true' ;;
		*'@[1].revoked'*) printf '%s\n' 'false' ;;
		*'@[1].used_count'*) printf '%s\n' '3' ;;
		*'@[1].lifecycle_state'*) printf '%s\n' 'active' ;;
		*'@[1].desired_state'*) printf '%s\n' 'present' ;;
		*'@[1].expires_at'*) : ;;
		*'@[2].id'*) printf '%s\n' "$REVOKED_KEY_ID" ;;
		*'@[2].reusable'*) printf '%s\n' 'true' ;;
		*'@[2].revoked'*) printf '%s\n' 'true' ;;
		*'@[2].lifecycle_state'*) printf '%s\n' 'active' ;;
		*'@[2].desired_state'*) printf '%s\n' 'present' ;;
		*'@[2].expires_at'*) : ;;
		*'@[3].id'*) : ;;
	esac
}

JSON_FIELDS=''
json_init() { JSON_FIELDS=''; }
json_add_field() {
	local name="$1" value="$2"
	value="$(printf '%s' "$value" | sed 's/\\/\\\\/g; s/"/\\"/g')"
	[ -z "$JSON_FIELDS" ] || JSON_FIELDS="$JSON_FIELDS,"
	JSON_FIELDS="$JSON_FIELDS\"$name\":\"$value\""
}
json_add_string() { json_add_field "$1" "$2"; }
json_add_boolean() {
	[ -z "$JSON_FIELDS" ] || JSON_FIELDS="$JSON_FIELDS,"
	JSON_FIELDS="$JSON_FIELDS\"$1\":$([ "$2" = 1 ] || [ "$2" = true ] && printf true || printf false)"
}
json_add_int() {
	[ -z "$JSON_FIELDS" ] || JSON_FIELDS="$JSON_FIELDS,"
	JSON_FIELDS="$JSON_FIELDS\"$1\":$2"
}
json_dump() { printf '{%s}\n' "$JSON_FIELDS"; }
json_cleanup() { :; }

options="$(etp_workspace_enrollment_options "$WORKSPACE_ID")"

printf '%s' "$options" | grep -Fq "$ENROLLMENT_KEY_ID" || fail 'the current device key was not offered'
printf '%s' "$options" | grep -Fq "$SHARED_KEY_ID" || fail 'the reusable key was not offered'
if printf '%s' "$options" | grep -Fq "$REVOKED_KEY_ID"; then
	fail 'a revoked enrollment key was offered'
fi
case "$options" in
	*bootstrap_token*|*secret*|*tenant_id*) fail 'enrollment options exposed secret Console data' ;;
esac

: >"$REQUEST_LOG"
ACTIVATION_ERROR=''
etp_console_request() {
	printf '%s %s\n' "$1" "$2" >>"$REQUEST_LOG"
	case "$1 $2" in
		'GET /api/v1/auth/me') ETP_HTTP_STATUS=200 ;;
		GET\ */devices) return 1 ;;
		GET\ */device-enrollment-keys)
			ETP_HTTP_STATUS=200
			printf '[]\n' >"$4"
			;;
		POST\ */device-enrollment-keys)
			ETP_HTTP_STATUS=201
			printf '{"bootstrap_token":"unexpected-new-token"}\n' >"$4"
			;;
		*) ETP_HTTP_STATUS=500 ;;
	esac
}
jsonfilter() {
	case "$*" in
		*'@.tenants[*].id'*) printf '%s\n' "$WORKSPACE_ID" ;;
		*'@.web_config_server_url'*) printf '%s\n' 'tcp://config.example.test:22020' ;;
		*'@.bootstrap_token'*) printf '%s\n' 'unexpected-new-token' ;;
	esac
}
etp_json_error() { ACTIVATION_ERROR="$1"; }

etp_workspace_activate_execute "$WORKSPACE_ID" auto '' >/dev/null

assert_eq "$ACTIVATION_ERROR" 'enrollment_lookup_failed'
if grep -Fq "POST /api/v1/tenants/$WORKSPACE_ID/device-enrollment-keys" "$REQUEST_LOG"; then
	fail 'a machine lookup failure created a new enrollment key'
fi

printf 'enrollment backend tests passed\n'
