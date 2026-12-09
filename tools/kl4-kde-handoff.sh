#!/bin/bash
# kl4-kde-handoff.sh - trigger the KDE handoff from the RAM-boot initramfs.
#
# The initramfs runs the KDE-handoff init (ACM+ECM gadget, no mass storage).
# Touching /tmp/kl4-go makes PID 1 mount the Btrfs root (subvol=root) from the
# microSD, patch a few units, install the touch-bind oneshot and switch_root
# into Fedora systemd.  The net-console shell dies in the switch, so success is
# detected from the Fedora side (SSH on usb0, or the ACM serial console).
#
# Usage: kl4-kde-handoff.sh [--wait SECS] [--port N]
# Exit: 0 SSH banner seen, 4 no SSH within the wait, 2 setup error.

set -u -o pipefail
ROOT=/home/logisiteau/pop9-work
SH=$ROOT/tools/kl4-sh.sh
WAIT=180
PORT=${KL4_PORT:-}

while [ $# -gt 0 ]; do
	case "$1" in
		--wait) WAIT=$2; shift 2 ;;
		--port) PORT=$2; shift 2 ;;
		-h|--help) sed -n '2,14p' "$0"; exit 0 ;;
		*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

lsusb -d 1d6b:0104 >/dev/null 2>&1 || { echo "no 1d6b:0104 gadget - boot the KDE handoff blob first" >&2; exit 2; }
PORT=${PORT:-2323}

echo "triggering handoff (touch /tmp/kl4-go)..."
printf 'echo GO; touch /tmp/kl4-go; sleep 1; echo TRIGGERED\n' | KL4_PORT=$PORT timeout 20 "$SH" 8 || true

echo "waiting up to ${WAIT}s for Fedora SSH on 192.168.42.2:22..."
start=$(date +%s)
while [ $(( $(date +%s) - start )) -lt "$WAIT" ]; do
	if (exec 3<>/dev/tcp/192.168.42.2/22) 2>/dev/null; then
		banner=$(timeout 3 head -c 64 <&3 2>/dev/null); exec 3<&- 2>/dev/null
		echo "SSH is up: ${banner:-<no banner>}"
		echo "next: ssh root@192.168.42.2   (or the ACM console, serial-getty@ttyGS0)"
		exit 0
	fi
	sleep 3
done
echo "no SSH within ${WAIT}s - check the ACM console / kl4-boot.log on the card"
exit 4
