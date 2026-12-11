#!/bin/bash
# mkblob.sh <initramfs.cpio.gz> <out.blob>
#
# v2 layout via blobbuild.py:
#   0xC0000000  Image
#   0xC3400000  DTB        (paired with boot_el2_v2.bin, x0 = 0xC3400000)
#   0xC34?0000  initramfs  (right after the compiled DTB)
# The DTB's linux,initrd-start/end are patched to the real address; a .sha256
# sidecar is written relative to the work root.
set -euo pipefail
K=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 2 ] || { echo "usage: $0 <initramfs.cpio.gz> <out.blob>"; exit 1; }
python3 "$K/blobbuild.py" --dts "$K/ums9230-kl4-ramboot-kde.dts" --initrd "$1" --out "$2"
