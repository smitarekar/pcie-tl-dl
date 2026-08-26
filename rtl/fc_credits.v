`timescale 1ns/1ps

// Flow-control top level: the FC_INIT1/FC_INIT2/FC_ACTIVE state machine
// (README "Flow control", encodings FC_INIT1=00/FC_INIT2=01/FC_ACTIVE=10)
// plus request gating, wrapping three fc_credit_ctr instances (Posted,
// Non-Posted, Completion).
//
// DLLP decode is the caller's job (a dllp_parse module analogous to
// tlp_parse, not yet built): this module takes already-classified
// InitFC1/InitFC2/UpdateFC events per type, one DLLP's worth per cycle.
//
// req_data_need is in data-credit units (README: 1 data credit = 4 DW);
// converting a TLP's payload size to that unit is the caller's job too, kept
// out of this module so it isn't carrying an unstated rounding-rule decision.
module fc_credits (
    input  wire clk,
    input  wire rst_n,

    // One decoded DLLP's worth of FC event, per cycle (only one of these
    // groups is meaningful when its *_valid is set).
    input  wire       rx_initfc1_p, rx_initfc1_np, rx_initfc1_cpl,
    input  wire       rx_initfc2_p, rx_initfc2_np, rx_initfc2_cpl,
    input  wire       rx_updatefc_p, rx_updatefc_np, rx_updatefc_cpl,
    input  wire [7:0]  rx_hdr_fc,
    input  wire [11:0] rx_data_fc,

    // Local TX consumption (pulses when we transmit a TLP of that type).
    input  wire       tx_consume_p, tx_consume_np, tx_consume_cpl,
    input  wire [11:0] tx_consume_data,   // shared bus; gated by which tx_consume_* is set

    // Local RX consumption (pulses when we accept a received TLP of that type).
    input  wire       rx_consume_p, rx_consume_np, rx_consume_cpl,
    input  wire [11:0] rx_consume_data,

    // Gating: may tl_requester start a TLP of this type right now?
    input  wire       req_valid,
    input  wire [1:0] req_type,       // 0=Posted, 1=Non-Posted, 2=Completion
    input  wire [11:0] req_data_need, // 0 for header-only TLPs
    output wire        req_grant,

    output wire [1:0]  fc_state,
    output wire        fc_active,

    output wire [7:0]  adv_hdr_p,  output wire [11:0] adv_data_p,
    output wire [7:0]  adv_hdr_np, output wire [11:0] adv_data_np,
    output wire [7:0]  adv_hdr_cpl, output wire [11:0] adv_data_cpl
);

  localparam FC_INIT1 = 2'b00, FC_INIT2 = 2'b01, FC_ACTIVE = 2'b10;

  wire got_init1_p, got_init2_p, got_init1_np, got_init2_np, got_init1_cpl, got_init2_cpl;
  wire [7:0]  tx_avail_hdr_p,  tx_avail_hdr_np,  tx_avail_hdr_cpl;
  wire [11:0] tx_avail_data_p, tx_avail_data_np, tx_avail_data_cpl;

  fc_credit_ctr #(.HDR_W(8), .DATA_W(12)) ctr_p (
      .clk(clk), .rst_n(rst_n),
      .init1_valid(rx_initfc1_p), .init1_hdr(rx_hdr_fc), .init1_data(rx_data_fc),
      .init2_valid(rx_initfc2_p), .init2_hdr(rx_hdr_fc), .init2_data(rx_data_fc),
      .updatefc_valid(rx_updatefc_p), .updatefc_hdr(rx_hdr_fc), .updatefc_data(rx_data_fc),
      .tx_consume_valid(tx_consume_p), .tx_consume_hdr(8'h1), .tx_consume_data(tx_consume_data),
      .rx_consume_valid(rx_consume_p), .rx_consume_hdr(8'h1), .rx_consume_data(rx_consume_data),
      .got_init1(got_init1_p), .got_init2(got_init2_p),
      .tx_avail_hdr(tx_avail_hdr_p), .tx_avail_data(tx_avail_data_p),
      .rx_consumed_hdr(adv_hdr_p), .rx_consumed_data(adv_data_p)
  );

  fc_credit_ctr #(.HDR_W(8), .DATA_W(12)) ctr_np (
      .clk(clk), .rst_n(rst_n),
      .init1_valid(rx_initfc1_np), .init1_hdr(rx_hdr_fc), .init1_data(rx_data_fc),
      .init2_valid(rx_initfc2_np), .init2_hdr(rx_hdr_fc), .init2_data(rx_data_fc),
      .updatefc_valid(rx_updatefc_np), .updatefc_hdr(rx_hdr_fc), .updatefc_data(rx_data_fc),
      .tx_consume_valid(tx_consume_np), .tx_consume_hdr(8'h1), .tx_consume_data(tx_consume_data),
      .rx_consume_valid(rx_consume_np), .rx_consume_hdr(8'h1), .rx_consume_data(rx_consume_data),
      .got_init1(got_init1_np), .got_init2(got_init2_np),
      .tx_avail_hdr(tx_avail_hdr_np), .tx_avail_data(tx_avail_data_np),
      .rx_consumed_hdr(adv_hdr_np), .rx_consumed_data(adv_data_np)
  );

  fc_credit_ctr #(.HDR_W(8), .DATA_W(12)) ctr_cpl (
      .clk(clk), .rst_n(rst_n),
      .init1_valid(rx_initfc1_cpl), .init1_hdr(rx_hdr_fc), .init1_data(rx_data_fc),
      .init2_valid(rx_initfc2_cpl), .init2_hdr(rx_hdr_fc), .init2_data(rx_data_fc),
      .updatefc_valid(rx_updatefc_cpl), .updatefc_hdr(rx_hdr_fc), .updatefc_data(rx_data_fc),
      .tx_consume_valid(tx_consume_cpl), .tx_consume_hdr(8'h1), .tx_consume_data(tx_consume_data),
      .rx_consume_valid(rx_consume_cpl), .rx_consume_hdr(8'h1), .rx_consume_data(rx_consume_data),
      .got_init1(got_init1_cpl), .got_init2(got_init2_cpl),
      .tx_avail_hdr(tx_avail_hdr_cpl), .tx_avail_data(tx_avail_data_cpl),
      .rx_consumed_hdr(adv_hdr_cpl), .rx_consumed_data(adv_data_cpl)
  );

  // ---------------- FC_INIT1 / FC_INIT2 / FC_ACTIVE ----------------
  reg [1:0] state;
  assign fc_state = state;
  assign fc_active = (state == FC_ACTIVE);

  wire all_init1_seen = got_init1_p && got_init1_np && got_init1_cpl;
  wire all_init2_seen = got_init2_p && got_init2_np && got_init2_cpl;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= FC_INIT1;
    end else begin
      case (state)
        FC_INIT1: if (all_init1_seen) state <= FC_INIT2;
        FC_INIT2: if (all_init2_seen) state <= FC_ACTIVE;
        FC_ACTIVE: ; // stays; UpdateFC keeps credits current, no state change
        default: state <= FC_INIT1;
      endcase
    end
  end

  // ---------------- request gating ----------------
  // README "Gating": tl_requester may only start a TLP when the credit for
  // its type covers the entire TLP; partial transmission is never started.
  reg grant_hdr, grant_data;
  always @* begin
    case (req_type)
      2'd0: begin grant_hdr = (tx_avail_hdr_p  != 8'h0); grant_data = (tx_avail_data_p  >= req_data_need); end
      2'd1: begin grant_hdr = (tx_avail_hdr_np != 8'h0); grant_data = (tx_avail_data_np >= req_data_need); end
      2'd2: begin grant_hdr = (tx_avail_hdr_cpl != 8'h0); grant_data = (tx_avail_data_cpl >= req_data_need); end
      default: begin grant_hdr = 1'b0; grant_data = 1'b0; end
    endcase
  end

  assign req_grant = req_valid && fc_active && grant_hdr && grant_data;

endmodule
