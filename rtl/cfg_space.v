`timescale 1ns/1ps

// Type 0 configuration header (README "Configuration space"). Only the
// listed registers are real storage; every other DW reads as zero.
//
// One register-access port serves both callers README describes: CfgRd0/
// CfgWr0 arriving over the link (via tl_completer, not yet built) and local
// inspection -- both are "read/write register N," so they share one port
// rather than needing two register files.
//
// VENDOR_ID/DEVICE_ID/SUBSYS_*/CLASS_CODE defaults are placeholder test
// values (README "Parameters"), not a real PCI-SIG allocation.
module cfg_space #(
    parameter [15:0] VENDOR_ID = 16'h1234,
    parameter [15:0] DEVICE_ID = 16'h0001,
    parameter [15:0] SUBSYS_VENDOR_ID = 16'h1234,
    parameter [15:0] SUBSYS_DEVICE_ID = 16'h0001,
    parameter [23:0] CLASS_CODE = 24'hFF0000,   // "does not fit any defined class"
    parameter [7:0]  REVISION_ID = 8'h00,
    parameter        BAR0_SIZE = 32'h0010_0000  // 1 MiB default, must be a power of 2
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        cfg_req_valid,
    input  wire        cfg_req_write,
    input  wire [5:0]  cfg_req_reg,     // DW-granularity register number
    input  wire [3:0]  cfg_req_be,
    input  wire [31:0] cfg_req_wdata,
    output reg  [31:0] cfg_req_rdata,
    output reg         cfg_req_rvalid,  // pulses one cycle after a read request

    output wire         mem_space_en,   // Command bit 1
    output wire         bus_master_en,  // Command bit 2
    output wire [31:0]  bar0_base,      // current BAR0 register contents

    // Other modules report link-level errors here; latched into Status as
    // RW1C bits (software clears by writing 1), same convention real PCI
    // Status registers use.
    input  wire         set_master_data_parity_err,
    input  wire         set_signaled_target_abort,
    input  wire         set_received_master_abort
);

  localparam SIZE_BITS = (BAR0_SIZE <= 1) ? 0 : $clog2(BAR0_SIZE);
  localparam [31:0] BAR0_LOW_MASK = (SIZE_BITS >= 32) ? 32'hFFFF_FFFF
                                                       : ((32'h1 << SIZE_BITS) - 32'h1);

  reg [15:0] command_r;
  reg        status_master_data_parity_err;
  reg        status_signaled_target_abort;
  reg        status_received_master_abort;
  reg [7:0]  cache_line_size_r;
  reg [7:0]  latency_timer_r;
  reg [31:0] bar0_r;
  reg [7:0]  intr_line_r;

  assign mem_space_en  = command_r[1];
  assign bus_master_en = command_r[2];
  assign bar0_base     = bar0_r;

  // Register numbers below are DW offsets (byte offset / 4), matching
  // README's config request DW2 "Register Number" field.
  localparam REG_ID          = 6'h00;  // 0x00: Device ID, Vendor ID
  localparam REG_CMD_STATUS  = 6'h01;  // 0x04
  localparam REG_REV_CLASS   = 6'h02;  // 0x08
  localparam REG_BIST_HDR    = 6'h03;  // 0x0C
  localparam REG_BAR0        = 6'h04;  // 0x10
  localparam REG_SUBSYS      = 6'h0B;  // 0x2C
  localparam REG_INTR        = 6'h0F;  // 0x3C

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      command_r <= 16'h0000;
      status_master_data_parity_err <= 1'b0;
      status_signaled_target_abort <= 1'b0;
      status_received_master_abort <= 1'b0;
      cache_line_size_r <= 8'h00;
      latency_timer_r <= 8'h00;
      bar0_r <= 32'h0;
      intr_line_r <= 8'h00;
      cfg_req_rdata <= 32'h0;
      cfg_req_rvalid <= 1'b0;
    end else begin
      cfg_req_rvalid <= 1'b0;

      // Error-status latches (RW1C, so a same-cycle write-1-to-clear on the
      // Status DW must be able to override a same-cycle set -- handled below).
      if (set_master_data_parity_err) status_master_data_parity_err <= 1'b1;
      if (set_signaled_target_abort)  status_signaled_target_abort  <= 1'b1;
      if (set_received_master_abort)  status_received_master_abort  <= 1'b1;

      if (cfg_req_valid) begin
        if (cfg_req_write) begin
          case (cfg_req_reg)
            REG_CMD_STATUS: begin
              if (cfg_req_be[0]) command_r[7:0]  <= cfg_req_wdata[7:0];
              if (cfg_req_be[1]) command_r[15:8] <= cfg_req_wdata[15:8];
              // Status occupies DW bits 31:16 (standard PCI Status bit
              // positions); all three modeled bits fall in byte 3 (bits
              // 31:24). RW1C: a written 1 clears that bit.
              if (cfg_req_be[3]) begin
                if (cfg_req_wdata[24]) status_master_data_parity_err <= 1'b0;  // Status bit 8
                if (cfg_req_wdata[27]) status_signaled_target_abort  <= 1'b0;  // Status bit 11
                if (cfg_req_wdata[29]) status_received_master_abort  <= 1'b0;  // Status bit 13
              end
            end
            REG_BIST_HDR: begin
              if (cfg_req_be[0]) cache_line_size_r <= cfg_req_wdata[7:0];
              if (cfg_req_be[1]) latency_timer_r   <= cfg_req_wdata[15:8];
              // Header Type (byte2) and BIST (byte3) are fixed/unimplemented.
            end
            REG_BAR0: begin
              // Only the bits above the size-determined low mask are real
              // storage; a software probe write of all-1s naturally reads
              // back the size, since the low bits stay hardwired 0.
              bar0_r <= cfg_req_wdata & ~BAR0_LOW_MASK;
            end
            REG_INTR: begin
              if (cfg_req_be[0]) intr_line_r <= cfg_req_wdata[7:0];
            end
            default: ; // everything else reads 0 and ignores writes
          endcase
        end else begin
          cfg_req_rvalid <= 1'b1;
          case (cfg_req_reg)
            REG_ID:         cfg_req_rdata <= {DEVICE_ID, VENDOR_ID};
            // Status[15:0] at standard PCI bit positions: 15 Detected Parity
            // Error, 14 Signaled System Error, 13 Received Master Abort,
            // 12 Received Target Abort, 11 Signaled Target Abort, 10:9
            // DEVSEL timing, 8 Master Data Parity Error, 7:0 unimplemented.
            REG_CMD_STATUS: cfg_req_rdata <= {1'b0, 1'b0, status_received_master_abort,
                                               1'b0, status_signaled_target_abort,
                                               2'b00, status_master_data_parity_err,
                                               8'h00, command_r};
            REG_REV_CLASS:  cfg_req_rdata <= {CLASS_CODE, REVISION_ID};
            REG_BIST_HDR:   cfg_req_rdata <= {8'h00, 8'h00, latency_timer_r, cache_line_size_r};
            REG_BAR0:       cfg_req_rdata <= bar0_r;
            REG_SUBSYS:     cfg_req_rdata <= {SUBSYS_DEVICE_ID, SUBSYS_VENDOR_ID};
            // 0x3C layout: [31:24] Max_Lat, [23:16] Min_Gnt (both unimplemented,
            // read 0), [15:8] Interrupt Pin (fixed INTA#), [7:0] Interrupt Line.
            REG_INTR:       cfg_req_rdata <= {8'h00, 8'h00, 8'h01, intr_line_r};
            default:        cfg_req_rdata <= 32'h0;
          endcase
        end
      end
    end
  end

endmodule
