#!/usr/bin/env python3
"""Spec-style reference for the two PCIe Data Link Layer CRCs, plus a wire-level
vector generator for tb/tb_wire_kat.v.

Written the way the PCIe spec draws it, not the way the RTL computes it:

- a non-reflected shift register, seeded with all ones
- data bits fed LSB first (bit 0 of each byte first)
- DLLP CRC: polynomial 100Bh, 16 bits, over the 4 DLLP bytes
- LCRC: polynomial 04C11DB7h, 32 bits, over the 2 sequence bytes + the TLP
- result complemented, and each byte bit-reversed onto the wire, CRC bits 15:8
  (or 31:24) first

The RTL (rtl/crc16.v, rtl/lcrc.v) uses the reflected form instead, so a match
between the two is a real cross-check, not the same code twice.

Known-answer vectors: KAT_DLLP and KAT_LCRC were produced by the CalcDllpCrc /
CalcLcrc algorithm of the open-source pcievhost PCIe model
(https://github.com/wyvernSemi/pcievhost), an implementation written
independently of this repo. LCRC is also checked against zlib.crc32, which
shares the polynomial and bit order. What has not been done: a check against a
commercial endpoint or a protocol-analyzer capture.

Run from the repo root: python3 sim/golden/pcie_crc_ref.py
"""
import random
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import dllp_golden as dg  # noqa: E402


def _rev8(b):
    return int(f"{b:08b}"[::-1], 2)


def _shift(crc, data, poly, width):
    top = 1 << (width - 1)
    mask = (1 << width) - 1
    for i in range(8):
        fb = ((crc & top) != 0) ^ ((data >> i) & 1)
        crc = ((crc << 1) & mask) ^ (poly if fb else 0)
    return crc


def dllp_crc_bytes(b0, b1, b2, b3):
    crc = 0xFFFF
    for b in (b0, b1, b2, b3):
        crc = _shift(crc, b, 0x100B, 16)
    return [_rev8((crc >> 8) & 0xFF) ^ 0xFF, _rev8(crc & 0xFF) ^ 0xFF]


def lcrc_bytes(frame):
    crc = 0xFFFFFFFF
    for b in frame:
        crc = _shift(crc, b, 0x04C11DB7, 32)
    return [_rev8((crc >> s) & 0xFF) ^ 0xFF for s in (24, 16, 8, 0)]


# (b0, b1, b2, b3) -> wire CRC bytes 4, 5, from pcievhost CalcDllpCrc
KAT_DLLP = [
    ((0x00, 0x00, 0x00, 0x00), (0xB3, 0x62)),
    ((0x00, 0x00, 0x01, 0x23), (0xE2, 0x85)),
    ((0x10, 0x00, 0x0F, 0xFF), (0xCE, 0xCF)),
    ((0x40, 0x01, 0x00, 0x40), (0xFE, 0xCB)),
    ((0x50, 0x10, 0x00, 0x00), (0x1E, 0x35)),
    ((0x60, 0x20, 0x00, 0x80), (0x26, 0x5D)),
    ((0xC0, 0x01, 0x00, 0x40), (0x84, 0xB4)),
    ((0x80, 0x05, 0x01, 0x00), (0x7F, 0xA7)),
    ((0xA0, 0xFF, 0x0F, 0xFF), (0xBA, 0x87)),
]
# seq bytes + TLP bytes -> 4 wire LCRC bytes, from pcievhost CalcLcrc
KAT_LCRC = [
    (bytes([0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x10, 0x00]),
     (0x04, 0xE8, 0x52, 0x0E)),
    (bytes([0x00, 0x05, 0x40, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x10, 0x00,
            0xDE, 0xAD, 0xBE, 0xEF]),
     (0xB2, 0xBD, 0xEA, 0xE1)),
]


def self_test():
    for dllp, want in KAT_DLLP:
        got = tuple(dllp_crc_bytes(*dllp))
        assert got == want, f"DLLP KAT {dllp}: got {got}, want {want}"
    for frame, want in KAT_LCRC:
        got = tuple(lcrc_bytes(frame))
        assert got == want, f"LCRC KAT: got {got}, want {want}"
    rng = random.Random(7)
    for _ in range(50):
        frame = bytes(rng.getrandbits(8) for _ in range(rng.randint(6, 64)))
        assert tuple(lcrc_bytes(frame)) == tuple(zlib.crc32(frame).to_bytes(4, "little"))
    # the RTL's reflected-form golden must agree with the spec-style form
    for _ in range(200):
        d = [rng.getrandbits(8) for _ in range(4)]
        c = 0xFFFF
        for b in d:
            c = dg.crc16_byte(c, b)
        c ^= 0xFFFF
        assert [c & 0xFF, c >> 8] == dllp_crc_bytes(*d)
    print(f"self-test OK: {len(KAT_DLLP)} DLLP and {len(KAT_LCRC)} LCRC known answers (pcievhost), "
          "50 LCRC frames vs zlib, 200 DLLPs reflected vs spec-style")


def write_wire_vectors(path, seed=11):
    """D lines: kind seq hdr_fc data_fc then the 6 expected wire bytes.
    T lines: seq ndw dw... then the 2 + 4*ndw + 4 expected wire bytes."""
    rng = random.Random(seed)
    lines = []
    kinds = list(range(11))
    for _ in range(40):
        k = rng.choice(kinds)
        seq, hdr, dat = rng.getrandbits(12), rng.getrandbits(8), rng.getrandbits(12)
        b = dg.dllp_format(k, ack_nak_seq=seq, hdr_fc=hdr, data_fc=dat)
        wire = list(b) + dllp_crc_bytes(*b)
        lines.append("D %x %03x %02x %03x " % (k, seq, hdr, dat) + " ".join(f"{x:02x}" for x in wire))
    for _ in range(12):
        seq = rng.getrandbits(12)
        ndw = rng.randint(3, 8)
        dws = [rng.getrandbits(32) for _ in range(ndw)]
        frame = bytes([(seq >> 8) & 0xF, seq & 0xFF]) + b"".join(d.to_bytes(4, "big") for d in dws)
        wire = list(frame) + lcrc_bytes(frame)
        lines.append("T %03x %x " % (seq, ndw) + " ".join(f"{d:08x}" for d in dws) + " "
                     + " ".join(f"{x:02x}" for x in wire))
    Path(path).write_text("\n".join(lines) + "\n")
    return len(lines)


if __name__ == "__main__":
    self_test()
    n = write_wire_vectors("sim/vectors/wire_kat_vectors.txt")
    print(f"wrote {n} wire-level vectors")
