`timescale 1ns/1ps

// Converts the DL's byte stream back into the TL's fixed 32-bit DW -- the
// receive-side inverse of gearbox_tx.v (see its header comment for the
// architectural context). 4 bytes in over 4 cycles, one 32-bit DW out.
//
// Currently unused: dl_rx.v does its own inline byte-to-DW reassembly,
// since by the time it needs to stream DWs to the TL it already has the
// whole frame buffered (README's sideband sop/eop framing lets it verify
// LCRC before forwarding anything, so there's no need to reassemble DWs
// on the fly). Kept as the straightforward counterpart to gearbox_tx.v for
// a future design that streams without buffering the whole frame first.
module gearbox_rx (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       byte_valid,
    input  wire [7:0] byte_data,
    output reg        dw_valid,
    output reg [31:0] dw_data
);

  reg [1:0] cnt;
  reg [31:0] shreg;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt <= 2'd0;
      shreg <= 32'h0;
      dw_valid <= 1'b0;
      dw_data <= 32'h0;
    end else begin
      dw_valid <= 1'b0;
      if (byte_valid) begin
        shreg <= {shreg[23:0], byte_data};
        if (cnt == 2'd3) begin
          dw_valid <= 1'b1;
          dw_data <= {shreg[23:0], byte_data};
          cnt <= 2'd0;
        end else begin
          cnt <= cnt + 2'd1;
        end
      end
    end
  end

endmodule
