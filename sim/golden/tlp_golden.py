#!/usr/bin/env python3
"""Golden model for tlp_format/tlp_parse, and test vector generator.

Independently implements the same TLP header bit layouts documented in
README.md ("TLP formats"), in Python rather than Verilog, so it catches RTL
coding mistakes (wrong bit slice, wrong concatenation order, off-by-one) that
a self-referential Verilog testbench would not. It does not independently
re-derive the layouts from the PCI Express Base Specification text -- both
this script and rtl/tlp_format.v were written from the same README tables --
so it is a cross-check on implementation, not a cross-check on the spec
resolution itself.

Run directly to (re)generate sim/vectors/*.txt:
    python3 sim/golden/tlp_golden.py
"""

import random

MEMRD32, MEMRD64, MEMWR32, MEMWR64, CFGRD0, CFGWR0, CPL, CPLD = range(8)

KIND_NAMES = {
    MEMRD32: "MEMRD32", MEMRD64: "MEMRD64",
    MEMWR32: "MEMWR32", MEMWR64: "MEMWR64",
    CFGRD0: "CFGRD0", CFGWR0: "CFGWR0",
    CPL: "CPL", CPLD: "CPLD",
}

FMT_TYPE = {
    MEMRD32: (0b00, 0b00000, 3),
    MEMRD64: (0b01, 0b00000, 4),
    MEMWR32: (0b10, 0b00000, 3),
    MEMWR64: (0b11, 0b00000, 4),
    CFGRD0:  (0b00, 0b00100, 3),
    CFGWR0:  (0b10, 0b00100, 3),
    CPL:     (0b00, 0b01010, 3),
    CPLD:    (0b10, 0b01010, 3),
}

MASK32 = (1 << 32) - 1


def dw0(fmt, typ, len_dw):
    return ((fmt & 0x3) << 29) | ((typ & 0x1F) << 24) | (len_dw & 0x3FF)


class Req:
    """A TL descriptor: every field the golden model can pack/unpack."""

    def __init__(self, kind, addr=0, requester_id=0, tag=0, len_dw=1,
                 first_be=0, last_be=0, cfg_bus=0, cfg_dev=0, cfg_func=0,
                 cfg_ext_reg=0, cfg_reg=0, cpl_completer_id=0, cpl_status=0,
                 cpl_bcm=0, cpl_byte_count=0, cpl_requester_id=0,
                 cpl_lower_addr=0):
        self.kind = kind
        self.addr = addr & ((1 << 64) - 1)
        self.requester_id = requester_id & 0xFFFF
        self.tag = tag & 0xFF
        self.len_dw = len_dw & 0x3FF
        self.first_be = first_be & 0xF
        self.last_be = last_be & 0xF
        self.cfg_bus = cfg_bus & 0xFF
        self.cfg_dev = cfg_dev & 0x1F
        self.cfg_func = cfg_func & 0x7
        self.cfg_ext_reg = cfg_ext_reg & 0xF
        self.cfg_reg = cfg_reg & 0x3F
        self.cpl_completer_id = cpl_completer_id & 0xFFFF
        self.cpl_status = cpl_status & 0x7
        self.cpl_bcm = cpl_bcm & 0x1
        self.cpl_byte_count = cpl_byte_count & 0xFFF
        self.cpl_requester_id = cpl_requester_id & 0xFFFF
        self.cpl_lower_addr = cpl_lower_addr & 0x7F


