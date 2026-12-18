//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4e_exp_scale.sv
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
// PURPOSE: Preprocessing and log2(e) scaling unit of HSF4E
//          pipelined exp(x) unit.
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
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Preprocessing and log2(e) scaling for HSF4E exp(x)
module hsf4e_exp_scale
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4e_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH                 = 8,
    parameter int    MANTISSA_WIDTH                 = 23,
    parameter bool_e EN_DAZ_MODE                    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS                 = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int SCALE_PP_HI_W  = hsf4e_scale_pp_hi_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_MID_W = hsf4e_scale_pp_mid_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_LO_W  = hsf4e_scale_pp_lo_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH, LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_SFT_AMT_W  = hsf4e_exp_sft_amt_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH, LUT_GUARD_BITS
    )
)
(
    input  logic [OP_WIDTH - 1:0]       op_in,

    output logic [SCALE_PP_HI_W - 1:0]  scale_pp_hi_out,
    output logic [SCALE_PP_MID_W - 1:0] scale_pp_mid_out,
    output logic [SCALE_PP_LO_W - 1:0]  scale_pp_lo_out,
    output logic [EXP_SFT_AMT_W - 1:0]  rshift_amt_out,
    output exp_scale_flags_s            flags_out
);

`HSF4_FP_TYPEDEF(EXPONENT_WIDTH, MANTISSA_WIDTH);
`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

localparam int              INT_MAG_W        = hsf4e_int_mag_width(EXPONENT_WIDTH, MANTISSA_WIDTH);
localparam int              Z_KEEP_W         = hsf4e_z_keep_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int              EXP_SFT_DATA_W   = Z_KEEP_W;

// Split log2(e) (Q1.LOG2E_FRAC_W) into [HI | MID | LO] slices to shorten constant multipliers.
// Mid and low slices only multiply the top mantissa bits that affect the retained KEEP_FRAC_W LSB.
localparam int              KEEP_FRAC_W      = SCALE_PP_HI_W - 2;
localparam int              LOG2E_FRAC_W     = hsf4e_log2e_frac_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int              LOG2E_TOTAL_W    = 1 + LOG2E_FRAC_W;
localparam int              LOG2E_HI_W       = hsf4e_log2e_hi_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int              LOG2E_MID_W      = hsf4e_log2e_mid_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int              LOG2E_LO_W       = hsf4e_log2e_lo_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);

localparam int              MANT_FULL_W      = MANTISSA_WIDTH + 1;
localparam int              MANT_MID_W       = (MANT_FULL_W < (LOG2E_MID_W + LOG2E_LO_W + 2)) ?
MANT_FULL_W : (LOG2E_MID_W + LOG2E_LO_W + 2);
localparam int              MANT_LO_W        = (MANT_FULL_W < (LOG2E_LO_W + 2)) ?
MANT_FULL_W : (LOG2E_LO_W + 2);

localparam int              PROD_HI_W        = MANT_FULL_W + LOG2E_HI_W;
localparam int              PROD_HI_FRAC_W   = MANTISSA_WIDTH + LOG2E_HI_W - 1;
localparam int              PROD_MID_W       = MANT_MID_W + LOG2E_MID_W;
localparam int              PROD_MID_FRAC_W  = (MANT_MID_W - 1) + (LOG2E_HI_W + LOG2E_MID_W - 1);
localparam int              PROD_LO_W        = MANT_LO_W + LOG2E_LO_W;
localparam int              PROD_LO_FRAC_W   = (MANT_LO_W - 1) + LOG2E_FRAC_W;

localparam int              EXP_BASE_W       = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4));
localparam int              OUT_EXP_W        = EXP_BASE_W + 2;
localparam int              SFT_CALC_W       = max(OUT_EXP_W, EXP_SFT_AMT_W + 2);

typedef logic        [EXPONENT_WIDTH - 1:0] exp_u_t;
typedef logic signed [SFT_CALC_W - 1:0]     sft_calc_t;
typedef logic        [EXP_SFT_AMT_W - 1:0]  exp_sft_amt_t;
typedef logic        [LOG2E_TOTAL_W - 1:0]  log2e_t;
typedef logic        [LOG2E_HI_W - 1:0]     log2e_hi_t;
typedef logic        [LOG2E_MID_W - 1:0]    log2e_mid_t;
typedef logic        [LOG2E_LO_W - 1:0]     log2e_lo_t;
typedef logic        [MANT_MID_W - 1:0]     mant_mid_t;
typedef logic        [MANT_LO_W - 1:0]      mant_lo_t;
typedef logic        [PROD_HI_W - 1:0]      prod_hi_t;
typedef logic        [PROD_MID_W - 1:0]     prod_mid_t;
typedef logic        [PROD_LO_W - 1:0]      prod_lo_t;

