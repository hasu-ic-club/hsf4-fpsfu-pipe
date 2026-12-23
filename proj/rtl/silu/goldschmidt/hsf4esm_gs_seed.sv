//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_gs_seed.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/24    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Goldschmidt reciprocal seed approximation and multiplier
//          operand selection unit of HSF4ESM.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// EN_DAZ_MODE     bool_e  Enable DAZ input masking    BOOL_FALSE
// LUT_GUARD_BITS  >=4     Internal fractional guard   4
//                         bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Goldschmidt reciprocal seed approximation and operand selection for HSF4ESM
module hsf4esm_gs_seed
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4es_gs_lut_tables_pkg::*;
import hsf4esm_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_DAZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int POLY_FRAC_W      = hsf4_calc_lut_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int MUL_FRAC_W       = hsf4esm_mul_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int DENOM_MUL_FRAC_W = hsf4esm_denom_mul_frac_width(MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int MUL_EXP_W        = hsf4esm_mul_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    ),
    `LP_MODULE int GS_RCP_SEED_W    = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH),
    `LP_MODULE int C_LO_W           = hsf4esm_c_lo_width(MANTISSA_WIDTH),
    `LP_MODULE int C_LO_PORT_W      = max(C_LO_W, 1),
    `LP_MODULE int EXP_BASE_W       = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W        = EXP_BASE_W + 2,
    `LP_MODULE int EXP_SUM_W        = OUT_EXP_W + 1
)
(
    // Normalized polynomial sum: e^x for exp(x), or 1 + e^y denominator for SiLU(x)
    input  logic        [POLY_FRAC_W - 1:0]      norm_frac_in,
    input  logic signed [EXP_SUM_W - 1:0]        norm_exp_in,

    // Normalized x * c (for SiLU) or operand C (for exp)
    input  logic        [MUL_FRAC_W - 1:0]       mul_frac_in,
    input  logic signed [MUL_EXP_W - 1:0]        mul_exp_in,
    input  logic                                 mul_sticky_in,

    // Control flags
    input  es_gs_flags_s                         flags_in,

    // Selected multiplier operands
    output logic        [MUL_FRAC_W - 1:0]       num_a_frac_out,
    output logic        [GS_RCP_SEED_W - 1:0]    num_b_out,
    output logic        [DENOM_MUL_FRAC_W - 1:0] denom_a_frac_out,
    output logic        [C_LO_PORT_W - 1:0]      c_lo_out,

    // Pass-through exponents, sticky, and flags
    output logic signed [EXP_SUM_W - 1:0]        norm_exp_out,
    output logic signed [MUL_EXP_W - 1:0]        mul_exp_out,
    output logic                                 mul_sticky_out,
    output es_gs_flags_s                         flags_out
);

localparam int  SEED_TIER_ID        = hsf4es_gs_seed_tier_id(MANTISSA_WIDTH);
localparam int  SEED_LUT_DEPTH_EXP2 = hsf4es_gs_seed_depth_exp2(MANTISSA_WIDTH);
localparam int  SEED_FRAC_W         = hsf4es_gs_seed_frac_width(MANTISSA_WIDTH);

typedef logic [SEED_LUT_DEPTH_EXP2 - 1:0] seed_lut_addr_t;
typedef logic [SEED_FRAC_W - 1:0]         seed_frac_t;

// LUT address and high mantissa slice of operand C
seed_lut_addr_t seed_lut_addr;
seed_frac_t     c_hi_frac;

// Non-zero exp(x) fraction sticky indicator
logic           exp_inexact_sticky;

`GENERATE_START
if (POLY_FRAC_W >= SEED_LUT_DEPTH_EXP2) begin : g_addr_slice
    assign seed_lut_addr             = norm_frac_in[POLY_FRAC_W - 1 -: SEED_LUT_DEPTH_EXP2];
