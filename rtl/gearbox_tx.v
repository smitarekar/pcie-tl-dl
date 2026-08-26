`timescale 1ns/1ps

// Converts the TL's fixed 32-bit DW into the DL's byte stream (README
// "Architecture": "A gearbox converts between the two and is the only
// place both widths are visible"). This phase-6 integration fixes the DL
// side at DATA_W=8 (one byte per beat) -- see pcie_ep_top.v's header
// comment for why, versus padding everything to 32-bit DWs instead.
//
// One 32-bit DW in, 4 bytes out over 4 cycles, MSB (wire byte 0) first,
// matching README "All headers are big-endian on the wire: header byte 0
// is transmitted first" -- dw[31:24] is byte 0. See gearbox_rx.v for the
// receive-side inverse (currently unused: dl_rx.v does its own inline
// byte-to-DW reassembly since it already has the whole frame buffered by
// the time it needs to stream DWs out -- gearbox_rx is kept as the
// straightforward counterpart for a future design that doesn't buffer the
// whole frame).
module gearbox_tx (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        dw_valid,
    input  wire [31:0] dw_data,
    input  wire        dw_last,      // must be stable together with dw_data at the
                                      // handshake cycle (dw_valid && dw_ready) -- it is
                                      // latched here and carried through the 4-cycle
                                      // drain, not re-read live. A caller that changes
                                      // dw_last while a *previous* DW is still draining
                                      // (holding dw_valid asserted across DWs, as an
                                      // upstream producer legitimately would) must not
                                      // have that bleed into the DW currently in flight
                                      // -- exactly the bug tb_dl_datapath's scenario 1
                                      // caught the first time this only read dw_last live.
    output wire        dw_ready,     // low while a DW is still draining out
    input  wire        byte_ready,   // downstream (the PL) accepts this beat; without
                                      // this the drain free-ran regardless of whether the
                                      // byte was actually consumed and silently dropped
                                      // bytes whenever the PL stalled mid-DW -- caught by
                                      // tb_dl_datapath once dl_rx's real backpressure was
                                      // wired in and back-to-back frames started stalling.
    output wire        byte_valid,
    output wire [7:0]  byte_data,
    output wire        byte_last,    // last of the 4 bytes for this DW
    output wire        dw_last_out   // this DW's latched dw_last, valid alongside byte_last
);

  reg [1:0] cnt;
  reg [31:0] shreg;
  reg active;
  reg last_latched;

  assign dw_ready = !active;
  assign byte_valid = active;
  assign byte_data = shreg[31:24];
  assign byte_last = active && (cnt == 2'd3);
  assign dw_last_out = last_latched;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt <= 2'd0;
      active <= 1'b0;
      shreg <= 32'h0;
      last_latched <= 1'b0;
    end else begin
      if (!active) begin
        if (dw_valid) begin
          shreg <= dw_data;
          cnt <= 2'd0;
          active <= 1'b1;
          last_latched <= dw_last;
        end
      end else if (byte_ready) begin
        shreg <= {shreg[23:0], 8'h00};
        if (cnt == 2'd3) begin
          active <= 1'b0;
          cnt <= 2'd0;
        end else begin
          cnt <= cnt + 2'd1;
        end
      end
    end
  end

endmodule
