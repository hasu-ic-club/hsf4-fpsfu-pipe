//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_gs_corr_acc.sv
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
// PURPOSE: Goldschmidt correction accumulation, result merge, and GRS
//          packing unit of HSF4ES.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// EN_FTZ_MODE     bool_e  Enable FTZ output flushing  BOOL_FALSE
// LUT_GUARD_BITS  >=4     Internal fractional guard   4
//                         bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Goldschmidt correction accumulation, result merge, and GRS packing unit of HSF4ES
module hsf4es_gs_corr_acc
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_FTZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W       = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BYPASS_FRAC_W = MANTISSA_WIDTH + 2,
    `LP_MODULE int GS_NUM_W          = POLY_FRAC_W + 2,
    `LP_MODULE int CORR_TERM_W       = hsf4es_gs_corr_term_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W        = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W         = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W         = OUT_EXP_W + 1,
    `LP_MODULE int SFT_DATA_W        = MANTISSA_WIDTH + 4,
    `LP_MODULE int SFT_AMT_W         = $clog2(SFT_DATA_W + 1)
)
(
    // Input from gs_corr_mul
    input  logic        [GS_NUM_W - 1:0]          gs_num_in,
    input  logic signed [CORR_TERM_W - 1:0]       corr_term_in,
    // Unbiased result exponent: SiLU(x) exponent or exp(x) exponent
    input  logic signed [EXP_SUM_W - 1:0]         result_exp_in,
    input  logic        [EXP_BYPASS_FRAC_W - 1:0] exp_norm_frac_in,
    input  es_gs_flags_s                          flags_in,

    // S1 output
    output logic        [POLY_FRAC_W - 1:0]    s1_norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]      s1_exp_adj_out,
    output pacc_s1_flags_s                     s1_flags_out,

    // S2 input
    input  logic        [POLY_FRAC_W - 1:0]    s2_norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]      s2_exp_adj_in,
    input  pacc_s1_flags_s                     s2_flags_in,

    // Output to postproc
    output logic        [SFT_DATA_W - 1:0]     sft_data_out,
    output logic        [SFT_AMT_W - 1:0]      rsft_amount_out,
    output logic        [EXPONENT_WIDTH - 1:0] exp_post_out,
    output pacc_flags_s                        flags_out
);

hsf4es_gs_corr_acc_s1 #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
gs_corr_acc_s1_inst (
    .gs_num_in       (gs_num_in       ),
    .corr_term_in    (corr_term_in    ),
    .result_exp_in   (result_exp_in   ),
    .exp_norm_frac_in(exp_norm_frac_in),
    .flags_in        (flags_in        ),
    .norm_frac_out   (s1_norm_frac_out),
    .exp_adj_out     (s1_exp_adj_out  ),
    .flags_out       (s1_flags_out    )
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

endmodule : hsf4es_gs_corr_acc
