`timescale 1ns/1ps

// Self-checking, directed TB for tag_table: allocation, table-full
// behavior, single- and multi-completion freeing, timeout freeing, and tag
// reuse after a free.
module tb_tag_table;

  localparam NUM_TAGS = 4;
  localparam CPL_TIMEOUT = 20;
  localparam TAG_BITS = 2;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  reg alloc_valid;
  reg [11:0] alloc_expected_bytes;
  wire [TAG_BITS-1:0] alloc_tag;
  wire alloc_tag_valid;

  reg cpl_valid;
  reg [TAG_BITS-1:0] cpl_tag;
  reg [11:0] cpl_byte_count;

  wire free_pulse;
  wire [TAG_BITS-1:0] free_tag;
  wire free_is_timeout;

  tag_table #(.NUM_TAGS(NUM_TAGS), .CPL_TIMEOUT(CPL_TIMEOUT)) dut (
      .clk(clk), .rst_n(rst_n),
      .alloc_valid(alloc_valid), .alloc_expected_bytes(alloc_expected_bytes),
      .alloc_tag(alloc_tag), .alloc_tag_valid(alloc_tag_valid),
      .cpl_valid(cpl_valid), .cpl_tag(cpl_tag), .cpl_byte_count(cpl_byte_count),
      .free_pulse(free_pulse), .free_tag(free_tag), .free_is_timeout(free_is_timeout)
  );

  integer pass, fail;

  task tick; begin @(posedge clk); #1; end endtask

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

  // Allocates a tag and returns it via `out_tag`; checks the allocation succeeded.
  task do_alloc;
    input [11:0] expected_bytes;
    output [TAG_BITS-1:0] out_tag;
    begin
      alloc_valid = 1'b1; alloc_expected_bytes = expected_bytes;
      // Sample alloc_tag/alloc_tag_valid BEFORE crossing the clock edge:
      // they're combinational off the table's current (pre-this-edge)
      // state, which is exactly what the RTL uses to decide whether this
      // allocation succeeds. Sampling after tick() reads the state as
      // recomputed AFTER the allocation already happened (i.e. whether
      // another slot remains free), not whether this one succeeded.
      #1;
      if (!alloc_tag_valid) begin
        fail = fail + 1;
        $display("FAIL do_alloc: table unexpectedly full");
      end else pass = pass + 1;
      out_tag = alloc_tag;
      tick();
      alloc_valid = 1'b0;
    end
  endtask

  task do_cpl;
    input [TAG_BITS-1:0] tag;
    input [11:0] byte_count;
    begin
      cpl_valid = 1'b1; cpl_tag = tag; cpl_byte_count = byte_count;
      tick();
      cpl_valid = 1'b0;
    end
  endtask

  reg [TAG_BITS-1:0] t0, t1, t2, t3, t4;

  reg saw_free;
  reg [TAG_BITS-1:0] saw_free_tag;
  reg saw_free_is_timeout;
  always @(posedge clk) begin
    if (free_pulse) begin
      saw_free <= 1'b1;
      saw_free_tag <= free_tag;
      saw_free_is_timeout <= free_is_timeout;
    end
  end

  task wait_free;
    integer guard;
    begin
      saw_free = 1'b0;
      guard = 0;
      while (!saw_free && guard < CPL_TIMEOUT + 10) begin
        tick();
        guard = guard + 1;
      end
    end
  endtask

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_tag_table.vcd");
    $dumpvars(0, tb_tag_table);
`endif

    pass = 0; fail = 0;
    alloc_valid = 0; alloc_expected_bytes = 0;
    cpl_valid = 0; cpl_tag = 0; cpl_byte_count = 0;
    rst_n = 1'b0;
    tick(); tick();
    rst_n = 1'b1;
    tick();

    // --- Fill the table (NUM_TAGS=4), then confirm it's full ---
    do_alloc(12'd4, t0);
    do_alloc(12'd4, t1);
    do_alloc(12'd4, t2);
    do_alloc(12'd4, t3);
    check("tags distinct: t0 != t1", (t0 != t1), 1'b1);
    check("tags distinct: t2 != t3", (t2 != t3), 1'b1);

    alloc_valid = 1'b1; alloc_expected_bytes = 12'd4;
    tick();
    check("table full: alloc_tag_valid deasserts", alloc_tag_valid, 1'b0);
    alloc_valid = 1'b0;

    // --- A single completion exactly matching expected bytes frees the tag ---
    // do_cpl's own tick() lands exactly on the registered-output cycle, so
    // free_pulse is checked live here (no latch needed, unlike the timeout
    // case below where the pulse's timing isn't known up front).
    do_cpl(t0, 12'd4);
    check("single-CplD completion frees the tag", free_pulse, 1'b1);
    check("freed tag is t0", free_tag, t0);
    check("freed via completion, not timeout", free_is_timeout, 1'b0);

    // --- Now that a slot is free, allocation succeeds again ---
    do_alloc(12'd8, t4);
    check("reused tag equals the one just freed", t4, t0);

    // --- Multi-CplD completion: two partial completions before it frees ---
    do_cpl(t4, 12'd4);   // first half
    check("no free yet after partial completion", free_pulse, 1'b0);
    do_cpl(t4, 12'd4);   // second half reaches expected_bytes=8
    check("multi-CplD completion frees on reaching expected total", free_pulse, 1'b1);
    check("freed tag is t4", free_tag, t4);

    // --- Timeout frees a tag that never completes ---
    // t1/t2/t3 (allocated back at the very start) have been sitting
    // outstanding this whole time with nothing resetting their own timeout
    // counters -- left alone, they'd time out on their own schedule and
    // wait_free() below would catch one of theirs instead of the tag this
    // section actually means to test. Complete them first so only the
    // freshly-allocated tag below is outstanding.
    do_cpl(t1, 12'd4);
    do_cpl(t2, 12'd4);
    do_cpl(t3, 12'd4);

    // The timeout pulse fires at an offset from allocation that depends on
    // CPL_TIMEOUT and exactly which cycle the timer started on, so unlike
    // the completion cases above, a fixed-count wait can't reliably land on
    // the same cycle the pulse fires -- catch it with the latch instead.
    do_alloc(12'd4, t0);
    wait_free();
    check("timeout frees the tag", saw_free, 1'b1);
    check("freed tag is t0", saw_free_tag, t0);
    check("freed via timeout", saw_free_is_timeout, 1'b1);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_tag_table: %0d checks failed", fail);
    $finish;
  end

endmodule
