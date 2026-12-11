#!/bin/bash
# to-ext4.sh - KDE raw3 (Btrfs) -> shrunk ext4 fedora-root.img. ROOT required (run: sudo bash to-ext4.sh).
# No flash. No formatting of any phone partition. No /tmp. Only writes pop9-work/kde-full/fedora-root.img.
set -euo pipefail
K=/home/logisiteau/pop9-work/kde-full
SRC=$K/kde-root-p3.img
OUT=$K/fedora-root.img
MNT=$K/.mnt-src; TGT=$K/.mnt-tgt
rm -f "$OUT"; mkdir -p "$MNT" "$TGT"

echo "== mount KDE Btrfs source (ro, subvol=root) =="
mount -t btrfs -o ro,subvol=root "$SRC" "$MNT"

echo "== make ext4 target =="
mkfs.ext4 -F -L fedora "$OUT" 10240M
mount -o loop -t ext4 "$OUT" "$TGT"

echo "== copy =="
rsync -aHAX "$MNT/" "$TGT/"
sync

echo "== fix /etc/fstab for /dev/loop0 ext4 (drop btrfs UUID/subvol + separate /home subvol) =="
if [ -f "$TGT/etc/fstab" ]; then
  cp "$TGT/etc/fstab" "$TGT/etc/fstab.kde-btrfs.bak"
  # root -> /dev/loop0 ext4; remove separate UUID /home btrfs line; drop swap UUID lines pointing at gone partitions
  sed -i -E 's|^UUID=[0-9a-fA-F-]+[[:space:]]+/[[:space:]]+btrfs.*|/dev/loop0 / ext4 defaults 0 1|' "$TGT/etc/fstab"
  sed -i -E '/^UUID=[0-9a-fA-F-]+[[:space:]]+\/home[[:space:]]+btrfs/d' "$TGT/etc/fstab"
  sed -i -E '/^UUID=[0-9a-fA-F-]+[[:space:]]+none[[:space:]]+swap/d' "$TGT/etc/fstab"
  sed -i -E '/^UUID=[0-9a-fA-F-]+[[:space:]]+\/boot/d' "$TGT/etc/fstab"
fi

sync
umount "$TGT"; umount "$MNT"

echo "== e2fsck + shrink =="
e2fsck -fy "$OUT"
resize2fs -M "$OUT"

echo "RESULT=OK $OUT"
ls -lh "$OUT"
