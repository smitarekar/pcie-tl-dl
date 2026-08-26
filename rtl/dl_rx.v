`timescale 1ns/1ps

// Data Link Layer receive: accumulates one framed unit (seq+TLP+LCRC, or
// DLLP payload+CRC-16) from the PL byte stream between sop and eop, then
// verifies and decodes it.
//
// Because the PL sideband already carries explicit sop/eop (README's
// resolved design choice for "DL-to-PL byte stream"), this module doesn't
// need to parse the TLP header just to find where the trailing LCRC starts
// -- it accumulates the whole frame and slices the last 4 (LCRC) or 2
// (CRC-16) bytes off at eop. That's a real consequence of the sideband
// framing choice, not a shortcut around it.
//
// State encodings loosely track README.md's `dl_rx` table (RX_IDLE=000,
// RX_LCRC=011, RX_DLLP=101 are used as documented; RX_SEQ=001 covers the
// whole accumulation phase here rather than just the 2 sequence bytes, and
// RX_TLP=010/RX_CHECK=100 aren't separately traversed, because sideband
// eop framing collapses what would otherwise be distinct per-byte-type
// states -- see the module-level comment above for why).
//
// pl_rx_ready is real backpressure, not a formality: post-eop verification
// (RX_LCRC/RX_DLLP) takes multiple cycles (one buffered byte per cycle
// through lcrc.v/crc16.v), during which this module cannot accept a new
// frame's bytes. tb_dl_datapath's first run tied the sender's ready
// permanently high and silently lost an entire DLLP that arrived while
// still verifying the previous TLP -- there was no case branch in RX_LCRC
// to even notice the incoming bytes. The sender must gate on this signal.
module dl_rx #(
    parameter MAX_BYTES = 300
) (
    input  wire       clk,
    input  wire       rst_n,

    input  wire        pl_rx_valid,
    input  wire [7:0]  pl_rx_data,
    input  wire        pl_rx_sop,
    input  wire        pl_rx_eop,
    input  wire        pl_rx_is_dllp,
    output wire        pl_rx_ready,   // real backpressure; see module header comment

    // TL side: one 32-bit DW per cycle for an accepted, well-formed TLP.
    output reg          tl_rx_valid,
    output reg  [31:0]  tl_rx_dw,
    output reg          tl_rx_last,

    // DLLP decode (only valid the cycle dllp_rx_valid pulses).
    output reg          dllp_rx_valid,
    output wire [3:0]   dllp_rx_kind,
    output wire         dllp_rx_malformed,
    output wire [11:0]  dllp_rx_ack_nak_seq,
    output wire [7:0]   dllp_rx_hdr_fc,
    output wire [11:0]  dllp_rx_data_fc,
    output reg          dllp_rx_crc_bad,

    // What dl_tx needs to generate our own Ack/Nak in response.
    output reg         ack_pending,
    output reg  [11:0] ack_seq,
    output reg         nak_pending,
    output reg  [11:0] nak_seq,

    output reg         bad_lcrc,      // pulse: TLP discarded, Nak scheduled (in ack_seq/nak_seq above)
    output reg         malformed_tlp  // pulse: tlp_parse-level malformed, dropped
);

  localparam RX_IDLE = 3'b000, RX_SEQ = 3'b001, RX_LCRC = 3'b011, RX_DLLP = 3'b101,
             RX_SEQ_WAIT = 3'b111,  // not in README's table: catches rx_seq_check's one-cycle verdict pulse
             RX_STREAM = 3'b110;    // not in README's table: streams accepted TLP bytes to TL

  reg [2:0] state;

  assign pl_rx_ready = (state == RX_IDLE) || (state == RX_SEQ);

  reg [7:0] rxbuf [0:MAX_BYTES-1];
  reg [$clog2(MAX_BYTES+1)-1:0] rxcnt;

  integer k;
  reg [$clog2(MAX_BYTES+1)-1:0] verify_idx;
  reg [31:0] lcrc_acc;
  wire [31:0] lcrc_next;
  reg  [7:0] lcrc_byte_in;
  lcrc #(.DATA_W(8)) u_lcrc (.crc_in(lcrc_acc), .data_in(lcrc_byte_in), .crc_out(lcrc_next));

  wire [15:0] dllp_crc16_next;
  reg  [15:0] dllp_crc16_acc;
  reg  [7:0]  dllp_crc16_byte_in;
  crc16 u_crc16 (.crc_in(dllp_crc16_acc), .data_in(dllp_crc16_byte_in), .crc_out(dllp_crc16_next));

  dllp_parse u_dllp_parse (
      .byte0(rxbuf[0]), .byte1(rxbuf[1]), .byte2(rxbuf[2]), .byte3(rxbuf[3]),
      .kind(dllp_rx_kind), .malformed(dllp_rx_malformed),
      .ack_nak_seq(dllp_rx_ack_nak_seq), .hdr_fc(dllp_rx_hdr_fc), .data_fc(dllp_rx_data_fc)
  );

  wire [11:0] rx_frame_seq = {rxbuf[0][3:0], rxbuf[1]};

  wire rx_seq_tlp_valid;
  wire rx_seq_accept, rx_seq_duplicate, rx_seq_gap;
  wire [11:0] next_rcv_seq_unused;
  wire [11:0] last_good_seq;

  reg  seq_check_pulse;

  rx_seq_check u_rx_seq_check (
      .clk(clk), .rst_n(rst_n),
      .tlp_valid(seq_check_pulse), .rx_seq_num(rx_frame_seq),
      .accept(rx_seq_accept), .duplicate(rx_seq_duplicate), .gap(rx_seq_gap),
      .next_rcv_seq(next_rcv_seq_unused), .last_good_seq(last_good_seq)
  );

  // gearbox: buffered TLP bytes -> DWs, driven explicitly below rather than
  // through gearbox_rx's own byte-at-a-time port, since all bytes are
  // already sitting in rxbuf by the time streaming starts.
  reg [1:0] stream_byte_idx;
  reg [$clog2(MAX_BYTES+1)-1:0] stream_pos;
  reg [$clog2(MAX_BYTES+1)-1:0] stream_end;   // one past the last TLP byte (i.e. rxcnt-4)
  reg [31:0] stream_shreg;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= RX_IDLE;
      rxcnt <= 0;
      tl_rx_valid <= 1'b0;
      tl_rx_last <= 1'b0;
      dllp_rx_valid <= 1'b0;
      dllp_rx_crc_bad <= 1'b0;
      ack_pending <= 1'b0;
      nak_pending <= 1'b0;
      bad_lcrc <= 1'b0;
      malformed_tlp <= 1'b0;
      seq_check_pulse <= 1'b0;
      lcrc_acc <= 32'hFFFF_FFFF;
      dllp_crc16_acc <= 16'hFFFF;
    end else begin
      tl_rx_valid <= 1'b0;
      tl_rx_last <= 1'b0;
      dllp_rx_valid <= 1'b0;
      dllp_rx_crc_bad <= 1'b0;
      ack_pending <= 1'b0;
      nak_pending <= 1'b0;
      bad_lcrc <= 1'b0;
      malformed_tlp <= 1'b0;
      seq_check_pulse <= 1'b0;

      case (state)
        RX_IDLE, RX_SEQ: begin
          if (pl_rx_valid) begin
            if (pl_rx_sop) begin
              rxbuf[0] <= pl_rx_data;
              rxcnt <= 1;
              state <= RX_SEQ;
            end else begin
              rxbuf[rxcnt] <= pl_rx_data;
              rxcnt <= rxcnt + 1'b1;
            end
            if (pl_rx_eop) begin
              // pl_rx_is_dllp is read live here rather than from a
              // sop-latched copy: on a same-cycle sop+eop frame, a latched
              // copy would still hold last frame's stale value (non-blocking
              // assignment ordering), while the live sideband is always
              // correct since the sender holds it constant for the frame.
              state <= pl_rx_is_dllp ? RX_DLLP : RX_LCRC;
              verify_idx <= 0;
              lcrc_acc <= 32'hFFFF_FFFF;
              dllp_crc16_acc <= 16'hFFFF;
            end
          end
        end

        RX_LCRC: begin
          // Feed seq+TLP bytes (everything except the trailing 4 LCRC
          // bytes) through lcrc.v one byte per cycle.
          if (verify_idx < (rxcnt - 4)) begin
            lcrc_byte_in <= rxbuf[verify_idx];
            lcrc_acc <= lcrc_next;
            verify_idx <= verify_idx + 1'b1;
          end else begin
            // Same convention as dl_tx.v: final complement, then MSB-first
            // on the wire (a self-consistent choice, not confirmed spec).
            if ((lcrc_acc ^ 32'hFFFF_FFFF) ===
                {rxbuf[rxcnt-4], rxbuf[rxcnt-3], rxbuf[rxcnt-2], rxbuf[rxcnt-1]}) begin
              seq_check_pulse <= 1'b1;
              stream_pos <= 2;              // TLP bytes start after the 2 seq bytes
              stream_end <= rxcnt - 4;
              stream_byte_idx <= 2'd0;
              state <= RX_SEQ_WAIT;
            end else begin
              bad_lcrc <= 1'b1;
              nak_pending <= 1'b1;
              nak_seq <= last_good_seq;
              state <= RX_IDLE;
            end
          end
        end

        RX_SEQ_WAIT: begin
          // rx_seq_check's registered outputs are valid one cycle after
          // seq_check_pulse, and are themselves only a single-cycle pulse --
          // this state's only job is to catch that pulse once and turn it
          // into a state transition. RX_STREAM used to re-check this same
          // live pulse on every streaming cycle, which meant the multi-cycle
          // byte-streaming loop below could only ever advance once (during
          // the one cycle the pulse happened to be high) and then hung
          // forever -- caught by tb_dl_datapath taking multiple real seconds
          // to simulate a handful of cycles instead of hanging outright, but
          // it was a genuine permanent deadlock, not just slow.
          if (rx_seq_gap) begin
            nak_pending <= 1'b1;
            nak_seq <= last_good_seq;
            state <= RX_IDLE;
          end else if (rx_seq_duplicate) begin
            ack_pending <= 1'b1;
            ack_seq <= last_good_seq;
            state <= RX_IDLE;
          end else if (rx_seq_accept) begin
            state <= RX_STREAM;
          end
        end

        RX_STREAM: begin
          // Streams TLP bytes to TL, 4 at a time. Runs independently of
          // rx_seq_check's pulse (already consumed in RX_SEQ_WAIT above).
          if (stream_pos < stream_end) begin
            stream_shreg <= {stream_shreg[23:0], rxbuf[stream_pos]};
            if (stream_byte_idx == 2'd3) begin
              tl_rx_valid <= 1'b1;
              tl_rx_dw <= {stream_shreg[23:0], rxbuf[stream_pos]};
              tl_rx_last <= (stream_pos == stream_end - 1'b1);
            end
            stream_byte_idx <= stream_byte_idx + 2'd1;
            stream_pos <= stream_pos + 1'b1;
          end else begin
            ack_pending <= 1'b1;
            ack_seq <= rx_frame_seq;
            state <= RX_IDLE;
          end
        end

        RX_DLLP: begin
          if (verify_idx < 4) begin
            dllp_crc16_byte_in <= rxbuf[verify_idx];
            dllp_crc16_acc <= dllp_crc16_next;
            verify_idx <= verify_idx + 1'b1;
          end else begin
            if ((dllp_crc16_acc ^ 16'hFFFF) === {rxbuf[4], rxbuf[5]}) begin
              dllp_rx_valid <= 1'b1;
            end else begin
              dllp_rx_crc_bad <= 1'b1;
            end
            state <= RX_IDLE;
          end
        end

        default: state <= RX_IDLE;
      endcase
    end
  end

endmodule
