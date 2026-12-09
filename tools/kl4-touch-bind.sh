#!/bin/bash
# kl4-touch-bind.sh — bind omnivision_tcm_v2 to spi0.0 at runtime over the
# RAM-boot net console, then verify the input device and IRQ state.
#
# The late-bind DTS uses compatible "ovti,td4160b-late", so the driver does
# not bind at boot.  This script binds it after the gadget/net tty is up:
#   echo omnivision_tcm_v2 > /sys/bus/spi/devices/spi0.0/driver_override
#   echo spi0.0 > /sys/bus/spi/drivers/omnivision_tcm_v2/bind
#
# Usage: kl4-touch-bind.sh [--port N] [--events SECS] [--no-bind]
#   --port N       net console port (default: autodetect 2325,2323,2324,2326)
#   --events SECS  after bind, capture /dev/input/event1 for SECS seconds
#   --no-bind      skip binding, only report state
#
# Exit: 0 input1 present, 4 no input1, 2 setup error.
set -u -o pipefail
ROOT=/home/logisiteau/pop9-work
SH=$ROOT/tools/kl4-sh.sh
LOG=$ROOT/logs

PORT=""
EVENTS=0
DOBIND=1
while [ $# -gt 0 ]; do
	case "$1" in
		--port) PORT=$2; shift 2 ;;
		--events) EVENTS=$2; shift 2 ;;
		--no-bind) DOBIND=0; shift ;;
		-h|--help) sed -n '2,19p' "$0"; exit 0 ;;
		*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

mkdir -p "$LOG"
lsusb -d 1d6b:0104 >/dev/null 2>&1 || { echo "no 1d6b:0104 gadget on USB" >&2; exit 2; }

# Bring the host ECM interface up (it can rename on replug).
IF=$(ip -o link | grep -oE 'enp0s20[^:]*i2' | head -1 || true)
if [ -n "${IF:-}" ]; then
	nmcli con mod kl4-usb0 connection.interface-name "$IF" >/dev/null 2>&1 || true
	nmcli con up kl4-usb0 >/dev/null 2>&1 || true
fi

# Discover a working net console port (the phone may listen on any of these).
if [ -z "$PORT" ]; then
	for try in $(seq 1 10); do
		for P in 2325 2323 2324 2326; do
			out=$(printf 'echo KL4OK\n' | KL4_PORT=$P "$SH" 5 2>/dev/null || true)
			if echo "$out" | grep -q KL4OK; then PORT=$P; break; fi
		done
		[ -n "$PORT" ] && break
		sleep 2
	done
fi
[ -n "$PORT" ] || { echo "no net console port reachable" >&2; exit 2; }
echo "net console: port $PORT"

if [ "$DOBIND" = 1 ]; then
	if printf 'test -e /sys/bus/spi/drivers/omnivision_tcm_v2/spi0.0 && echo BOUND\n' \
			| KL4_PORT=$PORT "$SH" 5 2>/dev/null | grep -q BOUND; then
		echo "driver already bound"
	else
		BLOG=$LOG/touch-bind-$(date +%Y%m%d-%H%M%S).log
		printf '%s\n' \
			'echo BIND' \
			'echo omnivision_tcm_v2 > /sys/bus/spi/devices/spi0.0/driver_override' \
			'echo spi0.0 > /sys/bus/spi/drivers/omnivision_tcm_v2/bind' \
			'echo bind_rc=$?' \
			'sleep 6' \
			'echo INPUT' \
			'ls /dev/input/' \
			'grep -A6 omnivision /proc/bus/input/devices' \
			'echo IRQ' \
			'grep -E "sprd-gpio" /proc/interrupts' \
			'echo DMESG' \
			'dmesg | grep -iE "ovt|omnivision|verification|parse|input1"' \
			'echo END' \
			| KL4_PORT=$PORT "$SH" 30 2>&1 | tee "$BLOG"
	fi
fi

state=$(printf '%s\n' \
	'test -e /dev/input/event1 && echo HAS_EVENT1' \
	'grep -c omnivision /proc/bus/input/devices' \
	| KL4_PORT=$PORT "$SH" 6 2>/dev/null || true)
if ! echo "$state" | grep -q HAS_EVENT1; then
	echo "RESULT: no /dev/input/event1" >&2
	exit 4
fi
echo "RESULT: input1 present"

if [ "$EVENTS" -gt 0 ]; then
	ELOG=$LOG/touch-events-$(date +%Y%m%d-%H%M%S).log
	echo "capturing /dev/input/event1 for ${EVENTS}s — touch the screen now"
	printf '%s\n' \
		'echo CAPSTART' \
		"timeout $EVENTS dd if=/dev/input/event1 bs=24 2>/dev/null | hexdump -C" \
		'echo CAPEND' \
		| KL4_PORT=$PORT "$SH" $((EVENTS + 8)) 2>&1 | tee "$ELOG"
fi
exit 0
