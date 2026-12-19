//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_pacc_s1.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/19    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Part (stage) I of polynomial accumulation and normalization unit
//          (PACC) for HSF4-family pipelined FPSFU.
//          Performs offset-binary 3-term polynomial accumulation and 1-bit
//          boundary normalization into Q1.W_F fraction and unbiased exponent.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32            Exponent bit width          8
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// LUT_DEPTH_EXP2     1-12            Base LUT segment exp2 k     7
// LUT_POLY_TYPE      lut_poly_type_e Polynomial degree           LUT_POLY_QUADRATIC
// LUT_GUARD_BITS     >=4             Internal fractional guard   4
//                                    bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Part (stage) I of polynomial accumulation and normalization unit (PACC).
module hsf4_pacc_s1
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH = 8,
    parameter int             MANTISSA_WIDTH = 23,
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
    `LP_MODULE int POLY_C0_ADJ_W             = POLY_FRAC_W + 2,
    `LP_MODULE int POLY_P1_SHIFT             = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W,
    `LP_MODULE int POLY_P1_RAW_W             = POLY_COEFF_C1_W + POLY_DELTA_W,
    `LP_MODULE int POLY_TERM_P1_W            = (POLY_P1_RAW_W > POLY_P1_SHIFT) ?
        (POLY_P1_RAW_W - POLY_P1_SHIFT) : 1,
    `LP_MODULE int POLY_TERM_P2_W            = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
        (max(POLY_FRAC_W - 2 * LUT_DEPTH_EXP2, 1) + 2) : 1,
    `LP_MODULE int EXP_BASE_W                = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W                 = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W                 = OUT_EXP_W + 1
)
(
    input  logic        [POLY_C0_ADJ_W - 1:0]  poly_c0_adj_in,
    input  logic signed [POLY_TERM_P1_W - 1:0] poly_term_p1_in,
    input  logic signed [POLY_TERM_P2_W - 1:0] poly_term_p2_in,
    input  logic signed [OUT_EXP_W - 1:0]      exp_in,
    input  pmul_flags_s                        flags_in,

    output logic        [POLY_FRAC_W - 1:0]    norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]      exp_adj_out,
    output pacc_s1_flags_s                     flags_out
);

// Signed Q3.W_F accumulator spans [-4.0, +4.0)
localparam int     ACC_WIDTH = POLY_FRAC_W + 3;

typedef logic signed [ACC_WIDTH - 1:0] acc_s_t;
typedef logic signed [EXP_SUM_W - 1:0] exp_sum_t;

// Offset-binary bias constants for p1 / p2 terms
localparam acc_s_t P1_BIAS_S = acc_s_t'(1) << (POLY_TERM_P1_W - 1);
localparam acc_s_t P2_BIAS_S = acc_s_t'(1) << (POLY_TERM_P2_W - 1);

// Final polynomial sum in Q3.W_F
acc_s_t            y_acc_s;

// Boundary range detection signals
logic              y_neg;
logic              y_ge_two;
logic              y_lt_one;
logic              norm_sticky_extra;

// Polynomial accumulation
// Note: Using offset-binary p1/p2 to eliminate wide sign-extension fanout
`GENERATE_START
if (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) begin : g_acc_quadratic
    typedef logic [POLY_TERM_P1_W - 1:0] p1_u_t;
    typedef logic [POLY_TERM_P2_W - 1:0] p2_u_t;

    p1_u_t  p1_off;
    p2_u_t  p2_off;
    acc_s_t c0_biased_s;

    assign p1_off       = p1_u_t'(poly_term_p1_in) ^ (p1_u_t'(1) << (POLY_TERM_P1_W - 1));
    assign p2_off       = p2_u_t'(poly_term_p2_in) ^ (p2_u_t'(1) << (POLY_TERM_P2_W - 1));
    assign c0_biased_s  = signed'({1'b0, poly_c0_adj_in}) - (P1_BIAS_S + P2_BIAS_S);

    assign y_acc_s      = c0_biased_s +
        signed'({{(ACC_WIDTH - POLY_TERM_P1_W){1'b0}}, p1_off}) +
        signed'({{(ACC_WIDTH - POLY_TERM_P2_W){1'b0}}, p2_off});
end : g_acc_quadratic
else begin : g_acc_linear
    // For linter
    logic _unused_quad;

    typedef logic [POLY_TERM_P1_W - 1:0] p1_u_t;

    p1_u_t  p1_off;
    acc_s_t c0_biased_s;

    assign p1_off       = p1_u_t'(poly_term_p1_in) ^ (p1_u_t'(1) << (POLY_TERM_P1_W - 1));
    assign c0_biased_s  = signed'({1'b0, poly_c0_adj_in}) - P1_BIAS_S;
    assign y_acc_s      = c0_biased_s + signed'({{(ACC_WIDTH - POLY_TERM_P1_W){1'b0}}, p1_off});

    // For linter
    assign _unused_quad = &{1'b0, poly_term_p2_in};
end : g_acc_linear
`GENERATE_END

// Boundary range detection on Q3.W_F accumulator output
assign y_neg                 = y_acc_s[POLY_FRAC_W + 2];
assign y_ge_two              = !y_neg && y_acc_s[POLY_FRAC_W + 1];
assign y_lt_one              = y_neg || (!y_acc_s[POLY_FRAC_W + 1] && !y_acc_s[POLY_FRAC_W]);

// 1-bit boundary normalization and exact power-of-2 bypass
always_comb begin : norm_and_bypass
    if (flags_in.exact_pow2) begin
        norm_frac_out     = '0;
        norm_sticky_extra = flags_in.tiny_pos_sticky;
        exp_adj_out       = exp_sum_t'(exp_in);
    end
    else if (y_ge_two) begin
        norm_frac_out     = y_acc_s[POLY_FRAC_W:1];
        norm_sticky_extra = y_acc_s[0];
        exp_adj_out       = exp_sum_t'(exp_in) + exp_sum_t'(1);
    end
    else if (y_lt_one) begin
        norm_frac_out     = '0;
        norm_sticky_extra = 1'b0;
        exp_adj_out       = exp_sum_t'(exp_in);
    end
    else begin
        norm_frac_out     = y_acc_s[POLY_FRAC_W - 1:0];
        norm_sticky_extra = 1'b0;
        exp_adj_out       = exp_sum_t'(exp_in);
    end
end : norm_and_bypass

// Pass flags
always_comb begin : pass_flags
    flags_out.result_sign       = flags_in.result_sign;
    flags_out.result_pass       = flags_in.result_pass;
    flags_out.pass_nan          = flags_in.pass_nan;
    flags_out.pass_inf          = flags_in.pass_inf;
    flags_out.pass_zero         = flags_in.pass_zero;
    flags_out.pass_div_zero     = flags_in.pass_div_zero;
    flags_out.norm_sticky_extra = norm_sticky_extra;
    flags_out.fast_ovfl         = flags_in.fast_ovfl;
    flags_out.fast_udfl         = flags_in.fast_udfl;
end : pass_flags

endmodule : hsf4_pacc_s1
