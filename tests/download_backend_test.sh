#!/bin/sh

set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT INT TERM

ETP_STATE_DIR="$TEST_ROOT/state"
ETP_RUN_DIR="$TEST_ROOT/run"
ETP_INSTALL_DIR="$TEST_ROOT/runtime"
ETP_DOWNLOAD_STATUS_FILE="$ETP_RUN_DIR/download-status"
ETP_DOWNLOAD_LOCK_DIR="$ETP_RUN_DIR/download.lock"
ETP_UPDATE_TRANSACTION_FILE="$ETP_STATE_DIR/update-transaction.json"
ETP_FUNCTIONS_LIB=/dev/null
ETP_JSHN_LIB=/dev/null
ETP_LIB_DIR="$PROJECT_ROOT/luci-app-easytier-pro/root/usr/share/easytier-pro"
MOCK_RELEASE_VERSION='v9.8.7'
MOCK_ARCHIVE="$TEST_ROOT/easytier-linux-x86_64-$MOCK_RELEASE_VERSION.zip"
MOCK_GITEE_ARCHIVE=''
MOCK_GITHUB_ARCHIVE=''
MOCK_DOWNLOAD_URL="$TEST_ROOT/download-url"
MOCK_EXTERNAL_METADATA_REQUEST="$TEST_ROOT/external-metadata-request"
MOCK_CONSOLE_SHA256=''
MOCK_CONSOLE_SIZE=''
MOCK_AVAILABLE_KB=1048576
MOCK_CURL_MODE=copy
MOCK_CURL_DELAY=0
MOCK_CURL_STARTED="$TEST_ROOT/curl-started"
MOCK_REAL_UNZIP="$(command -v unzip)"
MOCK_UNZIP_MODE=run
MOCK_UNZIP_DELAY=0
MOCK_UNZIP_STARTED="$TEST_ROOT/unzip-started"
MOCK_REAL_RM="$(command -v rm)"
MOCK_RM_PAUSE_GATE=0
MOCK_GATE_CLEANUP_STARTED="$TEST_ROOT/gate-cleanup-started"
PATH="$PROJECT_ROOT/tests/fixtures/download-bin:$PATH"
export PATH MOCK_ARCHIVE MOCK_GITEE_ARCHIVE MOCK_GITHUB_ARCHIVE
export MOCK_DOWNLOAD_URL MOCK_CURL_MODE MOCK_CURL_DELAY MOCK_CURL_STARTED
export MOCK_REAL_UNZIP MOCK_UNZIP_MODE MOCK_UNZIP_DELAY
export MOCK_UNZIP_STARTED
export MOCK_REAL_RM MOCK_RM_PAUSE_GATE MOCK_GATE_CLEANUP_STARTED
export ETP_STATE_DIR ETP_RUN_DIR ETP_INSTALL_DIR ETP_DOWNLOAD_STATUS_FILE
export ETP_DOWNLOAD_LOCK_DIR ETP_UPDATE_TRANSACTION_FILE ETP_FUNCTIONS_LIB
export ETP_JSHN_LIB ETP_LIB_DIR

. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"
. "$ETP_LIB_DIR/download.sh"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

RUN_DISPATCH_ARGUMENT_FILE="$TEST_ROOT/run-dispatch-argument"
(
	etp_download_run() {
		printf '%s\n' "${1:-}" >"$RUN_DISPATCH_ARGUMENT_FILE"
	}
	etp_download_dispatch run "$TEST_ROOT/run-ready-fifo"
)
[ "$(cat "$RUN_DISPATCH_ARGUMENT_FILE")" = "$TEST_ROOT/run-ready-fifo" ] || \
	fail 'the run entry point did not forward its startup acknowledgement path'

make_release_archive() {
	local archive="$1" source="$2" binary_version="$3" binary_exit="${4:-0}"
	local core_padding="${5:-0}" core_delay="${6:-0}"
	local version_output_padding="${7:-0}"
	local bundle="$source/easytier-linux-x86_64"
	mkdir -p "$bundle"
	{
		printf '%s\n' '#!/bin/sh'
		[ "$core_delay" -le 0 ] || printf 'sleep %s\n' "$core_delay"
		printf '%s\n' "printf 'easytier-core $binary_version\\n'"
		[ "$version_output_padding" -le 0 ] || \
			printf 'awk -v count=%s '\''BEGIN { for (i = 0; i < count; i++) printf "x"; print "" }'\''\n' \
				"$version_output_padding"
		printf '%s\n' "exit $binary_exit"
	} >"$bundle/easytier-core"
	printf '%s\n' '#!/bin/sh' "printf 'easytier-cli $binary_version\\n'" \
		"exit $binary_exit" >"$bundle/easytier-cli"
	if [ "$core_padding" -gt 0 ]; then
		awk -v count="$core_padding" 'BEGIN { for (i = 0; i < count; i++) printf "#"; print "" }' \
			>>"$bundle/easytier-core"
	fi
	python3 - "$archive" "$source" <<'PY'
import pathlib
import sys
import zipfile

archive = pathlib.Path(sys.argv[1])
source = pathlib.Path(sys.argv[2])
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
    for path in source.rglob("*"):
        if path.is_file():
            output.write(path, path.relative_to(source))
PY
}

