#!/bin/bash
# kl4-flash-chunked.sh - write the Fedora KDE image to the phone microSD in
# chunks, resuming after a USB reset instead of starting over.
#
# Each chunk re-checks the target identity and re-opens /dev/sdb, so a
# mid-write disconnect costs at most one chunk.  Progress is logged, and
# --start lets a later run continue where this one stopped.
#
# Safety (same as kl4-flash-kde.sh):
#   * target is ALWAYS /dev/sdb, never another device;
#   * it must be vendor "Linux", model "File-Stor Gadget", 30930944 sectors;
#   * the image must be exactly 12605980672 bytes;
#   * only the microSD is ever written (never the eMMC).
#
# Usage:
#   tools/kl4-flash-chunked.sh [--chunk MB] [--start MB] [--retries N]
#                              [--image FILE] [--verify] [--dry-run]
# Exit: 0 written (and verified if asked), 3 verify failed, 4 write incomplete.

set -u -o pipefail
ROOT=/home/logisiteau/pop9-work
LOGD=$ROOT/logs
IMG=$ROOT/kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw
TARGET=/dev/sdb
EXPECTED_IMAGE_BYTES=12605980672
EXPECTED_SIZE_SECTORS=30930944
EXPECTED_VENDOR="Linux"
EXPECTED_MODEL="File-Stor Gadget"
CHUNK_MB=64
START_MB=0
RETRIES=6
VERIFY=0
DRY=0

while [ $# -gt 0 ]; do
	case "$1" in
		--chunk) CHUNK_MB=$2; shift 2 ;;
		--start) START_MB=$2; shift 2 ;;
		--retries) RETRIES=$2; shift 2 ;;
		--image) IMG=$2; shift 2 ;;
		--verify) VERIFY=1; shift ;;
		--dry-run) DRY=1; shift ;;
		-h|--help) sed -n '2,22p' "$0"; exit 0 ;;
		*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*"; exit 2; }

mkdir -p "$LOGD"
LOG=$LOGD/flash-chunked-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1
say "log: $LOG"

[ -f "$IMG" ] || die "image not found: $IMG"
IMG_BYTES=$(stat -c %s "$IMG")
[ "$IMG_BYTES" = "$EXPECTED_IMAGE_BYTES" ] || die "image is $IMG_BYTES bytes, expected $EXPECTED_IMAGE_BYTES"
TOTAL_MB=$(( IMG_BYTES / 1048576 ))
[ $(( START_MB * 1048576 )) -le "$IMG_BYTES" ] || die "--start beyond the image end"
say "image $IMG_BYTES bytes ($TOTAL_MB MiB), chunk ${CHUNK_MB} MiB, start ${START_MB} MiB"

check_target() {
	[ -b "$TARGET" ] || { echo "  $TARGET not present"; return 1; }
	local sz ven mod
	sz=$(cat /sys/block/sdb/size 2>/dev/null | awk '{$1=$1;print}')
	ven=$(cat /sys/block/sdb/device/vendor 2>/dev/null | awk '{$1=$1;print}')
	mod=$(cat /sys/block/sdb/device/model 2>/dev/null | awk '{$1=$1;print}')
	echo "  $TARGET size=$sz vendor='$ven' model='$mod'"
	[ "$sz" = "$EXPECTED_SIZE_SECTORS" ] && [ "$ven" = "$EXPECTED_VENDOR" ] && [ "$mod" = "$EXPECTED_MODEL" ]
}

wait_target() { # $1 = seconds
	local i
	for i in $(seq 1 "$1"); do check_target >/dev/null 2>&1 && return 0; sleep 1; done
	return 1
}

if (( DRY )); then
	say "DRY RUN - target check:"
	check_target || say "target not ready (expected when the phone is not in gadget mode)"
	say "would write ${CHUNK_MB} MiB chunks from ${START_MB} MiB"
	exit 0
fi

mi=$START_MB
while [ $(( mi * 1048576 )) -lt "$IMG_BYTES" ]; do
	n=$CHUNK_MB
	[ $(( (mi + n) * 1048576 )) -gt "$IMG_BYTES" ] && n=$(( (IMG_BYTES - mi * 1048576 + 1048575) / 1048576 ))
	try=0
	ok=0
	while [ $try -le "$RETRIES" ]; do
		if wait_target 60; then
			t0=$(date +%s)
			if dd if="$IMG" of="$TARGET" bs=1M skip="$mi" seek="$mi" count="$n" conv=notrunc status=none 2>"$LOGD/.chunk-err"; then
				t1=$(date +%s)
				d=$(( t1 - t0 )); [ $d -lt 1 ] && d=1
				say "chunk ${mi}..$(( mi + n )) MiB OK in ${d}s ($(( n / d )) MiB/s)"
				ok=1
				break
			fi
			say "chunk ${mi} failed (try $try): $(tr '\n' ' ' < "$LOGD/.chunk-err")"
		else
			say "target not ready (try $try) - waiting for re-enumeration"
		fi
		try=$(( try + 1 ))
		sleep 3
	done
	[ "$ok" = 1 ] || die "giving up at ${mi} MiB - resume later with --start ${mi}"
	mi=$(( mi + n ))
done
say "all chunks written ($TOTAL_MB MiB)"

if (( VERIFY )); then
	say "verifying: reading the image back from the card and hashing..."
	wait_target 60 || die "target gone before verify"
	SOURCE_SHA=$(sha256sum "$IMG" | awk '{print $1}')
	say "source sha256 = $SOURCE_SHA"
	READ_SHA=$(head -c "$IMG_BYTES" "$TARGET" | sha256sum | awk '{print $1}')
	say "readback sha256 = $READ_SHA"
	[ "$READ_SHA" = "$SOURCE_SHA" ] || { say "RESULT: VERIFY FAILED"; exit 3; }
	say "RESULT: VERIFIED"
fi
say "done"
exit 0
