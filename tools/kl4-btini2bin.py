#!/usr/bin/env python3
"""kl4-btini2bin.py - convert Unisoc Marlin3 BT ini configs to the raw
binary blobs the btsprdsipc driver sends to the BT firmware
(sprd/bt_config_pskey.bin via HCI 0xfca0, sprd/bt_config_rf.bin via
0xfca2 - see drivers/bluetooth/btsprdsipc.c).

Ini format (bt_configure_pskey.ini / bt_configure_rf.ini from odm):
sections carry "[Total Length=N]" in comment headers and each entry
is annotated "#[x.yy]__/L=<bytes>".  The binary is the concatenation
of sections, each section being its entries packed little-endian in
file order (element size = L / value-count per entry) and zero-padded
to the section Total Length.  Verified by the driver's BD-address
patch at blob offset 20 (= device_class[4] + feature_set[16]).

Usage: kl4-btini2bin.py INI OUT
"""
import re
import sys

SECTION_RE = re.compile(r"^#\[(\d+)\.[^\]]*\].*\[Total Length=(\d+)\]")
ENTRY_RE = re.compile(r"^#\[\d+\.\d+\]__/L=(\d+)")


def parse(path):
    sections = []          # list of (total_len, [(entry_len, [values])])
    cur_sec = None
    cur_entry = None       # [declared_len, values]
    entries = None

    def flush_entry():
        nonlocal cur_entry
        if cur_entry is not None and entries is not None:
            entries.append((cur_entry[0], cur_entry[1]))
        cur_entry = None

    def flush_section():
        nonlocal cur_sec, entries
        if cur_sec is not None and entries is not None:
            sections.append((cur_sec, entries))
        cur_sec = None
        entries = None

    with open(path) as f:
        for raw in f:
            line = raw.strip()
            m = SECTION_RE.match(line)
            if m:
                flush_entry()
                flush_section()
                cur_sec = int(m.group(2))
                entries = []
                continue
            m = ENTRY_RE.match(line)
            if m:
                flush_entry()
                cur_entry = [int(m.group(1)), []]
                continue
            if cur_entry is not None and "=" in line and not line.startswith("#"):
                _, _, rest = line.partition("=")
                for tok in rest.replace(",", " ").split():
                    cur_entry[1].append(int(tok, 0))
    flush_entry()
    flush_section()
    return sections


def pack_entry(decl_len, vals):
    if not vals:
        return b"\0" * decl_len
    if decl_len % len(vals) != 0:
        raise SystemExit(f"entry len {decl_len} not divisible by {len(vals)} values")
    esize = decl_len // len(vals)
    mask = (1 << (esize * 8)) - 1
    return b"".join((v & mask).to_bytes(esize, "little") for v in vals)


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    ini_path, out_path = sys.argv[1], sys.argv[2]
    sections = parse(ini_path)
    blob = b""
    for total, entries in sections:
        sec = b"".join(pack_entry(l, vals) for l, vals in entries)
        if len(sec) > total:
            raise SystemExit(f"section overflow: {len(sec)} > {total}")
        sec += b"\0" * (total - len(sec))
        print(f"section: {len(sec)} bytes ({len(entries)} entries)")
        blob += sec
    with open(out_path, "wb") as f:
        f.write(blob)
    print(f"wrote {out_path}: {len(blob)} bytes")


if __name__ == "__main__":
    main()
