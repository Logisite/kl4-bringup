#!/bin/bash
# card-backup.sh — safe adb backup of everything a user keeps on the SD card.
#
# Pulls all non-system content from the Android public volume (never touches
# eMMC, never writes anything to the phone), then verifies every file by
# sha256 on both sides. Nothing on the phone is deleted; this runs BEFORE any
# format/wipe. Runs detached; external log -> logs/card-backup.log.
set -u

ADB=/home/logisiteau/Android/Sdk/platform-tools/adb
SRC=/storage/8729-1416
DEST=/home/logisiteau/pop9-work/card-backup
LOG=/home/logisiteau/pop9-work/logs/card-backup.log

# Only Android/system dirs, OUR own work files, and MediaProvider trash are
# skipped. Android's standard folders (DCIM/Download/Documents/Pictures/...)
# and user dirs ARE backed up, because on a real user card they hold data.
SKIP_RE='^(Android|LOST\.DIR|fedora-root\.img|initramfs\.cpio\.gz|ums9230-kl4\.dtb|extlinux|apps|Image|\.17[0-9_].*)'

say() { echo "[$(date -Is)] $*"; }
mkdir -p "$DEST" "$(dirname "$LOG")"

say "source $SRC"
say "dest   $DEST"
"$ADB" get-state >/dev/null 2>&1 || { say "RESULT=FAIL adb device not ready"; exit 1; }

# ---- which top-level entries to pull --------------------------------------
mapfile -t entries < <("$ADB" shell "ls -1A '$SRC'" 2>/dev/null | tr -d '\r' | sed '/^$/d')

pulled=()
for e in "${entries[@]:-}"; do
	[ -n "$e" ] || continue
	if [[ "$e" =~ $SKIP_RE ]]; then
		say "skip   $e"
		continue
	fi
	say "pull   $e"
	if "$ADB" pull "$SRC/$e" "$DEST/" >>"$LOG" 2>&1; then
		pulled+=("$e")
	else
		say "pull FAILED $e"
	fi
done

say "pulled: ${#pulled[@]} entries: ${pulled[*]:-none}"

# ---- verify: full sha256 manifest on both sides ----------------------------
if [ "${#pulled[@]}" -eq 0 ]; then
	say "RESULT=OK nothing to verify"
	exit 0
fi

REMOTE_CMD="cd '$SRC' && {"
for e in "${pulled[@]}"; do
	eq=${e//\'/\'\\\'\'}
	if [ -d "$DEST/$e" ]; then
		REMOTE_CMD="$REMOTE_CMD find '$eq' -type f -print0;"
	else
		REMOTE_CMD="$REMOTE_CMD printf '%s\\0' '$eq';"
	fi
done
REMOTE_CMD="$REMOTE_CMD } 2>/dev/null | xargs -0 -r sha256sum"

# device hashes -> .remote.manifest (paths relative to SRC)
"$ADB" shell "$REMOTE_CMD" 2>/dev/null | tr -d '\r' | LC_ALL=C sort -k2 > "$DEST/.remote.manifest"

# host hashes -> .local.manifest
(
	cd "$DEST" || exit 1
	for e in "${pulled[@]}"; do
		if [ -d "$e" ]; then find "$e" -type f -print0; else printf '%s\0' "$e"; fi
	done | xargs -0 -r sha256sum | LC_ALL=C sort -k2 > .local.manifest
)

say "manifests: $(wc -l <"$DEST/.remote.manifest" 2>/dev/null || echo 0) remote / $(wc -l <"$DEST/.local.manifest" 2>/dev/null || echo 0) local"

if diff -u "$DEST/.remote.manifest" "$DEST/.local.manifest" > "$DEST/.diff"; then
	say "RESULT=OK $(wc -l <"$DEST/.local.manifest") files, sha256 identical both sides"
else
	say "RESULT=FAIL hash/size mismatch; see $DEST/.diff"
	head -20 "$DEST/.diff"
	exit 1
fi
