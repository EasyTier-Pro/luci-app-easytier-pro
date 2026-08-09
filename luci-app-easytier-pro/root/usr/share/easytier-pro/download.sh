#!/bin/sh

ETP_LIB_DIR="${ETP_LIB_DIR:-/usr/share/easytier-pro}"
. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"

ETP_DOWNLOAD_LOCK_DIR="${ETP_DOWNLOAD_LOCK_DIR:-$ETP_RUN_DIR/download.lock}"
ETP_UPDATE_TRANSACTION_FILE="${ETP_UPDATE_TRANSACTION_FILE:-$ETP_STATE_DIR/update-transaction.json}"
ETP_DOWNLOAD_RESERVE_KB=4096
ETP_DOWNLOAD_MAX_ARCHIVE_KB=262144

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

etp_binary_matches_release() {
	local binary="$1" expected="${2#v}" output
	[ -x "$binary" ] || return 1
	output="$("$binary" --version 2>/dev/null)" || return 1
	output="$(printf '%s\n' "$output" | etp_first_line)"
	case "$output" in
		*" $expected"|*" $expected"-*) return 0 ;;
		*) return 1 ;;
	esac
}

etp_download_archive() {
	local url="$1" archive="$2" max_kb="$3" max_bytes max_blocks
	max_bytes=$((max_kb * 1024))
	max_blocks=$((max_kb * 2))
	rm -f "$archive"
	(
		ulimit -f "$max_blocks" || exit 1
		curl --fail --location --silent --show-error --connect-timeout 10 \
			--max-time 900 --retry 2 --max-filesize "$max_bytes" \
			--output "$archive" "$url"
	)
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
	if [ -r "$ETP_DOWNLOAD_STATUS_FILE" ]; then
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

etp_download_run() {
	local release version arch artifact_key asset checksum declared_size actual_checksum
	local size available required max_archive_kb max_archive_bytes
	local install_dir stage archive extract gitee_url github_url source
	local new_core new_cli backup_core backup_cli had_core=0 had_cli=0
	local replacement_active=0 interrupted=0 restart_after_restore=1 mutation_locked=0
	stage=''; install_dir=''; release=''
	cleanup_update() {
		local rc=$?
		trap - EXIT INT TERM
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
		rm -f "$ETP_DOWNLOAD_LOCK_DIR/pid"
		rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || true
		[ "$mutation_locked" = 0 ] || etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK" || rc=1
		exit "$rc"
	}
	trap cleanup_update EXIT
	trap 'interrupted=1; exit 1' INT TERM
	etp_prepare_dirs || exit 1
	etp_load_config
	install_dir="$ETP_INSTALL_DIR"
	if ! etp_valid_install_dir "$install_dir"; then
		etp_download_status_write failed validate 0 'Invalid runtime install directory.'
		exit 1
	fi
	if [ -e "$ETP_UPDATE_TRANSACTION_FILE" ]; then
		if ! etp_lock_acquire "$ETP_RUNTIME_MUTATION_LOCK" 60; then
			etp_download_status_write failed install 0 'Another runtime change is still in progress.'
			exit 1
		fi
		mutation_locked=1
		if ! etp_restore_binaries 1; then
			etp_download_status_write failed install 0 'Unable to recover an interrupted runtime update.'
			exit 1
		fi
		if ! etp_lock_release "$ETP_RUNTIME_MUTATION_LOCK"; then
			etp_download_status_write failed install 0 'Unable to release the runtime recovery lock.'
			exit 1
		fi
		mutation_locked=0
	fi
	etp_download_status_write running release 5 'Reading the stable release channel.'
	release="$(mktemp "$ETP_RUN_DIR/.release.XXXXXX")" || exit 1
	if ! etp_console_public_request GET '/api/v1/releases/latest' '' "$release" || [ "$ETP_HTTP_STATUS" != 200 ]; then
		rm -f "$release"; etp_download_status_write failed release 5 'Unable to read the stable release channel.'; exit 1
	fi
	version="$(jsonfilter -i "$release" -e '@.stable.version' 2>/dev/null)"
	[ -n "$version" ] || { etp_download_status_write failed release 5 'Console returned no stable EasyTier version.'; exit 1; }
	case "$version" in v*) ;; *) version="v$version" ;; esac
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
	archive="$stage/$asset"; extract="$stage/extracted"; mkdir "$extract" || exit 1

	gitee_url="https://gitee.com/EasyTier/EasyTier/releases/download/$version/$asset"
	github_url="https://github.com/EasyTier/EasyTier/releases/download/$version/$asset"
	etp_download_status_write running download 12 'Downloading from Gitee.' "$version"
	source='Gitee'
	if ! etp_download_archive "$gitee_url" "$archive" "$max_archive_kb"; then
		source='GitHub'
		etp_download_status_write running download 25 'Gitee failed; downloading from GitHub.' "$version"
		if ! etp_download_archive "$github_url" "$archive" "$max_archive_kb"; then
			etp_download_status_write failed download 25 'Both release download sources failed.' "$version"
			exit 1
		fi
	fi
	size="$(wc -c <"$archive" 2>/dev/null)"
	case "$size" in ''|*[!0-9]*) size=0 ;; esac
	[ "$size" -gt 0 ] || { etp_download_status_write failed download 25 'The downloaded archive is empty.' "$version"; exit 1; }
	if [ -n "$declared_size" ] && [ "$size" -ne "$declared_size" ]; then
		etp_download_status_write failed verify 60 'The downloaded archive size does not match Console metadata.' "$version"
		exit 1
	fi
	available="$(df -Pk "$install_dir" 2>/dev/null | awk 'NR == 2 { print $4 }')"
	case "$available" in ''|*[!0-9]*) available=0 ;; esac
	required=$((size / 1024 + 2048))
	if [ "$available" -lt "$required" ]; then
		etp_download_status_write failed storage 30 'Not enough free space to extract the runtime update.' "$version"
		exit 1
	fi
	etp_download_status_write running verify 65 "Validating the $source download." "$version"
	if [ -n "$checksum" ]; then
		actual_checksum="$(sha256sum "$archive" 2>/dev/null)" || {
			etp_download_status_write failed verify 65 'Unable to calculate the archive SHA-256 checksum.' "$version"; exit 1;
		}
		actual_checksum="${actual_checksum%% *}"
		if [ "$actual_checksum" != "$checksum" ]; then
			etp_download_status_write failed verify 65 'The downloaded archive failed the Console SHA-256 check.' "$version"
			exit 1
		fi
	else
		etp_log "No Console checksum is available for $version; validating the HTTPS $source download locally"
	fi
	if ! unzip -j -q "$archive" '*/easytier-core' '*/easytier-cli' -d "$extract"; then
		etp_download_status_write failed extract 72 'The release archive does not contain the required binaries.' "$version"; exit 1
	fi
	new_core="$extract/easytier-core"; new_cli="$extract/easytier-cli"
	chmod 755 "$new_core" "$new_cli" || { etp_download_status_write failed extract 72 'Unable to prepare the runtime binaries.' "$version"; exit 1; }
	if ! etp_binary_matches_release "$new_core" "$version" || ! etp_binary_matches_release "$new_cli" "$version"; then
		etp_download_status_write failed validate 78 'Downloaded binaries do not match the Console release.' "$version"; exit 1
	fi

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

