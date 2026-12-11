#!/usr/bin/env python3
"""kl4-lpextract.py - list/extract logical partitions from an Android
super partition image or block device, using the liblp metadata format.

Usage:
  kl4-lpextract.py DEV            list partitions (name, size, extents)
  kl4-lpextract.py DEV NAME OUT   extract logical partition NAME to file OUT

Read-only on DEV.  Layout (AOSP liblp metadata_format.h):
  offset 4096 : LpMetadataGeometry (magic 0x616c4467, 52 bytes)
  offset 8192 : LpMetadataHeader (magic 0x414C5030)
"""
import struct
import sys

GEOMETRY_OFFSET = 4096
GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030


def read_metadata(dev):
    with open(dev, "rb") as f:
        f.seek(GEOMETRY_OFFSET)
        geo = f.read(52)
        magic, struct_size, checksum, max_size, slots, lb_size = \
            struct.unpack("<II32sIII", geo)
        if magic != GEOMETRY_MAGIC:
            raise SystemExit("bad geometry magic 0x%08x" % magic)
        # The header is not always at the first slot after the geometry
        # (this device has an extra geometry copy at 0x2000), so scan the
        # first MiB for the header magic.
        meta_off = None
        for cand in range(GEOMETRY_OFFSET, 1 << 20, 4096):
            f.seek(cand)
            if struct.unpack("<I", f.read(4))[0] == HEADER_MAGIC:
                meta_off = cand
                break
        if meta_off is None:
            raise SystemExit("no metadata header found in the first MiB")
        f.seek(meta_off)
        hdr = f.read(128)
        hmagic, major, minor, hsize = struct.unpack_from("<IHHI", hdr, 0)
        if hmagic != HEADER_MAGIC:
            raise SystemExit("bad header magic 0x%08x" % hmagic)
        tables_size = struct.unpack_from("<I", hdr, 44)[0]
        p_off, p_num, p_esize = struct.unpack_from("<III", hdr, 80)
        e_off, e_num, e_esize = struct.unpack_from("<III", hdr, 92)
        g_off, g_num, g_esize = struct.unpack_from("<III", hdr, 104)
        b_off, b_num, b_esize = struct.unpack_from("<III", hdr, 116)
        f.seek(meta_off + hsize)
        tables = f.read(tables_size)

    def entries(off, num, esize):
        out = []
        for i in range(num):
            out.append(tables[off + i * esize: off + (i + 1) * esize])
        return out

    parts = []
    for e in entries(p_off, p_num, p_esize):
        name = e[:36].split(b"\0")[0].decode()
        attrs, first, n, grp = struct.unpack_from("<IIII", e, 36)
        parts.append((name, first, n, grp))
    exts = []
    for e in entries(e_off, e_num, e_esize):
        num_sectors, target_type, target_data, target_source = \
            struct.unpack_from("<QIII", e, 0)
        exts.append((num_sectors, target_type, target_data, target_source))
    devs = []
    for e in entries(b_off, b_num, b_esize):
        first_logical, align, align_off = struct.unpack_from("<QII", e, 0)
        dsize = struct.unpack_from("<Q", e, 16)[0]
        dname = e[24:60].split(b"\0")[0].decode()
        devs.append((dname, first_logical, dsize))
    return parts, exts, devs


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    dev = sys.argv[1]
    parts, exts, devs = read_metadata(dev)
    if len(sys.argv) == 2:
        for dname, first, dsize in devs:
            print("block device %s: first_logical_sector=%d size=%.1f MiB"
                  % (dname, first, dsize / 1048576))
        print("%-28s %10s %8s" % ("name", "size MiB", "extents"))
        for name, first, n, grp in parts:
            sectors = sum(exts[first + k][0] for k in range(n))
            print("%-28s %10.1f %8d" % (name, sectors * 512 / 1048576, n))
        return

    name, out = sys.argv[2], sys.argv[3]
    part = next((p for p in parts if p[0] == name), None)
    if not part:
        raise SystemExit("no partition named %r" % name)
    _, first, n, _ = part

    # The extent offsets are either absolute in the block device or relative
    # to first_logical_sector.  Probe the first linear extent for a filesystem
    # superblock (ext4 magic 0xEF53 at +0x438, EROFS magic at +1024) to decide.
    base = devs[0][1]
    for k in range(n):
        sectors, ttype, tdata, tsource = exts[first + k]
        if ttype == 1:  # LP_TARGET_TYPE_ZERO (LINEAR is 0)
            continue
        with open(dev, "rb") as src:
            for cand in (devs[0][1], 0):
                off = (cand + tdata) * 512
                src.seek(off + 1024)
                erofs = src.read(4) == b"\xe2\xe1\xf5\xe0"
                src.seek(off + 0x438)
                ext4 = struct.unpack("<H", src.read(2))[0] == 0xEF53
                if erofs or ext4:
                    base = cand
                    break
        break
    print("using base offset %d sectors" % base)
    written = 0
    with open(dev, "rb") as src, open(out, "wb") as dst:
        for k in range(n):
            sectors, ttype, tdata, tsource = exts[first + k]
            if ttype == 1:  # LP_TARGET_TYPE_ZERO (LINEAR is 0)
                dst.write(b"\0" * (sectors * 512))
                written += sectors * 512
                continue
            src.seek((base + tdata) * 512)
            left = sectors * 512
            while left:
                chunk = src.read(min(left, 8 << 20))
                if not chunk:
                    raise SystemExit("short read")
                dst.write(chunk)
                left -= len(chunk)
                written += len(chunk)
    print("extracted %s: %d bytes -> %s" % (name, written, out))


if __name__ == "__main__":
    main()
