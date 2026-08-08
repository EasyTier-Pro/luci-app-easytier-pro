#!/bin/sh

ETP_STATE_DIR="${ETP_STATE_DIR:-/etc/easytier-pro}"
ETP_RUN_DIR="${ETP_RUN_DIR:-/tmp/easytier-pro}"
ETP_CONFIG="${ETP_CONFIG:-easytier-pro}"
ETP_INIT_SCRIPT="${ETP_INIT_SCRIPT:-/etc/init.d/easytier-pro}"
ETP_BOOTSTRAP_TOKEN_FILE="${ETP_BOOTSTRAP_TOKEN_FILE:-$ETP_STATE_DIR/bootstrap-token}"
ETP_SESSION_FILE="${ETP_SESSION_FILE:-$ETP_STATE_DIR/console-session.json}"
ETP_MACHINE_ID_FILE="${ETP_MACHINE_ID_FILE:-$ETP_STATE_DIR/machine-id}"
ETP_DEVICE_AUTH_FILE="${ETP_DEVICE_AUTH_FILE:-$ETP_RUN_DIR/device-auth.json}"
ETP_DOWNLOAD_STATUS_FILE="${ETP_DOWNLOAD_STATUS_FILE:-$ETP_RUN_DIR/download-status.json}"
ETP_RPC_PORTAL="${ETP_RPC_PORTAL:-127.0.0.1:15888}"
ETP_CONNECTION_HEALTH_ATTEMPTS="${ETP_CONNECTION_HEALTH_ATTEMPTS:-90}"
ETP_RUNTIME_MUTATION_LOCK="${ETP_RUNTIME_MUTATION_LOCK:-$ETP_RUN_DIR/runtime-mutation.lock}"

ETP_FUNCTIONS_LIB="${ETP_FUNCTIONS_LIB:-/lib/functions.sh}"
ETP_JSHN_LIB="${ETP_JSHN_LIB:-/usr/share/libubox/jshn.sh}"
[ -r "$ETP_FUNCTIONS_LIB" ] && . "$ETP_FUNCTIONS_LIB"
[ -r "$ETP_JSHN_LIB" ] && . "$ETP_JSHN_LIB"

etp_log() {
	logger -t easytier-pro -- "$1"
}

etp_prepare_dirs() {
	umask 077
	mkdir -p "$ETP_STATE_DIR" "$ETP_RUN_DIR" || return 1
	chmod 700 "$ETP_STATE_DIR" "$ETP_RUN_DIR" 2>/dev/null || return 1
}

etp_load_config() {
	ETP_ENABLED=0
	ETP_CONSOLE_URL='https://api.console.easytier.net'
	ETP_ALLOW_INSECURE_CONSOLE=0
	ETP_CONFIG_SERVER=''
	ETP_INSTALL_DIR='/usr/lib/easytier-pro'
	ETP_ACTIVE_WORKSPACE_ID=''
	ETP_ALLOW_ROUTER_ACCESS=1
	ETP_FORWARD_TO_LAN=0
	ETP_FORWARD_FROM_LAN=0
	ETP_LAN_ZONE='lan'

	config_load "$ETP_CONFIG"
	config_get_bool ETP_ENABLED main enabled 0
	config_get ETP_CONSOLE_URL main console_url "$ETP_CONSOLE_URL"
	config_get_bool ETP_ALLOW_INSECURE_CONSOLE main allow_insecure_console 0
	config_get ETP_CONFIG_SERVER main config_server ''
	config_get ETP_INSTALL_DIR main install_dir "$ETP_INSTALL_DIR"
	config_get ETP_ACTIVE_WORKSPACE_ID main active_workspace_id ''
	config_get_bool ETP_ALLOW_ROUTER_ACCESS main allow_router_access 1
	config_get_bool ETP_FORWARD_TO_LAN main forward_to_lan 0
	config_get_bool ETP_FORWARD_FROM_LAN main forward_from_lan 0
	config_get ETP_LAN_ZONE main lan_zone 'lan'

	ETP_CONSOLE_URL="${ETP_CONSOLE_URL%/}"
}

etp_valid_console_url() {
	case "$1" in
		https://[A-Za-z0-9]*|https://\[*) ;;
		http://[A-Za-z0-9]*|http://\[*) [ "${2:-0}" = 1 ] || return 1 ;;
		*) return 1 ;;
	esac
	! printf '%s' "$1" | grep -q '[[:space:][:cntrl:]]'
}

