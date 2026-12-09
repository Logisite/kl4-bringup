#!/usr/bin/env python3
"""Summarise a KL4 mass-storage capture log.

Usage: kl4-analyze-rx.py <capture.log>

Extracts the CBW/CSW pipeline and classifies each command cycle:
  OK     CBW parsed, CSW queued, no reset
  STALL  CBW armed but RX entry with csr=0800 (pktready=0) and nothing after
  RESET  get_next_command woke with status=-108 (host reset / ESHUTDOWN)
  FAIL   CSW queued with status!=0
Also reports poll lines (crcfix21) and do_read/do_write activity.
"""
import re
import sys

LINE = re.compile(r"\[\s*(\d+\.\d+)\]\s+(.*)$")
TS = re.compile(r"\[\s*(\d+\.\d+)\]")

def parse(path):
    events = []
    for raw in open(path, errors="ignore"):
        m = TS.search(raw)
        if not m:
            continue
        events.append((float(m.group(1)), raw.split("]", 1)[1].strip()))
    return events

def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    events = parse(sys.argv[1])
    armed = None
    counts = {"OK": 0, "STALL": 0, "RESET": 0, "FAIL": 0}
    rows = []
    for t, msg in events:
        if "CBW armed" in msg:
            armed = (t, msg)
        elif "RXDBG musb_g_rx entry ep=3" in msg:
            m = re.search(r"csr=([0-9a-f]{4})", msg)
            csr = m.group(1) if m else "?"
            if armed and csr == "0800":
                rows.append(("STALL", t, "armed %.3fs -> entry csr=0800 (pktready=0)" % (t - armed[0])))
                counts["STALL"] += 1
                armed = None
        elif "FSGDBG CBW op=" in msg:
            m = re.search(r"op=([0-9a-f]{2}).*dlen=(\d+).*tag=([0-9a-f]{8})", msg)
            if m:
                rows.append(("CBW", t, "op=%s dlen=%s tag=%s" % m.groups()))
        elif "FSGDBG CSW queued" in msg:
            m = re.search(r"tag=([0-9a-f]{8}) status=(\d+) residue=(\d+)", msg)
            if m:
                tag, st, res = m.groups()
                kind = "OK" if st == "0" else "FAIL"
                counts[kind] += 1
                rows.append((kind, t, "CSW tag=%s status=%s residue=%s" % (tag, st, res)))
            armed = None
        elif "get_next_command wake" in msg and "status=-108" in msg:
            rows.append(("RESET", t, "host reset / ESHUTDOWN"))
            counts["RESET"] += 1
            armed = None
        elif "RXDBG rxstate poll" in msg:
            rows.append(("POLL", t, msg))
        elif "FSGDBG do_read enter" in msg or "FSGDBG do_read kernel_read" in msg:
            rows.append(("READ", t, msg))
        elif "FSGDBG do_write" in msg:
            rows.append(("WRITE", t, msg))
        elif "unexpected dma_addr" in msg:
            rows.append(("DMAERR", t, msg))
    for kind, t, msg in rows:
        print("%8.3f  %-6s %s" % (t, kind, msg))
    print("\nsummary:", ", ".join("%s=%d" % kv for kv in counts.items()))

if __name__ == "__main__":
    sys.exit(main())
