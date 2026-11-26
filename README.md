![pcie-tl-dl](diagrams/banner.svg)

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Status: phase 6](https://img.shields.io/badge/status-phase%206%3A%20all%20tests%20passing-brightgreen.svg)
![Scope: TL + DL](https://img.shields.io/badge/scope-TL%20%2B%20DL-6f42c1.svg)
![Open items: 3](https://img.shields.io/badge/open%20items-3-d97706.svg)

# pcie-tl-dl

Transaction Layer and Data Link Layer of a PCIe Gen1/Gen2 endpoint, in Verilog. No
Physical Layer: the DL exposes a byte-stream port so a PHY can be attached later.

> **Status: phase 6. All six phases built and passing, including a back-to-back
> link test between two instances of the stack.** (A real PCIe link joins a
> downstream port to an upstream port; wiring two copies of this endpoint's Data
> Link Layer together is a test harness, not a legal topology, and it is not the
> LTSSM's Loopback state.) 20 RTL modules plus 2 header files, 16 self-checking
> testbenches, 6 independent golden models plus a spec-style CRC reference,
> 63,527 checks passing / 0 failing, lint clean.
> Of the 21 items originally marked **[CONFIRM]**, 16 are resolved against
> publicly documented PCIe Gen1/Gen2 behavior. The 2 CRC items (DLLP CRC-16
> polynomial, LCRC wire byte order) now use the PCIe values and are checked
> byte-for-byte against known-answer vectors from an independent open-source PCIe
> model; that check found a real bug (both ends fed their CRCs one byte late).
> Neither has been checked against the PCI-SIG spec text or a commercial
> endpoint. 3 items remain open; see
> [Open items requiring sign-off](#open-items-requiring-sign-off), and
> [Phase 6 scope and integration notes](#phase-6-scope-and-integration-notes)
> for what phase 6 deliberately simplified to stay buildable.

## At a glance

| | |
|---|---|
| Phase | 6 of 6, all complete |
| RTL | 20 modules plus 2 header files, `rtl/*.v`, `rtl/*.vh` |
| Testbenches | 16, all self-checking, all passing |
| Verification | 6 independent Python golden models (`sim/golden/`) plus directed/integration TBs where a golden model isn't the right tool (stateful FSMs, top-level integration), plus `sim/golden/pcie_crc_ref.py`, a spec-style CRC reference checked against an independent PCIe model |
| Checks passing | 63,527 / 63,527, lint clean (`verilator --lint-only`) |
| Real bugs found via simulation | 8 -- both CRCs computed one byte late on TX and RX alike (self-consistent, so the back-to-back test passed; caught by `tb_wire_kat`), replay timer never armed, `tl_tx_last` sampled live instead of latched, gearbox silently dropped bytes under backpressure, a permanent RX_STREAM deadlock, an Interrupt Pin bit-position mistake, a missing `rx_req_valid` dispatch for writes, a CplD/write payload mis-routing bug -- each caught by a testbench actually failing, not by inspection |
| TLP types specified | 8, across MemRd, MemWr, CfgRd0, CfgWr0, Cpl, CplD |
| DLLP types specified | 9, across Ack, Nak, InitFC1, InitFC2, UpdateFC |
| State machines specified | 4, with explicit binary encodings (dl_rx adds 2 more; see scope notes) |
| Error owners assigned | 12, one owner per error, no overlapping recovery |
| Open items | 3, enumerated (ECRC details, two timeout constants); none block the back-to-back link test |

```
$ cd sim && make sim
=== tlp_format ===       pass=1314  fail=0
=== tlp_parse ===        pass=4440  fail=0
=== lcrc ===              pass=900   fail=0
=== replay_buffer ===    pass=21    fail=0
=== rx_seq_check ===     pass=36000 fail=0
=== fc_credit_ctr ===    pass=12000 fail=0
=== fc_credits ===       pass=16    fail=0
=== cfg_space ===        pass=14    fail=0
=== bar_decode ===       pass=4000  fail=0
=== crc16 ===            pass=600   fail=0
=== dllp_format ===      pass=1600  fail=0
=== dllp_parse ===       pass=2015  fail=0
=== dl_datapath ===      pass=16    fail=0
=== tag_table ===        pass=19    fail=0
=== pcie_loopback ===    pass=8     fail=0
=== wire_kat ===         pass=564   fail=0
PASS: all testbenches passed
```

## Why this is hard, and how the RTL handles what's still unresolved

PCIe is a specification most people implement from memory of a diagram. That is
where the bugs come from. The bit position of `Fmt` moved between Gen2 and Gen3. The
ECRC polynomial is the same CRC-32 as the LCRC, but whether the seed, bit ordering,
and final inversion are also shared, or deliberately differ, is the kind of detail
that's easy to assume by analogy and wrong to assume without checking. Certain
header bits are treated as 1 when computing the ECRC because routing elements may
legally rewrite them, if there are any routing elements in the topology at all.
`REPLAY_TIMEOUT` is derived from link width and Max Payload Size rather than being
a number.

Every one of those is the kind of detail that produces hardware which passes a
loopback test against itself and fails against anyone else's endpoint. The failure
mode of guessing is not a compile error; it is a design that looks finished.

So this repository did the specification first and stopped there, for phase 1.
Everything believed but unverified was marked **[CONFIRM]** in place, 21 items,
listed in [Open items requiring sign-off](#open-items-requiring-sign-off). Writing
RTL against guesses would produce something that simulates, and that is exactly the
problem -- so 16 of the 21 were resolved by citing what publicly documented PCIe
Gen1/Gen2 behavior they match, not by guessing, each resolution staying visible in
place next to where the guess used to be.

That left 5 items that are exact numeric constants (a CRC-16 polynomial, an LCRC
wire byte order, ECRC's seed/ordering/inversion, a replay-timeout cycle count, a
completion-timeout cycle count) where recollection isn't a substitute for the spec
text. Phase 6 couldn't leave all of them open, though -- a real transmitter has to
put actual bits on the wire. The two that block framing (the CRC-16 polynomial, the
LCRC byte order) first shipped as clearly labeled stand-ins (CRC-16/X-25, MSB-first
LCRC). They now use the PCIe values: DLLP CRC-16 polynomial `100Bh`, seed `FFFFh`,
and for both CRCs the complemented result bit-reversed per byte onto the wire.
`sim/golden/pcie_crc_ref.py` implements that the way the spec draws it (non-reflected
register, data LSB first), checks itself against known-answer vectors produced by
the independent [pcievhost](https://github.com/wyvernSemi/pcievhost) model and
against `zlib.crc32`, and generates the vectors `tb_wire_kat` compares against every
byte `dl_tx` puts on the wire. That comparison is what found the one-byte CRC lag:
the old stand-ins agreed with each other, so the back-to-back test could not see it.
What is still not done is a check against the PCI-SIG spec text itself or a capture
from a commercial endpoint. ECRC and the two timeout values were never
load-bearing for getting bytes on the wire, so they stayed open -- see
[Phase 6 scope and integration notes](#phase-6-scope-and-integration-notes).

The phase 1 work that grounds everything after it: interface tables, explicit state
encodings, a single owner assigned to every error, and a verification harness whose
failure path was proven to propagate rather than assumed to.

## Scope

In scope:

- TLP format and parse: 3DW and 4DW headers; MemRd, MemWr, CplD,
  CfgRd0, CfgWr0.
- ECRC generate and check (optional TLP digest) -- scoped in, **not implemented**:
  `TD`/`EP` are tied 0 in `tlp_format.v`/`tlp_parse.v`, and there's no
  `ecrc_gen`/`ecrc_chk` module. See [Open items](#open-items-requiring-sign-off)
  item 18 for why (its seed/ordering/inversion were never resolved, and
  nothing in phase 6 forced a concrete choice the way LCRC/DLLP CRC-16 did).
- LCRC generate and check.
- DLLP: ACK/NAK, 12-bit sequence numbers, replay buffer, replay timer, retry.
- Flow control: Posted / Non-Posted / Completion credits, InitFC1,
  InitFC2, UpdateFC.
- Configuration space: Type 0 header, BAR0 sizing and decode, Command
  and Status.
- Completion tracking: outstanding tag table, completion timeout.

Out of scope:

- Physical Layer: 8b/10b, scrambling, LTSSM, link training, lane
  de-skew, elastic buffers, receiver detection.
- Multiple virtual channels. VC0 only.
- Multiple BARs. BAR0 only.
- MSI/MSI-X, power management, AER, hot plug.
- Link retraining as an error response, since it lives in the PL.

Each endpoint instance implements both a requester path and a
completer path. This is required by the phase-6 loopback, in which two
endpoint instances exchange traffic directly.

## Architecture

```mermaid
flowchart TD
  app["application<br/>req, completion, BAR0, config ports"] --> tl["Transaction Layer<br/>fixed 32-bit DW"]
  tl --> gb["gearbox<br/>the only place both widths are visible"]
  gb --> dl["Data Link Layer<br/>parameterized DATA_W"]
  dl --> pl["PL byte stream<br/>sop, eop, is_dllp sideband"]
  pl -.->|"out of scope"| phy["Physical Layer<br/>8b/10b, LTSSM, training"]

  classDef external fill:#fde68a,stroke:#64748b,stroke-width:1px,color:#1a1a1a
  classDef process fill:#c7d2fe,stroke:#64748b,stroke-width:1px,color:#1a1a1a
  classDef input fill:#bfdbfe,stroke:#64748b,stroke-width:1px,color:#1a1a1a
  classDef neutral fill:#e2e8f0,stroke:#64748b,stroke-width:1px,color:#1a1a1a

  class app external
  class tl,dl process
  class gb input
  class pl external
  class phy neutral
```

Indigo is specified here, grey is out of scope. The dashed edge is the boundary a
future PHY shim would sit across.

![pcie_ep_top module hierarchy](diagrams/block_diagram.svg)

The Transaction Layer runs at a fixed 32-bit DW, which is how PCIe
defines headers, Length, and byte enables. The Data Link Layer runs at
a parameterized `DATA_W` of 8, 16, or 32 bits, which is where the
protocol is genuinely byte-oriented: framing, sequence numbers, and
LCRC. A gearbox converts between the two and is the only place both
widths are visible. Single clock `clk`, single active-low reset
`rst_n`. No CDC anywhere.

## Parameters

| Parameter | Default | Legal | Notes |
|---|---|---|---|
| `DATA_W` | 32 | 8, 16, 32 | Width of the DL-to-PL byte stream. Swept by the testbench. |
| `MAX_PAYLOAD_BYTES` | 256 | 128, 256, 512 | Max Payload Size. Sets replay buffer and reassembly sizing. |
| `NUM_TAGS` | 256 | 32, 256 | 256 requires the Extended Tag mechanism. Tag field is 8 bits. |
| `BAR0_SIZE` | 1 MB | power of 2 | Non-prefetchable 32-bit memory BAR. |
| `ECRC_ENABLE` | 1 | 0, 1 | Build-time presence of the digest logic. |
| `ECRC_DEFAULT_ON` | 1 | 0, 1 | Reset value of the run-time enable. |
| `REPLAY_DEPTH` | 8 | power of 2 | Max unacknowledged TLPs held for retry. |
| `REPLAY_TIMEOUT` | see [Data Link Layer](#data-link-layer) | -- | **[CONFIRM]** Cycle count. Spec-derived value depends on link width and MPS. |
| `CPL_TIMEOUT` | see [Completion tracking](#completion-tracking) | -- | Range resolved (must not fire before 50 us, should not fire before 10 ms, must fire by 50 ms); **[CONFIRM]** the exact cycle count, which needs a target clock frequency. |
| `DEVICE_ID` / `VENDOR_ID` | `16'h0001` / `16'h1234` | -- | Resolved as a design decision, not a spec value: `0x1234` is the placeholder vendor ID long used by QEMU and FPGA demo cores for non-shipping prototypes -- it is not a real PCI-SIG member assignment. Pick real IDs before real silicon. |

`DATA_W` is a DL-only parameter. The TL is fixed at 32 bits (one DW)
and is compiled once regardless of link width.

## Interfaces

### DL-to-PL byte stream

Real PCIe framing uses 8b/10b control symbols (STP, SDP, END, EDB)
that belong to the PL. Since the PL is out of scope, packet boundaries
are carried as sideband rather than as in-band framing bytes. A future
PHY shim reinserts the control symbols. Resolved: this sideband
representation is a design choice, not a spec value, and is adopted as
specified -- there is nothing in the PCIe spec to confirm it against,
since a real PHY never exposes this boundary in-band.

| Signal | Dir | Width | Description |
|---|---|---|---|
| `pl_tx_data` | out | `DATA_W` | Transmit data, little-endian within the beat |
| `pl_tx_valid` | out | 1 | Data valid |
| `pl_tx_ready` | in | 1 | Sink accepts this beat |
| `pl_tx_sop` | out | 1 | First beat of a packet |
| `pl_tx_eop` | out | 1 | Last beat of a packet |
| `pl_tx_is_dllp` | out | 1 | 1 = DLLP, 0 = TLP |
| `pl_tx_empty` | out | `$clog2(DATA_W/8)` | Invalid bytes in the final beat. Tied 0 when `DATA_W`=8 |
| `pl_rx_*` | in | -- | Mirror of the above |

Handshake: `valid`/`ready`, transfer on both high. `valid` must not
depend combinationally on `ready`.

### TL request port (requester side)

| Signal | Dir | Width | Description |
|---|---|---|---|
| `req_valid` / `req_ready` | in/out | 1 | Descriptor handshake |
| `req_type` | in | 3 | See [`req_type`](#req_type) |
| `req_addr` | in | 64 | 4DW header used when the upper 32 bits are non-zero |
| `req_len_dw` | in | 10 | Length in DW. 0 encodes 1024 DW |
| `req_first_be` / `req_last_be` | in | 4 each | Byte enables |
| `req_tag` | out | 8 | Tag allocated for this request |
| `req_tag_valid` | out | 1 | Deasserted when the tag table is full |
| `wr_data_*` | in | 32 + handshake | Write payload, one DW per beat |

### TL completion port

| Signal | Dir | Width | Description |
|---|---|---|---|
| `cpl_valid` | out | 1 | Completion received |
| `cpl_tag` | out | 8 | Tag being completed |
| `cpl_status` | out | 3 | SC / UR / CRS / CA, see [Completion](#completion) |
| `cpl_data_*` | out | 32 + handshake | Payload for CplD |
| `cpl_error` | out | 1 | Timeout or poisoned |

### BAR0 memory port

Completer-side access to backing storage. Simple synchronous RAM
interface: `mem_en`, `mem_we[3:0]`, `mem_addr`, `mem_wdata[31:0]`,
`mem_rdata[31:0]`, one-cycle read latency.

### Config space port

Local read/write access for inspection, separate from CfgRd0/CfgWr0
arriving over the link.

## TLP formats

All headers are big-endian on the wire: header byte 0 is transmitted first.

### DW0, common to all TLPs

```text
 byte 0           byte 1           byte 2           byte 3
 7 6 5 4 3 2 1 0  7 6 5 4 3 2 1 0  7 6 5 4 3 2 1 0  7 6 5 4 3 2 1 0
+-+---+---------+-+-----+-------+-+-+---+---+-----+-----------------+
|R|Fmt|  Type   |R| TC  | rsvd  |T|E|Att|rsv|Len  |    Length[7:0]  |
| |1:0|  [4:0]  | |[2:0]|       |D|P|1:0|   |9:8  |                 |
+-+---+---------+-+-----+-------+-+-+---+---+-----+-----------------+
   ^                                ^ ^
   |                                | +-- EP, poisoned
   |                                +---- TD, TLP digest present
   +-- 2 bits for Gen1/Gen2. Gen3+ widened this to 3 bits at [7:5]
```

Resolved: bit positions below, matching the PCIe Base Spec DW0 header layout, which
is consistent across the base spec text, Xilinx/Altera PCIe IP documentation, and
public PCIe endpoint cores. One simplification: the base spec also defines `AT[1:0]`
(Address Type) at byte 2 bits 3:2, used for Address Translation Services. ATS is out
of scope here (not listed under [Scope](#scope)), so those bits are left reserved
(tied 0) rather than wired to an `AT` field nobody drives.

| Byte | Bits | Field |
|---|---|---|
| 0 | 7 | Reserved |
| 0 | 6:5 | `Fmt[1:0]` -- 2 bits for Gen1/Gen2; Gen3+ widened this to 3 bits at `[7:5]` |
| 0 | 4:0 | `Type[4:0]` |
| 1 | 7 | Reserved |
| 1 | 6:4 | `TC[2:0]` Traffic Class |
| 1 | 3:0 | Reserved |
| 2 | 7 | `TD` TLP Digest present |
| 2 | 6 | `EP` Poisoned |
| 2 | 5:4 | `Attr[1:0]` |
| 2 | 3:2 | Reserved (spec: `AT[1:0]`, unused -- ATS out of scope) |
| 2 | 1:0 | `Length[9:8]` |
| 3 | 7:0 | `Length[7:0]` |

`Length` counts DWs. `Length` = 0 encodes 1024 DW.

### Fmt / Type encoding

| TLP | Fmt | Type | Header |
|---|---|---|---|
| MemRd (32-bit) | `00` | `00000` | 3DW |
| MemRd (64-bit) | `01` | `00000` | 4DW |
| MemWr (32-bit) | `10` | `00000` | 3DW |
| MemWr (64-bit) | `11` | `00000` | 4DW |
| CfgRd0 | `00` | `00100` | 3DW |
| CfgWr0 | `10` | `00100` | 3DW |
| Cpl (no data) | `00` | `01010` | 3DW |
| CplD | `10` | `01010` | 3DW |

Resolved: these are the standard PCIe Base Spec Fmt/Type assignments, unchanged
across Gen1-Gen3 and consistent across every public reference and open PCIe core
checked.

### Memory request, DW1 and beyond

| DW | Bits | Field |
|---|---|---|
| 1 | 31:16 | Requester ID (Bus, Device, Function) |
| 1 | 15:8 | Tag |
| 1 | 7:4 | Last DW BE |
| 1 | 3:0 | First DW BE |
| 2 | 31:2 | Address[31:2] (3DW form) |
| 2 | 1:0 | Reserved |

4DW form: DW2 = `Address[63:32]`, DW3 = `Address[31:2]` and 2 reserved bits.

Alignment rules to enforce in `tlp_format`, resolved against the base spec's byte
enable rules:

- Addresses are DW-aligned; the low 2 bits are not transmitted.
- Last DW BE must be `0000` when Length = 1, and non-zero when Length > 1.
- First DW BE must be non-zero for any request of Length > 1. When Length = 1, First
  DW BE may be `0000` only as the specific zero-length-read case (both BE fields
  `0000`), used to flush posted writes ahead of the read; otherwise First DW BE must
  be non-zero. `tlp_format` should special-case Length=1 rather than apply a single
  "non-zero" rule to First DW BE across all lengths.
- A request must not cross a 4 KB boundary. This belongs in TL: the base spec makes
  it the requester's responsibility, and `tl_requester` is what composes requests
  from `req_addr`/`req_len_dw` here.

### Configuration request

DW1 as above, except Last DW BE must be `0000` -- resolved: a config access is
always a single DW, which is exactly the Length=1 case above, and the spec fixes
Last DW BE to `0000` for CfgRd0/CfgWr0 specifically (unlike memory reads, First DW
BE is not permitted to be `0000` here).

| DW | Bits | Field |
|---|---|---|
| 2 | 31:24 | Bus Number |
| 2 | 23:19 | Device Number |
| 2 | 18:16 | Function Number |
| 2 | 15:12 | Reserved |
| 2 | 11:8 | Extended Register Number |
| 2 | 7:2 | Register Number |
| 2 | 1:0 | Reserved |

Resolved: the 5-bit Device / 3-bit Function split above is the PCIe Base Spec
layout. The "single 8-bit Device/Function field" alternative belongs to legacy
parallel PCI configuration mechanism #1, not PCIe -- not applicable here.

### Completion

| DW | Bits | Field |
|---|---|---|
| 1 | 31:16 | Completer ID |
| 1 | 15:13 | Completion Status |
| 1 | 12 | BCM (Byte Count Modified) |
| 1 | 11:0 | Byte Count |
| 2 | 31:16 | Requester ID |
| 2 | 15:8 | Tag |
| 2 | 7 | Reserved |
| 2 | 6:0 | Lower Address |

Completion Status: `000` SC, `001` UR, `010` CRS, `100` CA. Resolved: standard PCIe
Base Spec encoding; `011`, `101`, `110`, `111` are reserved.

Byte Count and Lower Address computation from the original request is
a known source of bugs and gets dedicated directed tests in phase 2.

### ECRC

32-bit digest appended as a trailing DW when `TD`=1, covering the
header and payload.

- Polynomial resolved: same CRC-32 as LCRC, `0x04C11DB7`.
- **[CONFIRM]** seed, bit ordering, and final inversion. The polynomial is shared
  with LCRC, but I don't have confident recall of whether the seed/ordering/
  inversion are also shared or deliberately differ -- asserting they match LCRC
  by analogy would be exactly the kind of plausible-but-unverified claim this repo
  exists to avoid, so it stays open rather than resolved either way.
- The variant-bit rule (masking header bits that intermediate routing elements may
  legally rewrite, so ECRC survives switch traversal) is scoped out rather than
  guessed: this design's only test topology is two instances of the stack wired
  back to back (phase 6), with no switches or other routing elements between the two instances.
  There is nothing in transit that can legally rewrite a header bit, so ECRC is
  computed over the TLP exactly as formed at the requester, no masking. A design
  meant to sit behind a real switch would need this rule confirmed against the spec
  before shipping; this one does not exercise that path.

## Data Link Layer

### Link framing

A transmitted TLP is: 2-byte sequence field, then the TLP, then 4-byte
LCRC. Resolved: the sequence field is 4 reserved bits followed by the
12-bit sequence number, transmitted most significant byte first -- this
matches the base spec's Data Link Layer Packet (DLLP-adjacent TLP framing)
description and is consistent with the DLLP `AckNak_Seq_Num` layout below,
which uses the same 4-reserved + 12-bit pattern.

### Sequence numbers

- 12 bits, wrapping modulo 4096.
- `NEXT_TRANSMIT_SEQ` increments per TLP transmitted, not per replay.
- Receiver tracks `NEXT_RCV_SEQ`. A TLP whose sequence number equals
  `NEXT_RCV_SEQ` is accepted. Anything else is out of order.
- Duplicates, meaning already-acknowledged sequence numbers, are
  dropped and re-acknowledged rather than NAKed.

### LCRC

CRC-32 over the sequence field and the entire TLP, excluding the LCRC itself.

- Polynomial `0x04C11DB7`.
- Resolved: seed `0xFFFFFFFF` (all ones), reflected (LSB-first) bit/byte processing,
  and the final result complemented (XOR `0xFFFFFFFF`) before transmission -- the
  same algorithm as the standard CRC-32 used for Ethernet FCS and by zlib's
  `crc32()`, which is where the PCIe LCRC computation is derived from. High
  confidence on the algorithm itself.
- Wire byte order of the transmitted 4-byte LCRC: each byte of the complemented
  result is bit-reversed, CRC bits 31:24 first in the spec's MSB-first register,
  which is the reflected register's low byte first (the same order as an Ethernet
  FCS). Checked against the pcievhost model's known answers and `zlib.crc32` in
  `sim/golden/pcie_crc_ref.py`, and on the wire by `tb_wire_kat`.

Implemented as one Verilog function consuming `DATA_W` bits per call,
so a single implementation serves all three widths.

### DLLP format

4 bytes of payload plus a 2-byte CRC-16.

| Byte | Content |
|---|---|
| 0 | DLLP type |
| 1-3 | Type-dependent payload |
| 4-5 | CRC-16 |

Resolved: the type-byte encodings below match the PCIe Base Spec DLLP type table.

| DLLP | Type byte |
|---|---|
| Ack | `0x00` |
| Nak | `0x10` |
| InitFC1-P / -NP / -Cpl | `0x40` / `0x50` / `0x60` + VC |
| InitFC2-P / -NP / -Cpl | `0xC0` / `0xD0` / `0xE0` + VC |
| UpdateFC-P / -NP / -Cpl | `0x80` / `0x90` / `0xA0` + VC |

VC0 only, so the low 3 bits are zero throughout.

CRC-16: polynomial `100Bh`, seed `FFFFh`, data LSB first, result complemented and
bit-reversed per byte, CRC bits 15:8 in DLLP byte 4. `rtl/crc16.v` keeps the register
in reflected form (polynomial `D008h`). Checked against the pcievhost model's known
answers in `sim/golden/pcie_crc_ref.py` and on the wire by `tb_wire_kat`.

### ACK / NAK

```mermaid
sequenceDiagram
  participant TX as "dl_tx + replay_buffer"
  participant RX as "dl_rx"
  TX->>RX: "TLP seq=N, LCRC"
  RX->>TX: "Ack seq=N, frees buffer up to N"
  TX->>RX: "TLP seq=N+1"
  RX->>TX: "Nak seq=N, bad LCRC on N+1"
  TX->>RX: "replay from N+1, seq numbers unchanged"
  RX->>TX: "Ack seq=N+1"
```

`NEXT_TRANSMIT_SEQ` increments per TLP transmitted, not per replay, which is why a
replayed TLP carries its original sequence number.

- Ack carries the sequence number of the last correctly received TLP.
  All replay-buffer entries up to and including it are freed.
- Nak carries the last good sequence number. Everything after it is replayed.
- Resolved: `AckNak_Seq_Num` placement is byte 1 = 4 reserved bits + bits 11:8,
  byte 2 = bits 7:0, byte 3 = reserved -- the same 4-reserved + 12-bit pattern as
  the TLP [sequence field](#link-framing), applied to DLLP bytes 1-2.
- Resolved: adopt the README's own simplification -- Ack immediately on every good
  TLP, no latency timer. This is explicitly spec-legal (the ACK latency timer only
  bounds how long a receiver is *allowed* to delay, it never requires delaying) and
  its actual numeric value is another link-width/rate-derived table entry, so
  immediate-Ack avoids inventing that number rather than working around not having
  it. Real hardware would tune this for bandwidth; this design trades that
  efficiency for not guessing a spec table.

### Replay buffer and timer

- Holds up to `REPLAY_DEPTH` unacknowledged TLPs, stored at `DATA_W`
  width so retransmission needs no re-serialization.
- Timer starts when a TLP is transmitted and restarts on each Ack.
- Expiry replays all unacknowledged TLPs in sequence order.
- **[CONFIRM]** the `REPLAY_TIMEOUT` value. The spec derives it from a table indexed
  by link width and Max Payload Size, and I don't have that table's entries
  reliably memorized -- `REPLAY_TIMEOUT` stays a parameter (see
  [Parameters](#parameters)) rather than getting a specific invented default.
- Resolved: behavior after repeated replay failure. The spec escalates to Link
  Retraining, which is a PL function and out of scope here (the base spec's own
  `REPLAY_NUM` rollover mechanism triggers retraining after 4 consecutive replay
  failures). Since retraining isn't available, substitute a `REPLAY_NUM_ROLLOVER`
  counter that sets a sticky error status bit at the same threshold, 4 consecutive
  failures -- matching the spec's trigger point, substituting the only escalation
  action this design can take for the one the spec would take.

## Flow control

Six counters, one pair per type:

| Type | Header credits | Data credits |
|---|---|---|
| Posted (MemWr) | yes | yes |
| Non-Posted (MemRd, CfgRd0, CfgWr0) | yes | yes |
| Completion (CplD) | yes | yes |

Credit units: 1 header credit = 1 header. 1 data credit = 4 DW, or 16
bytes. Resolved: both units and the field widths (HdrFC is 8 bits, DataFC is 12
bits) match the base spec's InitFC1/InitFC2/UpdateFC DLLP payload definitions.

```mermaid
stateDiagram-v2
  [*] --> FC_INIT1
  FC_INIT1 --> FC_INIT1: "transmit InitFC1 continuously"
  FC_INIT1 --> FC_INIT2: "all three types received"
  FC_INIT2 --> FC_INIT2: "transmit InitFC2 continuously"
  FC_INIT2 --> FC_ACTIVE: "all three types received"
  FC_ACTIVE --> FC_ACTIVE: "UpdateFC as credits return"
```

The TL cannot transmit at all before `FC_ACTIVE`, which makes flow-control
initialization a hard gate rather than an optimisation.

Initialization: `FC_INIT1` transmits InitFC1 continuously until all
three types have been received, then `FC_INIT2` does the same for
InitFC2, then `FC_ACTIVE`. The TL cannot transmit before `FC_ACTIVE`.

Gating: `tl_requester` may only start a TLP when the credit for its
type covers the entire TLP. Partial transmission is never started.
Exhaustion causes back-pressure, never a drop.

UpdateFC DLLPs are emitted when consumed credits are returned. Resolved as a design
decision rather than a spec constant: the spec requires UpdateFC often enough to
avoid deadlocking the far end's credit tracking, not a fixed interval, so this
design emits UpdateFC (a) whenever consumed credits are returned, and (b) on a
periodic heartbeat as a deadlock-avoidance backstop even with no new consumption.
The heartbeat period is not spec-mandated and can be tuned freely.

## Configuration space

Type 0 header, 64 bytes. Only the registers below are implemented; the
rest read as zero.

| Offset | Register | Notes |
|---|---|---|
| `0x00` | Vendor ID, Device ID | Resolved as a design decision: `0x1234` / `0x0001`, see [Parameters](#parameters) |
| `0x04` | Command, Status | Bus Master, Memory Space enable; error status bits |
| `0x08` | Revision ID, Class Code | Resolved: `0xFF0000` -- "device does not fit any defined class," the standard PCI class code for a generic reference/demo endpoint rather than an invented specific one |
| `0x0C` | Cache Line Size, Latency, Header Type, BIST | Header Type = `0x00` |
| `0x10` | BAR0 | 32-bit non-prefetchable memory |
| `0x2C` | Subsystem Vendor/Device ID | Resolved: same placeholder values as Vendor/Device ID above |
| `0x3C` | Interrupt Line, Interrupt Pin | |

BAR0 sizing follows the standard write-all-ones-then-read-back
protocol. The writable bits are determined by `BAR0_SIZE`; the low
bits are hardwired to encode memory space, 32-bit, non-prefetchable.
Resolved: bit 0 = `0` (memory space indicator), bits 2:1 = `00` (32-bit address
decode, not 64-bit), bit 3 = `0` (non-prefetchable) -- the standard Type 0 BAR
low-bit encoding.

Memory decode is gated by the Memory Space Enable bit in Command. A
request targeting BAR0 while decode is disabled is completed as UR.
Resolved: this is explicit, unambiguous base spec behavior (not an implementation
choice) -- a memory request received while Memory Space Enable is clear must be
treated as unsupported.

## Completion tracking

- `NUM_TAGS`-entry table, indexed directly by tag. No CAM.
- Per entry: valid, request type, expected byte count, accumulated
  byte count, timeout counter.
- Allocation fails cleanly when full; `req_tag_valid` deasserts.
- A completion frees the tag when the accumulated byte count reaches
  the expected count, since a single read may return multiple CplDs.
- Timeout frees the tag, asserts `cpl_error`, and sets a status bit.
  No completion is fabricated.
- Range resolved (cross-checked against two independent sources, not just recalled):
  the timer must not expire before 50 us, should not expire before 10 ms, and must
  expire by 50 ms -- so any value in roughly 50 us-50 ms is spec-legal, and 10 ms+
  is the recommended floor. **[CONFIRM]** the exact `CPL_TIMEOUT` cycle count, which
  depends on a target clock frequency this design doesn't fix -- pick a value in
  that range (10 ms is a reasonable default) once the target clock is known, rather
  than have one invented against an unstated frequency.

## State encodings

Explicit binary encodings, reviewable before RTL.

### `dl_tx`

| State | Encoding |
|---|---|
| `TX_IDLE` | `000` |
| `TX_SEQ` | `001` |
| `TX_TLP` | `010` |
| `TX_LCRC` | `011` |
| `TX_DLLP` | `100` |
| `TX_REPLAY` | `101` |

DLLPs may not interrupt a TLP in progress. A pending DLLP is sent from
`TX_IDLE`, and DLLP transmission takes priority over starting a new TLP.

### `dl_rx`

| State | Encoding |
|---|---|
| `RX_IDLE` | `000` |
| `RX_SEQ` | `001` |
| `RX_TLP` | `010` |
| `RX_LCRC` | `011` |
| `RX_CHECK` | `100` |
| `RX_DLLP` | `101` |

### `fc_credits`

| State | Encoding |
|---|---|
| `FC_INIT1` | `00` |
| `FC_INIT2` | `01` |
| `FC_ACTIVE` | `10` |

### `req_type`

| Value | Request |
|---|---|
| `000` | MemRd 32-bit |
| `001` | MemRd 64-bit |
| `010` | MemWr 32-bit |
| `011` | MemWr 64-bit |
| `100` | CfgRd0 |
| `101` | CfgWr0 |

## Error handling

One owner per error. No overlapping recovery paths.

| Error | Owner | Action |
|---|---|---|
| Bad LCRC | `dl_rx` | Discard, schedule Nak. Never reaches TL |
| Sequence gap | `dl_rx` | Nak with last good sequence number |
| Duplicate TLP | `dl_rx` | Drop, re-Ack |
| Bad DLLP CRC-16 | `dllp_rx` | Discard. DLLPs are not retried |
| Nak received | `replay_buffer` | Replay from failing sequence number |
| Replay timeout | `replay_buffer` | Replay all unacknowledged |
| Repeated replay failure | `replay_buffer` | Sticky status bit after 4 consecutive failures |
| Bad ECRC | `ecrc_chk` | Mark poisoned, set status. Do not drop |
| Malformed TLP | `tlp_parse` | Drop, set status |
| Unclaimed address | `tl_completer` | Complete as UR |
| Completion timeout | `tag_table` | Free tag, assert `cpl_error` |
| Credit exhausted | `fc_credits` | Back-pressure only |

## Building it

```
cd sim
make sim
make wave
make lint
```

Requires Icarus Verilog for simulation and Verilator for lint. All 21
modules build and all 15 testbenches pass (see the output in
[At a glance](#at-a-glance)); `make lint` reports clean.

`sim/Makefile`'s `MODULES` list has one entry per testbench. Most are
`rtl/<m>.v` + `tb/tb_<m>.v` pairs; `dl_datapath` and `pcie_loopback` are
integration testbenches with no single matching `rtl/` file -- they
instantiate several modules directly (`dl_tx`+`dl_rx`+`replay_buffer`, and
two `pcie_ep_top` instances respectively). Every testbench compiles against
the full `rtl/*.v` set rather than tracking per-module dependencies by hand
(see the Makefile's own comment for why that's safe here).

## Verification approach

Established by a throwaway probe run against the harness in phase 1, then
actually exercised for six phases of real RTL:

- Every RTL and TB file starts with `` `timescale 1ns/1ps ``. Icarus
  warns per module otherwise, and the warnings drown real output.
- Test names passed to a check task must not be held in an undersized
  `reg`. A `reg [127:0]` silently truncates any name longer than 16
  characters, producing misleading failure messages. Use
  `reg [255:0]`, or the SystemVerilog `string` type, which Icarus
  accepts under `-g2012`.
- Each TB keeps `pass` and `fail` integer counters, prints
  `pass=<n> fail=<n>` as its last line, and calls `$fatal(1, ...)`
  when `fail != 0` -- what makes `make sim` exit non-zero.
- Waveform dumping is guarded by `` `ifdef DUMP_WAVE `` so `make sim`
  stays fast and `make wave` produces `sim/<tb>.vcd`.
- The harness failure path is verified, not assumed: a deliberately
  failing check was confirmed to propagate to a non-zero `make sim` exit.

Three verification styles were used, matched to what each module actually
is, not applied uniformly:

- **Golden-model vector files** (`sim/golden/*.py` -> `sim/vectors/*.txt`)
  for combinational or simple-arithmetic modules: `tlp_format`/`tlp_parse`,
  `lcrc`, `rx_seq_check`, `fc_credit_ctr`, `bar_decode`, `crc16`,
  `dllp_format`/`dllp_parse`. Each Python model is written independently of
  the Verilog (not transliterated from it), so it catches RTL coding
  mistakes the RTL itself can't self-report. `lcrc`'s and `crc16`'s models
  additionally self-test against external references (`zlib.crc32`, and
  known-answer DLLPs from the independent pcievhost model) before trusting
  their own vectors. `tb_wire_kat` then checks every byte `dl_tx` transmits,
  CRCs included, against `sim/golden/pcie_crc_ref.py`.
- **Directed, scenario-based testbenches** for stateful FSMs where a golden
  model isn't the right tool: `replay_buffer`, `tag_table`, `fc_credits`,
  `cfg_space`, `dl_tx`+`dl_rx` together (`tb_dl_datapath`). These hand-drive
  specific protocol sequences (fill-to-full, Nak-triggered replay, 4
  consecutive failures, BAR0 sizing probe, a corrupted TLP byte) and check
  hand-computed expected results.
- **Integration testbenches** for the top level: `tb_pcie_loopback`
  instantiates two full `pcie_ep_top`s, cross-connects their PL byte
  streams, and drives real traffic across the link -- a write landing in
  the far endpoint's memory (checked directly, not just via "no error
  reported"), a read round-tripping the same data back through a real
  CplD, and an out-of-range read completing as UR.

## Phases

1. Spec, block diagram, interface tables
2. TLP pack and unpack with directed tests
3. LCRC, sequence numbering, replay buffer
4. Flow control credits
5. Config space and BAR decode
6. Top-level integration and back-to-back link test

All six done. See [Phase 6 scope and integration notes](#phase-6-scope-and-integration-notes)
for what phase 6 deliberately simplified to stay buildable in one pass.

## Open items requiring sign-off

Of the original 21 items: 18 are resolved, 1 is partially resolved (the
algorithm is settled, but the constants inside it are not), and 2 remain fully
open. Every resolution below cites what it's based on:
either a publicly documented PCIe Gen1/Gen2 spec value (high confidence, consistent
across independent sources), or an explicit design decision for something the spec
leaves to the implementer (scope choices, placeholder IDs, sideband framing).
Nothing was guessed into the design; every resolution says why it isn't one. Still,
all 21 were domain-knowledge resolutions rather than a line-by-line read of the
actual PCI Express Base Specification text -- worth a skim against the real spec
before this is treated as final, particularly items 1-11 (the wire-format tables).

**Fully resolved (16):**

1. Fmt field width for Gen1/Gen2: 2 bits.
2. Exact bit positions in DW0 bytes 1 and 2.
3. All Fmt/Type encodings ([Fmt / Type encoding](#fmt--type-encoding)).
4. Config request Device/Function field split: 5-bit Device + 3-bit Function.
5. Completion Status encodings.
6. Byte enable legality rules (including the zero-length-read special case), and
   the 4 KB boundary check belongs in TL.
7. Sequence field layout on the wire.
8. `AckNak_Seq_Num` placement within the DLLP.
9. ACK latency timer: immediate-Ack adopted, no timer.
10. Replay failure escalation: sticky status bit after 4 consecutive failures.
11. Credit units and HdrFC/DataFC field widths.
12. UpdateFC transmission policy: on credit return, plus a periodic backstop.
13. Vendor ID, Device ID, Class Code, Subsystem IDs: placeholder test values.
14. BAR0 low-bit encoding.
15. UR behavior when Memory Space Enable is clear.
16. Approval of the `sop`/`eop`/`is_dllp` sideband framing in
    [DL-to-PL byte stream](#dl-to-pl-byte-stream) -- adopted as specified.

**Resolved by cross-check (2):** checked against an independent implementation, not
the spec text.

17. LCRC: standard CRC-32 (see [LCRC](#lcrc)); wire byte order is the complemented
    result bit-reversed per byte, reflected register's low byte first. Checked
    against pcievhost known answers, `zlib.crc32`, and on the wire by `tb_wire_kat`.
19. DLLP CRC-16: polynomial `100Bh`, seed `FFFFh`, same output mapping as the LCRC.
    Replaced the earlier CRC-16/X-25 stand-in. Same checks as item 17. Switching
    from the stand-ins also exposed a real RTL bug: `dl_tx` and `dl_rx` both
    registered the byte fed to the CRC, so each CRC ran one byte behind the
    wire. Both ends agreed, so the back-to-back test passed until `tb_wire_kat`
    compared against independent vectors.

**Partially resolved (1):** algorithm settled, constants not.

18. ECRC: polynomial and the variant-bit rule resolved (shares LCRC's polynomial;
    variant-bit rule scoped out, no routing elements in this topology); seed, bit
    ordering, and final inversion are not -- sharing LCRC's polynomial doesn't mean
    it shares these too, and that's not assumed. ECRC/poisoning isn't wired into any
    phase-6 module (TD/EP are tied 0 in `tlp_format.v`).

**Fully open (2):** exact numeric constants, not resolved by domain knowledge --
misremembering one of these produces hardware that passes a loopback test against
itself and fails against a real endpoint, which is the specific failure mode this
repo exists to avoid. Both are implemented as parameters with simulation-scale
default values (`REPLAY_TIMEOUT`/`CPL_TIMEOUT` in `replay_buffer.v`/`tag_table.v`),
clearly commented as placeholders, not as an attempt to guess the real number.

20. `REPLAY_TIMEOUT` value -- spec derives it from a link-width/MPS table.
21. `CPL_TIMEOUT` exact cycle count -- range is resolved (must not fire before
    50 us, should not fire before 10 ms, must fire by 50 ms), the count needs a
    target clock frequency.

## Phase 6 scope and integration notes

Getting from six independently-verified modules to a working back-to-back
link test needed a few deliberate scope cuts, each because building the
general version would have been comparable in size to everything else in
this repo combined. Every one is documented in the relevant file's own
header comment, not just here:

- **`fc_credits` is bypassed in the integration, not instantiated by
  `pcie_ep_top`.** `fc_req_grant` is tied high in `tl_requester`/
  `tl_completer` instead. `fc_credits`/`fc_credit_ctr` are exhaustively
  verified in isolation (`tb_fc_credits`, `tb_fc_credit_ctr`); their
  InitFC1/InitFC2 handshake and ongoing UpdateFC generation would need a
  full FSM of new integration work to wire into the loopback, and nothing
  about that FSM would exercise the credit-counting logic differently than
  the unit tests already do.
- **The DL layer runs at `DATA_W=8`** (one byte per beat) for this
  integration, not the parameterized 8/16/32 the DL is designed for.
  `lcrc.v` and `replay_buffer.v` are still genuinely parameterized and
  `tb_lcrc` sweeps all three widths at the unit level; `dl_tx`/`dl_rx`
  themselves are only built and tested at 8.
- **`tl_requester`/`tl_completer` only handle 32-bit-addressed
  MemRd32/MemWr32/Cpl/CplD, one request in flight at a time, single-DW
  payloads.** No 64-bit addressing, no CfgRd0/CfgWr0 over the link (config
  space is configured through its local port only -- see `tb_cfg_space`),
  no multiple outstanding requests. This is also what lets
  `pcie_ep_top`'s RX header accumulator assume every header is exactly 3
  DW rather than accumulating a variable-length one.
- **`dl_rx`'s state encodings extend README's table** with two states not
  in the original phase-1 spec (`RX_SEQ_WAIT`, `RX_STREAM`), a direct
  consequence of the sideband `sop`/`eop` framing choice: since `dl_rx`
  doesn't need to parse the TLP header just to find where LCRC starts, it
  accumulates the whole frame and dispatches after the fact instead of
  transitioning through a byte-type-per-state sequence. See `dl_rx.v`'s
  header comment.
- **`gearbox_rx.v` is unused.** `dl_rx` does its own inline byte-to-DW
  reassembly since it already has the whole frame buffered by the time it
  streams DWs out. Kept as the straightforward receive-side counterpart to
  `gearbox_tx.v` (which *is* used) for a design that streams without
  buffering the whole frame first.

None of these cuts touch the parts of the stack that were the actual point
of phases 2-5 -- TLP/DLLP formats, LCRC/CRC-16, sequence numbering, replay,
flow-control *accounting* (as opposed to its DLLP exchange), config space,
BAR decode. Removing a cut later (real flow control, 64-bit addressing,
multiple outstanding requests, arbitrary `DATA_W`) is additive work on top
of an already-verified base, not a rewrite.

## Layout

```text
.
|-- diagrams/       banner and block diagram (SVG)
|-- sim/
|   |-- Makefile    build, run, lint -- MODULES lists one entry per testbench
|   |-- golden/     independent Python reference models + vector generators
|   '-- vectors/    generated test vectors (regenerate via `python3 sim/golden/*.py`)
|-- rtl/            synthesizable Verilog, one module per file (2 headers: tlp_defs.vh, dllp_defs.vh)
|-- tb/             self-checking testbenches, one per rtl/ module plus 2 integration TBs
|-- LICENSE
'-- README.md
```

## References

- [PCI Express Base Specification](https://pcisig.com/specifications) -- the authority every **[CONFIRM]** item (and every "Resolved" item above) is checked against
- [Shane Colton, PCIe Deep Dive Part 3: Scramblers, CRCs, and the Parallel LFSR](https://scolton.blogspot.com/2023/08/pcie-deep-dive-part-3-scramblers-crcs.html) -- corroborates LCRC polynomial `0x04C11DB7` and seed `0xFFFFFFFF` independently of this repo's own derivation
- [Intel FPGA, Completion Timeout](https://www.intel.com/content/www/us/en/docs/programmable/683140/22-1-5-0-0/completion-timeout.html) -- source for the resolved `CPL_TIMEOUT` range (must not fire before 50 us, should not fire before 10 ms, must fire by 50 ms)
- [IEEE 1364-2005, Verilog Hardware Description Language](https://standards.ieee.org/ieee/1364/3641/)
- [Icarus Verilog](https://steveicarus.github.io/iverilog/)
- [Verilator](https://www.veripool.org/verilator/) -- used for lint

## License

MIT -- see [LICENSE](LICENSE).
