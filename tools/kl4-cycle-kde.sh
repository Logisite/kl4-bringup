#!/bin/bash
# kl4-cycle.sh - one complete RAM-boot attempt, automated end to end.
#
# Rationale: the slow part of each experiment was a human waiting for the
# 60 s deadman and then power-cycling. Now the shim resets in 20 s, a driver
# spin panics at ~10 s (watchdog_thresh=5 + softlockup_panic), and this script
# does stage -> jump -> wait for the USB drop -> capture in one go.
#
# Capture paths:
#   Android comes back  -> pstore entry in dropbox (panic/softlockup backtrace)
#   LK fastboot comes back -> oem pull of the kernel printk ring at 0xC26E6920
#   gadget comes back    -> success
#
# Read-only with respect to storage: stage is a download to DRAM, jump is the
# usb_read underflow, capture is oem pull.
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
ADB=/home/logisiteau/Android/Sdk/platform-tools/adb
FB=/home/logisiteau/Android/Sdk/platform-tools/fastboot
BLOB=$ROOT/kde-full/kl4-boot-kde.blob
EV=$ROOT/re/lk-audit/evidence
SHIM=$ROOT/re/lk-audit/scratch/boot_el2.bin
OUT=/tmp/opencode
mkdir -p "$OUT"

t0=$(date +%s)
log() { echo "[+$(( $(date +%s) - t0 ))s] $*"; }
has() { lsusb -d "$1" >/dev/null 2>&1; }

# ---------- 1. get to LK fastboot ----------
if has 18d1:4ee0; then
	log "already in LK fastboot"
elif has 18d1:4ee8 || has 1782:4003; then
	log "Android present, rebooting to bootloader"
	$ADB reboot bootloader >/dev/null 2>&1
	sleep 5
else
	log "no phone on USB (18d1:4ee8, 1782:4003, 18d1:4ee0) - power it on or plug it in"
	exit 2
fi
for i in $(seq 1 20); do has 18d1:4ee0 && break; sleep 1; done
has 18d1:4ee0 || { log "LK fastboot never appeared"; exit 2; }
$FB getvar version >/dev/null 2>&1 || { log "fastboot not answering"; exit 2; }
log "LK fastboot responsive"

# ---------- 2. stage ----------
(cd "$ROOT" && sha256sum -c kde-full/kl4-boot-kde.blob.sha256) || { log "blob hash mismatch"; exit 3; }
python3 "$EV/fbstage.py" "$BLOB" 2>&1 | tail -1
log "staged"

# ---------- 3. jump ----------
# fbrun's --template default is relative to cwd, so run it from evidence/.
if ! (cd "$EV" && python3 fbrun.py --shell "$SHIM" --shell-addr 0x9F15F000 \
	--template "$EV/tmpl1.bin" 2>&1 | tail -4); then
	log "fbrun failed - aborting before the drop wait"
	exit 4
fi

# ---------- 4. wait for it to leave the bus, then come back ----------
gone=0
for i in $(seq 1 40); do
	if ! has 18d1:4ee0; then gone=1; log "left USB"; break; fi
	sleep 1
done
if [ "$gone" != 1 ]; then
	log "device never dropped - jump likely missed; not reading stale RAM"
	exit 5
fi

mode=none
for i in $(seq 1 180); do
	if has 1d6b:0104; then mode=gadget; break; fi
	if has 18d1:4ee8 || has 1782:4003; then mode=android; break; fi
	if has 18d1:4ee0; then mode=fastboot; break; fi
	sleep 1
done
log "return mode=$mode"

# ---------- 5. capture ----------
case "$mode" in
fastboot)
	sleep 3   # let LK finish bringing the port up
	python3 "$EV/fbpull.py" "oem pull 0xC26E6920" "$OUT/logbuf.bin" 131072 25 2>&1 | tail -2
	echo '--- tail of kernel printk ring (physical 0xC26E6920) ---'
	strings -n 6 "$OUT/logbuf.bin" 2>/dev/null | tail -45
	;;
android)
	log "Android is back; waiting for adb + boot_completed before reading DropBox"
	for i in $(seq 1 90); do
		$ADB get-state >/dev/null 2>&1 && break
		sleep 2
	done
	for i in $(seq 1 90); do
		bc=$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
		[ "$bc" = "1" ] && break
		sleep 2
	done
	$ADB shell 'dumpsys dropbox --print SYSTEM_LAST_KMSG' > "$OUT/dropbox.txt" 2>&1
	echo '--- newest SYSTEM_LAST_KMSG, markers ---'
	grep -n -E 'SYSTEM_LAST_KMSG|KL4|Call trace|Internal error|Unable to handle|watchdog:|soft lockup|BUG:|Kernel panic|SError|sprd' "$OUT/dropbox.txt" | tail -60
	;;
gadget)
	log "GADGET ENUMERATED - check /dev/ttyACM0"
	;;
*)
	log "nothing came back; power-cycle needed"
	;;
esac

log "cycle done"
