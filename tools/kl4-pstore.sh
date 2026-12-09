#!/bin/bash
# kl4-pstore.sh
#
# Dump /sys/fs/pstore from the RAM-boot initramfs (gadget must be up).
# pstore/ramoops keeps the console log of the previous boot, so this is how
# the touch-enabled boot's dmesg is recovered after it hangs or panics.
set -u -o pipefail

SCRIPT=$(cat <<'EOF'
BB=/bin/busybox
$BB mount -t pstore pstore /sys/fs/pstore 2>/dev/null
echo PSTORE-BEGIN
ls -l /sys/fs/pstore/ 2>&1
for f in /sys/fs/pstore/*; do
	[ -f "$f" ] || continue
	echo "=== $f ($($BB stat -c %s "$f" 2>/dev/null) bytes)"
	$BB cat "$f"
	echo "=== end $f"
done
echo PSTORE-END
EOF
)

printf '%s\n' "$SCRIPT" | /home/logisiteau/pop9-work/tools/kl4-sh.sh "${1:-15}"
