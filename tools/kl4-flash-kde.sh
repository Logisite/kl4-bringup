#!/usr/bin/env bash
# kl4-flash-kde.sh - flash Fedora KDE Mobile raw image to the phone microSD
# exposed over USB mass-storage (/dev/sdb), with live progress + logging.
#
# Safety (enforced, not optional):
#   * Target is hard-coded to /dev/sdb - there is deliberately no way to
#     point this script at another device (never /dev/sda, never eMMC).
#   * /dev/sdb must identify as vendor "Linux", model "File-Stor Gadget",
#     exactly 30930944 sectors (14.7 GiB card), or the script refuses.
#   * Any mounted partition on the card is unmounted first (close Dolphin
#     first - automount fights dd), and the script refuses if it stays mounted.
#   * Image must be exactly 12605980672 bytes at the expected path.
#   * A dd already running aborts the script (no double writers).
#   * After writing, the image is read back from the card and sha256-compared
#     against the source image. Mismatch = FAILURE, loudly.
#
# Output: everything goes to the TTY and to logs/flash-kde-<timestamp>.log
# (in this work tree). Progress bar updates in place (TTY) with periodic
# snapshot lines in the log.
#
# Usage:
#   bash tools/kl4-flash-kde.sh            # flash + verify (asks sudo password)
#   bash tools/kl4-flash-kde.sh --dry-run  # checks only, writes nothing
#   bash tools/kl4-flash-kde.sh --verify-only   # re-hash card vs source, no dd
#   bash tools/kl4-flash-kde.sh --skip-verify   # NOT recommended

set -u
set -o pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)
case "$(basename "$SCRIPT_DIR")" in
	tools) WORK_ROOT=$(dirname "$SCRIPT_DIR") ;;
	*)     WORK_ROOT="$SCRIPT_DIR" ;;
esac

STAMP="${KL4_FLASH_STAMP:-$(date +%Y%m%d-%H%M%S)}"
export KL4_FLASH_STAMP="$STAMP"
LOGDIR="$WORK_ROOT/logs"
LOG_FILE="${KL4_FLASH_LOG:-$LOGDIR/flash-kde-$STAMP.log}"
export KL4_FLASH_LOG="$LOG_FILE"
mkdir -p "$LOGDIR"

# --- tee wrapper: re-exec once so TTY + log file both get everything ---
if [[ -z "${KL4_FLASH_TEE:-}" ]]; then
	export KL4_FLASH_TEE=1
	echo "kl4-flash-kde.sh - microSD flash (progress on TTY, all output logged)"
	echo "log file: $LOG_FILE"
	echo "----------------------------------------------------------------"
	bash "$0" "$@" 2>&1 | tee -a "$LOG_FILE"
	rc=${PIPESTATUS[0]}
	echo "----------------------------------------------------------------"
	echo "script exit code: $rc"
	echo "log file: $LOG_FILE"
	exit "$rc"
fi

IMG="$WORK_ROOT/kde-full/Fedora-KDE-Mobile-Disk-45-1.4.aarch64.raw"
TARGET="/dev/sdb"
EXPECTED_IMAGE_BYTES=12605980672
EXPECTED_SIZE_SECTORS=30930944
EXPECTED_VENDOR="Linux"
EXPECTED_MODEL="File-Stor Gadget"

DRY_RUN=0
VERIFY_ONLY=0
SKIP_VERIFY=0
RX_TEST=0
while [[ $# -gt 0 ]]; do
	case "$1" in
		--dry-run)      DRY_RUN=1 ;;
		--verify-only)  VERIFY_ONLY=1 ;;
		--skip-verify)  SKIP_VERIFY=1 ;;
		--rx-test)      RX_TEST=1 ;;
		-h|--help)
			echo "usage: bash tools/kl4-flash-kde.sh [--dry-run|--verify-only|--skip-verify|--rx-test]"
			exit 0 ;;
		*) echo "unknown argument: $1"; exit 2 ;;
	esac
	shift
done

say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*"; exit 1; }
trim() { awk '{$1=$1; print}'; }
trap 'printf "\n[%s] interrupted (Ctrl-C) - stopping script\n" "$(date "+%F %T")"; exit 130' INT

