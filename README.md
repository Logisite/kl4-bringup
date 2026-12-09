# KL4 bring-up toolkit

Scripts, device-tree source and rootfs overlay used to bring up mainline
Linux on the TECNO POP 9 (KL4, Unisoc UMS9230).

- `tools/` - host scripts (RAM boot, flash/push, net console, module install,
  image provisioning, ...)
- `image-overlay/` - files baked into the Fedora rootfs image
- `kde-full/kl4-ms-kde-psci-logbuf.dts` - device tree
- `kde-full/blobbuild.py`, `mkinitramfs.sh` - boot blob / initramfs packing
- `kde-full/CRCFIX-INDEX.md` - what each boot build is and its verdict

The matching kernel fork lives in its own repository; binary blobs and disk
images are not tracked here.