localparam sft_calc_t       BIAS_S           = (sft_calc_t'(1) << (EXPONENT_WIDTH - 1)) - sft_calc_t'(1);
localparam sft_calc_t       RSHIFT_BASE_S    = BIAS_S + sft_calc_t'(INT_MAG_W - 1);
localparam sft_calc_t       SAT_EXP_EFF_S    = BIAS_S + sft_calc_t'(INT_MAG_W);
localparam sft_calc_t       MIN_EXP_EFF_S    = RSHIFT_BASE_S - sft_calc_t'(EXP_SFT_DATA_W);

localparam hsf4e_log2e_hp_t LOG2E_Q1_RAW     = hsf4e_log2e_q1_const(LOG2E_FRAC_W);
localparam log2e_t          LOG2E_CONST      = LOG2E_Q1_RAW[LOG2E_TOTAL_W - 1:0];
localparam log2e_hi_t       LOG2E_SLICE_HI   = LOG2E_CONST[LOG2E_TOTAL_W - 1 -: LOG2E_HI_W];
localparam log2e_mid_t      LOG2E_SLICE_MID  = LOG2E_CONST[LOG2E_LO_W +: LOG2E_MID_W];
localparam log2e_lo_t       LOG2E_SLICE_LO   = LOG2E_CONST[LOG2E_LO_W - 1:0];

// For linter
logic                       _unused_ok;

// Unpacked and DAZ-masked operand
fp_s                        op_raw_fp;
fp_s                        op_eff_fp;

// Boundary classification and special-value flags
logic                       is_nan;
logic                       is_inf;
logic                       is_denorm;
logic                       is_zero;
logic                       sp_result_sign;
logic                       sp_pass_div_zero;

// Exponent and mantissa extraction
exp_u_t                     exp_eff;
sft_calc_t                  exp_eff_s;
fp_ext_mant_t               mant_raw;

// Constant multiplication and shift-amount calculation
mant_mid_t                  mant_mid;
mant_lo_t                   mant_lo;
prod_hi_t                   prod_hi;
prod_mid_t                  prod_mid;
prod_lo_t                   prod_lo;
exp_sft_amt_t               raw_rshift;
logic                       fast_sat;

assign op_raw_fp                             = fp_s'(op_in);

// DAZ masking: Flush subnormal input to signed zero before classification
`GENERATE_START
if (EN_DAZ_MODE == BOOL_FALSE) begin : g_prec_input_pass
    assign op_eff_fp        = op_raw_fp;
end : g_prec_input_pass
else begin : g_daz_mask
    always_comb begin : daz_mask
        if (op_raw_fp.exp == '0) begin
            op_eff_fp.sign     = op_raw_fp.sign;
            op_eff_fp.exp      = '0;
            op_eff_fp.mantissa = '0;
        end
        else begin
            op_eff_fp          = op_raw_fp;
        end
    end : daz_mask
end : g_daz_mask
`GENERATE_END

// Boundary value detector
hsf4_bvd #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH)
)
bvd_inst (
    .op_in    (op_eff_fp),
    .is_nan   (is_nan   ),
    .is_inf   (is_inf   ),
    .is_denorm(is_denorm),
    .is_zero  (is_zero  )
);

// Special-value bypass classification
hsf4_sp_result_gen sp_result_gen_inst (
    .sign_in                (op_eff_fp.sign              ),
    .opcode_in              (SFU_OP_EXP2                 ),
    .is_nan_in              (is_nan                      ),
    .is_inf_in              (is_inf                      ),
    .is_zero_in             (is_zero                     ),
    .result_sign_out        (sp_result_sign              ),
    .result_pass_out        (flags_out.result_pass       ),
    .pass_nan_out           (flags_out.pass_nan          ),
    .pass_inf_out           (flags_out.pass_inf          ),
    .pass_zero_out          (flags_out.pass_zero         ),
    .pass_div_zero_out      (sp_pass_div_zero            ),
    .exp2_zero_exact_one_out(flags_out.exp_zero_exact_one)
);

