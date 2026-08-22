# pcie-tl-dl simulation and lint
#
# Targets:
#   make sim    build and run every self-checking testbench, non-zero exit on failure
#   make wave   same, with waveform dumping enabled (writes sim/<tb>.vcd)
#   make lint   verilator --lint-only over rtl/
#   make clean
#
# Each entry in MODULES names a unit <m> with rtl/<m>.v and tb/tb_<m>.v.
# Phases append to this list. Empty until phase 2 lands.

.PHONY: sim wave lint clean

ROOT := ..
IVFLAGS := -g2012 -Wall
VLFLAGS := --lint-only -Wall --timing

MODULES :=

# Extra RTL dependencies per testbench, if a TB needs more than its own module.
DEPS_ :=

VVP_DIR := .

sim:
	@if [ -z "$(MODULES)" ]; then \
	  echo "no modules registered yet (phase 1 is spec + diagrams only)"; \
	  echo "nothing to simulate"; \
	else \
	  fail=0; \
	  for m in $(MODULES); do \
	    echo "=== $$m ==="; \
	    ( cd $(ROOT) && iverilog $(IVFLAGS) -o sim/tb_$$m.vvp rtl/$$m.v tb/tb_$$m.v && vvp sim/tb_$$m.vvp ) \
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
	    ( cd $(ROOT) && iverilog $(IVFLAGS) -DDUMP_WAVE -o sim/tb_$$m.vvp rtl/$$m.v tb/tb_$$m.v && vvp sim/tb_$$m.vvp ) \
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
