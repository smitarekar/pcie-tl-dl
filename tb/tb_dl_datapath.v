`timescale 1ns/1ps

// Self-checking, directed TB for dl_tx + dl_rx wired back to back (dl_tx's
// PL output straight into dl_rx's PL input), with a real replay_buffer
// instance since dl_tx depends on it. Covers: a MemWr32 TLP round-trips
// correctly (header+payload DWs match, Ack scheduled with the right seq),
// a DLLP round-trips correctly, and a corrupted TLP is caught by LCRC and
// gets a Nak with the right seq -- the three behaviors that matter most for
// the back-to-back link test this feeds into.
//
// dl_rx's pl_rx_ready is real backpressure (its post-eop verification takes
// multiple cycles) and is wired straight to dl_tx's pl_tx_ready here -- an
// earlier version of this TB tied pl_tx_ready permanently high and silently
// lost frames that arrived while dl_rx was still verifying the previous one.
module tb_dl_datapath;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  // ---- dl_tx <-> replay_buffer ----
  wire rb_wr_start;
  wire [11:0] rb_wr_seq;
  wire rb_wr_beat_valid;
  wire [7:0] rb_wr_beat_data;
  wire rb_wr_beat_last;
  wire rb_full;
  reg  rb_ack_valid;
  reg  [11:0] rb_ack_seq;
  reg  rb_nak_valid;
  reg  [11:0] rb_nak_seq;
  wire rb_replay_active, rb_replay_beat_valid, rb_replay_beat_last;
  wire [7:0] rb_replay_beat_data;
  wire [11:0] rb_replay_seq;
  wire rb_replay_done, rb_timeout, rb_link_status_error;

  replay_buffer #(.DATA_W(8), .REPLAY_DEPTH(4), .MAX_BEATS(64), .REPLAY_TIMEOUT(5000)) u_rb (
      .clk(clk), .rst_n(rst_n),
      .wr_start(rb_wr_start), .wr_seq(rb_wr_seq), .wr_beat_valid(rb_wr_beat_valid),
      .wr_beat_data(rb_wr_beat_data), .wr_beat_last(rb_wr_beat_last), .full(rb_full),
      .ack_valid(rb_ack_valid), .ack_seq(rb_ack_seq),
      .nak_valid(rb_nak_valid), .nak_seq(rb_nak_seq),
      .replay_active(rb_replay_active), .replay_beat_valid(rb_replay_beat_valid),
      .replay_beat_data(rb_replay_beat_data), .replay_beat_last(rb_replay_beat_last),
      .replay_seq(rb_replay_seq), .replay_done(rb_replay_done),
      .timeout(rb_timeout), .link_status_error(rb_link_status_error)
  );

  // ---- dl_tx ----
  wire pl_rx_ready;  // declared here (ahead of use) even though it's dl_rx's output
  reg tl_tx_valid;
  reg [31:0] tl_tx_dw;
  reg tl_tx_last;
  wire tl_tx_ready;
  reg [11:0] tl_tx_seq;

  reg dllp_tx_req;
  reg [3:0] dllp_tx_kind;
  reg [11:0] dllp_tx_ack_nak_seq;
  reg [7:0] dllp_tx_hdr_fc;
  reg [11:0] dllp_tx_data_fc;
  wire dllp_tx_ready;

  wire pl_valid, pl_sop, pl_eop, pl_is_dllp;
  wire [7:0] pl_data;

  dl_tx u_dl_tx (
      .clk(clk), .rst_n(rst_n),
      .tl_tx_valid(tl_tx_valid), .tl_tx_dw(tl_tx_dw), .tl_tx_last(tl_tx_last),
      .tl_tx_ready(tl_tx_ready), .tl_tx_seq(tl_tx_seq),
      .dllp_tx_req(dllp_tx_req), .dllp_tx_kind(dllp_tx_kind),
      .dllp_tx_ack_nak_seq(dllp_tx_ack_nak_seq), .dllp_tx_hdr_fc(dllp_tx_hdr_fc),
      .dllp_tx_data_fc(dllp_tx_data_fc), .dllp_tx_ready(dllp_tx_ready),
      .rb_wr_start(rb_wr_start), .rb_wr_seq(rb_wr_seq),
      .rb_wr_beat_valid(rb_wr_beat_valid), .rb_wr_beat_data(rb_wr_beat_data),
      .rb_wr_beat_last(rb_wr_beat_last),
      .rb_replay_active(rb_replay_active), .rb_replay_beat_valid(rb_replay_beat_valid),
      .rb_replay_beat_data(rb_replay_beat_data), .rb_replay_beat_last(rb_replay_beat_last),
      .pl_tx_valid(pl_valid), .pl_tx_data(pl_data), .pl_tx_sop(pl_sop),
      .pl_tx_eop(pl_eop), .pl_tx_is_dllp(pl_is_dllp), .pl_tx_ready(pl_rx_ready)
  );

  // Corruption injection: flip a bit in the byte stream between dl_tx and
  // dl_rx when armed, for exactly one byte.
  reg corrupt_arm;
  reg corrupt_done;
  wire [7:0] pl_data_corrupted = (corrupt_arm && pl_valid && !corrupt_done) ? (pl_data ^ 8'h01) : pl_data;

  always @(posedge clk) begin
    if (corrupt_arm && pl_valid && !corrupt_done) corrupt_done <= 1'b1;
  end

  // ---- dl_rx ----
  wire tl_rx_valid, tl_rx_last;
  wire [31:0] tl_rx_dw;
  wire dllp_rx_valid, dllp_rx_malformed, dllp_rx_crc_bad;
  wire [3:0] dllp_rx_kind;
  wire [11:0] dllp_rx_ack_nak_seq;
  wire [7:0] dllp_rx_hdr_fc;
  wire [11:0] dllp_rx_data_fc;
  wire ack_pending, nak_pending, bad_lcrc, malformed_tlp;
  wire [11:0] ack_seq, nak_seq;

  dl_rx #(.MAX_BYTES(300)) u_dl_rx (
      .clk(clk), .rst_n(rst_n),
      .pl_rx_valid(pl_valid), .pl_rx_data(pl_data_corrupted),
      .pl_rx_sop(pl_sop), .pl_rx_eop(pl_eop), .pl_rx_is_dllp(pl_is_dllp),
      .pl_rx_ready(pl_rx_ready),
      .tl_rx_valid(tl_rx_valid), .tl_rx_dw(tl_rx_dw), .tl_rx_last(tl_rx_last),
      .dllp_rx_valid(dllp_rx_valid), .dllp_rx_kind(dllp_rx_kind),
      .dllp_rx_malformed(dllp_rx_malformed), .dllp_rx_ack_nak_seq(dllp_rx_ack_nak_seq),
      .dllp_rx_hdr_fc(dllp_rx_hdr_fc), .dllp_rx_data_fc(dllp_rx_data_fc),
      .dllp_rx_crc_bad(dllp_rx_crc_bad),
      .ack_pending(ack_pending), .ack_seq(ack_seq),
      .nak_pending(nak_pending), .nak_seq(nak_seq),
      .bad_lcrc(bad_lcrc), .malformed_tlp(malformed_tlp)
  );

  integer pass, fail;

  // Latches DLLP-decode and Nak pulses so they can be checked after the fact.
  reg saw_dllp_rx;
  reg [3:0] saw_dllp_kind;
  reg [11:0] saw_dllp_seq;
  reg saw_nak;
  reg [11:0] saw_nak_seq;
  reg saw_ack;
  reg [11:0] saw_ack_seq;
  always @(posedge clk) begin
    if (dllp_rx_valid) begin
      saw_dllp_rx <= 1'b1;
      saw_dllp_kind <= dllp_rx_kind;
      saw_dllp_seq <= dllp_rx_ack_nak_seq;
    end
    if (nak_pending) begin
      saw_nak <= 1'b1;
      saw_nak_seq <= nak_seq;
    end
    if (ack_pending) begin
      saw_ack <= 1'b1;
      saw_ack_seq <= ack_seq;
    end
  end

  // Captures every TL DW dl_rx streams out, for later comparison.
  integer rx_dw_count;
  reg [31:0] rx_dw [0:15];
  reg rx_dw_last [0:15];
  always @(posedge clk) begin
    if (tl_rx_valid) begin
      rx_dw[rx_dw_count] <= tl_rx_dw;
      rx_dw_last[rx_dw_count] <= tl_rx_last;
      rx_dw_count <= rx_dw_count + 1;
    end
  end

  task tick; begin @(posedge clk); #1; end endtask

  // Waits for dl_rx to fully settle a received frame (either an Ack or a
  // Nak pulses), with a guard so a real RTL bug hangs the TB with a clear
  // failure instead of running forever. RX_LCRC verification alone takes
  // ~(frame_bytes - 4) cycles at one byte per cycle, plus streaming -- a
  // fixed short `repeat()` wait here checked results before dl_rx was done,
  // which looked like every field was wrong when really nothing had
  // finished yet.
  task wait_settle;
    integer guard;
    begin
      guard = 0;
      while (!ack_pending && !nak_pending && guard < 200) begin
        tick();
        guard = guard + 1;
      end
      tick();
    end
  endtask

  task wait_dllp_settle;
    integer guard;
    begin
      guard = 0;
      while (!saw_dllp_rx && !dllp_rx_crc_bad && guard < 200) begin
        tick();
        guard = guard + 1;
      end
    end
  endtask

  task check;
    input [255:0] name;
    input [63:0] got, exp;
    begin
      if (got !== exp) begin
        fail = fail + 1;
        $display("FAIL %0s: got=%0h exp=%0h", name, got, exp);
      end else pass = pass + 1;
    end
  endtask

  // Sends header DW0..DW2 (MemWr32, 3DW header) + 2 payload DWs through dl_tx.
  task send_memwr32;
    input [11:0] seq;
    input [31:0] dw0, dw1, dw2, pay0, pay1;
    begin
      tl_tx_seq = seq;
      tl_tx_valid = 1'b1; tl_tx_dw = dw0; tl_tx_last = 1'b0;
      while (!tl_tx_ready) tick();
      tick();
      tl_tx_dw = dw1; while (!tl_tx_ready) tick(); tick();
      tl_tx_dw = dw2; while (!tl_tx_ready) tick(); tick();
      tl_tx_dw = pay0; while (!tl_tx_ready) tick(); tick();
      tl_tx_dw = pay1; tl_tx_last = 1'b1; while (!tl_tx_ready) tick(); tick();
      tl_tx_valid = 1'b0; tl_tx_last = 1'b0;
      wait_settle();
    end
  endtask

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_dl_datapath.vcd");
    $dumpvars(0, tb_dl_datapath);
`endif

    pass = 0; fail = 0; rx_dw_count = 0;
    saw_dllp_rx = 1'b0; saw_nak = 1'b0; saw_ack = 1'b0;
    corrupt_arm = 1'b0; corrupt_done = 1'b0;
    tl_tx_valid = 0; tl_tx_dw = 0; tl_tx_last = 0; tl_tx_seq = 0;
    dllp_tx_req = 0; dllp_tx_kind = 0; dllp_tx_ack_nak_seq = 0;
    dllp_tx_hdr_fc = 0; dllp_tx_data_fc = 0;
    rb_ack_valid = 0; rb_ack_seq = 0; rb_nak_valid = 0; rb_nak_seq = 0;
    rst_n = 1'b0;
    tick(); tick();
    rst_n = 1'b1;
    tick();

