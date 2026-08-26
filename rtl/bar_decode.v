`timescale 1ns/1ps

// BAR0 address decode. Combinational. README "Configuration space" /
// "Completion tracking": memory decode is gated by Memory Space Enable;
// a request targeting BAR0 while decode is disabled -- or any address
// outside BAR0's range -- is the tl_completer's cue to complete as UR
// (README error table: "Unclaimed address | tl_completer | Complete as UR").
// This module only decides hit/offset; forming the UR completion is
// tl_completer's job (not yet built).
module bar_decode #(
    parameter BAR0_SIZE = 32'h0010_0000  // must be a power of 2
) (
    input  wire        mem_space_en,
    input  wire [31:0] bar0_base,
    input  wire [31:0] addr,
    output wire        hit,
    output wire [31:0] offset   // addr - bar0_base; only meaningful when hit
);

  localparam SIZE_BITS = (BAR0_SIZE <= 1) ? 0 : $clog2(BAR0_SIZE);
  localparam [31:0] SIZE_MASK = (SIZE_BITS >= 32) ? 32'hFFFF_FFFF
                                                   : ((32'h1 << SIZE_BITS) - 32'h1);

  wire in_range = ((addr & ~SIZE_MASK) == bar0_base);

  assign hit = mem_space_en && in_range;
  assign offset = addr & SIZE_MASK;

endmodule
