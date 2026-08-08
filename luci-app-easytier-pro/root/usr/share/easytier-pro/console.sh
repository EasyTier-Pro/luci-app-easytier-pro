#!/bin/sh

ETP_LIB_DIR="${ETP_LIB_DIR:-/usr/share/easytier-pro}"
. "$ETP_LIB_DIR/common.sh"

ETP_SESSION_LOCK="${ETP_SESSION_LOCK:-$ETP_RUN_DIR/session.lock}"
ETP_CONNECTION_TRANSACTION_FILE="${ETP_CONNECTION_TRANSACTION_FILE:-$ETP_STATE_DIR/connection-transaction.json}"
ETP_CONNECTION_CHANGE_WORKER="${ETP_CONNECTION_CHANGE_WORKER:-/usr/libexec/easytier-pro-connection-change}"
ETP_CONNECTION_CHANGE_CURRENT_FILE="${ETP_CONNECTION_CHANGE_CURRENT_FILE:-$ETP_RUN_DIR/connection-change.current}"
ETP_CONNECTION_CHANGE_START_LOCK="${ETP_CONNECTION_CHANGE_START_LOCK:-$ETP_RUN_DIR/connection-change-start.lock}"
ETP_CONNECTION_CHANGE_OPERATION_ID="${ETP_CONNECTION_CHANGE_OPERATION_ID:-}"
ETP_CONNECTION_CHANGE_KIND="${ETP_CONNECTION_CHANGE_KIND:-}"
ETP_CONNECTION_CHANGE_WORKSPACE_ID="${ETP_CONNECTION_CHANGE_WORKSPACE_ID:-}"

etp_form_encode_token() {
	etp_valid_secret "$1" || return 1
	case "$1" in *[!A-Za-z0-9._~+/=-]*) return 1 ;; esac
	printf '%s' "$1" | sed \
		-e 's/%/%25/g' -e 's/+/%2B/g' -e 's#/#%2F#g' -e 's/=/%3D/g'
}

etp_session_value() {
	[ -r "$ETP_SESSION_FILE" ] || return 1
	jsonfilter -i "$ETP_SESSION_FILE" -e "@.$1" 2>/dev/null
}

etp_save_session_locked() {
	local access_token="$1" refresh_token="$2" token_type="$3" scope="$4" expires_in="$5"
	local now expires_at tmp
	etp_valid_secret "$access_token" || return 1
	[ -z "$refresh_token" ] || etp_valid_secret "$refresh_token" || return 1
	case "$expires_in" in ''|*[!0-9]*) expires_in=0 ;; esac
	now="$(date +%s)"
	expires_at=$((now + expires_in))
	tmp="$(mktemp "$ETP_STATE_DIR/.console-session.XXXXXX")" || return 1
	json_init
	json_add_string access_token "$access_token"
	[ -n "$refresh_token" ] && json_add_string refresh_token "$refresh_token"
	json_add_string token_type "${token_type:-Bearer}"
	[ -n "$scope" ] && json_add_string scope "$scope"
	json_add_int expires_in "$expires_in"
	json_add_int obtained_at "$now"
	json_add_int expires_at "$expires_at"
	json_dump >"$tmp"
	json_cleanup
	chmod 600 "$tmp" && mv -f "$tmp" "$ETP_SESSION_FILE"
}

etp_save_session() {
	local rc
	etp_prepare_dirs || return 1
	etp_lock_acquire "$ETP_SESSION_LOCK" 30 || return 1
	etp_save_session_locked "$@"
	rc=$?
	etp_lock_release "$ETP_SESSION_LOCK" || rc=1
	return "$rc"
}

etp_clear_console_session() {
	rm -f "$ETP_SESSION_FILE" "$ETP_DEVICE_AUTH_FILE"
}

etp_refresh_session_locked() {
	local refresh_token encoded body response access_token new_refresh token_type scope expires_in oauth_error
	refresh_token="$(etp_session_value refresh_token)"
	if ! etp_valid_secret "$refresh_token"; then
		etp_clear_console_session
		return 1
	fi
	encoded="$(etp_form_encode_token "$refresh_token")" || {
		etp_clear_console_session
		return 1
	}
	body="$(mktemp "$ETP_RUN_DIR/.refresh-body.XXXXXX")" || return 1
	response="$(mktemp "$ETP_RUN_DIR/.refresh-response.XXXXXX")" || {
		rm -f "$body"
		return 1
	}
	printf 'refresh_token=%s' "$encoded" >"$body"
	chmod 600 "$body" "$response"
	if ! etp_console_public_request POST '/api/v1/auth/device/refresh' "$body" "$response" 'application/x-www-form-urlencoded'; then
		rm -f "$body" "$response"
		return 1
	fi
	case "$ETP_HTTP_STATUS" in
		2??) ;;
		400|401)
			oauth_error="$(jsonfilter -i "$response" -e '@.error' 2>/dev/null)"
			rm -f "$body" "$response"
			[ "$oauth_error" != invalid_grant ] || etp_clear_console_session
			return 1
			;;
		*)
			rm -f "$body" "$response"
			return 1
			;;
	esac
	access_token="$(jsonfilter -i "$response" -e '@.access_token' 2>/dev/null)"
	new_refresh="$(jsonfilter -i "$response" -e '@.refresh_token' 2>/dev/null)"
	[ -n "$new_refresh" ] || new_refresh="$refresh_token"
	token_type="$(jsonfilter -i "$response" -e '@.token_type' 2>/dev/null)"
	scope="$(jsonfilter -i "$response" -e '@.scope' 2>/dev/null)"
	expires_in="$(jsonfilter -i "$response" -e '@.expires_in' 2>/dev/null)"
	rm -f "$body" "$response"
	if ! etp_save_session_locked "$access_token" "$new_refresh" "$token_type" "$scope" "$expires_in"; then
		return 1
	fi
}

etp_refresh_session() {
	local force="${1:-0}" observed_refresh current_refresh expires_at now rc=0
	observed_refresh="$(etp_session_value refresh_token 2>/dev/null)"
	etp_prepare_dirs || return 1
	etp_lock_acquire "$ETP_SESSION_LOCK" 30 || return 1
	current_refresh="$(etp_session_value refresh_token 2>/dev/null)"
	if etp_valid_secret "$current_refresh" && [ -n "$observed_refresh" ] && [ "$current_refresh" != "$observed_refresh" ]; then
		rc=0
	elif [ "$force" != 1 ]; then
		expires_at="$(etp_session_value expires_at 2>/dev/null)"
		case "$expires_at" in
			''|*[!0-9]*) etp_refresh_session_locked || rc=$? ;;
			*)
				now="$(date +%s)"
				[ $((expires_at - now)) -gt 60 ] || etp_refresh_session_locked || rc=$?
				;;
		esac
	else
		etp_refresh_session_locked || rc=$?
	fi
	etp_lock_release "$ETP_SESSION_LOCK" || rc=1
	return "$rc"
}

etp_session_ready() {
	local expires_at now
	[ -r "$ETP_SESSION_FILE" ] || return 1
	expires_at="$(etp_session_value expires_at)"
	case "$expires_at" in ''|*[!0-9]*) return 0 ;; esac
	now="$(date +%s)"
	[ $((expires_at - now)) -gt 60 ] || etp_refresh_session
}

etp_console_request_once() {
	local method="$1" path="$2" body_file="$3" output_file="$4" idempotency_key="${5:-}"
	local access_token
	access_token="$(etp_session_value access_token)"
	etp_valid_secret "$access_token" || return 1
	etp_load_config
	etp_valid_console_url "$ETP_CONSOLE_URL" "$ETP_ALLOW_INSECURE_CONSOLE" || return 2
	etp_http_request "$method" "$ETP_CONSOLE_URL$path" "$body_file" "$output_file" "$access_token" "$idempotency_key"
}

etp_console_request() {
	local method="$1" path="$2" body_file="$3" output_file="$4" idempotency_key="${5:-}"
	etp_session_ready || return 1
	etp_console_request_once "$method" "$path" "$body_file" "$output_file" "$idempotency_key" || return 1
	if [ "$ETP_HTTP_STATUS" = 401 ]; then
		etp_refresh_session 1 || return 1
		etp_console_request_once "$method" "$path" "$body_file" "$output_file" "$idempotency_key" || return 1
	fi
}

etp_auth_status() {
	local expires_at workspace
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_load_config
	expires_at="$(etp_session_value expires_at 2>/dev/null)"
	workspace="$ETP_ACTIVE_WORKSPACE_ID"
	json_init
	json_add_boolean ok 1
	json_add_boolean logged_in "$([ -r "$ETP_SESSION_FILE" ] && printf 1 || printf 0)"
	[ -n "$expires_at" ] && json_add_int expires_at "$expires_at"
	[ -n "$workspace" ] && json_add_string workspace_id "$workspace"
	json_add_boolean device_auth_pending "$([ -r "$ETP_DEVICE_AUTH_FILE" ] && printf 1 || printf 0)"
	json_dump
	json_cleanup
}

etp_save_device_auth_state() {
	local device_code="$1" expires_at="$2" interval="$3" next_poll="$4" tmp
	tmp="$(mktemp "$ETP_RUN_DIR/.device-auth.XXXXXX")" || return 1
	json_init
	json_add_string device_code "$device_code"
	json_add_int expires_at "$expires_at"
	json_add_int interval "$interval"
	json_add_int next_poll "$next_poll"
	json_dump >"$tmp"
	json_cleanup
	chmod 600 "$tmp" && mv -f "$tmp" "$ETP_DEVICE_AUTH_FILE"
}

