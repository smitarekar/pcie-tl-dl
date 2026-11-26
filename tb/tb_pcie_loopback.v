`timescale 1ns/1ps

// Two-endpoint loopback: two pcie_ep_top instances, PL byte streams
// cross-connected (ep0's TX -> ep1's RX and vice versa). README Phase 6:
// "Top-level integration and back-to-back link test."
//
// Proves the full stack end to end: ep0 issues a MemWr32 to ep1's BAR0,
// which lands in ep1's backing memory (checked directly, independent of
// the read-back below); ep0 then issues a MemRd32 to the same address and
// gets the written value back via a real CplD that traveled ep1 -> ep0
// over the framed byte-stream link (LCRC-checked, sequenced, Ack'd).
module tb_pcie_loopback;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  // ep0 -> ep1 link.
  wire link01_valid, link01_sop, link01_eop, link01_is_dllp, link01_ready;
  wire [7:0] link01_data;
  // ep1 -> ep0 link.
  wire link10_valid, link10_sop, link10_eop, link10_is_dllp, link10_ready;
  wire [7:0] link10_data;

  reg ep0_cmd_valid, ep0_cmd_is_write;
  reg [31:0] ep0_cmd_addr, ep0_cmd_wdata;
  wire ep0_cmd_ready, ep0_cpl_valid, ep0_cpl_error;
  wire [31:0] ep0_cpl_data;

  reg ep0_cfg_valid, ep0_cfg_write;
  reg [5:0] ep0_cfg_reg;
  reg [3:0] ep0_cfg_be;
  reg [31:0] ep0_cfg_wdata;
  wire [31:0] ep0_cfg_rdata;

  reg ep1_cfg_valid, ep1_cfg_write;
  reg [5:0] ep1_cfg_reg;
  reg [3:0] ep1_cfg_be;
  reg [31:0] ep1_cfg_wdata;
  wire [31:0] ep1_cfg_rdata;

  pcie_ep_top ep0 (
      .clk(clk), .rst_n(rst_n),
      .cmd_valid(ep0_cmd_valid), .cmd_ready(ep0_cmd_ready),
      .cmd_is_write(ep0_cmd_is_write), .cmd_addr(ep0_cmd_addr), .cmd_wdata(ep0_cmd_wdata),
      .cpl_valid(ep0_cpl_valid), .cpl_data(ep0_cpl_data), .cpl_error(ep0_cpl_error),
      .cfg_req_valid(ep0_cfg_valid), .cfg_req_write(ep0_cfg_write), .cfg_req_reg(ep0_cfg_reg),
      .cfg_req_be(ep0_cfg_be), .cfg_req_wdata(ep0_cfg_wdata), .cfg_req_rdata(ep0_cfg_rdata),
      .pl_tx_valid(link01_valid), .pl_tx_data(link01_data), .pl_tx_sop(link01_sop),
      .pl_tx_eop(link01_eop), .pl_tx_is_dllp(link01_is_dllp), .pl_tx_ready(link01_ready),
      .pl_rx_valid(link10_valid), .pl_rx_data(link10_data), .pl_rx_sop(link10_sop),
      .pl_rx_eop(link10_eop), .pl_rx_is_dllp(link10_is_dllp), .pl_rx_ready(link10_ready)
  );

  // ep1 never issues its own commands in this test -- it only responds.
  wire ep1_cmd_ready, ep1_cpl_valid, ep1_cpl_error;
  wire [31:0] ep1_cpl_data;

  pcie_ep_top ep1 (
      .clk(clk), .rst_n(rst_n),
      .cmd_valid(1'b0), .cmd_ready(ep1_cmd_ready),
      .cmd_is_write(1'b0), .cmd_addr(32'h0), .cmd_wdata(32'h0),
      .cpl_valid(ep1_cpl_valid), .cpl_data(ep1_cpl_data), .cpl_error(ep1_cpl_error),
      .cfg_req_valid(ep1_cfg_valid), .cfg_req_write(ep1_cfg_write), .cfg_req_reg(ep1_cfg_reg),
      .cfg_req_be(ep1_cfg_be), .cfg_req_wdata(ep1_cfg_wdata), .cfg_req_rdata(ep1_cfg_rdata),
      .pl_tx_valid(link10_valid), .pl_tx_data(link10_data), .pl_tx_sop(link10_sop),
      .pl_tx_eop(link10_eop), .pl_tx_is_dllp(link10_is_dllp), .pl_tx_ready(link10_ready),
      .pl_rx_valid(link01_valid), .pl_rx_data(link01_data), .pl_rx_sop(link01_sop),
      .pl_rx_eop(link01_eop), .pl_rx_is_dllp(link01_is_dllp), .pl_rx_ready(link01_ready)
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

  task cfg_write_ep0;
    input [5:0] reg_num;
    input [31:0] wdata;
    begin
      ep0_cfg_valid = 1'b1; ep0_cfg_write = 1'b1; ep0_cfg_reg = reg_num;
      ep0_cfg_be = 4'hF; ep0_cfg_wdata = wdata;
      tick();
      ep0_cfg_valid = 1'b0;
    end
  endtask

  task cfg_write_ep1;
    input [5:0] reg_num;
    input [31:0] wdata;
    begin
      ep1_cfg_valid = 1'b1; ep1_cfg_write = 1'b1; ep1_cfg_reg = reg_num;
      ep1_cfg_be = 4'hF; ep1_cfg_wdata = wdata;
      tick();
      ep1_cfg_valid = 1'b0;
    end
  endtask

  task wait_ep0_cpl;
    integer guard;
    begin
      guard = 0;
      while (!ep0_cpl_valid && guard < 500) begin
        tick();
        guard = guard + 1;
      end
      check("ep0 command completed within guard", (guard < 500), 1'b1);
    end
  endtask

  localparam [31:0] BAR0_ADDR = 32'h1000_0000;
  localparam [31:0] TEST_OFFSET = 32'h0000_0040;

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_pcie_loopback.vcd");
    $dumpvars(0, tb_pcie_loopback);
`endif

    pass = 0; fail = 0;
    ep0_cmd_valid = 0; ep0_cmd_is_write = 0; ep0_cmd_addr = 0; ep0_cmd_wdata = 0;
    ep0_cfg_valid = 0; ep0_cfg_write = 0; ep0_cfg_reg = 0; ep0_cfg_be = 0; ep0_cfg_wdata = 0;
    ep1_cfg_valid = 0; ep1_cfg_write = 0; ep1_cfg_reg = 0; ep1_cfg_be = 0; ep1_cfg_wdata = 0;
    rst_n = 1'b0;
    tick(); tick();
    rst_n = 1'b1;
    tick();
