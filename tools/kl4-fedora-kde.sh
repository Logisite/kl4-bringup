#!/bin/bash
# kl4-fedora.sh - one command from Android to a Fedora shell.
#
#   tools/kl4-fedora.sh              Android -> RAM boot -> Fedora, report state
#   tools/kl4-fedora.sh --shell      ... and drop into the SSH shell
#   tools/kl4-fedora.sh --push       force an adb push of the image first
#   tools/kl4-fedora.sh --verify     sha256 the image on the card (slow, 3 GiB)
#   tools/kl4-fedora.sh --restart    if already in Fedora, reboot to Android first
#   tools/kl4-fedora.sh --no-push    never push, only use what is on the card
#
# The image travels over adb (16.9 MB/s measured) and never over the ECM link
# (6.9 KiB/s measured). The ECM/net-console path is only used to trigger the
# initramfs handoff, and SSH is used once systemd is up.
#
# Read-only with respect to eMMC: the only storage write is the image file on
# the microSD's FAT partition, plus whatever Fedora itself writes inside the
# loop-mounted image.
set -u -o pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ADB=/home/logisiteau/Android/Sdk/platform-tools/adb
IMG=$ROOT/kde-full/fedora-root.img
IMGSHA_FILE=$IMG.sha256
BLOB=$ROOT/kde-full/kl4-boot-kde.blob
RUN=$ROOT/run
mkdir -p "$RUN"

PUSH=auto        # auto | force | never
VERIFY=0
SHELL_AT_END=0
RESTART=0
TIMEOUT=180

while [ $# -gt 0 ]; do
	case "$1" in
	--push)    PUSH=force ;;
	--no-push) PUSH=never ;;
	--verify)  VERIFY=1 ;;
	--shell)   SHELL_AT_END=1 ;;
	--restart) RESTART=1 ;;
	--timeout) shift; TIMEOUT=${1:-180} ;;
	-h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
	*) echo "kl4-fedora: unknown option $1" >&2; exit 2 ;;
	esac
	shift
done

t0=$(date +%s)
log() { echo "[+$(( $(date +%s) - t0 ))s] $*"; }
die() { log "ERROR: $*"; exit 1; }

SSH_OPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=6"
ssh_ok() { ssh $SSH_OPTS root@192.168.42.2 true >/dev/null 2>&1; }
ssh_run() { ssh $SSH_OPTS root@192.168.42.2 "$@"; }

# Net-console one-shot. The initramfs runs four listeners (2323-2326); any of
# them will do, and a wedged one does not block the others.
net_cmd() {
	local port
	for port in 2323 2324 2325 2326; do
		if printf '%s\n' "$1" | timeout 8 nc 192.168.42.2 "$port" 2>/dev/null | grep -q .; then
			return 0
		fi
	done
	return 1
}
net_out() {
	local port out
	for port in 2323 2324 2325 2326; do
		out=$(printf '%s\n' "$1" | timeout 10 nc 192.168.42.2 "$port" 2>/dev/null)
		if [ -n "$out" ]; then printf '%s\n' "$out"; return 0; fi
	done
	return 1
}

# ---------------------------------------------------------------- 0. already?
if ssh_ok; then
	if [ "$RESTART" = 0 ]; then
		log "already in Fedora (SSH answers) - nothing to do"
		ssh_run 'uname -r; systemctl is-system-running; findmnt -no SOURCE,FSTYPE,SIZE,USED,AVAIL /'
		[ "$SHELL_AT_END" = 1 ] && exec ssh $SSH_OPTS root@192.168.42.2
		exit 0
	fi
	log "in Fedora; --restart: rebooting the phone"
	# systemctl reboot has been seen to sit in shutdown for minutes on this
	# loop-mounted root, so force it: the ext4 journal covers the root, and
	# the FAT only holds the image file.
	ssh_run 'systemctl reboot -f' >/dev/null 2>&1 || ssh_run 'reboot -f' >/dev/null 2>&1
	for i in $(seq 1 60); do
		ssh_ok || break
		sleep 1
	done
	if ssh_ok; then
		die "phone still answers SSH after 60s - software reboot is stuck; power-cycle it"
	fi
	log "SSH dropped - reset in progress"
	for i in $(seq 1 90); do
		"$ADB" get-state >/dev/null 2>&1 && break
		sleep 2
	done
fi

# ------------------------------------------------------------ 1. host preflight
( cd "$ROOT" && sha256sum -c "$BLOB.sha256" >/dev/null 2>&1 ) || die "blob hash mismatch ($BLOB)"
[ -f "$IMG" ] || die "missing $IMG"
IMGSZ=$(stat -c%s "$IMG")
IMGSUM=$(cut -d' ' -f1 "$IMGSHA_FILE")

