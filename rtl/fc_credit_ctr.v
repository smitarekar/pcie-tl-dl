`timescale 1ns/1ps

// Credit bookkeeping for one flow-control type (Posted, Non-Posted, or
// Completion -- README "Flow control" instantiates three of these).
//
// PCIe FC credits are absolute rolling totals, not deltas (same modeling
// choice already used for TLP sequence numbers in rx_seq_check.v): each
// InitFC1/InitFC2/UpdateFC conveys the peer's current allocated-credit
// total, and "available" is (peer_limit - our_consumed) under mod-2^W
// wraparound arithmetic, valid as long as usage never approaches half the
// counter's range.
//
// This module tracks both directions for its one type:
//  - tx_avail_*: how much of the peer's advertised room we haven't used yet
//    (gates our own tl_requester).
//  - rx_consumed_*: our own running consumption of received traffic (what we
//    advertise outward in our next UpdateFC).
module fc_credit_ctr #(
    parameter HDR_W = 8,
    parameter DATA_W = 12
) (
    input  wire clk,
    input  wire rst_n,

    input  wire                init1_valid,
    input  wire [HDR_W-1:0]    init1_hdr,
    input  wire [DATA_W-1:0]   init1_data,

    input  wire                init2_valid,
    input  wire [HDR_W-1:0]    init2_hdr,
    input  wire [DATA_W-1:0]   init2_data,

    input  wire                updatefc_valid,
    input  wire [HDR_W-1:0]    updatefc_hdr,
    input  wire [DATA_W-1:0]   updatefc_data,

    input  wire                tx_consume_valid,
    input  wire [HDR_W-1:0]    tx_consume_hdr,
    input  wire [DATA_W-1:0]   tx_consume_data,

    input  wire                rx_consume_valid,
    input  wire [HDR_W-1:0]    rx_consume_hdr,
    input  wire [DATA_W-1:0]   rx_consume_data,

    output reg                 got_init1,
    output reg                 got_init2,

    output wire [HDR_W-1:0]    tx_avail_hdr,
    output wire [DATA_W-1:0]   tx_avail_data,
    output wire [HDR_W-1:0]    rx_consumed_hdr,
    output wire [DATA_W-1:0]   rx_consumed_data
);

  reg [HDR_W-1:0]  peer_limit_hdr;
  reg [DATA_W-1:0] peer_limit_data;
  reg [HDR_W-1:0]  tx_consumed_hdr;
  reg [DATA_W-1:0] tx_consumed_data;
  reg [HDR_W-1:0]  rx_consumed_hdr_r;
  reg [DATA_W-1:0] rx_consumed_data_r;

  assign tx_avail_hdr      = peer_limit_hdr  - tx_consumed_hdr;
  assign tx_avail_data     = peer_limit_data - tx_consumed_data;
  assign rx_consumed_hdr   = rx_consumed_hdr_r;
  assign rx_consumed_data  = rx_consumed_data_r;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      got_init1 <= 1'b0;
      got_init2 <= 1'b0;
      peer_limit_hdr <= {HDR_W{1'b0}};
      peer_limit_data <= {DATA_W{1'b0}};
      tx_consumed_hdr <= {HDR_W{1'b0}};
      tx_consumed_data <= {DATA_W{1'b0}};
      rx_consumed_hdr_r <= {HDR_W{1'b0}};
      rx_consumed_data_r <= {DATA_W{1'b0}};
    end else begin
      if (init1_valid) begin
        got_init1 <= 1'b1;
        peer_limit_hdr <= init1_hdr;
        peer_limit_data <= init1_data;
      end else if (init2_valid) begin
        got_init2 <= 1'b1;
        peer_limit_hdr <= init2_hdr;
        peer_limit_data <= init2_data;
      end else if (updatefc_valid) begin
        peer_limit_hdr <= updatefc_hdr;
        peer_limit_data <= updatefc_data;
      end

      if (tx_consume_valid) begin
        tx_consumed_hdr <= tx_consumed_hdr + tx_consume_hdr;
        tx_consumed_data <= tx_consumed_data + tx_consume_data;
      end

      if (rx_consume_valid) begin
        rx_consumed_hdr_r <= rx_consumed_hdr_r + rx_consume_hdr;
        rx_consumed_data_r <= rx_consumed_data_r + rx_consume_data;
      end
    end
  end

endmodule
