`timescale 1ns/1ps

// Running CRC-16 update for DLLPs, one byte per call. Combinational.
//
// PCIe DLLP CRC-16: polynomial 100Bh, seed FFFFh, data bits taken LSB
// first, result complemented and each byte bit-reversed on the wire. This
// module keeps the register in reflected form, so the polynomial appears
// as D008h (100Bh bit-reversed) and the caller only complements the final
// value; the wire then carries crc[7:0] as DLLP byte 4 and crc[15:8] as
// byte 5 (see dl_tx.v / dl_rx.v).
//
// Replaces the earlier CRC-16/X-25 placeholder. Checked two independent
// ways in sim/golden/pcie_crc_ref.py: a spec-style (non-reflected,
// MSB-first register) implementation, and known-answer DLLPs produced by
// the open-source pcievhost PCIe model (wyvernSemi). Not yet checked
// against a commercial endpoint or analyzer capture.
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
        c = (c >> 1) ^ 16'hD008;
      else
        c = c >> 1;
      d = d >> 1;
    end
    crc_out = c;
  end

endmodule
