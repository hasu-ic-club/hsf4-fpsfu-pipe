//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_gs_corr_acc_s1.sv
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
// PURPOSE: Part (stage) I of correction accumulation and normalization
//          unit (GS_CORR_ACC) of HSF4ESM.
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

// Part (stage) I of correction accumulation and normalization unit of HSF4ESM
module hsf4esm_gs_corr_acc_s1
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    parameter int LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int GS_NUM_W    = POLY_FRAC_W + 2,
    `LP_MODULE int CORR_TERM_W = hsf4es_gs_corr_term_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W  = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W   = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W   = OUT_EXP_W + 1
)
(
    // Primary product and correction / low-slice term
    input  logic        [GS_NUM_W - 1:0]    gs_num_in,
    input  logic signed [CORR_TERM_W - 1:0] corr_term_in,

    // Unbiased result exponent and control flags
    input  logic signed [EXP_SUM_W - 1:0]   result_exp_in,
    input  es_gs_flags_s                    flags_in,

    // Normalized output and control flags
    output logic        [POLY_FRAC_W - 1:0] norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]   exp_adj_out,
    output pacc_s1_flags_s                  flags_out
);

localparam int GS_ITERS   = hsf4es_gs_iters(MANTISSA_WIDTH);
localparam int ACC_W      = GS_NUM_W + 1;

typedef logic signed [ACC_W - 1:0]     acc_s_t;
typedef logic signed [EXP_SUM_W - 1:0] exp_sum_t;

// Combined mantissa
acc_s_t        acc_s;
logic          acc_neg;
logic          acc_ge_two;
logic          acc_lt_one;

// For linter
logic          _unused_ok;

// Combine primary product and correction / low-slice term
`GENERATE_START
if (GS_ITERS > 0) begin : g_gs_corr_acc_on
    assign acc_s             = signed'({1'b0, gs_num_in}) + acc_s_t'(corr_term_in);
end : g_gs_corr_acc_on
else begin : g_gs_corr_acc_off
    // For linter
    logic _unused_corr_term;

    assign acc_s             = signed'({1'b0, gs_num_in});

    // For linter
    assign _unused_corr_term = &{1'b0, corr_term_in};
end : g_gs_corr_acc_off
`GENERATE_END

// 1-bit normalization
assign acc_neg                     = acc_s[POLY_FRAC_W + 2];
assign acc_ge_two                  = !acc_neg && acc_s[POLY_FRAC_W + 1];
assign acc_lt_one                  = acc_neg || (!acc_s[POLY_FRAC_W + 1] && !acc_s[POLY_FRAC_W]);

always_comb begin : result_norm
    if (acc_ge_two) begin
        norm_frac_out = acc_s[POLY_FRAC_W:1];
        exp_adj_out   = result_exp_in + exp_sum_t'(1);
    end
    else if (acc_lt_one) begin
        norm_frac_out = {acc_s[POLY_FRAC_W - 2:0], 1'b0};
        exp_adj_out   = result_exp_in - exp_sum_t'(1);
    end
    else begin
        norm_frac_out = acc_s[POLY_FRAC_W - 1:0];
        exp_adj_out   = result_exp_in;
    end
end : result_norm

// Preserve shifted-out LSB sticky bit on 1-bit right normalization
assign flags_out.norm_sticky_extra = flags_in.norm_sticky_extra || (acc_ge_two && acc_s[0]);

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
end : pass_flags

// For linter
assign _unused_ok                  = &{1'b0, flags_in.is_silu, flags_in.rcp_exact_one};

endmodule : hsf4esm_gs_corr_acc_s1
