`timescale 1ns/1ps

// Outstanding-request tag table (README "Completion tracking"):
// NUM_TAGS-entry table, indexed directly by tag, no CAM. Allocation fails
// cleanly when full. A completion frees the tag once accumulated byte
// count reaches expected (a single read may return multiple CplDs).
// Timeout frees the tag and flags it, without fabricating a completion.
//
// CPL_TIMEOUT's default is a simulation-scale placeholder -- README lists
// the real value as still open (spec gives a permitted range, not a single
// number, and translating that range to a cycle count needs a target clock
// frequency this design doesn't fix).
//
// Known scope limit: if two tags happen to time out in the exact same
// cycle, only one is reported that cycle (free_pulse/free_tag/free_is_timeout
// are single-entry, not a queue) -- acceptable for this repo's demo scale,
// would need arbitration for a real NUM_TAGS=256 design under load.
module tag_table #(
    parameter NUM_TAGS = 8,       // legal: 32, 256 per README; kept small here for sim speed
    parameter CPL_TIMEOUT = 1000  // cycles; simulation-scale, see header comment above
) (
    input  wire clk,
    input  wire rst_n,

    input  wire        alloc_valid,
    input  wire [11:0] alloc_expected_bytes,
    output wire [$clog2(NUM_TAGS)-1:0] alloc_tag,
    output wire         alloc_tag_valid,   // deasserted when the table is full

    input  wire        cpl_valid,
    input  wire [$clog2(NUM_TAGS)-1:0] cpl_tag,
    input  wire [11:0] cpl_byte_count,

    output reg          free_pulse,
    output reg  [$clog2(NUM_TAGS)-1:0] free_tag,
    output reg          free_is_timeout    // 1 = timed out (assert cpl_error); 0 = normal completion
);

  localparam TAG_BITS = $clog2(NUM_TAGS);
  localparam TIMER_BITS = $clog2(CPL_TIMEOUT + 1);

  reg [NUM_TAGS-1:0] valid;
  reg [11:0] expected_bytes [0:NUM_TAGS-1];
  reg [11:0] accumulated_bytes [0:NUM_TAGS-1];
  reg [TIMER_BITS-1:0] timeout_ctr [0:NUM_TAGS-1];

  integer i;
  reg [TAG_BITS-1:0] first_free;
  reg found_free;

  always @* begin
    found_free = 1'b0;
    first_free = {TAG_BITS{1'b0}};
    for (i = 0; i < NUM_TAGS; i = i + 1) begin
      if (!found_free && !valid[i]) begin
        found_free = 1'b1;
        first_free = i[TAG_BITS-1:0];
      end
    end
  end

  assign alloc_tag = first_free;
  assign alloc_tag_valid = found_free;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (i = 0; i < NUM_TAGS; i = i + 1) begin
        valid[i] <= 1'b0;
        timeout_ctr[i] <= {TIMER_BITS{1'b0}};
      end
      free_pulse <= 1'b0;
      free_tag <= {TAG_BITS{1'b0}};
      free_is_timeout <= 1'b0;
    end else begin
      free_pulse <= 1'b0;

      if (alloc_valid && found_free) begin
        valid[first_free] <= 1'b1;
        expected_bytes[first_free] <= alloc_expected_bytes;
        accumulated_bytes[first_free] <= 12'h0;
        timeout_ctr[first_free] <= {TIMER_BITS{1'b0}};
      end

      if (cpl_valid && valid[cpl_tag]) begin
        timeout_ctr[cpl_tag] <= {TIMER_BITS{1'b0}};  // progress resets the timer
        if ((accumulated_bytes[cpl_tag] + cpl_byte_count) >= expected_bytes[cpl_tag]) begin
          valid[cpl_tag] <= 1'b0;
          free_pulse <= 1'b1;
          free_tag <= cpl_tag;
          free_is_timeout <= 1'b0;
        end else begin
          accumulated_bytes[cpl_tag] <= accumulated_bytes[cpl_tag] + cpl_byte_count;
        end
      end

      for (i = 0; i < NUM_TAGS; i = i + 1) begin
        if (valid[i] && !(cpl_valid && (cpl_tag == i[TAG_BITS-1:0]))) begin
          if (timeout_ctr[i] == CPL_TIMEOUT[TIMER_BITS-1:0] - 1'b1) begin
            valid[i] <= 1'b0;
            free_pulse <= 1'b1;
            free_tag <= i[TAG_BITS-1:0];
            free_is_timeout <= 1'b1;
          end else begin
            timeout_ctr[i] <= timeout_ctr[i] + 1'b1;
          end
        end
      end
    end
  end

endmodule
