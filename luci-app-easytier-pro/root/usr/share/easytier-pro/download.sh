#!/bin/sh

ETP_LIB_DIR="${ETP_LIB_DIR:-/usr/share/easytier-pro}"
. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"

ETP_DOWNLOAD_LOCK_DIR="${ETP_DOWNLOAD_LOCK_DIR:-$ETP_RUN_DIR/download.lock}"
ETP_DOWNLOAD_START_LOCK="${ETP_DOWNLOAD_START_LOCK:-$ETP_RUN_DIR/download-start.lock}"
ETP_UPDATE_TRANSACTION_FILE="${ETP_UPDATE_TRANSACTION_FILE:-$ETP_STATE_DIR/update-transaction.json}"
ETP_DOWNLOAD_RESERVE_KB=4096
ETP_DOWNLOAD_MAX_ARCHIVE_KB=262144
ETP_DOWNLOAD_MAX_BINARY_KB=131072
ETP_DOWNLOAD_MAX_LIST_KB=1024
ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB="${ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB:-64}"
ETP_DOWNLOAD_EXTRACT_TIMEOUT="${ETP_DOWNLOAD_EXTRACT_TIMEOUT:-120}"
ETP_DOWNLOAD_HANDSHAKE_TIMEOUT="${ETP_DOWNLOAD_HANDSHAKE_TIMEOUT:-5}"
ETP_DOWNLOAD_LIST_TIMEOUT="${ETP_DOWNLOAD_LIST_TIMEOUT:-30}"
ETP_DOWNLOAD_LAUNCH_TIMEOUT="${ETP_DOWNLOAD_LAUNCH_TIMEOUT:-30}"
ETP_DOWNLOAD_TRANSFER_TIMEOUT="${ETP_DOWNLOAD_TRANSFER_TIMEOUT:-930}"
ETP_DOWNLOAD_VERSION_TIMEOUT="${ETP_DOWNLOAD_VERSION_TIMEOUT:-15}"
ETP_DOWNLOAD_CHILD_FILE="${ETP_DOWNLOAD_CHILD_FILE:-$ETP_RUN_DIR/download-child}"

etp_map_arch() {
	case "${1:-$(uname -m)}" in
		x86_64|amd64) printf 'x86_64' ;;
		aarch64|arm64) printf 'aarch64' ;;
		armv7*|armhf) printf 'armv7' ;;
		armv5*|armv6*|arm) printf 'arm' ;;
		mipsel*|mipsle*) printf 'mipsel' ;;
		mips*) printf 'mips' ;;
		*) return 1 ;;
	esac
}

etp_download_lock_owner() {
	local owner
	owner="$(cat "$ETP_DOWNLOAD_LOCK_DIR/owner" 2>/dev/null)" || owner=''
	printf '%s' "$owner"
}

etp_download_lock_adopt() {
	local identity owner
	identity="$(etp_process_identity)" || return 1
	owner="$(etp_download_lock_owner)"
	[ "$owner" = "$identity" ]
}

etp_download_orphan_child_clear() {
	local record owner
	record="$(cat "$ETP_DOWNLOAD_CHILD_FILE" 2>/dev/null)" || record=''
	[ -n "$record" ] || return 0
	case "$record" in
		*' '*) owner="${record%% *}" ;;
		*) rm -f "$ETP_DOWNLOAD_CHILD_FILE"; return ;;
	esac
	if etp_process_identity_alive "$owner"; then
		return 1
	fi
	etp_managed_child_stop "$owner"
}

etp_download_lock_clear_stale() {
	local owner
	[ -d "$ETP_DOWNLOAD_LOCK_DIR" ] || return 0
	owner="$(etp_download_lock_owner)"
	[ -z "$owner" ] || ! etp_process_identity_alive "$owner" || return 1
	[ -z "$owner" ] || etp_managed_child_stop "$owner"
	etp_download_orphan_child_clear || return 1
	rm -f "$ETP_DOWNLOAD_LOCK_DIR/owner" "$ETP_DOWNLOAD_LOCK_DIR"/.owner.* || return 1
	rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null
}

etp_download_lock_claim() {
	local identity owner rc=1
	identity="$(etp_process_identity)" || return 1
	etp_lock_acquire "$ETP_DOWNLOAD_START_LOCK" 15 || return 1
	if [ -d "$ETP_DOWNLOAD_LOCK_DIR" ]; then
		owner="$(etp_download_lock_owner)"
		if [ "$owner" = "$identity" ]; then
			rc=0
		elif etp_download_lock_clear_stale; then
			owner=''
		else
			owner=busy
		fi
	fi
	if [ "${owner:-}" != busy ] && [ "$rc" != 0 ]; then
		if etp_download_orphan_child_clear && mkdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null &&
			printf '%s\n' "$identity" | \
				etp_atomic_write "$ETP_DOWNLOAD_LOCK_DIR/owner" 600; then
			rc=0
		else
			rm -f "$ETP_DOWNLOAD_LOCK_DIR/owner"
			rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || true
		fi
	fi
	etp_lock_release "$ETP_DOWNLOAD_START_LOCK" || rc=1
	return "$rc"
}

