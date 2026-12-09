#!/bin/bash
# mkinitramfs.sh <rootdir> <out.cpio.gz>
# Pack an initramfs tree as newc cpio + gzip, as the kernel expects.
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: $0 <rootdir> <out.cpio.gz>" >&2; exit 1; }
D=$1; O=$2
( cd "$D" && find . -print0 | LC_ALL=C cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 ) > "$O"
echo "packed $O  $(stat -c%s "$O") bytes"
