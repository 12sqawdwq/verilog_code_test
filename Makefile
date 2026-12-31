# make test        self-checking RTL test at four data widths
# make test-layout the same test on the routed netlist with delays, 0.6 ns clock
# make waves       regenerate docs/waves and the figures (needs matplotlib)
# make layout      redo the layout with OpenROAD (needs Docker)
#
# test-layout and waves need an Icarus Verilog that supports -ginterconnect,
# such as the one in OSS CAD Suite.

TB = tb_axi_stream_insert_header
RTL = axi_stream_insert_header.v
LAYOUT = pnr/results/netlist.v pnr/results/cells.v
LAYOUT_FLAGS = -g2012 -gspecify -ginterconnect -Tmax -DLAYOUT
ORIGINAL = ec14852
PACKETS = 300
SEED = 1
B = build

.PHONY: test test-layout waves layout clean

test: | $(B)
	@for w in 16 32 64 128; do \
	  iverilog -g2005-sv -P$(TB).DATA_WD=$$w -P$(TB).SEED=$(SEED) -o $(B)/rtl $(TB).v $(RTL) && \
	  vvp $(B)/rtl | tee $(B)/rtl.log && grep -q '^PASS' $(B)/rtl.log || exit 1; \
	done

test-layout: | $(B)
	iverilog $(LAYOUT_FLAGS) -P$(TB).PERIOD_PS=600 -P$(TB).PACKETS=$(PACKETS) -P$(TB).SEED=$(SEED) -o $(B)/layout $(TB).v $(LAYOUT)
	vvp $(B)/layout | tee $(B)/layout.log
	@grep -q '^PASS' $(B)/layout.log

waves: | $(B)
	git show $(ORIGINAL):$(RTL) > $(B)/original.v
	iverilog -g2012 -DOLD -o $(B)/w0 sim/tb_waves.v $(B)/original.v && vvp $(B)/w0 +vcd=docs/waves/original_rtl.vcd
	iverilog -g2012 -o $(B)/w1 sim/tb_waves.v $(RTL) && vvp $(B)/w1 +vcd=docs/waves/rtl.vcd
	iverilog $(LAYOUT_FLAGS) -o $(B)/w2 sim/tb_waves.v $(LAYOUT) && vvp $(B)/w2 +vcd=docs/waves/post_layout.vcd
	python3 sim/plot_waves.py

layout:
	./pnr/run.sh

$(B):
	mkdir -p $@

clean:
	rm -rf $(B)