def golden_format(r):
    """Mirrors rtl/tlp_format.v. Returns (dw0,dw1,dw2,dw3,hdr_len_dw,err)."""
    fmt, typ, hdr_len_dw = FMT_TYPE[r.kind]
    is_mem = r.kind in (MEMRD32, MEMRD64, MEMWR32, MEMWR64)
    is_cfg = r.kind in (CFGRD0, CFGWR0)
    is_cpl = r.kind in (CPL, CPLD)
    is_4dw = r.kind in (MEMRD64, MEMWR64)

    d0 = dw0(fmt, typ, r.len_dw)
    d1 = d2 = d3 = 0
    err = 0

    if is_mem:
        d1 = (r.requester_id << 16) | (r.tag << 8) | (r.last_be << 4) | r.first_be
        if is_4dw:
            d2 = (r.addr >> 32) & MASK32
            d3 = r.addr & 0xFFFFFFFC
        else:
            d2 = r.addr & 0xFFFFFFFC
        if r.len_dw == 1:
            if r.last_be != 0:
                err = 1
        else:
            if r.first_be == 0 or r.last_be == 0:
                err = 1
    elif is_cfg:
        d1 = (r.requester_id << 16) | (r.tag << 8) | (r.last_be << 4) | r.first_be
        d2 = ((r.cfg_bus & 0xFF) << 24) | ((r.cfg_dev & 0x1F) << 19) | \
             ((r.cfg_func & 0x7) << 16) | ((r.cfg_ext_reg & 0xF) << 8) | \
             ((r.cfg_reg & 0x3F) << 2)
        if r.last_be != 0:
            err = 1
    elif is_cpl:
        d1 = (r.cpl_completer_id << 16) | (r.cpl_status << 13) | \
             (r.cpl_bcm << 12) | r.cpl_byte_count
        d2 = (r.cpl_requester_id << 16) | (r.tag << 8) | r.cpl_lower_addr

    return d0 & MASK32, d1 & MASK32, d2 & MASK32, d3 & MASK32, hdr_len_dw, err


def golden_parse(d0, d1, d2, d3):
    """Mirrors rtl/tlp_parse.v. Returns a dict of every parsed field."""
    fmt = (d0 >> 29) & 0x3
    typ = (d0 >> 24) & 0x1F

    out = dict(
        addr=0, requester_id=0, tag=0,
        len_dw=d0 & 0x3FF,  # bits [9:0] of DW0 are Length[9:8],Length[7:0] contiguously
        first_be=d1 & 0xF, last_be=(d1 >> 4) & 0xF,
        cfg_bus=(d2 >> 24) & 0xFF, cfg_dev=(d2 >> 19) & 0x1F,
        cfg_func=(d2 >> 16) & 0x7, cfg_ext_reg=(d2 >> 8) & 0xF,
        cfg_reg=(d2 >> 2) & 0x3F,
        cpl_completer_id=(d1 >> 16) & 0xFFFF, cpl_status=(d1 >> 13) & 0x7,
        cpl_bcm=(d1 >> 12) & 0x1, cpl_byte_count=d1 & 0xFFF,
        cpl_requester_id=(d2 >> 16) & 0xFFFF, cpl_lower_addr=d2 & 0x7F,
        kind=0, hdr_len_dw=3, malformed=0,
    )

    if typ == 0b00000:
        out["requester_id"] = (d1 >> 16) & 0xFFFF
        out["tag"] = (d1 >> 8) & 0xFF
        if fmt == 0b00:
            out["kind"] = MEMRD32; out["hdr_len_dw"] = 3
            out["addr"] = d2 & 0xFFFFFFFC
        elif fmt == 0b01:
            out["kind"] = MEMRD64; out["hdr_len_dw"] = 4
            out["addr"] = ((d2 & MASK32) << 32) | (d3 & 0xFFFFFFFC)
        elif fmt == 0b10:
            out["kind"] = MEMWR32; out["hdr_len_dw"] = 3
            out["addr"] = d2 & 0xFFFFFFFC
        elif fmt == 0b11:
            out["kind"] = MEMWR64; out["hdr_len_dw"] = 4
            out["addr"] = ((d2 & MASK32) << 32) | (d3 & 0xFFFFFFFC)
    elif typ == 0b00100:
        out["requester_id"] = (d1 >> 16) & 0xFFFF
        out["tag"] = (d1 >> 8) & 0xFF
        out["hdr_len_dw"] = 3
        if fmt == 0b00:
            out["kind"] = CFGRD0
        elif fmt == 0b10:
            out["kind"] = CFGWR0
        else:
            out["malformed"] = 1
    elif typ == 0b01010:
        out["tag"] = (d2 >> 8) & 0xFF
        out["hdr_len_dw"] = 3
        if fmt == 0b00:
            out["kind"] = CPL
        elif fmt == 0b10:
            out["kind"] = CPLD
        else:
            out["malformed"] = 1
    else:
        out["malformed"] = 1

    return out


