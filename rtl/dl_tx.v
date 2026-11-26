`timescale 1ns/1ps

// Data Link Layer transmit: frames TLPs (seq + TLP + LCRC) and DLLPs onto
// the PL byte stream, and pushes every transmitted TLP into replay_buffer
// for later replay. State encodings match README.md "State encodings" ->
// `dl_tx` exactly. DLLPs may not interrupt a TLP in progress and are only
// checked for at TX_IDLE, per README's own note under that state table --
// this isn't a simplification, it's what the spec already says.
//
// TL side: a simple DW streaming push (tl_tx_valid/tl_tx_dw/tl_tx_last),
// gearboxed to bytes internally. DLLP side: a one-cycle request pulse plus
// fields, latched if TX is busy and issued at the next TX_IDLE.
// Replay: when replay_buffer asserts replay_active, its beat stream is
// forwarded to the PL directly (TX_REPLAY) -- replay_buffer already owns
// the storage and replay-walk logic (rtl/replay_buffer.v); this module only
// wires to it, on both the write side (every byte transmitted) and the
// replay-output side.
module dl_tx (
    input  wire clk,
    input  wire rst_n,

    // TL -> DL: one 32-bit DW per handshake, arbitrary count per TLP.
    input  wire        tl_tx_valid,
    input  wire [31:0] tl_tx_dw,
    input  wire        tl_tx_last,
    output wire        tl_tx_ready,
    input  wire [11:0] tl_tx_seq,      // NEXT_TRANSMIT_SEQ for this TLP (caller-owned counter)

    // DLLP request (one-cycle pulse; latched if busy).
    input  wire        dllp_tx_req,
    input  wire [3:0]  dllp_tx_kind,
    input  wire [11:0] dllp_tx_ack_nak_seq,
    input  wire [7:0]  dllp_tx_hdr_fc,
    input  wire [11:0] dllp_tx_data_fc,
    output wire        dllp_tx_ready,  // low while a request is latched/in flight

    // replay_buffer write side (storage of what's being transmitted now).
    output reg          rb_wr_start,
    output wire  [11:0] rb_wr_seq,
    output reg          rb_wr_beat_valid,
    output reg   [7:0]  rb_wr_beat_data,
    output reg          rb_wr_beat_last,

    // replay_buffer replay-output side (forwarded straight to the PL).
    input  wire        rb_replay_active,
    input  wire        rb_replay_beat_valid,
    input  wire [7:0]  rb_replay_beat_data,
    input  wire        rb_replay_beat_last,

    // PL byte stream (README "DL-to-PL byte stream"; DATA_W=8 for this
    // integration -- see pcie_ep_top.v).
    output reg         pl_tx_valid,
    output reg  [7:0]  pl_tx_data,
    output reg         pl_tx_sop,
    output reg         pl_tx_eop,
    output reg         pl_tx_is_dllp,
    input  wire        pl_tx_ready
);

  localparam TX_IDLE = 3'b000, TX_SEQ = 3'b001, TX_TLP = 3'b010,
             TX_LCRC = 3'b011, TX_DLLP = 3'b100, TX_REPLAY = 3'b101;

  reg [2:0] state;

  // ---- gearbox: TL DWs -> bytes ----
  wire gb_dw_ready;
  wire gb_byte_valid;
  wire [7:0] gb_byte_data;
  wire gb_byte_last;
  wire gb_dw_last_out;

  assign tl_tx_ready = (state == TX_TLP) && gb_dw_ready;

  gearbox_tx u_gb (
      .clk(clk), .rst_n(rst_n),
      .dw_valid(tl_tx_valid && (state == TX_TLP)),
      .dw_data(tl_tx_dw),
      .dw_last(tl_tx_last),
      .dw_ready(gb_dw_ready),
      .byte_ready(pl_tx_ready),
      .byte_valid(gb_byte_valid),
      .byte_data(gb_byte_data),
      .byte_last(gb_byte_last),
      .dw_last_out(gb_dw_last_out)
  );

  // ---- running LCRC across seq + TLP bytes ----
  reg  [31:0] lcrc_acc;
  wire [31:0] lcrc_next;
  reg         lcrc_update;
  // The byte fed to the CRC is the byte being sent this cycle, selected
  // combinationally. (An earlier version registered it, so the CRC ran one
  // byte behind the wire: it folded in a stale byte and dropped the last one.
  // dl_rx had the same lag, so the two agreed with each other and the
  // loopback passed; tb_wire_kat caught it against known-answer vectors.)
  wire [7:0]  lcrc_byte_in = (state == TX_SEQ) ?
                            ((seq_beat == 2'd0) ? {4'b0000, cur_seq[11:8]} : cur_seq[7:0]) :
                            gb_byte_data;

  lcrc #(.DATA_W(8)) u_lcrc (
      .crc_in(lcrc_acc), .data_in(lcrc_byte_in), .crc_out(lcrc_next)
  );
  wire [31:0] lcrc_final = lcrc_acc ^ 32'hFFFF_FFFF;

  // ---- DLLP request latch ----
  reg        dllp_pending;
  reg [3:0]  dllp_kind_r;
  reg [11:0] dllp_seq_r;
  reg [7:0]  dllp_hdr_fc_r;
  reg [11:0] dllp_data_fc_r;

  assign dllp_tx_ready = !dllp_pending;

  wire [7:0] dllp_b0, dllp_b1, dllp_b2, dllp_b3;
  dllp_format u_dllp_fmt (
      .kind(dllp_kind_r), .ack_nak_seq(dllp_seq_r),
      .hdr_fc(dllp_hdr_fc_r), .data_fc(dllp_data_fc_r),
      .byte0(dllp_b0), .byte1(dllp_b1), .byte2(dllp_b2), .byte3(dllp_b3)
  );

  wire [15:0] dllp_crc_next;
  reg  [15:0] dllp_crc_acc;
  wire [7:0]  dllp_crc_byte_in = (dllp_beat == 3'd0) ? dllp_b0 :
                                 (dllp_beat == 3'd1) ? dllp_b1 :
                                 (dllp_beat == 3'd2) ? dllp_b2 : dllp_b3;
  crc16 u_crc16 (.crc_in(dllp_crc_acc), .data_in(dllp_crc_byte_in), .crc_out(dllp_crc_next));
  wire [15:0] dllp_crc_final = dllp_crc_acc ^ 16'hFFFF;

  reg [2:0] dllp_beat;    // 0..5: 4 payload bytes + 2 CRC bytes
  reg [1:0] seq_beat;     // 0..1: 2 sequence-field bytes
  reg [11:0] cur_seq;
  reg replay_new_tlp;     // true when the next replay beat starts a new TLP

  assign rb_wr_seq = cur_seq;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= TX_IDLE;
      dllp_pending <= 1'b0;
      pl_tx_valid <= 1'b0;
      pl_tx_sop <= 1'b0;
      pl_tx_eop <= 1'b0;
      pl_tx_is_dllp <= 1'b0;
      rb_wr_start <= 1'b0;
      rb_wr_beat_valid <= 1'b0;
      rb_wr_beat_last <= 1'b0;
      lcrc_acc <= 32'hFFFF_FFFF;
      dllp_crc_acc <= 16'hFFFF;
      dllp_beat <= 3'd0;
      seq_beat <= 2'd0;
      cur_seq <= 12'h0;
      replay_new_tlp <= 1'b1;
    end else begin
      pl_tx_valid <= 1'b0;
      pl_tx_sop <= 1'b0;
      pl_tx_eop <= 1'b0;
      rb_wr_start <= 1'b0;
      rb_wr_beat_valid <= 1'b0;
      rb_wr_beat_last <= 1'b0;

      // Latch a DLLP request whenever one arrives and nothing is already
      // pending (a second request before the first issues is dropped by the
      // caller's own dllp_tx_ready backpressure, not silently overwritten).
      if (dllp_tx_req && !dllp_pending) begin
        dllp_pending <= 1'b1;
        dllp_kind_r <= dllp_tx_kind;
        dllp_seq_r <= dllp_tx_ack_nak_seq;
        dllp_hdr_fc_r <= dllp_tx_hdr_fc;
        dllp_data_fc_r <= dllp_tx_data_fc;
      end

      case (state)
        TX_IDLE: begin
          if (rb_replay_active) begin
            state <= TX_REPLAY;
          end else if (dllp_pending) begin
            state <= TX_DLLP;
            dllp_crc_acc <= 16'hFFFF;
            dllp_beat <= 3'd0;
          end else if (tl_tx_valid) begin
            state <= TX_SEQ;
            cur_seq <= tl_tx_seq;
            seq_beat <= 2'd0;
            lcrc_acc <= 32'hFFFF_FFFF;
            rb_wr_start <= 1'b1;
          end
          if (rb_replay_active) replay_new_tlp <= 1'b1;
        end

        TX_SEQ: begin
          if (pl_tx_ready) begin
            pl_tx_valid <= 1'b1;
            pl_tx_is_dllp <= 1'b0;
            pl_tx_sop <= (seq_beat == 2'd0);
            pl_tx_data <= (seq_beat == 2'd0) ? {4'b0000, cur_seq[11:8]} : cur_seq[7:0];
            lcrc_update <= 1'b1;
            lcrc_acc <= lcrc_next;
            rb_wr_beat_valid <= 1'b1;
            rb_wr_beat_data <= (seq_beat == 2'd0) ? {4'b0000, cur_seq[11:8]} : cur_seq[7:0];
            if (seq_beat == 2'd1) begin
              state <= TX_TLP;
            end
            seq_beat <= seq_beat + 2'd1;
          end
        end

        TX_TLP: begin
          if (gb_byte_valid && pl_tx_ready) begin
            pl_tx_valid <= 1'b1;
            pl_tx_is_dllp <= 1'b0;
            pl_tx_data <= gb_byte_data;
            lcrc_acc <= lcrc_next;
            rb_wr_beat_valid <= 1'b1;
            rb_wr_beat_data <= gb_byte_data;
            if (gb_byte_last && gb_dw_last_out) begin
              state <= TX_LCRC;
              seq_beat <= 2'd0;
            end
          end
        end

        TX_LCRC: begin
          if (pl_tx_ready) begin
            pl_tx_valid <= 1'b1;
            pl_tx_is_dllp <= 1'b0;
            // lcrc_acc is the raw running CRC; lcrc.v documents the final
            // complement as the caller's job (README-resolved algorithm).
            // Wire byte order: the reflected register's low byte goes first
            // (each wire byte is the bit-reversed, complemented CRC byte of
            // the spec's MSB-first register). Matches zlib/Ethernet FCS order
            // and the pcievhost model; see sim/golden/pcie_crc_ref.py.
            case (seq_beat)
              2'd0: pl_tx_data <= lcrc_final[7:0];
              2'd1: pl_tx_data <= lcrc_final[15:8];
              2'd2: pl_tx_data <= lcrc_final[23:16];
              default: pl_tx_data <= lcrc_final[31:24];
            endcase
            rb_wr_beat_valid <= 1'b1;
            case (seq_beat)
              2'd0: rb_wr_beat_data <= lcrc_final[7:0];
              2'd1: rb_wr_beat_data <= lcrc_final[15:8];
              2'd2: rb_wr_beat_data <= lcrc_final[23:16];
              default: rb_wr_beat_data <= lcrc_final[31:24];
            endcase
            if (seq_beat == 2'd3) begin
              pl_tx_eop <= 1'b1;
              rb_wr_beat_last <= 1'b1;
              state <= TX_IDLE;
            end
            seq_beat <= seq_beat + 2'd1;
          end
        end

        TX_DLLP: begin
          if (pl_tx_ready) begin
            pl_tx_valid <= 1'b1;
            pl_tx_is_dllp <= 1'b1;
            pl_tx_sop <= (dllp_beat == 3'd0);
            case (dllp_beat)
              3'd0: pl_tx_data <= dllp_b0;
              3'd1: pl_tx_data <= dllp_b1;
              3'd2: pl_tx_data <= dllp_b2;
              3'd3: pl_tx_data <= dllp_b3;
              3'd4: pl_tx_data <= dllp_crc_final[7:0];
              default: pl_tx_data <= dllp_crc_final[15:8];
            endcase
            if (dllp_beat < 3'd4) dllp_crc_acc <= dllp_crc_next;
            if (dllp_beat == 3'd5) begin
              pl_tx_eop <= 1'b1;
              dllp_pending <= 1'b0;
              state <= TX_IDLE;
            end
            dllp_beat <= dllp_beat + 3'd1;
          end
        end

        TX_REPLAY: begin
          if (rb_replay_beat_valid) begin
            pl_tx_valid <= 1'b1;
            pl_tx_is_dllp <= 1'b0;
            pl_tx_sop <= replay_new_tlp;
            pl_tx_data <= rb_replay_beat_data;
            pl_tx_eop <= rb_replay_beat_last;
            replay_new_tlp <= rb_replay_beat_last;  // next beat starts a new TLP iff this one ended one
          end
          if (!rb_replay_active) begin
            state <= TX_IDLE;
          end
        end

        default: state <= TX_IDLE;
      endcase
    end
  end

endmodule