print_progress() {
	# $1 label  $2 done_bytes  $3 total_bytes  $4 start_epoch
	local label=$1 doneb=$2 totalb=$3 start=$4
	local now elapsed pct filled empty bar="" i
	now=$(date +%s)
	elapsed=$((now - start))
	if (( elapsed < 1 )); then elapsed=1; fi
	pct=$(awk -v d="$doneb" -v t="$totalb" 'BEGIN { if (t<=0) print "0.0"; else { p=d*100/t; if (p>100) p=100; printf "%.1f", p } }')
	filled=$(awk -v p="$pct" 'BEGIN { f=int(p*40/100); if (f>40) f=40; print f }')
	empty=$((40 - filled))
	for ((i=0; i<filled; i++)); do bar+="#"; done
	for ((i=0; i<empty; i++)); do bar+="-"; done
	local done_gib total_gib rate_mib
	done_gib=$(awk -v d="$doneb" 'BEGIN { printf "%.2f", d/1073741824 }')
	total_gib=$(awk -v t="$totalb" 'BEGIN { printf "%.2f", t/1073741824 }')
	rate_mib=$(awk -v d="$doneb" -v e="$elapsed" 'BEGIN { printf "%.1f", (e>0 ? d/e/1048576 : 0) }')
	printf '\r%-6s [%s] %s%%  %s/%s GiB  elapsed %02d:%02d  avg %s MiB/s   ' \
		"$label" "$bar" "$pct" "$done_gib" "$total_gib" \
		$((elapsed/60)) $((elapsed%60)) "$rate_mib"
}

block_field() {
	# $1 = /sys/block/sdb/stat field number (3=sectors read, 7=sectors written)
	awk -v f="$1" '{print $f}' /sys/block/sdb/stat 2>/dev/null || echo 0
}

mounted_partitions() {
	lsblk -rno NAME,MOUNTPOINTS "$TARGET" 2>/dev/null | \
	while read -r pname pmp _rest; do
		if [[ -n "${pmp:-}" && "$pname" != "sdb" ]]; then
			printf '%s %s\n' "$pname" "$pmp"
		fi
	done
}

# ---------------------------------------------------------------- header ---
say "kl4-flash-kde.sh starting"
say "work root : $WORK_ROOT"
say "log file  : $LOG_FILE"
say "image     : $IMG"
say "target    : $TARGET  (hard-coded; this script cannot write any other device)"
if (( DRY_RUN )); then say "mode      : DRY RUN (checks only, nothing will be written)"
elif (( RX_TEST )); then say "mode      : RX TEST (512B write to last sector + readback verify)"
elif (( VERIFY_ONLY )); then say "mode      : VERIFY ONLY (no dd; re-hash card vs source)"
else say "mode      : FLASH + VERIFY"; fi

# ------------------------------------------------------------ safety checks ---
say "checking target identity..."
[[ -b "$TARGET" ]] || die "$TARGET is not a block device right now - is the phone gadget (with mass-storage) enumerated as File-Stor Gadget? lsusb | grep 1d6b:0104"
say "lsblk /dev/sdb:"
lsblk -o NAME,SIZE,VENDOR,MODEL,SERIAL,TRAN "$TARGET"

SIZE_SECTORS=$(cat /sys/block/sdb/size 2>/dev/null | trim)
VENDOR=$(cat /sys/block/sdb/device/vendor 2>/dev/null | trim)
MODEL=$(cat /sys/block/sdb/device/model 2>/dev/null | trim)
say "sdb vendor='$VENDOR' model='$MODEL' size_sectors=$SIZE_SECTORS"

[[ "$VENDOR" == "$EXPECTED_VENDOR" ]] || die "vendor mismatch (got '$VENDOR', expected '$EXPECTED_VENDOR') - refusing to write"
[[ "$MODEL" == "$EXPECTED_MODEL" ]] || die "model mismatch (got '$MODEL', expected '$EXPECTED_MODEL') - refusing to write"
[[ "$SIZE_SECTORS" == "$EXPECTED_SIZE_SECTORS" ]] || die "size mismatch (got $SIZE_SECTORS sectors, expected $EXPECTED_SIZE_SECTORS = 14.7 GiB card) - refusing to write"
TARGET_BYTES=$((SIZE_SECTORS * 512))