# --------------------------------------------------------------------------
# Vector generation
# --------------------------------------------------------------------------

def directed_reqs():
    reqs = []
    # One of every kind, mid-range field values.
    for k in range(8):
        reqs.append(Req(k, addr=0x1_2345_6780, requester_id=0xABCD, tag=0x5A,
                         len_dw=4, first_be=0xF, last_be=0xF,
                         cfg_bus=0x12, cfg_dev=0x1B, cfg_func=0x3,
                         cfg_ext_reg=0x7, cfg_reg=0x2A,
                         cpl_completer_id=0xBEEF, cpl_status=0b001, cpl_bcm=1,
                         cpl_byte_count=0xFFF, cpl_requester_id=0xCAFE,
                         cpl_lower_addr=0x7F))
    # Edge cases for byte-enable legality (README "Memory request" rules).
    reqs.append(Req(MEMRD32, addr=0x1000, len_dw=1, first_be=0x0, last_be=0x0))   # legal zero-length read
    reqs.append(Req(MEMRD32, addr=0x1000, len_dw=1, first_be=0x3, last_be=0x0))   # legal, normal length-1 read
    reqs.append(Req(MEMRD32, addr=0x1000, len_dw=1, first_be=0x3, last_be=0x1))   # illegal: last_be nonzero at len=1
    reqs.append(Req(MEMWR32, addr=0x1000, len_dw=2, first_be=0xF, last_be=0xF))   # legal
    reqs.append(Req(MEMWR32, addr=0x1000, len_dw=2, first_be=0x0, last_be=0xF))   # illegal: first_be zero at len>1
    reqs.append(Req(MEMWR32, addr=0x1000, len_dw=2, first_be=0xF, last_be=0x0))   # illegal: last_be zero at len>1
    reqs.append(Req(MEMRD32, addr=0x1000, len_dw=0))                             # len_dw=0 encodes 1024
    reqs.append(Req(CFGRD0, cfg_bus=0, cfg_dev=0, cfg_func=0, cfg_reg=0, len_dw=1, last_be=0x0))   # legal
    reqs.append(Req(CFGWR0, cfg_bus=0xFF, cfg_dev=0x1F, cfg_func=0x7, cfg_reg=0x3F, len_dw=1, last_be=0xF))  # illegal
    # 4KB-boundary-adjacent addresses (address correctness, not a hardware check here).
    reqs.append(Req(MEMRD64, addr=0xFFFF_FFFF_FFFF_FFFC, len_dw=1, first_be=0x1, last_be=0x0))
    reqs.append(Req(MEMWR64, addr=0x0, len_dw=1, first_be=0x1, last_be=0x0))
    return reqs


