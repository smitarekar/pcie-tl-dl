#!/usr/bin/env python3
"""Golden model + vector generator for rx_seq_check.v.

Independently simulates the same NEXT_RCV_SEQ state machine described in
README.md "Sequence numbers", cycle by cycle, and emits a stimulus/expected
trace tb_rx_seq_check.v replays against the clocked RTL.

Run directly to (re)generate sim/vectors/rx_seq_check_vectors.txt:
    python3 sim/golden/rx_seq_check_golden.py
"""

import random

MASK12 = 0xFFF


def step(next_rcv_seq, tlp_valid, rx_seq_num):
    """One clock's worth of rx_seq_check.v, mirrored exactly."""
    accept = duplicate = gap = 0
    new_next = next_rcv_seq
    if tlp_valid:
        diff = (rx_seq_num - next_rcv_seq) & MASK12
        if diff == 0:
            accept = 1
            new_next = (next_rcv_seq + 1) & MASK12
        elif diff & 0x800:  # bit 11 set => "behind" => duplicate
            duplicate = 1
        else:
            gap = 1
    return new_next, accept, duplicate, gap


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def gen_stimulus(rng, n):
    """A realistic mix: in-order arrivals, occasional duplicate re-delivery,
    occasional gaps (simulated drops), and idle cycles."""
    stim = []
    next_seq_model = 0  # what a well-behaved sender would send next
    for _ in range(n):
        choice = rng.random()
        if choice < 0.15:
            stim.append((0, 0))  # idle cycle, tlp_valid=0
        elif choice < 0.75:
            # normal in-order delivery
            stim.append((1, next_seq_model))
            next_seq_model = (next_seq_model + 1) & MASK12
        elif choice < 0.88:
            # duplicate: re-deliver a recently-accepted seq
            back = rng.randint(1, 4)
            stim.append((1, (next_seq_model - back) & MASK12))
        else:
            # gap: skip ahead (simulates a dropped TLP arriving out of order)
            ahead = rng.randint(1, 4)
            stim.append((1, (next_seq_model + ahead) & MASK12))
            # do not advance next_seq_model -- the "true" sender is still
            # waiting on the earlier TLPs that this model treats as lost
    return stim


def gen_lines(n, seed):
    """One continuous trace, driven through a single continuous DUT run (no
    hand-jumped starting state -- that produced a golden-model/RTL desync
    the first time this was tried, since the RTL has no way to jump state
    to match a fresh 'starting point' mid-simulation). Long enough that
    accept-heavy traffic naturally wraps 4095->0 at least once."""
    rng = random.Random(seed)
    stim = gen_stimulus(rng, n)
    next_rcv_seq = 0
    lines = []
    wrapped = False
    for tlp_valid, rx_seq_num in stim:
        prev = next_rcv_seq
        next_rcv_seq, accept, duplicate, gap = step(next_rcv_seq, tlp_valid, rx_seq_num)
        if accept and next_rcv_seq < prev:
            wrapped = True
        fields = [
            h(tlp_valid, 1), h(rx_seq_num, 3),
            h(accept, 1), h(duplicate, 1), h(gap, 1), h(next_rcv_seq, 3),
        ]
        lines.append(" ".join(fields))
    return lines, wrapped


if __name__ == "__main__":
    lines, wrapped = gen_lines(9000, 42)
    assert wrapped, "trace never wrapped 4095->0; lengthen it"
    with open("sim/vectors/rx_seq_check_vectors.txt", "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {len(lines)} rx_seq_check vectors (wraparound covered: {wrapped})")
