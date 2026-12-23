#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#
# Licensed under the Solderpad Hardware License v 2.1 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# https://solderpad.org/licenses/SHL-2.1/
#-------------------------------------------------------------------------
# FILE NAME: eval_timing_constraint.sdc
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 0.1
# VERSION DESCRIPTION: First release
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 0.1        O. Tsusaki    2026/12/17    First release
#-------------------------------------------------------------------------
# PURPOSE: Timing constraint file for performance evaluation in Synplify
#
#-------------------------------------------------------------------------

# Create the main clock (350 MHz baseline)
create_clock -name clk -period 2.857 [get_ports {clk}]

# Assume the input delay to analyze timing on input stage
set_input_delay -clock clk -max 0.350 [get_ports {op_valid}]
set op_ports [get_ports -quiet {op_in* op_x_in* op_c_in*}]
if {[sizeof_collection $op_ports] > 0} {
    set_input_delay -clock clk -max 0.350 $op_ports
}
set opcode_ports [get_ports -quiet {opcode_in*}]
if {[sizeof_collection $opcode_ports] > 0} {
    set_input_delay -clock clk -max 0.350 $opcode_ports
}