# ------------------------------------------------------- 2. Android: the image
if "$ADB" get-state >/dev/null 2>&1; then
	log "Android on adb"
	SD=""
	for i in $(seq 1 40); do
		SD=$("$ADB" shell 'ls -d /storage/*/ 2>/dev/null' 2>/dev/null | tr -d '\r' \
			| grep -vE '/storage/(emulated|self)/' | head -1)
		[ -n "$SD" ] && break
		log "waiting for the SD volume to be published ..."
		sleep 2
	done
	[ -n "$SD" ] || die "Android has not published the SD card (unlock the phone / remount the card)"
	log "card: $SD"

	CARDSZ=$("$ADB" shell "stat -c%s '$SD/fedora-root.img' 2>/dev/null" 2>/dev/null | tr -d '\r')
	[ -n "$CARDSZ" ] || CARDSZ=0

	NEED_PUSH=0
	[ "$CARDSZ" != "$IMGSZ" ] && NEED_PUSH=1
	if [ "$PUSH" = force ]; then NEED_PUSH=1; fi
	if [ "$PUSH" = never ]; then NEED_PUSH=0; fi

	if [ "$NEED_PUSH" = 1 ]; then
		[ "$PUSH" = never ] && die "image missing/short on the card and --no-push was given"
		log "pushing $IMGSZ bytes over adb ..."
		if ! "$ADB" push "$IMG" "$SD/fedora-root.img" >"$RUN/push.out" 2>&1; then
			die "adb push failed (see $RUN/push.out)"
		fi
		log "push done: $(tr '\r' '\n' <"$RUN/push.out" | grep -vE '^\s*$' | tail -1)"
		# FUSE writes back after close; wait for the size to settle.
		for i in $(seq 1 120); do
			CARDSZ=$("$ADB" shell "stat -c%s '$SD/fedora-root.img' 2>/dev/null" 2>/dev/null | tr -d '\r')
			[ "$CARDSZ" = "$IMGSZ" ] && break
			sleep 5
		done
		[ "$CARDSZ" = "$IMGSZ" ] || die "card image did not reach $IMGSZ bytes (at $CARDSZ)"
	else
		log "card image already $CARDSZ bytes - no push"
	fi

	if [ "$VERIFY" = 1 ]; then
		log "sha256 on the card (this reads 3 GiB) ..."
		GOT=$("$ADB" shell "sha256sum '$SD/fedora-root.img'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1)
		[ "$GOT" = "$IMGSUM" ] || die "hash mismatch on card: $GOT != $IMGSUM"
		log "card hash matches $IMGSUM"
	fi
else
	log "not on adb; continuing (gadget or fastboot)"
fi

# ------------------------------------------------- 3. Android/fastboot -> gadget
if lsusb -d 1d6b:0104 >/dev/null 2>&1 && ! "$ADB" get-state >/dev/null 2>&1; then
	log "already on the ramboot gadget - skipping the cycle"
else
	log "running the Android -> fastboot -> jump cycle"
	bash "$ROOT/tools/kl4-cycle-kde.sh" >"$RUN/cycle.out" 2>&1
	tail -n 6 "$RUN/cycle.out" | sed 's/^/    /'
	grep -q 'return mode=gadget' "$RUN/cycle.out" || die "cycle did not reach the gadget (see $RUN/cycle.out)"
fi

# ------------------------------------------------------ 4. wait for net console
for i in $(seq 1 30); do
	if net_cmd 'echo NET_OK'; then break; fi
	sleep 1
done
net_cmd 'echo NET_OK' || die "net console did not answer on 2323-2326"

# --------------------------------------------------- 5. verify + trigger handoff
log "handing off: mounting the card read-only, then unmounting before trigger"
REMOTE=$(cat <<EOF
umount /card 2>/dev/null
if mount -t vfat -o ro /dev/mmcblk0p1 /card 2>/dev/null; then
	SZ=\$(stat -c%s /card/fedora-root.img 2>/dev/null)
	echo "IMAGE_SIZE=\${SZ:-0}"
	umount /card
else
	echo "IMAGE_SIZE=0"
	SZ=0
fi
if [ "\${SZ:-0}" = "$IMGSZ" ]; then
	touch /tmp/kl4-go
	echo HANDOFF_TRIGGERED
else
	echo HANDOFF_ABORT
fi
EOF
)
OUT=$(net_out "$REMOTE")

echo "$OUT" | sed 's/^/    /'
echo "$OUT" | grep -q HANDOFF_TRIGGERED || die "handoff not triggered (card image missing or short)"
log "handoff triggered"

# ------------------------------------------------------------- 6. wait for SSH
for i in $(seq 1 $((TIMEOUT / 3))); do
	if ssh_ok; then log "Fedora SSH is up"; break; fi
	sleep 3
done
ssh_ok || die "Fedora did not answer on ssh within ${TIMEOUT}s"

# ----------------------------------------------------------------- 7. report
ssh_run '
echo "--- fedora ---"
grep -E "^(NAME|VERSION)=" /etc/os-release | tr "\n" " "; echo
uname -r
findmnt -no SOURCE,FSTYPE,SIZE,USED,AVAIL /
systemctl is-system-running
uptime
' | sed 's/^/    /'

log "done in $(( $(date +%s) - t0 ))s"
[ "$SHELL_AT_END" = 1 ] && exec ssh $SSH_OPTS root@192.168.42.2
exit 0