def random_reqs(n, seed=0xC0FFEE):
    rng = random.Random(seed)
    reqs = []
    for _ in range(n):
        k = rng.randrange(8)
        reqs.append(Req(
            k,
            addr=rng.getrandbits(64),
            requester_id=rng.getrandbits(16),
            tag=rng.getrandbits(8),
            len_dw=rng.getrandbits(10),
            first_be=rng.getrandbits(4),
            last_be=rng.getrandbits(4),
            cfg_bus=rng.getrandbits(8),
            cfg_dev=rng.getrandbits(5),
            cfg_func=rng.getrandbits(3),
            cfg_ext_reg=rng.getrandbits(4),
            cfg_reg=rng.getrandbits(6),
            cpl_completer_id=rng.getrandbits(16),
            cpl_status=rng.getrandbits(3),
            cpl_bcm=rng.getrandbits(1),
            cpl_byte_count=rng.getrandbits(12),
            cpl_requester_id=rng.getrandbits(16),
            cpl_lower_addr=rng.getrandbits(7),
        ))
    return reqs


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def write_format_vectors(path, reqs):
    with open(path, "w") as f:
        for r in reqs:
            d0, d1, d2, d3, hdr_len_dw, err = golden_format(r)
            fields = [
                h(r.kind, 1), h(r.addr, 16), h(r.requester_id, 4), h(r.tag, 2),
                h(r.len_dw, 3), h(r.first_be, 1), h(r.last_be, 1),
                h(r.cfg_bus, 2), h(r.cfg_dev, 2), h(r.cfg_func, 1),
                h(r.cfg_ext_reg, 1), h(r.cfg_reg, 2),
                h(r.cpl_completer_id, 4), h(r.cpl_status, 1), h(r.cpl_bcm, 1),
                h(r.cpl_byte_count, 3), h(r.cpl_requester_id, 4),
                h(r.cpl_lower_addr, 2),
                h(d0, 8), h(d1, 8), h(d2, 8), h(d3, 8), h(hdr_len_dw, 1), h(err, 1),
            ]
            f.write(" ".join(fields) + "\n")


def write_parse_vectors(path, reqs):
    with open(path, "w") as f:
        for r in reqs:
            d0, d1, d2, d3, _, _ = golden_format(r)
            out = golden_parse(d0, d1, d2, d3)
            fields = [
                h(d0, 8), h(d1, 8), h(d2, 8), h(d3, 8),
                h(out["kind"], 1), h(out["addr"], 16), h(out["requester_id"], 4),
                h(out["tag"], 2), h(out["len_dw"], 3), h(out["first_be"], 1),
                h(out["last_be"], 1), h(out["cfg_bus"], 2), h(out["cfg_dev"], 2),
                h(out["cfg_func"], 1), h(out["cfg_ext_reg"], 1), h(out["cfg_reg"], 2),
                h(out["cpl_completer_id"], 4), h(out["cpl_status"], 1),
                h(out["cpl_bcm"], 1), h(out["cpl_byte_count"], 3),
                h(out["cpl_requester_id"], 4), h(out["cpl_lower_addr"], 2),
                h(out["hdr_len_dw"], 1), h(out["malformed"], 1),
            ]
            f.write(" ".join(fields) + "\n")
    # Also emit a few raw-header malformed cases parse must catch without a
    # matching tlp_format input (unrecognized Fmt/Type combinations).
    with open(path, "a") as f:
        for d0_raw in (0x00800000, 0xFF000000, 0x00300000):  # bad typ, bad typ, cfg fmt=01 (bad)
            out = golden_parse(d0_raw, 0, 0, 0)
            fields = [
                h(d0_raw, 8), h(0, 8), h(0, 8), h(0, 8),
                h(out["kind"], 1), h(out["addr"], 16), h(out["requester_id"], 4),
                h(out["tag"], 2), h(out["len_dw"], 3), h(out["first_be"], 1),
                h(out["last_be"], 1), h(out["cfg_bus"], 2), h(out["cfg_dev"], 2),
                h(out["cfg_func"], 1), h(out["cfg_ext_reg"], 1), h(out["cfg_reg"], 2),
                h(out["cpl_completer_id"], 4), h(out["cpl_status"], 1),
                h(out["cpl_bcm"], 1), h(out["cpl_byte_count"], 3),
                h(out["cpl_requester_id"], 4), h(out["cpl_lower_addr"], 2),
                h(out["hdr_len_dw"], 1), h(out["malformed"], 1),
            ]
            f.write(" ".join(fields) + "\n")


if __name__ == "__main__":
    reqs = directed_reqs() + random_reqs(200)
    write_format_vectors("sim/vectors/tlp_format_vectors.txt", reqs)
    write_parse_vectors("sim/vectors/tlp_parse_vectors.txt", reqs)
    print(f"wrote {len(reqs)} format vectors, {len(reqs) + 3} parse vectors")