mkdir -p "$ETP_STATE_DIR" "$ETP_RUN_DIR"

ADOPT_IDENTITY="$(etp_process_identity)"
mkdir "$ETP_DOWNLOAD_LOCK_DIR"
printf '%s\n' "$ADOPT_IDENTITY" >"$ETP_DOWNLOAD_LOCK_DIR/owner"
ln -s "$ADOPT_IDENTITY" "$ETP_DOWNLOAD_START_LOCK"
ADOPTED=0
if etp_download_lock_adopt; then
	ADOPTED=1
fi
rm -f "$ETP_DOWNLOAD_START_LOCK" "$ETP_DOWNLOAD_LOCK_DIR/owner"
rmdir "$ETP_DOWNLOAD_LOCK_DIR"
[ "$ADOPTED" = 1 ] || \
	fail 'managed download ownership could not be adopted while launch lock was held'

make_release_archive "$MOCK_ARCHIVE" "$TEST_ROOT/archive" '9.8.7'

etp_load_config() {
	ETP_INSTALL_DIR="$TEST_ROOT/runtime"
	ETP_ENABLED=0
}

etp_download_status_write() {
	printf '%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "${4:-}" "${5:-}" \
		>"$ETP_DOWNLOAD_STATUS_FILE"
}

etp_console_public_request() {
	[ "$1" = GET ] || return 1
	[ "$2" = '/api/v1/releases/latest' ] || return 1
	ETP_HTTP_STATUS=200
	printf '{"stable":{"version":"%s","artifacts":{"linux-x86_64":{"sha256":"%s","size":"%s"}}}}\n' \
		"$MOCK_RELEASE_VERSION" "$MOCK_CONSOLE_SHA256" "$MOCK_CONSOLE_SIZE" >"$4"
}

jsonfilter() {
	case "$*" in
		*'@.state'*)
			sed -n '1s/|.*//p' "$ETP_DOWNLOAD_STATUS_FILE"
			;;
		*'@.stable.version'*) printf '%s\n' "$MOCK_RELEASE_VERSION" ;;
		*'@.stable.artifacts["linux-x86_64"].sha256'*)
			[ -n "$MOCK_CONSOLE_SHA256" ] || return 1
			printf '%s\n' "$MOCK_CONSOLE_SHA256"
			;;
		*'@.stable.artifacts["linux-x86_64"].size'*)
			[ -n "$MOCK_CONSOLE_SIZE" ] || return 1
			printf '%s\n' "$MOCK_CONSOLE_SIZE"
			;;
		*) return 1 ;;
	esac
}

etp_http_request() {
	: >"$MOCK_EXTERNAL_METADATA_REQUEST"
	return 1
}

df() {
	printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' \
		"testfs 1048576 0 $MOCK_AVAILABLE_KB 0% /"
}

etp_sync_state() {
	:
}

json_init() {
	MOCK_JSON_OK=''
	MOCK_JSON_STATE=''
	MOCK_JSON_PHASE=''
	MOCK_JSON_PERCENT=0
	MOCK_JSON_MESSAGE=''
}
json_add_boolean() {
	[ "$1" != ok ] || MOCK_JSON_OK="$2"
}
json_add_int() {
	[ "$1" != percent ] || MOCK_JSON_PERCENT="$2"
}
json_add_string() {
	case "$1" in
		state) MOCK_JSON_STATE="$2" ;;
		phase) MOCK_JSON_PHASE="$2" ;;
		message) MOCK_JSON_MESSAGE="$2" ;;
	esac
}
json_dump() {
	if [ -n "$MOCK_JSON_STATE" ]; then
		printf '%s|%s|%s|%s\n' "$MOCK_JSON_STATE" "$MOCK_JSON_PHASE" \
			"$MOCK_JSON_PERCENT" "$MOCK_JSON_MESSAGE"
	else
		printf 'ok=%s\n' "$MOCK_JSON_OK"
	fi
}
json_cleanup() { :; }

etp_write_update_transaction() {
	printf '{}\n' >"$ETP_UPDATE_TRANSACTION_FILE"
}

if ! (etp_download_run); then
	fail 'a Console-selected release without external SHA-256 metadata was rejected'
fi
[ ! -e "$MOCK_EXTERNAL_METADATA_REQUEST" ] || \
	fail 'downloader queried external release metadata after Console selected the version'
[ "$(cat "$MOCK_DOWNLOAD_URL")" = \
	"https://gitee.com/EasyTier/EasyTier/releases/download/$MOCK_RELEASE_VERSION/easytier-linux-x86_64-$MOCK_RELEASE_VERSION.zip" ] || \
	fail 'downloader did not use the Console-selected exact release tag'