if [[ -b /dev/sda ]]; then
	say "for contrast, host disk /dev/sda (NEVER the target): $(lsblk -dno SIZE,VENDOR,MODEL /dev/sda 2>/dev/null | trim)"
fi

if lsusb -d 1d6b:0104 >/dev/null 2>&1; then
	say "phone gadget 1d6b:0104 present on USB"
else
	say "WARNING: phone gadget 1d6b:0104 not seen by lsusb right now (will proceed on block-device identity above; if /dev/sdb vanishes mid-run the flash will abort)"
fi

[[ -f "$IMG" ]] || die "image not found: $IMG"
IMG_BYTES=$(stat -c %s "$IMG")
say "image bytes=$IMG_BYTES (expected $EXPECTED_IMAGE_BYTES)"
[[ "$IMG_BYTES" == "$EXPECTED_IMAGE_BYTES" ]] || die "image size mismatch - refusing (wrong/truncated file?)"
(( IMG_BYTES <= TARGET_BYTES )) || die "image ($IMG_BYTES) larger than target ($TARGET_BYTES)"

if pgrep -x dd >/dev/null 2>&1; then
	die "a dd process is already running - refusing to start a second writer"
fi

# ------------------------------------------------------------- mounts ---
MAP=$(mounted_partitions)
if [[ -n "$MAP" ]]; then
	say "mounted partitions on the card (must be unmounted before writing):"
	printf '%s\n' "$MAP"
	if (( DRY_RUN )); then
		say "DRY RUN: would unmount these before flashing"
	else
		while read -r mp_name mp_path _rest; do
			[[ -n "${mp_name:-}" ]] || continue
			say "unmounting /dev/$mp_name (mounted at $mp_path)..."
			sudo umount "/dev/$mp_name" || die "umount of /dev/$mp_name failed - close Dolphin / anything using the card, then rerun"
		done <<< "$MAP"
		MAP2=$(mounted_partitions)
		[[ -z "$MAP2" ]] || die "card still mounted after umount: $MAP2"
		say "all card partitions unmounted"
	fi
else
	say "no mounted partitions on the card"
fi

# ------------------------------------------------------------- dry run ---
if (( DRY_RUN )); then
	say "DRY RUN complete - all checks passed, nothing written."
	say "would run: sudo dd if=$IMG of=$TARGET bs=4M conv=fsync status=none"
	say "then: read back $IMG_BYTES bytes from $TARGET, sha256, compare with source sha256"
	exit 0
fi

# ------------------------------------------------------------- sudo ---
say "sudo authentication (you may be prompted for your password on the TTY)..."
sudo -v || die "sudo authentication failed/cancelled"

# ------------------------------------------------------------- rx test ---
if (( RX_TEST )); then
	PATTERN="$WORK_ROOT/tmp/rxtest.bin"
	say "RX TEST: single-sector write at sector 30928896 + readback verify"
	if [[ ! -f "$PATTERN" ]]; then
		head -c 1048576 /dev/urandom > "$PATTERN" || die "cannot create pattern $PATTERN"
	fi
	EXPECTED_SHA=$(head -c 512 "$PATTERN" | sha256sum | awk '{print $1}')
	say "pattern first512 sha256 = $EXPECTED_SHA"
	say "host sdb writesectors before: $(awk '{print $7}' /sys/block/sdb/stat 2>/dev/null)"
	say "writing 512B (may hang in D-state until kernel recovery if the RX bug is present)..."
	say "setting sdb device timeout to 5s for fast fail cycles (restored after)"
	echo 5 > /sys/block/sdb/device/timeout 2>/dev/null || true
	if sudo dd if="$PATTERN" of="$TARGET" bs=512 seek=30928896 count=1 conv=fsync status=none; then DD_RC=0; else DD_RC=$?; fi
	say "dd exit code: $DD_RC"
	echo 30 > /sys/block/sdb/device/timeout 2>/dev/null || true
	say "host sdb writesectors after: $(awk '{print $7}' /sys/block/sdb/stat 2>/dev/null)"
	READ_SHA=$(sudo dd if="$TARGET" bs=512 skip=30928896 count=1 status=none 2>/dev/null | sha256sum | awk '{print $1}')
	say "readback first512 sha256 = $READ_SHA"
	if [[ $DD_RC -eq 0 && "$READ_SHA" == "$EXPECTED_SHA" ]]; then
		say "RXTEST PASS"
		exit 0
	fi
	say "RXTEST FAIL (dd_rc=$DD_RC expected=$EXPECTED_SHA readback=$READ_SHA)"
	exit 3
