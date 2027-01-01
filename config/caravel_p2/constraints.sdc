create_clock -name wb_clk_i -period 25.0 [get_ports wb_clk_i]
set_clock_uncertainty 0.25 [get_clocks wb_clk_i]
set_clock_transition 0.15 [get_clocks wb_clk_i]

set non_clk_inputs [all_inputs]
set clk_idx [lsearch -exact $non_clk_inputs [get_ports wb_clk_i]]
if {$clk_idx >= 0} {
    set non_clk_inputs [lreplace $non_clk_inputs $clk_idx $clk_idx]
}

set_input_delay 4.0 -clock [get_clocks wb_clk_i] $non_clk_inputs
set_output_delay 4.0 -clock [get_clocks wb_clk_i] [all_outputs]
set_load 0.03344 [all_outputs]