[ -x "$ETP_INSTALL_DIR/easytier-core" ] || fail 'EasyTier core was not installed'
[ -x "$ETP_INSTALL_DIR/easytier-cli" ] || fail 'EasyTier CLI was not installed'
[ "$("$ETP_INSTALL_DIR/easytier-core" --version)" = 'easytier-core 9.8.7' ] || \
	fail 'installed EasyTier core is not the Console-selected version'
case "$(cat "$ETP_DOWNLOAD_STATUS_FILE")" in
	completed'|'done'|'100'|'*) ;;
	*) fail 'successful download did not publish a completed status' ;;
esac

VALID_ARCHIVE="$MOCK_ARCHIVE"
CORRUPT_GITEE_ARCHIVE="$TEST_ROOT/corrupt-gitee.zip"
printf 'not a zip archive\n' >"$CORRUPT_GITEE_ARCHIVE"
MOCK_GITEE_ARCHIVE="$CORRUPT_GITEE_ARCHIVE"
MOCK_GITHUB_ARCHIVE="$VALID_ARCHIVE"
rm -f "$MOCK_DOWNLOAD_URL"
if ! (etp_download_run); then
	fail 'a corrupt Gitee response did not fall back to a valid GitHub release'
fi
[ "$(sed -n '1p' "$MOCK_DOWNLOAD_URL")" = \
	"https://gitee.com/EasyTier/EasyTier/releases/download/$MOCK_RELEASE_VERSION/easytier-linux-x86_64-$MOCK_RELEASE_VERSION.zip" ] || \
	fail 'candidate validation did not try Gitee first'
[ "$(sed -n '2p' "$MOCK_DOWNLOAD_URL")" = \
	"https://github.com/EasyTier/EasyTier/releases/download/$MOCK_RELEASE_VERSION/easytier-linux-x86_64-$MOCK_RELEASE_VERSION.zip" ] || \
	fail 'candidate validation did not fall back to GitHub'
MOCK_GITEE_ARCHIVE=''
MOCK_GITHUB_ARCHIVE=''

DUPLICATE_MEMBER_ARCHIVE="$TEST_ROOT/duplicate-member.zip"
python3 - "$DUPLICATE_MEMBER_ARCHIVE" "$TEST_ROOT/archive" <<'PY'
import pathlib
import sys
import warnings
import zipfile

archive = pathlib.Path(sys.argv[1])
source = pathlib.Path(sys.argv[2])
core = source / "easytier-linux-x86_64" / "easytier-core"
with warnings.catch_warnings():
    warnings.simplefilter("ignore", UserWarning)
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
        for path in source.rglob("*"):
            if path.is_file():
                output.write(path, path.relative_to(source))
        output.writestr(str(core.relative_to(source)), core.read_bytes())
PY
MOCK_ARCHIVE="$DUPLICATE_MEMBER_ARCHIVE"
if (etp_download_run); then
	fail 'downloader accepted an archive with a duplicate runtime member'
fi
MOCK_ARCHIVE="$VALID_ARCHIVE"

EXPANDING_ARCHIVE="$TEST_ROOT/expanding.zip"
make_release_archive "$EXPANDING_ARCHIVE" "$TEST_ROOT/expanding" '9.8.7' 0 8192
MOCK_ARCHIVE="$EXPANDING_ARCHIVE"
ETP_DOWNLOAD_MAX_BINARY_KB=4
INSTALLED_CORE_SHA256="$(sha256sum "$ETP_INSTALL_DIR/easytier-core")"
INSTALLED_CORE_SHA256="${INSTALLED_CORE_SHA256%% *}"
if (etp_download_run); then
	fail 'downloader accepted an archive whose binary exceeded the extraction limit'
fi
CURRENT_CORE_SHA256="$(sha256sum "$ETP_INSTALL_DIR/easytier-core")"
CURRENT_CORE_SHA256="${CURRENT_CORE_SHA256%% *}"
[ "$CURRENT_CORE_SHA256" = "$INSTALLED_CORE_SHA256" ] || \
	fail 'bounded extraction replaced the previously installed runtime'
ETP_DOWNLOAD_MAX_BINARY_KB=131072
MOCK_ARCHIVE="$VALID_ARCHIVE"

MOCK_UNZIP_MODE=delay
MOCK_UNZIP_DELAY=2
ETP_DOWNLOAD_EXTRACT_TIMEOUT=1
EXTRACT_TEST_STARTED="$(date +%s)"
if (etp_download_run); then
	fail 'downloader accepted extraction that exceeded the worker timeout'
fi
EXTRACT_TEST_ELAPSED=$(( $(date +%s) - EXTRACT_TEST_STARTED ))
[ "$EXTRACT_TEST_ELAPSED" -lt 5 ] || fail 'extraction timeout did not bound both mirror attempts'
MOCK_UNZIP_MODE=run
MOCK_UNZIP_DELAY=0
ETP_DOWNLOAD_EXTRACT_TIMEOUT=120

