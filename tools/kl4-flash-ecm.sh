#!/bin/bash
# kl4-flash-ecm.sh - write the Fedora KDE image to the phone microSD over the
# ECM network link (the reliable channel), from the phone side.
#
# How it works:
#   1. the RAM-boot initramfs gadget (1d6b:0104) is running, usb0 up;
#   2. the mass-storage LUN is unbound so the host can no longer touch the card;
#   3. the phone runs   nc -l -p 4444 -e /tmp/recv.sh
#      where recv.sh is   dd of=/dev/mmcblk0 bs=1M conv=fsync; record rc
#      (dd's stdio IS the socket: no pipe, so a closed launcher session
#      cannot half-close the connection - that bug cost the first attempt);
#   4. the host streams the raw image into that TCP stream, logging how many
#      bytes it has sent every 5 s, and the phone's card write progress every
#      10 s (read back over a net-console port);
#   5. the phone hashes exactly the image length back from the card and we
#      compare it with the host source hash.
#
# Safety:
#   * ONLY /dev/mmcblk0 on the phone (the microSD). eMMC is /dev/mmcblk1 and is
#     never referenced.
#   * the phone must report exactly 30930944 sectors for mmcblk0.
#   * the image must be exactly 12605980672 bytes.
#
# Usage:
#   tools/kl4-flash-ecm.sh [--image FILE] [--no-verify] [--dry-run]
# Exit: 0 verified, 3 verify failed, 4 stream failed, 2 setup error.

set -u -o pipefail
ROOT=/home/logisiteau/pop9-work
SH=$ROOT/tools/kl4-sh.sh
LOGD=$ROOT/logs
IMG=$ROOT/kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw
EXPECTED_BYTES=12605980672
EXPECTED_SECTORS=30930944
VERIFY=1
DRY=0

while [ $# -gt 0 ]; do
	case "$1" in
		--image) IMG=$2; shift 2 ;;
		--no-verify) VERIFY=0; shift ;;
		--dry-run) DRY=1; shift ;;
		-h|--help) sed -n '2,32p' "$0"; exit 0 ;;
		*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*"; exit 2; }

PORT=${KL4_PORT:-}
if [ -z "$PORT" ]; then
	for try in 1 2 3; do
		for P in 2323 2324 2325 2326; do
			if printf 'echo KL4OK\n' | KL4_PORT=$P timeout 15 "$SH" 5 2>/dev/null | grep -q KL4OK; then
				PORT=$P
				break 2
			fi
		done
		sleep 2
	done
fi
[ -n "$PORT" ] || die "no net console port (2323-2326) reachable"

mkdir -p "$LOGD"
LOG=$LOGD/flash-ecm-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1
say "log: $LOG"

# Run a snippet on the phone (one-shot listeners respawn after ~1 s, so retry
# across ports). Reads the snippet from stdin, prints the phone output.
phone() {
	local secs=$1 script P out
	script=$(cat)
	for P in $PORT 2323 2324 2325 2326; do
		[ -n "$P" ] || continue
		out=$(printf '%s\n' "$script" | KL4_PORT=$P timeout $((secs + 20)) "$SH" "$secs" 2>&1)
		case "$out" in
			*"no output from"*) continue ;;
		esac
		PORT=$P
		printf '%s\n' "$out"
		return 0
	done
	return 1
}

lsusb -d 1d6b:0104 >/dev/null 2>&1 || die "phone gadget 1d6b:0104 not on USB - boot the RAM kernel first"
[ -f "$IMG" ] || die "image not found: $IMG"
IMG_BYTES=$(stat -c %s "$IMG")
[ "$IMG_BYTES" = "$EXPECTED_BYTES" ] || die "image is $IMG_BYTES bytes, expected $EXPECTED_BYTES"

say "checking the card from the phone side..."
CHECK=$(phone 10 <<'EOF'
S=$(cat /sys/block/mmcblk0/size 2>/dev/null)
echo "card_sectors=${S:-none}"
echo "lun=$(cat /sys/kernel/config/usb_gadget/g1/functions/mass_storage.0/lun.0/file 2>/dev/null)"
EOF
)
echo "$CHECK"
echo "$CHECK" | grep -q "card_sectors=$EXPECTED_SECTORS" || die "phone mmcblk0 is not $EXPECTED_SECTORS sectors - refusing"
say "card confirmed: $EXPECTED_SECTORS sectors"

if (( DRY )); then say "DRY RUN - checks passed, nothing written"; exit 0; fi

say "unbinding the mass-storage LUN (host must lose the card)..."
phone 10 <<'EOF'
echo '' > /sys/kernel/config/usb_gadget/g1/functions/mass_storage.0/lun.0/file 2>/dev/null
echo "lun_now=$(cat /sys/kernel/config/usb_gadget/g1/functions/mass_storage.0/lun.0/file 2>/dev/null)"
EOF

