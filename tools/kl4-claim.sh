#!/bin/sh
# kl4-claim.sh - the one privileged step for the ramboot console.
#
# The gadget's serial node is root:dialout 0660. Hand it to the login user, then
# start the bridge *as that user* so nothing else ever needs root.
#
#   sudo tools/kl4-claim.sh              wait up to 120 s for /dev/ttyACM0
#   sudo tools/kl4-claim.sh 300          wait 300 s
#   sudo tools/kl4-claim.sh 0 /dev/ttyACM1
#
# Safe to re-run: it only chowns the tty and starts/reports the bridge.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WAIT=${1:-120}
DEV=${2:-}
USER_NAME=${SUDO_USER:-$(id -un)}

if [ "$(id -u)" != 0 ]; then
	echo "kl4-claim: run me with sudo:  sudo $0" >&2
	exit 1
fi

if [ -z "$DEV" ]; then
	pick() { ls /dev/ttyACM* 2>/dev/null; }
	set -- $(pick)
	if [ $# -gt 1 ]; then
		echo "kl4-claim: more than one ACM device:" >&2
		for d in "$@"; do echo "  $d" >&2; done
		echo "kl4-claim: pick one:  sudo $0 $WAIT /dev/ttyACM<n>" >&2
		exit 1
	fi
	DEV=${1:-}
fi

i=0
while [ -z "$DEV" ] || [ ! -e "$DEV" ]; do
	if [ "$i" -ge "$WAIT" ]; then
		echo "kl4-claim: no /dev/ttyACM* after ${WAIT}s." >&2
		echo "  The gadget did not enumerate. Check, in this order:" >&2
		echo "    lsusb | grep 1d6b:0104     (device present at all?)" >&2
		echo "    adb shell dumpsys dropbox --print SYSTEM_LAST_KMSG | grep KL4Q" >&2
		echo "  A yellow/blue screen on the phone means init already said why." >&2
		exit 1
	fi
	sleep 1
	i=$((i + 1))
done

chown "$USER_NAME" "$DEV" || exit 1
chmod 600 "$DEV"
echo "kl4-claim: $DEV -> $USER_NAME"

# start the bridge as the login user (root's sudo can do this without a password)
sudo -u "$USER_NAME" -H python3 "$HERE/kl4.py" --dev "$DEV" up || exit 1
echo "kl4-claim: ready;  tools/kl4.py sh 'kl4-find'"