etp_auth_start() {
	local body response device_code user_code verification_uri verification_complete expires_in interval now
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	body="$(mktemp "$ETP_RUN_DIR/.device-start-body.XXXXXX")" || { etp_json_error state_unavailable; return; }
	response="$(mktemp "$ETP_RUN_DIR/.device-start-response.XXXXXX")" || {
		rm -f "$body"; etp_json_error state_unavailable; return
	}
	printf 'client_id=&scope=openid%%20profile%%20email' >"$body"
	chmod 600 "$body" "$response"
	if ! etp_console_public_request POST '/api/v1/auth/device' "$body" "$response" 'application/x-www-form-urlencoded'; then
		rm -f "$body" "$response"
		etp_json_error console_unreachable 'Unable to reach EasyTier Console.'
		return
	fi
	case "$ETP_HTTP_STATUS" in
		2??) ;;
		*) rm -f "$body" "$response"; etp_json_error device_auth_failed 'Console rejected the device authorization request.'; return ;;
	esac
	device_code="$(jsonfilter -i "$response" -e '@.device_code' 2>/dev/null)"
	user_code="$(jsonfilter -i "$response" -e '@.user_code' 2>/dev/null)"
	verification_uri="$(jsonfilter -i "$response" -e '@.verification_uri' 2>/dev/null)"
	verification_complete="$(jsonfilter -i "$response" -e '@.verification_uri_complete' 2>/dev/null)"
	expires_in="$(jsonfilter -i "$response" -e '@.expires_in' 2>/dev/null)"
	interval="$(jsonfilter -i "$response" -e '@.interval' 2>/dev/null)"
	rm -f "$body" "$response"
	case "$expires_in" in ''|*[!0-9]*) expires_in=600 ;; esac
	case "$interval" in ''|*[!0-9]*) interval=5 ;; esac
	[ "$interval" -ge 5 ] || interval=5
	now="$(date +%s)"
	etp_valid_secret "$device_code" && [ -n "$user_code" ] && [ -n "$verification_uri" ] || {
		etp_json_error invalid_console_response 'Console returned an incomplete device authorization response.'
		return
	}
	etp_save_device_auth_state "$device_code" $((now + expires_in)) "$interval" "$now" || {
		etp_json_error state_unavailable
		return
	}
	json_init
	json_add_boolean ok 1
	json_add_string user_code "$user_code"
	json_add_string verification_uri "$verification_uri"
	[ -n "$verification_complete" ] && json_add_string verification_uri_complete "$verification_complete"
	json_add_int expires_in "$expires_in"
	json_add_int interval "$interval"
	json_dump
	json_cleanup
}

etp_auth_poll() {
	local device_code expires_at interval next_poll now encoded body response oauth_error
	local access_token refresh_token token_type scope expires_in me_response
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	[ -r "$ETP_DEVICE_AUTH_FILE" ] || { etp_json_error no_device_auth 'Start device authorization first.'; return; }
	device_code="$(jsonfilter -i "$ETP_DEVICE_AUTH_FILE" -e '@.device_code' 2>/dev/null)"
	expires_at="$(jsonfilter -i "$ETP_DEVICE_AUTH_FILE" -e '@.expires_at' 2>/dev/null)"
	interval="$(jsonfilter -i "$ETP_DEVICE_AUTH_FILE" -e '@.interval' 2>/dev/null)"
	next_poll="$(jsonfilter -i "$ETP_DEVICE_AUTH_FILE" -e '@.next_poll' 2>/dev/null)"
	now="$(date +%s)"
	case "$expires_at:$interval:$next_poll" in *[!0-9:]*) rm -f "$ETP_DEVICE_AUTH_FILE"; etp_json_error invalid_auth_state; return ;; esac
	if [ "$now" -ge "$expires_at" ]; then
		rm -f "$ETP_DEVICE_AUTH_FILE"
		etp_json_error expired_token 'The device code has expired.'
		return
	fi
	if [ "$now" -lt "$next_poll" ]; then
		json_init; json_add_boolean ok 1; json_add_boolean pending 1
		json_add_int retry_after $((next_poll - now)); json_dump; json_cleanup
		return
	fi
	encoded="$(etp_form_encode_token "$device_code")" || { etp_json_error invalid_auth_state; return; }
	body="$(mktemp "$ETP_RUN_DIR/.device-poll-body.XXXXXX")" || { etp_json_error state_unavailable; return; }
	response="$(mktemp "$ETP_RUN_DIR/.device-poll-response.XXXXXX")" || { rm -f "$body"; etp_json_error state_unavailable; return; }
	printf 'grant_type=urn%%3Aietf%%3Aparams%%3Aoauth%%3Agrant-type%%3Adevice_code&device_code=%s&client_id=' "$encoded" >"$body"
	chmod 600 "$body" "$response"
	etp_save_device_auth_state "$device_code" "$expires_at" "$interval" $((now + interval)) || true
	if ! etp_console_public_request POST '/api/v1/auth/device/token' "$body" "$response" 'application/x-www-form-urlencoded'; then
		rm -f "$body" "$response"; etp_json_error console_unreachable 'Unable to reach EasyTier Console.'; return
	fi
	rm -f "$body"
	case "$ETP_HTTP_STATUS" in
		2??)
			access_token="$(jsonfilter -i "$response" -e '@.access_token' 2>/dev/null)"
			refresh_token="$(jsonfilter -i "$response" -e '@.refresh_token' 2>/dev/null)"
			token_type="$(jsonfilter -i "$response" -e '@.token_type' 2>/dev/null)"
			scope="$(jsonfilter -i "$response" -e '@.scope' 2>/dev/null)"
			expires_in="$(jsonfilter -i "$response" -e '@.expires_in' 2>/dev/null)"
			rm -f "$response"
			etp_save_session "$access_token" "$refresh_token" "$token_type" "$scope" "$expires_in" || {
				etp_json_error invalid_console_response 'Console returned an invalid token response.'; return
			}
			rm -f "$ETP_DEVICE_AUTH_FILE"
			me_response="$(mktemp "$ETP_RUN_DIR/.me.XXXXXX")" || { etp_json_error state_unavailable; return; }
			if ! etp_console_request GET '/api/v1/auth/me' '' "$me_response" || [ "$ETP_HTTP_STATUS" != 200 ]; then
				rm -f "$me_response"; etp_json_error account_lookup_failed 'Signed in, but the account could not be loaded.'; return
			fi
			printf '{"ok":true,"authenticated":true,"account":'
			cat "$me_response"
			printf '}\n'
			rm -f "$me_response"
			;;
		*)
			oauth_error="$(jsonfilter -i "$response" -e '@.error' 2>/dev/null)"
			rm -f "$response"
			case "$oauth_error" in
				authorization_pending|'') json_init; json_add_boolean ok 1; json_add_boolean pending 1; json_add_int retry_after "$interval"; json_dump; json_cleanup ;;
				slow_down) interval=$((interval + 5)); etp_save_device_auth_state "$device_code" "$expires_at" "$interval" $((now + interval)); json_init; json_add_boolean ok 1; json_add_boolean pending 1; json_add_int retry_after "$interval"; json_dump; json_cleanup ;;
				expired_token|access_denied) rm -f "$ETP_DEVICE_AUTH_FILE"; etp_json_error "$oauth_error" 'Device authorization did not complete.' ;;
				*) etp_json_error device_auth_failed 'Device authorization failed.' ;;
			esac
			;;
	esac
}

etp_auth_me() {
	local response
	response="$(mktemp "$ETP_RUN_DIR/.me.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET '/api/v1/auth/me' '' "$response" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$response"; etp_json_error not_authenticated 'Sign in to EasyTier Console first.'; return
	fi
	printf '{"ok":true,"account":'
	cat "$response"
	printf '}\n'
	rm -f "$response"
}

etp_latest_release() {
	local response="$1"
	if ! etp_console_public_request GET '/api/v1/releases/latest' '' "$response" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		return 1
	fi
}

etp_start_runtime_if_ready() {
	etp_load_config
	if [ -x "$ETP_INSTALL_DIR/easytier-core" ]; then
		"$ETP_INIT_SCRIPT" enable >/dev/null 2>&1 || true
		"$ETP_INIT_SCRIPT" restart >/dev/null 2>&1
		return $?
	fi
	return 2
}

etp_wait_for_connection_service() {
	local attempt=0 max_attempts="$ETP_CONNECTION_HEALTH_ATTEMPTS"
	local cli="$ETP_INSTALL_DIR/easytier-cli"
	[ -x "$cli" ] || return 1
	case "$max_attempts" in ''|*[!0-9]*) return 1 ;; esac
	[ "$max_attempts" -gt 0 ] || return 1
	while [ "$attempt" -lt "$max_attempts" ]; do
		if "$cli" -p "$ETP_RPC_PORTAL" -o json node info >/dev/null 2>&1; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	return 1
}

etp_write_connection_transaction() {
	local backup_token="$1" had_token="$2" previous_workspace="$3"
	local previous_config_server="$4" previous_enabled="$5" previous_running="$6" owner
	owner="$(etp_process_identity)" || return 1
	json_init
	json_add_string owner "$owner"
	json_add_string backup_token "$backup_token"
	json_add_int had_token "$had_token"
	json_add_string previous_workspace "$previous_workspace"
	json_add_string previous_config_server "$previous_config_server"
	json_add_int previous_enabled "$previous_enabled"
	json_add_int previous_running "$previous_running"
	if ! json_dump | etp_atomic_write "$ETP_CONNECTION_TRANSACTION_FILE" 600; then
		json_cleanup
		return 1
	fi
	json_cleanup
	if ! etp_sync_state; then
		rm -f "$ETP_CONNECTION_TRANSACTION_FILE"
		return 1
	fi
}