etp_download_lock_release() {
	local identity owner
	identity="$(etp_process_identity)" || return 1
	owner="$(etp_download_lock_owner)"
	[ "$owner" = "$identity" ] || return 1
	rm -f "$ETP_DOWNLOAD_LOCK_DIR/owner" || return 1
	rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null
}

etp_binary_matches_release() {
	local binary="$1" expected="${2#v}" output output_file size max_bytes max_blocks
	[ -x "$binary" ] || return 1
	max_bytes=$((ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB * 1024))
	max_blocks=$(((ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB + 1) * 2))
	output_file="$(mktemp "$ETP_RUN_DIR/.version-output.XXXXXX")" || return 1
	if ! etp_managed_run "$ETP_DOWNLOAD_VERSION_TIMEOUT" version \
		"$max_blocks" "$binary" "$output_file"; then
		rm -f "$output_file"
		return 1
	fi
	size="$(wc -c <"$output_file" 2>/dev/null)" || { rm -f "$output_file"; return 1; }
	case "$size" in ''|*[!0-9]*) rm -f "$output_file"; return 1 ;; esac
	if [ "$size" -le 0 ] || [ "$size" -gt "$max_bytes" ]; then
		rm -f "$output_file"
		return 1
	fi
	output="$(cat "$output_file" 2>/dev/null)" || { rm -f "$output_file"; return 1; }
	rm -f "$output_file"
	output="$(printf '%s\n' "$output" | etp_first_line)"
	case "$output" in
		*" $expected"|*" $expected"-*) return 0 ;;
		*) return 1 ;;
	esac
}

etp_managed_child_stop() {
	local expected_owner="${1:-}" record owner identity pid attempt=0 current
	[ -n "$expected_owner" ] || expected_owner="$(etp_process_identity)" || return 1
	record="$(cat "$ETP_DOWNLOAD_CHILD_FILE" 2>/dev/null)" || record=''
	case "$record" in
		*' '*)
			owner="${record%% *}"
			identity="${record#* }"
			;;
		*) return 0 ;;
	esac
	[ "$owner" = "$expected_owner" ] || return 0
	if etp_process_identity_alive "$identity"; then
		pid="${identity%%:*}"
		kill "$pid" 2>/dev/null || true
		while [ "$attempt" -lt 5 ] && etp_process_identity_alive "$identity"; do
			sleep 1
			attempt=$((attempt + 1))
		done
		etp_process_identity_alive "$identity" && kill -9 "$pid" 2>/dev/null || true
	fi
	current="$(cat "$ETP_DOWNLOAD_CHILD_FILE" 2>/dev/null)" || current=''
	[ "$current" != "$record" ] || rm -f "$ETP_DOWNLOAD_CHILD_FILE"
}

etp_managed_child() {
	local mode="$1"
	shift
	case "$mode" in
		download)
			ulimit -f "$1" || exit 1
			exec curl --fail --location --silent --show-error --connect-timeout 10 \
				--max-time 900 --retry 2 --max-filesize "$2" \
				--output "$3" "$4"
			;;
		extract)
			ulimit -f "$1" || exit 1
			exec unzip -p "$2" "$3" >"$4" 2>/dev/null
			;;
		list)
			ulimit -f "$1" || exit 1
			exec unzip -Z1 "$2" >"$3" 2>/dev/null
			;;
		version)
			ulimit -f "$1" || exit 1
			exec "$2" --version >"$3" 2>/dev/null
			;;
		*) return 1 ;;
	esac
}

etp_managed_supervisor() {
	local timeout_seconds="$1" mode="$2" gate="$3" ready="$4"
	local identity watchdog signal rc
	shift 4
	case "$timeout_seconds" in ''|*[!0-9]*) return 1 ;; esac
	[ "$timeout_seconds" -gt 0 ] || return 1
	identity="$(etp_process_identity)" || return 1
	(
		local elapsed=0 pid="${identity%%:*}"
		while [ "$elapsed" -lt "$timeout_seconds" ] && \
			etp_process_identity_alive "$identity"; do
			sleep 1
			elapsed=$((elapsed + 1))
		done
		if etp_process_identity_alive "$identity"; then
			kill "$pid" 2>/dev/null || true
			sleep 2
			etp_process_identity_alive "$identity" && \
				kill -9 "$pid" 2>/dev/null || true
		fi
	) &
	watchdog=$!
	exec 7<"$gate" || return 1
	printf 'ready\n' >"$ready" || return 1
	if ! IFS= read -r signal <&7 || [ "$signal" != go ]; then
		kill "$watchdog" 2>/dev/null || true
		wait "$watchdog" 2>/dev/null || true
		return 1
	fi
	etp_managed_child "$mode" "$@"
	rc=$?
	kill "$watchdog" 2>/dev/null || true
	wait "$watchdog" 2>/dev/null || true
	return "$rc"
}

