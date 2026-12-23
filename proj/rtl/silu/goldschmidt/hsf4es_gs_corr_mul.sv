//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_gs_corr_mul.sv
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
// PURPOSE: Goldschmidt correction multiplication unit of HSF4ES.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// LUT_GUARD_BITS  >=4     Internal fractional guard   4
//                         bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Goldschmidt correction multiplication unit of HSF4ES
module hsf4es_gs_corr_mul
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    parameter int LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W       = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BYPASS_FRAC_W = MANTISSA_WIDTH + 2,
    `LP_MODULE int GS_NUM_W          = POLY_FRAC_W + 2,
    `LP_MODULE int GS_EPS_W          = hsf4es_gs_eps_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int CORR_TERM_W       = hsf4es_gs_corr_term_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W        = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W         = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W         = OUT_EXP_W + 1
)
(
    // Goldschmidt multiplication inputs
    input  logic        [GS_NUM_W - 1:0]          gs_num_in,
    input  logic signed [GS_EPS_W - 1:0]          gs_eps_in,

    // Unbiased result exponent: SiLU(x) exponent or exp(x) exponent
    input  logic signed [EXP_SUM_W - 1:0]         result_exp_in,

    // exp(x) mantissa + guard + round bypass and control flags
    input  logic        [EXP_BYPASS_FRAC_W - 1:0] exp_norm_frac_in,
    input  es_gs_flags_s                          flags_in,

    // Goldschmidt correction outputs
    output logic        [GS_NUM_W - 1:0]          gs_num_out,
    output logic signed [CORR_TERM_W - 1:0]       corr_term_out,

    // Pass-through result exponent, exp(x) bypass, and flags
    output logic signed [EXP_SUM_W - 1:0]         result_exp_out,
    output logic        [EXP_BYPASS_FRAC_W - 1:0] exp_norm_frac_out,
    output es_gs_flags_s                          flags_out
);

localparam int GS_ITERS = hsf4es_gs_iters(MANTISSA_WIDTH);

// Goldschmidt correction product
`GENERATE_START
if (GS_ITERS > 0) begin : g_gs_corr_mul_on
    localparam int SEED_FRAC_W   = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);
    localparam int NUM_HI_FRAC_W = (POLY_FRAC_W > SEED_FRAC_W) ? SEED_FRAC_W : POLY_FRAC_W;
    localparam int NUM_HI_W      = NUM_HI_FRAC_W + 2;
    localparam int CORR_PROD_W   = (NUM_HI_W + 1) + GS_EPS_W;

    typedef logic        [NUM_HI_W - 1:0]    num_hi_t;
    typedef logic signed [GS_EPS_W - 1:0]    gs_eps_s_t;
    typedef logic signed [CORR_PROD_W - 1:0] corr_prod_s_t;

    num_hi_t      num_hi;
    gs_eps_s_t    gs_eps_eff_s;
    corr_prod_s_t corr_prod_s;

    // For linter
    logic         _unused_corr_prod_lo;

    assign num_hi                = gs_num_in[GS_NUM_W - 1 -: NUM_HI_W];
    assign gs_eps_eff_s          = flags_in.rcp_exact_one ? '0 : gs_eps_in;
    assign corr_prod_s           = corr_prod_s_t'(signed'({1'b0, num_hi})) * corr_prod_s_t'(gs_eps_eff_s);
    assign corr_term_out         = corr_prod_s[CORR_PROD_W - 1:NUM_HI_FRAC_W];

    // For linter
    assign _unused_corr_prod_lo  = &{1'b0, corr_prod_s[NUM_HI_FRAC_W - 1:0]};
end : g_gs_corr_mul_on
else begin : g_gs_corr_mul_off
    // For linter
    logic _unused_gs_eps;

    assign corr_term_out         = '0;

    // For linter
    assign _unused_gs_eps        = &{1'b0, gs_eps_in};
end : g_gs_corr_mul_off
`GENERATE_END

// Pass numerator, exponent, bypass signals, and flags
always_comb begin : pass_data_flags
    gs_num_out        = gs_num_in;
    result_exp_out    = result_exp_in;
    exp_norm_frac_out = exp_norm_frac_in;
    flags_out         = flags_in;
end : pass_data_flags

endmodule : hsf4es_gs_corr_mul