etp_download_start() {
	local pid
	etp_prepare_dirs || { etp_json_error state_unavailable; return; }
	if ! mkdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null; then
		pid="$(cat "$ETP_DOWNLOAD_LOCK_DIR/pid" 2>/dev/null)"
		case "$pid" in ''|*[!0-9]*) ;; *) kill -0 "$pid" 2>/dev/null && { etp_json_error download_busy 'An update is already running.'; return; } ;; esac
		rm -f "$ETP_DOWNLOAD_LOCK_DIR/pid"
		rmdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || { etp_json_error download_busy; return; }
		mkdir "$ETP_DOWNLOAD_LOCK_DIR" 2>/dev/null || { etp_json_error download_busy; return; }
	fi
	etp_download_status_write running queued 1 'Runtime update queued.'
	( while [ ! -s "$ETP_DOWNLOAD_LOCK_DIR/pid" ]; do sleep 1; done; exec "$ETP_LIB_DIR/download.sh" run ) </dev/null >/dev/null 2>&1 &
	pid=$!
	printf '%s\n' "$pid" >"$ETP_DOWNLOAD_LOCK_DIR/pid"
	json_init; json_add_boolean ok 1; json_add_int pid "$pid"; json_dump; json_cleanup
}

case "${1:-}" in
	run) etp_download_run ;;
	recover-files) etp_prepare_dirs && etp_recover_update_files ;;
esac
