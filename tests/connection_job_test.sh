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
ETP_CONNECTION_CHANGE_WORKER="$TEST_ROOT/slow-worker"
WORKER_LOG="$TEST_ROOT/worker.log"
export ETP_STATE_DIR ETP_RUN_DIR ETP_BOOTSTRAP_TOKEN_FILE ETP_SESSION_FILE
export ETP_MACHINE_ID_FILE ETP_DEVICE_AUTH_FILE ETP_FUNCTIONS_LIB ETP_JSHN_LIB
export ETP_LIB_DIR ETP_CONNECTION_CHANGE_WORKER WORKER_LOG

. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

json_escape() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

json_init() {
	MOCK_JSON_FIELDS=''
}

json_add_field() {
	local name value
	name="$(json_escape "$1")"
	value="$2"
	[ -z "$MOCK_JSON_FIELDS" ] || MOCK_JSON_FIELDS="$MOCK_JSON_FIELDS,"
	MOCK_JSON_FIELDS="$MOCK_JSON_FIELDS\"$name\":$value"
}

json_add_string() {
	json_add_field "$1" "\"$(json_escape "$2")\""
}

json_add_boolean() {
	json_add_field "$1" "$([ "$2" = 1 ] && printf true || printf false)"
}

json_add_int() {
	json_add_field "$1" "$2"
}

json_dump() {
	printf '{%s}\n' "$MOCK_JSON_FIELDS"
}

json_cleanup() {
	:
}

jsonfilter() {
	local input='' expression=''
	while [ "$#" -gt 0 ]; do
		case "$1" in
			-i) input="$2"; shift 2 ;;
			-e) expression="$2"; shift 2 ;;
			*) shift ;;
		esac
	done
	python3 - "$input" "$expression" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    value = json.load(handle)
key = sys.argv[2].removeprefix("@.")
result = value.get(key)
if isinstance(result, bool):
    print("true" if result else "false")
elif result is not None:
    print(result)
PY
}

etp_json_error() {
	json_init
	json_add_boolean ok 0
	json_add_string error "$1"
	json_dump
	json_cleanup
}

printf '%s\n' \
	'#!/bin/sh' \
	'printf "%s\\n" "$1" >"$WORKER_LOG"' \
	'sleep 4' >"$ETP_CONNECTION_CHANGE_WORKER"
chmod 755 "$ETP_CONNECTION_CHANGE_WORKER"

WORKSPACE_ID='11111111-1111-4111-8111-111111111111'
start_time="$(date +%s)"
response="$(etp_workspace_activate "$WORKSPACE_ID" shared '')"
elapsed=$(( $(date +%s) - start_time ))
[ "$elapsed" -lt 3 ] || fail "workspace activation waited $elapsed seconds for its worker"

operation_id="$(printf '%s' "$response" | python3 -c \
	'import json,sys; value=json.load(sys.stdin); assert value["ok"] is True; print(value["operation_id"])')"
etp_valid_uuid "$operation_id" || fail 'workspace activation did not return an operation UUID'

attempt=0
while [ ! -s "$WORKER_LOG" ] && [ "$attempt" -lt 20 ]; do
	attempt=$((attempt + 1))
	sleep 0.05
done
[ -s "$WORKER_LOG" ] || fail 'the detached connection worker did not start'
[ "$(cat "$WORKER_LOG")" = "$operation_id" ] || fail 'the worker received the wrong operation ID'

request_file="$ETP_RUN_DIR/connection-change.$operation_id.request.json"
status_file="$ETP_RUN_DIR/connection-change.$operation_id.status.json"
[ -r "$request_file" ] || fail 'the queued connection request was not persisted'
[ "$(stat -c '%a' "$request_file")" = 600 ] || fail 'the connection request is not root-only'
python3 - "$request_file" <<'PY' || fail 'the queued workspace request is invalid'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    request = json.load(handle)
assert request == {
    "kind": "workspace",
    "workspace_id": "11111111-1111-4111-8111-111111111111",
    "enrollment_mode": "shared",
    "enrollment_key_id": "",
}
assert "bootstrap_token" not in request
PY
[ "$(jsonfilter -i "$status_file" -e '@.state')" = queued ] || \
	fail 'the initial connection status is not queued'

