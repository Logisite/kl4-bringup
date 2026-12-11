#!/bin/bash
# kl4-image-provision.sh - bake the KL4 bring-up changes into the Fedora disk
# image, so a re-flashed card (or the eventual eMMC install) starts ready and
# nothing has to be re-applied by hand at runtime.
#
# It mounts partition 3 (Btrfs, subvol=root) of the raw image in place and:
#   - installs the built kernel modules into /lib/modules/<release> + depmod
#   - pins the Plasma Mobile session (plasmalogin.conf)
#   - stops system suspend (logind drop-in + masked sleep targets)
#   - installs the NM WiFi power-save-off dispatcher (SC2355 firmware
#     wedges its data path after 802.11 power-save sleep; see dispatcher)
#   - installs the touch sleep hook (first-bind fallback only, never rebind)
#   - installs + enables the removable kl4-autologin unit (local seat only)
#   - installs + enables kl4-charge-hold (laptop-style 90% conservation
#     when on adapter; polls tcpm partner, see unit + script in overlay)
#   - installs the watchdog drop-in (reboot survives a frozen PID 1)
#   - unmask irqbalance (a diag boot masks it temporarily)
#   - enables sshd
#   - removes a WRONG lpwg_hdl_firmware.img (real LPWG firmware still missing)
#   - writes /etc/kl4-image-version with what was applied
#
# User-specific state (account, home, WiFi passwords) is NOT baked in; restore
# that from a snapshot of the phone instead.
#
# Usage: sudo tools/kl4-image-provision.sh [--img FILE] [--check]
#   --img FILE  raw disk image (default kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw)
#   --check     mount read-only and only report what would change
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
IMG=$ROOT/kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw
OVERLAY=$ROOT/image-overlay
STAGE=$ROOT/tmp/mods
CHECK=0

while [ $# -gt 0 ]; do
	case "$1" in
	--img) IMG=$2; shift 2 ;;
	--check) CHECK=1; shift ;;
	-h|--help) sed -n '2,27p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "must run as root (sudo $0 ...)"
[ -f "$IMG" ] || die "missing image $IMG"
[ -d "$OVERLAY" ] || die "missing overlay $OVERLAY"

REL=$(make -s -C "$ROOT/build" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- kernelrelease) \
	|| die "cannot get kernelrelease"
say "image:  $IMG"
say "kernel: $REL"

