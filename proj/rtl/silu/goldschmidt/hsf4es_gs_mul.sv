//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_gs_mul.sv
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
// PURPOSE: Goldschmidt parallel multiplication unit of HSF4ES.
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

// Goldschmidt parallel multiplication unit of HSF4ES
module hsf4es_gs_mul
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    parameter int LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W   = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int GS_RCP_SEED_W = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH),
    `LP_MODULE int GS_NUM_W      = POLY_FRAC_W + 2,
    `LP_MODULE int GS_EPS_W      = hsf4es_gs_eps_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W    = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W     = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W     = OUT_EXP_W + 1
)
(
    input  logic        [MANTISSA_WIDTH:0]    x_mant_in,
    input  logic signed [OUT_EXP_W - 1:0]     x_exp_in,
    input  logic        [GS_RCP_SEED_W - 1:0] rcp_seed_in,
    input  logic        [POLY_FRAC_W - 1:0]   denom_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]     denom_exp_in,
    input  logic        [POLY_FRAC_W - 1:0]   exp_norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]     exp_adj_in,
    input  es_gs_flags_s                      flags_in,

    output logic        [GS_NUM_W - 1:0]      gs_num_out,
    output logic signed [GS_EPS_W - 1:0]      gs_eps_out,
    output logic signed [EXP_SUM_W - 1:0]     silu_exp_out,
    output logic        [POLY_FRAC_W - 1:0]   exp_norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]     exp_adj_out,
    output logic        [MANTISSA_WIDTH:0]    x_mant_out,
    output logic signed [OUT_EXP_W - 1:0]     x_exp_out,
    output es_gs_flags_s                      flags_out
);

localparam int GS_ITERS       = hsf4es_gs_iters(MANTISSA_WIDTH);
localparam int SEED_FRAC_W    = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);
localparam int NUM_PROD_W     = (MANTISSA_WIDTH + 1) + GS_RCP_SEED_W;
localparam int NUM_PROD_SHIFT = (MANTISSA_WIDTH + SEED_FRAC_W) - POLY_FRAC_W;

typedef logic        [NUM_PROD_W - 1:0] num_prod_t;
typedef logic signed [EXP_SUM_W - 1:0]  exp_sum_t;

// Numerator product
num_prod_t     num_prod;

// Numerator multiplication and alignment
assign num_prod            = num_prod_t'(x_mant_in) * num_prod_t'(rcp_seed_in);

`GENERATE_START
if (NUM_PROD_SHIFT > 0) begin : g_num_rshift
    // For linter
    logic _unused_num_prod_lo;

    assign gs_num_out                           = num_prod[NUM_PROD_W - 1 -: GS_NUM_W];

    // For linter
    assign _unused_num_prod_lo                  = &{1'b0, num_prod[NUM_PROD_SHIFT - 1:0]};
end : g_num_rshift
else if (NUM_PROD_SHIFT == 0) begin : g_num_exact
    assign gs_num_out                           = num_prod;
end : g_num_exact
else begin : g_num_lshift
    assign gs_num_out                           = {num_prod, {(-NUM_PROD_SHIFT){1'b0}}};
end : g_num_lshift
`GENERATE_END

// Unbiased SiLU exponent
assign silu_exp_out        = exp_sum_t'(x_exp_in) - denom_exp_in - exp_sum_t'(1);

// Residual eps calculation
`GENERATE_START
if (GS_ITERS > 0) begin : g_gs_iter_on
    localparam int DENOM_MUL_TARGET_W           = max(MANTISSA_WIDTH + 2, POLY_FRAC_W - SEED_FRAC_W);
    localparam int DENOM_MUL_FRAC_W             = (POLY_FRAC_W > DENOM_MUL_TARGET_W) ?
        DENOM_MUL_TARGET_W : POLY_FRAC_W;
    localparam int DENOM_DROP_W                 = POLY_FRAC_W - DENOM_MUL_FRAC_W;
    localparam int DENOM_PROD_W                 = (DENOM_MUL_FRAC_W + 1) + GS_RCP_SEED_W;
    localparam int EPS_RSHIFT                   = (DENOM_MUL_FRAC_W + SEED_FRAC_W + 1) - POLY_FRAC_W;

    typedef logic        [DENOM_MUL_FRAC_W:0] denom_mul_a_t;
    typedef logic        [DENOM_PROD_W - 1:0] denom_prod_t;
    typedef logic signed [DENOM_PROD_W - 1:0] eps_raw_s_t;

    denom_mul_a_t denom_mul_a;
    denom_prod_t  denom_prod;
    eps_raw_s_t   eps_raw_s;
    eps_raw_s_t   eps_aligned_s;

    // For linter
    logic         _unused_eps_hi;

    assign denom_mul_a                          = {1'b1, denom_frac_in[POLY_FRAC_W - 1 -: DENOM_MUL_FRAC_W]};
    assign denom_prod                           = denom_prod_t'(denom_mul_a) * denom_prod_t'(rcp_seed_in);
    assign eps_raw_s                            = eps_raw_s_t'({denom_prod[DENOM_PROD_W - 1],
                ~denom_prod[DENOM_PROD_W - 2:0]});
    assign eps_aligned_s                        = eps_raw_s >>> EPS_RSHIFT;
    assign gs_eps_out                           = eps_aligned_s[GS_EPS_W - 1:0];

    if (DENOM_DROP_W > 0) begin : g_denom_drop_unused
        // For linter
        logic _unused_denom_drop;

        assign _unused_denom_drop               = &{1'b0, denom_frac_in[DENOM_DROP_W - 1:0]};
    end : g_denom_drop_unused

    // For linter
    assign _unused_eps_hi                       = &{1'b0, eps_aligned_s[DENOM_PROD_W - 1:GS_EPS_W]};
end : g_gs_iter_on
else begin : g_gs_iter_off
    // For linter
    logic _unused_denom_frac;

    assign gs_eps_out                           = '0;

    // For linter
    assign _unused_denom_frac                   = &{1'b0, denom_frac_in};
end : g_gs_iter_off
`GENERATE_END

// Pass bypass signals and flags
always_comb begin : pass_flags
    exp_norm_frac_out = exp_norm_frac_in;
    exp_adj_out       = exp_adj_in;
    x_mant_out        = x_mant_in;
    x_exp_out         = x_exp_in;
    flags_out         = flags_in;
end : pass_flags

endmodule : hsf4es_gs_mul
