//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_denom_c0_pre.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/20    First Edition
//-------------------------------------------------------------------------
// PURPOSE: SiLU denominator C0 preparation unit of HSF4ES. Computes the
//          adjusted C0 term for (1 + e^y) in parallel with polynomial
//          multiplication.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32            Exponent bit width          8
// MANTISSA_WIDTH  1-23            Mantissa bit width          23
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

// SiLU denominator C0 preparation unit of HSF4ES
module hsf4es_denom_c0_pre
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
    `LP_MODULE int C0_EFF_W                  = POLY_FRAC_W + 5
)
(
    input  logic        [POLY_C0_ADJ_W - 1:0] poly_c0_adj_in,
    input  logic signed [OUT_EXP_W - 1:0]     exp_in,
    input  logic                              exact_pow2_in,
    input  logic                              is_silu_in,

    output logic signed [C0_EFF_W - 1:0]      c0_eff_out
);

localparam int               EXP_SUM_W     = OUT_EXP_W + 1;
localparam int               SFT_AMT_W     = $clog2(POLY_FRAC_W + 3);
localparam int               P1_EXT_W      = POLY_TERM_P1_W + 2;
localparam int               P2_EXT_W      = POLY_TERM_P2_W + 2;

typedef logic        [POLY_C0_ADJ_W - 1:0] c0_adj_t;
typedef logic        [C0_EFF_W - 1:0]      c0_ext_u_t;
typedef logic signed [C0_EFF_W - 1:0]      c0_ext_s_t;
typedef logic signed [EXP_SUM_W - 1:0]     exp_sum_t;
typedef logic        [SFT_AMT_W - 1:0]     sft_amt_t;

localparam c0_adj_t          DENOM_ONE     = c0_adj_t'(1) << POLY_FRAC_W;
localparam c0_ext_s_t        DENOM_ONE_EXT = c0_ext_s_t'(1) << (POLY_FRAC_W + 2);
localparam exp_sum_t         MAX_POS_EXP_S = exp_sum_t'(POLY_FRAC_W);
localparam c0_ext_s_t        P1_BIAS_EXT_S = c0_ext_s_t'(1) << (P1_EXT_W - 1);
localparam c0_ext_s_t        P2_BIAS_EXT_S = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
(c0_ext_s_t'(1) << (P2_EXT_W - 1)) : '0;
localparam c0_ext_s_t        TOTAL_BIAS_S  = P1_BIAS_EXT_S + P2_BIAS_EXT_S;

exp_sum_t                    exp_in_s;
exp_sum_t                    neg_exp_mag;
sft_amt_t                    exp_rsft_amt;
sft_amt_t                    one_rsft_amt;

c0_adj_t                     c0_sel;
c0_ext_u_t                   c0_base_u;
c0_ext_s_t                   c0_base_s;
c0_ext_s_t                   c0_shifted_s;
c0_ext_s_t                   one_aligned_s;
c0_ext_s_t                   c0_unbiased_s;

// For linter
logic                        _unused_ok;

assign exp_in_s                            = exp_sum_t'(exp_in);
assign neg_exp_mag                         = -exp_in_s;
assign exp_rsft_amt                        = neg_exp_mag[SFT_AMT_W - 1:0];
assign one_rsft_amt                        = exp_in_s[SFT_AMT_W - 1:0];

assign c0_sel                              = exact_pow2_in ? DENOM_ONE : poly_c0_adj_in;
assign c0_base_u                           = {1'b0, c0_sel, 2'b00};
assign c0_base_s                           = signed'(c0_base_u);
assign c0_shifted_s                        = signed'(c0_base_u >> exp_rsft_amt);
assign one_aligned_s                       = c0_ext_s_t'(1) << (sft_amt_t'(POLY_FRAC_W + 2) - one_rsft_amt);

always_comb begin : c0_pre_mux
    if (!is_silu_in) begin
        c0_unbiased_s = c0_base_s;
    end
    else if (exp_in_s[EXP_SUM_W - 1]) begin
        c0_unbiased_s = DENOM_ONE_EXT + c0_shifted_s + c0_ext_s_t'(2);
    end
    else if (exp_in_s <= MAX_POS_EXP_S) begin
        c0_unbiased_s = c0_base_s + one_aligned_s;
    end
    else begin
        c0_unbiased_s = c0_base_s;
    end
end : c0_pre_mux

assign c0_eff_out                          = c0_unbiased_s - TOTAL_BIAS_S;

// For linter
assign _unused_ok                          = &{1'b0, neg_exp_mag[EXP_SUM_W - 1:SFT_AMT_W]};

endmodule : hsf4es_denom_c0_pre
