//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_gs_mul.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.2
// VERSION DESCRIPTION: Merge mutually exclusive datapaths
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/19    First Edition
// 0.2        O. Tsusaki    2026/12/23    Merge mutually exclusive datapaths
//                                        to reduce pipeline registers
//-------------------------------------------------------------------------
// PURPOSE: Goldschmidt parallel multiplication unit of HSF4ES.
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

// Goldschmidt parallel multiplication unit of HSF4ES
module hsf4es_gs_mul
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH  = 8,
    parameter int    MANTISSA_WIDTH  = 23,
    parameter bool_e EN_DAZ_MODE     = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS  = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W       = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BYPASS_FRAC_W = MANTISSA_WIDTH + 2,
    `LP_MODULE int GS_RCP_SEED_W     = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH),
    `LP_MODULE int GS_NUM_W          = POLY_FRAC_W + 2,
    `LP_MODULE int GS_EPS_W          = hsf4es_gs_eps_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W        = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W         = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W         = OUT_EXP_W + 1,
    `LP_MODULE int X_EXP_W           = hsf4es_x_exp_width(EXPONENT_WIDTH,
                  MANTISSA_WIDTH,
                  EN_DAZ_MODE
    )
)
(
    // Operand sideband
    input  logic        [MANTISSA_WIDTH - 1:0]    x_mant_in,
    input  logic signed [X_EXP_W - 1:0]           x_exp_in,

    // Reciprocal seed and normalized sum: e^x for exp(x), or 1 + e^y denominator for SiLU(x)
    input  logic        [GS_RCP_SEED_W - 1:0]     rcp_seed_in,
    input  logic        [POLY_FRAC_W - 1:0]       norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]         norm_exp_in,

    // Control flags
    input  es_gs_flags_s                          flags_in,

    // Goldschmidt multiplication outputs
    output logic        [GS_NUM_W - 1:0]          gs_num_out,
    output logic signed [GS_EPS_W - 1:0]          gs_eps_out,

    // Unbiased result exponent: x_exp - norm_exp - !rcp_exact_one for SiLU(x), or norm_exp for exp(x)
    output logic signed [EXP_SUM_W - 1:0]         result_exp_out,

    // exp(x) mantissa + guard + round bypass forwarded from norm_frac_in
    output logic        [EXP_BYPASS_FRAC_W - 1:0] exp_norm_frac_out,

    // Control flags output
    output es_gs_flags_s                          flags_out
);

localparam int GS_ITERS       = hsf4es_gs_iters(MANTISSA_WIDTH);
localparam int SEED_FRAC_W    = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);
localparam int NUM_PROD_W     = (MANTISSA_WIDTH + 1) + GS_RCP_SEED_W;
localparam int NUM_PROD_SHIFT = (MANTISSA_WIDTH + SEED_FRAC_W) - POLY_FRAC_W;

typedef logic        [NUM_PROD_W - 1:0] num_prod_t;
typedef logic signed [EXP_SUM_W - 1:0]  exp_sum_t;

// Numerator product and folded exp(x) sticky bit
num_prod_t     num_prod;
logic          exp_sticky_fold;

// Numerator multiplication and alignment
assign num_prod            = num_prod_t'({1'b1, x_mant_in}) * num_prod_t'(rcp_seed_in);

`GENERATE_START
if (NUM_PROD_SHIFT > 0) begin : g_num_rshift
    // For linter
    logic _unused_num_prod_lo;

    assign gs_num_out                           = num_prod[NUM_PROD_W - 1 -: GS_NUM_W];

    // For linter
    assign _unused_num_prod_lo                  = &{1'b0, num_prod[NUM_PROD_SHIFT - 1:0]};
end : g_num_rshift
else if (NUM_PROD_SHIFT == 0) begin : g_num_exact
    assign gs_num_out                           = num_prod;
end : g_num_exact
else begin : g_num_lshift
    assign gs_num_out                           = {num_prod, {(-NUM_PROD_SHIFT){1'b0}}};
end : g_num_lshift
`GENERATE_END