etp_managed_run() {
	local timeout_seconds="$1" mode="$2" gate ready identity child rc=1 record owner
	local worker_identity ready_signal
	shift 2
	case "$timeout_seconds" in ''|*[!0-9]*) return 1 ;; esac
	[ "$timeout_seconds" -gt 0 ] || return 1
	worker_identity="$(etp_process_identity)" || return 1
	gate="$ETP_RUN_DIR/.download-child-gate.$$"
	ready="$gate.ready"
	rm -f "$gate" "$ready"
	mkfifo "$gate" || return 1
	mkfifo "$ready" || { rm -f "$gate"; return 1; }
	exec 9<>"$gate" || { rm -f "$gate"; return 1; }
	exec 6<>"$ready" || { exec 9>&-; rm -f "$gate" "$ready"; return 1; }
	"$ETP_LIB_DIR/download.sh" managed-child "$timeout_seconds" "$mode" \
		"$gate" "$ready" "$@" 9>&- 6>&- &
	child=$!
	identity="$(etp_process_identity "$child")" || {
		printf 'stop\n' >&9 2>/dev/null || true
		exec 9>&-
		exec 6>&-
		wait "$child" 2>/dev/null || true
		rm -f "$gate" "$ready"
		return 1
	}
	record="$worker_identity $identity"
	if ! printf '%s\n' "$record" | etp_atomic_write "$ETP_DOWNLOAD_CHILD_FILE" 600; then
		printf 'stop\n' >&9 2>/dev/null || true
		exec 9>&-
		exec 6>&-
		wait "$child" 2>/dev/null || true
		rm -f "$gate" "$ready"
		return 1
	fi
	if ! IFS= read -r -t 5 ready_signal <&6 || [ "$ready_signal" != ready ]; then
		kill "$child" 2>/dev/null || true
		exec 9>&-
		exec 6>&-
		wait "$child" 2>/dev/null || true
		rm -f "$gate" "$ready"
		owner="$(cat "$ETP_DOWNLOAD_CHILD_FILE" 2>/dev/null)" || owner=''
		[ "$owner" != "$record" ] || rm -f "$ETP_DOWNLOAD_CHILD_FILE"
		return 1
	fi
	exec 6>&-
	printf 'go\n' >&9
	exec 9>&-
	rm -f "$gate" "$ready"
	if wait "$child"; then rc=0; else rc=$?; fi
	owner="$(cat "$ETP_DOWNLOAD_CHILD_FILE" 2>/dev/null)" || owner=''
	[ "$owner" != "$record" ] || rm -f "$ETP_DOWNLOAD_CHILD_FILE"
	return "$rc"
}

etp_download_archive() {
	local url="$1" archive="$2" max_kb="$3" max_bytes max_blocks size
	max_bytes=$((max_kb * 1024))
	max_blocks=$((max_kb * 2))
	rm -f "$archive"
	if ! etp_managed_run "$ETP_DOWNLOAD_TRANSFER_TIMEOUT" download \
		"$max_blocks" "$max_bytes" "$archive" "$url"; then
		rm -f "$archive"
		return 1
	fi
	size="$(wc -c <"$archive" 2>/dev/null)" || return 1
	case "$size" in ''|*[!0-9]*) return 1 ;; esac
	[ "$size" -gt 0 ] && [ "$size" -le "$max_bytes" ]
}

etp_archive_has_exact_runtime_members() {
	local archive="$1" arch="$2" output="$3" max_bytes max_blocks size
	local core_member cli_member core_count cli_count
	max_bytes=$((ETP_DOWNLOAD_MAX_LIST_KB * 1024))
	max_blocks=$(((ETP_DOWNLOAD_MAX_LIST_KB + 1) * 2))
	core_member="easytier-linux-$arch/easytier-core"
	cli_member="easytier-linux-$arch/easytier-cli"
	rm -f "$output"
	if ! etp_managed_run "$ETP_DOWNLOAD_LIST_TIMEOUT" list \
		"$max_blocks" "$archive" "$output"; then
		rm -f "$output"
		return 1
	fi
	size="$(wc -c <"$output" 2>/dev/null)" || return 1
	case "$size" in ''|*[!0-9]*) return 1 ;; esac
	[ "$size" -gt 0 ] && [ "$size" -le "$max_bytes" ] || return 1
	core_count="$(awk -v member="$core_member" '$0 == member { count++ } END { print count + 0 }' "$output")"
	cli_count="$(awk -v member="$cli_member" '$0 == member { count++ } END { print count + 0 }' "$output")"
	[ "$core_count" -eq 1 ] && [ "$cli_count" -eq 1 ]
}

etp_extract_archive_binary() {
	local archive="$1" member="$2" output="$3" install_dir="$4"
	local available max_kb max_bytes max_blocks size
	available="$(df -Pk "$install_dir" 2>/dev/null | awk 'NR == 2 { print $4 }')"
	case "$available" in ''|*[!0-9]*) available=0 ;; esac
	[ "$available" -gt "$ETP_DOWNLOAD_RESERVE_KB" ] || return 1
	max_kb=$((available - ETP_DOWNLOAD_RESERVE_KB))
	[ "$max_kb" -le "$ETP_DOWNLOAD_MAX_BINARY_KB" ] || max_kb="$ETP_DOWNLOAD_MAX_BINARY_KB"
	[ "$max_kb" -gt 0 ] || return 1
	max_bytes=$((max_kb * 1024))
	max_blocks=$(((max_kb + 1) * 2))
	rm -f "$output"
	if ! etp_managed_run "$ETP_DOWNLOAD_EXTRACT_TIMEOUT" extract \
		"$max_blocks" "$archive" "$member" "$output"; then
		rm -f "$output"
		return 1
	fi
	size="$(wc -c <"$output" 2>/dev/null)"
	case "$size" in ''|*[!0-9]*) return 1 ;; esac
	[ "$size" -gt 0 ] && [ "$size" -le "$max_bytes" ]
}