STALE_STAGE="$ETP_INSTALL_DIR/.easytier-pro-update.4242"
STALE_CORE_BACKUP="$ETP_INSTALL_DIR/.easytier-core.previous.4242"
STALE_CLI_BACKUP="$ETP_INSTALL_DIR/.easytier-cli.previous.4242"
mkdir -p "$STALE_STAGE"
printf 'partial archive\n' >"$STALE_STAGE/archive.zip"
cp "$ETP_INSTALL_DIR/easytier-core" "$STALE_CORE_BACKUP"
cp "$ETP_INSTALL_DIR/easytier-cli" "$STALE_CLI_BACKUP"
if ! (etp_download_run); then
	fail 'orphan cleanup prevented the next runtime update'
fi
[ ! -e "$STALE_STAGE" ] || fail 'an interrupted staging directory was not removed'
[ ! -e "$STALE_CORE_BACKUP" ] || fail 'an orphan core backup was not removed'
[ ! -e "$STALE_CLI_BACKUP" ] || fail 'an orphan CLI backup was not removed'

SLOW_VERSION_ARCHIVE="$TEST_ROOT/slow-version.zip"
make_release_archive "$SLOW_VERSION_ARCHIVE" "$TEST_ROOT/slow-version" '9.8.7' 0 0 2
MOCK_ARCHIVE="$SLOW_VERSION_ARCHIVE"
ETP_DOWNLOAD_VERSION_TIMEOUT=1
VERSION_TEST_STARTED="$(date +%s)"
if (etp_download_run); then
	fail 'downloader accepted a binary whose version probe timed out'
fi
VERSION_TEST_ELAPSED=$(( $(date +%s) - VERSION_TEST_STARTED ))
[ "$VERSION_TEST_ELAPSED" -lt 4 ] || fail 'version probe timeout did not bound both mirror attempts'
ETP_DOWNLOAD_VERSION_TIMEOUT=15
MOCK_ARCHIVE="$VALID_ARCHIVE"

LARGE_VERSION_OUTPUT_ARCHIVE="$TEST_ROOT/large-version-output.zip"
make_release_archive "$LARGE_VERSION_OUTPUT_ARCHIVE" \
	"$TEST_ROOT/large-version-output" '9.8.7' 0 0 0 4096
MOCK_ARCHIVE="$LARGE_VERSION_OUTPUT_ARCHIVE"
ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB=1
if (etp_download_run); then
	fail 'downloader accepted a version probe with excessive output'
fi
ETP_DOWNLOAD_MAX_VERSION_OUTPUT_KB=64
MOCK_ARCHIVE="$VALID_ARCHIVE"

MOCK_CURL_MODE=delay
MOCK_CURL_DELAY=2
ETP_DOWNLOAD_TRANSFER_TIMEOUT=1
TRANSFER_TEST_STARTED="$(date +%s)"
if (etp_download_run); then
	fail 'downloader accepted a transfer that exceeded the worker timeout'
fi
TRANSFER_TEST_ELAPSED=$(( $(date +%s) - TRANSFER_TEST_STARTED ))
[ "$TRANSFER_TEST_ELAPSED" -lt 5 ] || fail 'transfer timeout did not bound both mirror attempts'
MOCK_CURL_MODE=copy
MOCK_CURL_DELAY=0
ETP_DOWNLOAD_TRANSFER_TIMEOUT=930

MOCK_START_WORKER_LOG="$TEST_ROOT/start-worker-log"
MOCK_START_WORKER_READY="$TEST_ROOT/start-worker-ready"
export MOCK_START_WORKER_LOG MOCK_START_WORKER_READY
REAL_ETP_LIB_DIR="$ETP_LIB_DIR"
ETP_LIB_DIR="$PROJECT_ROOT/tests/fixtures/download-start-lib"
etp_download_start >"$TEST_ROOT/start-result"
START_WAIT_ATTEMPT=0
while [ ! -e "$MOCK_START_WORKER_READY" ] && [ "$START_WAIT_ATTEMPT" -lt 50 ]; do
	sleep 0.1
	START_WAIT_ATTEMPT=$((START_WAIT_ATTEMPT + 1))
done
[ -e "$MOCK_START_WORKER_READY" ] || fail 'download_start did not launch its worker'
START_WORKER_PID="$(sed -n '1p' "$MOCK_START_WORKER_LOG")"
START_WORKER_IDENTITY="$(etp_process_identity "$START_WORKER_PID")" || \
	fail 'download_start worker identity was unavailable'
START_LOCK_OWNER="$(cat "$ETP_DOWNLOAD_LOCK_DIR/owner" 2>/dev/null)" || START_LOCK_OWNER=''
[ "$START_LOCK_OWNER" = "$START_WORKER_IDENTITY" ] || \
	fail 'download_start did not assign lock ownership to the worker identity'
etp_download_start >"$TEST_ROOT/second-start-result"
sleep 0.2
[ "$(wc -l <"$MOCK_START_WORKER_LOG")" -eq 1 ] || \
	fail 'download_start launched a second worker while one was active'
