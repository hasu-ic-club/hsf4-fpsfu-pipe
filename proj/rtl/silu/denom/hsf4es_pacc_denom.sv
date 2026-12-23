//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_pacc_denom.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.2
// VERSION DESCRIPTION: Merge mutually exclusive datapaths
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/20    First Edition
// 0.2        O. Tsusaki    2026/12/23    Merge mutually exclusive datapaths
//                                        to reduce pipeline registers
//-------------------------------------------------------------------------
// PURPOSE: Polynomial accumulation and SiLU denominator (1 + e^y)
//          normalization unit of HSF4ES.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32            Exponent bit width          8
// MANTISSA_WIDTH  1-23            Mantissa bit width          23
// EN_DAZ_MODE     bool_e          Enable DAZ input masking    BOOL_FALSE
// LUT_DEPTH_EXP2  1-12            Base LUT segment exp2 k     7
// LUT_POLY_TYPE   lut_poly_type_e Polynomial degree           LUT_POLY_QUADRATIC
// LUT_GUARD_BITS  >=4             Internal fractional guard   4
//                                 bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Polynomial accumulation and SiLU denominator normalization unit of HSF4ES
module hsf4es_pacc_denom
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH = 8,
    parameter int             MANTISSA_WIDTH = 23,
    parameter bool_e          EN_DAZ_MODE    = BOOL_FALSE,
    parameter int             LUT_DEPTH_EXP2 = 7,
    parameter lut_poly_type_e LUT_POLY_TYPE  = LUT_POLY_QUADRATIC,
    parameter int             LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W               = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                              LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_W              = hsf4_calc_lut_delta_width(MANTISSA_WIDTH,
                              LUT_DEPTH_EXP2,
                              LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_C1_FRAC_W            = hsf4_calc_lut_c1_frac_width(MANTISSA_WIDTH,
                              LUT_DEPTH_EXP2,
                              LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C1_W           = hsf4_calc_lut_c1_width(MANTISSA_WIDTH,
                              LUT_DEPTH_EXP2,
                              LUT_GUARD_BITS
    ),
    `LP_MODULE int C0_EFF_W                  = POLY_FRAC_W + 5,
    `LP_MODULE int POLY_P1_SHIFT             = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W,
    `LP_MODULE int POLY_P1_RAW_W             = POLY_COEFF_C1_W + POLY_DELTA_W,
    `LP_MODULE int POLY_TERM_P1_W            = (POLY_P1_RAW_W > POLY_P1_SHIFT) ?
        (POLY_P1_RAW_W - POLY_P1_SHIFT) : 1,
    `LP_MODULE int POLY_TERM_P2_W            = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
        (max(POLY_FRAC_W - 2 * LUT_DEPTH_EXP2, 1) + 2) : 1,
    `LP_MODULE int EXP_BASE_W                = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W                 = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W                 = OUT_EXP_W + 1,
    `LP_MODULE int X_EXP_W                   = hsf4es_x_exp_width(EXPONENT_WIDTH,
                              MANTISSA_WIDTH,
                              EN_DAZ_MODE
    )
)
(
    // Polynomial terms and exponent
    input  logic signed [C0_EFF_W - 1:0]       c0_eff_in,
    input  logic signed [POLY_TERM_P1_W - 1:0] poly_term_p1_in,
    input  logic signed [POLY_TERM_P2_W - 1:0] poly_term_p2_in,
    input  logic signed [OUT_EXP_W - 1:0]      exp_in,

    // Operand sideband
    input  logic        [MANTISSA_WIDTH - 1:0] x_mant_in,
    input  logic signed [X_EXP_W - 1:0]        x_exp_in,

    // Control flags
    input  es_pmul_flags_s                     flags_in,

    // Normalized sum: e^x for exp(x), or 1 + e^y denominator for SiLU(x)
    output logic        [POLY_FRAC_W - 1:0]    norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]      norm_exp_out,

    // Operand sideband and flags outputs
    output logic        [MANTISSA_WIDTH - 1:0] x_mant_out,
    output logic signed [X_EXP_W - 1:0]        x_exp_out,
    output es_gs_flags_s                       flags_out
);

localparam int         ACC_EXT_W        = POLY_FRAC_W + 5;
localparam int         SFT_AMT_W        = $clog2(POLY_FRAC_W + 3);
localparam int         P1_EXT_W         = POLY_TERM_P1_W + 2;
localparam int         P2_EXT_W         = POLY_TERM_P2_W + 2;

typedef logic signed [ACC_EXT_W - 1:0] acc_ext_s_t;
typedef logic        [SFT_AMT_W - 1:0] sft_amt_t;
typedef logic signed [EXP_SUM_W - 1:0] exp_sum_t;

localparam exp_sum_t   MAX_NEG_EXP_S    = exp_sum_t'(POLY_FRAC_W + 2);
localparam exp_sum_t   MAX_POS_EXP_S    = exp_sum_t'(POLY_FRAC_W);

// Exponent alignment controls
exp_sum_t              exp_in_s;
exp_sum_t              neg_exp_mag;
sft_amt_t              exp_rsft_amt;
logic                  is_silu_neg_exp;

// Polynomial / denominator sum in Q3.(W_F+2)
acc_ext_s_t            y_sum_s;

// Boundary range detection on y_sum_s
logic                  y_neg;
logic                  y_ge_two;
logic                  y_lt_one;
logic                  exp_sticky_extra;
logic                  norm_sticky_extra;
logic                  rcp_exact_one;

// For linter
logic                  _unused_ok;

assign exp_in_s                    = exp_sum_t'(exp_in);
assign neg_exp_mag                 = -exp_in_s;
assign exp_rsft_amt                = neg_exp_mag[SFT_AMT_W - 1:0];
assign is_silu_neg_exp             = flags_in.sideband.is_silu && exp_in_s[EXP_SUM_W - 1];

// Offset-binary accumulation
`GENERATE_START
if (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) begin : g_acc_quadratic
    typedef logic signed [P1_EXT_W - 1:0] p1_ext_s_t;
    typedef logic        [P1_EXT_W - 1:0] p1_ext_u_t;
    typedef logic signed [P2_EXT_W - 1:0] p2_ext_s_t;
    typedef logic        [P2_EXT_W - 1:0] p2_ext_u_t;

    p1_ext_s_t p1_ext_s;
    p1_ext_s_t p1_shifted_s;
    p1_ext_s_t p1_masked_s;
    p1_ext_u_t p1_off;

    p2_ext_s_t p2_ext_s;
    p2_ext_s_t p2_shifted_s;
    p2_ext_s_t p2_masked_s;
    p2_ext_u_t p2_off;

    assign p1_ext_s     = {poly_term_p1_in, 2'b00};
    assign p1_shifted_s = is_silu_neg_exp ? (p1_ext_s >>> exp_rsft_amt) : p1_ext_s;
    assign p1_masked_s  = flags_in.pmul.exact_pow2 ? '0 : p1_shifted_s;
    assign p1_off       = p1_ext_u_t'(p1_masked_s) ^ (p1_ext_u_t'(1) << (P1_EXT_W - 1));

    assign p2_ext_s     = {poly_term_p2_in, 2'b00};
    assign p2_shifted_s = is_silu_neg_exp ? (p2_ext_s >>> exp_rsft_amt) : p2_ext_s;
    assign p2_masked_s  = flags_in.pmul.exact_pow2 ? '0 : p2_shifted_s;
    assign p2_off       = p2_ext_u_t'(p2_masked_s) ^ (p2_ext_u_t'(1) << (P2_EXT_W - 1));

    assign y_sum_s      = c0_eff_in +
        signed'({{(ACC_EXT_W - P1_EXT_W){1'b0}}, p1_off}) +
        signed'({{(ACC_EXT_W - P2_EXT_W){1'b0}}, p2_off});
