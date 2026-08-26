`timescale 1ns/1ps

// Running CRC-16 update for DLLPs, one byte per call. Combinational.
//
// README lists the real DLLP CRC-16 polynomial as still open ("Open items
// requiring sign-off" #3): recollection of 0x100B wasn't confident enough to
// commit to real silicon. Phase 6 needs a concrete, working algorithm to
// build a byte stream at all, so this uses CRC-16/X-25 instead: polynomial
// 0x1021 (reflected form 0x8408), seed 0xFFFF, final XOR 0xFFFF -- a named,
// independently-documented standard (verified against its published check
// value, CRC16("123456789") = 0x906E, in sim/golden/dllp_golden.py's
// self-test) rather than a recalled, unverified PCIe constant.
//
// This makes the DLLP CRC self-consistent for this repo's own loopback --
// TX and RX both use the same known-correct algorithm -- but it is NOT the
// real PCIe DLLP CRC-16. Swap this module out once the real polynomial is
// confirmed against the PCI Express Base Specification text.
module crc16 (
    input  wire [15:0] crc_in,
    input  wire [7:0]  data_in,
    output reg  [15:0] crc_out
);

  integer i;
  reg [15:0] c;
  reg [7:0]  d;

  always @* begin
    c = crc_in;
    d = data_in;
    for (i = 0; i < 8; i = i + 1) begin
      if ((c[0] ^ d[0]) == 1'b1)
        c = (c >> 1) ^ 16'h8408;
      else
        c = c >> 1;
      d = d >> 1;
    end
    crc_out = c;
  end

endmodule
