#!/bin/bash
# kl4-push-image.sh - push the Fedora KDE image to the microSD card while the
# phone runs Android, split into <4 GiB parts (the card is FAT32).
#
# Why parts: Android formats removable storage as VFAT, which caps a file at
# 4 GiB, and the image is 12.6 GB.  The parts are concatenated at boot with MD
# linear (see the KDE handoff init).
#
# Prerequisites:
#   * phone in Android, USB debugging on, `adb devices` shows it;
#   * the microSD is mounted in Android (Settings > Storage, or:
#       adb shell sm list-volumes all
#       adb shell sm mount public:<disk>,<part>     # e.g. public:179,17
#     )
#   * the image file on this host.
#
# Usage:
#   tools/kl4-push-image.sh [IMAGE] [PART_MIB]
#     IMAGE     default: kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw
#     PART_MIB  default: 3900  (must stay below 4096)
#
# The card mount is auto-detected as /storage/XXXX-XXXX (the non-emulated
# volume).  Each part is size-checked after writing; a failed part is retried.
#
# After it finishes, boot the KDE handoff blob; its init mounts the card,
# assembles /dev/md0 from kde.part0..N and mounts Btrfs subvol=root from it.

set -u -o pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
IMG=${1:-$ROOT/kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw}
PART_MIB=${2:-3900}

[ -f "$IMG" ] || { echo "image not found: $IMG" >&2; exit 2; }
(( PART_MIB < 4096 )) || { echo "PART_MIB must be below 4096 (FAT32 limit)" >&2; exit 2; }
adb wait-for-device || { echo "no adb device" >&2; exit 2; }

# The SD card is the /storage/<8 hex>-<8 hex> volume (not "emulated"/"self").
DEST=""
for v in $(adb shell ls /storage 2>/dev/null | tr -d '\r'); do
	case "$v" in emulated|self) continue ;; esac
	if adb shell "[ -d /storage/$v ]" 2>/dev/null; then DEST=/storage/$v; break; fi
done
[ -n "$DEST" ] || { echo "no mounted SD card under /storage - mount it in Android first" >&2; exit 2; }
echo "card mount: $DEST"

TOTAL_MIB=$(( ( $(stat -c %s "$IMG") + 1048575 ) / 1048576 ))
FREE_MIB=$(adb shell "df -k $DEST" | awk '/[0-9]%/{print int($4/1024)}' | tail -1)
echo "image ${TOTAL_MIB} MiB, free on card ${FREE_MIB:-?} MiB"
[ -n "${FREE_MIB:-}" ] && (( FREE_MIB > TOTAL_MIB )) || { echo "not enough space on the card" >&2; exit 2; }
read -r -p "This overwrites kde.part* on the card. Continue? [y/N] " ans
[ "$ans" = y ] || [ "$ans" = Y ] || exit 1

i=0
off=0
while (( off < TOTAL_MIB )); do
	n=$PART_MIB
	(( off + n > TOTAL_MIB )) && n=$(( TOTAL_MIB - off ))
	echo "=== part $i: ${off}..$(( off + n )) MiB  $(date '+%T')"
	ok=0
	for try in 1 2 3; do
		adb wait-for-device
		# progress goes to the terminal (stderr), never into the file
		dd if="$IMG" bs=1M skip="$off" count="$n" status=progress \
			| adb shell "cat > $DEST/kde.part$i"
		sz=$(adb shell "stat -c %s $DEST/kde.part$i" 2>/dev/null | tr -d '\r')
		if [ "$sz" = "$(( n * 1048576 ))" ]; then
			echo "part $i OK ($sz bytes)"
			ok=1
			break
		fi
		echo "part $i attempt $try bad size '${sz:-none}' (want $(( n * 1048576 )))"
		sleep 3
	done
	(( ok )) || { echo "giving up on part $i - rerun to retry from the start" >&2; exit 3; }
	off=$(( off + n ))
	i=$(( i + 1 ))
done
echo "all $i parts pushed to $DEST $(date '+%T')"
adb shell "ls -l $DEST/kde.part*" 2>&1
