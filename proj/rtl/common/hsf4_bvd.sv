//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_bvd.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: Cloned from hsf3_bvd v0.2
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    Cloned from hsf3_bvd v0.2
//-------------------------------------------------------------------------
// PURPOSE: Floating-point boundary value detector
//
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH      1-32        Bit width of exponent       8
// MANTISSA_WIDTH      1-128       Bit width of mantissa       23
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Floating-point boundary value detector
module hsf4_bvd
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    `LP_MODULE int OP_WIDTH = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH
)
(
    input  logic [OP_WIDTH - 1:0] op_in,

    output logic                  is_nan,
    output logic                  is_inf,
    output logic                  is_denorm,
    output logic                  is_zero
);

`HSF4_FP_TYPEDEF(EXPONENT_WIDTH, MANTISSA_WIDTH);

// For linter: avoid unused bits
logic _unused_ok;

// FP format structure
fp_s  op_in_fp;

// Sub-field flags
logic exp_all_ones;
logic exp_zero;
logic mantissa_not_zero;

// Assign to FP format structure
assign op_in_fp          = fp_s'(op_in);

// Sub-field all 0/1 detection
assign exp_all_ones      = &op_in_fp.exp;
assign exp_zero          = ~|op_in_fp.exp;
assign mantissa_not_zero = |op_in_fp.mantissa;

// Boundary value detection
assign is_nan            = exp_all_ones && mantissa_not_zero;   // Exponent max and mantissa not zero
assign is_inf            = exp_all_ones && ~mantissa_not_zero;  // Exponent max and mantissa zero
assign is_denorm         = exp_zero && mantissa_not_zero;       // Exponent zero but mantissa not zero
assign is_zero           = exp_zero && !mantissa_not_zero;      // Mantissa and exponent zero

// For linter: avoid unused bits
assign _unused_ok        = &{1'b0, op_in_fp.sign};

endmodule : hsf4_bvd