kill "$START_WORKER_PID" 2>/dev/null || true
START_STOP_ATTEMPT=0
while etp_process_identity_alive "$START_WORKER_IDENTITY" && [ "$START_STOP_ATTEMPT" -lt 20 ]; do
	sleep 0.1
	START_STOP_ATTEMPT=$((START_STOP_ATTEMPT + 1))
done
etp_process_identity_alive "$START_WORKER_IDENTITY" && kill -9 "$START_WORKER_PID" 2>/dev/null || true
wait "$START_WORKER_PID" 2>/dev/null || true
ETP_LIB_DIR="$REAL_ETP_LIB_DIR"
etp_download_lock_claim || fail 'stale download_start ownership could not be reclaimed'
etp_download_lock_release || fail 'reclaimed download_start ownership could not be released'

MOCK_START_EXIT_AFTER_GO=1
export MOCK_START_EXIT_AFTER_GO
ETP_DOWNLOAD_HANDSHAKE_TIMEOUT=1
ETP_LIB_DIR="$PROJECT_ROOT/tests/fixtures/download-start-lib"
etp_download_start >"$TEST_ROOT/no-start-ack-result"
NO_START_ACK_ACCEPTED=0
[ "$(cat "$TEST_ROOT/no-start-ack-result")" != 'ok=1' ] || NO_START_ACK_ACCEPTED=1
sleep 0.1
ETP_LIB_DIR="$REAL_ETP_LIB_DIR"
etp_download_lock_claim || fail 'unacknowledged worker ownership could not be reclaimed'
etp_download_lock_release || fail 'unacknowledged worker cleanup left the lock held'
[ "$NO_START_ACK_ACCEPTED" = 0 ] || \
	fail 'download_start succeeded without worker startup acknowledgement'
MOCK_START_EXIT_AFTER_GO=0
ETP_DOWNLOAD_HANDSHAKE_TIMEOUT=5

mkdir "$ETP_DOWNLOAD_LOCK_DIR"
: >"$ETP_DOWNLOAD_LOCK_DIR/.owner.partial"
etp_download_lock_claim || fail 'an interrupted owner write made the download lock permanent'
etp_download_lock_release || fail 'owner-write recovery left the download lock held'

MOCK_LAUNCHER_STOP_MARKER="$TEST_ROOT/launcher-stop-marker"
export MOCK_LAUNCHER_STOP_MARKER
ETP_DOWNLOAD_LAUNCH_TIMEOUT=1
export ETP_DOWNLOAD_LAUNCH_TIMEOUT
"$PROJECT_ROOT/tests/fixtures/download-launcher" >"$TEST_ROOT/interrupted-launch-result" &
INTERRUPTED_LAUNCHER_PID=$!
LAUNCH_WAIT_ATTEMPT=0
while [ ! -e "$MOCK_LAUNCHER_STOP_MARKER" ] && [ "$LAUNCH_WAIT_ATTEMPT" -lt 50 ]; do
	sleep 0.1
	LAUNCH_WAIT_ATTEMPT=$((LAUNCH_WAIT_ATTEMPT + 1))
done
[ -e "$MOCK_LAUNCHER_STOP_MARKER" ] || {
	kill -9 "$INTERRUPTED_LAUNCHER_PID" 2>/dev/null || true
	wait "$INTERRUPTED_LAUNCHER_PID" 2>/dev/null || true
	fail 'download launcher did not reach the post-owner interruption point'
}
INTERRUPTED_WORKER_IDENTITY="$(cat "$ETP_DOWNLOAD_LOCK_DIR/owner")"
INTERRUPTED_WORKER_PID="${INTERRUPTED_WORKER_IDENTITY%%:*}"
kill -9 "$INTERRUPTED_LAUNCHER_PID"
wait "$INTERRUPTED_LAUNCHER_PID" 2>/dev/null || true
sleep 3
INTERRUPTED_LAUNCH_STUCK=0
if ! etp_download_lock_claim; then
	INTERRUPTED_LAUNCH_STUCK=1
	kill -9 "$INTERRUPTED_WORKER_PID" 2>/dev/null || true
	sleep 0.1
	etp_download_lock_claim || fail 'interrupted launcher cleanup could not reclaim the lock'
fi
etp_download_lock_release || fail 'interrupted launcher cleanup left the lock held'
[ "$INTERRUPTED_LAUNCH_STUCK" = 0 ] || \
	fail 'launcher SIGKILL before worker release left a permanent busy lock'
ETP_DOWNLOAD_LAUNCH_TIMEOUT=30

