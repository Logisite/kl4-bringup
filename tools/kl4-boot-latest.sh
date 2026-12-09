#!/bin/bash
# kl4-boot-latest.sh [blob] - boot the newest KL4 blob (or a given one) into RAM.
#
# Picks the most recently modified kde-full/*.blob unless you pass one, then
# runs the normal boot pipeline (fastboot RAM download -> initramfs -> Fedora).
# The phone must be in Android or fastboot.  Nothing is written to storage.
#
# Usage:
#   tools/kl4-boot-latest.sh                 # newest blob
#   tools/kl4-boot-latest.sh path/to/x.blob   # specific blob
#   tools/kl4-boot-latest.sh --list          # show blobs, newest first
set -u -o pipefail
ROOT=/home/logisiteau/pop9-work

if [ "${1:-}" = "--list" ]; then
	ls -lt "$ROOT"/kde-full/*.blob | awk '{printf "%s %s %s  %s\n", $6, $7, $8, $9}'
	exit 0
fi

if [ $# -ge 1 ] && [ "${1#-}" = "$1" ]; then
	BLOB=$1
	shift
else
	BLOB=$(ls -t "$ROOT"/kde-full/*.blob | head -1)
fi
[ -s "$BLOB" ] || { echo "no blob found: $BLOB" >&2; exit 2; }

echo "booting $BLOB"
echo "  sha256 $(sha256sum "$BLOB" | cut -d' ' -f1)"
KL4_BLOB=$BLOB exec "$ROOT/tools/kl4-boot-kde-touch.sh" "$@"
