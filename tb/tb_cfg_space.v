`timescale 1ns/1ps

// Self-checking, directed TB for cfg_space: every register README documents,
// plus the BAR0 write-all-ones-then-read-back sizing protocol and Status
// RW1C behavior.
module tb_cfg_space;

  localparam [15:0] VENDOR_ID = 16'hBEEF;
  localparam [15:0] DEVICE_ID = 16'hCAFE;
  localparam [23:0] CLASS_CODE = 24'hFF0000;
  localparam [7:0]  REVISION_ID = 8'h01;
  localparam BAR0_SIZE = 32'h0010_0000;  // 1 MiB -> 20 low bits hardwired 0

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  reg cfg_req_valid, cfg_req_write;
  reg [5:0] cfg_req_reg;
  reg [3:0] cfg_req_be;
  reg [31:0] cfg_req_wdata;
  wire [31:0] cfg_req_rdata;
  wire cfg_req_rvalid;
  wire mem_space_en, bus_master_en;
  wire [31:0] bar0_base;
  reg set_master_data_parity_err, set_signaled_target_abort, set_received_master_abort;

  cfg_space #(
      .VENDOR_ID(VENDOR_ID), .DEVICE_ID(DEVICE_ID),
      .CLASS_CODE(CLASS_CODE), .REVISION_ID(REVISION_ID),
      .BAR0_SIZE(BAR0_SIZE)
  ) dut (
      .clk(clk), .rst_n(rst_n),
      .cfg_req_valid(cfg_req_valid), .cfg_req_write(cfg_req_write),
      .cfg_req_reg(cfg_req_reg), .cfg_req_be(cfg_req_be),
      .cfg_req_wdata(cfg_req_wdata), .cfg_req_rdata(cfg_req_rdata),
      .cfg_req_rvalid(cfg_req_rvalid),
      .mem_space_en(mem_space_en), .bus_master_en(bus_master_en),
      .bar0_base(bar0_base),
      .set_master_data_parity_err(set_master_data_parity_err),
      .set_signaled_target_abort(set_signaled_target_abort),
      .set_received_master_abort(set_received_master_abort)
  );

  integer pass, fail;

  task tick; begin @(posedge clk); #1; end endtask

  task cfg_write;
    input [5:0] reg_num;
    input [3:0] be;
    input [31:0] wdata;
    begin
      cfg_req_valid = 1'b1; cfg_req_write = 1'b1;
      cfg_req_reg = reg_num; cfg_req_be = be; cfg_req_wdata = wdata;
      tick();
      cfg_req_valid = 1'b0;
    end
  endtask

  task cfg_read;
    input [5:0] reg_num;
    output [31:0] rdata;
    begin
      cfg_req_valid = 1'b1; cfg_req_write = 1'b0; cfg_req_reg = reg_num;
      tick();
      cfg_req_valid = 1'b0;
      rdata = cfg_req_rdata;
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

  reg [31:0] rd;

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_cfg_space.vcd");
    $dumpvars(0, tb_cfg_space);
`endif

    pass = 0; fail = 0;
    cfg_req_valid = 0; cfg_req_write = 0; cfg_req_reg = 0; cfg_req_be = 4'hF; cfg_req_wdata = 0;
    set_master_data_parity_err = 0; set_signaled_target_abort = 0; set_received_master_abort = 0;
    rst_n = 1'b0;
    tick(); tick();
    rst_n = 1'b1;
    tick();

    // --- ID register ---
    cfg_read(6'h00, rd);
    check("Vendor/Device ID", rd, {DEVICE_ID, VENDOR_ID});

    // --- Command: Memory Space Enable + Bus Master Enable ---
    check("mem_space_en clear at reset", mem_space_en, 1'b0);
    check("bus_master_en clear at reset", bus_master_en, 1'b0);
    cfg_write(6'h01, 4'hF, 32'h0000_0006);  // bit1=Mem Space, bit2=Bus Master
    tick();
    check("mem_space_en set", mem_space_en, 1'b1);
    check("bus_master_en set", bus_master_en, 1'b1);

    // --- Revision ID / Class Code ---
    cfg_read(6'h02, rd);
    check("Revision/Class", rd, {CLASS_CODE, REVISION_ID});

    // --- BAR0 sizing protocol: write all-ones, read back the size mask ---
    cfg_write(6'h04, 4'hF, 32'hFFFF_FFFF);
    cfg_read(6'h04, rd);
    // 1 MiB => low 20 bits hardwired 0, upper 12 bits read back as 1.
    check("BAR0 size probe", rd, 32'hFFF0_0000);

    // A real address should now program cleanly (low 20 bits dropped).
    cfg_write(6'h04, 4'hF, 32'hABCD_1234);
    cfg_read(6'h04, rd);
    check("BAR0 programmed address", rd, 32'hABC0_0000);
    check("bar0_base mirrors register", bar0_base, 32'hABC0_0000);

    // --- Subsystem IDs (read-only, parameter-driven) ---
    cfg_read(6'h0B, rd);
    check("Subsystem Vendor/Device ID", rd, {16'h0001, 16'h1234});

    // --- Interrupt Line/Pin ---
    cfg_write(6'h0F, 4'h1, 32'h0000_002A);
    cfg_read(6'h0F, rd);
    check("Interrupt Line RW, Pin fixed INTA#", rd, {8'h00, 8'h00, 8'h01, 8'h2A});

    // --- Unimplemented register reads as zero ---
    cfg_read(6'h20, rd);
    check("unimplemented register reads 0", rd, 32'h0);

    // --- Status RW1C ---
    set_master_data_parity_err = 1'b1;
    tick();
    set_master_data_parity_err = 1'b0;
    cfg_read(6'h01, rd);
    check("Status: master data parity error set", rd[24], 1'b1);
    cfg_write(6'h01, 4'h8, 32'h0100_0000);  // write 1 to bit24 to clear it
    cfg_read(6'h01, rd);
    check("Status: master data parity error cleared by RW1C write", rd[24], 1'b0);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_cfg_space: %0d checks failed", fail);
    $finish;
  end

endmodule