// Unbiased result exponent: x_exp - norm_exp - !rcp_exact_one for SiLU(x), or norm_exp for exp(x)
assign result_exp_out      = flags_in.is_silu ?
    (exp_sum_t'(x_exp_in) - norm_exp_in - exp_sum_t'(!flags_in.rcp_exact_one)) : norm_exp_in;

// Residual eps calculation
`GENERATE_START
if (GS_ITERS > 0) begin : g_gs_iter_on
    localparam int DENOM_MUL_TARGET_W           = max(MANTISSA_WIDTH + 2, POLY_FRAC_W - SEED_FRAC_W);
    localparam int DENOM_MUL_FRAC_W             = (POLY_FRAC_W > DENOM_MUL_TARGET_W) ?
        DENOM_MUL_TARGET_W : POLY_FRAC_W;
    localparam int DENOM_PROD_W                 = (DENOM_MUL_FRAC_W + 1) + GS_RCP_SEED_W;
    localparam int EPS_RSHIFT                   = (DENOM_MUL_FRAC_W + SEED_FRAC_W + 1) - POLY_FRAC_W;

    typedef logic        [DENOM_MUL_FRAC_W:0] denom_mul_a_t;
    typedef logic        [DENOM_PROD_W - 1:0] denom_prod_t;
    typedef logic signed [DENOM_PROD_W - 1:0] eps_raw_s_t;

    denom_mul_a_t denom_mul_a;
    denom_prod_t  denom_prod;
    eps_raw_s_t   eps_raw_s;
    eps_raw_s_t   eps_aligned_s;

    // For linter
    logic         _unused_eps_hi;

    assign denom_mul_a                          = {1'b1, norm_frac_in[POLY_FRAC_W - 1 -: DENOM_MUL_FRAC_W]};
    assign denom_prod                           = denom_prod_t'(denom_mul_a) * denom_prod_t'(rcp_seed_in);
    assign eps_raw_s                            = eps_raw_s_t'({denom_prod[DENOM_PROD_W - 1],
                ~denom_prod[DENOM_PROD_W - 2:0]});
    assign eps_aligned_s                        = eps_raw_s >>> EPS_RSHIFT;
    assign gs_eps_out                           = eps_aligned_s[GS_EPS_W - 1:0];

    // For linter
    assign _unused_eps_hi                       = &{1'b0, eps_aligned_s[DENOM_PROD_W - 1:GS_EPS_W]};
end : g_gs_iter_on
else begin : g_gs_iter_off
    assign gs_eps_out                           = '0;
end : g_gs_iter_off
`GENERATE_END

// Fold lower guard bits of exp(x) fraction into sticky bit before narrowing bypass bus
assign exp_sticky_fold             = !flags_in.is_silu && (|norm_frac_in[LUT_GUARD_BITS - 3:0]);
assign flags_out.norm_sticky_extra = flags_in.norm_sticky_extra || exp_sticky_fold;

// Pass bypass signals and flags
always_comb begin : pass_flags
    // Shared norm_frac_in carries normalized exp(x) fraction when !is_silu
    exp_norm_frac_out       = norm_frac_in[POLY_FRAC_W - 1:LUT_GUARD_BITS - 2];

    flags_out.result_sign   = flags_in.result_sign;
    flags_out.result_pass   = flags_in.result_pass;
    flags_out.pass_nan      = flags_in.pass_nan;
    flags_out.pass_inf      = flags_in.pass_inf;
    flags_out.pass_zero     = flags_in.pass_zero;
    flags_out.pass_div_zero = flags_in.pass_div_zero;
    flags_out.fast_ovfl     = flags_in.fast_ovfl;
    flags_out.fast_udfl     = flags_in.fast_udfl;
    flags_out.is_silu       = flags_in.is_silu;
    flags_out.rcp_exact_one = flags_in.rcp_exact_one;
end : pass_flags

endmodule : hsf4es_gs_mul
