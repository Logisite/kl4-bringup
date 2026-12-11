#!/bin/bash
# push-kde.sh - push kde-full/fedora-root.img to card. No flash. No formatting. No /tmp.
set -u
A=/home/logisiteau/Android/Sdk/platform-tools/adb
K=/home/logisiteau/pop9-work/kde-full
IMG=$K/fedora-root.img
DST=/storage/8729-1416/fedora-root.img

[ -s "$IMG" ] || { echo "no $IMG"; exit 1; }
echo "== source ==; size=$(stat -c%s "$IMG")"; sha256sum "$IMG"

$A kill-server 2>/dev/null
$A start-server 2>/dev/null
$A wait-for-device
$A get-state || { echo "adb not ready"; exit 1; }

echo "== clear partial =="
$A shell "rm -f '$DST'" 2>/dev/null
echo "== push =="
$A push "$IMG" "$DST"
rc=$?
echo "== sync =="
$A shell sync
echo "== verify =="
$A shell "stat -c%s '$DST' 2>/dev/null || echo MISSING"
$A shell "df /storage/8729-1416 | tail -1"
echo "push_rc=$rc"
exit $rc
