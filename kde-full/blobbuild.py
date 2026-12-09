#!/usr/bin/env python3
"""Build a RAM-boot blob for the v2 layout.

Layout in the fastboot download buffer (base 0xC0000000):

    0xC0000000  Image        (text+data+bss; header image_size must fit)
    0xC3400000  DTB          (v2 slot, 8 MiB of headroom over the 43.7 MB kernel)
    0xC34?0000  initramfs    (placed right after the compiled DTB)

The DTB's linux,initrd-start/end are patched to the real initrd address, so the
initrd slot is computed, not hardcoded.  Pairs with boot_el2_v2.bin, which
passes x0 = 0xC3400000.

Usage:
    blobbuild.py --dts <file.dts> --initrd <cpio.gz> --out <blob>
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys

ROOT = '/home/logisiteau/pop9-work'
DTC = os.path.join(ROOT, 'build/scripts/dtc/dtc')
IMG = os.path.join(ROOT, 'build/arch/arm64/boot/Image')
TMP = os.path.join(ROOT, 'kde-full', '.build-tmp')

BASE = 0xC0000000
DTB_OFF = 0x3400000          # DTB at 0xC3400000
ALIGN = 0x1000

RE_START = r'linux,initrd-start = <0x00 0x[0-9a-fA-F]+>;'
RE_END = r'linux,initrd-end = <0x00 0x[0-9a-fA-F]+>;'


def compile_dtb(dts_text, tag):
    os.makedirs(TMP, exist_ok=True)
    dts_path = os.path.join(TMP, tag + '.dts')
    dtb_path = os.path.join(TMP, tag + '.dtb')
    with open(dts_path, 'w') as f:
        f.write(dts_text)
    subprocess.run([DTC, '-I', 'dts', '-O', 'dtb', '-o', dtb_path, dts_path],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    data = open(dtb_path, 'rb').read()
    os.unlink(dts_path)
    os.unlink(dtb_path)
    return data


def patch_initrd(dts, start, end):
    if not re.search(RE_START, dts) or not re.search(RE_END, dts):
        raise SystemExit('dts has no linux,initrd-start/end')
    dts = re.sub(RE_START, 'linux,initrd-start = <0x00 0x%08x>;' % start, dts, count=1)
    dts = re.sub(RE_END, 'linux,initrd-end = <0x00 0x%08x>;' % end, dts, count=1)
    return dts


def build(dts_text, initrd_path, out_path, img_path=IMG):
    ird = open(initrd_path, 'rb').read()
    # pass 1 with a provisional initrd address, to learn the DTB size
    prov = BASE + DTB_OFF + 0x10000
    d1 = compile_dtb(patch_initrd(dts_text, prov, prov + len(ird)), 'pass1')
    off = DTB_OFF + ((len(d1) + ALIGN - 1) // ALIGN) * ALIGN
    start = BASE + off
    d2 = compile_dtb(patch_initrd(dts_text, start, start + len(ird)), 'pass2')
    if len(d2) != len(d1):
        raise SystemExit('dtb size changed between passes: %d vs %d' % (len(d1), len(d2)))
    if len(d2) > off - DTB_OFF:
        raise SystemExit('dtb does not fit its slot')
    img = open(img_path, 'rb').read()
    if len(img) > DTB_OFF:
        raise SystemExit('Image too big: %#x > DTB slot %#x' % (len(img), DTB_OFF))
    blob = img.ljust(DTB_OFF, b'\0') + d2.ljust(off - DTB_OFF, b'\0') + ird
    with open(out_path, 'wb') as f:
        f.write(blob)
    rel = os.path.relpath(out_path, ROOT)
    digest = hashlib.sha256(blob).hexdigest()
    with open(out_path + '.sha256', 'w') as f:
        f.write('%s  %s\n' % (digest, rel))
    print('blob %s  %d bytes  dtb %d  initrd @%#x  sha %s'
          % (out_path, len(blob), len(d2), start, digest))
    return digest


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dts', required=True)
    ap.add_argument('--initrd', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--image', default=IMG)
    args = ap.parse_args()
    build(open(args.dts).read(), args.initrd, args.out, args.image)


if __name__ == '__main__':
    main()