etp_valid_install_dir() {
	case "$1" in
		/|/bin|/sbin|/lib|/etc|/usr|/var|/root|'') return 1 ;;
		/*) ;;
		*) return 1 ;;
	esac
	case "$1" in *'..'*) return 1 ;; esac
	printf '%s' "$1" | grep -q '[[:cntrl:]]' && return 1
	return 0
}

etp_valid_uuid() {
	printf '%s\n' "$1" | grep -Eq '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
}

etp_valid_secret() {
	[ -n "$1" ] || return 1
	! printf '%s' "$1" | grep -q '[[:cntrl:]]'
}

etp_valid_config_server() {
	case "$1" in
		tcp://*|udp://*|quic://*|http://*|https://*|ws://*|wss://*) ;;
		*) return 1 ;;
	esac
	[ "${1%/}" != "${1%%://*}:/" ] || return 1
	! printf '%s' "$1" | grep -q '[[:space:][:cntrl:]]'
}

etp_runtime_api_healthy() {
	local cli="$ETP_INSTALL_DIR/easytier-cli" output rc=1
	[ -x "$cli" ] || return 1
	output="$(mktemp "$ETP_RUN_DIR/.cli-health.XXXXXX")" || return 1
	if "$cli" -p "$ETP_RPC_PORTAL" -o json node info >"$output" 2>&1; then
		rc=0
	elif grep -Fqx 'Error: no running instances found' "$output"; then
		# The management RPC is ready, but the router has not joined a network.
		rc=0
	fi
	rm -f "$output"
	return "$rc"
}

etp_atomic_write() {
	local target="$1" mode="${2:-600}" dir tmp
	dir="${target%/*}"
	mkdir -p "$dir" || return 1
	tmp="$(mktemp "$dir/.${target##*/}.XXXXXX")" || return 1
	if ! chmod "$mode" "$tmp" || ! cat >"$tmp" || ! mv -f "$tmp" "$target"; then
		rm -f "$tmp"
		return 1
	fi
}

etp_sync_state() {
	sync
}

etp_process_identity() {
	local pid="${1:-$$}" start_time
	case "$pid" in ''|*[!0-9]*) return 1 ;; esac
	start_time="$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)"
	case "$start_time" in ''|*[!0-9]*) return 1 ;; esac
	printf '%s:%s' "$pid" "$start_time"
}

etp_process_identity_alive() {
	local identity="$1" pid expected current
	case "$identity" in *:*) ;; *) return 1 ;; esac
	pid="${identity%%:*}"
	expected="${identity#*:}"
	case "$pid:$expected" in *[!0-9:]*) return 1 ;; esac
	kill -0 "$pid" 2>/dev/null || return 1
	current="$(etp_process_identity "$pid")" || return 1
	[ "$current" = "$identity" ]
}

