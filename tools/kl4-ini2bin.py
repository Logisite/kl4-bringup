#!/usr/bin/env python3
"""kl4-ini2bin.py - convert Unisoc SC2355 wifi_board_config.ini to the
binary wifi_board_config.bin for the mainline sc23xx SIPC driver.

Ground truth for the struct layout is the vendor driver's own ini parser
table (g_config_table in sprd_wlan_combo.ko from vendor_dlkm), extracted
to firmware/sprd/vendor_config_table.tsv (offset, elem_size, ini_key).
The vendor parser (get_wifi_config_param) zeroes a 3336-byte struct and
writes each ini key's integer list at its table offset; rf_config also
sets rf_data_len (u32 at offset 1828) to the value count.  The firmware
downloads that struct as 4 chunks (vendor sc2355_sipc_download_hw_param):

  sec1: bytes [0,356)     sections 1-9 (version..band-edge)
  sec2: bytes [356,1828)  tx_scale + misc + debug_reg + coex_config
  sec3: rf_data bytes [1832, 1832+rf_data_len)   (rf_tlv_config)
  sec4: bytes [3332,3335) roaming params (wifi_config_param)

File framing for sc23xx_load_config: per chunk <u16 SC magic 0x4353,
u16 len, payload>.  The driver appends a CRC16 tail per section.

Usage: kl4-ini2bin.py TABLE_TSV INI OUT
"""
import struct
import sys

MAGIC = 0x4353
STRUCT_SIZE = 3336
RF_LEN_OFF = 1828
RF_DATA_OFF = 1832


def parse_ini(path):
    """key -> [ints], across all sections (vendor parser is section-blind)."""
    vals = {}
    with open(path) as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("[") or "=" not in line:
                continue
            key, _, rest = line.partition("=")
            vals[key.strip()] = [int(t, 0) for t in rest.replace(",", " ").split()]
    return vals


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    table_path, ini_path, out_path = sys.argv[1:4]
    ini = parse_ini(ini_path)
    buf = bytearray(STRUCT_SIZE)
    rf_len = 0
    for line in open(table_path):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        off_s, type_s, key = line.split("\t")
        off, esize = int(off_s), int(type_s)
        vals = ini.get(key)
        if vals is None:
            print(f"warn: ini key {key} missing (zeros)", file=sys.stderr)
            continue
        mask = (1 << (esize * 8)) - 1
        for i, v in enumerate(vals):
            chunk = (v & mask).to_bytes(esize, "little")
            buf[off + i * esize: off + (i + 1) * esize] = chunk
        if key == "rf_config":
            rf_len = len(vals)
    struct.pack_into("<I", buf, RF_LEN_OFF, rf_len)
    chunks = [
        bytes(buf[0:356]),
        bytes(buf[356:1828]),
        bytes(buf[RF_DATA_OFF:RF_DATA_OFF + rf_len]),
        bytes(buf[3332:3335]),
    ]
    blob = b"".join(struct.pack("<HH", MAGIC, len(c)) + c for c in chunks)
    with open(out_path, "wb") as f:
        f.write(blob)
    print(f"rf_data_len={rf_len}")
    for i, c in enumerate(chunks, 1):
        print(f"chunk {i}: {len(c)} bytes")
    print(f"wrote {out_path}: {len(blob)} bytes")


if __name__ == "__main__":
    main()