etp_recover_connection_state() {
	local force="${1:-0}" manage_service="${2:-0}" backup_token had_token
	local previous_workspace previous_config_server previous_enabled previous_running
	[ -e "$ETP_CONNECTION_TRANSACTION_FILE" ] || return 0
	if [ "$force" != 1 ] && etp_transaction_owner_active "$ETP_CONNECTION_TRANSACTION_FILE"; then
		return 0
	fi
	backup_token="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.backup_token' 2>/dev/null)"
	had_token="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.had_token' 2>/dev/null)"
	previous_workspace="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.previous_workspace' 2>/dev/null)"
	previous_config_server="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.previous_config_server' 2>/dev/null)"
	previous_enabled="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.previous_enabled' 2>/dev/null)"
	previous_running="$(jsonfilter -i "$ETP_CONNECTION_TRANSACTION_FILE" -e '@.previous_running' 2>/dev/null)"
	case "$backup_token" in "$ETP_STATE_DIR"/.bootstrap-token.previous.[0-9]*) ;; *) return 1 ;; esac
	case "$had_token:$previous_enabled:$previous_running" in
		[01]:[01]:[01]) ;;
		*) return 1 ;;
	esac
	[ -z "$previous_workspace" ] || etp_valid_uuid "$previous_workspace" || return 1
	[ -z "$previous_config_server" ] || etp_valid_config_server "$previous_config_server" || return 1
	if [ "$manage_service" = 1 ]; then
		"$ETP_INIT_SCRIPT" stop >/dev/null 2>&1 || true
	fi
	if [ "$had_token" = 1 ]; then
		if [ -e "$backup_token" ]; then
			rm -f "$ETP_BOOTSTRAP_TOKEN_FILE" || return 1
			mv -f "$backup_token" "$ETP_BOOTSTRAP_TOKEN_FILE" || return 1
		else
			[ -e "$ETP_BOOTSTRAP_TOKEN_FILE" ] || return 1
		fi
	else
		rm -f "$ETP_BOOTSTRAP_TOKEN_FILE" "$backup_token" || return 1
	fi
	if ! uci -q set "$ETP_CONFIG.main.active_workspace_id=$previous_workspace" ||
		! uci -q set "$ETP_CONFIG.main.config_server=$previous_config_server" ||
		! uci -q set "$ETP_CONFIG.main.enabled=$previous_enabled" ||
		! uci -q commit "$ETP_CONFIG"; then
		return 1
	fi
	if [ "$manage_service" = 1 ] && [ "$previous_running" = 1 ]; then
		"$ETP_INIT_SCRIPT" restart >/dev/null 2>&1 || return 1
		etp_wait_for_connection_service || return 1
	fi
	etp_sync_state || return 1
	rm -f "$ETP_CONNECTION_TRANSACTION_FILE" || return 1
	etp_sync_state || return 1
	rm -f "$backup_token"
}

etp_fail_connection_change() {
	local error="$1" message="$2"
	if etp_recover_connection_state 1 1; then
		etp_json_error "$error" "$message"
	else
		etp_json_error state_unavailable \
			'The connection change failed and rollback is incomplete; recovery will be retried when the service starts.'
	fi
	return 1
}

etp_replace_connection_locked() {
	local bootstrap_token="$1" config_server="$2" workspace_id="$3" enabled="$4"
	local token_error="${5:-invalid_console_response}" previous_workspace previous_config_server
	local previous_enabled token_tmp backup_token had_token=0 was_running=0 start_result
	ETP_CONNECTION_NEEDS_DOWNLOAD=0
	if ! etp_recover_connection_state 1 1; then
		etp_json_error state_unavailable 'Unable to recover the previous connection transaction.'
		return 1
	fi
	etp_valid_secret "$bootstrap_token" || { etp_json_error "$token_error"; return 1; }
	etp_load_config
	previous_workspace="$ETP_ACTIVE_WORKSPACE_ID"
	previous_config_server="$ETP_CONFIG_SERVER"
	previous_enabled="$ETP_ENABLED"
	token_tmp="$(mktemp "$ETP_STATE_DIR/.bootstrap-token.XXXXXX")" || { etp_json_error state_unavailable; return 1; }
	if ! printf '%s\n' "$bootstrap_token" >"$token_tmp" || ! chmod 600 "$token_tmp"; then
		rm -f "$token_tmp"
		etp_json_error state_unavailable
		return 1
	fi
	backup_token="$ETP_STATE_DIR/.bootstrap-token.previous.$$"
	if [ -e "$ETP_BOOTSTRAP_TOKEN_FILE" ]; then
		if ! cp "$ETP_BOOTSTRAP_TOKEN_FILE" "$backup_token" || ! chmod 600 "$backup_token"; then
			rm -f "$token_tmp" "$backup_token"
			etp_json_error state_unavailable
			return 1
		fi
		had_token=1
	fi
	if [ -x "$ETP_INIT_SCRIPT" ] && "$ETP_INIT_SCRIPT" running >/dev/null 2>&1; then
		was_running=1
	fi
	if ! etp_write_connection_transaction "$backup_token" "$had_token" "$previous_workspace" \
		"$previous_config_server" "$previous_enabled" "$was_running"; then
		rm -f "$token_tmp" "$backup_token"
		etp_json_error state_unavailable
		return 1
	fi
	if [ "$was_running" = 1 ] && ! "$ETP_INIT_SCRIPT" stop >/dev/null 2>&1; then
		rm -f "$token_tmp"
		etp_fail_connection_change state_unavailable 'The previous EasyTier service could not be stopped.'
		return $?
	fi
	if ! uci -q set "$ETP_CONFIG.main.active_workspace_id=$workspace_id" ||
		! uci -q set "$ETP_CONFIG.main.config_server=${config_server%/}" ||
		! uci -q set "$ETP_CONFIG.main.enabled=$enabled" ||
		! uci -q commit "$ETP_CONFIG"; then
		rm -f "$token_tmp"
		uci -q revert "$ETP_CONFIG" >/dev/null 2>&1 || true
		etp_fail_connection_change uci_write_failed 'The previous connection was restored.'
		return $?
	fi
	if ! mv -f "$token_tmp" "$ETP_BOOTSTRAP_TOKEN_FILE"; then
		rm -f "$token_tmp"
		etp_fail_connection_change state_unavailable 'The enrollment token could not be replaced; the previous connection was restored.'
		return $?
	fi
	etp_start_runtime_if_ready
	start_result=$?
	case "$start_result" in
		0)
			if ! etp_wait_for_connection_service; then
				etp_fail_connection_change service_start_failed \
					'The runtime API did not become ready; the previous connection was restored.'
				return $?
			fi
			;;
		2) ETP_CONNECTION_NEEDS_DOWNLOAD=1 ;;
		*)
			etp_fail_connection_change service_start_failed \
				'The runtime failed to start; the previous connection was restored.'
			return $?
			;;
	esac
	if ! etp_sync_state || ! rm -f "$ETP_CONNECTION_TRANSACTION_FILE" || ! etp_sync_state; then
		etp_fail_connection_change state_unavailable \
			'The connection transaction could not be committed; the previous connection was restored.'
		return $?
	fi
	rm -f "$backup_token"
}

etp_replace_connection() {
	local rc
	etp_prepare_dirs || { etp_json_error state_unavailable; return 1; }
	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 45; then
		etp_json_error state_unavailable 'Another runtime change is still in progress.'
		return 1
	fi
	etp_replace_connection_locked "$@"
	rc=$?
	etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
	return "$rc"
}

etp_connection_change_file() {
	local operation_id="$1" file_kind="$2"
	etp_valid_uuid "$operation_id" || return 1
	case "$file_kind" in
		request) printf '%s/connection-change.%s.request.json' "$ETP_RUN_DIR" "$operation_id" ;;
		status) printf '%s/connection-change.%s.status.json' "$ETP_RUN_DIR" "$operation_id" ;;
		*) return 1 ;;
	esac
}

etp_connection_change_status_write() {
	local operation_id="$1" state="$2" phase="$3" kind="$4" workspace_id="$5"
	local needs_download="${6:-0}" error="${7:-}" message="${8:-}" owner="${9:-}"
	local status_file updated_at
	status_file="$(etp_connection_change_file "$operation_id" status)" || return 1
	case "$state" in queued|running|completed|failed) ;; *) return 1 ;; esac
	case "$kind" in workspace|token) ;; *) return 1 ;; esac
	[ -z "$workspace_id" ] || etp_valid_uuid "$workspace_id" || return 1
	case "$needs_download" in 0|1) ;; *) return 1 ;; esac
	case "$error" in *[!a-z0-9_]*) return 1 ;; esac
	[ -z "$message" ] || etp_valid_secret "$message" || return 1
	updated_at="$(date +%s)"
	case "$updated_at" in ''|*[!0-9]*) return 1 ;; esac
	json_init
	json_add_string operation_id "$operation_id"
	json_add_string state "$state"
	json_add_string phase "$phase"
	json_add_string kind "$kind"
	[ -z "$workspace_id" ] || json_add_string workspace_id "$workspace_id"
	json_add_boolean needs_download "$needs_download"
	json_add_int updated_at "$updated_at"
	[ -z "$error" ] || json_add_string error "$error"
	[ -z "$message" ] || json_add_string message "$message"
	[ -z "$owner" ] || json_add_string owner "$owner"
	if ! json_dump | etp_atomic_write "$status_file" 600; then
		json_cleanup
		return 1
	fi
	json_cleanup
}

etp_connection_change_status_snapshot() {
	local operation_id="$1" status_file snapshot
	status_file="$(etp_connection_change_file "$operation_id" status)" || return 1
	[ -r "$status_file" ] || return 1
	snapshot="$(mktemp "$ETP_RUN_DIR/.connection-status.XXXXXX")" || return 1
	if ! cp "$status_file" "$snapshot" || ! chmod 600 "$snapshot"; then
		rm -f "$snapshot"
		return 1
	fi
	printf '%s\n' "$snapshot"
}