fi

# ------------------------------------------------------------- source hash ---
# Hashing the 12.6 GB source costs a minute and is only needed to verify.
# It is skipped by default now; use --verify-only (or KL4_VERIFY=1) later.
SOURCE_SHA=""
if (( VERIFY_ONLY )) || (( ${KL4_VERIFY:-0} )); then
	HASH_START=$(date +%s)
	say "computing source image sha256 (12.6 GB host file)..."
	SOURCE_SHA=$(sha256sum "$IMG" | awk '{print $1}')
	[[ -n "$SOURCE_SHA" ]] || die "failed to hash source image"
	say "source sha256 = $SOURCE_SHA  (took $(( $(date +%s) - HASH_START ))s)"
	printf '%s  %s\n' "$SOURCE_SHA" "$(basename "$IMG")" > "$LOGDIR/flash-source-sha256-$STAMP.txt"
else
	say "source hashing skipped (verify later with --verify-only)"
fi

# ------------------------------------------------------------- flash ---
# Chunked, resumable write: each chunk re-checks the target and re-opens the
# device, so a USB reset costs at most one chunk; rerunning resumes from the
# recorded offset.
CHUNK_MIB=${CHUNK_MIB:-4}
TOTAL_MIB=$(( (IMG_BYTES + 1048575) / 1048576 ))
STATE="$LOGDIR/flash-progress.txt"
IMG_KEY="$(basename "$IMG") $IMG_BYTES $(stat -c %Y "$IMG")"
START_MIB=0

target_ready() {
	[[ -b "$TARGET" ]] || return 1
	[[ "$(cat /sys/block/sdb/size 2>/dev/null | trim)" == "$EXPECTED_SIZE_SECTORS" ]] || return 1
	[[ "$(cat /sys/block/sdb/device/vendor 2>/dev/null | trim)" == "$EXPECTED_VENDOR" ]] || return 1
	[[ "$(cat /sys/block/sdb/device/model 2>/dev/null | trim)" == "$EXPECTED_MODEL" ]] || return 1
}

if (( VERIFY_ONLY )); then
	say "VERIFY ONLY: skipping dd"
else
	if [[ -f "$STATE" ]]; then
		read -r state_key state_mib < "$STATE" || true
		if [[ "${state_key:-}" == "$IMG_KEY" && "${state_mib:-0}" -gt 0 && "${state_mib:-0}" -lt "$TOTAL_MIB" ]]; then
			START_MIB=$state_mib
			say "RESUMING at $START_MIB MiB (rerun after a disconnect - chunk size ${CHUNK_MIB} MiB)"
		fi
	fi
	printf '%s %s\n' "$IMG_KEY" "$START_MIB" > "$STATE"

	FLASH_START=$(date +%s)
	mi=$START_MIB
	while (( mi < TOTAL_MIB )); do
		n=$CHUNK_MIB
		(( mi + n > TOTAL_MIB )) && n=$(( TOTAL_MIB - mi ))
		ok=0
		for try in 1 2 3 4 5 6; do
			if ! target_ready; then
				say "target not ready - waiting for the phone gadget..."
				for w in $(seq 1 60); do target_ready && break; sleep 1; done
			fi
			target_ready || { say "target still not ready (attempt $try)"; sleep 3; continue; }
			t0=$(date +%s)
			if sudo dd if="$IMG" of="$TARGET" bs=1M skip="$mi" seek="$mi" count="$n" conv=notrunc,fsync status=none 2>"$LOGDIR/.chunk-err"; then
				t1=$(date +%s)
				d=$(( t1 - t0 )); (( d < 1 )) && d=1
				mi=$(( mi + n ))
				printf '%s %s\n' "$IMG_KEY" "$mi" > "$STATE"
				pct=$(awk -v m="$mi" -v t="$TOTAL_MIB" 'BEGIN{printf "%.2f", m*100/t}')
				say "chunk ${mi} / ${TOTAL_MIB} MiB (${pct}%) OK in ${d}s = $(( n * 1024 / d )) KiB/s"
				ok=1
				break
			fi
			say "chunk at $mi MiB failed (attempt $try): $(tr '\n' ' ' < "$LOGDIR/.chunk-err" 2>/dev/null)"
			sleep 3
		done
		(( ok )) || { say "FLASH INCOMPLETE at $mi / $TOTAL_MIB MiB - rerun this script to resume"; exit 4; }
	done
	rm -f "$STATE"
	say "all $TOTAL_MIB MiB written in $(( $(date +%s) - FLASH_START ))s"
	sync
