#!/bin/sh

case "${1:-}" in
	launch-worker)
		gate="$2"
		ready="$3"
		exec 7<"$gate"
		printf 'ready\n' >"$ready"
		IFS= read -r signal <&7 || exit 1
		[ "$signal" = go ] || exit 1
		[ "${MOCK_START_EXIT_AFTER_GO:-0}" != 1 ] || exit 0
		printf 'started\n' >"$ready"
		printf '%s\n' "$$" >>"$MOCK_START_WORKER_LOG"
		: >"$MOCK_START_WORKER_READY"
		trap 'exit 0' INT TERM
		while :; do sleep 1; done
		;;
esac
