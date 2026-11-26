`timescale 1ns/1ps
`include "tlp_defs.vh"
`include "dllp_defs.vh"

// One PCIe endpoint: dl_tx/dl_rx + tl_requester/tl_completer + tag_table +
// cfg_space + bar_decode, wired together. README Phase 6 scope: "Top-level
// integration and back-to-back link test" -- two instances of this module,
// cross-connected PL-to-PL, are the loopback (see tb_pcie_loopback.v).
//
// Deliberate scope cuts for this integration (each already independently
// verified in isolation elsewhere, not silently skipped):
//  - fc_credits is NOT instantiated here. Its InitFC1/InitFC2 handshake and
//    ongoing UpdateFC generation are themselves a full FSM's worth of new
//    work, comparable in size to everything else in this module combined.
//    fc_req_grant is tied high in tl_requester/tl_completer instead --
//    fc_credits' own counting/gating logic is exhaustively verified by
//    tb_fc_credit_ctr and tb_fc_credits.
//  - Only 32-bit-addressed MemRd32/MemWr32/Cpl/CplD flow over the link
//    (matching tl_requester/tl_completer's own documented scope): headers
//    are always exactly 3 DW, which is what makes the RX header
//    accumulator below a fixed 3-beat collector rather than a general one.
//  - No CfgRd0/CfgWr0 over the link: cfg_space is configured through its
//    local port only (README's own "separate from CfgRd0/CfgWr0 arriving
//    over the link" caller), which tb_cfg_space already covers.
module pcie_ep_top (
    input  wire clk,
    input  wire rst_n,

    // Command interface (drives tl_requester).
    input  wire        cmd_valid,
    output wire         cmd_ready,
    input  wire        cmd_is_write,
    input  wire [31:0] cmd_addr,
    input  wire [31:0] cmd_wdata,
    output wire         cpl_valid,
    output wire [31:0]  cpl_data,
    output wire         cpl_error,

    // Local config-space access (bring-up: Command register, BAR0).
    input  wire        cfg_req_valid,
    input  wire        cfg_req_write,
    input  wire [5:0]  cfg_req_reg,
    input  wire [3:0]  cfg_req_be,
    input  wire [31:0] cfg_req_wdata,
    output wire [31:0]  cfg_req_rdata,

    // PL byte stream (DATA_W=8), cross-connected between two instances.
    output wire        pl_tx_valid,
    output wire [7:0]  pl_tx_data,
    output wire        pl_tx_sop,
    output wire        pl_tx_eop,
    output wire        pl_tx_is_dllp,
    input  wire        pl_tx_ready,

    input  wire        pl_rx_valid,
    input  wire [7:0]  pl_rx_data,
    input  wire        pl_rx_sop,
    input  wire        pl_rx_eop,
    input  wire        pl_rx_is_dllp,
    output wire        pl_rx_ready
);

  localparam TAG_BITS = 3;
  localparam NUM_TAGS = (1 << TAG_BITS);

  // ---------------- config space ----------------
  wire mem_space_en, bus_master_en;
  wire [31:0] bar0_base;
  cfg_space u_cfg (
      .clk(clk), .rst_n(rst_n),
      .cfg_req_valid(cfg_req_valid), .cfg_req_write(cfg_req_write),
      .cfg_req_reg(cfg_req_reg), .cfg_req_be(cfg_req_be),
      .cfg_req_wdata(cfg_req_wdata), .cfg_req_rdata(cfg_req_rdata),
      .cfg_req_rvalid(), .mem_space_en(mem_space_en), .bus_master_en(bus_master_en),
      .bar0_base(bar0_base),
      .set_master_data_parity_err(1'b0), .set_signaled_target_abort(1'b0),
      .set_received_master_abort(1'b0)
  );

  // ---------------- shared sequence counter ----------------
  reg [11:0] next_transmit_seq;
  wire req_consumed_seq, cmp_consumed_seq;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) next_transmit_seq <= 12'h0;
    else if (req_consumed_seq || cmp_consumed_seq) next_transmit_seq <= next_transmit_seq + 12'h1;
  end

  // ---------------- replay buffer ----------------
  wire rb_wr_start;
  wire [11:0] rb_wr_seq;
  wire rb_wr_beat_valid;
  wire [7:0] rb_wr_beat_data;
  wire rb_wr_beat_last;
  wire rb_replay_active, rb_replay_beat_valid, rb_replay_beat_last;
  wire [7:0] rb_replay_beat_data;
  wire [11:0] rb_replay_seq;
  wire rb_ack_valid;
  wire [11:0] rb_ack_seq;
  wire rb_nak_valid;
  wire [11:0] rb_nak_seq;

  replay_buffer #(.DATA_W(8), .REPLAY_DEPTH(8), .MAX_BEATS(32), .REPLAY_TIMEOUT(3000)) u_rb (
      .clk(clk), .rst_n(rst_n),
      .wr_start(rb_wr_start), .wr_seq(rb_wr_seq), .wr_beat_valid(rb_wr_beat_valid),
      .wr_beat_data(rb_wr_beat_data), .wr_beat_last(rb_wr_beat_last), .full(),
      .ack_valid(rb_ack_valid), .ack_seq(rb_ack_seq),
      .nak_valid(rb_nak_valid), .nak_seq(rb_nak_seq),
      .replay_active(rb_replay_active), .replay_beat_valid(rb_replay_beat_valid),
      .replay_beat_data(rb_replay_beat_data), .replay_beat_last(rb_replay_beat_last),
      .replay_seq(rb_replay_seq), .replay_done(),
      .timeout(), .link_status_error()
  );

  // ---------------- TX arbiter: completer gets priority over requester ----------------
  wire reqr_tx_valid, reqr_tx_last;
  wire [31:0] reqr_tx_dw;
  wire cmpl_tx_valid, cmpl_tx_last;
  wire [31:0] cmpl_tx_dw;
  wire tl_tx_ready;

  wire sel_completer = cmpl_tx_valid;
  wire tl_tx_valid = sel_completer ? cmpl_tx_valid : reqr_tx_valid;
  wire [31:0] tl_tx_dw = sel_completer ? cmpl_tx_dw : reqr_tx_dw;
  wire tl_tx_last = sel_completer ? cmpl_tx_last : reqr_tx_last;
  wire reqr_tx_ready = tl_tx_ready && !sel_completer;
  wire cmpl_tx_ready = tl_tx_ready && sel_completer;

  // ---------------- DLLP TX: Ack/Nak only (see scope note above) ----------------
  wire ack_pending, nak_pending;
  wire [11:0] ack_seq, nak_seq;
  wire dllp_tx_req = ack_pending || nak_pending;
  wire [3:0] dllp_tx_kind = nak_pending ? `DLLP_NAK : `DLLP_ACK;
  wire [11:0] dllp_tx_ack_nak_seq = nak_pending ? nak_seq : ack_seq;
  wire dllp_tx_ready;

  // ---------------- dl_tx / dl_rx ----------------
  dl_tx u_dl_tx (
      .clk(clk), .rst_n(rst_n),
      .tl_tx_valid(tl_tx_valid), .tl_tx_dw(tl_tx_dw), .tl_tx_last(tl_tx_last),
      .tl_tx_ready(tl_tx_ready), .tl_tx_seq(next_transmit_seq),
      .dllp_tx_req(dllp_tx_req), .dllp_tx_kind(dllp_tx_kind),
      .dllp_tx_ack_nak_seq(dllp_tx_ack_nak_seq), .dllp_tx_hdr_fc(8'h0), .dllp_tx_data_fc(12'h0),
      .dllp_tx_ready(dllp_tx_ready),
      .rb_wr_start(rb_wr_start), .rb_wr_seq(rb_wr_seq),
      .rb_wr_beat_valid(rb_wr_beat_valid), .rb_wr_beat_data(rb_wr_beat_data),
      .rb_wr_beat_last(rb_wr_beat_last),
      .rb_replay_active(rb_replay_active), .rb_replay_beat_valid(rb_replay_beat_valid),
      .rb_replay_beat_data(rb_replay_beat_data), .rb_replay_beat_last(rb_replay_beat_last),
      .pl_tx_valid(pl_tx_valid), .pl_tx_data(pl_tx_data), .pl_tx_sop(pl_tx_sop),
      .pl_tx_eop(pl_tx_eop), .pl_tx_is_dllp(pl_tx_is_dllp), .pl_tx_ready(pl_tx_ready)
  );

  wire tl_rx_valid, tl_rx_last;
  wire [31:0] tl_rx_dw;
  wire dllp_rx_valid;
  wire [3:0] dllp_rx_kind;
  wire [11:0] dllp_rx_ack_nak_seq;

  dl_rx #(.MAX_BYTES(300)) u_dl_rx (
      .clk(clk), .rst_n(rst_n),
      .pl_rx_valid(pl_rx_valid), .pl_rx_data(pl_rx_data),
      .pl_rx_sop(pl_rx_sop), .pl_rx_eop(pl_rx_eop), .pl_rx_is_dllp(pl_rx_is_dllp),
      .pl_rx_ready(pl_rx_ready),
      .tl_rx_valid(tl_rx_valid), .tl_rx_dw(tl_rx_dw), .tl_rx_last(tl_rx_last),
      .dllp_rx_valid(dllp_rx_valid), .dllp_rx_kind(dllp_rx_kind),
      .dllp_rx_malformed(), .dllp_rx_ack_nak_seq(dllp_rx_ack_nak_seq),
      .dllp_rx_hdr_fc(), .dllp_rx_data_fc(),
      .dllp_rx_crc_bad(),
      .ack_pending(ack_pending), .ack_seq(ack_seq),
      .nak_pending(nak_pending), .nak_seq(nak_seq),
      .bad_lcrc(), .malformed_tlp()
  );

  // Received Ack/Nak DLLPs free/replay the local replay_buffer.
  assign rb_ack_valid = dllp_rx_valid && (dllp_rx_kind == `DLLP_ACK);
  assign rb_ack_seq = dllp_rx_ack_nak_seq;
  assign rb_nak_valid = dllp_rx_valid && (dllp_rx_kind == `DLLP_NAK);
  assign rb_nak_seq = dllp_rx_ack_nak_seq;

  // ---------------- RX header accumulator + shared tlp_parse ----------------
  // Two-stage pipeline: stage 1 collects the fixed 3 header DWs (32-bit-only
  // scope: MemRd32/MemWr32/Cpl/CplD are always 3DW) and the one optional
  // payload DW, flagging when each completes; stage 2 dispatches one cycle
  // later, since tlp_parse's combinational outputs only reflect rx_dw0..2
  // after the register write that completed the header has taken effect.
  reg [1:0] rx_hdr_cnt;
  reg [31:0] rx_dw0, rx_dw1, rx_dw2;
  reg rx_have_hdr;          // stage 1: header collected, waiting on a payload DW
  reg header_just_completed, header_completed_no_payload;
  reg header_is_cpl;   // routes an arriving payload DW to tl_requester (CplD
                        // data) vs tl_completer (write data); rx_req_kind_r
                        // alone can't distinguish this since it's never
                        // written on the Cpl/CplD path.
  reg payload_just_arrived;
  reg [31:0] rx_payload_dw;

  wire [31:0] parse_dw3 = 32'h0;  // 32-bit-only scope: never a 4th header DW
  wire [2:0] p_kind;
  wire [63:0] p_addr;
  wire [15:0] p_requester_id;
  wire [7:0] p_tag;
  wire [2:0] p_cpl_status;
  wire p_malformed;
  wire [2:0] p_hdr_len_dw;
  wire [9:0] p_len_dw_unused;
  wire [3:0] p_first_be_unused, p_last_be_unused;
  wire [7:0] p_cfg_bus_unused;
  wire [4:0] p_cfg_dev_unused;
  wire [2:0] p_cfg_func_unused;
  wire [3:0] p_cfg_ext_reg_unused;
  wire [5:0] p_cfg_reg_unused;
  wire [15:0] p_cpl_completer_id_unused;
  wire p_cpl_bcm_unused;
  wire [11:0] p_cpl_byte_count_unused;
  wire [15:0] p_cpl_requester_id_unused;
  wire [6:0] p_cpl_lower_addr_unused;

  tlp_parse u_parse (
      .dw0(rx_dw0), .dw1(rx_dw1), .dw2(rx_dw2), .dw3(parse_dw3),
      .kind(p_kind), .addr(p_addr), .requester_id(p_requester_id), .tag(p_tag),
      .len_dw(p_len_dw_unused), .first_be(p_first_be_unused), .last_be(p_last_be_unused),
      .cfg_bus(p_cfg_bus_unused), .cfg_dev(p_cfg_dev_unused), .cfg_func(p_cfg_func_unused),
      .cfg_ext_reg(p_cfg_ext_reg_unused), .cfg_reg(p_cfg_reg_unused),
      .cpl_completer_id(p_cpl_completer_id_unused), .cpl_status(p_cpl_status),
      .cpl_bcm(p_cpl_bcm_unused), .cpl_byte_count(p_cpl_byte_count_unused),
      .cpl_requester_id(p_cpl_requester_id_unused), .cpl_lower_addr(p_cpl_lower_addr_unused),
      .hdr_len_dw(p_hdr_len_dw), .malformed(p_malformed)
  );

  reg rx_cpl_valid, rx_req_valid, rx_req_wdata_valid;
  reg [2:0] rx_req_kind_r;
  reg [31:0] rx_req_addr_r, rx_req_wdata_r;
  reg [7:0] rx_tag_r;
  reg [15:0] rx_requester_id_r;
  reg [31:0] rx_cpl_data_r;
  reg [2:0] rx_cpl_status_r;

  // Stage 1: collect.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_hdr_cnt <= 2'd0;
      rx_have_hdr <= 1'b0;
      header_just_completed <= 1'b0;
      header_completed_no_payload <= 1'b0;
      payload_just_arrived <= 1'b0;
    end else begin
      header_just_completed <= 1'b0;
      payload_just_arrived <= 1'b0;

      if (tl_rx_valid) begin
        if (!rx_have_hdr) begin
          case (rx_hdr_cnt)
            2'd0: rx_dw0 <= tl_rx_dw;
            2'd1: rx_dw1 <= tl_rx_dw;
            default: rx_dw2 <= tl_rx_dw;
          endcase
          if (rx_hdr_cnt == 2'd2) begin
            header_just_completed <= 1'b1;
            header_completed_no_payload <= tl_rx_last;
            rx_have_hdr <= !tl_rx_last;  // only wait for a payload if one is coming
            rx_hdr_cnt <= 2'd0;
          end else begin
            rx_hdr_cnt <= rx_hdr_cnt + 2'd1;
          end
        end else begin
          rx_payload_dw <= tl_rx_dw;
          payload_just_arrived <= 1'b1;
          rx_have_hdr <= 1'b0;
        end
      end
    end
  end

  // Stage 2: dispatch, one cycle after stage 1 (so rx_dw0..2 -> tlp_parse
  // has settled for header_just_completed, and rx_req_kind_r is already
  // stable from the earlier header cycle for payload_just_arrived).
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_cpl_valid <= 1'b0;
      rx_req_valid <= 1'b0;
      rx_req_wdata_valid <= 1'b0;
      rx_req_kind_r <= 3'd0;
      rx_req_addr_r <= 32'h0;
      rx_tag_r <= 8'h0;
      rx_requester_id_r <= 16'h0;
      rx_cpl_status_r <= 3'b0;
      header_is_cpl <= 1'b0;
    end else begin
      rx_cpl_valid <= 1'b0;
      rx_req_valid <= 1'b0;
      rx_req_wdata_valid <= 1'b0;

      if (header_just_completed) begin
        header_is_cpl <= (p_kind == `TLP_CPL || p_kind == `TLP_CPLD);
        if (p_kind == `TLP_CPL || p_kind == `TLP_CPLD) begin
          rx_tag_r <= p_tag;
          rx_cpl_status_r <= p_cpl_status;
          if (header_completed_no_payload) begin
            rx_cpl_valid <= 1'b1;   // Cpl (no data): dispatch now
            rx_cpl_data_r <= 32'h0;
          end
        end else begin
          rx_req_kind_r <= p_kind;
          rx_req_addr_r <= p_addr[31:0];
          rx_tag_r <= p_tag;
          rx_requester_id_r <= p_requester_id;
          // Dispatch rx_req_valid on every header completion, not just the
          // no-payload case: tl_completer's S_IDLE uses rx_req_valid to
          // decide whether to move to S_WRITE and wait for the payload
          // (MemWr32) or go straight to S_FC (MemRd32) -- it needs to see
          // this pulse for MemWr32 too, not just when there's no payload.
          // Missing this for the payload case meant tl_completer never left
          // S_IDLE for a write, and the write silently never reached memory
          // (caught by tb_pcie_loopback checking ep1's memory directly,
          // not just that ep0 reported no error).
          rx_req_valid <= 1'b1;
        end
      end else if (payload_just_arrived) begin
        if (header_is_cpl) begin
          rx_cpl_data_r <= rx_payload_dw;
          rx_cpl_valid <= 1'b1;
        end else begin
          rx_req_wdata_r <= rx_payload_dw;
          rx_req_wdata_valid <= 1'b1;
        end
      end
    end
  end

  wire [31:0] rx_cpl_data = rx_cpl_data_r;

  // ---------------- tag_table ----------------
  wire [TAG_BITS-1:0] tag_alloc_tag, tag_free_tag;
  wire tag_alloc_tag_valid, tag_free_pulse, tag_free_is_timeout;
  wire tag_alloc_valid;
  wire [11:0] tag_alloc_expected_bytes;
  wire tag_cpl_valid;
  wire [TAG_BITS-1:0] tag_cpl_tag;
  wire [11:0] tag_cpl_byte_count;

  tag_table #(.NUM_TAGS(NUM_TAGS), .CPL_TIMEOUT(3000)) u_tags (
      .clk(clk), .rst_n(rst_n),
      .alloc_valid(tag_alloc_valid), .alloc_expected_bytes(tag_alloc_expected_bytes),
      .alloc_tag(tag_alloc_tag), .alloc_tag_valid(tag_alloc_tag_valid),
      .cpl_valid(tag_cpl_valid), .cpl_tag(tag_cpl_tag), .cpl_byte_count(tag_cpl_byte_count),
      .free_pulse(tag_free_pulse), .free_tag(tag_free_tag), .free_is_timeout(tag_free_is_timeout)
  );

  // ---------------- tl_requester / tl_completer ----------------
  tl_requester #(.TAG_BITS(TAG_BITS)) u_requester (
      .clk(clk), .rst_n(rst_n),
      .cmd_valid(cmd_valid), .cmd_is_write(cmd_is_write), .cmd_addr(cmd_addr),
      .cmd_wdata(cmd_wdata), .cmd_ready(cmd_ready),
      .cpl_valid(cpl_valid), .cpl_data(cpl_data), .cpl_error(cpl_error),
      .tx_req_valid(reqr_tx_valid), .tx_req_dw(reqr_tx_dw), .tx_req_last(reqr_tx_last),
      .tx_req_ready(reqr_tx_ready),
      .next_transmit_seq(next_transmit_seq), .consumed_seq(req_consumed_seq),
      .fc_req_valid(), .fc_req_type(), .fc_req_data_need(), .fc_req_grant(1'b1),
      .tag_alloc_valid(tag_alloc_valid), .tag_alloc_expected_bytes(tag_alloc_expected_bytes),
      .tag_alloc_tag(tag_alloc_tag), .tag_alloc_tag_valid(tag_alloc_tag_valid),
      .tag_free_pulse(tag_free_pulse), .tag_free_tag(tag_free_tag),
      .tag_free_is_timeout(tag_free_is_timeout),
      .tag_cpl_valid(tag_cpl_valid), .tag_cpl_tag(tag_cpl_tag), .tag_cpl_byte_count(tag_cpl_byte_count),
      .rx_cpl_valid(rx_cpl_valid), .rx_cpl_tag(rx_tag_r), .rx_cpl_status(rx_cpl_status_r),
      .rx_cpl_data(rx_cpl_data)
  );

  tl_completer #(.MEM_WORDS(256)) u_completer (
      .clk(clk), .rst_n(rst_n),
      .rx_req_valid(rx_req_valid), .rx_req_kind(rx_req_kind_r), .rx_req_addr(rx_req_addr_r),
      .rx_req_tag(rx_tag_r), .rx_req_requester_id(rx_requester_id_r),
      .rx_req_wdata_valid(rx_req_wdata_valid), .rx_req_wdata(rx_req_wdata_r),
      .mem_space_en(mem_space_en), .bar0_base(bar0_base),
      .tx_req_valid(cmpl_tx_valid), .tx_req_dw(cmpl_tx_dw), .tx_req_last(cmpl_tx_last),
      .tx_req_ready(cmpl_tx_ready),
      .next_transmit_seq(next_transmit_seq), .consumed_seq(cmp_consumed_seq),
      .fc_req_valid(), .fc_req_type(), .fc_req_data_need(), .fc_req_grant(1'b1)
  );

endmodule
