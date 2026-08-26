`timescale 1ns/1ps
`include "tlp_defs.vh"

// Parses TLP header DWs into descriptor fields. Combinational.
// Mirrors tlp_format.v; bit layouts match README.md "TLP formats".
//
// Fields that don't apply to the decoded kind (e.g. first_be/last_be for a
// completion) still get a value -- whatever bits sit at that position -- but
// callers must gate on `kind`/`malformed` rather than trust them.
module tlp_parse (
    input  wire [31:0] dw0,
    input  wire [31:0] dw1,
    input  wire [31:0] dw2,
    input  wire [31:0] dw3,
    output reg  [2:0]  kind,
    output reg  [63:0] addr,
    output reg  [15:0] requester_id,
    output reg  [7:0]  tag,
    output reg  [9:0]  len_dw,
    output reg  [3:0]  first_be,
    output reg  [3:0]  last_be,
    output reg  [7:0]  cfg_bus,
    output reg  [4:0]  cfg_dev,
    output reg  [2:0]  cfg_func,
    output reg  [3:0]  cfg_ext_reg,
    output reg  [5:0]  cfg_reg,
    output reg  [15:0] cpl_completer_id,
    output reg  [2:0]  cpl_status,
    output reg         cpl_bcm,
    output reg  [11:0] cpl_byte_count,
    output reg  [15:0] cpl_requester_id,
    output reg  [6:0]  cpl_lower_addr,
    output reg  [2:0]  hdr_len_dw,
    output reg         malformed        // Fmt/Type combination not recognized
);

  wire [1:0] fmt = dw0[30:29];
  wire [4:0] typ = dw0[28:24];

  always @* begin
    addr = 64'h0;
    requester_id = 16'h0;
    tag = 8'h0;
    len_dw = {dw0[9:8], dw0[7:0]};
    first_be = dw1[3:0];
    last_be = dw1[7:4];
    cfg_bus = dw2[31:24];
    cfg_dev = dw2[23:19];
    cfg_func = dw2[18:16];
    cfg_ext_reg = dw2[11:8];
    cfg_reg = dw2[7:2];
    cpl_completer_id = dw1[31:16];
    cpl_status = dw1[15:13];
    cpl_bcm = dw1[12];
    cpl_byte_count = dw1[11:0];
    cpl_requester_id = dw2[31:16];
    cpl_lower_addr = dw2[6:0];
    kind = 3'b000;
    hdr_len_dw = 3'd3;
    malformed = 1'b0;

    if (typ == 5'b00000) begin
      requester_id = dw1[31:16];
      tag = dw1[15:8];
      case (fmt)
        2'b00: begin kind = `TLP_MEMRD32; hdr_len_dw = 3'd3; addr = {32'h0, dw2[31:2], 2'b00}; end
        2'b01: begin kind = `TLP_MEMRD64; hdr_len_dw = 3'd4; addr = {dw2, dw3[31:2], 2'b00}; end
        2'b10: begin kind = `TLP_MEMWR32; hdr_len_dw = 3'd3; addr = {32'h0, dw2[31:2], 2'b00}; end
        2'b11: begin kind = `TLP_MEMWR64; hdr_len_dw = 3'd4; addr = {dw2, dw3[31:2], 2'b00}; end
      endcase
    end else if (typ == 5'b00100) begin
      requester_id = dw1[31:16];
      tag = dw1[15:8];
      hdr_len_dw = 3'd3;
      case (fmt)
        2'b00: kind = `TLP_CFGRD0;
        2'b10: kind = `TLP_CFGWR0;
        default: malformed = 1'b1;
      endcase
    end else if (typ == 5'b01010) begin
      tag = dw2[15:8];
      hdr_len_dw = 3'd3;
      case (fmt)
        2'b00: kind = `TLP_CPL;
        2'b10: kind = `TLP_CPLD;
        default: malformed = 1'b1;
      endcase
    end else begin
      malformed = 1'b1;
    end
  end

endmodule
