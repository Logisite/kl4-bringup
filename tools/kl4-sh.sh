#!/bin/bash
# kl4-sh.sh [-r N] [-q PATTERN] [seconds] < script
#
# Run a shell snippet inside the RAM-boot initramfs over the ECM net console
# (192.168.42.2:2323) and print everything the phone sends back.
#
# The net console is a respawn loop of one-shot `nc -l` listeners, so there is
# a short window (~1 s) after every connection where the port is not bound and
# a connect is refused.  A refused/timed-out attempt does NOT mean the snippet
# did not run: the command may have executed with only the reply lost.  So:
#   - snippets sent through this tool must be idempotent (e.g. `touch /tmp/kl4-go`)
#   - -r N retries an empty attempt N times (default 1 = no retry)
#   - -q PATTERN retries until the output contains PATTERN (overrides -r count
#     with the retry limit; this is the "did it actually work" check)
# Retries print progress on stderr; stdout carries only the phone output.
#
# Examples:
#   printf 'touch /tmp/kl4-go; echo GO_SENT\n' | tools/kl4-sh.sh -r 10 -q GO_SENT 10
#   echo 'cat /proc/uptime' | tools/kl4-sh.sh 5
#
# Exits non-zero if the phone is not at the gadget address or every attempt
# produced nothing (or never matched -q).
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
TMPD=$ROOT/tmp
RETRY=1
NEED=""
while [ $# -gt 0 ]; do
	case "$1" in
	-r) RETRY=$2; shift 2 ;;
	-q) NEED=$2; [ "$RETRY" -lt 20 ] && RETRY=20; shift 2 ;;
	-h|--help) sed -n '2,26p' "$0"; exit 0 ;;
	*) break ;;
	esac
done
SECS=${1:-10}
HOST=${KL4_HOST:-192.168.42.2}
PORT=${KL4_PORT:-2323}

if ! lsusb -d 1d6b:0104 >/dev/null 2>&1; then
	echo "no 1d6b:0104 gadget on USB" >&2
	exit 2
fi

mkdir -p "$TMPD"
tmp=$(mktemp "$TMPD/kl4-sh.XXXXXX")
trap 'rm -f "$tmp"' EXIT

script=$(cat)

attempt=0
while :; do
	attempt=$((attempt + 1))
	: >"$tmp"
	timeout $((SECS + 3)) nc -w "$SECS" "$HOST" "$PORT" >"$tmp" 2>/dev/null <<<"$script"
	rc=$?
	if [ -s "$tmp" ]; then
		cat "$tmp"
		if [ -z "$NEED" ] || grep -q -- "$NEED" "$tmp"; then
			exit 0
		fi
		echo "[kl4-sh] attempt $attempt/$RETRY: output did not match '$NEED', retrying" >&2
	elif [ "$attempt" -ge "$RETRY" ]; then
		echo "(no output from $HOST:$PORT after $attempt attempt(s), rc=$rc)" >&2
		exit 3
	else
		echo "[kl4-sh] attempt $attempt/$RETRY: no output (listener respawning?), retrying in 1s" >&2
	fi
	if [ "$attempt" -ge "$RETRY" ]; then
		echo "[kl4-sh] giving up after $attempt attempt(s)" >&2
		exit 3
	fi
	sleep 1
done
