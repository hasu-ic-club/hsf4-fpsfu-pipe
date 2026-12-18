#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#
# Licensed under the Solderpad Hardware License v 2.1 (the "License");
# you may not use this file except in compliance with the License, or,
# at your option, the Apache License version 2.0.
# You may obtain a copy of the License at
# https://solderpad.org/licenses/SHL-2.1/
#-------------------------------------------------------------------------
# FILE NAME: eval_timing_constraint_16nm.sdc
# AUTHOR:    Onodera Tsusaki
#-------------------------------------------------------------------------
# PURPOSE: Timing constraint file for 16nm ASIC performance evaluation in DC
#          Target process: TSMC 16FFC (tcbn16ffcllbwp16p90, time_unit=1ns, cap=1pF)
#-------------------------------------------------------------------------

# Clock period in ns (default: 0.500 ns = 2.0 GHz; overridable via env DC_CLK_PERIOD)
if {[info exists ::env(DC_CLK_PERIOD)] && $::env(DC_CLK_PERIOD) ne ""} {
    set CLK_PERIOD $::env(DC_CLK_PERIOD)
} else {
    set CLK_PERIOD 0.500
}

# 15% of clock period for input/output external delay (0.075 ns @ 2.0 GHz)
set IO_DELAY [expr {$CLK_PERIOD * 0.15}]

# Main clock definition
create_clock -name clk -period $CLK_PERIOD [get_ports {clk}]
set_clock_uncertainty -setup 0.050 [get_clocks {clk}]
set_clock_uncertainty -hold  0.020 [get_clocks {clk}]
set_clock_transition         0.030 [get_clocks {clk}]
set_dont_touch_network             [get_clocks {clk}]
set_ideal_network                  [get_ports  {clk}]

# Asynchronous active-low reset
set_false_path    -from [get_ports {aresetn}]
set_ideal_network       [get_ports {aresetn}]

# Data/control I/O port collections
set non_clk_inputs [remove_from_collection [all_inputs] [get_ports {clk aresetn}]]
set all_out_ports  [all_outputs]

# External I/O timing budgets
set_input_delay  -clock clk -max $IO_DELAY $non_clk_inputs
set_input_delay  -clock clk -min 0.000     $non_clk_inputs
set_output_delay -clock clk -max $IO_DELAY $all_out_ports
set_output_delay -clock clk -min 0.000     $all_out_ports

# Driving cell and output load modeling (TSMC 16FFC BWP16P90)
set DRV_CELL "BUFFD4BWP16P90"
set DRV_PIN  "Z"
set LOAD_PIN_COLL [get_lib_pins -quiet "*/${DRV_CELL}/I"]

if {[sizeof_collection $LOAD_PIN_COLL] > 0} {
    set_driving_cell -lib_cell $DRV_CELL -pin $DRV_PIN $non_clk_inputs
    set drv_pin_cap [get_attribute [index_collection $LOAD_PIN_COLL 0] pin_capacitance]
    set out_load    [expr {4.0 * $drv_pin_cap}]
    set_load $out_load $all_out_ports
} else {
    # Fallback when used with a different standard cell library
    set_input_transition 0.040 $non_clk_inputs
    set_load             0.005 $all_out_ports
}

# Design rule constraints
set_max_fanout     32    [current_design]
set_max_transition 0.150 [current_design]

# Path groups to separate internal pipeline paths from I/O paths
group_path -name REG2REG -from [all_registers]  -to [all_registers] -weight 5
group_path -name IN2REG  -from $non_clk_inputs  -to [all_registers] -weight 2
group_path -name REG2OUT -from [all_registers]  -to $all_out_ports  -weight 2
group_path -name IN2OUT  -from $non_clk_inputs  -to $all_out_ports  -weight 1
