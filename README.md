![pcie-tl-dl](diagrams/banner.svg)

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Status: phase 1](https://img.shields.io/badge/status-phase%201%3A%20spec%20only-lightgrey.svg)
![Scope: TL + DL](https://img.shields.io/badge/scope-TL%20%2B%20DL-6f42c1.svg)
![Open items: 21](https://img.shields.io/badge/open%20items-21-d97706.svg)

# pcie-tl-dl

Transaction Layer and Data Link Layer of a PCIe Gen1/Gen2 endpoint, in Verilog. No
Physical Layer: the DL exposes a byte-stream port so a PHY can be attached later.

> **Status: phase 1. Specification and block diagram only. No RTL yet.**
> Nothing below has been implemented. Items marked **[CONFIRM]** are values that are
> not yet certain and are deliberately not encoded. They get resolved before RTL
> starts, not guessed into the design. See
> [Open items requiring sign-off](#open-items-requiring-sign-off) for all 21.

## At a glance

| | |
|---|---|
| Phase | 1 of 6, specification and interfaces |
| RTL | none written |
| Testbenches | none written |
| TLP types specified | 8, across MemRd, MemWr, CfgRd0, CfgWr0, Cpl, CplD |
| DLLP types specified | 9, across Ack, Nak, InitFC1, InitFC2, UpdateFC |
| State machines specified | 4, with explicit binary encodings |
| Error owners assigned | 12, one owner per error, no overlapping recovery |
| Open items blocking RTL | 21, enumerated and unresolved |
| Verification harness | conventions established by a throwaway probe run |

```
$ cd sim && make sim
no modules registered yet (phase 1 is spec + diagrams only)
nothing to simulate
```

That output is the honest state of this repository. `sim/Makefile`'s `MODULES` list
is empty until phase 2 lands.

## Why this is hard, and why there is no RTL yet

PCIe is a specification most people implement from memory of a diagram. That is
where the bugs come from. The bit position of `Fmt` moved between Gen2 and Gen3. The
ECRC polynomial is the same CRC-32 as the LCRC but the seed, bit ordering and final
inversion are not. Certain header bits are treated as 1 when computing the ECRC
because routing elements may legally rewrite them. `REPLAY_TIMEOUT` is derived from
link width and Max Payload Size rather than being a number.

Every one of those is the kind of detail that produces hardware which passes a
loopback test against itself and fails against anyone else's endpoint. The failure
mode of guessing is not a compile error; it is a design that looks finished.

So this repository does the specification first and stops. Everything believed but
unverified is marked **[CONFIRM]** in place and listed in
[Open items requiring sign-off](#open-items-requiring-sign-off). Twenty-one of them.
Writing RTL against those guesses would produce something that simulates, and that
is exactly the problem.

The phase 1 work that *is* done: interface tables, explicit state encodings, a
single owner assigned to every error, and a verification harness whose failure path
was proven to propagate rather than assumed to.

## Scope

In scope:

- TLP format and parse: 3DW and 4DW headers; MemRd, MemWr, CplD,
  CfgRd0, CfgWr0.
- ECRC generate and check (optional TLP digest), LCRC generate and check.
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
| `CPL_TIMEOUT` | see [Completion tracking](#completion-tracking) | -- | **[CONFIRM]** Completion timeout in cycles. |
| `DEVICE_ID` / `VENDOR_ID` | -- | -- | **[CONFIRM]** Pick values, or use a reserved test ID. |

`DATA_W` is a DL-only parameter. The TL is fixed at 32 bits (one DW)
and is compiled once regardless of link width.

## Interfaces

### DL-to-PL byte stream

Real PCIe framing uses 8b/10b control symbols (STP, SDP, END, EDB)
that belong to the PL. Since the PL is out of scope, packet boundaries
are carried as sideband rather than as in-band framing bytes. A future
PHY shim reinserts the control symbols. **[CONFIRM]** this sideband
representation is a design choice, not a spec value -- confirm before RTL.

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

**[CONFIRM]** the exact bit positions in bytes 1 and 2. This is my
understanding of the Gen1/Gen2 layout, and it is exactly the kind of
value not to encode unreviewed.

| Byte | Bits | Field |
|---|---|---|
| 0 | 7 | Reserved |
| 0 | 6:5 | `Fmt[1:0]` **[CONFIRM]** 2 bits for Gen1/Gen2; Gen3+ widened this to 3 bits at `[7:5]` |
| 0 | 4:0 | `Type[4:0]` |
| 1 | 7 | Reserved |
| 1 | 6:4 | `TC[2:0]` Traffic Class |
| 1 | 3:0 | Reserved |
| 2 | 7 | `TD` TLP Digest present |
| 2 | 6 | `EP` Poisoned |
| 2 | 5:4 | `Attr[1:0]` |
| 2 | 3:2 | Reserved |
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

**[CONFIRM]** all Type values above.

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

Alignment rules to enforce in `tlp_format`:

- Addresses are DW-aligned; the low 2 bits are not transmitted.
- First DW BE must be non-zero for any request of Length >= 1. **[CONFIRM]**
- Last DW BE must be zero when Length = 1, and non-zero when Length > 1. **[CONFIRM]**
- A request must not cross a 4 KB boundary. **[CONFIRM]** that this
  belongs in TL rather than being left to the requester.

### Configuration request

DW1 as above, except Last DW BE must be `0000`. **[CONFIRM]**

| DW | Bits | Field |
|---|---|---|
| 2 | 31:24 | Bus Number |
| 2 | 23:19 | Device Number |
| 2 | 18:16 | Function Number |
| 2 | 15:12 | Reserved |
| 2 | 11:8 | Extended Register Number |
| 2 | 7:2 | Register Number |
| 2 | 1:0 | Reserved |

**[CONFIRM]** the Device/Function split. Some revisions treat bits
23:16 as a single 8-bit Device/Function field.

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

Completion Status: `000` SC, `001` UR, `010` CRS, `100` CA. **[CONFIRM]**

Byte Count and Lower Address computation from the original request is
a known source of bugs and gets dedicated directed tests in phase 2.

### ECRC

32-bit digest appended as a trailing DW when `TD`=1, covering the
header and payload.

**[CONFIRM]** all of the following before implementation:

- Polynomial. Believed to be the same CRC-32 as LCRC (`0x04C11DB7`),
  but the seed, bit ordering, and final inversion differ.
- The variant-bit rule: certain header bits that routing elements may
  legally modify are treated as 1 for the ECRC computation. Believed
  to apply to bit 0 of the Type field and to the EP bit, but not to be
  encoded unverified.

## Data Link Layer

### Link framing

A transmitted TLP is: 2-byte sequence field, then the TLP, then 4-byte
LCRC. **[CONFIRM]** the sequence field layout -- current understanding
is 4 reserved bits followed by the 12-bit sequence number, transmitted
most significant byte first.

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
- **[CONFIRM]** seed (believed all ones), final inversion, and bit ordering.

Implemented as one Verilog function consuming `DATA_W` bits per call,
so a single implementation serves all three widths.

### DLLP format

4 bytes of payload plus a 2-byte CRC-16.

| Byte | Content |
|---|---|
| 0 | DLLP type |
| 1-3 | Type-dependent payload |
| 4-5 | CRC-16 |

**[CONFIRM]** every type encoding below and the CRC-16 polynomial
(believed `0x100B`, seed `0xFFFF`).

| DLLP | Type byte |
|---|---|
| Ack | `0x00` |
| Nak | `0x10` |
| InitFC1-P / -NP / -Cpl | `0x40` / `0x50` / `0x60` + VC |
| InitFC2-P / -NP / -Cpl | `0xC0` / `0xD0` / `0xE0` + VC |
| UpdateFC-P / -NP / -Cpl | `0x80` / `0x90` / `0xA0` + VC |

VC0 only, so the low 3 bits are zero throughout.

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
- **[CONFIRM]** the placement of `AckNak_Seq_Num[11:0]` within DLLP bytes 1-3.
- **[CONFIRM]** the ACK latency timer, which bounds how long a
  receiver may withhold an Ack. Simplification available: Ack
  immediately on every good TLP -- correct but less efficient.

### Replay buffer and timer

- Holds up to `REPLAY_DEPTH` unacknowledged TLPs, stored at `DATA_W`
  width so retransmission needs no re-serialization.
- Timer starts when a TLP is transmitted and restarts on each Ack.
- Expiry replays all unacknowledged TLPs in sequence order.
- **[CONFIRM]** the `REPLAY_TIMEOUT` value. The spec derives it from
  link width and MPS -- not to be invented.
- **[CONFIRM]** behavior after repeated replay failure. The spec
  escalates to Link Retraining, which is a PL function and out of
  scope here. Proposal: a `REPLAY_NUM_ROLLOVER` counter that sets a
  sticky error status bit after 4 consecutive failures. Confirm the
  threshold and the action.

## Flow control

Six counters, one pair per type:

| Type | Header credits | Data credits |
|---|---|---|
| Posted (MemWr) | yes | yes |
| Non-Posted (MemRd, CfgRd0, CfgWr0) | yes | yes |
| Completion (CplD) | yes | yes |

Credit units: 1 header credit = 1 header. 1 data credit = 4 DW, or 16
bytes. **[CONFIRM]** both, and the field widths (believed HdrFC is 8
bits and DataFC is 12 bits).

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

UpdateFC DLLPs are emitted when consumed credits are returned.
**[CONFIRM]** the update frequency requirement, if any.

## Configuration space

Type 0 header, 64 bytes. Only the registers below are implemented; the
rest read as zero.

| Offset | Register | Notes |
|---|---|---|
| `0x00` | Vendor ID, Device ID | **[CONFIRM]** values |
| `0x04` | Command, Status | Bus Master, Memory Space enable; error status bits |
| `0x08` | Revision ID, Class Code | **[CONFIRM]** class code |
| `0x0C` | Cache Line Size, Latency, Header Type, BIST | Header Type = `0x00` |
| `0x10` | BAR0 | 32-bit non-prefetchable memory |
| `0x2C` | Subsystem Vendor/Device ID | **[CONFIRM]** |
| `0x3C` | Interrupt Line, Interrupt Pin | |

BAR0 sizing follows the standard write-all-ones-then-read-back
protocol. The writable bits are determined by `BAR0_SIZE`; the low
bits are hardwired to encode memory space, 32-bit, non-prefetchable.
**[CONFIRM]** the exact low-bit encoding of BAR0 (memory vs IO, type,
prefetch).

Memory decode is gated by the Memory Space Enable bit in Command. A
request targeting BAR0 while decode is disabled is completed as UR.
**[CONFIRM]**

## Completion tracking

- `NUM_TAGS`-entry table, indexed directly by tag. No CAM.
- Per entry: valid, request type, expected byte count, accumulated
  byte count, timeout counter.
- Allocation fails cleanly when full; `req_tag_valid` deasserts.
- A completion frees the tag when the accumulated byte count reaches
  the expected count, since a single read may return multiple CplDs.
- Timeout frees the tag, asserts `cpl_error`, and sets a status bit.
  No completion is fabricated.
- **[CONFIRM]** `CPL_TIMEOUT`. The spec gives a permitted range rather
  than a single value.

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
| Repeated replay failure | `replay_buffer` | Sticky status bit. **[CONFIRM]** |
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

Requires Icarus Verilog for simulation and Verilator for lint. Phase 1
is spec and diagrams only, so both currently report there's nothing to
build yet:

```
$ cd sim && make sim
no modules registered yet (phase 1 is spec + diagrams only)
nothing to simulate
```

`sim/Makefile`'s `MODULES` list is empty until phase 2 lands; each
phase appends the modules it implements. Every module gets `rtl/<m>.v`
+ `tb/tb_<m>.v`, built and run by `make sim`.

## Verification approach (planned)

Established by a throwaway probe run against the harness in phase 1,
so phase 2 doesn't repeat these mistakes:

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

## Phases

1. Spec, block diagram, interface tables -- **this repo, right now**
2. TLP pack and unpack with directed tests
3. LCRC, sequence numbering, replay buffer
4. Flow control credits
5. Config space and BAR decode
6. Top-level integration and two-endpoint loopback

## Open items requiring sign-off

Nothing in this list has been guessed into the design. RTL does not
start until these are resolved.

1. Fmt field width for Gen1/Gen2: 2 bits or 3.
2. Exact bit positions in DW0 bytes 1 and 2.
3. All Fmt/Type encodings ([Fmt / Type encoding](#fmt--type-encoding)).
4. Config request Device/Function field split.
5. Completion Status encodings.
6. Byte enable legality rules, and whether the 4 KB boundary check
   belongs in TL.
7. ECRC polynomial, seed, inversion, and the variant-bit rule.
8. LCRC seed, inversion, and bit ordering.
9. Sequence field layout on the wire.
10. All DLLP type byte encodings and the CRC-16 polynomial.
11. `AckNak_Seq_Num` placement within the DLLP.
12. ACK latency timer, or approval to Ack immediately on every good TLP.
13. `REPLAY_TIMEOUT` value.
14. Replay failure escalation threshold and action.
15. Credit units and HdrFC/DataFC field widths.
16. UpdateFC transmission frequency requirement.
17. Vendor ID, Device ID, Class Code, Subsystem IDs.
18. BAR0 low-bit encoding.
19. UR behavior when Memory Space Enable is clear.
20. `CPL_TIMEOUT` value.
21. Approval of the `sop`/`eop`/`is_dllp` sideband framing in
    [DL-to-PL byte stream](#dl-to-pl-byte-stream), which is a design
    choice rather than a spec value.

## Layout

```text
.
|-- diagrams/   banner, block diagram, and their generators
|-- sim/        Makefile: build, run, lint. MODULES empty until phase 2
|-- rtl/        synthesizable Verilog, one module per file. Not created yet
|-- tb/         self-checking testbenches, one per module. Not created yet
|-- LICENSE
'-- README.md
```

## References

- [PCI Express Base Specification](https://pcisig.com/specifications) -- the authority every **[CONFIRM]** item resolves against
- [IEEE 1364-2005, Verilog Hardware Description Language](https://standards.ieee.org/ieee/1364/3641/)
- [Icarus Verilog](https://steveicarus.github.io/iverilog/)
- [Verilator](https://www.veripool.org/verilator/) -- used for lint

## License

MIT -- see [LICENSE](LICENSE).
