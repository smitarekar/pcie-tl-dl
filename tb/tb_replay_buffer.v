`timescale 1ns/1ps

// Self-checking, directed TB for replay_buffer. Stateful/streaming module,
// so this is a directed protocol scenario TB (write/ack/nak/timeout
// sequences with hand-computed expected results) rather than a golden-model
// vector file, matching how the module is actually exercised.
module tb_replay_buffer;

  localparam DATA_W = 32;
  localparam REPLAY_DEPTH = 4;
  localparam MAX_BEATS = 4;
  localparam REPLAY_TIMEOUT = 20;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  reg         wr_start;
  reg  [11:0] wr_seq;
  reg         wr_beat_valid;
  reg  [DATA_W-1:0] wr_beat_data;
  reg         wr_beat_last;
  wire        full;

  reg         ack_valid;
  reg  [11:0] ack_seq;

  reg         nak_valid;
  reg  [11:0] nak_seq;
  wire        replay_active, replay_beat_valid, replay_beat_last, replay_done;
  wire [DATA_W-1:0] replay_beat_data;
  wire [11:0] replay_seq;
  wire        timeout;
  wire        link_status_error;

  replay_buffer #(
      .DATA_W(DATA_W), .REPLAY_DEPTH(REPLAY_DEPTH),
      .MAX_BEATS(MAX_BEATS), .REPLAY_TIMEOUT(REPLAY_TIMEOUT)
  ) dut (
      .clk(clk), .rst_n(rst_n),
      .wr_start(wr_start), .wr_seq(wr_seq), .wr_beat_valid(wr_beat_valid),
      .wr_beat_data(wr_beat_data), .wr_beat_last(wr_beat_last), .full(full),
      .ack_valid(ack_valid), .ack_seq(ack_seq),
      .nak_valid(nak_valid), .nak_seq(nak_seq),
      .replay_active(replay_active), .replay_beat_valid(replay_beat_valid),
      .replay_beat_data(replay_beat_data), .replay_beat_last(replay_beat_last),
      .replay_seq(replay_seq), .replay_done(replay_done),
      .timeout(timeout), .link_status_error(link_status_error)
  );

  integer pass, fail;

  // Records every replay beat the DUT emits, for later comparison.
  integer rec_count;
  reg [DATA_W-1:0] rec_data [0:63];
  reg [11:0]       rec_seq  [0:63];
  reg              rec_last [0:63];

  always @(posedge clk) begin
    if (replay_beat_valid) begin
      rec_data[rec_count] <= replay_beat_data;
      rec_seq[rec_count]  <= replay_seq;
      rec_last[rec_count] <= replay_beat_last;
      rec_count <= rec_count + 1;
    end
  end

  // Latches true the moment `timeout` pulses; a single-cycle pulse can't be
  // checked after the fact without this.
  reg saw_timeout;
  always @(posedge clk) if (timeout) saw_timeout <= 1'b1;

  task write_tlp;
    input [11:0] seq;
    input integer nbeats;
    input [DATA_W-1:0] base;
    integer b;
    begin
      wr_start = 1'b1; wr_seq = seq; wr_beat_valid = 1'b0; wr_beat_last = 1'b0;
      @(posedge clk); #1;
      wr_start = 1'b0;
      for (b = 0; b < nbeats; b = b + 1) begin
        wr_beat_valid = 1'b1;
        wr_beat_data = base + b;
        wr_beat_last = (b == nbeats - 1);
        @(posedge clk); #1;
      end
      wr_beat_valid = 1'b0;
      wr_beat_last = 1'b0;
    end
  endtask

  task do_ack;
    input [11:0] seq;
    begin
      ack_valid = 1'b1; ack_seq = seq;
      @(posedge clk); #1;
      ack_valid = 1'b0;
    end
  endtask

  task do_nak;
    input [11:0] seq;
    begin
      nak_valid = 1'b1; nak_seq = seq;
      @(posedge clk); #1;
      nak_valid = 1'b0;
    end
  endtask

  task wait_cycles;
    input integer n;
    integer k;
    begin
      for (k = 0; k < n; k = k + 1) begin @(posedge clk); #1; end
    end
  endtask

  task wait_replay_done;
    integer guard;
    begin
      guard = 0;
      while (!replay_done && guard < 200) begin
        @(posedge clk); #1;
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
      end else begin
        pass = pass + 1;
      end
    end
  endtask

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_replay_buffer.vcd");
    $dumpvars(0, tb_replay_buffer);
`endif

    pass = 0; fail = 0; rec_count = 0; saw_timeout = 1'b0;
    rst_n = 1'b0; wr_start = 1'b0; wr_beat_valid = 1'b0; wr_beat_last = 1'b0;
    ack_valid = 1'b0; nak_valid = 1'b0;
    wait_cycles(3);
    rst_n = 1'b1;
    wait_cycles(3);

    // --- Scenario 1: fill to full, ack frees a slot ---
    write_tlp(12'd0, 1, 32'hA000_0000);
    write_tlp(12'd1, 1, 32'hA000_0010);
    write_tlp(12'd2, 1, 32'hA000_0020);
    write_tlp(12'd3, 1, 32'hA000_0030);
    check("scen1 full after 4 writes (depth=4)", full, 1'b1);
    do_ack(12'd0);
    check("scen1 full clears after ack", full, 1'b0);
    do_ack(12'd3);  // free the rest before scenario 2

    // --- Scenario 2: Nak-triggered partial replay ---
    // Sequence numbers continue contiguously from scenario 1 (next_free_seq
    // is 4 there): tail_seq only advances on Ack, so once the buffer drains
    // to empty, the next write's seq must pick up where it left off, exactly
    // as a real dl_tx's monotonic NEXT_TRANSMIT_SEQ would.
    wait_cycles(2);
    rec_count = 0;
    write_tlp(12'd4, 2, 32'hB000_0000);  // 2 beats
    write_tlp(12'd5, 1, 32'hB000_0100);  // 1 beat
    write_tlp(12'd6, 3, 32'hB000_0200);  // 3 beats
    do_ack(12'd4);      // free seq4 only
    do_nak(12'd5);      // replay from seq5 onward: seq5 (1 beat) + seq6 (3 beats)
    wait_replay_done();
    wait_cycles(1);

    check("scen2 replay beat count", rec_count, 32'd4);
    check("scen2 beat0 seq", rec_seq[0], 12'd5);
    check("scen2 beat0 data", rec_data[0], 32'hB000_0100);
    check("scen2 beat0 last", rec_last[0], 1'b1);
    check("scen2 beat1 seq", rec_seq[1], 12'd6);
    check("scen2 beat1 data", rec_data[1], 32'hB000_0200);
    check("scen2 beat1 last", rec_last[1], 1'b0);
    check("scen2 beat2 data", rec_data[2], 32'hB000_0201);
    check("scen2 beat3 data", rec_data[3], 32'hB000_0202);
    check("scen2 beat3 last", rec_last[3], 1'b1);

    do_ack(12'd6);  // cumulative: frees seq5 and seq6, buffer empty before scenario 3

    // --- Scenario 3: link_status_error after 4 consecutive Naks, no Ack ---
    wait_cycles(2);
    write_tlp(12'd7, 1, 32'hC000_0000);
    check("scen3 link_status_error clear before naks", link_status_error, 1'b0);
    do_nak(12'd7); wait_replay_done(); wait_cycles(1);
    check("scen3 link_status_error after 1 nak", link_status_error, 1'b0);
    do_nak(12'd7); wait_replay_done(); wait_cycles(1);
    check("scen3 link_status_error after 2 naks", link_status_error, 1'b0);
    do_nak(12'd7); wait_replay_done(); wait_cycles(1);
    check("scen3 link_status_error after 3 naks", link_status_error, 1'b0);
    do_nak(12'd7); wait_replay_done(); wait_cycles(1);
    check("scen3 link_status_error after 4 naks", link_status_error, 1'b1);

    do_ack(12'd7);  // clear the buffer before scenario 4

    // --- Scenario 4: timeout triggers an automatic full replay ---
    wait_cycles(2);
    rec_count = 0;
    write_tlp(12'd8, 1, 32'hD000_0000);
    wait_cycles(REPLAY_TIMEOUT + 3);
    check("scen4 timeout fired", saw_timeout, 1'b1);
    wait_replay_done();
    wait_cycles(1);
    check("scen4 auto-replay beat count", rec_count, 32'd1);
    check("scen4 auto-replay data", rec_data[0], 32'hD000_0000);
    check("scen4 auto-replay seq", rec_seq[0], 12'd8);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_replay_buffer: %0d checks failed", fail);
    $finish;
  end

endmodule
