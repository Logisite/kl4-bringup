#!/bin/bash
# kl4-boot-kde-touch.sh - load the KL4 kernel into RAM, jump to it, then
# only monitor the logs and (optionally) set up ssh.
#
# The host does exactly three things:
#   1. fastboot RAM-load the blob and jump into it;
#   2. watch/show the initramfs console;
#   3. install the ssh key and check the session (needs the USB cable).
#
# Everything after the jump belongs to the kernel/initramfs/image: it mounts
# the root, binds the touch driver and hands off on its own, so the USB cable
# can be unplugged once the kernel is running.
#
# The phone must be in Android (or fastboot) when this starts.
#
# Usage: tools/kl4-boot-kde-touch.sh [--monitor SECS]
#   KL4_BLOB  overrides the blob   KL4_TTY overrides /dev/ttyACM0
# Exit: 0 Fedora up, 4 ssh/session failed, 2 setup error.

set -u -o pipefail
ROOT=/home/logisiteau/pop9-work
MONITOR=40
while [ $# -gt 0 ]; do
	case "$1" in
	--monitor) MONITOR=$2; shift 2 ;;
	-h|--help) sed -n '2,22p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done
SH=$ROOT/tools/kl4-sh.sh
BLOB=${KL4_BLOB:-$(ls -t "$ROOT"/kde-full/*.blob 2>/dev/null | head -1)}
LOG=$ROOT/logs/boot-kde-touch-$(date +%Y%m%d-%H%M%S).log

exec > >(tee -a "$LOG") 2>&1
say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*"; exit 2; }

say "log: $LOG"
[ -s "$BLOB" ] || die "missing blob $BLOB"
lsusb -d 18d1:4ee8 >/dev/null 2>&1 || lsusb -d 18d1:4ee0 >/dev/null 2>&1 \
	|| adb devices 2>/dev/null | grep -qw device \
	|| die "phone not in Android/fastboot (lsusb shows neither 18d1:4ee8 nor 18d1:4ee0, and adb has no device)"

# Run a snippet on the phone net console.  One-shot listeners respawn after
# ~1 s, so retry across all ports.  Reads the snippet from stdin.
phone() {
	local secs=${1:-10} script P out
	script=$(cat)
	for P in 2323 2324 2325 2326; do
		out=$(printf '%s\n' "$script" | KL4_PORT=$P timeout $((secs + 25)) "$SH" "$secs" 2>&1)
		case "$out" in
			*"no output from"*) continue ;;
		esac
		printf '%s\n' "$out"
		return 0
	done
	return 1
}

say "1/4 loading $BLOB into RAM"
"$ROOT/tools/kl4-boot-blob.sh" "$BLOB" 90 > "$ROOT/logs/boot-kde-touch-blob.log" 2>&1
BOOT_RC=$?
grep -aE 'RESULT=' "$ROOT/logs/boot-kde-touch-blob.log" | tail -1
[ "$BOOT_RC" = 0 ] || die "blob boot failed (rc=$BOOT_RC, see logs/boot-kde-touch-blob.log)"

say "2/4 waiting for the USB gadget"
# If Android comes back while we wait, the RAM boot is gone (the phone
# rebooted into the bootloader's default) - fail now instead of waiting.
fell_back_to_android() {
	lsusb -d 18d1:4ee8 >/dev/null 2>&1 || adb devices 2>/dev/null | grep -qw device
}
for i in $(seq 1 20); do
	lsusb -d 1d6b:0104 >/dev/null 2>&1 && break
	if fell_back_to_android; then
		die "phone came back as Android - the RAM boot did not stick"
	fi
	sleep 2
done
lsusb -d 1d6b:0104 >/dev/null 2>&1 || die "gadget did not enumerate"

CAP_PID=""
stop_capture() { [ -n "$CAP_PID" ] && kill "$CAP_PID" 2>/dev/null; CAP_PID=""; }
trap stop_capture EXIT

TTY=${KL4_TTY:-/dev/ttyACM0}
if [ -c "$TTY" ]; then
	say "3/4 capturing $TTY in the background (output is tee\047d to $LOG)"
	cat "$TTY" 2>/dev/null &
	CAP_PID=$!
fi

# The init defaults to the manual flow: it hands off when the host creates
# /tmp/kl4-go.  (kl4.auto in the cmdline makes it boot on its own.)
# The net console is the reliable channel: the ACM tty is a real tty whose
# echo feeds the shell's own output back as input (journal entry 114), so
# typing long commands there garbles them.  nc on 192.168.42.2 is outside
# the tty and returns the command's output.
say "3/4 handoff trigger over the net console"
ok=0
for try in 1 2 3; do
	if printf 'touch /tmp/kl4-go; echo KL4_GO_OK\n' \
		| "$ROOT/tools/kl4-sh.sh" 12 2>/dev/null | grep -q KL4_GO_OK; then
		ok=1
		break
	fi
	sleep 2
done
if [ "$ok" = 0 ] && [ -c "$TTY" ]; then
	# Fallback: one short command on the ACM tty, with echo off and a
	# Ctrl-C first (journal entry 114).
	say "3/4 net console unavailable - trying the ACM tty"
	stty -F "$TTY" -echo 2>/dev/null
	printf '\003\r' > "$TTY" 2>/dev/null
	sleep 1
	printf 'touch /tmp/kl4-go\r' > "$TTY" 2>/dev/null && ok=1
fi
say "3/4 handoff trigger delivered=$ok"

say "4/4 waiting for ssh"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
	-o BatchMode=yes -o ConnectTimeout=4 -o KexAlgorithms=curve25519-sha256 \
	-i "$HOME/.ssh/id_ed25519")
UP=0
for i in $(seq 1 60); do
	if timeout 5 ssh "${SSH_OPTS[@]}" root@192.168.42.2 true 2>/dev/null; then
		UP=1
		break
	fi
	if fell_back_to_android; then
		die "phone came back as Android while waiting for ssh - Fedora did not start"
	fi
	sleep 2
done

if [ "$UP" = 1 ]; then
	stop_capture
	say "ssh is up - checking the session"
else
	stop_capture
	say "ssh not reachable - installing the key over the console"
	"$ROOT/tools/kl4-fedora-ssh.sh" || die "could not get ssh into Fedora"
fi
# Session check: either known-good target is a successful boot.
# Headless (multi-user, no Plasma) must not be reported as failure.
timeout 25 ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
	-o BatchMode=yes -o ConnectTimeout=15 -o KexAlgorithms=curve25519-sha256 \
	-i "$HOME/.ssh/id_ed25519" root@192.168.42.2 \
	'nproc; cat /sys/devices/system/cpu/online; ls /dev/input/; echo "multi=$(systemctl is-active multi-user.target 2>/dev/null) graphical=$(systemctl is-active graphical.target 2>/dev/null)"; pgrep -c plasmashell || true' \
	|| die "session check failed"
say "Fedora is up. Host work after the jump is only monitoring/ssh."