etp_prepare_download_candidate() {
	local source="$1" url="$2" stage="$3" asset="$4" version="$5"
	local checksum="$6" declared_size="$7" install_dir="$8" arch="$9"
	local validation_percent="${10}" archive_limit_kb="${11}"
	local candidate archive extract size available required actual_checksum
	candidate="$stage/candidate"
	rm -rf "$candidate"
	mkdir -p "$candidate/extracted" || return 1
	archive="$candidate/$asset"
	extract="$candidate/extracted"
	etp_download_archive "$url" "$archive" "$archive_limit_kb" || return 1
	size="$(wc -c <"$archive" 2>/dev/null)"
	case "$size" in ''|*[!0-9]*) size=0 ;; esac
	[ "$size" -gt 0 ] || return 1
	[ -z "$declared_size" ] || [ "$size" -eq "$declared_size" ] || return 1
	available="$(df -Pk "$install_dir" 2>/dev/null | awk 'NR == 2 { print $4 }')"
	case "$available" in ''|*[!0-9]*) available=0 ;; esac
	required=$((size / 1024 + 2048))
	[ "$available" -ge "$required" ] || return 1
	etp_download_status_write running verify "$validation_percent" \
		"Validating the $source download." "$version"
	if [ -n "$checksum" ]; then
		actual_checksum="$(sha256sum "$archive" 2>/dev/null)" || return 1
		actual_checksum="${actual_checksum%% *}"
		[ "$actual_checksum" = "$checksum" ] || return 1
	else
		etp_log "No Console checksum is available for $version; validating the HTTPS $source download locally"
	fi
	etp_archive_has_exact_runtime_members "$archive" "$arch" \
		"$candidate/archive-members" || return 1
	etp_extract_archive_binary "$archive" "easytier-linux-$arch/easytier-core" \
		"$extract/easytier-core" "$install_dir" || return 1
	etp_extract_archive_binary "$archive" "easytier-linux-$arch/easytier-cli" \
		"$extract/easytier-cli" "$install_dir" || return 1
	chmod 755 "$extract/easytier-core" "$extract/easytier-cli" || return 1
	etp_binary_matches_release "$extract/easytier-core" "$version" || return 1
	etp_binary_matches_release "$extract/easytier-cli" "$version"
}

etp_download_status_write() {
	local state="$1" phase="$2" percent="$3" message="${4:-}" version="${5:-}" tmp
	mkdir -p "$ETP_RUN_DIR" || return 1
	tmp="$(mktemp "$ETP_RUN_DIR/.download-status.XXXXXX")" || return 1
	json_init; json_add_boolean ok 1; json_add_string state "$state"; json_add_string phase "$phase"
	json_add_int percent "$percent"; [ -n "$message" ] && json_add_string message "$message"
	[ -n "$version" ] && json_add_string version "$version"; json_add_int updated_at "$(date +%s)"
	json_dump >"$tmp"; json_cleanup
	chmod 600 "$tmp" && mv -f "$tmp" "$ETP_DOWNLOAD_STATUS_FILE"
}

etp_download_status() {
	local state owner
	if [ -r "$ETP_DOWNLOAD_STATUS_FILE" ]; then
		state="$(jsonfilter -i "$ETP_DOWNLOAD_STATUS_FILE" -e '@.state' 2>/dev/null)" || state=''
		case "$state" in
			queued|running)
				owner="$(etp_download_lock_owner)"
				if ! etp_process_identity_alive "$owner"; then
					json_init
					json_add_boolean ok 1
					json_add_string state failed
					json_add_string phase interrupted
					json_add_int percent 0
					json_add_string message \
						'The previous runtime update was interrupted. You can try again.'
					json_add_int updated_at "$(date +%s)"
					json_dump
					json_cleanup
					return
				fi
				;;
		esac
		cat "$ETP_DOWNLOAD_STATUS_FILE"
	else
		json_init; json_add_boolean ok 1; json_add_string state idle; json_add_string phase idle; json_add_int percent 0; json_dump; json_cleanup
	fi
}

etp_update_service_pid() {
	local data running pid
	data="$(ubus call service list '{"name":"easytier-pro"}' 2>/dev/null)" || return 1
	running="$(jsonfilter -s "$data" -e '@["easytier-pro"].instances.main.running' 2>/dev/null)"
	pid="$(jsonfilter -s "$data" -e '@["easytier-pro"].instances.main.pid' 2>/dev/null)"
	[ "$running" = true ] || [ "$running" = 1 ] || return 1
	case "$pid" in ''|*[!0-9]*) return 1 ;; esac
	[ "$pid" -gt 0 ] || return 1
	printf '%s' "$pid"
}

etp_update_service_healthy() {
	local pid
	pid="$(etp_update_service_pid)" || return 1
	etp_runtime_api_healthy || return 1
	printf '%s' "$pid"
}