etp_lock_acquire() {
	local lock="$1" max_attempts="${2:-30}" attempt=0 identity owner
	case "$lock" in "$ETP_RUN_DIR"/*.lock) ;; *) return 1 ;; esac
	case "$max_attempts" in ''|*[!0-9]*) return 1 ;; esac
	identity="$(etp_process_identity)" || return 1
	while [ "$attempt" -lt "$max_attempts" ]; do
		if ln -s "$identity" "$lock" 2>/dev/null; then
			return 0
		fi
		owner="$(readlink "$lock" 2>/dev/null)"
		if [ -n "$owner" ] && ! etp_process_identity_alive "$owner"; then
			rm -f "$lock" 2>/dev/null || true
			continue
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	return 1
}

etp_lock_release() {
	local lock="$1" identity owner
	case "$lock" in "$ETP_RUN_DIR"/*.lock) ;; *) return 1 ;; esac
	identity="$(etp_process_identity)" || return 1
	owner="$(readlink "$lock" 2>/dev/null)"
	[ "$owner" = "$identity" ] || return 1
	rm -f "$lock"
}

etp_transaction_owner_active() {
	local transaction_file="$1" owner
	[ -r "$transaction_file" ] || return 1
	owner="$(jsonfilter -i "$transaction_file" -e '@.owner' 2>/dev/null)"
	etp_process_identity_alive "$owner"
}

etp_save_bootstrap_token() {
	etp_valid_secret "$1" || return 1
	printf '%s\n' "$1" | etp_atomic_write "$ETP_BOOTSTRAP_TOKEN_FILE" 600
}

etp_read_bootstrap_token() {
	[ -r "$ETP_BOOTSTRAP_TOKEN_FILE" ] || return 1
	IFS= read -r ETP_BOOTSTRAP_TOKEN <"$ETP_BOOTSTRAP_TOKEN_FILE" || return 1
	etp_valid_secret "$ETP_BOOTSTRAP_TOKEN" || return 1
	printf '%s' "$ETP_BOOTSTRAP_TOKEN"
}

etp_random_uuid() {
	local value random
	if [ -r /proc/sys/kernel/random/uuid ]; then
		IFS= read -r value </proc/sys/kernel/random/uuid
	else
		random="$(hexdump -n 16 -e '16/1 "%02x"' /dev/urandom 2>/dev/null)"
		[ "${#random}" -eq 32 ] || return 1
		value="$(printf '%s' "$random" | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12})$/\1-\2-\3-\4-\5/')"
	fi
	etp_valid_uuid "$value" || return 1
	printf '%s' "$value"
}

etp_ensure_machine_id() {
	local machine_id
	if [ -r "$ETP_MACHINE_ID_FILE" ]; then
		IFS= read -r machine_id <"$ETP_MACHINE_ID_FILE"
		if etp_valid_uuid "$machine_id"; then
			printf '%s' "$machine_id"
			return 0
		fi
	fi

	machine_id="$(etp_random_uuid)" || return 1
	printf '%s\n' "$machine_id" | etp_atomic_write "$ETP_MACHINE_ID_FILE" 600 || return 1
	printf '%s' "$machine_id"
}

etp_json_error() {
	json_init
	json_add_boolean ok 0
	json_add_string error "$1"
	[ -n "${2:-}" ] && json_add_string message "$2"
	json_dump
	json_cleanup
}

etp_json_ok() {
	json_init
	json_add_boolean ok 1
	[ -n "${1:-}" ] && json_add_string message "$1"
	json_dump
	json_cleanup
}

etp_write_curl_auth_config() {
	local token="$1" target="$2"
	etp_valid_secret "$token" || return 1
	{
		printf 'header = "Authorization: Bearer '
		printf '%s' "$token" | sed 's/[\\"]/\\&/g'
		printf '"\n'
	} | etp_atomic_write "$target" 600
}

etp_http_request() {
	local method="$1" url="$2" body_file="$3" output_file="$4"
	local access_token="${5:-}" idempotency_key="${6:-}" content_type="${7:-application/json}"
	local curl_config='' status rc

	: >"$output_file" || return 1
	chmod 600 "$output_file" 2>/dev/null || return 1
	set -- --silent --show-error --connect-timeout 10 --max-time 30 \
		--output "$output_file" --write-out '%{http_code}' --request "$method"
	if [ -n "$access_token" ]; then
		curl_config="$(mktemp "$ETP_RUN_DIR/.curl-auth.XXXXXX")" || return 1
		etp_write_curl_auth_config "$access_token" "$curl_config" || {
			rm -f "$curl_config"
			return 1
		}
		set -- "$@" --config "$curl_config"
	fi
	[ -n "$idempotency_key" ] && set -- "$@" --header "Idempotency-Key: $idempotency_key"
	if [ -n "$body_file" ]; then
		set -- "$@" --header "Content-Type: $content_type" --data-binary "@$body_file"
	fi
	status="$(curl "$@" "$url")"
	rc=$?
	[ -n "$curl_config" ] && rm -f "$curl_config"
	[ "$rc" -eq 0 ] || return "$rc"
	ETP_HTTP_STATUS="$status"
	return 0
}

etp_console_public_request() {
	local method="$1" path="$2" body_file="$3" output_file="$4"
	local content_type="${5:-application/json}"
	etp_load_config
	etp_valid_console_url "$ETP_CONSOLE_URL" "$ETP_ALLOW_INSECURE_CONSOLE" || return 2
	etp_http_request "$method" "$ETP_CONSOLE_URL$path" "$body_file" "$output_file" '' '' "$content_type"
}

etp_set_uci_option() {
	uci -q set "$ETP_CONFIG.main.$1=$2" && uci -q commit "$ETP_CONFIG"
}

etp_first_line() {
	IFS= read -r ETP_FIRST_LINE
	printf '%s' "$ETP_FIRST_LINE"
}

etp_valid_json_file() {
	local input_file="$1"
	[ -r "$input_file" ] || return 1
	ucode -e 'json(require("fs").readfile(ARGV[0]));' "$input_file" \
		>/dev/null 2>&1
}

etp_runtime_devices_from_info() {
	local info_file="$1" dev cidr addresses
	[ -r "$info_file" ] || return 1
	etp_valid_json_file "$info_file" || return 1
	addresses="$(ip -o -4 addr show 2>/dev/null)" || return 1
	{
		{
			jsonfilter -i "$info_file" -e '@.dev_name' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@.result.dev_name' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@[*].dev_name' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@[*].result.dev_name' 2>/dev/null || :
		} | while IFS= read -r dev; do
			case "$dev" in
				''|*[!A-Za-z0-9_.:-]*) continue ;;
			esac
			[ -e "/sys/class/net/$dev" ] && printf '%s\n' "$dev"
		done

		{
			jsonfilter -i "$info_file" -e '@.ipv4_addr' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@.result.ipv4_addr' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@[*].ipv4_addr' 2>/dev/null || :
			jsonfilter -i "$info_file" -e '@[*].result.ipv4_addr' 2>/dev/null || :
		} | while IFS= read -r cidr; do
			case "$cidr" in
				''|*[!0-9./]*) continue ;;
			esac
			printf '%s\n' "$addresses" |
				awk -v wanted="$cidr" '$3 == "inet" && $4 == wanted { print $2 }'
		done | while IFS= read -r dev; do
			case "$dev" in
				''|*[!A-Za-z0-9_.:-]*) continue ;;
			esac
			[ -e "/sys/class/net/$dev" ] && printf '%s\n' "$dev"
		done
	} | sort -u
}