// Extract mantissa and effective exponent for |x| = mant_raw * 2 ^ (exp_eff - BIAS)
// In DAZ mode, exp == 0 triggers exact-one bypass, so raw mantissa feeds the multiplier directly
`GENERATE_START
if (EN_DAZ_MODE == BOOL_FALSE) begin : g_prec_scale_op
    logic exp_is_zero;

    assign exp_is_zero      = (op_eff_fp.exp == '0);
    assign mant_raw         = {~exp_is_zero, op_eff_fp.mantissa};
    assign exp_eff          = op_eff_fp.exp | exp_u_t'(exp_is_zero);
end : g_prec_scale_op
else begin : g_daz_scale_op
    assign mant_raw         = {1'b1, op_raw_fp.mantissa};
    assign exp_eff          = op_raw_fp.exp;
end : g_daz_scale_op
`GENERATE_END

assign exp_eff_s                             = signed'({{(SFT_CALC_W - EXPONENT_WIDTH){1'b0}}, exp_eff});

// Multiply mantissa slices with high/mid/low slices of log2(e) and align to Q2.KEEP_FRAC_W
// This will significantly increase the fMax
always_comb begin : mant_mult
    mant_mid = mant_raw[MANT_FULL_W - 1 -: MANT_MID_W];
    mant_lo  = mant_raw[MANT_FULL_W - 1 -: MANT_LO_W];
    prod_hi  = prod_hi_t'(mant_raw) * prod_hi_t'(LOG2E_SLICE_HI);
    prod_mid = prod_mid_t'(mant_mid) * prod_mid_t'(LOG2E_SLICE_MID);
    prod_lo  = prod_lo_t'(mant_lo) * prod_lo_t'(LOG2E_SLICE_LO);
end : mant_mult

`GENERATE_START
if (PROD_HI_FRAC_W >= KEEP_FRAC_W) begin : g_pp_hi_trunc
    assign scale_pp_hi_out  = prod_hi[PROD_HI_W - 1 -: SCALE_PP_HI_W];
end : g_pp_hi_trunc
else begin : g_pp_hi_pad
    assign scale_pp_hi_out  = {prod_hi, {(KEEP_FRAC_W - PROD_HI_FRAC_W){1'b0}}};
end : g_pp_hi_pad

if (PROD_MID_FRAC_W >= KEEP_FRAC_W) begin : g_pp_mid_trunc
    assign scale_pp_mid_out = prod_mid[PROD_MID_W - 1 -: SCALE_PP_MID_W];
end : g_pp_mid_trunc
else begin : g_pp_mid_pad
    assign scale_pp_mid_out = {prod_mid, {(KEEP_FRAC_W - PROD_MID_FRAC_W){1'b0}}};
end : g_pp_mid_pad

if (PROD_LO_FRAC_W >= KEEP_FRAC_W) begin : g_pp_lo_trunc
    assign scale_pp_lo_out  = prod_lo[PROD_LO_W - 1 -: SCALE_PP_LO_W];
end : g_pp_lo_trunc
else begin : g_pp_lo_pad
    assign scale_pp_lo_out  = {prod_lo, {(KEEP_FRAC_W - PROD_LO_FRAC_W){1'b0}}};
end : g_pp_lo_pad
`GENERATE_END

// Right-shift amount to align mant_raw * log2(e) into integer and fractional parts
assign raw_rshift                            = exp_sft_amt_t'(RSHIFT_BASE_S[EXP_SFT_AMT_W - 1:0]) -
    exp_sft_amt_t'(exp_eff_s[EXP_SFT_AMT_W - 1:0]);
assign fast_sat                              = (exp_eff_s >= SAT_EXP_EFF_S);

always_comb begin : sat_rshift_amt
    if (fast_sat) begin
        rshift_amt_out = '0;
    end
    else if (exp_eff_s <= MIN_EXP_EFF_S) begin
        rshift_amt_out = exp_sft_amt_t'(EXP_SFT_DATA_W);
    end
    else begin
        rshift_amt_out = raw_rshift;
    end
end : sat_rshift_amt

assign flags_out.sign                        = op_eff_fp.sign;
assign flags_out.fast_sat                    = fast_sat;

// For linter
assign _unused_ok                            = &{1'b0,
        is_denorm,
        sp_result_sign,
        sp_pass_div_zero,
        prod_hi,
        prod_mid,
        prod_lo
    };

endmodule : hsf4e_exp_scale
