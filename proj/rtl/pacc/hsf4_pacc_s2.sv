//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_pacc_s2.sv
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
// PURPOSE: Part (stage) II of polynomial accumulation and normalization unit
//          (PACC) for HSF4-family pipelined FPSFU.
//          Packs normalized mantissa + GRS, adds exponent bias, detects
//          finite overflow/underflow, and pre-calculates subnormal right-shift
//          amount for post-processing.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32    Exponent bit width          8
// MANTISSA_WIDTH     1-23    Mantissa bit width          23
// EN_FTZ_MODE        bool_e  Enable FTZ output flushing  BOOL_FALSE
// LUT_GUARD_BITS     >=4     Internal fractional guard   4
//                            bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Part (stage) II of polynomial accumulation and normalization unit (PACC).
module hsf4_pacc_s2
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_FTZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W  = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W   = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W   = OUT_EXP_W + 1,
    `LP_MODULE int SFT_DATA_W  = MANTISSA_WIDTH + 4,
    `LP_MODULE int SFT_AMT_W   = $clog2(SFT_DATA_W + 1)
)
(
    input  logic        [POLY_FRAC_W - 1:0]    norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]      exp_adj_in,
    input  pacc_s1_flags_s                     flags_in,

    output logic        [SFT_DATA_W - 1:0]     sft_data_out,
    output logic        [SFT_AMT_W - 1:0]      rsft_amount_out,
    output logic        [EXPONENT_WIDTH - 1:0] exp_post_out,
    output pacc_flags_s                        flags_out
);

`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

typedef logic signed [EXP_SUM_W - 1:0]  exp_sum_t;
typedef logic        [SFT_DATA_W - 1:0] sft_data_t;
typedef logic        [SFT_AMT_W - 1:0]  sft_amt_t;

// Exponent bias and range bounds
localparam exp_sum_t BIAS_S        = (exp_sum_t'(1) << (EXPONENT_WIDTH - 1)) - exp_sum_t'(1);
localparam exp_sum_t MAX_EXP_S     = (exp_sum_t'(1) << EXPONENT_WIDTH) - exp_sum_t'(1);
localparam exp_sum_t MAX_RSFT_S    = exp_sum_t'(SFT_DATA_W);

// Packed normalized mantissa + GRS
fp_ext_mant_t        ext_mant_norm;
grs_s                grs_norm;
sft_data_t           sft_data_norm;

// Post-processing exponent & shift pre-calculation
exp_sum_t            exp_biased;
exp_sum_t            raw_rsft_s;
logic                finite_ovfl;
logic                finite_udfl;

// Pack mantissa and GRS
assign ext_mant_norm         = {1'b1, norm_frac_in[LUT_GUARD_BITS +: MANTISSA_WIDTH]};
assign grs_norm.guard        = norm_frac_in[LUT_GUARD_BITS - 1];
assign grs_norm.round        = norm_frac_in[LUT_GUARD_BITS - 2];
assign grs_norm.sticky       = (|norm_frac_in[LUT_GUARD_BITS - 3:0]) || flags_in.norm_sticky_extra;
assign sft_data_norm         = {ext_mant_norm, grs_norm};

// Biased exponent and raw subnormal right-shift count
assign exp_biased            = exp_adj_in + BIAS_S;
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
always_comb begin : pass_flags
    flags_out.result_sign   = flags_in.result_sign;

    flags_out.result_pass   = flags_in.result_pass;
    flags_out.pass_nan      = flags_in.pass_nan;
    flags_out.pass_inf      = flags_in.pass_inf;
    flags_out.pass_zero     = flags_in.pass_zero;
    flags_out.pass_div_zero = flags_in.pass_div_zero;
end : pass_flags

endmodule : hsf4_pacc_s2
