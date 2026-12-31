# Run by pnr/run.sh inside OpenROAD: timing report, netlist and delays of the finished layout.
set r $::env(RESULTS)
read_liberty $::env(LIB)
read_db $r/6_final.odb
read_sdc $r/6_final.sdc
read_spef $r/6_final.spef
puts "REPORT BEGIN"
report_worst_slack -max
report_worst_slack -min
report_tns
report_design_area
puts "\nSlowest register or output path:"
report_checks -path_group clk -path_delay max -format full_clock_expanded -digits 3
puts "REPORT END"
write_sdf -no_timestamp -digits 4 /out/raw.sdf
write_verilog -remove_cells "FILLCELL_X1 FILLCELL_X2 FILLCELL_X4 FILLCELL_X8 FILLCELL_X16 FILLCELL_X32 TAPCELL_X1" /out/raw.v
exit
