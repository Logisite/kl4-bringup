#!/bin/sh
# kl4-serve.sh - hand the Fedora image to the phone over the ECM link.
#
#   tools/kl4-serve.sh start     serve pop9-work/images on 192.168.42.1:8000
#   tools/kl4-serve.sh stop
#   tools/kl4-serve.sh status
#   tools/kl4-serve.sh hashes    (re)create the .sha256 sidecars
#
# The address on usb0 needs root, so `start` prints the two commands to run if
# the interface has no address yet. Everything after that is unprivileged.

set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
DIR="$HERE/images"
PORT=8000
IP=192.168.42.1
PIDFILE="$HERE/run/kl4-http.pid"
LOG="$HERE/run/kl4-http.log"
mkdir -p "$HERE/run"

# The ECM interface is not always called usb0 (this laptop names it after the
# USB topology). Find it by the gadget's fixed host MAC instead.
detect_iface() {
	for i in /sys/class/net/*; do
		[ -e "$i/device" ] || continue
		[ "$(cat "$i/address" 2>/dev/null)" = "02:00:00:00:01:01" ] && { basename "$i"; return; }
	done
	[ -d /sys/class/net/usb0 ] && echo usb0
}
IFACE=$(detect_iface)

case "${1:-start}" in
hashes)
	cd "$DIR" || exit 1
	for f in *.img *.raw; do
		[ -f "$f" ] || continue
		[ -f "$f.sha256" ] && continue
		echo "hashing $f"
		sha256sum "$f" > "$f.sha256"
	done
	ls -l *.sha256
	;;

status)
	if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
		echo "server: running pid $(cat "$PIDFILE") on $IP:$PORT"
	else
		echo "server: not running"
	fi
	if [ -n "$IFACE" ]; then
		echo "link  : $IFACE"
		ip -br addr show "$IFACE"
	else
		echo "link  : MISSING (phone gadget not enumerated)"
	fi
	;;

stop)
	if [ -f "$PIDFILE" ]; then
		kill "$(cat "$PIDFILE")" 2>/dev/null
		rm -f "$PIDFILE"
		echo "server stopped"
	else
		echo "server was not running"
	fi
	;;

start)
	if [ -z "$IFACE" ]; then
		echo "the KL4 ECM interface is not present - the phone's gadget is not enumerated yet." >&2
		echo "wait for: lsusb -d 1d6b:0104 ; ls -l /dev/ttyACM0" >&2
		exit 1
	fi

	if ! ip -4 addr show "$IFACE" | grep -q "inet $IP/"; then
		echo "$IFACE has no $IP address. Run:" >&2
		echo "  sudo tools/kl4-host.sh" >&2
		echo "then re-run this script." >&2
		exit 1
	fi

	if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
		echo "already serving on $IP:$PORT (pid $(cat "$PIDFILE"))"
		exit 0
	fi

	cd "$DIR" || exit 1
	nohup python3 -m http.server "$PORT" --bind "$IP" --directory "$DIR" \
		> "$LOG" 2>&1 &
	echo $! > "$PIDFILE"
	sleep 1
	if kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
		echo "serving $DIR on http://$IP:$PORT/ (pid $(cat "$PIDFILE"))"
		echo "phone: kl4-fetch root-p3.img"
	else
		echo "server failed to start; see $LOG" >&2
		rm -f "$PIDFILE"
		exit 1
	fi
	;;

*)
	echo "usage: $0 {start|stop|status|hashes}" >&2
	exit 2
	;;
esac
