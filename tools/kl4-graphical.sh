#!/bin/sh
# kl4-graphical.sh on|off|status - runtime toggle for the Plasma graphical
# session on the phone. Run ON the phone (scp to /usr/local/bin first).
#
#   off     isolate multi-user.target  (headless: no autologin/Plasma/KWin,
#                                       sshd + KL4 multi-user services stay up)
#   on      isolate graphical.target   (kl4-autologin starts Plasma Mobile)
#   status  print default target + autologin state
#
# Runtime only: does not change the image or the default target. Use `off`
# during bring-up (WiFi/GPU) to conserve CPU; `on` to bring Plasma back.
set -u

case "${1:-status}" in
off)
	systemctl isolate multi-user.target
	# 2026-12-28: the isolate kills wpa_supplicant (tied to the graphical
	# session/D-Bus activation); NetworkManager then cannot re-acquire it
	# ("Name owner lost" -> device unavailable) and wlan0 stays down.
	# Restart the supplicant and cycle the radio to recover (journal 215).
	systemctl restart wpa_supplicant 2>/dev/null || true
	sleep 2
	nmcli radio wifi off 2>/dev/null || true
	sleep 2
	nmcli radio wifi on 2>/dev/null || true
	echo "graphical OFF (multi-user.target, wpa_supplicant restarted)"
	;;
on)
	systemctl isolate graphical.target
	systemctl restart wpa_supplicant 2>/dev/null || true
	sleep 2
	nmcli radio wifi off 2>/dev/null || true
	sleep 2
	nmcli radio wifi on 2>/dev/null || true
	echo "graphical ON (graphical.target, wpa_supplicant restarted)"
	;;
status)
	echo "default: $(systemctl get-default)"
	echo "current: $(systemctl get-target 2>/dev/null || echo '?')"
	echo "autologin: $(systemctl is-active kl4-autologin.service 2>/dev/null || echo inactive)"
	;;
*)
	echo "usage: $0 on|off|status" >&2
	exit 2
	;;
esac
