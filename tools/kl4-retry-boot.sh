#!/bin/bash
# kl4-retry-boot.sh <blob> [tries] [poll-seconds]
#
# Retry kl4-fresh-template-boot.sh automatically.  A missed jump leaves the
# phone in LK fastboot with a dead endpoint; `fastboot reboot` brings Android
# back, then the next attempt reboots to fastboot again.  No storage writes:
# every attempt is a DRAM stage, a BSS read and the usb_read underflow.
#
# Exit: 0 gadget reached, 2 setup error, 12 all tries missed.
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
ADB=/home/logisiteau/Android/Sdk/platform-tools/adb
FB=/home/logisiteau/Android/Sdk/platform-tools/fastboot
LOGD=$ROOT/logs

if [ $# -lt 1 ]; then echo "usage: $0 <blob> [tries] [poll-seconds]" >&2; exit 2; fi
BLOB=$1
TRIES=${2:-5}
POLL=${3:-60}
case "$BLOB" in /*) ;; *) BLOB=$ROOT/$BLOB ;; esac
[ -s "$BLOB" ] || { echo "no such blob: $BLOB" >&2; exit 2; }

LOG=$LOGD/kl4-retry-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1
say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
has() { lsusb -d "$1" >/dev/null 2>&1; }

wait_android() {
	for i in $(seq 1 90); do
		"$ADB" shell true >/dev/null 2>&1 && return 0
		sleep 2
	done
	return 1
}

for try in $(seq 1 "$TRIES"); do
	say "=== attempt $try/$TRIES"
	"$ROOT/tools/kl4-fresh-template-boot.sh" "$BLOB" "$POLL"
	rc=$?
	case $rc in
	0) say "attempt $try: gadget reached"; exit 0 ;;
	esac
	say "attempt $try missed (rc=$rc)"

	if has 18d1:4ee0; then
		say "rebooting the phone back to Android to reset the USB stack"
		timeout 15 "$FB" reboot >/dev/null 2>&1
		sleep 5
	elif ! has 18d1:4ee8; then
		say "phone is not on USB - plug it in / power-cycle it"
		exit 2
	fi
	wait_android || { say "Android did not come back"; exit 2; }
	sleep 3
done

say "all $TRIES tries missed"
exit 12
