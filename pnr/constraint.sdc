# 0.36 ns clock. Inputs and outputs each get 20% of the period outside the block.
set period 0.36
create_clock -name clk -period $period [get_ports clk]
set inputs [all_inputs -no_clocks]
set_input_delay [expr 0.2 * $period] -clock clk $inputs
set_output_delay [expr 0.2 * $period] -clock clk [all_outputs]
