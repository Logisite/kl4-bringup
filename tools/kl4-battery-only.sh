#!/bin/sh
# kl4-battery-only.sh on|off|status - persistent no-charge run mode.
#
# on:  stop the conservation daemon, record the mode in
#      /var/lib/kl4/battery-only, and keep charge_behaviour at
#      inhibit-charge. The daemon/guard/companion scripts re-apply
#      inhibit on boot and after service restarts until "off" is run,
#      so the phone drains from battery alone even with USB attached
#      for SSH. This is intentionally NOT the normal >90% hold policy.
# off: remove the mode file, set charge_behaviour=auto, and restart
#      kl4-charge-hold.service (normal 90/60 conservation policy).
# status: print mode + live FGU/charger state.
set -u

STATE_DIR=/var/lib/kl4
STATE_FILE=$STATE_DIR/battery-only
CHG=/sys/class/power_supply/bq256xx-charger
FGU=/sys/class/power_supply/sc27xx-fgu

mode() {
	if [ -f "$STATE_FILE" ]; then echo battery-only; else echo normal; fi
}

show_status() {
	behav=$(cat "$CHG/charge_behaviour" 2>/dev/null || echo unavailable)
	echo "mode=$(mode)"
	echo "behaviour=$behav"
	echo "hold_service=$(systemctl is-active kl4-charge-hold.service 2>/dev/null || true)"
	echo "fgu_status=$(cat "$FGU/status" 2>/dev/null || true) current=$(cat "$FGU/current_now" 2>/dev/null || true) capacity=$(cat "$FGU/capacity" 2>/dev/null || true)"
	echo "charger_online=$(cat "$CHG/online" 2>/dev/null || true) charger_status=$(cat "$CHG/status" 2>/dev/null || true)"
}

case "${1:-status}" in
on)
	mkdir -p "$STATE_DIR"
	: > "$STATE_FILE"
	systemctl stop kl4-charge-hold.service 2>/dev/null || true
	echo inhibit-charge >"$CHG/charge_behaviour"
	echo "kl4-battery-only: ON (persistent until 'kl4-battery-only.sh off')"
	show_status
	;;
off)
	rm -f "$STATE_FILE"
	echo auto >"$CHG/charge_behaviour"
	systemctl restart kl4-charge-hold.service 2>/dev/null || true
	echo "kl4-battery-only: OFF (normal conservation policy restored)"
	show_status
	;;
status)
	show_status
	;;
*)
	echo "usage: $0 on|off|status" >&2
	exit 2
	;;
esac
