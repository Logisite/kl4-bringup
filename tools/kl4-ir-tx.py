#!/usr/bin/env python3
"""kl4-ir-tx.py - raw IR transmit test via /dev/lirc0 (rc-core).

Replacement for ir-ctl (dropped from Fedora 45 v4l-utils; upstream
cir not yet packaged). Uses kernel LIRC ioctls directly:
GET_FEATURES, SET_SEND_MODE(PULSE), SET_SEND_CARRIER,
SET_SEND_DUTY_CYCLE, then writes pulse/space durations (us,
positive=pulse, negative=space). Transmitter-mask ioctl is
optional (single-transmitter devices may not support it).

Usage: kl4-ir-tx.py [dev]
"""
import array
import fcntl
import os
import sys
import time

LIRC_GET_FEATURES = 0x80046900
LIRC_SET_SEND_MODE = 0x40046911
LIRC_SET_SEND_CARRIER = 0x40046913
LIRC_SET_SEND_DUTY_CYCLE = 0x40046915
LIRC_SET_TRANSMITTER_MASK = 0x40046917
LIRC_MODE_PULSE = 2


def ioctl_u32(fd, req, val, label):
    buf = array.array("I", [val])
    try:
        fcntl.ioctl(fd, req, buf, True)
        print("%s -> ok %d" % (label, buf[0]))
        return buf[0]
    except OSError as e:
        print("%s -> FAIL %s" % (label, e))
        return None


def main():
    dev = sys.argv[1] if len(sys.argv) > 1 else "/dev/lirc0"
    fd = os.open(dev, os.O_RDWR)

    feat = ioctl_u32(fd, LIRC_GET_FEATURES, 0, "GET_FEATURES")
    if feat is not None:
        print("features=0x%08x" % feat)
    ioctl_u32(fd, LIRC_SET_TRANSMITTER_MASK, 1, "SET_TRANSMITTER_MASK(1)")
    ioctl_u32(fd, LIRC_SET_SEND_MODE, LIRC_MODE_PULSE, "SET_SEND_MODE(PULSE)")
    ioctl_u32(fd, LIRC_SET_SEND_CARRIER, 38000, "SET_SEND_CARRIER(38000)")
    ioctl_u32(fd, LIRC_SET_SEND_DUTY_CYCLE, 33, "SET_SEND_DUTY(33)")

    # LIRC_MODE_PULSE expects unsigned alternating pulse/space
    # magnitudes with an odd count (trailing space is dropped).
    seq = []
    for _ in range(3):
        seq += [9000, 4500]  # NEC leader
        code = 0x00FF00FF
        for b in range(32):
            seq += [560, 1690 if (code >> b) & 1 else 560]
        seq += [560, 40000]
    if len(seq) % 2 == 0:
        seq.append(100)

    data = array.array("i", seq)
    total_us = sum(abs(x) for x in seq)
    print("writing %d us total, %d values" % (total_us, len(seq)))
    t0 = time.time()
    try:
        n = os.write(fd, data.tobytes())
        print("write returned %d bytes in %.3fs" % (n, time.time() - t0))
    except OSError as e:
        print("WRITE FAIL %s after %.3fs" % (e, time.time() - t0))
        raise
    finally:
        os.close(fd)
    print("TX DONE")


if __name__ == "__main__":
    main()