etp_connection_change_status_load() {
	local operation_id="$1" snapshot stored_operation_id state phase kind workspace_id
	local needs_download error message owner updated_at
	ETP_CONNECTION_CHANGE_STATUS_STATE=''
	snapshot="$(etp_connection_change_status_snapshot "$operation_id")" || return 1
	stored_operation_id="$(jsonfilter -i "$snapshot" -e '@.operation_id' 2>/dev/null)"
	state="$(jsonfilter -i "$snapshot" -e '@.state' 2>/dev/null)"
	phase="$(jsonfilter -i "$snapshot" -e '@.phase' 2>/dev/null)"
	kind="$(jsonfilter -i "$snapshot" -e '@.kind' 2>/dev/null)"
	workspace_id="$(jsonfilter -i "$snapshot" -e '@.workspace_id' 2>/dev/null)"
	needs_download="$(jsonfilter -i "$snapshot" -e '@.needs_download' 2>/dev/null)"
	error="$(jsonfilter -i "$snapshot" -e '@.error' 2>/dev/null)"
	message="$(jsonfilter -i "$snapshot" -e '@.message' 2>/dev/null)"
	owner="$(jsonfilter -i "$snapshot" -e '@.owner' 2>/dev/null)"
	updated_at="$(jsonfilter -i "$snapshot" -e '@.updated_at' 2>/dev/null)"
	rm -f "$snapshot"
	[ "$stored_operation_id" = "$operation_id" ] || return 1
	case "$state" in queued|running|completed|failed) ;; *) return 1 ;; esac
	case "$kind" in workspace|token) ;; *) return 1 ;; esac
	[ -n "$phase" ] && etp_valid_secret "$phase" || return 1
	[ -z "$workspace_id" ] || etp_valid_uuid "$workspace_id" || return 1
	case "$needs_download" in true|false) ;; *) return 1 ;; esac
	case "$error" in *[!a-z0-9_]*) return 1 ;; esac
	[ -z "$message" ] || etp_valid_secret "$message" || return 1
	[ -z "$owner" ] || etp_valid_secret "$owner" || return 1
	case "$updated_at" in ''|*[!0-9]*) return 1 ;; esac
	ETP_CONNECTION_CHANGE_STATUS_STATE="$state"
	ETP_CONNECTION_CHANGE_STATUS_PHASE="$phase"
	ETP_CONNECTION_CHANGE_STATUS_KIND="$kind"
	ETP_CONNECTION_CHANGE_STATUS_WORKSPACE_ID="$workspace_id"
	ETP_CONNECTION_CHANGE_STATUS_NEEDS_DOWNLOAD="$needs_download"
	ETP_CONNECTION_CHANGE_STATUS_ERROR="$error"
	ETP_CONNECTION_CHANGE_STATUS_MESSAGE="$message"
	ETP_CONNECTION_CHANGE_STATUS_OWNER="$owner"
	ETP_CONNECTION_CHANGE_STATUS_UPDATED_AT="$updated_at"
}

etp_connection_change_progress() {
	local phase="$1" owner
	[ -n "$ETP_CONNECTION_CHANGE_OPERATION_ID" ] || return 0
	owner="$(etp_process_identity)" || return 1
	etp_connection_change_status_write "$ETP_CONNECTION_CHANGE_OPERATION_ID" running "$phase" \
		"$ETP_CONNECTION_CHANGE_KIND" "$ETP_CONNECTION_CHANGE_WORKSPACE_ID" 0 '' '' "$owner"
}

etp_connection_change_active() {
	local operation_id="$1" now
	etp_connection_change_status_load "$operation_id" || return 1
	case "$ETP_CONNECTION_CHANGE_STATUS_STATE" in
		running)
			etp_process_identity_alive "$ETP_CONNECTION_CHANGE_STATUS_OWNER"
			;;
		queued)
			now="$(date +%s)"
			case "$now" in ''|*[!0-9]*) return 1 ;; esac
			[ $((now - ETP_CONNECTION_CHANGE_STATUS_UPDATED_AT)) -le 30 ]
			;;
		*) return 1 ;;
	esac
}

etp_connection_change_finish() {
	local operation_id="$1" state="$2" kind="$3" workspace_id="$4"
	local needs_download="${5:-0}" error="${6:-}" message="${7:-}" current='' rc=0
	case "$state" in completed|failed) ;; *) return 1 ;; esac
	if ! etp_lock_acquire "$ETP_CONNECTION_CHANGE_START_LOCK" 15; then
		return 1
	fi
	etp_connection_change_status_write "$operation_id" "$state" \
		"$([ "$state" = completed ] && printf complete || printf failed)" \
		"$kind" "$workspace_id" "$needs_download" "$error" "$message" || rc=1
	if [ "$rc" -eq 0 ] && [ "$state" = completed ] && \
		[ -r "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ]; then
		IFS= read -r current <"$ETP_CONNECTION_CHANGE_CURRENT_FILE" || current=''
	fi
	if [ "$rc" -eq 0 ] && [ "$current" = "$operation_id" ]; then
		rm -f "$ETP_CONNECTION_CHANGE_CURRENT_FILE" || rc=1
	fi
	etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || rc=1
	return "$rc"
}

etp_connection_change_public_json() {
	local operation_id="$1" status_file now interrupt_message=''
	local verify_transition=0 lock_error=0
	status_file="$(etp_connection_change_file "$operation_id" status)" || {
		etp_json_error invalid_connection_operation
		return
	}
	[ -r "$status_file" ] || {
		etp_json_error connection_change_not_found
		return
	}
	if ! etp_connection_change_status_load "$operation_id"; then
		etp_json_error state_unavailable
		return
	fi
	if [ "$ETP_CONNECTION_CHANGE_STATUS_STATE" = running ] && \
		! etp_process_identity_alive "$ETP_CONNECTION_CHANGE_STATUS_OWNER"; then
		verify_transition=1
	elif [ "$ETP_CONNECTION_CHANGE_STATUS_STATE" = queued ]; then
		now="$(date +%s)"
		case "$now" in ''|*[!0-9]*) etp_json_error state_unavailable; return ;; esac
		[ $((now - ETP_CONNECTION_CHANGE_STATUS_UPDATED_AT)) -le 30 ] || verify_transition=1
	fi
	if [ "$verify_transition" -eq 1 ] && \
		etp_lock_acquire "$ETP_CONNECTION_CHANGE_START_LOCK" 1; then
		if ! etp_connection_change_status_load "$operation_id"; then
			lock_error=1
		elif [ "$ETP_CONNECTION_CHANGE_STATUS_STATE" = running ] && \
			! etp_process_identity_alive "$ETP_CONNECTION_CHANGE_STATUS_OWNER"; then
			interrupt_message='Router setup was interrupted before it finished. Try again.'
		elif [ "$ETP_CONNECTION_CHANGE_STATUS_STATE" = queued ]; then
			now="$(date +%s)"
			case "$now" in ''|*[!0-9]*) lock_error=1 ;; esac
			if [ "$lock_error" -eq 0 ] && \
				[ $((now - ETP_CONNECTION_CHANGE_STATUS_UPDATED_AT)) -gt 30 ]; then
				interrupt_message='Router setup did not start. Try again.'
			fi
		fi
		if [ -n "$interrupt_message" ]; then
			ETP_CONNECTION_CHANGE_STATUS_STATE=failed
			ETP_CONNECTION_CHANGE_STATUS_PHASE=failed
			ETP_CONNECTION_CHANGE_STATUS_NEEDS_DOWNLOAD=false
			ETP_CONNECTION_CHANGE_STATUS_ERROR=connection_change_interrupted
			ETP_CONNECTION_CHANGE_STATUS_MESSAGE="$interrupt_message"
			ETP_CONNECTION_CHANGE_STATUS_OWNER=''
			etp_connection_change_status_write "$operation_id" failed failed \
				"$ETP_CONNECTION_CHANGE_STATUS_KIND" \
				"$ETP_CONNECTION_CHANGE_STATUS_WORKSPACE_ID" 0 \
				"$ETP_CONNECTION_CHANGE_STATUS_ERROR" \
				"$ETP_CONNECTION_CHANGE_STATUS_MESSAGE" || lock_error=1
			[ "$lock_error" -ne 0 ] || \
				rm -f "$(etp_connection_change_file "$operation_id" request)"
		fi
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || lock_error=1
		if [ "$lock_error" -ne 0 ]; then
			etp_json_error state_unavailable
			return
		fi
	fi
	json_init
	json_add_boolean ok 1
	json_add_string operation_id "$operation_id"
	json_add_string state "$ETP_CONNECTION_CHANGE_STATUS_STATE"
	json_add_string phase "$ETP_CONNECTION_CHANGE_STATUS_PHASE"
	json_add_string kind "$ETP_CONNECTION_CHANGE_STATUS_KIND"
	[ -z "$ETP_CONNECTION_CHANGE_STATUS_WORKSPACE_ID" ] || \
		json_add_string workspace_id "$ETP_CONNECTION_CHANGE_STATUS_WORKSPACE_ID"
	json_add_boolean needs_download \
		"$([ "$ETP_CONNECTION_CHANGE_STATUS_NEEDS_DOWNLOAD" = true ] && printf 1 || printf 0)"
	[ -z "$ETP_CONNECTION_CHANGE_STATUS_ERROR" ] || \
		json_add_string error "$ETP_CONNECTION_CHANGE_STATUS_ERROR"
	[ -z "$ETP_CONNECTION_CHANGE_STATUS_MESSAGE" ] || \
		json_add_string message "$ETP_CONNECTION_CHANGE_STATUS_MESSAGE"
	json_dump
	json_cleanup
}