MNT=$(mktemp -d /tmp/kl4img.XXXXXX)
LOOP=""
cleanup() {
	mountpoint -q "$MNT" && umount "$MNT"
	[ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null
	rmdir "$MNT" 2>/dev/null
}
trap cleanup EXIT

if [ "$CHECK" = 1 ]; then
	LOOP=$(losetup --find --show --partscan --read-only "$IMG") || die "losetup failed"
else
	LOOP=$(losetup --find --show --partscan "$IMG") || die "losetup failed"
fi
say "loop: $LOOP (p3=$(ls ${LOOP}p3 2>/dev/null))"
[ -b "${LOOP}p3" ] || die "no p3 on the image"

if [ "$CHECK" = 1 ]; then
	mount -o ro,subvol=root "${LOOP}p3" "$MNT" || die "mount ro failed"
else
	mount -o subvol=root "${LOOP}p3" "$MNT" || die "mount failed"
fi
say "mounted $(findmnt -no SOURCE,TARGET "$MNT")"

# ---- 1. kernel modules -----------------------------------------------------
if [ -d "$STAGE/lib/modules/$REL" ]; then
	if [ "$CHECK" = 1 ]; then
		say "[check] would install $(find "$STAGE/lib/modules/$REL" -name '*.ko*' | wc -l) modules"
	else
		mkdir -p "$MNT/lib/modules/$REL"
		cp -a "$STAGE/lib/modules/$REL/." "$MNT/lib/modules/$REL/"
		say "installed $(find "$MNT/lib/modules/$REL" -name '*.ko*' | wc -l) modules"
		if depmod -b "$MNT" "$REL" 2>"$MNT/tmp/.depmod.err"; then
			say "depmod ok"
		else
			say "WARNING: depmod failed:"; cat "$MNT/tmp/.depmod.err" | head -5
		fi
		rm -f "$MNT/tmp/.depmod.err"
	fi
else
	say "WARNING: no staged modules in $STAGE - run tools/kl4-install-modules.sh first"
fi

# ---- 2. overlay files ------------------------------------------------------
(cd "$OVERLAY" && find . -type f) | while read -r f; do
	dest="$MNT/${f#./}"
	if [ "$CHECK" = 1 ]; then
		say "[check] would install ${f#./}"
	else
		mkdir -p "$(dirname "$dest")"
		cp -a "$OVERLAY/$f" "$dest"
		say "installed ${f#./}"
	fi
done

# ---- 2b. WiFi power-save-off dispatcher (root-owned) -----------------------
# SC2355 (marlin3lite) firmware wedges RX/TX after 802.11 power-save sleep
# while supplicant still reports completed + valid lease. Force power-save
# off on every WiFi up via NM dispatcher. cp -a above preserves host
# ownership, and NM ignores dispatcher scripts not owned by root, so
# root-install it explicitly.
if [ -f "$OVERLAY/etc/NetworkManager/dispatcher.d/99-kl4-wifi-powersave-off" ]; then
	if [ "$CHECK" = 1 ]; then
		say "[check] would root-install 99-kl4-wifi-powersave-off (0755 root:root)"
	else
		install -m 0755 -o root -g root \
			"$OVERLAY/etc/NetworkManager/dispatcher.d/99-kl4-wifi-powersave-off" \
			"$MNT/etc/NetworkManager/dispatcher.d/99-kl4-wifi-powersave-off"
		say "installed WiFi power-save-off dispatcher (root:root 0755)"
	fi
fi

# ---- 2c. autologin unit enabled, irqbalance unmasked ----------------------
# The overlay only carries files, so the graphical.target wants-link is
# created here.  Deleting the unit + pam file restores the plasmalogin
# greeter (see the unit's comment).
if [ "$CHECK" = 1 ]; then
	say "[check] would enable kl4-autologin.service for graphical.target"
	say "[check] would enable kl4-charge-hold.service for multi-user.target"
	say "[check] would remove an irqbalance.service mask (diag boot)"
else
	mkdir -p "$MNT/etc/systemd/system/graphical.target.wants"
	ln -sf /etc/systemd/system/kl4-autologin.service \
		"$MNT/etc/systemd/system/graphical.target.wants/kl4-autologin.service"
	say "kl4-autologin enabled"
	mkdir -p "$MNT/etc/systemd/system/multi-user.target.wants"
	ln -sf /etc/systemd/system/kl4-arm-panic.service \
		"$MNT/etc/systemd/system/multi-user.target.wants/kl4-arm-panic.service"
	say "kl4-arm-panic enabled"
	ln -sf /etc/systemd/system/kl4-charge-hold.service \
		"$MNT/etc/systemd/system/multi-user.target.wants/kl4-charge-hold.service"
	say "kl4-charge-hold enabled"
	if [ -L "$MNT/etc/systemd/system/irqbalance.service" ] && \
			[ "$(readlink "$MNT/etc/systemd/system/irqbalance.service")" = /dev/null ]; then
		rm -f "$MNT/etc/systemd/system/irqbalance.service"
		say "removed irqbalance mask"
	fi
fi

# ---- 3. plasmalogin: mobile session pinned ---------------------------------
PL="$MNT/etc/plasmalogin.conf"
if [ -f "$PL" ]; then
	if [ "$CHECK" = 1 ]; then
		say "[check] would pin Session=plasma-mobile, Relogin=false"
	else
		cp -a "$PL" "$PL.kl4-orig" 2>/dev/null
		sed -i 's/^#\?Session=.*/Session=plasma-mobile/; s/^#\?Relogin=.*/Relogin=false/' "$PL"
		say "plasmalogin: $(grep -E '^Session=|^Relogin=' "$PL" | tr '\n' ' ')"
	fi
fi

# ---- 4. mask sleep targets --------------------------------------------------
for t in sleep suspend hibernate hybrid-sleep; do
	if [ "$CHECK" = 1 ]; then
		say "[check] would mask $t.target"
	else
		ln -sf /dev/null "$MNT/etc/systemd/system/$t.target"
		say "masked $t.target"
	fi
done

# ---- 5. enable sshd --------------------------------------------------------
if [ -e "$MNT/usr/lib/systemd/system/sshd.service" ] || [ -e "$MNT/usr/lib/systemd/system/sshd@.service" ]; then
	if [ "$CHECK" = 1 ]; then
		say "[check] would enable sshd"
	else
		mkdir -p "$MNT/etc/systemd/system/multi-user.target.wants"
		ln -sf /usr/lib/systemd/system/sshd.service \
			"$MNT/etc/systemd/system/multi-user.target.wants/sshd.service" 2>/dev/null \
			|| ln -sf /usr/lib/systemd/system/sshd@.service \
				"$MNT/etc/systemd/system/multi-user.target.wants/sshd@.service"
		say "sshd enabled"
	fi
fi

# ---- 6. wrong LPWG firmware ------------------------------------------------
LP="$MNT/lib/firmware/lpwg_hdl_firmware.img"
HD="$MNT/lib/firmware/hdl_firmware.img"
if [ -f "$LP" ] && [ -f "$HD" ] && cmp -s "$LP" "$HD"; then
	if [ "$CHECK" = 1 ]; then
		say "[check] would remove lpwg_hdl_firmware.img (it is a copy of the main firmware)"
	else
		mv "$LP" "$LP.wrong-main-firmware"
		say "renamed lpwg_hdl_firmware.img -> .wrong-main-firmware (real LPWG firmware still missing)"
	fi
fi

# ---- 7. marker -------------------------------------------------------------
if [ "$CHECK" = 0 ]; then
	{
		echo "# written by tools/kl4-image-provision.sh"
		echo "date=$(date -u +%FT%TZ)"
		echo "kernel=$REL"
		echo "modules=$(find "$MNT/lib/modules/$REL" -name '*.ko*' 2>/dev/null | wc -l)"
		echo "session=plasma-mobile"
		echo "suspend=masked"
		echo "wifi_powersave=off-dispatcher"
	} > "$MNT/etc/kl4-image-version"
	say "wrote /etc/kl4-image-version"
fi

sync
say "done ($([ "$CHECK" = 1 ] && echo check || echo applied))"
