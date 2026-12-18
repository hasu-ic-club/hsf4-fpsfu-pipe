//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4e_exp_rr.sv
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
// PURPOSE: Range reduction and LUT address generation unit of HSF4E.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// LUT_DEPTH_EXP2  1-12    Base LUT segment exp2 k     6
// LUT_GUARD_BITS  >=4     Internal fractional guard   4
//                         bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Range reduction and LUT address generation unit of HSF4E.
module hsf4e_exp_rr
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4e_typedef_pkg::*;
#(
    parameter int EXPONENT_WIDTH                                 = 8,
    parameter int MANTISSA_WIDTH                                 = 23,
    parameter int LUT_DEPTH_EXP2                                 = 6,
    parameter int LUT_GUARD_BITS                                 = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int SCALE_PP_HI_W  = hsf4e_scale_pp_hi_width(
                  EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_MID_W = hsf4e_scale_pp_mid_width(
                  EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_LO_W  = hsf4e_scale_pp_lo_width(
                  EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_SFT_AMT_W  = hsf4e_exp_sft_amt_width(
                  EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int LUT_ADDR_WIDTH = LUT_DEPTH_EXP2,
    `LP_MODULE int POLY_DELTA_W   = hsf4_calc_lut_delta_width(
                  MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W     = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W      = EXP_BASE_W + 2
)
(
    input  logic [SCALE_PP_HI_W - 1:0]         scale_pp_hi_in,
    input  logic [SCALE_PP_MID_W - 1:0]        scale_pp_mid_in,
    input  logic [SCALE_PP_LO_W - 1:0]         scale_pp_lo_in,
    input  logic [EXP_SFT_AMT_W - 1:0]         rshift_amt_in,
    input  exp_scale_flags_s                   flags_in,

    output logic        [LUT_ADDR_WIDTH - 1:0] lut_addr_out,
    output logic signed [POLY_DELTA_W - 1:0]   poly_delta_s_out,
    output logic                               poly_delta_lsb_out,
    output logic signed [OUT_EXP_W - 1:0]      exp_out,
    output preproc_flags_s                     flags_out
);

localparam int Z_INT_W        = hsf4e_z_int_width(EXPONENT_WIDTH, MANTISSA_WIDTH);
localparam int POLY_FRAC_W    = hsf4_calc_lut_frac_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int Z_KEEP_W       = hsf4e_z_keep_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);

typedef logic        [SCALE_PP_HI_W - 1:0]  scale_pp_hi_t;
typedef logic        [Z_KEEP_W - 1:0]       exp_sft_data_t;
typedef logic        [Z_INT_W - 1:0]        z_int_mag_t;
typedef logic        [POLY_FRAC_W - 1:0]    poly_frac_t;
typedef logic signed [OUT_EXP_W - 1:0]      out_exp_t;
typedef logic        [POLY_DELTA_W - 1:0]   poly_delta_u_t;
typedef logic signed [POLY_DELTA_W - 1:0]   poly_delta_s_t;

// For linter
logic          _unused_ok;

// Recombined Q2.(Z_KEEP_W - 2) value of |x| * log2(e) and right-shifted result
scale_pp_hi_t  z_keep_ext;
exp_sft_data_t z_keep;
exp_sft_data_t sft_data_out;

// Unsigned integer part floor(|z|) and fractional part frac(|z|) of |z| = |x| * log2(e)
z_int_mag_t    n_mag;
poly_frac_t    r_mag;

// Signed integer magnitude and saturation flags
out_exp_t      n_mag_signed;
logic          extra_sat;
logic          eff_sat;

poly_frac_t    u_frac;
poly_delta_u_t delta_u;

// Sum the three partial products of mant_raw * log2(e)
// (from high, mid, and low bit slices of log2(e)) and round to Q2.(Z_KEEP_W - 2)
assign z_keep_ext         = scale_pp_hi_in +
    {{(SCALE_PP_HI_W - SCALE_PP_MID_W){1'b0}}, scale_pp_mid_in} +
    {{(SCALE_PP_HI_W - SCALE_PP_LO_W){1'b0}}, scale_pp_lo_in} +
    scale_pp_hi_t'(1);
assign z_keep             = z_keep_ext[SCALE_PP_HI_W - 1 -: Z_KEEP_W];

// Right-shift scaled mantissa to split |z| = |x| * log2(e) into n_mag and r_mag
assign sft_data_out       = z_keep >> rshift_amt_in;
assign n_mag              = sft_data_out[Z_KEEP_W - 1 -: Z_INT_W];
assign r_mag              = sft_data_out[0 +: POLY_FRAC_W];

// For linter
assign _unused_ok         = &{1'b0, z_keep_ext[HSF4E_SCALE_MUL_GUARD - 1:0]};

// Extend unsigned integer part n_mag to signed OUT_EXP_W and detect exponent overflow
`GENERATE_START
if (Z_INT_W < OUT_EXP_W) begin : g_n_mag_fit
    assign n_mag_signed       = signed'({{(OUT_EXP_W - Z_INT_W){1'b0}}, n_mag});
    assign extra_sat          = 1'b0;
