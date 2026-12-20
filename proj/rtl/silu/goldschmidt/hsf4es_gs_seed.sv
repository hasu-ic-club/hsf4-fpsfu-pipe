//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_gs_seed.sv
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
// PURPOSE: Reciprocal seed approximation unit of HSF4ES.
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

// Reciprocal seed approximation unit of HSF4ES
module hsf4es_gs_seed
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4es_gs_lut_tables_pkg::*;
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    parameter int LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W   = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                  LUT_GUARD_BITS
    ),
    `LP_MODULE int GS_RCP_SEED_W = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH),
    `LP_MODULE int EXP_BASE_W    = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W     = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W     = OUT_EXP_W + 1
)
(
    input  logic        [POLY_FRAC_W - 1:0]   denom_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]     denom_exp_in,
    input  logic        [POLY_FRAC_W - 1:0]   exp_norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]     exp_adj_in,
    input  logic        [MANTISSA_WIDTH:0]    x_mant_in,
    input  logic signed [OUT_EXP_W - 1:0]     x_exp_in,
    input  es_gs_flags_s                      flags_in,

    output logic        [GS_RCP_SEED_W - 1:0] rcp_seed_out,
    output logic        [POLY_FRAC_W - 1:0]   denom_frac_out,
    output logic signed [EXP_SUM_W - 1:0]     denom_exp_out,
    output logic        [POLY_FRAC_W - 1:0]   exp_norm_frac_out,
    output logic signed [EXP_SUM_W - 1:0]     exp_adj_out,
    output logic        [MANTISSA_WIDTH:0]    x_mant_out,
    output logic signed [OUT_EXP_W - 1:0]     x_exp_out,
    output es_gs_flags_s                      flags_out
);

localparam int  SEED_TIER_ID        = hsf4es_gs_seed_tier_id(MANTISSA_WIDTH);
localparam int  SEED_LUT_DEPTH_EXP2 = hsf4es_gs_seed_depth_exp2(MANTISSA_WIDTH);
localparam int  SEED_FRAC_W         = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);

typedef logic [SEED_LUT_DEPTH_EXP2 - 1:0] seed_lut_addr_t;

// Segment index
seed_lut_addr_t seed_lut_addr;

`GENERATE_START
if (POLY_FRAC_W >= SEED_LUT_DEPTH_EXP2) begin : g_addr_slice
    assign seed_lut_addr             = denom_frac_in[POLY_FRAC_W - 1 -: SEED_LUT_DEPTH_EXP2];
end : g_addr_slice
else begin : g_addr_pad
    assign seed_lut_addr             = {denom_frac_in, {(SEED_LUT_DEPTH_EXP2 - POLY_FRAC_W){1'b0}}};
end : g_addr_pad
`GENERATE_END

