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
// RELEASE VERSION: 1.0
// VERSION DESCRIPTION: Split PACC into S1 and S2
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition
// 0.2        O. Tsusaki    2026/12/19    Accept resolved LUT geometry params
// 0.3        O. Tsusaki    2026/12/19    Bias p1/p2 to offset-binary in sum
// 1.0        O. Tsusaki    2026/12/19    Split PACC into S1 (accumulation and
//                                        1-bit boundary norm) and S2 (exponent
//                                        biasing, GRS packing, subnormal shift)
//                                        with optional intra-stage slice ports.
//-------------------------------------------------------------------------
// PURPOSE: Polynomial accumulation and normalization unit (stage) of HSF4
//          pipelined FPSFU.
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

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Polynomial accumulation and normalization unit (stage) of HSF4 pipelined FPSFU.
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
    `LP_MODULE int EXP_SUM_W                 = OUT_EXP_W + 1,
    `LP_MODULE int SFT_DATA_W                = MANTISSA_WIDTH + 4,
    `LP_MODULE int SFT_AMT_W                 = $clog2(SFT_DATA_W + 1)
)
(
    // Input from PMUL
    input  logic        [POLY_C0_ADJ_W - 1:0]  poly_c0_adj_in,
    input  logic signed [POLY_TERM_P1_W - 1:0] poly_term_p1_in,
    input  logic signed [POLY_TERM_P2_W - 1:0] poly_term_p2_in,
    input  logic signed [OUT_EXP_W - 1:0]      exp_in,
    input  pmul_flags_s                        flags_in,

    // S1 output
    output logic        [POLY_FRAC_W - 1:0]    s1_norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]      s1_exp_adj_out,
    output pacc_s1_flags_s                     s1_flags_out,

    // S2 input
    input  logic        [POLY_FRAC_W - 1:0]    s2_norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]      s2_exp_adj_in,
    input  pacc_s1_flags_s                     s2_flags_in,

    // Output to Postproc
    output logic        [SFT_DATA_W - 1:0]     sft_data_out,
    output logic        [SFT_AMT_W - 1:0]      rsft_amount_out,
    output logic        [EXPONENT_WIDTH - 1:0] exp_post_out,
    output pacc_flags_s                        flags_out
);

hsf4_pacc_s1 #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_POLY_TYPE (LUT_POLY_TYPE ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
pacc_s1_inst (
    .poly_c0_adj_in (poly_c0_adj_in  ),
    .poly_term_p1_in(poly_term_p1_in ),
    .poly_term_p2_in(poly_term_p2_in ),
    .exp_in         (exp_in          ),
    .flags_in       (flags_in        ),
    .norm_frac_out  (s1_norm_frac_out),
    .exp_adj_out    (s1_exp_adj_out  ),
    .flags_out      (s1_flags_out    )
);

hsf4_pacc_s2 #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .EN_FTZ_MODE   (EN_FTZ_MODE   ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
pacc_s2_inst (
    .norm_frac_in   (s2_norm_frac_in),
    .exp_adj_in     (s2_exp_adj_in  ),
    .flags_in       (s2_flags_in    ),
    .sft_data_out   (sft_data_out   ),
    .rsft_amount_out(rsft_amount_out),
    .exp_post_out   (exp_post_out   ),
    .flags_out      (flags_out      )
);

endmodule : hsf4_pacc
