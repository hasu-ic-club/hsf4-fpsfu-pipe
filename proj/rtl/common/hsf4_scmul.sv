//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_scmul.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/18    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Signed core multiplier for HSF4
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                 DEFAULT VALUE
// OP_A_WIDTH          1-128       Operand A bit width         22
// OP_B_WIDTH          1-128       Operand B bit width         18
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Signed core multiplier for HSF4
module hsf4_scmul
#(
    parameter  int OP_A_WIDTH = 22,
    parameter  int OP_B_WIDTH = 18,
    `LP_MODULE int RES_WIDTH  = OP_A_WIDTH + OP_B_WIDTH
)
(
    input  logic signed [OP_A_WIDTH - 1:0] op_a_in,
    input  logic signed [OP_B_WIDTH - 1:0] op_b_in,

    output logic signed [RES_WIDTH - 1:0]  result_out
);

typedef logic signed [RES_WIDTH - 1:0] res_s_t;

assign result_out = res_s_t'(op_a_in) * res_s_t'(op_b_in);

endmodule : hsf4_scmul