etp_connection_change_status() {
	local operation_id="${1:-}"
	if [ -z "$operation_id" ]; then
		if [ ! -r "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ]; then
			json_init; json_add_boolean ok 1; json_add_string state idle; json_dump; json_cleanup
			return
		fi
		IFS= read -r operation_id <"$ETP_CONNECTION_CHANGE_CURRENT_FILE" || {
			etp_json_error state_unavailable
			return
		}
	fi
	etp_connection_change_public_json "$operation_id"
}

etp_connection_change_request_write() {
	local operation_id="$1" kind="$2" workspace_id="$3" enrollment_mode="$4"
	local enrollment_key_id="$5" bootstrap_token="$6" config_server="$7" request_file
	request_file="$(etp_connection_change_file "$operation_id" request)" || return 1
	json_init
	json_add_string kind "$kind"
	if [ "$kind" = workspace ]; then
		json_add_string workspace_id "$workspace_id"
		json_add_string enrollment_mode "$enrollment_mode"
		json_add_string enrollment_key_id "$enrollment_key_id"
	else
		json_add_string bootstrap_token "$bootstrap_token"
		json_add_string config_server "$config_server"
	fi
	if ! json_dump | etp_atomic_write "$request_file" 600; then
		json_cleanup
		return 1
	fi
	json_cleanup
}

etp_connection_change_queue() {
	local kind="$1" workspace_id="${2:-}" enrollment_mode="${3:-}" enrollment_key_id="${4:-}"
	local bootstrap_token="${5:-}" config_server="${6:-}" operation_id request_file status_file current=''
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	[ -x "$ETP_CONNECTION_CHANGE_WORKER" ] || { etp_json_error connection_change_start_failed; return; }
	case "$kind" in
		workspace)
			etp_valid_uuid "$workspace_id" || { etp_json_error invalid_workspace; return; }
			case "$enrollment_mode" in auto|local|recover|existing|shared|dedicated) ;; *)
				etp_json_error invalid_enrollment_mode; return ;;
			esac
			if [ "$enrollment_mode" = existing ]; then
				etp_valid_uuid "$enrollment_key_id" || { etp_json_error enrollment_choice_required; return; }
			elif [ -n "$enrollment_key_id" ]; then
				etp_valid_uuid "$enrollment_key_id" || { etp_json_error enrollment_choice_required; return; }
			fi
			;;
		token)
			etp_valid_secret "$bootstrap_token" || { etp_json_error invalid_bootstrap_token; return; }
			[ -z "$config_server" ] || etp_valid_config_server "$config_server" || {
				etp_json_error invalid_config_server
				return
			}
			;;
		*) etp_json_error invalid_request; return ;;
	esac
	if ! etp_lock_acquire "$ETP_CONNECTION_CHANGE_START_LOCK" 10; then
		etp_json_error connection_change_busy
		return
	fi
	if [ -r "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ]; then
		IFS= read -r current <"$ETP_CONNECTION_CHANGE_CURRENT_FILE" || current=''
		if etp_valid_uuid "$current" && etp_connection_change_active "$current"; then
			etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
			etp_json_error connection_change_busy
			return
		fi
		if etp_valid_uuid "$current"; then
			rm -f "$(etp_connection_change_file "$current" request)" \
				"$(etp_connection_change_file "$current" status)"
		fi
		rm -f "$ETP_CONNECTION_CHANGE_CURRENT_FILE"
	fi
	operation_id="$(etp_random_uuid)" || {
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		etp_json_error state_unavailable
		return
	}
	request_file="$(etp_connection_change_file "$operation_id" request)"
	status_file="$(etp_connection_change_file "$operation_id" status)"
	if ! etp_connection_change_request_write "$operation_id" "$kind" "$workspace_id" \
		"$enrollment_mode" "$enrollment_key_id" "$bootstrap_token" "$config_server" || \
		! etp_connection_change_status_write "$operation_id" queued queued "$kind" "$workspace_id" || \
		! printf '%s\n' "$operation_id" | etp_atomic_write "$ETP_CONNECTION_CHANGE_CURRENT_FILE" 600; then
		rm -f "$request_file" "$status_file" "$ETP_CONNECTION_CHANGE_CURRENT_FILE"
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		etp_json_error state_unavailable
		return
	fi
	( exec "$ETP_CONNECTION_CHANGE_WORKER" "$operation_id" ) </dev/null >/dev/null 2>&1 &
	etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || {
		etp_json_error state_unavailable
		return
	}
	json_init
	json_add_boolean ok 1
	json_add_string operation_id "$operation_id"
	json_add_string state queued
	json_dump
	json_cleanup
}

etp_connect_token() {
	etp_connection_change_queue token '' '' '' "$1" "$2"
}

etp_connect_token_execute() {
	local bootstrap_token="$1" config_server="$2" release needs_download=0
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_valid_secret "$bootstrap_token" || { etp_json_error invalid_bootstrap_token 'Enter a valid device enrollment token.'; return; }
	etp_connection_change_progress release || { etp_json_error state_unavailable; return; }
	if [ -z "$config_server" ]; then
		release="$(mktemp "$ETP_RUN_DIR/.release.XXXXXX")" || { etp_json_error state_unavailable; return; }
		if ! etp_latest_release "$release"; then
			rm -f "$release"; etp_json_error release_lookup_failed 'Unable to load the EasyTier release configuration.'; return
		fi
		config_server="$(jsonfilter -i "$release" -e '@.web_config_server_url' 2>/dev/null)"
		rm -f "$release"
	fi
	etp_valid_config_server "$config_server" || { etp_json_error invalid_config_server 'Enter a valid EasyTier configuration server URL.'; return; }
	etp_connection_change_progress service || { etp_json_error state_unavailable; return; }
	if ! etp_replace_connection "$bootstrap_token" "$config_server" '' 1 invalid_bootstrap_token; then
		return
	fi
	needs_download="$ETP_CONNECTION_NEEDS_DOWNLOAD"
	json_init; json_add_boolean ok 1; json_add_boolean needs_download "$needs_download"; json_dump; json_cleanup
}

etp_console_array_value() {
	local file="$1" index="$2" field="$3" value
	value="$(jsonfilter -i "$file" -e "@[$index].$field" 2>/dev/null || true)"
	printf '%s\n' "$value" | etp_first_line
}

etp_find_machine_device() {
	local file="$1" machine_id="$2" index=0 candidate
	while [ "$index" -lt 4096 ]; do
		candidate="$(etp_console_array_value "$file" "$index" machine_id)"
		[ -n "$candidate" ] || return 1
		if [ "$candidate" = "$machine_id" ]; then
			printf '%s\n' "$index"
			return 0
		fi
		index=$((index + 1))
	done
	return 1
}

etp_rfc3339_epoch() {
	local value="$1" datetime zone='' date_part time_part parsed_epoch roundtrip
	local offset offset_hour offset_minute offset_seconds
	printf '%s\n' "$value" | grep -Eq \
		'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$' || return 1
	case "$value" in
		*Z)
			datetime="${value%Z}"
			;;
		*)
			datetime="${value%??????}"
			zone="${value#"$datetime"}"
			;;
	esac
	datetime="${datetime%%.*}"
	date_part="${datetime%%T*}"
	time_part="${datetime#*T}"
	parsed_epoch="$(date -u -d "$date_part $time_part" +%s 2>/dev/null)" || return 1
	roundtrip="$(date -u -d "@$parsed_epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" || return 1
	[ "$roundtrip" = "${date_part}T${time_part}Z" ] || return 1
	if [ -n "$zone" ]; then
		offset="${zone#?}"
		offset_hour="${offset%:*}"
		offset_minute="${offset#*:}"
		offset_hour="${offset_hour#0}"
		offset_minute="${offset_minute#0}"
		[ -n "$offset_hour" ] || offset_hour=0
		[ -n "$offset_minute" ] || offset_minute=0
		[ "$offset_hour" -le 23 ] && [ "$offset_minute" -le 59 ] || return 1
		offset_seconds=$((offset_hour * 3600 + offset_minute * 60))
		if [ "${zone%?????}" = + ]; then
			parsed_epoch=$((parsed_epoch - offset_seconds))
		else
			parsed_epoch=$((parsed_epoch + offset_seconds))
		fi
	fi
	printf '%s\n' "$parsed_epoch"
}

etp_enrollment_key_usable() {
	local file="$1" index="$2" reusable_required="${3:-0}"
	local id reusable revoked lifecycle desired expires_at expires_epoch now
	id="$(etp_console_array_value "$file" "$index" id)"
	etp_valid_uuid "$id" || return 1
	reusable="$(etp_console_array_value "$file" "$index" reusable)"
	revoked="$(etp_console_array_value "$file" "$index" revoked)"
	lifecycle="$(etp_console_array_value "$file" "$index" lifecycle_state)"
	desired="$(etp_console_array_value "$file" "$index" desired_state)"
	expires_at="$(etp_console_array_value "$file" "$index" expires_at)"
	[ "$reusable_required" != 1 ] || [ "$reusable" = true ] || [ "$reusable" = 1 ] || return 1
	[ "$revoked" != true ] && [ "$revoked" != 1 ] || return 1
	[ "$lifecycle" != deleted ] && [ "$desired" != absent ] || return 1
	if [ -n "$expires_at" ]; then
		expires_epoch="$(etp_rfc3339_epoch "$expires_at")" || return 1
		now="$(date +%s)"
		[ "$expires_epoch" -gt "$now" ] || return 1
	fi
}

