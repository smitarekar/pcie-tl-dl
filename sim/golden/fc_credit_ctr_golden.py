#!/usr/bin/env python3
"""Golden model + vector generator for fc_credit_ctr.v.

Independently mirrors the module's two counters: peer_limit (overwritten by
whichever of InitFC1/InitFC2/UpdateFC arrives) and two monotonic consumption
totals (tx_consumed, rx_consumed), all under mod-2^W wraparound arithmetic.

Run directly to (re)generate sim/vectors/fc_credit_ctr_vectors.txt:
    python3 sim/golden/fc_credit_ctr_golden.py
"""

import random

HDR_W = 8
DATA_W = 12
HDR_MASK = (1 << HDR_W) - 1
DATA_MASK = (1 << DATA_W) - 1


def h(v, digits):
    return f"{v & ((1 << (digits * 4)) - 1):0{digits}x}"


def gen_lines(n, seed):
    rng = random.Random(seed)
    peer_limit_hdr = 0
    peer_limit_data = 0
    tx_consumed_hdr = 0
    tx_consumed_data = 0
    rx_consumed_hdr = 0
    rx_consumed_data = 0

    lines = []
    for _ in range(n):
        init1_valid = init2_valid = updatefc_valid = 0
        init1_hdr = init1_data = init2_hdr = init2_data = 0
        updatefc_hdr = updatefc_data = 0
        tx_consume_valid = rx_consume_valid = 0
        tx_consume_hdr = tx_consume_data = 0
        rx_consume_hdr = rx_consume_data = 0

        choice = rng.random()
        if choice < 0.05:
            init1_valid = 1
            init1_hdr = rng.getrandbits(HDR_W)
            init1_data = rng.getrandbits(DATA_W)
        elif choice < 0.10:
            init2_valid = 1
            init2_hdr = rng.getrandbits(HDR_W)
            init2_data = rng.getrandbits(DATA_W)
        elif choice < 0.30:
            updatefc_valid = 1
            # a real UpdateFC only grows the rolling total forward from the
            # last advertised value, but for pure counter-mechanics coverage
            # any value cycles correctly through the same mod-2^W update.
            updatefc_hdr = (peer_limit_hdr + rng.randint(0, 20)) & HDR_MASK
            updatefc_data = (peer_limit_data + rng.randint(0, 50)) & DATA_MASK

        # Independently, traffic may consume credit in either direction the
        # same cycle (these are unrelated event sources in the real design).
        if rng.random() < 0.5:
            tx_consume_valid = 1
            tx_consume_hdr = 1
            tx_consume_data = rng.randint(0, 4)
        if rng.random() < 0.5:
            rx_consume_valid = 1
            rx_consume_hdr = 1
            rx_consume_data = rng.randint(0, 4)

        if init1_valid:
            peer_limit_hdr, peer_limit_data = init1_hdr, init1_data
        elif init2_valid:
            peer_limit_hdr, peer_limit_data = init2_hdr, init2_data
        elif updatefc_valid:
            peer_limit_hdr, peer_limit_data = updatefc_hdr, updatefc_data

        if tx_consume_valid:
            tx_consumed_hdr = (tx_consumed_hdr + tx_consume_hdr) & HDR_MASK
            tx_consumed_data = (tx_consumed_data + tx_consume_data) & DATA_MASK

        if rx_consume_valid:
            rx_consumed_hdr = (rx_consumed_hdr + rx_consume_hdr) & HDR_MASK
            rx_consumed_data = (rx_consumed_data + rx_consume_data) & DATA_MASK

        tx_avail_hdr = (peer_limit_hdr - tx_consumed_hdr) & HDR_MASK
        tx_avail_data = (peer_limit_data - tx_consumed_data) & DATA_MASK

        fields = [
            h(init1_valid, 1), h(init1_hdr, 2), h(init1_data, 3),
            h(init2_valid, 1), h(init2_hdr, 2), h(init2_data, 3),
            h(updatefc_valid, 1), h(updatefc_hdr, 2), h(updatefc_data, 3),
            h(tx_consume_valid, 1), h(tx_consume_hdr, 2), h(tx_consume_data, 3),
            h(rx_consume_valid, 1), h(rx_consume_hdr, 2), h(rx_consume_data, 3),
            h(tx_avail_hdr, 2), h(tx_avail_data, 3),
            h(rx_consumed_hdr, 2), h(rx_consumed_data, 3),
        ]
        lines.append(" ".join(fields))
    return lines


if __name__ == "__main__":
    lines = gen_lines(3000, 11)
    with open("sim/vectors/fc_credit_ctr_vectors.txt", "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {len(lines)} fc_credit_ctr vectors")
