#!/bin/sh
# kl4-battery-guard.sh - enforce persistent battery-only mode.
# Run by kl4-battery-only.service (oneshot at boot) and ExecStartPre
# of kl4-charge-hold.service via the wrapper policy. If the mode file
# exists, keep charge inhibited; otherwise do nothing.
set -u
STATE_FILE=/var/lib/kl4/battery-only
CHG=/sys/class/power_supply/bq256xx-charger

if [ -f "$STATE_FILE" ]; then
	echo inhibit-charge >"$CHG/charge_behaviour" 2>/dev/null || true
fi
exit 0
