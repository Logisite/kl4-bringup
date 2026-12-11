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
	echo "graphical OFF (multi-user.target)"
	;;
on)
	systemctl isolate graphical.target
	echo "graphical ON (graphical.target)"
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
