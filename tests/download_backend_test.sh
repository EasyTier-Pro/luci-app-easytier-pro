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
MOCK_DOWNLOAD_URL="$TEST_ROOT/download-url"
MOCK_EXTERNAL_METADATA_REQUEST="$TEST_ROOT/external-metadata-request"
MOCK_CONSOLE_SHA256=''
MOCK_CONSOLE_SIZE=''
MOCK_AVAILABLE_KB=1048576

. "$ETP_LIB_DIR/common.sh"
. "$ETP_LIB_DIR/console.sh"
. "$ETP_LIB_DIR/download.sh"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

make_release_archive() {
	local archive="$1" source="$2" binary_version="$3" binary_exit="${4:-0}"
	local bundle="$source/easytier-linux-x86_64-$MOCK_RELEASE_VERSION"
	mkdir -p "$bundle"
	printf '%s\n' '#!/bin/sh' "printf 'easytier-core $binary_version\\n'" \
		"exit $binary_exit" >"$bundle/easytier-core"
	printf '%s\n' '#!/bin/sh' "printf 'easytier-cli $binary_version\\n'" \
		"exit $binary_exit" >"$bundle/easytier-cli"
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

curl() {
	local output='' url=''
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--output) output="$2"; shift 2 ;;
			https://*) url="$1"; shift ;;
			*) shift ;;
		esac
	done
	[ -n "$output" ] && [ -n "$url" ] || return 1
	printf '%s\n' "$url" >"$MOCK_DOWNLOAD_URL"
	cp "$MOCK_ARCHIVE" "$output"
}

df() {
	printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' \
		"testfs 1048576 0 $MOCK_AVAILABLE_KB 0% /"
}

etp_sync_state() {
	:
}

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

printf 'download backend tests passed\n'