say "installing /tmp/recv.sh and starting the receiver on the phone..."
phone 15 <<'EOF'
rm -f /tmp/stream-done /tmp/dd-err
cat > /tmp/recv.sh <<'RECV'
#!/bin/sh
dd of=/dev/mmcblk0 bs=1M conv=fsync 2>/tmp/dd-err
rc=$?
echo "rc=$rc" > /tmp/stream-done
tail -c 200 /tmp/dd-err 2>/dev/null | tr '\r' '\n' | tail -1 >> /tmp/stream-done
RECV
chmod +x /tmp/recv.sh
nc -l -p 4444 -e /tmp/recv.sh </dev/null >/dev/null 2>&1 &
sleep 1
ps | grep -q 'nc -l -p 4444' && echo RECEIVER_STARTED || echo RECEIVER_NOT_RUNNING
EOF

say "streaming $IMG_BYTES bytes from the host..."

# ---- progress samplers ------------------------------------------------------
# A flag FILE, not a variable: the samplers run in subshells that keep their
# own copy of the parent's variables.
SAMPLE_FLAG=$LOGD/.streaming-$$
rm -f "$SAMPLE_FLAG"
phone_progress() {
	while [ ! -e "$SAMPLE_FLAG" ]; do
		local out
		out=$(phone 8 <<'EOF'
tail -c 120 /tmp/dd-err 2>/dev/null | tr '\r' '\n' | tail -1
awk '{print "card_sectors="$7}' /sys/block/mmcblk0/stat 2>/dev/null
EOF
)
		printf '[%s] phone: %s\n' "$(date +%T)" "$(echo "$out" | tr '\n' ' ')"
		sleep 10
	done
}
host_progress() {
	while [ ! -e "$SAMPLE_FLAG" ]; do
		local w=0 p
		p=$(pgrep -n -f 'nc -w 60 192.168.42.2 4444' || true)
		if [ -n "$p" ] && [ -r "/proc/$p/io" ]; then
			w=$(awk '/^wchar/{print $2}' "/proc/$p/io" 2>/dev/null)
		fi
		printf '[%s] host->socket: %s MiB\n' "$(date +%T)" "$(( ${w:-0} / 1048576 ))"
		sleep 5
	done
}
host_progress &
HP=$!
phone_progress &
PP=$!

START=$(date +%s)
dd if="$IMG" bs=1M status=progress 2>/dev/null | nc -w 60 192.168.42.2 4444
STREAM_RC=${PIPESTATUS[0]}
touch "$SAMPLE_FLAG"
wait "$HP" "$PP" 2>/dev/null
rm -f "$SAMPLE_FLAG"
ELAPSED=$(( $(date +%s) - START ))
say "host stream finished rc=$STREAM_RC in ${ELAPSED}s ($(( IMG_BYTES / (ELAPSED > 0 ? ELAPSED : 1) / 1048576 )) MiB/s)"
(( STREAM_RC == 0 )) || die "host stream failed (dd/nc rc=$STREAM_RC) - the card write is incomplete"

say "waiting for the phone to finish writing/syncing..."
DONE=""
for i in $(seq 1 120); do
	OUT=$(phone 10 <<'EOF'
if [ -f /tmp/stream-done ]; then echo DONE; cat /tmp/stream-done; else echo WAIT; fi
EOF
)
	if echo "$OUT" | grep -q DONE; then DONE=$OUT; break; fi
	sleep 5
done
echo "$DONE"
echo "$DONE" | grep -q 'rc=0' || die "phone dd did not report success"

if (( VERIFY )); then
	say "verifying: phone reads $EXPECTED_BYTES back from the card and hashes them..."
	SOURCE_SHA=$(sha256sum "$IMG" | awk '{print $1}')
	say "source sha256 = $SOURCE_SHA"
	VERIFY_OUT=$(phone 900 <<EOF
head -c $EXPECTED_BYTES /dev/mmcblk0 | sha256sum
echo VERIFY_DONE
EOF
)
	echo "$VERIFY_OUT"
	READ_SHA=$(echo "$VERIFY_OUT" | awk '/^[0-9a-f]{64} /{print $1; exit}')
	[ -n "$READ_SHA" ] || die "no readback hash produced"
	if [ "$READ_SHA" != "$SOURCE_SHA" ]; then
		say "RESULT: VERIFY FAILED ($READ_SHA != $SOURCE_SHA)"
		exit 3
	fi
	say "RESULT: VERIFIED - card matches the image ($READ_SHA)"
fi
say "done. Card contains KDE; boot the KDE handoff blob next."
exit 0