etp_wait_for_stable_service() {
	local attempt=0 stable_count=0 stable_pid='' pid
	while [ "$attempt" -lt 20 ]; do
		pid="$(etp_update_service_healthy 2>/dev/null)"
		if [ -n "$pid" ]; then
			if [ "$pid" = "$stable_pid" ]; then
				stable_count=$((stable_count + 1))
			else
				stable_pid="$pid"
				stable_count=1
			fi
			[ "$stable_count" -ge 5 ] && return 0
		else
			stable_pid=''
			stable_count=0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	return 1
}

etp_write_update_transaction() {
	local install_dir="$1" backup_core="$2" backup_cli="$3" had_core="$4" had_cli="$5" owner
	owner="$(etp_process_identity)" || return 1
	json_init
	json_add_string owner "$owner"
	json_add_string install_dir "$install_dir"
	json_add_string backup_core "$backup_core"
	json_add_string backup_cli "$backup_cli"
	json_add_int had_core "$had_core"
	json_add_int had_cli "$had_cli"
	if ! json_dump | etp_atomic_write "$ETP_UPDATE_TRANSACTION_FILE" 600; then
		json_cleanup
		return 1
	fi
	json_cleanup
	if ! etp_sync_state; then
		rm -f "$ETP_UPDATE_TRANSACTION_FILE"
		return 1
	fi
}

etp_restore_update_file() {
	local current="$1" backup="$2" had_previous="$3"
	case "$had_previous" in 0|1) ;; *) return 1 ;; esac
	if [ "$had_previous" = 1 ]; then
		if [ -e "$backup" ]; then
			rm -f "$current" || return 1
			mv -f "$backup" "$current" || return 1
		else
			[ -e "$current" ] || return 1
		fi
	else
		rm -f "$current" "$backup" || return 1
	fi
}

etp_recover_update_files() {
	local force="${1:-0}" install_dir backup_core backup_cli had_core had_cli
	[ -e "$ETP_UPDATE_TRANSACTION_FILE" ] || return 0
	if [ "$force" != 1 ] && etp_transaction_owner_active "$ETP_UPDATE_TRANSACTION_FILE"; then
		return 0
	fi
	etp_load_config
	install_dir="$(jsonfilter -i "$ETP_UPDATE_TRANSACTION_FILE" -e '@.install_dir' 2>/dev/null)"
	backup_core="$(jsonfilter -i "$ETP_UPDATE_TRANSACTION_FILE" -e '@.backup_core' 2>/dev/null)"
	backup_cli="$(jsonfilter -i "$ETP_UPDATE_TRANSACTION_FILE" -e '@.backup_cli' 2>/dev/null)"
	had_core="$(jsonfilter -i "$ETP_UPDATE_TRANSACTION_FILE" -e '@.had_core' 2>/dev/null)"
	had_cli="$(jsonfilter -i "$ETP_UPDATE_TRANSACTION_FILE" -e '@.had_cli' 2>/dev/null)"
	[ "$install_dir" = "$ETP_INSTALL_DIR" ] && etp_valid_install_dir "$install_dir" || return 1
	case "$backup_core" in "$install_dir"/.easytier-core.previous.[0-9]*) ;; *) return 1 ;; esac
	case "$backup_cli" in "$install_dir"/.easytier-cli.previous.[0-9]*) ;; *) return 1 ;; esac
	etp_restore_update_file "$install_dir/easytier-core" "$backup_core" "$had_core" || return 1
	etp_restore_update_file "$install_dir/easytier-cli" "$backup_cli" "$had_cli" || return 1
	etp_sync_state || return 1
	rm -f "$ETP_UPDATE_TRANSACTION_FILE" || return 1
	etp_sync_state
}

etp_restore_binaries() {
	local restart="${1:-0}"
	"$ETP_INIT_SCRIPT" stop >/dev/null 2>&1 || true
	etp_recover_update_files 1 || return 1
	etp_load_config
	if [ "$restart" = 1 ] && [ "$ETP_ENABLED" = 1 ]; then
		"$ETP_INIT_SCRIPT" restart >/dev/null 2>&1 || return 1
	fi
}

etp_cleanup_orphan_runtime_files() {
	local install_dir="$1" path prefix suffix
	[ ! -e "$ETP_UPDATE_TRANSACTION_FILE" ] || return 1
	for prefix in .easytier-pro-update. .easytier-core.previous. .easytier-cli.previous.; do
		for path in "$install_dir/$prefix"*; do
			[ -e "$path" ] || [ -L "$path" ] || continue
			suffix="${path#"$install_dir/$prefix"}"
			case "$suffix" in ''|*[!0-9]*) continue ;; esac
			case "$prefix" in
				.easytier-pro-update.) rm -rf "$path" || return 1 ;;
				*) rm -f "$path" || return 1 ;;
			esac
		done
	done
}

