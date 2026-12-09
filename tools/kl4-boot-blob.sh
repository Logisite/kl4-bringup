#!/bin/bash
# kl4-boot-blob.sh <blob> [poll-seconds]
#
# One RAM-boot attempt, reproducing the manual sequence that works:
#   reboot to LK fastboot -> stage blob to DRAM -> underflow jump -> poll USB.
# No flash, no erase, no storage writes: stage is a DRAM download, jump is the
# usb_read underflow, capture is oem pull.
#
# Differences from kl4-cycle*.sh (which mis-handled the jump):
#   * every fastboot/adb call has a timeout, so a dead endpoint cannot hang;
#   * stage output is shown and its exit status is checked (no `| tail`);
#   * no separate "wait for USB drop" phase - a taken jump can leave LK
#     enumerated, so we poll straight for the result;
#   * polls gadget / android / fastboot in one loop and logs the USB state.
#
# Exit: 0 gadget, 10 android, 11 fastboot, 12 nothing, 2/3 setup errors.
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
ADB=/home/logisiteau/Android/Sdk/platform-tools/adb
FB=/home/logisiteau/Android/Sdk/platform-tools/fastboot
EV=$ROOT/re/lk-audit/evidence
LOGD=$ROOT/logs

if [ $# -lt 1 ]; then echo "usage: $0 <blob> [poll-seconds]"; exit 2; fi
case "$1" in
	/*) BLOB=$1 ;;
	*)  BLOB=$ROOT/$1 ;;
esac
POLL=${2:-120}
[ -s "$BLOB" ] || { echo "no such blob: $BLOB"; exit 2; }

mkdir -p "$LOGD"
NAME=$(basename "$BLOB" .blob)
LOG=$LOGD/kl4-boot-$NAME-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1

t0=$(date +%s)
log() { echo "[+$(( $(date +%s) - t0 ))s] $*"; }
has() { lsusb -d "$1" >/dev/null 2>&1; }
usbstate() { lsusb | grep -oiE '18d1:[0-9a-f]{4}|1d6b:0104|1782:[0-9a-f]{4}' | tr '\n' ' '; }

# pick the shim that matches the blob layout: v2 puts the DTB at 0xC3400000
if [ -n "${KL4_SHIM:-}" ]; then
	SHIM=$KL4_SHIM
elif [ "$(xxd -s 0x3400000 -l 4 -p "$BLOB" 2>/dev/null)" = "d00dfeed" ]; then
	SHIM=$ROOT/re/lk-audit/scratch/boot_el2_v2.bin
else
	SHIM=$ROOT/re/lk-audit/scratch/boot_el2.bin
fi

log "blob $BLOB ($(stat -c%s "$BLOB") bytes)"
log "shim $SHIM"
REL=${BLOB#"$ROOT"/}
if [ -s "$BLOB.sha256" ]; then
	( cd "$ROOT" && sha256sum -c "$REL.sha256" ) || { log "blob hash mismatch"; exit 3; }
else
	log "WARNING: no $REL.sha256 - booting an unverified blob"
fi

# ---------- 1. reach LK fastboot ----------
if has 18d1:4ee0; then
	log "already in LK fastboot"
elif has 18d1:4ee8 || has 1782:4003; then
	log "Android present, rebooting to bootloader"
	timeout 15 "$ADB" reboot bootloader >/dev/null 2>&1
	sleep 5
else
	log "no phone on USB ($(usbstate))"
	log "if it is sitting in the initramfs gadget, power-cycle it first"
	exit 2
fi
for i in $(seq 1 30); do has 18d1:4ee0 && break; sleep 1; done
has 18d1:4ee0 || { log "LK fastboot never appeared ($(usbstate))"; exit 2; }

# ---------- 2. stage ----------
if ! timeout 10 "$FB" getvar version >/dev/null 2>&1; then
	log "fastboot endpoint dead - power-cycle the phone and rerun"
	exit 2
fi
log "fastboot ready; staging"
timeout 180 python3 "$EV/fbstage.py" "$BLOB"
rc=$?
[ $rc -eq 0 ] || { log "stage failed rc=$rc"; exit 3; }
log "staged"

# ---------- 3. jump ----------
( cd "$EV" && timeout 60 python3 fbrun.py --shell "$SHIM" --shell-addr 0x9F15F000 --template "$EV/tmpl1.bin" )
log "fbrun rc=$?"

# ---------- 4. poll for the result ----------
mode=nothing
for i in $(seq 1 "$POLL"); do
	if has 1d6b:0104; then mode=gadget; log "GADGET at ${i}s"; break; fi
	if has 18d1:4ee8 || has 1782:4003; then mode=android; log "ANDROID at ${i}s"; break; fi
	if [ "$i" -gt 20 ] && has 18d1:4ee0; then mode=fastboot; log "FASTBOOT at ${i}s (jump missed)"; break; fi
	if [ $((i % 15)) -eq 0 ]; then log "wait ${i}s: $(usbstate)"; fi
	sleep 1
done
log "RESULT=$mode"

case "$mode" in
	gadget)  exit 0 ;;
	android)
		# A return to Android can mean the kernel crashed after us.  Grab the
		# previous kernel log from DropBox before it rotates away.
		log "Android is back - capturing the previous kernel log from DropBox"
		for i in $(seq 1 90); do "$ADB" get-state >/dev/null 2>&1 && break; sleep 2; done
		for i in $(seq 1 90); do
			[ "$("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break
			sleep 2
		done
		KL=$LOGD/lastkmsg-$(date +%Y%m%d-%H%M%S).txt
		"$ADB" shell 'dumpsys dropbox --print SYSTEM_LAST_KMSG' 2>/dev/null \
			| tr -d '\r' > "$KL"
		log "kernel log saved: $KL ($(wc -l < "$KL" 2>/dev/null || echo 0) lines)"
		grep -aE 'Kernel panic|Unable to handle|Internal error|BUG:|nobody cared|Modules linked' \
			"$KL" 2>/dev/null | tail -8
		exit 10 ;;
	fastboot)
		# LK is back: its own log buffer explains resets better than guessing.
		log "fastboot is back - pulling the LK log buffer"
		python3 "$EV/fbpull.py" "oem pull log_buffer" \
			"$LOGD/lk-log-$(date +%Y%m%d-%H%M%S).bin" 0 25 2>&1 | tail -2
		exit 11 ;;
	*)
		log "nothing came back; power-cycle needed"
		exit 12 ;;
esac