end : g_acc_quadratic
else begin : g_acc_linear
    typedef logic signed [P1_EXT_W - 1:0] p1_ext_s_t;
    typedef logic        [P1_EXT_W - 1:0] p1_ext_u_t;

    p1_ext_s_t p1_ext_s;
    p1_ext_s_t p1_shifted_s;
    p1_ext_s_t p1_masked_s;
    p1_ext_u_t p1_off;

    // For linter
    logic      _unused_quad;

    assign p1_ext_s     = {poly_term_p1_in, 2'b00};
    assign p1_shifted_s = is_silu_neg_exp ? (p1_ext_s >>> exp_rsft_amt) : p1_ext_s;
    assign p1_masked_s  = flags_in.pmul.exact_pow2 ? '0 : p1_shifted_s;
    assign p1_off       = p1_ext_u_t'(p1_masked_s) ^ (p1_ext_u_t'(1) << (P1_EXT_W - 1));

    assign y_sum_s      = c0_eff_in + signed'({{(ACC_EXT_W - P1_EXT_W){1'b0}}, p1_off});

    // For linter
    assign _unused_quad = &{1'b0, poly_term_p2_in};
end : g_acc_linear
`GENERATE_END

// Boundary range detection on Q3.(W_F+2) sum
assign y_neg                               = y_sum_s[POLY_FRAC_W + 4];
assign y_ge_two                            = !y_neg && y_sum_s[POLY_FRAC_W + 3];
assign y_lt_one                            = y_neg || (!y_sum_s[POLY_FRAC_W + 3] && !y_sum_s[POLY_FRAC_W + 2]);

// Shifted-out or exact power-of-2 sticky bit for exp(x)
assign exp_sticky_extra                    = flags_in.pmul.exact_pow2 ? flags_in.pmul.tiny_pos_sticky :
    (y_ge_two ? y_sum_s[2] : 1'b0);

// Normalize accumulated sum: e^x for exp(x), or 1 + e^y denominator for SiLU(x)
always_comb begin : denom_norm
    if (is_silu_neg_exp) begin
        if (flags_in.sideband.pass_x || (neg_exp_mag > MAX_NEG_EXP_S)) begin
            norm_frac_out = '0;
            norm_exp_out  = '0;
            rcp_exact_one = 1'b1;
        end
        else if (y_ge_two) begin
            norm_frac_out = y_sum_s[POLY_FRAC_W + 2:3];
            norm_exp_out  = exp_sum_t'(1);
            rcp_exact_one = 1'b0;
        end
        else begin
            norm_frac_out = y_sum_s[POLY_FRAC_W + 1:2];
            norm_exp_out  = '0;
            rcp_exact_one = 1'b0;
        end
    end
    else begin
        rcp_exact_one = flags_in.sideband.is_silu &&
            flags_in.pmul.exact_pow2 &&
            ((exp_in_s > MAX_POS_EXP_S) || (exp_in == '0));

        if (y_ge_two) begin
            norm_frac_out = y_sum_s[POLY_FRAC_W + 2:3];
            norm_exp_out  = exp_in_s + exp_sum_t'(1);
        end
        else if (y_lt_one) begin
            norm_frac_out = '0;
            norm_exp_out  = exp_in_s;
        end
        else begin
            norm_frac_out = y_sum_s[POLY_FRAC_W + 1:2];
            norm_exp_out  = exp_in_s;
        end
    end
end : denom_norm

// Final rounding sticky bit for pacc_s2
assign norm_sticky_extra                   = flags_in.sideband.is_silu ? !rcp_exact_one : exp_sticky_extra;

assign flags_out.norm_sticky_extra         = norm_sticky_extra;
assign flags_out.rcp_exact_one             = rcp_exact_one;

// Pass operand and flags
always_comb begin : pass_flags
    x_mant_out              = x_mant_in;
    x_exp_out               = x_exp_in;

    flags_out.result_sign   = flags_in.pmul.result_sign;
    flags_out.result_pass   = flags_in.pmul.result_pass;
    flags_out.pass_nan      = flags_in.pmul.pass_nan;
    flags_out.pass_inf      = flags_in.pmul.pass_inf;
    flags_out.pass_zero     = flags_in.pmul.pass_zero;
    flags_out.pass_div_zero = flags_in.pmul.pass_div_zero;
    flags_out.fast_ovfl     = flags_in.pmul.fast_ovfl;
    flags_out.fast_udfl     = flags_in.pmul.fast_udfl;
    flags_out.is_silu       = flags_in.sideband.is_silu;
end : pass_flags

// For linter
assign _unused_ok                  = &{1'b0, y_sum_s[1:0]};

endmodule : hsf4es_pacc_denom