etp_download_run() {
	local release version arch artifact_key asset checksum declared_size
	local available max_archive_kb max_archive_bytes
	local install_dir stage gitee_url github_url source
	local new_core new_cli backup_core backup_cli had_core=0 had_cli=0
	local replacement_active=0 interrupted=0 restart_after_restore=1 mutation_locked=0
	local download_locked=0
	local ready="${1:-}"
	stage=''; install_dir=''; release=''
	cleanup_update() {
		local rc=$?
		trap - EXIT INT TERM
		etp_managed_child_stop
		if [ "$replacement_active" = 1 ]; then
			[ "$interrupted" = 1 ] && restart_after_restore=0
			etp_restore_binaries "$restart_after_restore" || rc=1
		fi
		case "$stage" in
			"$install_dir"/.easytier-pro-update.*) rm -rf "$stage" ;;
		esac
		case "$release" in
			"$ETP_RUN_DIR"/.release.*) rm -f "$release" ;;
		esac
		[ "$mutation_locked" = 0 ] || etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
		[ "$download_locked" = 0 ] || etp_download_lock_release || rc=1
		exit "$rc"
	}
	trap cleanup_update EXIT
	trap 'interrupted=1; exit 1' INT TERM
	etp_prepare_dirs || exit 1
	if [ -n "$ready" ]; then
		etp_download_lock_adopt || exit 1
	else
		etp_download_lock_claim || exit 1
	fi
	download_locked=1
	if [ -n "$ready" ]; then
		printf 'started\n' >"$ready" || exit 1
	fi
	etp_load_config
	install_dir="$ETP_INSTALL_DIR"
	if ! etp_valid_install_dir "$install_dir"; then
		etp_download_status_write failed validate 0 'Invalid runtime install directory.'
		exit 1
	fi
	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 60; then
		etp_download_status_write failed install 0 'Another runtime change is still in progress.'
		exit 1
	fi
	mutation_locked=1
	if [ -e "$ETP_UPDATE_TRANSACTION_FILE" ]; then
		if ! etp_restore_binaries 1; then
			etp_download_status_write failed install 0 'Unable to recover an interrupted runtime update.'
			exit 1
		fi
	fi
	if ! etp_cleanup_orphan_runtime_files "$install_dir"; then
		etp_download_status_write failed install 0 'Unable to clean interrupted runtime update files.'
		exit 1
	fi
	if ! etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK"; then
		etp_download_status_write failed install 0 'Unable to release the runtime recovery lock.'
		exit 1
	fi
	mutation_locked=0
	etp_download_status_write running release 5 'Reading the stable release channel.'
	release="$(mktemp "$ETP_RUN_DIR/.release.XXXXXX")" || exit 1
	if ! etp_console_public_request GET '/api/v1/releases/latest' '' "$release" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$release"; etp_download_status_write failed release 5 'Unable to read the stable release channel.'; exit 1
	fi
	version="$(jsonfilter -i "$release" -e '@.stable.version' 2>/dev/null)"
	[ -n "$version" ] || { etp_download_status_write failed release 5 'Console returned no stable EasyTier version.'; exit 1; }
	case "$version" in v*) ;; *) version="v$version" ;; esac
	case "$version" in
		v[0-9]*) ;;
		*) etp_download_status_write failed release 5 'Console returned an invalid EasyTier version.'; exit 1 ;;
	esac
	case "$version" in
		*[!A-Za-z0-9._+-]*) etp_download_status_write failed release 5 'Console returned an invalid EasyTier version.'; exit 1 ;;
	esac
	[ "${#version}" -le 64 ] || {
		etp_download_status_write failed release 5 'Console returned an invalid EasyTier version.'
		exit 1
	}
	arch="$(etp_map_arch)" || { etp_download_status_write failed architecture 5 'This CPU architecture is unsupported.' "$version"; exit 1; }
	artifact_key="linux-$arch"
	checksum="$(jsonfilter -i "$release" -e "@.stable.artifacts[\"$artifact_key\"].sha256" 2>/dev/null)"
	declared_size="$(jsonfilter -i "$release" -e "@.stable.artifacts[\"$artifact_key\"].size" 2>/dev/null)"
	rm -f "$release"
	case "$checksum" in ''|null) checksum='' ;;
		*)
			checksum="$(printf '%s' "$checksum" | tr 'A-F' 'a-f')"
			case "$checksum" in *[!0-9a-f]*)
				etp_download_status_write failed release 5 'Console returned an invalid SHA-256 checksum.' "$version"; exit 1 ;;
			esac
			[ "${#checksum}" -eq 64 ] || { etp_download_status_write failed release 5 'Console returned an invalid SHA-256 checksum.' "$version"; exit 1; }
			;;
	esac
	case "$declared_size" in ''|null) declared_size='' ;;
		*[!0-9]*) etp_download_status_write failed release 5 'Console returned an invalid artifact size.' "$version"; exit 1 ;;
		*)
			while [ "${declared_size#0}" != "$declared_size" ]; do declared_size="${declared_size#0}"; done
			[ -n "$declared_size" ] || declared_size=0
			[ "${#declared_size}" -le 9 ] && [ "$declared_size" -gt 0 ] || {
				etp_download_status_write failed release 5 'Console returned an invalid artifact size.' "$version"; exit 1;
			}
			;;
	esac
	asset="easytier-linux-$arch-$version.zip"

	mkdir -p "$install_dir" || { etp_download_status_write failed storage 15 'Unable to create the runtime directory.' "$version"; exit 1; }
	chmod 755 "$install_dir" 2>/dev/null || true
	available="$(df -Pk "$install_dir" 2>/dev/null | awk 'NR == 2 { print $4 }')"
	case "$available" in ''|*[!0-9]*) available=0 ;; esac
	if [ "$available" -le "$ETP_DOWNLOAD_RESERVE_KB" ]; then
		etp_download_status_write failed storage 10 'Not enough free space to download the runtime update.' "$version"
		exit 1
	fi
	max_archive_kb=$(((available - ETP_DOWNLOAD_RESERVE_KB) / 2))
	[ "$max_archive_kb" -le "$ETP_DOWNLOAD_MAX_ARCHIVE_KB" ] || max_archive_kb="$ETP_DOWNLOAD_MAX_ARCHIVE_KB"
	if [ "$max_archive_kb" -le 0 ]; then
		etp_download_status_write failed storage 10 'Not enough free space to download the runtime update.' "$version"
		exit 1
	fi
	max_archive_bytes=$((max_archive_kb * 1024))
	if [ -n "$declared_size" ] && [ "$declared_size" -gt "$max_archive_bytes" ]; then
		etp_download_status_write failed storage 10 'The runtime archive exceeds the safe download limit.' "$version"
		exit 1
	fi
	stage="$install_dir/.easytier-pro-update.$$"
	case "$stage" in "$install_dir"/.easytier-pro-update.*) ;; *) etp_download_status_write failed storage 15 'Unsafe staging path.' "$version"; exit 1 ;; esac
	mkdir "$stage" || { etp_download_status_write failed storage 15 'Unable to create the staging directory.' "$version"; exit 1; }
	gitee_url="https://gitee.com/EasyTier/EasyTier/releases/download/$version/$asset"
	github_url="https://github.com/EasyTier/EasyTier/releases/download/$version/$asset"
	etp_download_status_write running download 12 'Downloading from Gitee.' "$version"
	source='Gitee'
	if ! etp_prepare_download_candidate "$source" "$gitee_url" "$stage" "$asset" \
		"$version" "$checksum" "$declared_size" "$install_dir" "$arch" \
		35 "$max_archive_kb"; then
		source='GitHub'
		etp_download_status_write running download 45 'Gitee failed validation; downloading from GitHub.' "$version"
		if ! etp_prepare_download_candidate "$source" "$github_url" "$stage" "$asset" \
			"$version" "$checksum" "$declared_size" "$install_dir" "$arch" \
			70 "$max_archive_kb"; then
			etp_download_status_write failed validate 78 'Both release sources failed download or validation.' "$version"
			exit 1
		fi
	fi
	new_core="$stage/candidate/extracted/easytier-core"
	new_cli="$stage/candidate/extracted/easytier-cli"

	if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 60; then
		etp_download_status_write failed install 84 'Another runtime change is still in progress.' "$version"
		exit 1
	fi
	mutation_locked=1
	etp_download_status_write running install 84 'Installing the verified runtime with rollback protection.' "$version"
	backup_core="$install_dir/.easytier-core.previous.$$"; backup_cli="$install_dir/.easytier-cli.previous.$$"
	[ ! -e "$install_dir/easytier-core" ] || had_core=1
	[ ! -e "$install_dir/easytier-cli" ] || had_cli=1
	etp_write_update_transaction "$install_dir" "$backup_core" "$backup_cli" "$had_core" "$had_cli" || {
		etp_download_status_write failed install 84 'Unable to start the runtime update transaction.' "$version"
		exit 1
	}
	replacement_active=1
	if [ "$had_core" = 1 ]; then mv "$install_dir/easytier-core" "$backup_core" || exit 1; fi
	if [ "$had_cli" = 1 ]; then mv "$install_dir/easytier-cli" "$backup_cli" || exit 1; fi
	if ! mv "$new_core" "$install_dir/easytier-core" || ! mv "$new_cli" "$install_dir/easytier-cli"; then
		etp_download_status_write failed install 84 'Runtime installation failed and was rolled back.' "$version"
		exit 1
	fi
	if ! chmod 755 "$install_dir/easytier-core" "$install_dir/easytier-cli"; then
		etp_download_status_write failed install 84 'Runtime permissions could not be applied and the update was rolled back.' "$version"
		exit 1
	fi

	etp_load_config
	if [ "$ETP_ENABLED" = 1 ] && [ -s "$ETP_BOOTSTRAP_TOKEN_FILE" ]; then
		etp_download_status_write running restart 92 'Restarting EasyTier Pro.' "$version"
		if ! "$ETP_INIT_SCRIPT" restart >/dev/null 2>&1; then
			etp_download_status_write failed restart 92 'The new runtime failed to start and was rolled back.' "$version"
			exit 1
		fi
		if ! etp_wait_for_stable_service; then
			etp_download_status_write failed restart 92 'The new runtime API stayed unavailable and was rolled back.' "$version"
			exit 1
		fi
	fi
	if ! etp_sync_state || ! rm -f "$ETP_UPDATE_TRANSACTION_FILE" || ! etp_sync_state; then
		etp_download_status_write failed install 96 'Unable to commit the runtime update transaction.' "$version"
		exit 1
	fi
	replacement_active=0
	rm -f "$backup_core" "$backup_cli"
	etp_download_status_write completed 'done' 100 'EasyTier runtime installed successfully.' "$version"
	exit 0
}

