`timescale 1ns/1ps
`include "dllp_defs.vh"

// Packs a DLLP kind + payload fields into 4 payload bytes. Combinational;
// the trailing CRC-16 (over these 4 bytes) is computed by the caller with
// crc16.v, not by this module, so it composes the same way tlp_format keeps
// LCRC out of its own job.
//
// AckNak_Seq_Num placement (byte1 = 4 reserved + seq[11:8], byte2 = seq[7:0])
// mirrors README's resolved TLP sequence-field pattern. The HdrFC/DataFC
// sub-byte placement for InitFC/UpdateFC payloads (byte1 = HdrFC[7:0],
// byte2[7:4] reserved, byte2[3:0] = DataFC[11:8], byte3 = DataFC[7:0]) is a
// design choice for this repo's own framing, not a value resolved against
// the real PCI Express Base Specification -- see crc16.v's note on the same
// kind of necessary-but-unverified choice.
module dllp_format (
    input  wire [3:0]  kind,
    input  wire [11:0] ack_nak_seq,
    input  wire [7:0]  hdr_fc,
    input  wire [11:0] data_fc,
    output reg  [7:0]  byte0,
    output reg  [7:0]  byte1,
    output reg  [7:0]  byte2,
    output reg  [7:0]  byte3
);

  always @* begin
    byte0 = 8'h00;
    byte1 = 8'h00;
    byte2 = 8'h00;
    byte3 = 8'h00;

    case (kind)
      `DLLP_ACK: begin
        byte0 = `DLLP_TYPE_ACK;
        byte1 = {4'b0000, ack_nak_seq[11:8]};
        byte2 = ack_nak_seq[7:0];
      end
      `DLLP_NAK: begin
        byte0 = `DLLP_TYPE_NAK;
        byte1 = {4'b0000, ack_nak_seq[11:8]};
        byte2 = ack_nak_seq[7:0];
      end
      `DLLP_INITFC1_P:    begin byte0 = `DLLP_TYPE_INITFC1_P;    byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_INITFC1_NP:   begin byte0 = `DLLP_TYPE_INITFC1_NP;   byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_INITFC1_CPL:  begin byte0 = `DLLP_TYPE_INITFC1_CPL;  byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_INITFC2_P:    begin byte0 = `DLLP_TYPE_INITFC2_P;    byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_INITFC2_NP:   begin byte0 = `DLLP_TYPE_INITFC2_NP;   byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_INITFC2_CPL:  begin byte0 = `DLLP_TYPE_INITFC2_CPL;  byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_UPDATEFC_P:   begin byte0 = `DLLP_TYPE_UPDATEFC_P;   byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_UPDATEFC_NP:  begin byte0 = `DLLP_TYPE_UPDATEFC_NP;  byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      `DLLP_UPDATEFC_CPL: begin byte0 = `DLLP_TYPE_UPDATEFC_CPL; byte1 = hdr_fc; byte2 = {4'b0000, data_fc[11:8]}; byte3 = data_fc[7:0]; end
      default: ;
    endcase
  end

endmodule