etp_find_enrollment_key() {
	local file="$1" key_id="$2" reusable_required="${3:-0}" index=0 id
	while [ "$index" -lt 4096 ]; do
		id="$(etp_console_array_value "$file" "$index" id)"
		[ -n "$id" ] || return 1
		if [ "$id" = "$key_id" ] && etp_enrollment_key_usable "$file" "$index" "$reusable_required"; then
			printf '%s\n' "$index"
			return 0
		fi
		index=$((index + 1))
	done
	return 1
}

etp_first_reusable_enrollment_key() {
	local file="$1" index=0 id
	while [ "$index" -lt 4096 ]; do
		id="$(etp_console_array_value "$file" "$index" id)"
		[ -n "$id" ] || return 1
		if etp_enrollment_key_usable "$file" "$index" 1; then
			printf '%s\n' "$id"
			return 0
		fi
		index=$((index + 1))
	done
	return 1
}

etp_enrollment_key_secret() {
	local workspace_id="$1" key_id="$2" response bootstrap_token
	response="$(mktemp "$ETP_RUN_DIR/.enrollment-response.XXXXXX")" || return 1
	if ! etp_console_request GET "/api/v1/tenants/$workspace_id/device-enrollment-keys/$key_id/secret" '' "$response" || \
		[ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$response"
		return 1
	fi
	bootstrap_token="$(jsonfilter -i "$response" -e '@.bootstrap_token' 2>/dev/null)"
	rm -f "$response"
	etp_valid_secret "$bootstrap_token" || return 1
	printf '%s\n' "$bootstrap_token"
}

etp_enrollment_key_public_json() {
	local file="$1" index="$2" id display_name key_code reusable pre_approved used_count expires_at
	id="$(etp_console_array_value "$file" "$index" id)"
	etp_valid_uuid "$id" || return 1
	display_name="$(etp_console_array_value "$file" "$index" display_name)"
	key_code="$(etp_console_array_value "$file" "$index" key_code)"
	reusable="$(etp_console_array_value "$file" "$index" reusable)"
	pre_approved="$(etp_console_array_value "$file" "$index" pre_approved)"
	used_count="$(etp_console_array_value "$file" "$index" used_count)"
	expires_at="$(etp_console_array_value "$file" "$index" expires_at)"
	case "$used_count" in ''|*[!0-9]*) used_count=0 ;; esac
	json_init
	json_add_string id "$id"
	[ -z "$display_name" ] || json_add_string display_name "$display_name"
	[ -z "$key_code" ] || json_add_string key_code "$key_code"
	json_add_boolean reusable "$([ "$reusable" = true ] || [ "$reusable" = 1 ] && printf 1 || printf 0)"
	json_add_boolean pre_approved "$([ "$pre_approved" = true ] || [ "$pre_approved" = 1 ] && printf 1 || printf 0)"
	json_add_int used_count "$used_count"
	[ -z "$expires_at" ] || json_add_string expires_at "$expires_at"
	json_dump
	json_cleanup
}

etp_workspace_enrollment_options() {
	local workspace_id="$1" me machine_id devices device_index keys current_key_id current_index=''
	local existing=0 local_connection=0 current_unavailable=0 index=0 id separator=''
	etp_valid_uuid "$workspace_id" || { etp_json_error invalid_workspace; return; }
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_load_config
	me="$(mktemp "$ETP_RUN_DIR/.me.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET '/api/v1/auth/me' '' "$me" || [ "$ETP_HTTP_STATUS" != 200 ] || \
		! jsonfilter -i "$me" -e '@.tenants[*].id' 2>/dev/null | grep -Fqx "$workspace_id"; then
		rm -f "$me"
		etp_json_error workspace_access_denied 'The selected workspace is not available to this account.'
		return
	fi
	rm -f "$me"
	machine_id="$(etp_ensure_machine_id)" || { etp_json_error state_unavailable; return; }
	devices="$(mktemp "$ETP_RUN_DIR/.devices.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace_id/devices" '' "$devices" || \
		[ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$devices"
		etp_json_error enrollment_lookup_failed 'Unable to look up this router in EasyTier Console.'
		return
	fi
	if device_index="$(etp_find_machine_device "$devices" "$machine_id" 2>/dev/null)"; then
		existing=1
		current_key_id="$(etp_console_array_value "$devices" "$device_index" enrollment_key_id)"
	fi
	rm -f "$devices"
	keys="$(mktemp "$ETP_RUN_DIR/.enrollment-keys.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace_id/device-enrollment-keys" '' "$keys" || \
		[ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$keys"
		etp_json_error enrollment_lookup_failed 'Unable to load enrollment keys from EasyTier Console.'
		return
	fi
	if etp_valid_uuid "$current_key_id"; then
		current_index="$(etp_find_enrollment_key "$keys" "$current_key_id" 0 2>/dev/null)" || current_unavailable=1
	fi
	if [ "$ETP_ACTIVE_WORKSPACE_ID" = "$workspace_id" ] && [ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ]; then
		local_connection=1
	fi
	printf '{"ok":true,"workspace_id":"%s","machine_id":"%s","local_connection":%s,"existing_device":%s,"current_key_unavailable":%s,"current_key":' \
		"$workspace_id" "$machine_id" \
		"$([ "$local_connection" = 1 ] && printf true || printf false)" \
		"$([ "$existing" = 1 ] && printf true || printf false)" \
		"$([ "$current_unavailable" = 1 ] && printf true || printf false)"
	if [ -n "$current_index" ]; then
		etp_enrollment_key_public_json "$keys" "$current_index"
	else
		printf 'null'
	fi
	printf ',"reusable_keys":['
	while [ "$index" -lt 4096 ]; do
		id="$(etp_console_array_value "$keys" "$index" id)"
		[ -n "$id" ] || break
		if [ "$id" != "$current_key_id" ] && etp_enrollment_key_usable "$keys" "$index" 1; then
			printf '%s' "$separator"
			etp_enrollment_key_public_json "$keys" "$index"
			separator=','
		fi
		index=$((index + 1))
	done
	printf ']}\n'
	rm -f "$keys"
}

etp_workspace_activate() {
	etp_connection_change_queue workspace "$1" "${2:-auto}" "${3:-}" '' ''
}

