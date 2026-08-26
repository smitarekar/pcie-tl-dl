`timescale 1ns/1ps
`include "tlp_defs.vh"

// Packs a TL descriptor into TLP header DWs. Combinational.
// Bit layouts match README.md "TLP formats" exactly (DW0 common header,
// memory/config request DW1-DW3, completion DW1-DW2).
//
// TC/TD/EP/Attr are tied to 0 in DW0: this repo is VC0-only (TC), and no
// producer drives poison or the ECRC digest bit yet (TD/EP/Attr get wired
// up when ECRC lands in a later phase).
module tlp_format (
    input  wire [2:0]  kind,             // see tlp_defs.vh
    input  wire [63:0] addr,             // memory request address
    input  wire [15:0] requester_id,
    input  wire [7:0]  tag,
    input  wire [9:0]  len_dw,           // 0 encodes 1024 DW
    input  wire [3:0]  first_be,
    input  wire [3:0]  last_be,
    input  wire [7:0]  cfg_bus,
    input  wire [4:0]  cfg_dev,
    input  wire [2:0]  cfg_func,
    input  wire [3:0]  cfg_ext_reg,
    input  wire [5:0]  cfg_reg,
    input  wire [15:0] cpl_completer_id,
    input  wire [2:0]  cpl_status,
    input  wire        cpl_bcm,
    input  wire [11:0] cpl_byte_count,
    input  wire [15:0] cpl_requester_id,
    input  wire [6:0]  cpl_lower_addr,
    output reg  [31:0] dw0,
    output reg  [31:0] dw1,
    output reg  [31:0] dw2,
    output reg  [31:0] dw3,
    output reg  [2:0]  hdr_len_dw,       // 3 or 4
    output reg         err              // illegal byte-enable combination
);

  reg [1:0] fmt;
  reg [4:0] typ;
  reg       is_4dw;
  reg       is_mem_req;
  reg       is_cfg_req;
  reg       is_cpl;

  always @* begin
    fmt = 2'b00;
    typ = 5'b00000;
    is_4dw = 1'b0;
    is_mem_req = 1'b0;
    is_cfg_req = 1'b0;
    is_cpl = 1'b0;

    case (kind)
      `TLP_MEMRD32: begin fmt = 2'b00; typ = 5'b00000; is_4dw = 1'b0; is_mem_req = 1'b1; end
      `TLP_MEMRD64: begin fmt = 2'b01; typ = 5'b00000; is_4dw = 1'b1; is_mem_req = 1'b1; end
      `TLP_MEMWR32: begin fmt = 2'b10; typ = 5'b00000; is_4dw = 1'b0; is_mem_req = 1'b1; end
      `TLP_MEMWR64: begin fmt = 2'b11; typ = 5'b00000; is_4dw = 1'b1; is_mem_req = 1'b1; end
      `TLP_CFGRD0:  begin fmt = 2'b00; typ = 5'b00100; is_4dw = 1'b0; is_cfg_req = 1'b1; end
      `TLP_CFGWR0:  begin fmt = 2'b10; typ = 5'b00100; is_4dw = 1'b0; is_cfg_req = 1'b1; end
      `TLP_CPL:     begin fmt = 2'b00; typ = 5'b01010; is_4dw = 1'b0; is_cpl = 1'b1; end
      `TLP_CPLD:    begin fmt = 2'b10; typ = 5'b01010; is_4dw = 1'b0; is_cpl = 1'b1; end
      default: ;
    endcase

    hdr_len_dw = is_4dw ? 3'd4 : 3'd3;

    dw0 = {1'b0, fmt, typ, 1'b0, 3'b000, 4'b0000, 1'b0, 1'b0, 2'b00, 2'b00,
           len_dw[9:8], len_dw[7:0]};

    dw1 = 32'h0;
    dw2 = 32'h0;
    dw3 = 32'h0;
    err = 1'b0;

    if (is_mem_req) begin
      dw1 = {requester_id, tag, last_be, first_be};
      if (is_4dw) begin
        dw2 = addr[63:32];
        dw3 = {addr[31:2], 2'b00};
      end else begin
        dw2 = {addr[31:2], 2'b00};
      end
      // Byte-enable legality, resolved in README "Memory request, DW1 and beyond".
      if (len_dw == 10'd1) begin
        if (last_be != 4'b0000) err = 1'b1;
        // First DW BE may be 0000 here (zero-length-read) or non-zero; both legal.
      end else begin
        if (first_be == 4'b0000) err = 1'b1;
        if (last_be == 4'b0000) err = 1'b1;
      end
    end else if (is_cfg_req) begin
      dw1 = {requester_id, tag, last_be, first_be};
      dw2 = {cfg_bus, cfg_dev, cfg_func, 4'b0000, cfg_ext_reg, cfg_reg, 2'b00};
      if (last_be != 4'b0000) err = 1'b1;  // resolved: fixed 0000 for config requests
    end else if (is_cpl) begin
      dw1 = {cpl_completer_id, cpl_status, cpl_bcm, cpl_byte_count};
      dw2 = {cpl_requester_id, tag, 1'b0, cpl_lower_addr};
    end
  end

endmodule
