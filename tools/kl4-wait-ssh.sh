#!/bin/bash
# kl4-wait-ssh.sh [host] [timeout_seconds]
# Poll ssh until the phone answers, printing a progress line every try
# (instead of sitting silent in a wait loop). Exit 0 when ssh works.
set -u
HOST="${1:-192.168.42.2}"
TIMEOUT="${2:-300}"
INTERVAL="${3:-2}"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
	-o BatchMode=yes -o ConnectTimeout=5
	-o KexAlgorithms=curve25519-sha256
	-i "$HOME/.ssh/id_ed25519")
deadline=$(( $(date +%s) + TIMEOUT ))
try=0
while :; do
	try=$((try + 1))
	now=$(date +%H:%M:%S)
	if timeout 10 ssh "${SSH_OPTS[@]}" "root@$HOST" true 2>/dev/null; then
		echo "[$now] try=$try SSH_UP host=$HOST"
		exit 0
	fi
	elapsed=$(( $(date +%s) + TIMEOUT - deadline ))
	ping -c1 -W1 "$HOST" >/dev/null 2>&1 && net=ping_ok || net=ping_fail
	echo "[$now] try=$try waiting host=$HOST net=$net elapsed=${elapsed}s"
	if [ "$(date +%s)" -ge "$deadline" ]; then
		echo "[$now] TIMEOUT after ${TIMEOUT}s host=$HOST"
		exit 1
	fi
	sleep "$INTERVAL"
done
