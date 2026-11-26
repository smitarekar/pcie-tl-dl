#!/usr/bin/env python3
"""Golden model + vector generator for crc16.v, dllp_format.v, dllp_parse.v.

The PCIe DLLP CRC-16 known-answer test is the load-bearing verification
here; sim/golden/pcie_crc_ref.py cross-checks it against a spec-style
implementation. dllp_format/parse vectors follow the same pattern as
tlp_golden.py.
"""

import random

ACK, NAK = 0, 1
INITFC1_P, INITFC1_NP, INITFC1_CPL = 2, 3, 4
INITFC2_P, INITFC2_NP, INITFC2_CPL = 5, 6, 7
UPDATEFC_P, UPDATEFC_NP, UPDATEFC_CPL = 8, 9, 10

TYPE_BYTE = {
    ACK: 0x00, NAK: 0x10,
    INITFC1_P: 0x40, INITFC1_NP: 0x50, INITFC1_CPL: 0x60,
    INITFC2_P: 0xC0, INITFC2_NP: 0xD0, INITFC2_CPL: 0xE0,
    UPDATEFC_P: 0x80, UPDATEFC_NP: 0x90, UPDATEFC_CPL: 0xA0,
}
IS_ACKNAK = {ACK, NAK}


# ---------------- crc16 ----------------

def crc16_byte(crc, byte):
    c = crc
    d = byte
    for _ in range(8):
        if (c & 1) ^ (d & 1):
            c = (c >> 1) ^ 0xD008
        else:
            c = c >> 1
        d >>= 1
    return c & 0xFFFF


def crc16_message(data, seed=0xFFFF, xorout=0xFFFF):
    crc = seed
    for b in data:
        crc = crc16_byte(crc, b)
    return crc ^ xorout


def crc16_self_test():
    # Known answers from the independent pcievhost model; the spec-style
    # cross-check lives in pcie_crc_ref.py.
    kats = [((0x00, 0x00, 0x00, 0x00), 0x62B3), ((0x00, 0x00, 0x01, 0x23), 0x85E2),
            ((0x10, 0x00, 0x0F, 0xFF), 0xCFCE), ((0xA0, 0xFF, 0x0F, 0xFF), 0x87BA)]
    for data, want in kats:
        got = crc16_message(bytes(data))
        assert got == want, f"DLLP CRC-16 self-test failed on {data}: got {got:04x}, want {want:04x}"
    print("self-test OK: crc16_byte (PCIe DLLP CRC-16, 100Bh reflected) matches pcievhost known answers")


# ---------------- dllp_format / dllp_parse ----------------

def dllp_format(kind, ack_nak_seq=0, hdr_fc=0, data_fc=0):
    b0 = TYPE_BYTE[kind]
    if kind in IS_ACKNAK:
        b1 = (ack_nak_seq >> 8) & 0xF
        b2 = ack_nak_seq & 0xFF
        b3 = 0
    else:
        b1 = hdr_fc & 0xFF
        b2 = (data_fc >> 8) & 0xF
        b3 = data_fc & 0xFF
    return b0, b1, b2, b3


def dllp_parse(b0, b1, b2, b3):
    kind_by_type = {v: k for k, v in TYPE_BYTE.items()}
    malformed = 0
    kind = 0
    if b0 in kind_by_type:
        kind = kind_by_type[b0]
    else:
        malformed = 1
    ack_nak_seq = ((b1 & 0xF) << 8) | b2
    hdr_fc = b1
    data_fc = ((b2 & 0xF) << 8) | b3
    return dict(kind=kind, malformed=malformed, ack_nak_seq=ack_nak_seq,
                hdr_fc=hdr_fc, data_fc=data_fc)


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def gen_dllp_cases(rng, n):
    kinds = list(TYPE_BYTE.keys())
    cases = []
    for _ in range(n):
        kind = rng.choice(kinds)
        cases.append(dict(
            kind=kind,
            ack_nak_seq=rng.getrandbits(12),
            hdr_fc=rng.getrandbits(8),
            data_fc=rng.getrandbits(12),
        ))
    return cases


def write_format_vectors(path, cases):
    with open(path, "w") as f:
        for c in cases:
            b0, b1, b2, b3 = dllp_format(**c)
            fields = [
                h(c["kind"], 1), h(c["ack_nak_seq"], 3), h(c["hdr_fc"], 2), h(c["data_fc"], 3),
                h(b0, 2), h(b1, 2), h(b2, 2), h(b3, 2),
            ]
            f.write(" ".join(fields) + "\n")


def write_parse_vectors(path, cases):
    with open(path, "w") as f:
        for c in cases:
            b0, b1, b2, b3 = dllp_format(**c)
            out = dllp_parse(b0, b1, b2, b3)
            fields = [
                h(b0, 2), h(b1, 2), h(b2, 2), h(b3, 2),
                h(out["kind"], 1), h(out["malformed"], 1),
                h(out["ack_nak_seq"], 3), h(out["hdr_fc"], 2), h(out["data_fc"], 3),
            ]
            f.write(" ".join(fields) + "\n")
    with open(path, "a") as f:
        for bad_b0 in (0x01, 0x20, 0xFF):
            out = dllp_parse(bad_b0, 0, 0, 0)
            fields = [
                h(bad_b0, 2), h(0, 2), h(0, 2), h(0, 2),
                h(out["kind"], 1), h(out["malformed"], 1),
                h(out["ack_nak_seq"], 3), h(out["hdr_fc"], 2), h(out["data_fc"], 3),
            ]
            f.write(" ".join(fields) + "\n")


def write_crc16_vectors(path, n, seed):
    rng = random.Random(seed)
    lines = []
    crc = 0xFFFF
    beats_since_reseed = 0
    for _ in range(n):
        if beats_since_reseed == 0:
            crc = 0xFFFF
        data = rng.getrandbits(8)
        crc_out = crc16_byte(crc, data)
        lines.append(f"{h(crc,4)} {h(data,2)} {h(crc_out,4)}")
        crc = crc_out
        beats_since_reseed = (beats_since_reseed + 1) % 6
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    crc16_self_test()
    rng = random.Random(99)
    cases = gen_dllp_cases(rng, 400)
    write_format_vectors("sim/vectors/dllp_format_vectors.txt", cases)
    write_parse_vectors("sim/vectors/dllp_parse_vectors.txt", cases)
    write_crc16_vectors("sim/vectors/crc16_vectors.txt", 600, 3)
    print(f"wrote {len(cases)} dllp_format/parse vectors, 600 crc16 vectors")