end : g_n_mag_fit
else begin : g_n_mag_sat
    assign n_mag_signed       = signed'({1'b0, n_mag[OUT_EXP_W - 2:0]});
    assign extra_sat          = |n_mag[Z_INT_W - 1:OUT_EXP_W - 1];
end : g_n_mag_sat
`GENERATE_END

assign eff_sat            = flags_in.fast_sat || extra_sat;

// Apply input sign to get signed exponent n = floor(z) and fraction u in [0, 1)
always_comb begin : signed_split
    flags_out.result_sign   = 1'b0;
    flags_out.result_pass   = flags_in.result_pass;
    flags_out.pass_nan      = flags_in.pass_nan;
    flags_out.pass_inf      = flags_in.pass_inf;
    flags_out.pass_zero     = flags_in.pass_zero;
    flags_out.pass_div_zero = 1'b0;

    if (flags_in.exp_zero_exact_one) begin
        exp_out                   = '0;
        u_frac                    = '0;
        flags_out.exact_pow2      = 1'b1;
        flags_out.tiny_pos_sticky = 1'b0;
        flags_out.fast_ovfl       = 1'b0;
        flags_out.fast_udfl       = 1'b0;
    end
    else if (!flags_in.sign) begin
        exp_out                   = n_mag_signed;
        u_frac                    = r_mag;
        flags_out.exact_pow2      = (r_mag == '0);
        flags_out.tiny_pos_sticky = (r_mag == '0);
        flags_out.fast_ovfl       = eff_sat;
        flags_out.fast_udfl       = 1'b0;
    end
    else begin
        // For x < 0, z is never an exact integer, so floor(-|z|) = ~n_mag and frac(-|z|) = ~r_mag
        exp_out                   = ~n_mag_signed;
        u_frac                    = ~r_mag;
        flags_out.exact_pow2      = 1'b0;
        flags_out.tiny_pos_sticky = 1'b0;
        flags_out.fast_ovfl       = 1'b0;
        flags_out.fast_udfl       = eff_sat;
    end
end : signed_split

// Extract LUT segment index and polynomial residual from u_frac
`GENERATE_START
if (LUT_DEPTH_EXP2 <= POLY_FRAC_W) begin : g_seg_in_range
    localparam int REM_BITS   = POLY_FRAC_W - LUT_DEPTH_EXP2;

    assign lut_addr_out       = u_frac[POLY_FRAC_W - 1 -: LUT_DEPTH_EXP2];

    if (REM_BITS >= POLY_DELTA_W) begin : g_delta_full
        assign delta_u            = u_frac[REM_BITS - 1 -: POLY_DELTA_W];

        if (REM_BITS > POLY_DELTA_W) begin : g_delta_lsb_present
            assign poly_delta_lsb_out = u_frac[REM_BITS - POLY_DELTA_W - 1];

            if (REM_BITS > (POLY_DELTA_W + 1)) begin : g_unused_sub_lsb
                // For linter
                logic _unused_sub_lsb;

                // For linter
                assign _unused_sub_lsb = &{1'b0, u_frac[REM_BITS - POLY_DELTA_W - 2:0]};
            end : g_unused_sub_lsb
        end : g_delta_lsb_present
        else begin : g_delta_lsb_zero
            assign poly_delta_lsb_out = 1'b0;
        end : g_delta_lsb_zero
    end : g_delta_full
    else if (REM_BITS > 0) begin : g_delta_pad
        assign delta_u            = {u_frac[REM_BITS - 1:0], {(POLY_DELTA_W - REM_BITS){1'b0}}};
        assign poly_delta_lsb_out = 1'b0;
    end : g_delta_pad
    else begin : g_delta_zero
        assign delta_u            = '0;
        assign poly_delta_lsb_out = 1'b0;
    end : g_delta_zero
end : g_seg_in_range
else begin : g_seg_padded
    assign lut_addr_out       = {u_frac, {(LUT_DEPTH_EXP2 - POLY_FRAC_W){1'b0}}};
    assign delta_u            = '0;
    assign poly_delta_lsb_out = 1'b0;
end : g_seg_padded
`GENERATE_END

assign poly_delta_s_out   = poly_delta_s_t'({~delta_u[POLY_DELTA_W - 1], delta_u[POLY_DELTA_W - 2:0]});

endmodule : hsf4e_exp_rr
