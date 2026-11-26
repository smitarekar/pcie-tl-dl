`timescale 1ns/1ps
`include "tlp_defs.vh"

// Requester-side Transaction Layer: issues a single outstanding MemRd32 or
// MemWr32 at a time and reports the completion. Phase-6 integration scope
// (README Phases: "6. Top-level integration and back-to-back link test"):
// 32-bit addressing and single-DW payloads only, one request in flight --
// enough to prove the full stack works end to end, not a general TL.
//
// Owns its own tlp_format instance (cheap, combinational) but not dl_tx's
// TL-side port directly: pcie_ep_top arbitrates that between this module
// and tl_completer, since both share one dl_tx.
module tl_requester #(
    parameter TAG_BITS = 3
) (
    input  wire clk,
    input  wire rst_n,

    input  wire        cmd_valid,
    input  wire        cmd_is_write,
    input  wire [31:0] cmd_addr,
    input  wire [31:0] cmd_wdata,   // valid when cmd_is_write
    output wire         cmd_ready,

    output reg          cpl_valid,   // pulses once when the outstanding request completes
    output reg  [31:0]  cpl_data,    // valid for reads
    output reg          cpl_error,   // UR/CA/timeout

    // Shared with tl_completer via pcie_ep_top's arbiter.
    output reg          tx_req_valid,
    output wire [31:0]  tx_req_dw,
    output reg          tx_req_last,
    input  wire         tx_req_ready,

    // Shared sequence counter (owned by pcie_ep_top, one per link).
    input  wire [11:0]  next_transmit_seq,
    output reg          consumed_seq,   // pulses once per TLP sent, to advance the shared counter

    // fc_credits gating.
    output reg          fc_req_valid,
    output wire [1:0]   fc_req_type,
    output wire [11:0]  fc_req_data_need,
    input  wire         fc_req_grant,

    // tag_table.
    output reg          tag_alloc_valid,
    output wire [11:0]  tag_alloc_expected_bytes,
    input  wire [TAG_BITS-1:0] tag_alloc_tag,
    input  wire         tag_alloc_tag_valid,
    input  wire         tag_free_pulse,
    input  wire [TAG_BITS-1:0] tag_free_tag,
    input  wire         tag_free_is_timeout,
    // Forwarded to tag_table's own cpl_valid port: a real completion must
    // tell the table to retire the tag (accumulate bytes / free), same as
    // tag_free_pulse above reports timeout retirement back to this module.
    output reg          tag_cpl_valid,
    output wire [TAG_BITS-1:0] tag_cpl_tag,
    output wire [11:0]  tag_cpl_byte_count,

    // Completions, already decoded by pcie_ep_top's shared tlp_parse.
    input  wire         rx_cpl_valid,
    input  wire [7:0]   rx_cpl_tag,
    input  wire [2:0]   rx_cpl_status,
    input  wire [31:0]  rx_cpl_data      // valid for CplD; ignored for Cpl
);

  localparam S_IDLE = 3'd0, S_ALLOC = 3'd1, S_FC = 3'd2, S_HDR = 3'd3,
             S_PAYLOAD = 3'd4, S_WAIT_CPL = 3'd5;
  reg [2:0] state;

  reg is_write_r;
  reg [31:0] addr_r, wdata_r;
  reg [11:0] my_seq;
  reg [TAG_BITS-1:0] my_tag;

  assign cmd_ready = (state == S_IDLE);
  assign fc_req_type = is_write_r ? 2'd0 : 2'd1;   // Posted (write) / Non-Posted (read)
  assign fc_req_data_need = is_write_r ? 12'd1 : 12'd0;  // 1 data credit (4B write payload) or none
  assign tag_alloc_expected_bytes = 12'd4;  // single-DW completion expected
  assign tag_cpl_tag = my_tag;
  assign tag_cpl_byte_count = 12'd4;

  wire [2:0] fmt_kind = is_write_r ? `TLP_MEMWR32 : `TLP_MEMRD32;
  wire [31:0] fmt_dw0, fmt_dw1, fmt_dw2, fmt_dw3;
  wire [2:0] fmt_hdr_len;
  wire fmt_err;

  tlp_format u_fmt (
      .kind(fmt_kind), .addr({32'h0, addr_r}), .requester_id(16'hCAFE), .tag({{(8-TAG_BITS){1'b0}}, my_tag}),
      .len_dw(10'd1), .first_be(4'hF), .last_be(4'h0),
      .cfg_bus(8'h0), .cfg_dev(5'h0), .cfg_func(3'h0), .cfg_ext_reg(4'h0), .cfg_reg(6'h0),
      .cpl_completer_id(16'h0), .cpl_status(3'h0), .cpl_bcm(1'b0), .cpl_byte_count(12'h0),
      .cpl_requester_id(16'h0), .cpl_lower_addr(7'h0),
      .dw0(fmt_dw0), .dw1(fmt_dw1), .dw2(fmt_dw2), .dw3(fmt_dw3),
      .hdr_len_dw(fmt_hdr_len), .err(fmt_err)
  );

  reg [1:0] hdr_beat;
  reg payload_sent;

  assign tx_req_dw = (hdr_beat == 2'd0) ? fmt_dw0 :
                      (hdr_beat == 2'd1) ? fmt_dw1 :
                      (hdr_beat == 2'd2) ? fmt_dw2 : wdata_r;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= S_IDLE;
      cpl_valid <= 1'b0;
      cpl_error <= 1'b0;
      tx_req_valid <= 1'b0;
      tx_req_last <= 1'b0;
      consumed_seq <= 1'b0;
      fc_req_valid <= 1'b0;
      tag_alloc_valid <= 1'b0;
      tag_cpl_valid <= 1'b0;
      hdr_beat <= 2'd0;
    end else begin
      cpl_valid <= 1'b0;
      consumed_seq <= 1'b0;
      fc_req_valid <= 1'b0;
      tag_alloc_valid <= 1'b0;
      tag_cpl_valid <= 1'b0;
      tx_req_valid <= 1'b0;
      tx_req_last <= 1'b0;

      case (state)
        S_IDLE: begin
          if (cmd_valid) begin
            is_write_r <= cmd_is_write;
            addr_r <= cmd_addr;
            wdata_r <= cmd_wdata;
            my_seq <= next_transmit_seq;
            state <= cmd_is_write ? S_FC : S_ALLOC;
          end
        end

        S_ALLOC: begin
          tag_alloc_valid <= 1'b1;
          if (tag_alloc_tag_valid) begin
            my_tag <= tag_alloc_tag;
            state <= S_FC;
          end
        end

        S_FC: begin
          fc_req_valid <= 1'b1;
          if (fc_req_grant) begin
            state <= S_HDR;
            hdr_beat <= 2'd0;
          end
        end

        S_HDR: begin
          tx_req_valid <= 1'b1;
          tx_req_last <= (!is_write_r) && (hdr_beat == 2'd2);
          if (tx_req_ready) begin
            if (hdr_beat == 2'd2) begin
              if (is_write_r) begin
                state <= S_PAYLOAD;
              end else begin
                consumed_seq <= 1'b1;
                state <= S_WAIT_CPL;
              end
            end
            hdr_beat <= hdr_beat + 2'd1;
          end
        end

        S_PAYLOAD: begin
          tx_req_valid <= 1'b1;
          tx_req_last <= 1'b1;
          if (tx_req_ready) begin
            consumed_seq <= 1'b1;
            // A write's own "completion" is just freeing up to send the next
            // command -- Posted writes get no Cpl (README scope: MemWr is
            // posted). Report success immediately.
            cpl_valid <= 1'b1;
            cpl_error <= 1'b0;
            state <= S_IDLE;
          end
        end

        S_WAIT_CPL: begin
          if (rx_cpl_valid && (rx_cpl_tag == {{(8-TAG_BITS){1'b0}}, my_tag})) begin
            tag_cpl_valid <= 1'b1;   // tells tag_table to retire this tag
            cpl_valid <= 1'b1;
            cpl_data <= rx_cpl_data;
            cpl_error <= (rx_cpl_status != 3'b000);
            state <= S_IDLE;
          end else if (tag_free_pulse && (tag_free_tag == my_tag) && tag_free_is_timeout) begin
            cpl_valid <= 1'b1;
            cpl_error <= 1'b1;
            state <= S_IDLE;
          end
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
