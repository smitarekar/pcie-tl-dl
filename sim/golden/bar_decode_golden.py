#!/usr/bin/env python3
"""Golden model + vector generator for bar_decode.v."""

import random

MASK32 = 0xFFFFFFFF
BAR0_SIZE = 0x0010_0000  # must match the TB's parameter override
SIZE_MASK = BAR0_SIZE - 1


def golden(mem_space_en, bar0_base, addr):
    in_range = (addr & ~SIZE_MASK & MASK32) == (bar0_base & MASK32)
    hit = 1 if (mem_space_en and in_range) else 0
    offset = addr & SIZE_MASK
    return hit, offset


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def gen_lines(n, seed):
    rng = random.Random(seed)
    lines = []
    bar0_bases = [0x0000_0000, 0xABC0_0000, 0xF000_0000]
    for _ in range(n):
        mem_space_en = rng.randint(0, 1)
        bar0_base = rng.choice(bar0_bases)
        choice = rng.random()
        if choice < 0.4:
            # inside range
            addr = (bar0_base + rng.randint(0, BAR0_SIZE - 1)) & MASK32
        elif choice < 0.6:
            # just below range
            addr = (bar0_base - rng.randint(1, 0x1000)) & MASK32
        elif choice < 0.8:
            # just above range
            addr = (bar0_base + BAR0_SIZE + rng.randint(0, 0x1000)) & MASK32
        else:
            addr = rng.getrandbits(32)
        hit, offset = golden(mem_space_en, bar0_base, addr)
        fields = [h(mem_space_en, 1), h(bar0_base, 8), h(addr, 8), h(hit, 1), h(offset, 8)]
        lines.append(" ".join(fields))
    return lines


if __name__ == "__main__":
    lines = gen_lines(2000, 5)
    with open("sim/vectors/bar_decode_vectors.txt", "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {len(lines)} bar_decode vectors")
