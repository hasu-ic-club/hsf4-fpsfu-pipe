//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_exp2_rr.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Range reduction for exp2(x)
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                        DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width                 8
// MANTISSA_WIDTH  1-23    Mantissa bit width                 23
// POLY_FRAC_W     >=5     Output fractional precision W_F    27
// OUT_EXP_W       >=4     Signed output integer width        10
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Range reduction for exp2(x)
module hsf4_exp2_rr
import hs_math_basic_pkg::max;
#(
    parameter int EXPONENT_WIDTH = 8,
    parameter int MANTISSA_WIDTH = 23,
    parameter int POLY_FRAC_W    = 27,
    parameter int OUT_EXP_W      = 10
)
(
    input  logic                               sign_in,
    input  logic        [EXPONENT_WIDTH - 1:0] exp_in,
    input  logic        [MANTISSA_WIDTH - 1:0] mant_in,

    output logic signed [OUT_EXP_W - 1:0]      exp_int_out,
    output logic        [POLY_FRAC_W - 1:0]    frac_out,
    output logic                               exact_int_out,
    output logic                               tiny_pos_sticky_out,
    output logic                               fast_ovfl_out,
    output logic                               fast_udfl_out
);

`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

// Minimum unsigned integer width covering [-(2 ^ (E - 1) - 1 + M), +2 ^ (E - 1) - 1]
localparam int        INT_MAG_W          = (EXPONENT_WIDTH >= 6) ? EXPONENT_WIDTH :
                                           $clog2((1 << (EXPONENT_WIDTH - 1)) + MANTISSA_WIDTH + 1);

// Single right-shifter format: {n_mag[INT_MAG_W - 1:0], r_mag[POLY_FRAC_W - 1:0], mag_sticky}
// Leftmost placement corresponds to exp_raw = INT_MAG_W - 1
localparam int        EXP_SFT_DATA_W     = INT_MAG_W + POLY_FRAC_W + 1;
localparam int        EXP_SFT_AMT_W      = $clog2(EXP_SFT_DATA_W + 1);
localparam int        SFT_CALC_W         = max(OUT_EXP_W, EXP_SFT_AMT_W + 2);

typedef logic        [EXPONENT_WIDTH - 1:0] exp_u_t;        // Unsigned biased exponent
typedef logic signed [OUT_EXP_W - 1:0]      out_exp_t;      // Signed output exponent
typedef logic signed [SFT_CALC_W - 1:0]     sft_calc_t;     // Signed shift-amount calculation type
typedef logic        [EXP_SFT_DATA_W - 1:0] exp_sft_data_t; // Data bus for jam right shifter
typedef logic        [EXP_SFT_AMT_W - 1:0]  exp_sft_amt_t;  // Right-shift amount for range reduction
typedef logic        [INT_MAG_W - 1:0]      exp_int_mag_t;  // Unpacked unsigned integer magnitude n_mag
typedef logic        [POLY_FRAC_W - 1:0]    poly_frac_t;    // Unpacked fractional part r_mag in Q0.W_F

localparam sft_calc_t BIAS_S             = (sft_calc_t'(1) << (EXPONENT_WIDTH - 1)) - sft_calc_t'(1);
localparam sft_calc_t RSHIFT_BASE_S      = BIAS_S + sft_calc_t'(INT_MAG_W - 1);
localparam sft_calc_t SAT_EXP_EFF_S      = BIAS_S + sft_calc_t'(INT_MAG_W);
localparam sft_calc_t MIN_EXP_EFF_S      = RSHIFT_BASE_S - sft_calc_t'(EXP_SFT_DATA_W);

localparam int        EXP2_PAD_W         = EXP_SFT_DATA_W - (MANTISSA_WIDTH + 1);

// Operand representation: x = (-1) ^ sign_in * 2 ^ (exp_eff - BIAS) * mant_raw
logic                 exp_is_zero;
exp_u_t               exp_eff;
sft_calc_t            exp_eff_s;
fp_ext_mant_t         mant_raw;

// Right-shift input, amount, and shifted magnitude output
exp_sft_data_t        sft_data_in;
exp_sft_amt_t         raw_rshift;
exp_sft_amt_t         rshift_amt;
exp_sft_data_t        sft_data_out;

// Unpacked unsigned magnitude fields and parallel two's-complement fraction
exp_int_mag_t         n_mag;
poly_frac_t           r_mag;
poly_frac_t           r_mag_inv;
poly_frac_t           r_mag_twos;
logic                 mag_sticky;
out_exp_t             n_mag_signed;
logic                 r_mag_exact_zero;
logic                 fast_sat;

// Use exponent-only zero check to avoid mantissa OR tree before shifter
assign exp_is_zero         = (exp_in == '0);
assign mant_raw            = {~exp_is_zero, mant_in};
assign exp_eff             = exp_in | exp_u_t'(exp_is_zero);
assign exp_eff_s           = signed'({{(SFT_CALC_W - EXPONENT_WIDTH){1'b0}}, exp_eff});

// Align mant_raw (Q1.M) to MSB of jam right shifter
assign sft_data_in         = {mant_raw, {EXP2_PAD_W{1'b0}}};

// Compute right-shift amount = (BIAS + INT_MAG_W - 1) - exp_eff
// in parallel with saturation checks
assign raw_rshift          = exp_sft_amt_t'(RSHIFT_BASE_S[EXP_SFT_AMT_W - 1:0]) -
                             exp_sft_amt_t'(exp_eff_s[EXP_SFT_AMT_W - 1:0]);
assign fast_sat            = (exp_eff_s >= SAT_EXP_EFF_S);

always_comb begin : sat_rshift_amt
    if (fast_sat) begin
        rshift_amt = '0;
    end
    else if (exp_eff_s <= MIN_EXP_EFF_S) begin
        rshift_amt = exp_sft_amt_t'(EXP_SFT_DATA_W);
    end
    else begin
        rshift_amt = raw_rshift;
    end
end : sat_rshift_amt

// Jam right shifter splits {n_mag, r_mag, mag_sticky}
hsf4_jam_rshift #(
    .DATA_WIDTH       (EXP_SFT_DATA_W),
    .SFT_AMOUNT_WIDTH (EXP_SFT_AMT_W ),
    .RADIX_EXP2       (3             ),
    .JAM_GRP_SIZE_EXP2(2             )
)
exp2_jam_rshift_inst (
    .data_in (sft_data_in ),
    .sft_in  (rshift_amt  ),
    .data_out(sft_data_out)
);

assign n_mag               = sft_data_out[EXP_SFT_DATA_W - 1 -: INT_MAG_W];
assign r_mag               = sft_data_out[1 +: POLY_FRAC_W];
assign mag_sticky          = sft_data_out[0];

// Saturation outputs when exp_raw >= INT_MAG_W
assign fast_ovfl_out       = fast_sat && !sign_in;
assign fast_udfl_out       = fast_sat && sign_in;

// Zero-extend n_mag to signed exponent width and
// precompute (~r_mag) + 1 in parallel with mag_sticky
assign n_mag_signed        = signed'({{(OUT_EXP_W - INT_MAG_W){1'b0}}, n_mag});
assign r_mag_inv           = ~r_mag;
assign r_mag_twos          = r_mag_inv + POLY_FRAC_W'(1);
assign r_mag_exact_zero    = (r_mag == '0) && !mag_sticky;

// Two's complement split into signed n = floor(x) and
// non-negative r in [0, 1)
always_comb begin : signed_split
    if (!sign_in) begin
        exp_int_out         = n_mag_signed;
        frac_out            = r_mag;
        exact_int_out       = (r_mag == '0);
        tiny_pos_sticky_out = (r_mag == '0) && mag_sticky;
    end
    else if (r_mag_exact_zero) begin
        exp_int_out         = -n_mag_signed;
        frac_out            = '0;
        exact_int_out       = 1'b1;
        tiny_pos_sticky_out = 1'b0;
    end
    else begin
        // -n_mag - 1 = ~n_mag
        exp_int_out         = ~n_mag_signed;
        frac_out            = mag_sticky ? r_mag_inv : r_mag_twos;
        exact_int_out       = 1'b0;
        tiny_pos_sticky_out = 1'b0;
    end
end : signed_split

endmodule : hsf4_exp2_rr
