`timescale 1ns/1ps
`include "tlp_defs.vh"

// Completer-side Transaction Layer: services one inbound MemRd32/MemWr32
// request at a time against a small backing memory (this phase-6
// integration's stand-in for the "BAR0 memory port" README describes;
// bar_decode + cfg_space's mem_space_en/bar0_base gate access exactly as
// the real completer would). Same 32-bit/single-DW scope as tl_requester.
//
// A miss (bar_decode doesn't hit, or Memory Space Enable is clear) is
// completed as UR, per README's error table -- never silently dropped.
module tl_completer #(
    parameter MEM_WORDS = 256
) (
    input  wire clk,
    input  wire rst_n,

    // Inbound request, already decoded by pcie_ep_top's shared tlp_parse.
    input  wire        rx_req_valid,     // pulses once per decoded request header
    input  wire [2:0]  rx_req_kind,      // TLP_MEMRD32 or TLP_MEMWR32
    input  wire [31:0] rx_req_addr,
    input  wire [7:0]  rx_req_tag,
    input  wire [15:0] rx_req_requester_id,
    input  wire        rx_req_wdata_valid,  // pulses when the write-payload DW arrives
    input  wire [31:0] rx_req_wdata,

    input  wire        mem_space_en,
    input  wire [31:0] bar0_base,

    // Shared with tl_requester via pcie_ep_top's arbiter.
    output reg          tx_req_valid,
    output wire [31:0]  tx_req_dw,
    output reg          tx_req_last,
    input  wire         tx_req_ready,

    input  wire [11:0]  next_transmit_seq,
    output reg           consumed_seq,

    output reg          fc_req_valid,
    output wire [1:0]   fc_req_type,
    output wire [11:0]  fc_req_data_need,
    input  wire         fc_req_grant
);

  localparam BAR0_SIZE = 32'h0010_0000;

  reg [31:0] mem [0:MEM_WORDS-1];

  reg [2:0]  req_kind_r;
  reg [31:0] req_addr_r;
  reg [7:0]  req_tag_r;
  reg [15:0] req_requester_id_r;
  reg [31:0] rdata_r;
  reg        ur_r;

  wire bar_hit;
  wire [31:0] bar_offset;
  bar_decode #(.BAR0_SIZE(BAR0_SIZE)) u_bar_decode (
      .mem_space_en(mem_space_en), .bar0_base(bar0_base), .addr(req_addr_r),
      .hit(bar_hit), .offset(bar_offset)
  );

  wire [2:0] cpl_kind = ur_r ? `TLP_CPL : `TLP_CPLD;
  wire [31:0] fmt_dw0, fmt_dw1, fmt_dw2, fmt_dw3;
  wire [2:0] fmt_hdr_len;
  wire fmt_err;

  // tlp_format's `tag` input doubles as the completion Tag field (dw2[15:8]
  // for Cpl/CplD) -- this must be the requester's tag from the request
  // being completed, not this endpoint's own tag namespace.
  tlp_format u_fmt (
      .kind(cpl_kind), .addr(64'h0), .requester_id(16'h0), .tag(req_tag_r),
      .len_dw(10'd0), .first_be(4'h0), .last_be(4'h0),
      .cfg_bus(8'h0), .cfg_dev(5'h0), .cfg_func(3'h0), .cfg_ext_reg(4'h0), .cfg_reg(6'h0),
      .cpl_completer_id(16'hBEEF), .cpl_status(ur_r ? 3'b001 : 3'b000), .cpl_bcm(1'b0),
      .cpl_byte_count(ur_r ? 12'h0 : 12'h4),
      .cpl_requester_id(req_requester_id_r), .cpl_lower_addr(bar_offset[6:0]),
      .dw0(fmt_dw0), .dw1(fmt_dw1), .dw2(fmt_dw2), .dw3(fmt_dw3),
      .hdr_len_dw(fmt_hdr_len), .err(fmt_err)
  );

  localparam S_IDLE = 2'd0, S_WRITE = 2'd1, S_FC = 2'd2, S_CPL = 2'd3;
  reg [1:0] state;
  reg [1:0] cpl_beat;

  assign fc_req_type = 2'd2;  // Completion
  assign fc_req_data_need = ur_r ? 12'd0 : 12'd1;

  assign tx_req_dw = (cpl_beat == 2'd0) ? fmt_dw0 :
                      (cpl_beat == 2'd1) ? fmt_dw1 :
                      (cpl_beat == 2'd2) ? fmt_dw2 : rdata_r;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= S_IDLE;
      tx_req_valid <= 1'b0;
      tx_req_last <= 1'b0;
      consumed_seq <= 1'b0;
      fc_req_valid <= 1'b0;
      cpl_beat <= 2'd0;
    end else begin
      tx_req_valid <= 1'b0;
      tx_req_last <= 1'b0;
      consumed_seq <= 1'b0;
      fc_req_valid <= 1'b0;

      case (state)
        S_IDLE: begin
          if (rx_req_valid) begin
            req_kind_r <= rx_req_kind;
            req_addr_r <= rx_req_addr;
            req_tag_r <= rx_req_tag;
            req_requester_id_r <= rx_req_requester_id;
            if (rx_req_kind == `TLP_MEMWR32) begin
              state <= S_WRITE;
            end else begin
              state <= S_FC;
            end
          end
        end

        S_WRITE: begin
          if (rx_req_wdata_valid) begin
            if (bar_hit) begin
              mem[bar_offset[$clog2(MEM_WORDS)+1:2]] <= rx_req_wdata;
            end
            // A miss on a posted write is silently dropped per PCIe
            // semantics (posted writes get no completion either way) --
            // not this repo's scope to also raise an error status for it.
            state <= S_IDLE;
          end
        end

        S_FC: begin
          ur_r <= !bar_hit;
          rdata_r <= mem[bar_offset[$clog2(MEM_WORDS)+1:2]];
          fc_req_valid <= 1'b1;
          if (fc_req_grant) begin
            state <= S_CPL;
            cpl_beat <= 2'd0;
          end
        end

        S_CPL: begin
          tx_req_valid <= 1'b1;
          tx_req_last <= ur_r ? (cpl_beat == 2'd2) : (cpl_beat == 2'd3);
          if (tx_req_ready) begin
            if ((ur_r && cpl_beat == 2'd2) || (!ur_r && cpl_beat == 2'd3)) begin
              consumed_seq <= 1'b1;
              state <= S_IDLE;
            end
            cpl_beat <= cpl_beat + 2'd1;
          end
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