end : g_addr_slice
else begin : g_addr_pad
    assign seed_lut_addr             = {norm_frac_in, {(SEED_LUT_DEPTH_EXP2 - POLY_FRAC_W){1'b0}}};
end : g_addr_pad
`GENERATE_END

// Split operand C mantissa into high and low slices
`GENERATE_START
if (C_LO_W > 0) begin : g_c_split
    assign c_hi_frac                 = mul_frac_in[MUL_FRAC_W - 1 -: SEED_FRAC_W];
    assign c_lo_out                  = mul_frac_in[MUL_FRAC_W - 1 - SEED_FRAC_W -: C_LO_W];
end : g_c_split
else if (MANTISSA_WIDTH < SEED_FRAC_W) begin : g_c_pad
    assign c_hi_frac                 = {mul_frac_in[MUL_FRAC_W - 1 -: MANTISSA_WIDTH],
            {(SEED_FRAC_W - MANTISSA_WIDTH){1'b0}}};
    assign c_lo_out                  = '0;
end : g_c_pad
else begin : g_c_exact
    assign c_hi_frac                 = mul_frac_in[MUL_FRAC_W - 1 -: MANTISSA_WIDTH];
    assign c_lo_out                  = '0;
end : g_c_exact
`GENERATE_END

// Reciprocal seed evaluation (reuses C0 path for operand C high slice in exp mode)
`GENERATE_START
if (SEED_TIER_ID == 0) begin : g_seed_direct
    seed_frac_t seed_lut_data;

    always_comb begin : sel_seed_direct
        if (!flags_in.is_silu) begin
            seed_lut_data = c_hi_frac;
        end
        else if (flags_in.rcp_exact_one) begin
            seed_lut_data = '0;
        end
        else begin
            seed_lut_data = GS_TIER0_LUT[seed_lut_addr];
        end
    end : sel_seed_direct

    assign num_b_out                 = {1'b1, seed_lut_data};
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
    seed_lut_data_t seed_lut_raw;
    seed_c0_t       seed_c0;
    seed_c1_t       seed_c1;

    // Linear approximation
    linear_prod_s_t linear_prod_s;
    seed_mac_s_t    seed_mac_s;

    // For linter
    logic           _unused_seed_mac;

    if (REM_BITS >= SEED_DELTA_W) begin : g_delta_full
        assign seed_delta_u = norm_frac_in[REM_BITS - 1 -: SEED_DELTA_W];
    end : g_delta_full
    else if (REM_BITS > 0) begin : g_delta_pad
        assign seed_delta_u = {norm_frac_in[REM_BITS - 1:0], {(SEED_DELTA_W - REM_BITS){1'b0}}};
    end : g_delta_pad
    else begin : g_delta_zero
        assign seed_delta_u = '0;
    end : g_delta_zero

    if (SEED_TIER_ID == 1) begin : g_lut_tier1
        assign seed_lut_raw = GS_TIER1_LUT[seed_lut_addr];
    end : g_lut_tier1
    else begin : g_lut_tier2
        assign seed_lut_raw = GS_TIER2_LUT[seed_lut_addr];
    end : g_lut_tier2

    // Select seed coefficients before linear MAC
    always_comb begin : sel_seed_coeffs
        if (!flags_in.is_silu) begin
            seed_c0 = c_hi_frac;
            seed_c1 = '0;
        end
        else if (flags_in.rcp_exact_one) begin
            seed_c0 = '0;
            seed_c1 = '0;
        end
        else begin
            seed_c0 = seed_lut_raw[SEED_LUT_DATA_W - 1 -: SEED_C0_W];
            seed_c1 = signed'(seed_lut_raw[SEED_C1_W - 1:0]);
        end
    end : sel_seed_coeffs

    assign seed_delta_s              = seed_delta_s_t'({~seed_delta_u[SEED_DELTA_W - 1], seed_delta_u[SEED_DELTA_W - 2:0]});
    assign linear_prod_s             = linear_prod_s_t'(seed_c1) * linear_prod_s_t'(seed_delta_s);
    assign seed_mac_s                = (seed_mac_s_t'(signed'({2'b01, seed_c0})) <<< LINEAR_PROD_SHIFT) +
        seed_mac_s_t'(linear_prod_s);
    assign num_b_out                 = seed_mac_s[LINEAR_PROD_SHIFT +: GS_RCP_SEED_W];

    // For linter
    assign _unused_seed_mac          = &{1'b0,
            seed_mac_s[SEED_MAC_W - 1],
            seed_mac_s[LINEAR_PROD_SHIFT - 1:0]
        };
end : g_seed_linear
`GENERATE_END

// Select primary multiplicand and narrow secondary multiplicand
assign num_a_frac_out              = flags_in.is_silu ? mul_frac_in : norm_frac_in[POLY_FRAC_W - 1 -: MUL_FRAC_W];
assign denom_a_frac_out            = norm_frac_in[POLY_FRAC_W - 1 -: DENOM_MUL_FRAC_W];

// Sticky indicator for non-zero exp(x) fraction
assign exp_inexact_sticky          = !flags_in.is_silu && (|norm_frac_in);
assign flags_out.norm_sticky_extra = flags_in.norm_sticky_extra || exp_inexact_sticky;

// Pass exponent, sticky, and remaining flags
always_comb begin : pass_norm_flags
    norm_exp_out            = norm_exp_in;
    mul_exp_out             = mul_exp_in;
    mul_sticky_out          = mul_sticky_in;

    flags_out.result_sign   = flags_in.result_sign;
    flags_out.result_pass   = flags_in.result_pass;
    flags_out.pass_nan      = flags_in.pass_nan;
    flags_out.pass_inf      = flags_in.pass_inf;
    flags_out.pass_zero     = flags_in.pass_zero;
    flags_out.pass_div_zero = flags_in.pass_div_zero;
    flags_out.fast_ovfl     = flags_in.fast_ovfl;
    flags_out.fast_udfl     = flags_in.fast_udfl;
    flags_out.is_silu       = flags_in.is_silu;
    flags_out.rcp_exact_one = flags_in.rcp_exact_one;
end : pass_norm_flags

endmodule : hsf4esm_gs_seed