// Seed LUT evaluation
`GENERATE_START
if (SEED_TIER_ID == 0) begin : g_seed_direct
    typedef logic [SEED_FRAC_W - 1:0] seed_lut_data_t;

    seed_lut_data_t seed_lut_data;

    assign seed_lut_data             = GS_TIER0_LUT[seed_lut_addr];
    assign rcp_seed_out              = {1'b1, seed_lut_data};
end : g_seed_direct
else begin : g_seed_linear
    localparam int SEED_C0_W         = SEED_FRAC_W;
    localparam int SEED_C1_FRAC_W    = max(SEED_FRAC_W - SEED_LUT_DEPTH_EXP2, HSF4ES_GS_MIN_C1_FRAC_W);
    localparam int SEED_C1_W         = SEED_C1_FRAC_W + 2;
    localparam int SEED_LUT_DATA_W   = SEED_C0_W + SEED_C1_W;
    localparam int SEED_DELTA_W      = max(SEED_FRAC_W - SEED_LUT_DEPTH_EXP2 + 1, 2);
    localparam int REM_BITS          = POLY_FRAC_W - SEED_LUT_DEPTH_EXP2;
    localparam int LINEAR_PROD_W     = SEED_C1_W + SEED_DELTA_W;
    localparam int LINEAR_PROD_SHIFT = (SEED_C1_FRAC_W + SEED_LUT_DEPTH_EXP2 + SEED_DELTA_W) - SEED_FRAC_W;
    localparam int SEED_MAC_W        = SEED_FRAC_W + LINEAR_PROD_SHIFT + 2;

    typedef logic        [SEED_DELTA_W - 1:0]    seed_delta_u_t;
    typedef logic signed [SEED_DELTA_W - 1:0]    seed_delta_s_t;
    typedef logic        [SEED_LUT_DATA_W - 1:0] seed_lut_data_t;
    typedef logic        [SEED_C0_W - 1:0]       seed_c0_t;
    typedef logic signed [SEED_C1_W - 1:0]       seed_c1_t;
    typedef logic signed [LINEAR_PROD_W - 1:0]   linear_prod_s_t;
    typedef logic signed [SEED_MAC_W - 1:0]      seed_mac_s_t;

    // Residual
    seed_delta_u_t  seed_delta_u;
    seed_delta_s_t  seed_delta_s;

    // LUT coefficients
    seed_lut_data_t seed_lut_data;
    seed_c0_t       seed_c0;
    seed_c1_t       seed_c1;

    // Linear approximation
    linear_prod_s_t linear_prod_s;
    seed_mac_s_t    seed_mac_s;

    // For linter
    logic           _unused_seed_mac;

    if (REM_BITS >= SEED_DELTA_W) begin : g_delta_full
        assign seed_delta_u  = denom_frac_in[REM_BITS - 1 -: SEED_DELTA_W];
    end : g_delta_full
    else if (REM_BITS > 0) begin : g_delta_pad
        assign seed_delta_u  = {denom_frac_in[REM_BITS - 1:0], {(SEED_DELTA_W - REM_BITS){1'b0}}};
    end : g_delta_pad
    else begin : g_delta_zero
        assign seed_delta_u  = '0;
    end : g_delta_zero

    if (SEED_TIER_ID == 1) begin : g_lut_tier1
        assign seed_lut_data = GS_TIER1_LUT[seed_lut_addr];
    end : g_lut_tier1
    else begin : g_lut_tier2
        assign seed_lut_data = GS_TIER2_LUT[seed_lut_addr];
    end : g_lut_tier2

    assign seed_delta_s              = seed_delta_s_t'({~seed_delta_u[SEED_DELTA_W - 1], seed_delta_u[SEED_DELTA_W - 2:0]});
    assign seed_c0                   = seed_lut_data[SEED_LUT_DATA_W - 1 -: SEED_C0_W];
    assign seed_c1                   = signed'(seed_lut_data[SEED_C1_W - 1:0]);

    assign linear_prod_s             = linear_prod_s_t'(seed_c1) * linear_prod_s_t'(seed_delta_s);
    assign seed_mac_s                = (seed_mac_s_t'(signed'({2'b01, seed_c0})) <<< LINEAR_PROD_SHIFT) +
        seed_mac_s_t'(linear_prod_s);
    assign rcp_seed_out              = seed_mac_s[LINEAR_PROD_SHIFT +: GS_RCP_SEED_W];

    // For linter
    assign _unused_seed_mac          = &{1'b0,
            seed_mac_s[SEED_MAC_W - 1],
            seed_mac_s[LINEAR_PROD_SHIFT - 1:0]
        };
end : g_seed_linear
`GENERATE_END

// Pass denominator, bypass signals, and flags
always_comb begin : pass_denom_flags
    denom_frac_out    = denom_frac_in;
    denom_exp_out     = denom_exp_in;
    exp_norm_frac_out = exp_norm_frac_in;
    exp_adj_out       = exp_adj_in;
    x_mant_out        = x_mant_in;
    x_exp_out         = x_exp_in;
    flags_out         = flags_in;
end : pass_denom_flags

endmodule : hsf4es_gs_seed