`ifdef DEBUG_TRACE
    $monitor("t=%0t txstate=%0d rxstate=%0d pl_valid=%b pl_data=%h rxcnt=%0d verify_idx=%0d gb_active=%b gb_dw_ready=%b tl_tx_ready=%b tl_tx_valid=%b pl_rx_ready=%b pl_tx_ready_in=%b",
             $time, u_dl_tx.state, u_dl_rx.state, pl_valid, pl_data,
             u_dl_rx.rxcnt, u_dl_rx.verify_idx, u_dl_tx.u_gb.active, u_dl_tx.gb_dw_ready,
             tl_tx_ready, tl_tx_valid, pl_rx_ready, u_dl_tx.pl_tx_ready);
`endif

    // --- Scenario 1: clean MemWr32 round-trips correctly ---
    send_memwr32(12'd0,
        32'h4000_0002,          // DW0: Fmt=10 (MemWr32), Type=00000, Length=2
        32'hABCD_5A0F,          // DW1: requester_id=ABCD, tag=5A, BE=0F
        32'h0000_1000,          // DW2: address (DW-aligned)
        32'hDEAD_BEEF, 32'hCAFE_F00D);

    check("scen1 rx_dw_count", rx_dw_count, 32'd5);
    check("scen1 dw0", rx_dw[0], 32'h4000_0002);
    check("scen1 dw1", rx_dw[1], 32'hABCD_5A0F);
    check("scen1 dw2", rx_dw[2], 32'h0000_1000);
    check("scen1 pay0", rx_dw[3], 32'hDEAD_BEEF);
    check("scen1 pay1", rx_dw[4], 32'hCAFE_F00D);
    check("scen1 last marker only on final DW", rx_dw_last[4], 1'b1);
    check("scen1 no early last", rx_dw_last[3], 1'b0);
    check("scen1 ack_pending", saw_ack, 1'b1);
    check("scen1 ack_seq", saw_ack_seq, 12'd0);
    check("scen1 no bad_lcrc", bad_lcrc, 1'b0);

    // --- Scenario 2: an Ack DLLP round-trips correctly ---
    dllp_tx_req = 1'b1; dllp_tx_kind = 4'd0 /* DLLP_ACK */; dllp_tx_ack_nak_seq = 12'd7;
    tick();
    dllp_tx_req = 1'b0;
    wait_dllp_settle();

    check("scen2 dllp_rx_valid pulsed", saw_dllp_rx, 1'b1);
    check("scen2 dllp kind", saw_dllp_kind, 4'd0);
    check("scen2 dllp ack_nak_seq", saw_dllp_seq, 12'd7);

    // --- Scenario 3: a corrupted TLP byte is caught by LCRC, Nak scheduled ---
    saw_nak = 1'b0;
    corrupt_arm = 1'b1; corrupt_done = 1'b0;
    send_memwr32(12'd1,
        32'h4000_0001,
        32'hABCD_5A0F,
        32'h0000_2000,
        32'h1111_2222, 32'h0000_0000);
    corrupt_arm = 1'b0;
    repeat (5) tick();

    check("scen3 nak scheduled on corrupted TLP", saw_nak, 1'b1);
    check("scen3 nak_seq is last good (seq 0 accepted earlier)", saw_nak_seq, 12'd0);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_dl_datapath: %0d checks failed", fail);
    $finish;
  end

endmodule
