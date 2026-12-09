#!/bin/bash
# kl4-host.sh - the one privileged host step for the ramboot link.
#
#   sudo tools/kl4-host.sh
#
# 1. installs a udev rule so the gadget's /dev/ttyACM* is 0666 (no more
#    chown after every gadget re-enumeration)
# 2. installs a NetworkManager profile with 192.168.42.1/24 on the ECM
#    interface, auto-connecting whenever the gadget appears
# 3. brings the link up now and pings the phone
#
# Everything it writes lives under /etc (udev, NetworkManager) or is runtime
# state; no files are placed in /tmp.
set -u

U=${SUDO_USER:-$(id -un)}
HERE=$(cd "$(dirname "$0")/.." && pwd)

if [ "$(id -u)" != 0 ]; then
	echo "kl4-host: run me with sudo:  sudo $0" >&2
	exit 1
fi

# ---- 1. tty permissions ----------------------------------------------------
cat > /etc/udev/rules.d/99-kl4-gadget.rules <<'EOF'
# TECNO KL4 ramboot composite gadget (1d6b:0104) - serial console, not a modem
SUBSYSTEM=="tty", ATTRS{idVendor}=="1d6b", ATTRS{idProduct}=="0104", MODE="0666", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1", ENV{ID_MM_PORT_IGNORE}="1", ENV{ID_MM_CANDIDATE}="0"
EOF
udevadm control --reload 2>/dev/null || true
udevadm trigger --action=add --subsystem-match=tty 2>/dev/null || true
echo "kl4-host: installed /etc/udev/rules.d/99-kl4-gadget.rules (ModemManager ignores the console)"

for DEV in /dev/ttyACM*; do
	[ -e "$DEV" ] || continue
	chown "$U" "$DEV" 2>/dev/null || true
	chmod 666 "$DEV" 2>/dev/null || true
	echo "kl4-host: $DEV -> $U (0666)"
done

# ---- 2. ECM link -----------------------------------------------------------
IFACE=""
for i in /sys/class/net/*; do
	[ -e "$i/device" ] || continue
	[ "$(cat "$i/address" 2>/dev/null)" = "02:00:00:00:01:01" ] && IFACE=$(basename "$i")
done
[ -z "$IFACE" ] && [ -d /sys/class/net/usb0 ] && IFACE=usb0

if [ -z "$IFACE" ]; then
	echo "kl4-host: ECM interface not found (gadget enumerated?)" >&2
	exit 1
fi

nmcli connection delete kl4-usb0 >/dev/null 2>&1 || true
# Match by the gadget's stable ECM MAC, not by interface name: the name is
# derived from the USB port path (enp0s20u3u4i2 vs enp0s20u3u3i2) and changes
# when the cable moves or the gadget re-enumerates on a different port.
nmcli connection add type ethernet con-name kl4-usb0 \
	ethernet.mac-address "02:00:00:00:01:01" \
	ipv4.method manual \
	ipv4.addresses 192.168.42.1/24 \
	ipv6.method ignore \
	connection.autoconnect yes \
	connection.autoconnect-retries 0 >/dev/null || exit 1
nmcli connection up kl4-usb0 >/dev/null 2>&1 || true

# belt and braces
ip addr replace 192.168.42.1/24 dev "$IFACE" 2>/dev/null || true
ip link set "$IFACE" up 2>/dev/null || true

echo "kl4-host: $IFACE -> $(ip -br addr show "$IFACE" | tr -s ' ')"
echo -n "kl4-host: ping phone: "
if ping -c 1 -W 2 192.168.42.2 >/dev/null 2>&1; then
	echo OK
else
	echo "no reply yet"
fi