rm -f "$MOCK_LAUNCHER_STOP_MARKER"
MOCK_LAUNCHER_STATUS_DELAY=3
export MOCK_LAUNCHER_STATUS_DELAY
ETP_DOWNLOAD_LAUNCH_TIMEOUT=1
ETP_DOWNLOAD_HANDSHAKE_TIMEOUT=1
export ETP_DOWNLOAD_HANDSHAKE_TIMEOUT
"$PROJECT_ROOT/tests/fixtures/download-launcher" >"$TEST_ROOT/dead-launch-result"
DEAD_LAUNCH_ACCEPTED=0
[ "$(cat "$TEST_ROOT/dead-launch-result")" != 'ok=1' ] || DEAD_LAUNCH_ACCEPTED=1
DEAD_LAUNCH_LOCK_CLEARED=1
if [ -e "$ETP_DOWNLOAD_LOCK_DIR" ]; then
	DEAD_LAUNCH_LOCK_CLEARED=0
	etp_download_lock_claim || fail 'dead launch supervisor ownership could not be reclaimed'
	etp_download_lock_release || fail 'dead launch supervisor cleanup left the lock held'
fi
[ "$DEAD_LAUNCH_ACCEPTED" = 0 ] || \
	fail 'download_start succeeded after its launch supervisor had died'
[ "$DEAD_LAUNCH_LOCK_CLEARED" = 1 ] || \
	fail 'failed startup acknowledgement left stale worker ownership'
MOCK_LAUNCHER_STATUS_DELAY=0
ETP_DOWNLOAD_LAUNCH_TIMEOUT=30
ETP_DOWNLOAD_HANDSHAKE_TIMEOUT=5

UNWATCHED_DOWNLOAD="$TEST_ROOT/unwatched-download.zip"
UNWATCHED_TEST_URL="https://gitee.com/EasyTier/EasyTier/releases/download/$MOCK_RELEASE_VERSION/unwatched.zip"
rm -f "$MOCK_CURL_STARTED" "$MOCK_GATE_CLEANUP_STARTED" "$ETP_DOWNLOAD_CHILD_FILE"
MOCK_CURL_MODE=block
MOCK_RM_PAUSE_GATE=1
ETP_DOWNLOAD_TRANSFER_TIMEOUT=1 \
	"$PROJECT_ROOT/tests/fixtures/download-worker" download \
		"$UNWATCHED_DOWNLOAD" "$UNWATCHED_TEST_URL" &
UNWATCHED_WORKER_PID=$!
UNWATCHED_WAIT_ATTEMPT=0
while [ ! -e "$MOCK_GATE_CLEANUP_STARTED" ] && [ "$UNWATCHED_WAIT_ATTEMPT" -lt 50 ]; do
	sleep 0.1
	UNWATCHED_WAIT_ATTEMPT=$((UNWATCHED_WAIT_ATTEMPT + 1))
done
[ -e "$MOCK_GATE_CLEANUP_STARTED" ] || {
	kill -9 "$UNWATCHED_WORKER_PID" 2>/dev/null || true
	wait "$UNWATCHED_WORKER_PID" 2>/dev/null || true
	fail 'download child did not reach the pre-watchdog interruption point'
}
UNWATCHED_RECORD="$(cat "$ETP_DOWNLOAD_CHILD_FILE")"
UNWATCHED_CHILD_IDENTITY="${UNWATCHED_RECORD#* }"
kill -9 "$UNWATCHED_WORKER_PID"
wait "$UNWATCHED_WORKER_PID" 2>/dev/null || true
MOCK_RM_PAUSE_GATE=0
sleep 3
UNWATCHED_CHILD_ALIVE=0
etp_process_identity_alive "$UNWATCHED_CHILD_IDENTITY" && UNWATCHED_CHILD_ALIVE=1
MOCK_CURL_MODE=copy
etp_download_lock_claim || fail 'pre-watchdog interruption could not be cleaned for the test'
etp_download_lock_release || fail 'pre-watchdog cleanup left the download lock held'
[ "$UNWATCHED_CHILD_ALIVE" = 0 ] || \
	fail 'worker SIGKILL before watchdog creation left the transfer running'
ETP_DOWNLOAD_TRANSFER_TIMEOUT=930

CRASHED_DOWNLOAD="$TEST_ROOT/crashed-download.zip"
RECOVERED_DOWNLOAD="$TEST_ROOT/recovered-download.zip"
CRASH_TEST_URL="https://gitee.com/EasyTier/EasyTier/releases/download/$MOCK_RELEASE_VERSION/test.zip"
rm -f "$MOCK_CURL_STARTED" "$ETP_DOWNLOAD_CHILD_FILE"
MOCK_CURL_MODE=block
ETP_DOWNLOAD_TRANSFER_TIMEOUT=30 \
	"$PROJECT_ROOT/tests/fixtures/download-worker" download \
		"$CRASHED_DOWNLOAD" "$CRASH_TEST_URL" &
CRASHED_WORKER_PID=$!
CRASH_WAIT_ATTEMPT=0
while [ ! -e "$MOCK_CURL_STARTED" ] && [ "$CRASH_WAIT_ATTEMPT" -lt 50 ]; do
	sleep 0.1
	CRASH_WAIT_ATTEMPT=$((CRASH_WAIT_ATTEMPT + 1))
