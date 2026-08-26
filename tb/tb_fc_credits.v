`timescale 1ns/1ps

// Self-checking, directed TB for fc_credits. The per-type arithmetic is
// already exhaustively golden-model-verified in tb_fc_credit_ctr; this TB
// covers what's unique to the wrapper: the FC_INIT1/INIT2/ACTIVE state
// machine, P/NP/CPL event routing, and request gating.
module tb_fc_credits;

  reg clk = 1'b0;
  reg rst_n;
  always #5 clk = ~clk;

  reg rx_initfc1_p, rx_initfc1_np, rx_initfc1_cpl;
  reg rx_initfc2_p, rx_initfc2_np, rx_initfc2_cpl;
  reg rx_updatefc_p, rx_updatefc_np, rx_updatefc_cpl;
  reg [7:0] rx_hdr_fc;
  reg [11:0] rx_data_fc;

  reg tx_consume_p, tx_consume_np, tx_consume_cpl;
  reg [11:0] tx_consume_data;
  reg rx_consume_p, rx_consume_np, rx_consume_cpl;
  reg [11:0] rx_consume_data;

  reg req_valid;
  reg [1:0] req_type;
  reg [11:0] req_data_need;
  wire req_grant;

  wire [1:0] fc_state;
  wire fc_active;
  wire [7:0] adv_hdr_p, adv_hdr_np, adv_hdr_cpl;
  wire [11:0] adv_data_p, adv_data_np, adv_data_cpl;

  fc_credits dut (
      .clk(clk), .rst_n(rst_n),
      .rx_initfc1_p(rx_initfc1_p), .rx_initfc1_np(rx_initfc1_np), .rx_initfc1_cpl(rx_initfc1_cpl),
      .rx_initfc2_p(rx_initfc2_p), .rx_initfc2_np(rx_initfc2_np), .rx_initfc2_cpl(rx_initfc2_cpl),
      .rx_updatefc_p(rx_updatefc_p), .rx_updatefc_np(rx_updatefc_np), .rx_updatefc_cpl(rx_updatefc_cpl),
      .rx_hdr_fc(rx_hdr_fc), .rx_data_fc(rx_data_fc),
      .tx_consume_p(tx_consume_p), .tx_consume_np(tx_consume_np), .tx_consume_cpl(tx_consume_cpl),
      .tx_consume_data(tx_consume_data),
      .rx_consume_p(rx_consume_p), .rx_consume_np(rx_consume_np), .rx_consume_cpl(rx_consume_cpl),
      .rx_consume_data(rx_consume_data),
      .req_valid(req_valid), .req_type(req_type), .req_data_need(req_data_need), .req_grant(req_grant),
      .fc_state(fc_state), .fc_active(fc_active),
      .adv_hdr_p(adv_hdr_p), .adv_data_p(adv_data_p),
      .adv_hdr_np(adv_hdr_np), .adv_data_np(adv_data_np),
      .adv_hdr_cpl(adv_hdr_cpl), .adv_data_cpl(adv_data_cpl)
  );

  integer pass, fail;

  task clear_inputs;
    begin
      rx_initfc1_p=0; rx_initfc1_np=0; rx_initfc1_cpl=0;
      rx_initfc2_p=0; rx_initfc2_np=0; rx_initfc2_cpl=0;
      rx_updatefc_p=0; rx_updatefc_np=0; rx_updatefc_cpl=0;
      rx_hdr_fc=0; rx_data_fc=0;
      tx_consume_p=0; tx_consume_np=0; tx_consume_cpl=0; tx_consume_data=0;
      rx_consume_p=0; rx_consume_np=0; rx_consume_cpl=0; rx_consume_data=0;
      req_valid=0; req_type=0; req_data_need=0;
    end
  endtask

  task tick; begin @(posedge clk); #1; end endtask

  task send_init1;
    input [1:0] which; // 0=P,1=NP,2=CPL
    input [7:0] hdr; input [11:0] data;
    begin
      clear_inputs();
      case (which)
        2'd0: rx_initfc1_p = 1'b1;
        2'd1: rx_initfc1_np = 1'b1;
        default: rx_initfc1_cpl = 1'b1;
      endcase
      rx_hdr_fc = hdr; rx_data_fc = data;
      tick();
      clear_inputs();
    end
  endtask

  task send_init2;
    input [1:0] which;
    input [7:0] hdr; input [11:0] data;
    begin
      clear_inputs();
      case (which)
        2'd0: rx_initfc2_p = 1'b1;
        2'd1: rx_initfc2_np = 1'b1;
        default: rx_initfc2_cpl = 1'b1;
      endcase
      rx_hdr_fc = hdr; rx_data_fc = data;
      tick();
      clear_inputs();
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

  initial begin
`ifdef DUMP_WAVE
    $dumpfile("tb_fc_credits.vcd");
    $dumpvars(0, tb_fc_credits);
