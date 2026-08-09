#!/bin/sh

case "${1:-}" in
	launch-worker)
		gate="$2"
		ready="$3"
		exec 7<"$gate"
		printf 'ready\n' >"$ready"
		IFS= read -r signal <&7 || exit 1
		[ "$signal" = go ] || exit 1
		printf '%s\n' "$$" >>"$MOCK_START_WORKER_LOG"
		: >"$MOCK_START_WORKER_READY"
		trap 'exit 0' INT TERM
		while :; do sleep 1; done
		;;
esac
