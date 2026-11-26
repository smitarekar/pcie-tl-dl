`timescale 1ns/1ps

// Wire-level known-answer TB for dl_tx. Sends DLLPs and TLPs and compares
// every byte that leaves the Data Link Layer, CRCs included, against
// sim/vectors/wire_kat_vectors.txt. Those vectors come from
// sim/golden/pcie_crc_ref.py, a spec-style CRC implementation that is itself
// checked against known answers from the independent pcievhost model. The
// other TBs prove dl_tx and dl_rx agree with each other; this one proves the
// bytes on the wire are the ones a third-party implementation expects.
module tb_wire_kat;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  wire rb_wr_start, rb_wr_beat_valid, rb_wr_beat_last, rb_full;
  wire [11:0] rb_wr_seq;
  wire [7:0] rb_wr_beat_data;
  wire rb_replay_active, rb_replay_beat_valid, rb_replay_beat_last;
  wire [7:0] rb_replay_beat_data;
  wire [11:0] rb_replay_seq;
  wire rb_replay_done, rb_timeout, rb_link_status_error;

  replay_buffer #(.DATA_W(8), .REPLAY_DEPTH(4), .MAX_BEATS(64), .REPLAY_TIMEOUT(100000)) u_rb (
      .clk(clk), .rst_n(rst_n),
      .wr_start(rb_wr_start), .wr_seq(rb_wr_seq), .wr_beat_valid(rb_wr_beat_valid),
      .wr_beat_data(rb_wr_beat_data), .wr_beat_last(rb_wr_beat_last), .full(rb_full),
      .ack_valid(rb_wr_beat_last), .ack_seq(rb_wr_seq),   // retire each TLP at once
      .nak_valid(1'b0), .nak_seq(12'h0),
      .replay_active(rb_replay_active), .replay_beat_valid(rb_replay_beat_valid),
      .replay_beat_data(rb_replay_beat_data), .replay_beat_last(rb_replay_beat_last),
      .replay_seq(rb_replay_seq), .replay_done(rb_replay_done),
      .timeout(rb_timeout), .link_status_error(rb_link_status_error)
  );

  reg tl_tx_valid, tl_tx_last;
  reg [31:0] tl_tx_dw;
  reg [11:0] tl_tx_seq;
  wire tl_tx_ready;
  reg dllp_tx_req;
  reg [3:0] dllp_tx_kind;
  reg [11:0] dllp_tx_ack_nak_seq, dllp_tx_data_fc;
  reg [7:0] dllp_tx_hdr_fc;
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
      .pl_tx_eop(pl_eop), .pl_tx_is_dllp(pl_is_dllp), .pl_tx_ready(1'b1)
  );

  // Capture each frame between sop and eop.
  reg [7:0] cap [0:63];
  integer ncap;
  reg frame_done;
  always @(posedge clk) begin
    if (pl_valid) begin
      if (pl_sop) ncap = 0;
      cap[ncap] = pl_data;
      ncap = ncap + 1;
      if (pl_eop) frame_done = 1'b1;
    end
  end

  reg [7:0] exp [0:63];
  reg [31:0] dws [0:15];
  integer fd, code, i, nexp, ndw, pass, fail, frames, guard;
  reg [8*1-1:0] tag;
  reg [11:0] seq, dfc;
  reg [7:0] hfc;
  reg [3:0] kind;

  task tick; begin @(posedge clk); #1; end endtask

  task compare(input integer n, input [8*8-1:0] what);
    integer k;
    begin
      if (ncap != n) begin
        fail = fail + 1;
        $display("FAIL %0s frame %0d: %0d bytes on the wire, expected %0d", what, frames, ncap, n);
      end else begin
        for (k = 0; k < n; k = k + 1)
          if (cap[k] !== exp[k]) begin
            fail = fail + 1;
            $display("FAIL %0s frame %0d byte %0d: got %h want %h", what, frames, k, cap[k], exp[k]);
          end else pass = pass + 1;
      end
      frames = frames + 1;
    end
  endtask

  initial begin
    pass = 0; fail = 0; frames = 0; ncap = 0; frame_done = 0;
    tl_tx_valid = 0; tl_tx_last = 0; tl_tx_dw = 0; tl_tx_seq = 0;
    dllp_tx_req = 0; dllp_tx_kind = 0; dllp_tx_ack_nak_seq = 0; dllp_tx_hdr_fc = 0; dllp_tx_data_fc = 0;
    rst_n = 0; repeat (4) tick(); rst_n = 1; repeat (2) tick();
    fd = $fopen("sim/vectors/wire_kat_vectors.txt", "r");
    if (fd == 0) $fatal(1, "missing sim/vectors/wire_kat_vectors.txt");
    while (!$feof(fd)) begin
      code = $fscanf(fd, " %c", tag);
      if (code != 1) begin end
      else if (tag == "D") begin
        code = $fscanf(fd, " %h %h %h %h", kind, seq, hfc, dfc);
        for (i = 0; i < 6; i = i + 1) code = $fscanf(fd, " %h", exp[i]);
        frame_done = 0;
        while (!dllp_tx_ready) tick();
        dllp_tx_kind = kind; dllp_tx_ack_nak_seq = seq; dllp_tx_hdr_fc = hfc; dllp_tx_data_fc = dfc;
        dllp_tx_req = 1; tick(); dllp_tx_req = 0;
        guard = 0; while (!frame_done && guard < 200) begin tick(); guard = guard + 1; end
        compare(6, "DLLP");
      end else if (tag == "T") begin
        code = $fscanf(fd, " %h %h", seq, ndw);
        for (i = 0; i < ndw; i = i + 1) code = $fscanf(fd, " %h", dws[i]);
        nexp = 2 + 4 * ndw + 4;
        for (i = 0; i < nexp; i = i + 1) code = $fscanf(fd, " %h", exp[i]);
        frame_done = 0;
        tl_tx_seq = seq;
        for (i = 0; i < ndw; i = i + 1) begin
          tl_tx_valid = 1; tl_tx_dw = dws[i]; tl_tx_last = (i == ndw - 1);
          while (!tl_tx_ready) tick();
          tick();
        end
        tl_tx_valid = 0; tl_tx_last = 0;
        guard = 0; while (!frame_done && guard < 400) begin tick(); guard = guard + 1; end
        compare(nexp, "TLP");
        repeat (4) tick();
      end
    end
    $fclose(fd);
    $display("=== wire_kat ===    pass=%0d fail=%0d (%0d frames)", pass, fail, frames);
    if (fail != 0 || frames == 0) $fatal(1, "wire_kat failed");
    $finish;
  end

endmodule
