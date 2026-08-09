#!/bin/sh

printf '%s\n' "$$" >>"$MOCK_START_WORKER_LOG"
: >"$MOCK_START_WORKER_READY"
trap 'exit 0' INT TERM
while :; do sleep 1; done