`ifdef DEBUG_TRACE
    $monitor("t=%0t ep0.txstate=%0d ep1.rxstate=%0d ep1.rx_req_valid=%b ep1.rx_req_wdata_valid=%b ep1.rx_req_kind_r=%0d ep1.completer_state=%0d ep1.bar_hit=%b",
             $time, ep0.u_dl_tx.state, ep1.u_dl_rx.state, ep1.rx_req_valid, ep1.rx_req_wdata_valid,
             ep1.rx_req_kind_r, ep1.u_completer.state, ep1.u_completer.bar_hit);
`endif

    // --- Bring-up: enable Memory Space and program BAR0 on both endpoints ---
    cfg_write_ep0(6'h01, 32'h0000_0002);         // Command: Memory Space Enable
    cfg_write_ep0(6'h04, BAR0_ADDR);              // BAR0
    cfg_write_ep1(6'h01, 32'h0000_0002);
    cfg_write_ep1(6'h04, BAR0_ADDR);
    tick();

    // --- ep0 writes 0xDEADBEEF to ep1's BAR0+0x40 ---
    ep0_cmd_valid = 1'b1;
    ep0_cmd_is_write = 1'b1;
    ep0_cmd_addr = BAR0_ADDR + TEST_OFFSET;
    ep0_cmd_wdata = 32'hDEAD_BEEF;
    tick();
    ep0_cmd_valid = 1'b0;
    wait_ep0_cpl();
    check("write completed without error", ep0_cpl_error, 1'b0);

    // Writes are posted (README/tl_requester's own documented semantics):
    // ep0's cpl_valid above fires as soon as the payload DW is handed to
    // dl_tx, not once the write has actually crossed the link and landed
    // in ep1's memory. Checking that memory immediately raced the link
    // (LCRC compute, byte-serial transmission, LCRC verify, streaming to
    // tl_completer) and read stale/X data even though the write itself was
    // fine -- give the link time to actually deliver it first.
    repeat (150) tick();

    // Independent check: ep1's own backing memory actually holds the value,
    // not just "ep0 thinks it worked."
    check("ep1 memory holds the written value",
          ep1.u_completer.mem[(TEST_OFFSET >> 2)], 32'hDEAD_BEEF);

    // --- ep0 reads the same address back ---
    ep0_cmd_valid = 1'b1;
    ep0_cmd_is_write = 1'b0;
    ep0_cmd_addr = BAR0_ADDR + TEST_OFFSET;
    tick();
    ep0_cmd_valid = 1'b0;
    wait_ep0_cpl();
    check("read completed without error", ep0_cpl_error, 1'b0);
    check("read-back data round-tripped through ep1 correctly", ep0_cpl_data, 32'hDEAD_BEEF);

    // --- A read to an address outside BAR0 completes as UR, not silently ---
    ep0_cmd_valid = 1'b1;
    ep0_cmd_is_write = 1'b0;
    ep0_cmd_addr = 32'hFFFF_0000;  // well outside BAR0's 1 MiB window
    tick();
    ep0_cmd_valid = 1'b0;
    wait_ep0_cpl();
    check("out-of-range read completes as UR (error)", ep0_cpl_error, 1'b1);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_pcie_loopback: %0d checks failed", fail);
    $finish;
  end

endmodule