etp_download_worker_abort() {
	local pid="$1" identity="$2" gate="$3" ready="$4" owner
	printf 'stop\n' >&8 2>/dev/null || true
	exec 8>&-
	exec 6>&-
	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	rm -f "$gate" "$ready"
	owner="$(etp_download_lock_owner)"
	if [ -n "$identity" ] && [ "$owner" = "$identity" ]; then
		rm -f "$ETP_DOWNLOAD_LOCK_DIR/owner"
		rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || true
	fi
	etp_lock_release "$ETP_DOWNLOAD_START_LOCK" 2>/dev/null || true
}

etp_download_launch_supervisor() {
	local gate="$1" ready="$2" identity watchdog signal
	identity="$(etp_process_identity)" || return 1
	(
		local elapsed=0 pid="${identity%%:*}"
		while [ "$elapsed" -lt "$ETP_DOWNLOAD_LAUNCH_TIMEOUT" ] && \
			etp_process_identity_alive "$identity"; do
			sleep 1
			elapsed=$((elapsed + 1))
		done
		etp_process_identity_alive "$identity" && \
			kill -9 "$pid" 2>/dev/null || true
	) &
	watchdog=$!
	exec 7<"$gate" || return 1
	printf 'ready\n' >"$ready" || return 1
	if ! IFS= read -r signal <&7 || [ "$signal" != go ]; then
		kill "$watchdog" 2>/dev/null || true
		wait "$watchdog" 2>/dev/null || true
		return 1
	fi
	kill "$watchdog" 2>/dev/null || true
	wait "$watchdog" 2>/dev/null || true
	exec "$ETP_LIB_DIR/download.sh" run "$ready"
}

