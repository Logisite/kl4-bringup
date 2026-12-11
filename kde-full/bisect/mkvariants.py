#!/usr/bin/env python3
"""Build DTB bisect variants from the proven minimal DTB.

Base: base-min.dts (decompiled from ramboot/kl4-boot.blob, all KDE extras off,
simple-framebuffer on).  Each variant cumulatively enables one KDE change, so
v6 is the KDE device tree (modulo bootargs).

All variants use the same kernel (build/arch/arm64/boot/Image), the same proven
minimal initramfs, and the v2 blob layout (DTB @0xC3400000), so "gadget
appears" means kernel+DTB booted.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import blobbuild  # noqa: E402

K = HERE
BASE = os.path.join(K, 'base-min.dts')
INITRD = os.path.join(K, 'min-initrd.cpio.gz')

# (label, header regex, indent tabs, status value)
CHANGES = [
    ('touch',    r'^\t+touchscreen@0 \{',   2, 'okay'),
    ('sdio',     r'^\t+mmc@201b0000 \{',    2, 'okay'),
    ('wcn',      r'^\twcn \{',              1, 'okay'),
    ('dpu',      r'^\t+dpu@31000000 \{',    2, 'okay'),
    ('dsi',      r'^\t+dsi@31100000 \{',    2, 'okay'),
    ('simplefb', r'^\t+framebuffer \{',     2, 'disabled'),
]


def block_bounds(lines, header_re, indent):
    for i, line in enumerate(lines):
        if re.match(header_re, line):
            close = '\t' * indent + '};'
            for j in range(i + 1, len(lines)):
                if lines[j] == close:
                    return i, j
            raise RuntimeError('no close for %s' % header_re)
    raise RuntimeError('header not found: %s' % header_re)


def set_status(text, header_re, indent, value):
    lines = text.split('\n')
    i, j = block_bounds(lines, header_re, indent)
    for k in range(i, j + 1):
        if re.search(r'status = "[^"]*";', lines[k]):
            lines[k] = re.sub(r'status = "[^"]*";',
                              'status = "%s";' % value, lines[k], count=1)
            return '\n'.join(lines)
    lines.insert(i + 1, '\t' * (indent + 1) + 'status = "%s";' % value)
    return '\n'.join(lines)


def main():
    text = open(BASE).read()
    blobbuild.build(text, INITRD, os.path.join(K, 'v0-alloff.blob'))
    for idx, (label, header_re, indent, value) in enumerate(CHANGES, 1):
        text = set_status(text, header_re, indent, value)
        name = 'v%d-%s' % (idx, label)
        blobbuild.build(text, INITRD, os.path.join(K, name + '.blob'))
    print('done: 7 variants')


if __name__ == '__main__':
    main()