done
[ -e "$MOCK_CURL_STARTED" ] || {
	wait "$CRASHED_WORKER_PID" 2>/dev/null || true
	fail 'download worker did not reach the active transfer state'
}
[ -s "$ETP_DOWNLOAD_LOCK_DIR/owner" ] || fail 'download worker did not publish lock ownership'
[ -s "$ETP_DOWNLOAD_CHILD_FILE" ] || fail 'download worker did not publish child ownership'
etp_download_status_write running download 50 'Downloading the runtime.' "$MOCK_RELEASE_VERSION"
case "$(etp_download_status)" in
	running'|'*) ;;
	*) fail 'an active download worker was not reported as running' ;;
esac
ACTIVE_DOWNLOAD_OWNER="$(cat "$ETP_DOWNLOAD_LOCK_DIR/owner")"
ACTIVE_DOWNLOAD_CHILD="$(cat "$ETP_DOWNLOAD_CHILD_FILE")"
if (etp_download_run); then
	fail 'a direct download run ignored an active worker owner'
fi
[ "$(cat "$ETP_DOWNLOAD_LOCK_DIR/owner")" = "$ACTIVE_DOWNLOAD_OWNER" ] || \
	fail 'a direct download run replaced the active worker owner'
[ "$(cat "$ETP_DOWNLOAD_CHILD_FILE")" = "$ACTIVE_DOWNLOAD_CHILD" ] || \
	fail 'a direct download run disturbed the active transfer child'
kill -9 "$CRASHED_WORKER_PID"
wait "$CRASHED_WORKER_PID" 2>/dev/null || true
INTERRUPTED_STATUS_RECOVERED=0
case "$(etp_download_status)" in
	failed'|'interrupted'|'*) INTERRUPTED_STATUS_RECOVERED=1 ;;
esac
MOCK_CURL_MODE=copy
RECOVERY_TEST_STARTED="$(date +%s)"
ETP_DOWNLOAD_TRANSFER_TIMEOUT=30 \
	"$PROJECT_ROOT/tests/fixtures/download-worker" download \
		"$RECOVERED_DOWNLOAD" "$CRASH_TEST_URL" || \
	fail 'a new worker could not recover a SIGKILLed download worker'
RECOVERY_TEST_ELAPSED=$(( $(date +%s) - RECOVERY_TEST_STARTED ))
[ "$RECOVERY_TEST_ELAPSED" -lt 8 ] || fail 'stale download child recovery was not prompt'
[ -s "$RECOVERED_DOWNLOAD" ] || fail 'recovered download worker produced no archive'
[ ! -e "$ETP_DOWNLOAD_CHILD_FILE" ] || fail 'recovered worker left stale child ownership'
[ ! -e "$ETP_DOWNLOAD_LOCK_DIR" ] || fail 'recovered worker left stale download ownership'
[ "$INTERRUPTED_STATUS_RECOVERED" = 1 ] || \
	fail 'a SIGKILLed download worker left the public status running forever'
ETP_DOWNLOAD_TRANSFER_TIMEOUT=930

CRASHED_EXTRACT="$TEST_ROOT/crashed-core"
RECOVERED_EXTRACT="$TEST_ROOT/recovered-core"
rm -f "$MOCK_UNZIP_STARTED" "$ETP_DOWNLOAD_CHILD_FILE"
MOCK_UNZIP_MODE=block
ETP_DOWNLOAD_EXTRACT_TIMEOUT=30 \
	"$PROJECT_ROOT/tests/fixtures/download-worker" extract "$VALID_ARCHIVE" \
		'easytier-linux-x86_64/easytier-core' "$CRASHED_EXTRACT" "$ETP_INSTALL_DIR" &
CRASHED_EXTRACT_WORKER_PID=$!
EXTRACT_CRASH_WAIT_ATTEMPT=0
while [ ! -e "$MOCK_UNZIP_STARTED" ] && [ "$EXTRACT_CRASH_WAIT_ATTEMPT" -lt 50 ]; do
	sleep 0.1
	EXTRACT_CRASH_WAIT_ATTEMPT=$((EXTRACT_CRASH_WAIT_ATTEMPT + 1))
done
[ -e "$MOCK_UNZIP_STARTED" ] || {
	wait "$CRASHED_EXTRACT_WORKER_PID" 2>/dev/null || true
	fail 'download worker did not reach the active extraction state'
}
[ -s "$ETP_DOWNLOAD_CHILD_FILE" ] || fail 'extraction worker did not publish child ownership'
kill -9 "$CRASHED_EXTRACT_WORKER_PID"
wait "$CRASHED_EXTRACT_WORKER_PID" 2>/dev/null || true
MOCK_UNZIP_MODE=run
ETP_DOWNLOAD_EXTRACT_TIMEOUT=30 \
	"$PROJECT_ROOT/tests/fixtures/download-worker" extract "$VALID_ARCHIVE" \
		'easytier-linux-x86_64/easytier-core' "$RECOVERED_EXTRACT" "$ETP_INSTALL_DIR" || \
	fail 'a new worker could not recover a SIGKILLed extraction worker'