public_status="$(etp_connection_change_status "$operation_id")"
printf '%s' "$public_status" | python3 -c '
import json, sys
value = json.load(sys.stdin)
assert value["ok"] is True
assert value["state"] == "queued"
assert "owner" not in value
' || fail 'the public connection status leaked internal state'

busy_response="$(etp_workspace_activate "$WORKSPACE_ID" dedicated '')"
printf '%s' "$busy_response" | python3 -c '
import json, sys
value = json.load(sys.stdin)
assert value == {"ok": False, "error": "connection_change_busy"}
' || fail 'a second connection task was accepted while one was queued'

rm -f "$request_file" "$status_file" "$ETP_CONNECTION_CHANGE_CURRENT_FILE"
worker_operation_id="$(etp_random_uuid)"
etp_connection_change_request_write "$worker_operation_id" workspace "$WORKSPACE_ID" \
	shared '' '' ''
etp_connection_change_status_write "$worker_operation_id" queued queued workspace "$WORKSPACE_ID"
printf '%s\n' "$worker_operation_id" | etp_atomic_write "$ETP_CONNECTION_CHANGE_CURRENT_FILE" 600
etp_workspace_activate_execute() {
	printf '{"ok":true,"needs_download":true}\n'
}
etp_connection_change_run "$worker_operation_id" || fail 'the background worker rejected a valid request'
[ ! -e "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ] || fail 'a completed task remained current'
[ ! -e "$(etp_connection_change_file "$worker_operation_id" request)" ] || \
	fail 'a completed task retained its private request'
completed_status="$(etp_connection_change_status "$worker_operation_id")"
printf '%s' "$completed_status" | python3 -c '
import json, sys
value = json.load(sys.stdin)
assert value["state"] == "completed"
assert value["kind"] == "workspace"
assert value["needs_download"] is True
' || fail 'the worker did not publish its completed result'

failed_operation_id="$(etp_random_uuid)"
etp_connection_change_request_write "$failed_operation_id" workspace "$WORKSPACE_ID" \
	dedicated '' '' ''
etp_connection_change_status_write "$failed_operation_id" queued queued workspace "$WORKSPACE_ID"
printf '%s\n' "$failed_operation_id" | etp_atomic_write "$ETP_CONNECTION_CHANGE_CURRENT_FILE" 600
etp_workspace_activate_execute() {
	printf '{"ok":false,"error":"enrollment_failed"}\n'
}
etp_connection_change_run "$failed_operation_id" || fail 'the worker could not publish a failed result'
[ -e "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ] || fail 'a failed task cannot be resumed after reload'
[ ! -e "$(etp_connection_change_file "$failed_operation_id" request)" ] || \
	fail 'a failed task retained its private request'
failed_status="$(etp_connection_change_status "$failed_operation_id")"
printf '%s' "$failed_status" | python3 -c '
import json, sys
value = json.load(sys.stdin)
assert value["state"] == "failed"
assert value["error"] == "enrollment_failed"
' || fail 'the worker did not publish its failure'

token_response="$(etp_connect_token 'temporary-device-token' 'tcp://config.example.test:22020')"
token_operation_id="$(printf '%s' "$token_response" | python3 -c \
	'import json,sys; print(json.load(sys.stdin)["operation_id"])')"
token_request="$(etp_connection_change_file "$token_operation_id" request)"
[ "$(stat -c '%a' "$token_request")" = 600 ] || fail 'the queued device token is not root-only'
python3 - "$token_request" <<'PY' || fail 'the queued device-token request is invalid'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    request = json.load(handle)
assert request["kind"] == "token"
assert request["bootstrap_token"] == "temporary-device-token"
assert request["config_server"] == "tcp://config.example.test:22020"
PY
case "$(etp_connection_change_status "$token_operation_id")" in
	*temporary-device-token*) fail 'the public task status exposed a device token' ;;
esac

printf 'connection job tests passed\n'
