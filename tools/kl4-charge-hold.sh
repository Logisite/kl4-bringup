#!/bin/sh
# kl4-charge-hold - laptop-style conservation mode policy (userspace).
#
# When the phone is on adapter power and the battery is nearly full,
# inhibit charging (battery stays connected via NVDC and can still
# supplement peaks, it just is not charged). Resume charging below the
# low threshold. Heat forces inhibit as well. Hysteresis avoids flapping.
#
# Evidence sources: sc27xx-fgu capacity/temp, bq256xx-charger
# online/charge_behaviour (see crcfix81 driver patch).
#
# Tunables via environment (systemd Environment= in the unit):
#   KL4_HOLD_HI   inhibit at/above this capacity %   (default 90)
#   KL4_HOLD_LO   resume at/below this capacity %   (default 60)
#   KL4_HOLD_TEMP inhibit at/above this temp (0.1C) (default 450 = 45C)
#   KL4_POLL_SECS poll interval                     (default 30)
set -u

HI=${KL4_HOLD_HI:-90}
LO=${KL4_HOLD_LO:-60}
TEMP_INHIBIT=${KL4_HOLD_TEMP:-450}
POLL=${KL4_POLL_SECS:-30}
PSU=/sys/class/power_supply
CHG=$PSU/bq256xx-charger
FGU=$PSU/sc27xx-fgu

log() { echo "kl4-charge-hold: $*"; }

while :; do
	# Explicit battery-only mode (kl4-battery-only.sh on) overrides
	# the normal conservation policy until explicitly turned off.
	if [ -f /var/lib/kl4/battery-only ]; then
		behav=$(cat "$CHG/charge_behaviour" 2>/dev/null || echo "")
		case "$behav" in *"["*)
			behav=$(printf %s "$behav" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
			;;
		esac
		if [ "$behav" != "inhibit-charge" ]; then
			echo inhibit-charge >"$CHG/charge_behaviour" 2>/dev/null || true
		fi
		sleep "$POLL"
		continue
	fi
	cap=$(cat "$FGU/capacity" 2>/dev/null || echo "")
	# Adapter presence: tcpm partner (reliable) or charger online prop
	# (SC76930 PG_STAT bit mapping makes 'online' read 0 - don't trust).
	if [ -d /sys/class/typec/port0-partner ]; then
		on=1
	else
		on=$(cat "$CHG/online" 2>/dev/null || echo 0)
	fi
	behav=$(cat "$CHG/charge_behaviour" 2>/dev/null || echo "")
	# sysfs enum format: "[auto] inhibit-charge inhibit-charge-awake"
	case "$behav" in *"["*)
		behav=$(printf %s "$behav" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
		;;
	esac
	temp=$(cat "$FGU/temp" 2>/dev/null || echo 0)

	case "$cap" in ''|*[!0-9]*) cap=0 ;; esac
	case "$temp" in ''|*[!0-9]*) temp=0 ;; esac

	if [ "$on" = 1 ] && [ "$temp" -ge "$TEMP_INHIBIT" ] && [ "$behav" != "inhibit-charge" ]; then
		echo inhibit-charge >"$CHG/charge_behaviour" 2>/dev/null &&
			log "inhibiting charge: temp=${temp} (cap=${cap}%)"
	elif [ "$on" = 1 ] && [ "$cap" -ge "$HI" ] && [ "$behav" != "inhibit-charge" ]; then
		echo inhibit-charge >"$CHG/charge_behaviour" 2>/dev/null &&
			log "inhibiting charge: capacity=${cap}% >= ${HI}%"
	elif [ "$cap" -le "$LO" ] && [ "$behav" != "auto" ] && [ -n "$behav" ]; then
		echo auto >"$CHG/charge_behaviour" 2>/dev/null &&
			log "resuming charge: capacity=${cap}% <= ${LO}%"
	fi
	sleep "$POLL"
done