`endif

    pass = 0; fail = 0;
    clear_inputs();
    rst_n = 1'b0;
    tick(); tick();
    rst_n = 1'b1;
    tick();

    check("state starts FC_INIT1", fc_state, 2'b00);
    check("not active before init", fc_active, 1'b0);

    // Gating must refuse even a trivially-satisfiable request before FC_ACTIVE.
    clear_inputs();
    req_valid = 1'b1; req_type = 2'd0; req_data_need = 12'd0;
    tick();
    check("no grant before FC_ACTIVE", req_grant, 1'b0);
    clear_inputs();

    // Only two of three InitFC1 types: must stay in FC_INIT1.
    send_init1(2'd0, 8'd20, 12'd100);   // P
    send_init1(2'd1, 8'd20, 12'd100);   // NP
    check("still FC_INIT1 with 2/3 seen", fc_state, 2'b00);
    send_init1(2'd2, 8'd20, 12'd100);   // CPL: now all three seen
    tick();
    check("FC_INIT2 after all InitFC1 seen", fc_state, 2'b01);

    send_init2(2'd0, 8'd20, 12'd100);
    send_init2(2'd1, 8'd20, 12'd100);
    check("still FC_INIT2 with 2/3 seen", fc_state, 2'b01);
    send_init2(2'd2, 8'd20, 12'd100);
    tick();
    check("FC_ACTIVE after all InitFC2 seen", fc_state, 2'b10);
    check("fc_active asserted", fc_active, 1'b1);

    // Peer advertised 20 header / 100 data credits per type, none consumed yet.
    clear_inputs();
    req_valid = 1'b1; req_type = 2'd0; req_data_need = 12'd50;  // Posted, well within budget
    tick();
    check("grant: within budget", req_grant, 1'b1);
    clear_inputs();

    req_valid = 1'b1; req_type = 2'd0; req_data_need = 12'd101;  // exceeds 100 data credits
    tick();
    check("no grant: exceeds data credit", req_grant, 1'b0);
    clear_inputs();

    // Consume all header credit for NP, then a header-only NP request must be denied.
    tx_consume_np = 1'b1; tx_consume_data = 12'd0;
    repeat (20) begin
      tick();
    end
    clear_inputs();
    req_valid = 1'b1; req_type = 2'd1; req_data_need = 12'd0;
    tick();
    check("no grant: header credit exhausted", req_grant, 1'b0);
    clear_inputs();

    // CPL type is untouched: still grantable.
    req_valid = 1'b1; req_type = 2'd2; req_data_need = 12'd10;
    tick();
    check("CPL still grantable, unaffected by NP exhaustion", req_grant, 1'b1);
    clear_inputs();

    // Type routing: an rx_consume on P must not move NP's/CPL's advertised value.
    rx_consume_p = 1'b1; rx_consume_data = 12'd7;
    tick();
    clear_inputs();
    check("adv_hdr_p advanced", adv_hdr_p, 8'd1);
    check("adv_data_p advanced", adv_data_p, 12'd7);
    check("adv_hdr_np untouched by P consume", adv_hdr_np, 8'd0);
    check("adv_hdr_cpl untouched by P consume", adv_hdr_cpl, 8'd0);

    $display("pass=%0d fail=%0d", pass, fail);
    if (fail != 0) $fatal(1, "tb_fc_credits: %0d checks failed", fail);
    $finish;
  end

endmodule
