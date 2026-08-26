`timescale 1ns/1ps
`include "dllp_defs.vh"

// Parses 4 DLLP payload bytes into kind + fields. Combinational. Mirrors
// dllp_format.v; CRC-16 checking is the caller's job (crc16.v), not this
// module's, matching how tlp_parse keeps LCRC checking external.
module dllp_parse (
    input  wire [7:0] byte0,
    input  wire [7:0] byte1,
    input  wire [7:0] byte2,
    input  wire [7:0] byte3,
    output reg  [3:0]  kind,
    output reg         malformed,
    output reg  [11:0] ack_nak_seq,
    output reg  [7:0]  hdr_fc,
    output reg  [11:0] data_fc
);

  always @* begin
    kind = 4'd0;
    malformed = 1'b0;
    ack_nak_seq = {byte1[3:0], byte2};
    hdr_fc = byte1;
    data_fc = {byte2[3:0], byte3};

    case (byte0)
      `DLLP_TYPE_ACK:          kind = `DLLP_ACK;
      `DLLP_TYPE_NAK:          kind = `DLLP_NAK;
      `DLLP_TYPE_INITFC1_P:    kind = `DLLP_INITFC1_P;
      `DLLP_TYPE_INITFC1_NP:   kind = `DLLP_INITFC1_NP;
      `DLLP_TYPE_INITFC1_CPL:  kind = `DLLP_INITFC1_CPL;
      `DLLP_TYPE_INITFC2_P:    kind = `DLLP_INITFC2_P;
      `DLLP_TYPE_INITFC2_NP:   kind = `DLLP_INITFC2_NP;
      `DLLP_TYPE_INITFC2_CPL:  kind = `DLLP_INITFC2_CPL;
      `DLLP_TYPE_UPDATEFC_P:   kind = `DLLP_UPDATEFC_P;
      `DLLP_TYPE_UPDATEFC_NP:  kind = `DLLP_UPDATEFC_NP;
      `DLLP_TYPE_UPDATEFC_CPL: kind = `DLLP_UPDATEFC_CPL;
      default: malformed = 1'b1;
    endcase
  end

endmodule
