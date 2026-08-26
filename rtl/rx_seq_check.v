`timescale 1ns/1ps

// Receive-side sequence number tracker. README "Sequence numbers":
// - a TLP whose seq equals NEXT_RCV_SEQ is accepted, NEXT_RCV_SEQ advances.
// - a duplicate (already-acknowledged seq) is dropped and re-acknowledged,
//   not NAKed.
// - anything else (a gap: seq ahead of NEXT_RCV_SEQ) is dropped and NAKed
//   with the last good sequence number.
//
// Comparison uses mod-4096 wraparound-safe arithmetic: a 12-bit unsigned
// subtraction whose top bit is set is "behind" NEXT_RCV_SEQ (a duplicate);
// this is only correct as long as the true gap never exceeds half the
// sequence space (2048), which always holds given REPLAY_DEPTH is small.
module rx_seq_check (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        tlp_valid,     // pulse: a TLP with good LCRC arrived
    input  wire [11:0] rx_seq_num,
    output reg         accept,        // pulse: hand the TLP to TL
    output reg         duplicate,     // pulse: drop, re-Ack (no Nak)
    output reg         gap,           // pulse: drop, Nak with last_good_seq
    output reg  [11:0] next_rcv_seq,
    output wire [11:0] last_good_seq  // = next_rcv_seq - 1
);

  assign last_good_seq = next_rcv_seq - 12'h1;

  wire [11:0] diff = rx_seq_num - next_rcv_seq;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      next_rcv_seq <= 12'h0;
      accept <= 1'b0;
      duplicate <= 1'b0;
      gap <= 1'b0;
    end else begin
      accept <= 1'b0;
      duplicate <= 1'b0;
      gap <= 1'b0;
      if (tlp_valid) begin
        if (diff == 12'h0) begin
          accept <= 1'b1;
          next_rcv_seq <= next_rcv_seq + 12'h1;
        end else if (diff[11]) begin
          duplicate <= 1'b1;
        end else begin
          gap <= 1'b1;
        end
      end
    end
  end

endmodule
