//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_xc_mul_s2.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/23    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Part (stage) II of parallel operand multiplication (1-bit
//          normalization and sticky reduction) of HSF4ESM.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// EN_DAZ_MODE     bool_e  Enable DAZ input masking    BOOL_FALSE
// LUT_GUARD_BITS  >=4     Internal fractional guard   4
//                         bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Part II of parallel operand multiplication for HSF4ESM
module hsf4esm_xc_mul_s2
import hs_ifr_misc_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
import hsf4esm_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_DAZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int PROD_W     = 2 * (MANTISSA_WIDTH + 1),
    `LP_MODULE int MUL_FRAC_W = hsf4esm_mul_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int MUL_EXP_W  = hsf4esm_mul_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    )
)
(
    // Raw product and unbiased exponent
    input  logic        [PROD_W - 1:0]     mul_prod_in,
    input  logic signed [MUL_EXP_W - 1:0]  mul_exp_in,

    // Normalized product fraction (implicit leading 1), exponent, and sticky bit
    output logic        [MUL_FRAC_W - 1:0] mul_frac_out,
    output logic signed [MUL_EXP_W - 1:0]  mul_exp_out,
    output logic                           mul_sticky_out
);

localparam int NORM_FRAC_W = 2 * MANTISSA_WIDTH + 1;

typedef logic        [NORM_FRAC_W - 1:0] norm_frac_t;
typedef logic signed [MUL_EXP_W - 1:0]   mul_exp_t;

logic          p_carry;
norm_frac_t    p_norm_frac;

// 1-bit normalization into [1, 2)
assign p_carry     = mul_prod_in[PROD_W - 1];
assign p_norm_frac = p_carry ? mul_prod_in[PROD_W - 2:0] : {mul_prod_in[PROD_W - 3:0], 1'b0};
assign mul_exp_out = mul_exp_in + mul_exp_t'(p_carry);

// Truncate to target fractional width and reduce dropped bits into sticky
`GENERATE_START
if (NORM_FRAC_W > MUL_FRAC_W) begin : g_trunc_sticky
    assign mul_frac_out   = p_norm_frac[NORM_FRAC_W - 1 -: MUL_FRAC_W];
    assign mul_sticky_out = |p_norm_frac[NORM_FRAC_W - MUL_FRAC_W - 1:0];
end : g_trunc_sticky
else if (NORM_FRAC_W == MUL_FRAC_W) begin : g_exact_fit
    assign mul_frac_out   = p_norm_frac;
    assign mul_sticky_out = 1'b0;
end : g_exact_fit
else begin : g_pad_frac
    assign mul_frac_out   = {p_norm_frac, {(MUL_FRAC_W - NORM_FRAC_W){1'b0}}};
    assign mul_sticky_out = 1'b0;
end : g_pad_frac
`GENERATE_END

endmodule : hsf4esm_xc_mul_s2
