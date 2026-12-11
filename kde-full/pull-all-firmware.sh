#!/bin/bash
# pull-all-firmware.sh - read-only adb pull of top-level firmware blobs we can see.
set -u
A=/home/logisiteau/Android/Sdk/platform-tools/adb
K=/home/logisiteau/pop9-work/kde-full
OUT=$K/firmware-pulled
LIST=$K/firmware-list.txt
FAILED=$K/firmware-failed.txt
LOG=$K/firmware-pull.log
mkdir -p "$OUT"
: > "$FAILED"; : > "$LOG"
exec > >(tee -a "$LOG") 2>&1

DIRS="/vendor/firmware /odm/firmware /vendor/etc/firmware /system/etc/firmware /system/firmware /system/vendor/firmware /system_ext/firmware"

echo "== scanning dirs =="; printf '%s\n' $DIRS
for d in $DIRS; do
	$A shell "[ -d '$d' ] && find '$d' -maxdepth 1 -type f 2>/dev/null" 2>/dev/null | tr -d '\r' | sed '/^$/d'
done | sort -u > "$LIST"

total=$(wc -l <"$LIST"); ok=0; fail=0; n=0
echo "listed=$total"
echo "== pulling =="
while IFS= read -r src; do
	[ -n "$src" ] || continue
	n=$((n+1))
	rel=${src#/}
	dest=$OUT/$rel
	mkdir -p "$(dirname "$dest")"
	echo "[$n/$total] $src"
	if $A exec-out "cat '$src'" > "$dest" 2>/dev/null && [ -s "$dest" ]; then
		ok=$((ok+1))
	else
		rm -f "$dest"
		echo "$src" >> "$FAILED"
		fail=$((fail+1))
		echo "    FAIL"
	fi
done < "$LIST"

echo "== done =="
echo "listed=$total pulled=$ok failed=$fail"
echo "out=$OUT failed_list=$FAILED log=$LOG"
