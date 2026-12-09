#!/bin/bash
# kl4-resume.sh - after a manual power cycle, wait for Android and run one
# full RAM-boot cycle with the current blob. Lives in tools/, uses no /tmp.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ADB=/home/logisiteau/Android/Sdk/platform-tools/adb

log() { echo "[$(date +%H:%M:%S)] $*"; }

# 1. If Android is already up, the power cycle is over - go straight on.
#    Only wait for the phone to leave USB when it is not answering adb yet.
if [ "$($ADB get-state 2>/dev/null || true)" != "device" ]; then
	for i in $(seq 1 300); do
		if ! lsusb -d 1d6b:0104 >/dev/null 2>&1 &&
		   ! lsusb -d 18d1:4ee8 >/dev/null 2>&1 &&
		   ! lsusb -d 18d1:4ee0 >/dev/null 2>&1; then
			log "phone left USB after ${i}s"
			break
		fi
		sleep 1
	done
else
	log "Android already on adb - power cycle already done"
fi

# 2. wait for Android to finish booting
for i in $(seq 1 150); do
	if [ "$($ADB get-state 2>/dev/null || true)" = "device" ]; then
		bc=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
		[ "$bc" = "1" ] && { log "Android boot_completed"; exec bash "$ROOT/tools/kl4-cycle.sh"; }
	fi
	sleep 2
done
log "Android never reached boot_completed"
exit 2