etp_workspace_activate_execute() {
	local workspace_id="$1" enrollment_mode="${2:-auto}" selected_enrollment_key_id="${3:-}" previous_workspace
	local me release machine_id devices device_index response body bootstrap_token config_server keys
	local display_name hostname needs_download=0 existing=0 current_enrollment_key_id=''
	etp_valid_uuid "$workspace_id" || { etp_json_error invalid_workspace; return; }
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_connection_change_progress console || { etp_json_error state_unavailable; return; }
	etp_load_config
	previous_workspace="$ETP_ACTIVE_WORKSPACE_ID"
	me="$(mktemp "$ETP_RUN_DIR/.me.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET '/api/v1/auth/me' '' "$me" || [ "$ETP_HTTP_STATUS" != 200 ] || \
		! jsonfilter -i "$me" -e '@.tenants[*].id' 2>/dev/null | grep -Fqx "$workspace_id"; then
		rm -f "$me"; etp_json_error workspace_access_denied 'The selected workspace is not available to this account.'; return
	fi
	rm -f "$me"
	machine_id="$(etp_ensure_machine_id)" || { etp_json_error state_unavailable; return; }
	devices="$(mktemp "$ETP_RUN_DIR/.devices.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace_id/devices" '' "$devices" || \
		[ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$devices"
		etp_json_error enrollment_lookup_failed 'Unable to look up this router in EasyTier Console.'
		return
	fi
	if device_index="$(etp_find_machine_device "$devices" "$machine_id" 2>/dev/null)"; then
		existing=1
		current_enrollment_key_id="$(etp_console_array_value "$devices" "$device_index" enrollment_key_id)"
	fi
	rm -f "$devices"
	if [ "$enrollment_mode" = auto ]; then
		if [ "$previous_workspace" = "$workspace_id" ] && [ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ]; then
			enrollment_mode=local
		elif etp_valid_uuid "$current_enrollment_key_id"; then
			enrollment_mode=recover
		else
			keys="$(mktemp "$ETP_RUN_DIR/.enrollment-keys.XXXXXX")" || { etp_json_error state_unavailable; return; }
			if ! etp_console_request GET "/api/v1/tenants/$workspace_id/device-enrollment-keys" '' "$keys" || \
				[ "$ETP_HTTP_STATUS" != 200 ]; then
				rm -f "$keys"
				etp_json_error enrollment_lookup_failed 'Unable to load reusable enrollment keys.'
				return
			fi
			if selected_enrollment_key_id="$(etp_first_reusable_enrollment_key "$keys" 2>/dev/null)"; then
				enrollment_mode=existing
			else
				enrollment_mode=shared
			fi
			rm -f "$keys"
		fi
	fi

	release="$(mktemp "$ETP_RUN_DIR/.release.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_latest_release "$release"; then
		rm -f "$release"; etp_json_error release_lookup_failed 'Unable to load the EasyTier release configuration.'; return
	fi
	config_server="$(jsonfilter -i "$release" -e '@.web_config_server_url' 2>/dev/null)"
	rm -f "$release"
	etp_valid_config_server "$config_server" || { etp_json_error invalid_config_server 'Console did not return a valid configuration server URL.'; return; }

	if [ "$enrollment_mode" = recover ]; then
		etp_valid_uuid "$current_enrollment_key_id" || {
			etp_json_error enrollment_key_unavailable 'The enrollment key currently assigned to this router is unavailable.'
			return
		}
		if ! bootstrap_token="$(etp_enrollment_key_secret "$workspace_id" "$current_enrollment_key_id")"; then
			etp_json_error enrollment_key_unavailable 'The enrollment key currently assigned to this router could not be restored.'
			return
		fi
	elif [ "$enrollment_mode" = existing ]; then
		etp_valid_uuid "$selected_enrollment_key_id" || {
			etp_json_error enrollment_choice_required 'Select a reusable enrollment key.'
			return
		}
		keys="$(mktemp "$ETP_RUN_DIR/.enrollment-keys.XXXXXX")" || { etp_json_error state_unavailable; return; }
		if ! etp_console_request GET "/api/v1/tenants/$workspace_id/device-enrollment-keys" '' "$keys" || \
			[ "$ETP_HTTP_STATUS" != 200 ]; then
			rm -f "$keys"
			etp_json_error enrollment_lookup_failed 'Unable to load reusable enrollment keys.'
			return
		fi
		if ! etp_find_enrollment_key "$keys" "$selected_enrollment_key_id" 1 >/dev/null 2>&1; then
			rm -f "$keys"
			etp_json_error enrollment_key_unavailable 'The selected enrollment key is no longer reusable.'
			return
		fi
		rm -f "$keys"
		if ! bootstrap_token="$(etp_enrollment_key_secret "$workspace_id" "$selected_enrollment_key_id")"; then
			etp_json_error enrollment_key_unavailable 'The selected enrollment key secret is unavailable.'
			return
		fi
	elif [ "$enrollment_mode" = shared ] || [ "$enrollment_mode" = dedicated ]; then
		body="$(mktemp "$ETP_RUN_DIR/.enrollment-body.XXXXXX")" || { etp_json_error state_unavailable; return; }
		response="$(mktemp "$ETP_RUN_DIR/.enrollment-response.XXXXXX")" || { rm -f "$body"; etp_json_error state_unavailable; return; }
		hostname="$(hostname 2>/dev/null || printf 'OpenWrt')"
		if [ "$enrollment_mode" = shared ]; then
			display_name='OpenWrt routers'
		else
			display_name="OpenWrt $hostname-$(printf '%.8s' "$machine_id")"
		fi
		json_init
		json_add_string display_name "$display_name"
		json_add_boolean reusable "$([ "$enrollment_mode" = shared ] && printf 1 || printf 0)"
		json_add_boolean pre_approved 1
		json_dump >"$body"
		json_cleanup
		chmod 600 "$body" "$response"
		if ! etp_console_request POST "/api/v1/tenants/$workspace_id/device-enrollment-keys" "$body" "$response" "enroll-$machine_id-$enrollment_mode" || \
			case "$ETP_HTTP_STATUS" in 2??) false ;; *) true ;; esac; then
			rm -f "$body" "$response"; etp_json_error enrollment_failed 'Unable to create the router enrollment key.'; return
		fi
		bootstrap_token="$(jsonfilter -i "$response" -e '@.bootstrap_token' 2>/dev/null)"
		rm -f "$body" "$response"
	elif [ "$enrollment_mode" = local ]; then
		[ "$previous_workspace" = "$workspace_id" ] && [ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ] || {
			etp_json_error enrollment_key_unavailable 'This router has no saved enrollment key for the selected workspace.'
			return
		}
		bootstrap_token="$(etp_read_bootstrap_token)" || { etp_json_error state_unavailable; return; }
	else
		etp_json_error invalid_enrollment_mode 'Select how this router should use an enrollment key.'
		return
	fi

	etp_connection_change_progress service || { etp_json_error state_unavailable; return; }
	if ! etp_replace_connection "$bootstrap_token" "$config_server" "$workspace_id" 1 invalid_console_response; then
		return
	fi
	needs_download="$ETP_CONNECTION_NEEDS_DOWNLOAD"
	json_init; json_add_boolean ok 1; json_add_string workspace_id "$workspace_id"
	json_add_string machine_id "$machine_id"; json_add_boolean existing_device "$existing"
	json_add_boolean needs_download "$needs_download"; json_dump; json_cleanup
}

etp_connection_change_claim() {
	local operation_id="$1" request_file status_file current owner
	local kind='' workspace_id='' enrollment_mode='' enrollment_key_id=''
	local bootstrap_token='' config_server=''
	etp_valid_uuid "$operation_id" || return 1
	etp_prepare_dirs || return 1
	request_file="$(etp_connection_change_file "$operation_id" request)" || return 1
	status_file="$(etp_connection_change_file "$operation_id" status)" || return 1
	etp_lock_acquire "$ETP_CONNECTION_CHANGE_START_LOCK" 15 || return 1
	if [ ! -r "$request_file" ] || [ ! -r "$status_file" ] || \
		[ ! -r "$ETP_CONNECTION_CHANGE_CURRENT_FILE" ]; then
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		return 1
	fi
	IFS= read -r current <"$ETP_CONNECTION_CHANGE_CURRENT_FILE" || {
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		return 1
	}
	if [ "$current" != "$operation_id" ] || \
		! etp_connection_change_status_load "$operation_id" || \
		[ "$ETP_CONNECTION_CHANGE_STATUS_STATE" != queued ]; then
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		return 1
	fi
	kind="$(jsonfilter -i "$request_file" -e '@.kind' 2>/dev/null)"
	case "$kind" in
		workspace)
			workspace_id="$(jsonfilter -i "$request_file" -e '@.workspace_id' 2>/dev/null)"
			enrollment_mode="$(jsonfilter -i "$request_file" -e '@.enrollment_mode' 2>/dev/null)"
			enrollment_key_id="$(jsonfilter -i "$request_file" -e '@.enrollment_key_id' 2>/dev/null)"
			if ! etp_valid_uuid "$workspace_id"; then
				etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
				return 1
			fi
			case "$enrollment_mode" in auto|local|recover|existing|shared|dedicated) ;; *)
				etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
				return 1
				;;
			esac
			if [ "$enrollment_mode" = existing ] || [ -n "$enrollment_key_id" ]; then
				if ! etp_valid_uuid "$enrollment_key_id"; then
					etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
					return 1
				fi
			fi
			;;
		token)
			workspace_id=''
			bootstrap_token="$(jsonfilter -i "$request_file" -e '@.bootstrap_token' 2>/dev/null)"
			config_server="$(jsonfilter -i "$request_file" -e '@.config_server' 2>/dev/null)"
			if ! etp_valid_secret "$bootstrap_token" || \
				{ [ -n "$config_server" ] && ! etp_valid_config_server "$config_server"; }; then
				etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
				return 1
			fi
			;;
		*)
			etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
			return 1
			;;
	esac
	owner="$(etp_process_identity)" || {
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		return 1
	}
	if ! etp_connection_change_status_write "$operation_id" running console "$kind" \
		"$workspace_id" 0 '' '' "$owner" || ! rm -f "$request_file"; then
		etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK" || true
		return 1
	fi
	if ! etp_lock_release "$ETP_CONNECTION_CHANGE_START_LOCK"; then
		return 1
	fi
	ETP_CONNECTION_CHANGE_CLAIM_KIND="$kind"
	ETP_CONNECTION_CHANGE_CLAIM_WORKSPACE_ID="$workspace_id"
	ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_MODE="$enrollment_mode"
	ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_KEY_ID="$enrollment_key_id"
	ETP_CONNECTION_CHANGE_CLAIM_BOOTSTRAP_TOKEN="$bootstrap_token"
	ETP_CONNECTION_CHANGE_CLAIM_CONFIG_SERVER="$config_server"
}

etp_connection_change_run() {
	local operation_id="$1" kind workspace_id enrollment_mode enrollment_key_id
	local bootstrap_token config_server result_file ok needs_download error message
	etp_connection_change_claim "$operation_id" || return 1
	kind="$ETP_CONNECTION_CHANGE_CLAIM_KIND"
	workspace_id="$ETP_CONNECTION_CHANGE_CLAIM_WORKSPACE_ID"
	enrollment_mode="$ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_MODE"
	enrollment_key_id="$ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_KEY_ID"
	bootstrap_token="$ETP_CONNECTION_CHANGE_CLAIM_BOOTSTRAP_TOKEN"
	config_server="$ETP_CONNECTION_CHANGE_CLAIM_CONFIG_SERVER"
	unset ETP_CONNECTION_CHANGE_CLAIM_KIND ETP_CONNECTION_CHANGE_CLAIM_WORKSPACE_ID
	unset ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_MODE ETP_CONNECTION_CHANGE_CLAIM_ENROLLMENT_KEY_ID
	unset ETP_CONNECTION_CHANGE_CLAIM_BOOTSTRAP_TOKEN ETP_CONNECTION_CHANGE_CLAIM_CONFIG_SERVER
	ETP_CONNECTION_CHANGE_OPERATION_ID="$operation_id"
	ETP_CONNECTION_CHANGE_KIND="$kind"
	ETP_CONNECTION_CHANGE_WORKSPACE_ID="$workspace_id"
	result_file="$(mktemp "$ETP_RUN_DIR/.connection-result.XXXXXX")" || return 1
	chmod 600 "$result_file"
	case "$kind" in
		workspace)
			etp_workspace_activate_execute "$workspace_id" "$enrollment_mode" \
				"$enrollment_key_id" >"$result_file" 2>/dev/null || true
			;;
		token)
			etp_connect_token_execute "$bootstrap_token" "$config_server" \
				>"$result_file" 2>/dev/null || true
			unset bootstrap_token
			;;
	esac
	ok="$(jsonfilter -i "$result_file" -e '@.ok' 2>/dev/null)"
	needs_download="$(jsonfilter -i "$result_file" -e '@.needs_download' 2>/dev/null)"
	if [ "$ok" = true ]; then
		etp_connection_change_finish "$operation_id" completed "$kind" \
			"$workspace_id" "$([ "$needs_download" = true ] && printf 1 || printf 0)" || {
			rm -f "$result_file"
			return 1
		}
		rm -f "$result_file"
		return 0
	fi
	error="$(jsonfilter -i "$result_file" -e '@.error' 2>/dev/null)"
	message="$(jsonfilter -i "$result_file" -e '@.message' 2>/dev/null)"
	rm -f "$result_file"
	case "$error" in ''|*[!a-z0-9_]*) error=state_unavailable ;; esac
	[ -z "$message" ] || etp_valid_secret "$message" || message=''
	etp_connection_change_finish "$operation_id" failed "$kind" \
		"$workspace_id" 0 "$error" "$message"
}