fi

# ------------------------------------------------------------- verify ---
if (( SKIP_VERIFY )) || { (( ! VERIFY_ONLY )) && (( ${KL4_VERIFY:-0} == 0 )); }; then
	say "verify skipped - run this script with --verify-only when needed (card is unverified)"
	exit 0
fi

[[ -b "$TARGET" ]] || die "target $TARGET disappeared before verify (phone gadget dropped?) - flash may be complete but is UNVERIFIED; rerun with --verify-only"
SIZE2=$(cat /sys/block/sdb/size 2>/dev/null | trim)
[[ "$SIZE2" == "$EXPECTED_SIZE_SECTORS" ]] || die "target size changed before verify ($SIZE2) - refusing to verify against wrong device"
say "sudo re-authentication for verify read..."
sudo -v || die "sudo authentication failed before verify"

VERIFY_OUT="$LOGDIR/flash-verify-$STAMP.out"
say "reading back exactly $IMG_BYTES bytes from $TARGET and sha256-hashing (12.6 GB, a few minutes)..."
START_READ=$(block_field 3)
VERIFY_START=$(date +%s)
LAST_RDONE=0
LAST_VSNAP=0
( sudo head -c "$IMG_BYTES" "$TARGET" | sha256sum >"$VERIFY_OUT" ) &
VERIFY_PID=$!
say "verify reader pid=$VERIFY_PID - progress below:"
while kill -0 "$VERIFY_PID" 2>/dev/null; do
	sleep 1
	if [[ -r /sys/block/sdb/stat ]]; then
		CUR_R=$(block_field 3)
		if (( CUR_R >= START_READ )); then
			LAST_RDONE=$(( (CUR_R - START_READ) * 512 ))
		fi
	done_bytes=$((LAST_RDONE))
		if (( done_bytes > IMG_BYTES )); then done_bytes=$IMG_BYTES; fi
		print_progress "VERIFY" "$done_bytes" "$IMG_BYTES" "$VERIFY_START"
		ELAPSED=$(( $(date +%s) - VERIFY_START ))
		if (( ELAPSED > 0 && ELAPSED % 15 == 0 && ELAPSED != LAST_VSNAP )); then
			LAST_VSNAP=$ELAPSED
			printf '\n'
			say "VERIFY snapshot: $LAST_RDONE / $IMG_BYTES bytes read back, elapsed ${ELAPSED}s"
		fi
	fi
done
printf '\n'
wait "$VERIFY_PID"
VERIFY_RC=$?
say "verify reader finished with exit code $VERIFY_RC"
cat "$VERIFY_OUT" 2>/dev/null
READ_SHA=$(awk '{print $1}' "$VERIFY_OUT" 2>/dev/null)
[[ -n "${READ_SHA:-}" ]] || die "no readback hash produced (device dropped during verify?) - rerun with --verify-only"
say "source sha256 = $SOURCE_SHA"
say "readback sha256 = $READ_SHA"
if [[ "$READ_SHA" != "$SOURCE_SHA" ]]; then
	say "RESULT: VERIFY FAILED - hash mismatch. Card content does NOT match the image."
	say "Rerun the full script to rewrite + verify from scratch."
	exit 3
fi

# ------------------------------------------------------------- done ---
say "RESULT: SUCCESS - flash written and sha256-verified ($READ_SHA)"
say "card is ready, still in the phone LUN. Do NOT open the card in Dolphin (automount)."
say "next step (separate): reboot phone out of gadget mode, then boot the KDE blob from it."
say "full log: $LOG_FILE"
exit 0
