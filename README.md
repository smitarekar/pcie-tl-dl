# pcie-tl-dl

Transaction Layer and Data Link Layer of a PCIe Gen1/Gen2 endpoint, in Verilog.
No Physical Layer: the DL exposes a byte-stream port so a PHY can be attached
later.

Status: phase 1. Specification and block diagram only. No RTL yet.

## Contents

- `docs/spec.md` interfaces, TLP and DLLP formats, state encodings, open items
- `docs/diagrams/` draw.io sources and exported PNGs
- `rtl/` synthesizable Verilog, one module per file
- `tb/` self-checking testbenches, one per module
- `sim/Makefile` build, run, lint

## Architecture

![Block diagram](docs/diagrams/block_diagram.png)

The Transaction Layer runs at a fixed 32-bit DW, which is how PCIe defines
headers, Length, and byte enables. The Data Link Layer runs at a parameterized
`DATA_W` of 8, 16, or 32 bits, which is where the protocol is genuinely
byte-oriented: framing, sequence numbers, and LCRC. A gearbox converts between
the two and is the only place both widths are visible.

Each endpoint instance implements both a requester and a completer path, because
the phase-6 loopback connects two endpoint instances directly.

## Building it

```
cd sim
make sim
make wave
make lint
```

Requires Icarus Verilog for simulation and Verilator for lint.

## Phases

1. Spec, block diagram, interface tables
2. TLP pack and unpack with directed tests
3. LCRC, sequence numbering, replay buffer
4. Flow control credits
5. Config space and BAR decode
6. Top-level integration and two-endpoint loopback

## License

MIT. See `LICENSE`.