[ -s "$RECOVERED_EXTRACT" ] || fail 'recovered extraction worker produced no binary'
[ ! -e "$ETP_DOWNLOAD_CHILD_FILE" ] || fail 'recovered extraction left stale child ownership'
[ ! -e "$ETP_DOWNLOAD_LOCK_DIR" ] || fail 'recovered extraction left stale download ownership'
ETP_DOWNLOAD_EXTRACT_TIMEOUT=120

VALID_ARCHIVE_SHA256="$(sha256sum "$MOCK_ARCHIVE")"
VALID_ARCHIVE_SHA256="${VALID_ARCHIVE_SHA256%% *}"
VALID_ARCHIVE_SIZE="$(wc -c <"$MOCK_ARCHIVE")"
MOCK_CONSOLE_SHA256="$VALID_ARCHIVE_SHA256"
MOCK_CONSOLE_SIZE="$VALID_ARCHIVE_SIZE"
if ! (etp_download_run); then
	fail 'a release with valid Console artifact metadata was rejected'
fi

MOCK_CONSOLE_SHA256='0000000000000000000000000000000000000000000000000000000000000000'
if (etp_download_run); then
	fail 'downloader accepted an archive that failed the Console SHA-256 check'
fi
[ "$("$ETP_INSTALL_DIR/easytier-core" --version)" = 'easytier-core 9.8.7' ] || \
	fail 'checksum rejection replaced the previously installed runtime'

MOCK_CONSOLE_SHA256='not-a-sha256'
rm -f "$MOCK_DOWNLOAD_URL"
if (etp_download_run); then
	fail 'downloader accepted malformed Console checksum metadata'
fi
[ ! -e "$MOCK_DOWNLOAD_URL" ] || \
	fail 'downloader contacted a mirror with malformed Console metadata'

MOCK_CONSOLE_SHA256="$VALID_ARCHIVE_SHA256"
MOCK_CONSOLE_SIZE=$((VALID_ARCHIVE_SIZE + 1))
if (etp_download_run); then
	fail 'downloader accepted an archive with the wrong Console-declared size'
fi
[ "$("$ETP_INSTALL_DIR/easytier-core" --version)" = 'easytier-core 9.8.7' ] || \
	fail 'size rejection replaced the previously installed runtime'
MOCK_CONSOLE_SHA256=''
MOCK_CONSOLE_SIZE=''

MOCK_AVAILABLE_KB=1024
rm -f "$MOCK_DOWNLOAD_URL"
if (etp_download_run); then
	fail 'downloader started with too little free space'
fi
[ ! -e "$MOCK_DOWNLOAD_URL" ] || \
	fail 'downloader contacted a mirror before rejecting insufficient space'
MOCK_AVAILABLE_KB=1048576

EXIT_FAILURE_ARCHIVE="$TEST_ROOT/easytier-linux-x86_64-exit-failure.zip"
make_release_archive "$EXIT_FAILURE_ARCHIVE" "$TEST_ROOT/exit-failure" '9.8.7' 7
MOCK_ARCHIVE="$EXIT_FAILURE_ARCHIVE"
if (etp_download_run); then
	fail 'downloader accepted version probes that exited unsuccessfully'
fi
[ "$("$ETP_INSTALL_DIR/easytier-core" --version)" = 'easytier-core 9.8.7' ] || \
	fail 'failed version probe replaced the previously installed runtime'

MISMATCH_ARCHIVE="$TEST_ROOT/easytier-linux-x86_64-mismatched.zip"
make_release_archive "$MISMATCH_ARCHIVE" "$TEST_ROOT/mismatch" '9.8.6-wrong'
MOCK_ARCHIVE="$MISMATCH_ARCHIVE"
if (etp_download_run); then
	fail 'downloader installed binaries that do not match the Console-selected version'
fi
[ "$("$ETP_INSTALL_DIR/easytier-core" --version)" = 'easytier-core 9.8.7' ] || \
	fail 'rejected release replaced the previously installed runtime'

MOCK_RELEASE_VERSION=''
rm -f "$MOCK_DOWNLOAD_URL" "$MOCK_EXTERNAL_METADATA_REQUEST"
if (etp_download_run); then
	fail 'downloader accepted an empty Console stable-release channel'
fi
[ ! -e "$MOCK_DOWNLOAD_URL" ] || \
	fail 'downloader contacted a release mirror without a Console-selected version'
[ ! -e "$MOCK_EXTERNAL_METADATA_REQUEST" ] || \
	fail 'downloader contacted external metadata without a Console-selected version'

MOCK_RELEASE_VERSION='v9.8.7/../../payload'
rm -f "$MOCK_DOWNLOAD_URL"
if (etp_download_run); then
	fail 'downloader accepted a Console version containing path separators'
fi
[ ! -e "$MOCK_DOWNLOAD_URL" ] || \
	fail 'downloader contacted a mirror before rejecting an unsafe Console version'

printf 'download backend tests passed\n'
