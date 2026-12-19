create_clock -name clk -period 25.0 [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]
set_clock_transition 0.15 [get_clocks clk]

set non_clk_inputs [all_inputs]
set clk_idx [lsearch -exact $non_clk_inputs [get_ports clk]]
if {$clk_idx >= 0} {
    set non_clk_inputs [lreplace $non_clk_inputs $clk_idx $clk_idx]
}

set_input_delay 5.0 -clock [get_clocks clk] $non_clk_inputs
set_output_delay 5.0 -clock [get_clocks clk] [all_outputs]
set_load 0.03344 [all_outputs]
