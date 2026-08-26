#!/usr/bin/env python3
"""Golden model for lcrc.v (the running CRC-32 update, one beat at a time)
and test vector generator.

Independently implements the reflected CRC-32 algorithm (poly 0x04C11DB7,
seed 0xFFFFFFFF, LSB-first bit processing, final complement) -- the same
algorithm README.md resolves LCRC's seed/reflection/inversion to. This
implementation is cross-checked against Python's zlib.crc32 (a trusted,
independently-written reference) in a self-test below, which is a stronger
check than this repo could give itself alone.

NOTE: the wire byte order of the 4-byte LCRC on transmission is NOT resolved
(README "Open items requiring sign-off"). This model only computes the running
32-bit CRC state; byte-ordering it onto the wire is deliberately left to the
caller (dl_tx), not baked in here.

Run directly to (re)generate sim/vectors/lcrc_w*_vectors.txt and self-test:
    python3 sim/golden/lcrc_golden.py
"""

import random
import zlib

POLY_REFLECTED = 0xEDB88320
SEED = 0xFFFFFFFF
MASK32 = 0xFFFFFFFF


def crc32_byte(crc, byte):
    """One byte through the reflected CRC-32 LFSR. Matches rtl/lcrc.v's
    crc32_byte function bit-for-bit."""
    c = crc
    d = byte
    for _ in range(8):
        if (c & 1) ^ (d & 1):
            c = (c >> 1) ^ POLY_REFLECTED
        else:
            c = c >> 1
        d >>= 1
    return c & MASK32


def crc32_beat(crc_in, data_in, data_w):
    """One beat through lcrc.v: processes data_w/8 bytes, LSB byte first
    (data_in[7:0] is the earliest byte in transmission order, per README's
    'little-endian within the beat')."""
    c = crc_in
    for i in range(data_w // 8):
        byte = (data_in >> (8 * i)) & 0xFF
        c = crc32_byte(c, byte)
    return c & MASK32


def crc32_message(msg_bytes):
    """Full-message CRC-32, seed to final complement -- what a real LCRC
    field would carry (byte order aside)."""
    c = SEED
    for b in msg_bytes:
        c = crc32_byte(c, b)
    return (c ^ 0xFFFFFFFF) & MASK32


def self_test():
    rng = random.Random(1)
    for n in (0, 1, 2, 3, 4, 7, 16, 37, 100, 257):
        msg = bytes(rng.getrandbits(8) for _ in range(n))
        mine = crc32_message(msg)
        ref = zlib.crc32(msg) & MASK32
        assert mine == ref, f"self-test failed at n={n}: {mine:08x} != zlib {ref:08x}"
    print("self-test OK: crc32_byte matches zlib.crc32 on 10 random messages")


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def write_vectors_for_width(path, data_w, n_beats, seed):
    rng = random.Random(seed)
    digits = data_w // 4
    with open(path, "w") as f:
        crc = SEED
        # A handful of chained beats (simulates one in-flight TLP), then
        # reseed and repeat, so both single-beat and chaining behavior are
        # exercised.
        beats_since_reseed = 0
        for _ in range(n_beats):
            if beats_since_reseed == 0:
                crc = SEED
            data_in = rng.getrandbits(data_w)
            crc_out = crc32_beat(crc, data_in, data_w)
            f.write(f"{h(crc, 8)} {h(data_in, digits)} {h(crc_out, 8)}\n")
            crc = crc_out
            beats_since_reseed = (beats_since_reseed + 1) % 5


if __name__ == "__main__":
    self_test()
    write_vectors_for_width("sim/vectors/lcrc_w8_vectors.txt", 8, 300, 1)
    write_vectors_for_width("sim/vectors/lcrc_w16_vectors.txt", 16, 300, 2)
    write_vectors_for_width("sim/vectors/lcrc_w32_vectors.txt", 32, 300, 3)
    print("wrote 300 vectors each for DATA_W = 8, 16, 32")
