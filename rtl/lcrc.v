`timescale 1ns/1ps

// Running CRC-32 update, one DATA_W-wide beat per call. Combinational.
// Algorithm resolved in README.md "LCRC": reflected (LSB-first) processing,
// polynomial 0x04C11DB7 (reflected form 0xEDB88320), matches standard
// Ethernet-FCS/zlib CRC-32 -- cross-checked against Python's zlib.crc32 in
// sim/golden/lcrc_golden.py's self-test, not just recalled.
//
// The caller is responsible for: seeding crc_in to 32'hFFFFFFFF at the start
// of a TLP, chaining crc_out -> crc_in across beats, and complementing the
// final crc_out (^32'hFFFFFFFF) to get the transmitted LCRC value. This
// module does not decide the wire byte order of that 4-byte result -- that
// is still an open item (README "Open items requiring sign-off").
//
// data_in is little-endian within the beat (matches the DL-to-PL byte
// stream convention in README.md "Interfaces"): data_in[7:0] is the earliest
// byte in transmission order, so it is folded into the CRC first.
module lcrc #(
    parameter DATA_W = 32   // 8, 16, or 32 -- must be a multiple of 8
) (
    input  wire [31:0]      crc_in,
    input  wire [DATA_W-1:0] data_in,
    output reg  [31:0]      crc_out
);

  function [31:0] crc32_byte;
    input [31:0] c_in;
    input [7:0]  d_in;
    integer i;
    reg [31:0] c;
    reg [7:0]  d;
    begin
      c = c_in;
      d = d_in;
      for (i = 0; i < 8; i = i + 1) begin
        if ((c[0] ^ d[0]) == 1'b1)
          c = (c >> 1) ^ 32'hEDB88320;
        else
          c = c >> 1;
        d = d >> 1;
      end
      crc32_byte = c;
    end
  endfunction

  integer j;
  reg [31:0] c;

  always @* begin
    c = crc_in;
    for (j = 0; j < DATA_W / 8; j = j + 1) begin
      c = crc32_byte(c, data_in[j*8 +: 8]);
    end
    crc_out = c;
  end

endmodule