etp_network_list() {
	local workspace machine_id networks machine machine_json='null' enrolled=0
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	etp_load_config
	workspace="$ETP_ACTIVE_WORKSPACE_ID"
	etp_valid_uuid "$workspace" || { etp_json_error no_workspace 'Select a Console workspace first.'; return; }
	machine_id="$(etp_ensure_machine_id)" || { etp_json_error state_unavailable; return; }
	networks="$(mktemp "$ETP_RUN_DIR/.networks.XXXXXX")" || { etp_json_error state_unavailable; return; }
	machine="$(mktemp "$ETP_RUN_DIR/.machine.XXXXXX")" || { rm -f "$networks"; etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace/networks" '' "$networks" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$networks" "$machine"; etp_json_error network_lookup_failed 'Unable to load workspace networks.'; return
	fi
	if etp_console_request GET "/api/v1/tenants/$workspace/machines/$machine_id" '' "$machine" && [ "$ETP_HTTP_STATUS" = 200 ]; then
		machine_json="$machine"
		enrolled=1
	fi
	printf '{"ok":true,"workspace_id":"%s","machine_id":"%s","enrolled":%s,"machine":' "$workspace" "$machine_id" "$([ "$enrolled" = 1 ] && printf true || printf false)"
	if [ "$enrolled" = 1 ]; then cat "$machine_json"; else printf 'null'; fi
	printf ',"networks":'
	cat "$networks"
	printf '}\n'
	rm -f "$networks" "$machine"
}

etp_network_node_value() {
	local file="$1" index="$2" field="$3" value
	value="$(jsonfilter -i "$file" -e "@[$index].$field" 2>/dev/null || true)"
	printf '%s\n' "$value" | etp_first_line
}

etp_network_nodes() {
	local network_id="$1" workspace response output index=0 separator='' id machine_id value
	etp_valid_uuid "$network_id" || { etp_json_error invalid_network; return; }
	etp_load_config; workspace="$ETP_ACTIVE_WORKSPACE_ID"
	etp_valid_uuid "$workspace" || { etp_json_error no_workspace; return; }
	response="$(mktemp "$ETP_RUN_DIR/.nodes.XXXXXX")" || { etp_json_error state_unavailable; return; }
	output="$(mktemp "$ETP_RUN_DIR/.nodes-public.XXXXXX")" || {
		rm -f "$response"; etp_json_error state_unavailable; return
	}
	if ! etp_console_request GET "/api/v1/tenants/$workspace/networks/$network_id/nodes" '' "$response" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$response" "$output"; etp_json_error node_lookup_failed 'Unable to load nodes from EasyTier Console.'; return
	fi

	printf '{"ok":true,"network_id":"%s","nodes":[' "$network_id" >"$output"
	while [ "$index" -lt 4096 ]; do
		id="$(etp_network_node_value "$response" "$index" id)"
		[ -n "$id" ] || break
		machine_id="$(etp_network_node_value "$response" "$index" machine_id)"
		if ! etp_valid_uuid "$id" || ! etp_valid_uuid "$machine_id"; then
			rm -f "$response" "$output"; etp_json_error invalid_console_response; return
		fi

		printf '%s' "$separator" >>"$output"
		json_init
		json_add_string id "$id"
		json_add_string machine_id "$machine_id"
		for field in hostname ipv4_addr dns_name os os_version os_distribution version status \
			lifecycle_state provisioning_state runtime_health_status last_seen last_runtime_check_at \
			config_apply_status config_drift_status; do
			value="$(etp_network_node_value "$response" "$index" "$field")"
			[ -z "$value" ] || json_add_string "$field" "$value"
		done
		value="$(etp_network_node_value "$response" "$index" device.display_name)"
		[ -z "$value" ] || json_add_string display_name "$value"
		value="$(etp_network_node_value "$response" "$index" device.connectivity_state)"
		[ -z "$value" ] || json_add_string connectivity_state "$value"
		value="$(etp_network_node_value "$response" "$index" is_exit_node)"
		json_add_boolean is_exit_node "$([ "$value" = true ] && printf 1 || printf 0)"
		value="$(etp_network_node_value "$response" "$index" is_subnet_router)"
		json_add_boolean is_subnet_router "$([ "$value" = true ] && printf 1 || printf 0)"
		json_dump >>"$output"
		json_cleanup
		separator=','
		index=$((index + 1))
	done
	printf ']}\n' >>"$output"
	cat "$output"
	rm -f "$response" "$output"
}

etp_network_join() {
	local network_id="$1" workspace machine_id machine device_id body response
	etp_valid_uuid "$network_id" || { etp_json_error invalid_network; return; }
	etp_load_config; workspace="$ETP_ACTIVE_WORKSPACE_ID"
	etp_valid_uuid "$workspace" || { etp_json_error no_workspace; return; }
	machine_id="$(etp_ensure_machine_id)" || { etp_json_error state_unavailable; return; }
	machine="$(mktemp "$ETP_RUN_DIR/.machine.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace/machines/$machine_id" '' "$machine" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$machine"; etp_json_error router_not_enrolled 'Start EasyTier Pro and wait for this router to enroll first.'; return
	fi
	device_id="$(jsonfilter -i "$machine" -e '@.device.id' 2>/dev/null)"; rm -f "$machine"
	etp_valid_uuid "$device_id" || { etp_json_error invalid_console_response; return; }
	body="$(mktemp "$ETP_RUN_DIR/.join-body.XXXXXX")" || { etp_json_error state_unavailable; return; }
	response="$(mktemp "$ETP_RUN_DIR/.join-response.XXXXXX")" || { rm -f "$body"; etp_json_error state_unavailable; return; }
	json_init; json_add_string device_id "$device_id"; json_dump >"$body"; json_cleanup
	if ! etp_console_request POST "/api/v1/tenants/$workspace/networks/$network_id/nodes" "$body" "$response" "join-$machine_id-$network_id" || \
		case "$ETP_HTTP_STATUS" in 2??) false ;; *) true ;; esac; then
		rm -f "$body" "$response"; etp_json_error network_join_failed 'Console could not add this router to the network.'; return
	fi
	printf '{"ok":true,"result":'; cat "$response"; printf '}\n'
	rm -f "$body" "$response"
	( sleep 5; "$ETP_LIB_DIR/firewall.sh" sync; sleep 10; "$ETP_LIB_DIR/firewall.sh" sync ) </dev/null >/dev/null 2>&1 &
}

etp_find_machine_node() {
	local file="$1" machine_id="$2" index=0 current node_id
	while [ "$index" -lt 4096 ]; do
		node_id="$(jsonfilter -i "$file" -e "@[$index].id" 2>/dev/null)"
		[ -n "$node_id" ] || return 1
		current="$(jsonfilter -i "$file" -e "@[$index].machine_id" 2>/dev/null)"
		if [ "$current" = "$machine_id" ] && etp_valid_uuid "$node_id"; then
			printf '%s' "$node_id"
			return 0
		fi
		index=$((index + 1))
	done
	return 1
}

etp_network_leave() {
	local network_id="$1" workspace machine_id nodes node_id response
	etp_valid_uuid "$network_id" || { etp_json_error invalid_network; return; }
	etp_load_config; workspace="$ETP_ACTIVE_WORKSPACE_ID"
	etp_valid_uuid "$workspace" || { etp_json_error no_workspace; return; }
	machine_id="$(etp_ensure_machine_id)" || { etp_json_error state_unavailable; return; }
	nodes="$(mktemp "$ETP_RUN_DIR/.nodes.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request GET "/api/v1/tenants/$workspace/networks/$network_id/nodes" '' "$nodes" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$nodes"; etp_json_error network_lookup_failed; return
	fi
	node_id="$(etp_find_machine_node "$nodes" "$machine_id")"; rm -f "$nodes"
	if [ -z "$node_id" ]; then
		etp_json_ok 'This router is already outside the network.'
		return
	fi
	response="$(mktemp "$ETP_RUN_DIR/.leave-response.XXXXXX")" || { etp_json_error state_unavailable; return; }
	if ! etp_console_request POST "/api/v1/tenants/$workspace/nodes/$node_id/remove" '' "$response" "leave-$machine_id-$network_id" || \
		case "$ETP_HTTP_STATUS" in 2??) false ;; *) true ;; esac; then
		rm -f "$response"; etp_json_error network_leave_failed 'Console could not remove this router from the network.'; return
	fi
	printf '{"ok":true,"result":'; cat "$response"; printf '}\n'; rm -f "$response"
	( sleep 5; "$ETP_LIB_DIR/firewall.sh" sync; sleep 10; "$ETP_LIB_DIR/firewall.sh" sync ) </dev/null >/dev/null 2>&1 &
}

etp_auth_logout() {
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! etp_lock_acquire "$ETP_SESSION_LOCK" 30; then
		etp_json_error state_unavailable 'Another Console session change is still in progress.'
		return
	fi
	etp_clear_console_session
	if ! etp_lock_release "$ETP_SESSION_LOCK"; then
		etp_json_error state_unavailable
		return
	fi
	etp_json_ok 'Console session cleared. The EasyTier service remains configured.'
}
