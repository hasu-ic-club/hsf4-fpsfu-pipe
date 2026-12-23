//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_gs_mul.sv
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
// PURPOSE: Shared parallel multiplication unit of HSF4ESM. Computes
//          Goldschmidt (N0, eps) for c * SiLU(x), or high/low partial
//          products for c * exp(x).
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

// Shared parallel multiplication unit of HSF4ESM
module hsf4esm_gs_mul
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4esm_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_DAZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W      = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int MUL_FRAC_W       = hsf4esm_mul_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int DENOM_MUL_FRAC_W = hsf4esm_denom_mul_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int MUL_EXP_W        = hsf4esm_mul_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    ),
    `LP_MODULE int GS_RCP_SEED_W    = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH),
    `LP_MODULE int C_LO_W           = hsf4esm_c_lo_width(MANTISSA_WIDTH),
    `LP_MODULE int C_LO_PORT_W      = max(C_LO_W, 1),
    `LP_MODULE int GS_NUM_W         = POLY_FRAC_W + 2,
    `LP_MODULE int GS_EPS_W         = hsf4es_gs_eps_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W       = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W        = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W        = OUT_EXP_W + 1
)
(
    // Primary multiplier operands
    input  logic        [MUL_FRAC_W - 1:0]       num_a_frac_in,
    input  logic        [GS_RCP_SEED_W - 1:0]    num_b_in,

    // Secondary multiplier operands
    input  logic        [DENOM_MUL_FRAC_W - 1:0] denom_a_frac_in,
    input  logic        [C_LO_PORT_W - 1:0]      c_lo_in,

    // Unbiased exponents and sticky
    input  logic signed [MUL_EXP_W - 1:0]        mul_exp_in,
    input  logic                                 mul_sticky_in,
    input  logic signed [EXP_SUM_W - 1:0]        norm_exp_in,

    // Control flags
    input  es_gs_flags_s                         flags_in,

    // Primary product
    output logic        [GS_NUM_W - 1:0]         gs_num_out,
    // Secondary term (Goldschmidt residual or low partial product)
    output logic signed [GS_EPS_W - 1:0]         gs_eps_out,
    // Unbiased result exponent
    output logic signed [EXP_SUM_W - 1:0]        result_exp_out,
    // Control flags output
    output es_gs_flags_s                         flags_out
);

localparam int        GS_ITERS        = hsf4es_gs_iters(MANTISSA_WIDTH);
localparam int        SEED_FRAC_W     = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);
localparam int        NUM_PROD_W      = (MUL_FRAC_W + 1) + GS_RCP_SEED_W;
localparam int        NUM_PROD_SHIFT  = (MUL_FRAC_W + SEED_FRAC_W) - POLY_FRAC_W;
localparam int        EXP_WIDE_W      = EXP_SUM_W + 1;

typedef logic        [GS_RCP_SEED_W - 1:0] mul_b_t;
typedef logic        [NUM_PROD_W - 1:0]    num_prod_t;
typedef logic signed [GS_EPS_W - 1:0]      gs_eps_s_t;
typedef logic signed [EXP_WIDE_W - 1:0]    exp_wide_t;

localparam exp_wide_t EXP_CLAMP_POS_W = exp_wide_t'(1) << (EXP_SUM_W - 2);
localparam exp_wide_t EXP_CLAMP_NEG_W = -EXP_CLAMP_POS_W;

// Primary product and wide unbiased exponent
num_prod_t            num_prod;
exp_wide_t            result_exp_wide;

// Primary multiplication
assign num_prod                    = num_prod_t'({1'b1, num_a_frac_in}) * num_prod_t'(num_b_in);

`GENERATE_START
if (NUM_PROD_SHIFT > 0) begin : g_num_rshift
    // For linter
    logic _unused_num_prod_lo;

    assign gs_num_out           = num_prod[NUM_PROD_W - 1 -: GS_NUM_W];

    // For linter
    assign _unused_num_prod_lo  = &{1'b0, num_prod[NUM_PROD_SHIFT - 1:0]};
end : g_num_rshift
else if (NUM_PROD_SHIFT == 0) begin : g_num_exact
    assign gs_num_out           = num_prod;
end : g_num_exact
else begin : g_num_lshift
    assign gs_num_out           = {num_prod, {(-NUM_PROD_SHIFT){1'b0}}};
end : g_num_lshift
`GENERATE_END

// Unbiased result exponent
assign result_exp_wide             = flags_in.is_silu ?
    (exp_wide_t'(mul_exp_in) - exp_wide_t'(norm_exp_in) - exp_wide_t'(!flags_in.rcp_exact_one)) :
    (exp_wide_t'(mul_exp_in) + exp_wide_t'(norm_exp_in));

// Clamp result exponent
always_comb begin : clamp_result_exp
    if (flags_in.fast_udfl || (result_exp_wide < EXP_CLAMP_NEG_W)) begin
        result_exp_out = EXP_CLAMP_NEG_W[EXP_SUM_W - 1:0];
    end
    else if (flags_in.fast_ovfl || (result_exp_wide > EXP_CLAMP_POS_W)) begin
        result_exp_out = EXP_CLAMP_POS_W[EXP_SUM_W - 1:0];
    end
    else begin
        result_exp_out = result_exp_wide[EXP_SUM_W - 1:0];
    end
end : clamp_result_exp

// Secondary multiplication: Goldschmidt residual (SiLU) or low partial product (exp)
`GENERATE_START
if (GS_ITERS > 0) begin : g_gs_iter_on
    localparam int DENOM_PROD_W = (DENOM_MUL_FRAC_W + 1) + GS_RCP_SEED_W;
    localparam int EPS_RSHIFT   = (DENOM_MUL_FRAC_W + SEED_FRAC_W + 1) - POLY_FRAC_W;

    typedef logic        [DENOM_PROD_W - 1:0] denom_prod_t;
    typedef logic signed [DENOM_PROD_W - 1:0] eps_raw_s_t;

    mul_b_t      denom_b;
    denom_prod_t denom_prod;
    eps_raw_s_t  eps_raw_s;
    eps_raw_s_t  eps_aligned_s;
    gs_eps_s_t   exp_lo_term_s;

    // For linter
    logic        _unused_eps_hi;

    if (C_LO_W > 0) begin : g_c_lo_on
        localparam int EXP_LO_SHIFT = (DENOM_MUL_FRAC_W + MANTISSA_WIDTH) - POLY_FRAC_W;

        denom_prod_t exp_lo_shifted;

        // For linter
        logic        _unused_exp_lo_hi;

        assign denom_b              = flags_in.is_silu ? num_b_in : {{(GS_RCP_SEED_W - C_LO_W){1'b0}}, c_lo_in};
        assign exp_lo_shifted       = denom_prod >> EXP_LO_SHIFT;
        assign exp_lo_term_s        = gs_eps_s_t'(exp_lo_shifted[GS_EPS_W - 1:0]);

        if (EXP_LO_SHIFT > 0) begin : g_lo_drop_unused
            // For linter
            logic _unused_lo_drop;

            // For linter
            assign _unused_lo_drop = &{1'b0, denom_prod[EXP_LO_SHIFT - 1:0]};
        end : g_lo_drop_unused

        // For linter
        assign _unused_exp_lo_hi    = &{1'b0, exp_lo_shifted[DENOM_PROD_W - 1:GS_EPS_W]};
    end : g_c_lo_on
    else begin : g_c_lo_off
        // For linter
        logic _unused_c_lo;

        assign denom_b              = num_b_in;
        assign exp_lo_term_s        = '0;

        // For linter
        assign _unused_c_lo         = &{1'b0, c_lo_in};
    end : g_c_lo_off

    assign denom_prod           = denom_prod_t'({1'b1, denom_a_frac_in}) * denom_prod_t'(denom_b);
    assign eps_raw_s            = eps_raw_s_t'({denom_prod[DENOM_PROD_W - 1],
                ~denom_prod[DENOM_PROD_W - 2:0]});
    assign eps_aligned_s        = eps_raw_s >>> EPS_RSHIFT;
    assign gs_eps_out           = flags_in.is_silu ? eps_aligned_s[GS_EPS_W - 1:0] : exp_lo_term_s;

    // For linter
    assign _unused_eps_hi       = &{1'b0, eps_aligned_s[DENOM_PROD_W - 1:GS_EPS_W]};
end : g_gs_iter_on
else begin : g_gs_iter_off
    // For linter
    logic _unused_gs_off;

    assign gs_eps_out           = '0;

    // For linter
    assign _unused_gs_off       = &{1'b0, denom_a_frac_in, c_lo_in};
end : g_gs_iter_off
`GENERATE_END

// Finalize extra sticky bit
assign flags_out.norm_sticky_extra = flags_in.is_silu ?
    (flags_in.rcp_exact_one ? mul_sticky_in : 1'b1) : flags_in.norm_sticky_extra;

// Pass flags
always_comb begin : pass_flags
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

endmodule : hsf4esm_gs_mul
