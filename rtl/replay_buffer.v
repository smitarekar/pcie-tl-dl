`timescale 1ns/1ps

// Stores up to REPLAY_DEPTH unacknowledged, already-framed TLPs (raw
// DATA_W-wide beats -- README "Replay buffer and timer": "stored at DATA_W
// width so retransmission needs no re-serialization"), indexed directly by
// sequence number mod REPLAY_DEPTH, and replays them on Nak or timeout.
//
// Scope: this module owns storage, freeing, replay walk-out, the replay
// timer, and the repeated-failure sticky bit -- the five things README's
// error-owner table assigns to `replay_buffer`. It does not frame TLPs
// (2-byte seq + TLP + LCRC) itself; the caller (dl_tx, not yet built) hands
// it already-framed beats to store and pulls already-framed beats back out
// to replay.
//
// REPLAY_TIMEOUT's default below is a simulation-scale placeholder, not a
// spec-derived value -- README lists the real value as still open (link
// width/MPS table, not confirmed).
module replay_buffer #(
    parameter DATA_W = 32,
    parameter REPLAY_DEPTH = 8,     // power of 2
    parameter MAX_BEATS = 8,        // max beats stored per TLP
    parameter REPLAY_TIMEOUT = 100  // cycles; simulation-scale, see note above
) (
    input  wire clk,
    input  wire rst_n,

    // Write (store) side: caller streams one TLP's beats in, back to back,
    // starting the cycle after wr_start.
    input  wire        wr_start,
    input  wire [11:0] wr_seq,
    input  wire        wr_beat_valid,
    input  wire [DATA_W-1:0] wr_beat_data,
    input  wire        wr_beat_last,
    output wire        full,        // all REPLAY_DEPTH slots occupied

    // Free side: an Ack frees every entry up to and including ack_seq.
    input  wire        ack_valid,
    input  wire [11:0] ack_seq,

    // Replay side: a Nak (specific start point) or an internal timeout
    // (replay everything from the oldest unacked entry) triggers a walk.
    input  wire        nak_valid,
    input  wire [11:0] nak_seq,
    output reg         replay_active,
    output reg         replay_beat_valid,
    output reg  [DATA_W-1:0] replay_beat_data,
    output reg         replay_beat_last,
    output reg  [11:0] replay_seq,
    output reg         replay_done,

    output reg         timeout,
    output reg         link_status_error   // sticky, README-resolved threshold: 4
);

  localparam SLOT_BITS = (REPLAY_DEPTH <= 1) ? 1 : $clog2(REPLAY_DEPTH);
  localparam BEAT_BITS = $clog2(MAX_BEATS + 1);

  reg [DATA_W-1:0] mem [0:REPLAY_DEPTH-1][0:MAX_BEATS-1];
  reg [BEAT_BITS-1:0] beat_count [0:REPLAY_DEPTH-1];
  reg slot_valid [0:REPLAY_DEPTH-1];

  reg [11:0] tail_seq;      // oldest unacked sequence number
  reg [11:0] next_free_seq; // one past the newest written sequence number
  reg [11:0] newest_seq;    // most recently written sequence number

  wire empty = (tail_seq == next_free_seq);
  assign full = ((next_free_seq - tail_seq) >= REPLAY_DEPTH[11:0]);

  // ---------------- write side ----------------
  reg [SLOT_BITS-1:0] wr_slot_r;
  reg [BEAT_BITS-1:0] wr_idx_r;
  reg                 wr_active;
  integer i0;

  // Candidate seq for each free-loop slot, precomputed combinationally
  // (REPLAY_DEPTH is elaboration-time constant, so this fully unrolls) --
  // keeps the free-loop below purely non-blocking, avoiding a blocking
  // assignment inside sequential logic.
  genvar gi;
  wire [11:0] free_cand_seq [0:REPLAY_DEPTH-1];
  generate
    for (gi = 0; gi < REPLAY_DEPTH; gi = gi + 1) begin : free_cand_gen
      assign free_cand_seq[gi] = tail_seq + gi[11:0];
    end
  endgenerate

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_active <= 1'b0;
      wr_idx_r <= {BEAT_BITS{1'b0}};
      next_free_seq <= 12'h0;
      newest_seq <= 12'h0;
      tail_seq <= 12'h0;
      for (i0 = 0; i0 < REPLAY_DEPTH; i0 = i0 + 1) begin
        slot_valid[i0] <= 1'b0;
        beat_count[i0] <= {BEAT_BITS{1'b0}};
      end
    end else begin
      if (wr_start) begin
        wr_slot_r <= wr_seq[SLOT_BITS-1:0];
        wr_idx_r <= {BEAT_BITS{1'b0}};
        wr_active <= 1'b1;
        slot_valid[wr_seq[SLOT_BITS-1:0]] <= 1'b1;
        next_free_seq <= wr_seq + 12'h1;
        newest_seq <= wr_seq;
      end else if (wr_active && wr_beat_valid) begin
        mem[wr_slot_r][wr_idx_r[BEAT_BITS-2:0]] <= wr_beat_data;
        wr_idx_r <= wr_idx_r + 1'b1;
        if (wr_beat_last) begin
          beat_count[wr_slot_r] <= wr_idx_r + 1'b1;
          wr_active <= 1'b0;
        end
      end

      // Free side runs concurrently: frees every slot in [tail_seq, ack_seq].
      if (ack_valid) begin
        // Free every slot whose seq (tail_seq + i0, mod 4096) falls in
        // [tail_seq, ack_seq]; (tail_seq + i0 - tail_seq) reduces to i0
        // exactly under mod-2^12 arithmetic, so compare i0 directly.
        for (i0 = 0; i0 < REPLAY_DEPTH; i0 = i0 + 1) begin
          if (i0[11:0] <= (ack_seq - tail_seq))
            slot_valid[free_cand_seq[i0][SLOT_BITS-1:0]] <= 1'b0;
        end
        tail_seq <= ack_seq + 12'h1;
      end
    end
  end

  // ---------------- replay walk ----------------
  localparam RP_IDLE = 2'd0, RP_BEAT = 2'd1, RP_DONE = 2'd2;
  reg [1:0] rp_state;
  reg [11:0] walk_seq;
  reg [SLOT_BITS-1:0] walk_slot;
  reg [BEAT_BITS-1:0] walk_beat_idx;

  wire start_replay = nak_valid || timeout;
  wire [11:0] replay_start_seq = nak_valid ? nak_seq : tail_seq;
  wire [11:0] next_walk_seq = walk_seq + 12'h1;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rp_state <= RP_IDLE;
      replay_active <= 1'b0;
      replay_beat_valid <= 1'b0;
      replay_beat_last <= 1'b0;
      replay_done <= 1'b0;
      replay_seq <= 12'h0;
      replay_beat_data <= {DATA_W{1'b0}};
    end else begin
      replay_done <= 1'b0;
      replay_beat_valid <= 1'b0;
      replay_beat_last <= 1'b0;

      case (rp_state)
        RP_IDLE: begin
          replay_active <= 1'b0;
          if (start_replay) begin
            if (empty) begin
              replay_done <= 1'b1;
            end else begin
              walk_seq <= replay_start_seq;
              walk_slot <= replay_start_seq[SLOT_BITS-1:0];
              walk_beat_idx <= {BEAT_BITS{1'b0}};
              replay_active <= 1'b1;
              rp_state <= RP_BEAT;
            end
          end
        end

        RP_BEAT: begin
          replay_seq <= walk_seq;
          if (slot_valid[walk_slot] && (walk_beat_idx < beat_count[walk_slot])) begin
            replay_beat_valid <= 1'b1;
            replay_beat_data <= mem[walk_slot][walk_beat_idx[BEAT_BITS-2:0]];
            if (walk_beat_idx == beat_count[walk_slot] - 1'b1) begin
              replay_beat_last <= 1'b1;
              if (walk_seq == newest_seq) begin
                rp_state <= RP_DONE;
              end else begin
                walk_seq <= next_walk_seq;
                walk_slot <= next_walk_seq[SLOT_BITS-1:0];
                walk_beat_idx <= {BEAT_BITS{1'b0}};
              end
            end else begin
              walk_beat_idx <= walk_beat_idx + 1'b1;
            end
          end else begin
            // Slot already freed (acked mid-walk) or was never occupied: skip it.
            if (walk_seq == newest_seq) begin
              rp_state <= RP_DONE;
            end else begin
              walk_seq <= next_walk_seq;
              walk_slot <= next_walk_seq[SLOT_BITS-1:0];
              walk_beat_idx <= {BEAT_BITS{1'b0}};
            end
          end
        end

        RP_DONE: begin
          replay_active <= 1'b0;
          replay_done <= 1'b1;
          rp_state <= RP_IDLE;
        end

        default: rp_state <= RP_IDLE;
      endcase
    end
  end

  // ---------------- replay timer ----------------
  localparam TIMER_BITS = $clog2(REPLAY_TIMEOUT + 1);
  reg [TIMER_BITS-1:0] timer;
  reg timer_running;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      timer <= {TIMER_BITS{1'b0}};
      timer_running <= 1'b0;
      timeout <= 1'b0;
    end else begin
      timeout <= 1'b0;
      if (empty) begin
        // Not wr_start-gated: `empty` itself already reflects occupancy
        // every cycle, and gating on the one-cycle wr_start pulse missed
        // the transition (by the cycle `empty` reads false, wr_start has
        // already been deasserted) -- caught by tb_replay_buffer scenario 4.
        timer <= {TIMER_BITS{1'b0}};
        timer_running <= 1'b0;
      end else if (ack_valid) begin
        timer <= {TIMER_BITS{1'b0}};
        timer_running <= 1'b1;
      end else if (!timer_running) begin
        timer <= {TIMER_BITS{1'b0}};
        timer_running <= 1'b1;
      end else begin
        if (timer == REPLAY_TIMEOUT[TIMER_BITS-1:0] - 1'b1) begin
          timeout <= 1'b1;
          timer <= {TIMER_BITS{1'b0}};
        end else begin
          timer <= timer + 1'b1;
        end
      end
    end
  end

  // ---------------- repeated-failure escalation ----------------
  // README "Data Link Layer" / "Error handling": sticky status bit after 4
  // consecutive replay triggers with no intervening Ack.
  reg [2:0] fail_ctr;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fail_ctr <= 3'd0;
      link_status_error <= 1'b0;
    end else begin
      if (ack_valid) begin
        fail_ctr <= 3'd0;
      end else if (start_replay && (rp_state == RP_IDLE) && !empty) begin
        if (fail_ctr == 3'd3) begin
          link_status_error <= 1'b1;
        end else begin
          fail_ctr <= fail_ctr + 1'b1;
        end
      end
    end
  end

endmodule
