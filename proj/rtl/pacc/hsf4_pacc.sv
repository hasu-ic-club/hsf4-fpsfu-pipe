//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_pacc.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.3
// VERSION DESCRIPTION: Bias p1/p2 to offset-binary to remove sign-extension fanout
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition
// 0.2        O. Tsusaki    2026/12/19    Accept resolved LUT geometry params
// 0.3        O. Tsusaki    2026/12/19    Bias p1/p2 to offset-binary in sum
//-------------------------------------------------------------------------
// PURPOSE: Polynomial accumulation and normalization unit of HSF4 pipelined FPSFU.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32            Exponent bit width          8
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// EN_FTZ_MODE        bool_e          Enable FTZ output flushing  BOOL_FALSE
// LUT_DEPTH_EXP2     1-12            Base LUT segment exp2 k     7
// LUT_POLY_TYPE      lut_poly_type_e Polynomial degree           LUT_POLY_QUADRATIC
// LUT_GUARD_BITS     >=4             Internal fractional guard   4
//                                    bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Polynomial accumulation and normalization unit of HSF4 pipelined FPSFU.
module hsf4_pacc
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH = 8,
    parameter int             MANTISSA_WIDTH = 23,
    parameter bool_e          EN_FTZ_MODE    = BOOL_FALSE,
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
    `LP_MODULE int SFT_DATA_W                = MANTISSA_WIDTH + 4,
    `LP_MODULE int SFT_AMT_W                 = $clog2(SFT_DATA_W + 1)
)
(
    input  logic        [POLY_C0_ADJ_W - 1:0]   poly_c0_adj_in,
    input  logic signed [POLY_TERM_P1_W - 1:0]  poly_term_p1_in,
    input  logic signed [POLY_TERM_P2_W - 1:0]  poly_term_p2_in,
    input  logic signed [OUT_EXP_W - 1:0]       exp_in,
    input  pmul_flags_s                         flags_in,

    output logic        [SFT_DATA_W - 1:0]      sft_data_out,
    output logic        [SFT_AMT_W - 1:0]       rsft_amount_out,
    output logic        [EXPONENT_WIDTH - 1:0]  exp_post_out,
    output pacc_flags_s                         flags_out
);

`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

// Signed Q3.W_F accumulator spans [-4.0, +4.0)
localparam int       ACC_WIDTH         = POLY_FRAC_W + 3;
// Extra sign bit prevents overflow when adding BIAS_S to exp_in
localparam int       EXP_SUM_W         = OUT_EXP_W + 1;

typedef logic signed [ACC_WIDTH - 1:0]   acc_s_t;
typedef logic        [POLY_FRAC_W - 1:0] norm_frac_t;
typedef logic signed [EXP_SUM_W - 1:0]   exp_sum_t;
typedef logic        [SFT_DATA_W - 1:0]  sft_data_t;
typedef logic        [SFT_AMT_W - 1:0]   sft_amt_t;

// Exponent bias and range bounds
localparam exp_sum_t BIAS_S            = (exp_sum_t'(1) << (EXPONENT_WIDTH - 1)) - exp_sum_t'(1);
localparam acc_s_t   P1_BIAS_S         = acc_s_t'(1) << (POLY_TERM_P1_W - 1);
localparam acc_s_t   P2_BIAS_S         = acc_s_t'(1) << (POLY_TERM_P2_W - 1);
localparam exp_sum_t MAX_EXP_S         = (exp_sum_t'(1) << EXPONENT_WIDTH) - exp_sum_t'(1);
localparam exp_sum_t MAX_RSFT_S        = exp_sum_t'(SFT_DATA_W);

// Final polynomial sum in Q3.W_F
acc_s_t              y_acc_s;

// Boundary normalization signals
logic                y_neg;
logic                y_ge_two;
logic                y_lt_one;
norm_frac_t          norm_frac;
logic                norm_sticky_extra;
exp_sum_t            exp_adj;

// Packed normalized mantissa + GRS
fp_ext_mant_t        ext_mant_norm;
grs_s                grs_norm;
sft_data_t           sft_data_norm;

// Post-processing exponent & shift pre-calculation
exp_sum_t            exp_biased;
exp_sum_t            raw_rsft_s;
logic                finite_ovfl;
logic                finite_udfl;

// Polynomial summary
// Note: Using offset-binary p1/p2 to eliminate wide sign-extension fanout
`GENERATE_START
if (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) begin : g_acc_quadratic
    typedef logic [POLY_TERM_P1_W - 1:0] p1_u_t;
    typedef logic [POLY_TERM_P2_W - 1:0] p2_u_t;

    p1_u_t  p1_off;
    p2_u_t  p2_off;
    acc_s_t c0_biased_s;

    assign p1_off                = p1_u_t'(poly_term_p1_in) ^ (p1_u_t'(1) << (POLY_TERM_P1_W - 1));
    assign p2_off                = p2_u_t'(poly_term_p2_in) ^ (p2_u_t'(1) << (POLY_TERM_P2_W - 1));
    assign c0_biased_s           = signed'({1'b0, poly_c0_adj_in}) - (P1_BIAS_S + P2_BIAS_S);

    assign y_acc_s               = c0_biased_s +
        signed'({{(ACC_WIDTH - POLY_TERM_P1_W){1'b0}}, p1_off}) +
        signed'({{(ACC_WIDTH - POLY_TERM_P2_W){1'b0}}, p2_off});