etp_download_start() {
	local gate ready pid identity owner ready_signal
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! etp_lock_acquire "$ETP_DOWNLOAD_START_LOCK" 15; then
		etp_json_error download_busy 'Another update request is still being prepared.'
		return
	fi
	if [ -d "$ETP_DOWNLOAD_LOCK_DIR" ]; then
		owner="$(etp_download_lock_owner)"
		if etp_process_identity_alive "$owner" || ! etp_download_lock_clear_stale; then
			etp_lock_release "$ETP_DOWNLOAD_START_LOCK" 2>/dev/null || true
			etp_json_error download_busy 'An update is already running.'
			return
		fi
	fi
	if ! etp_download_orphan_child_clear; then
		etp_lock_release "$ETP_DOWNLOAD_START_LOCK" 2>/dev/null || true
		etp_json_error download_busy 'An update is already running.'
		return
	fi
	gate="$ETP_RUN_DIR/.download-worker-gate.$$"
	ready="$gate.ready"
	rm -f "$gate" "$ready"
	if ! mkfifo "$gate" || ! mkfifo "$ready" || ! exec 8<>"$gate" ||
		! exec 6<>"$ready"; then
		exec 8>&- || true
		exec 6>&- || true
		rm -f "$gate" "$ready"
		etp_lock_release "$ETP_DOWNLOAD_START_LOCK" 2>/dev/null || true
		etp_json_error state_unavailable 'Unable to prepare the update worker.'
		return
	fi
	"$ETP_LIB_DIR/download.sh" launch-worker "$gate" "$ready" \
		8>&- 6>&- </dev/null >/dev/null 2>&1 &
	pid=$!
	identity="$(etp_process_identity "$pid")" || identity=''
	if [ -z "$identity" ] || ! mkdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null ||
		! printf '%s\n' "$identity" | etp_atomic_write "$ETP_DOWNLOAD_LOCK_DIR/owner" 600; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'Unable to record update worker ownership.'
		return
	fi
	if ! IFS= read -r -t 5 ready_signal <&6 || [ "$ready_signal" != ready ]; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'The update worker did not become ready.'
		return
	fi
	if ! etp_download_status_write running queued 1 'Runtime update queued.'; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'Unable to publish update worker status.'
		return
	fi
	if ! etp_process_identity_alive "$identity"; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'The update worker stopped before starting.'
		return
	fi
	if ! printf 'go\n' >&8; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'Unable to start the update worker.'
		return
	fi
	if ! IFS= read -r -t "$ETP_DOWNLOAD_HANDSHAKE_TIMEOUT" ready_signal <&6 ||
		[ "$ready_signal" != started ] || ! etp_process_identity_alive "$identity"; then
		etp_download_worker_abort "$pid" "$identity" "$gate" "$ready"
		etp_json_error state_unavailable 'The update worker did not confirm startup.'
		return
	fi
	exec 8>&-
	exec 6>&-
	rm -f "$gate" "$ready"
	if ! etp_lock_release "$ETP_DOWNLOAD_START_LOCK"; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		owner="$(etp_download_lock_owner)"
		if [ "$owner" = "$identity" ]; then
			rm -f "$ETP_DOWNLOAD_LOCK_DIR/owner"
			rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || true
		fi
		etp_json_error state_unavailable 'Unable to release the update launch lock.'
		return
	fi
	json_init; json_add_boolean ok 1; json_add_int pid "$pid"; json_dump; json_cleanup
}

etp_download_dispatch() {
	case "${1:-}" in
		run) shift; etp_download_run "$@" ;;
		managed-child) shift; etp_managed_supervisor "$@" ;;
		launch-worker) shift; etp_download_launch_supervisor "$@" ;;
		recover-files) etp_prepare_dirs && etp_recover_update_files ;;
	esac
}

etp_download_dispatch "$@"
