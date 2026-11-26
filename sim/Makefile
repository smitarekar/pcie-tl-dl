# pcie-tl-dl simulation and lint
#
# Targets:
#   make sim    build and run every self-checking testbench, non-zero exit on failure
#   make wave   same, with waveform dumping enabled (writes sim/<tb>.vcd)
#   make lint   verilator --lint-only over rtl/
#   make clean
#
# Each entry in MODULES names a unit <m> with rtl/<m>.v and tb/tb_<m>.v.
# Phases append to this list.

.PHONY: sim wave lint clean

ROOT := ..
IVFLAGS := -g2012 -Wall -Irtl
# -Wno-MULTITOP: rtl/*.v is linted as a flat module set. pcie_ep_top is a
#   real top level now, but nothing in rtl/*.v itself instantiates it (only
#   tb/tb_pcie_loopback.v does), so verilator still sees multiple un-
#   instantiated roots in a lint-only pass over rtl/ alone.
# -Wno-UNUSEDSIGNAL: several ports carry spec-Reserved bits (e.g. the DW-aligned
#   low address bits) that are intentionally never read, not dead-code bugs.
# -Wno-PINCONNECTEMPTY: pcie_ep_top deliberately leaves several submodule
#   outputs unconnected -- status/monitoring signals this integration scope
#   doesn't consume (e.g. fc_credits is bypassed entirely, see its header
#   comment), not accidentally-dropped ones.
VLFLAGS := --lint-only -Wall --timing -Irtl -Wno-MULTITOP -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY

# Phase 2: TLP pack/unpack.
# Phase 3: LCRC, sequence numbering, replay buffer.
# Phase 4: flow control credits.
# Phase 5: configuration space, BAR decode.
# Phase 6: CRC-16 + DLLP pack/unpack, DL layer (dl_tx/dl_rx), tag table,
# tl_requester/tl_completer/pcie_ep_top, two-endpoint loopback. tb_dl_datapath
# and tb_pcie_loopback are integration TBs with no matching single rtl/ file.
MODULES := tlp_format tlp_parse lcrc replay_buffer rx_seq_check fc_credit_ctr fc_credits cfg_space bar_decode crc16 dllp_format dllp_parse dl_datapath tag_table pcie_loopback wire_kat

# Every module's testbench compiles against all of rtl/*.v rather than just
# rtl/<m>.v, so a TB whose DUT instantiates other modules (e.g. fc_credits
# instantiating fc_credit_ctr) doesn't need per-module dependency tracking.
# The extra, unrelated modules become additional un-driven simulation roots
# with no testbench of their own -- harmless: they have no initial/always
# block to call $finish or produce output, so they never affect the one real
# testbench's pass/fail result.

VVP_DIR := .

sim:
	@if [ -z "$(MODULES)" ]; then \
	  echo "no modules registered yet (phase 1 is spec + diagrams only)"; \
	  echo "nothing to simulate"; \
	else \
	  fail=0; \
	  for m in $(MODULES); do \
	    echo "=== $$m ==="; \
	    ( cd $(ROOT) && iverilog $(IVFLAGS) -o sim/tb_$$m.vvp rtl/*.v tb/tb_$$m.v && vvp sim/tb_$$m.vvp ) \
	      || fail=1; \
	  done; \
	  if [ $$fail -ne 0 ]; then echo "FAIL: one or more testbenches failed"; exit 1; fi; \
	  echo "PASS: all testbenches passed"; \
	fi

wave:
	@if [ -z "$(MODULES)" ]; then \
	  echo "no modules registered yet (phase 1 is spec + diagrams only)"; \
	else \
	  fail=0; \
	  for m in $(MODULES); do \
	    echo "=== $$m (wave) ==="; \
	    ( cd $(ROOT) && iverilog $(IVFLAGS) -DDUMP_WAVE -o sim/tb_$$m.vvp rtl/*.v tb/tb_$$m.v && vvp sim/tb_$$m.vvp ) \
	      || fail=1; \
	  done; \
	  if [ $$fail -ne 0 ]; then echo "FAIL: one or more testbenches failed"; exit 1; fi; \
	  echo "waveforms written to sim/*.vcd"; \
	fi

lint:
	@if [ -z "$$(ls $(ROOT)/rtl/*.v 2>/dev/null)" ]; then \
	  echo "no RTL yet (phase 1 is spec + diagrams only)"; \
	else \
	  cd $(ROOT) && verilator $(VLFLAGS) rtl/*.v && echo "lint clean"; \
	fi

clean:
	rm -f *.vvp *.vcd *.fst
	rm -rf obj_dir