end : g_acc_quadratic
else begin : g_acc_linear
    // For linter
    logic _unused_quad;

    typedef logic [POLY_TERM_P1_W - 1:0] p1_u_t;

    p1_u_t  p1_off;
    acc_s_t c0_biased_s;

    assign p1_off                = p1_u_t'(poly_term_p1_in) ^ (p1_u_t'(1) << (POLY_TERM_P1_W - 1));
    assign c0_biased_s           = signed'({1'b0, poly_c0_adj_in}) - P1_BIAS_S;
    assign y_acc_s               = c0_biased_s + signed'({{(ACC_WIDTH - POLY_TERM_P1_W){1'b0}}, p1_off});

    // For linter
    assign _unused_quad          = &{1'b0, poly_term_p2_in};
end : g_acc_linear
`GENERATE_END

// Boundary range detection on Q3.W_F accumulator output
assign y_neg                 = y_acc_s[POLY_FRAC_W + 2];
assign y_ge_two              = !y_neg && y_acc_s[POLY_FRAC_W + 1];
assign y_lt_one              = y_neg || (!y_acc_s[POLY_FRAC_W + 1] && !y_acc_s[POLY_FRAC_W]);

// 1-bit boundary normalization and exact power-of-2 bypass
always_comb begin : norm_and_bypass
    if (flags_in.exact_pow2) begin
        norm_frac         = '0;
        norm_sticky_extra = flags_in.tiny_pos_sticky;
        exp_adj           = exp_sum_t'(exp_in);
    end
    else if (y_ge_two) begin
        norm_frac         = y_acc_s[POLY_FRAC_W:1];
        norm_sticky_extra = y_acc_s[0];
        exp_adj           = exp_sum_t'(exp_in) + exp_sum_t'(1);
    end
    else if (y_lt_one) begin
        norm_frac         = '0;
        norm_sticky_extra = 1'b0;
        exp_adj           = exp_sum_t'(exp_in);
    end
    else begin
        norm_frac         = y_acc_s[POLY_FRAC_W - 1:0];
        norm_sticky_extra = 1'b0;
        exp_adj           = exp_sum_t'(exp_in);
    end
end : norm_and_bypass

// Pack mantissa and GRS
assign ext_mant_norm         = {1'b1, norm_frac[LUT_GUARD_BITS +: MANTISSA_WIDTH]};
assign grs_norm.guard        = norm_frac[LUT_GUARD_BITS - 1];
assign grs_norm.round        = norm_frac[LUT_GUARD_BITS - 2];
assign grs_norm.sticky       = (|norm_frac[LUT_GUARD_BITS - 3:0]) || norm_sticky_extra;
assign sft_data_norm         = {ext_mant_norm, grs_norm};

// Biased exponent and raw subnormal right-shift count
assign exp_biased            = exp_adj + BIAS_S;
assign raw_rsft_s            = exp_sum_t'(1) - exp_biased;
assign finite_ovfl           = !flags_in.result_pass && (flags_in.fast_ovfl || (exp_biased >= MAX_EXP_S));

// Exponent, shift amount, and FTZ underflow
`GENERATE_START
if (EN_FTZ_MODE == BOOL_FALSE) begin : g_prec_post_calc
    assign finite_udfl           = 1'b0;

    always_comb begin : prec_out_calc
        if (flags_in.result_pass || finite_ovfl) begin
            sft_data_out    = '0;
            rsft_amount_out = '0;
            exp_post_out    = '0;
        end
        else if (flags_in.fast_udfl) begin
            // Sticky-only magnitude for directed rounding
            sft_data_out    = sft_data_t'(1);
            rsft_amount_out = '0;
            exp_post_out    = '0;
        end
        else if (exp_biased <= exp_sum_t'(0)) begin
            sft_data_out    = sft_data_norm;
            exp_post_out    = '0;
            if (raw_rsft_s >= MAX_RSFT_S) begin
                rsft_amount_out = sft_amt_t'(SFT_DATA_W);
            end
            else begin
                rsft_amount_out = raw_rsft_s[SFT_AMT_W - 1:0];
            end
        end
        else begin
            sft_data_out    = sft_data_norm;
            rsft_amount_out = '0;
            exp_post_out    = exp_biased[EXPONENT_WIDTH - 1:0];
        end
    end : prec_out_calc
end : g_prec_post_calc
else begin : g_ftz_post_calc
    // For linter
    logic _unused_rsft;

    assign finite_udfl           = !flags_in.result_pass &&
        !finite_ovfl &&
        (flags_in.fast_udfl || (exp_biased <= exp_sum_t'(0)));

    always_comb begin : ftz_out_calc
        if (flags_in.result_pass || finite_ovfl || finite_udfl) begin
            sft_data_out    = '0;
            rsft_amount_out = '0;
            exp_post_out    = '0;
        end
        else begin
            sft_data_out    = sft_data_norm;
            rsft_amount_out = '0;
            exp_post_out    = exp_biased[EXPONENT_WIDTH - 1:0];
        end
    end : ftz_out_calc

    // For linter
    assign _unused_rsft          = &{1'b0, raw_rsft_s};
end : g_ftz_post_calc
`GENERATE_END

assign flags_out.finite_ovfl = finite_ovfl;
assign flags_out.finite_udfl = finite_udfl;

// Pass flags
always_comb begin : flags_pass
    flags_out.result_sign   = flags_in.result_sign;

    flags_out.result_pass   = flags_in.result_pass;
    flags_out.pass_nan      = flags_in.pass_nan;
    flags_out.pass_inf      = flags_in.pass_inf;
    flags_out.pass_zero     = flags_in.pass_zero;
    flags_out.pass_div_zero = flags_in.pass_div_zero;
end : flags_pass

endmodule : hsf4_pacc
