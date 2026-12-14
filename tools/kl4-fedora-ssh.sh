#!/bin/bash
# kl4-fedora-ssh.sh - after Fedora has booted on the phone, install this
# host's SSH key and start sshd, so the rest of the work can be done over a
# clean SSH channel instead of the mangled ACM console.
#
# Why the console is painful:
#   /dev/ttyACM0 is a real tty.  If its ECHO is on, the phone's own output is
#   echoed back to it as INPUT - bash then tries to execute fragments of its
#   own escape sequences ("-bash: :s^[[?2004l: substitution failed").  Long
#   lines also interleave with readline redraws.  So: host echo off, CR line
#   endings, one short command at a time, and Ctrl-C first to abort any
#   half-eaten line.
#
# What it does (idempotent - rerun any time):
#   1. stty -echo on the host side of /dev/ttyACM0, send Ctrl-C + CR;
#   2. serve ~/.ssh/*.pub over HTTP on 192.168.42.1:8001 (the phone's usb0
#      gateway) so the key can be fetched with one SHORT command;
#   3. on the phone console: mkdir /root/.ssh, curl the key into
#      authorized_keys, chmod, start sshd;
#   4. wait for port 22 and prove the key login works.
#
# Usage: tools/kl4-fedora-ssh.sh [--ssh-port 22] [--http-port 8001]
# Exit: 0 ssh works, 2 setup error, 4 sshd/key did not come up.

set -u -o pipefail
TTY=${KL4_TTY:-/dev/ttyACM0}
HTTP_PORT=8001
SSH_PORT=22
HOST_IP=192.168.42.1
PHONE_IP=192.168.42.2
KEY=${KL4_SSH_KEY:-$HOME/.ssh/id_ed25519}

while [ $# -gt 0 ]; do
	case "$1" in
		--ssh-port) SSH_PORT=$2; shift 2 ;;
		--http-port) HTTP_PORT=$2; shift 2 ;;
		-h|--help) sed -n '2,28p' "$0"; exit 0 ;;
		*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

[ -c "$TTY" ] || { echo "no $TTY - is the phone's Fedora console up?" >&2; exit 2; }
[ -f "$KEY.pub" ] || { echo "missing $KEY.pub (generate with ssh-keygen)" >&2; exit 2; }

# one short command on the phone console, with sane line endings
send() {
	printf '%s\r' "$1" > "$TTY"
	sleep "${2:-4}"
}

echo "== cleaning the host tty"
stty -F "$TTY" -echo 2>/dev/null || true
printf '\x03\r' > "$TTY"		# abort any half-eaten line
sleep 1

echo "== serving $(basename "$KEY.pub") on $HOST_IP:$HTTP_PORT"
SRV=$(mktemp -d /tmp/kl4key.XXXXXX)
cp "$KEY.pub" "$SRV/id_ed25519.pub"
python3 -m http.server "$HTTP_PORT" --bind "$HOST_IP" --directory "$SRV" >"$SRV/http.log" 2>&1 &
HTTP_PID=$!
trap 'kill $HTTP_PID 2>/dev/null; rm -rf "$SRV"' EXIT
sleep 1
curl -fs "$HOST_IP:$HTTP_PORT/id_ed25519.pub" >/dev/null || { echo "key server not reachable" >&2; exit 2; }

echo "== installing the key and starting sshd on the phone"
send 'mkdir -p /root/.ssh'
send "curl -s -o /root/.ssh/authorized_keys http://$HOST_IP:$HTTP_PORT/id_ed25519.pub" 6
send 'chmod 700 /root/.ssh; chmod 600 /root/.ssh/authorized_keys' 3
# systemd 262 on this image can abort and freeze PID1 ~30s into the boot;
# if that has happened, systemctl cannot reach the bus, so start sshd
# directly (it daemonises itself).
send 'systemctl start sshd 2>/dev/null || /usr/sbin/sshd' 6

echo "== waiting for ssh on $PHONE_IP:$SSH_PORT"
ok=0
for i in $(seq 1 20); do
	if timeout 5 bash -c "exec 3<>/dev/tcp/$PHONE_IP/$SSH_PORT" 2>/dev/null; then ok=1; break; fi
	sleep 3
done
[ "$ok" = 1 ] || { echo "sshd did not come up" >&2; exit 4; }

echo "== testing key login"
if timeout 15 ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
	-o BatchMode=yes -o KexAlgorithms=curve25519-sha256 -i "$KEY" "root@$PHONE_IP" 'echo SSH_OK; uname -s; uptime' 2>/dev/null; then
	echo "done - ssh root@$PHONE_IP works"
	exit 0
fi
echo "port 22 is open but key login failed - check $KEY.pub vs authorized_keys" >&2
exit 4
