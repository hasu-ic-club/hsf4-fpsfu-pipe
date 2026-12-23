//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_scale.sv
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
// PURPOSE: Dual-operand preprocessing, subnormal normalization, and
//          log2(e) scaling unit of HSF4ESM pipelined c*exp(x)/c*SiLU(x).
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

// Dual-operand preprocessing, normalization, and log2(e) scaling for HSF4ESM
module hsf4esm_scale
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4esm_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_DAZ_MODE    = BOOL_FALSE,
    parameter int    LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int SCALE_PP_HI_W  = hsf4esm_scale_pp_hi_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_MID_W = hsf4esm_scale_pp_mid_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int SCALE_PP_LO_W  = hsf4esm_scale_pp_lo_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_SFT_AMT_W  = hsf4esm_exp_sft_amt_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W     = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W      = EXP_BASE_W + 2,
    `LP_MODULE int X_EXP_W        = hsf4es_x_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    )
)
(
    // Operands and opcode
    input  logic        [OP_WIDTH - 1:0]       op_x_in,
    input  logic        [OP_WIDTH - 1:0]       op_c_in,
    input  sfu_es_op_e                         opcode_in,

    // log2(e) scaling outputs for x
    output logic        [SCALE_PP_HI_W - 1:0]  scale_pp_hi_out,
    output logic        [SCALE_PP_MID_W - 1:0] scale_pp_mid_out,
    output logic        [SCALE_PP_LO_W - 1:0]  scale_pp_lo_out,
    output logic        [EXP_SFT_AMT_W - 1:0]  rshift_amt_out,

    // Normalized operands x and c
    output logic        [MANTISSA_WIDTH - 1:0] x_mant_out,
    output logic signed [X_EXP_W - 1:0]        x_exp_out,
    output logic        [MANTISSA_WIDTH - 1:0] c_mant_out,
    output logic signed [X_EXP_W - 1:0]        c_exp_out,

    // Control flags
    output esm_scale_flags_s                   flags_out
);

`HSF4_FP_TYPEDEF(EXPONENT_WIDTH, MANTISSA_WIDTH);
`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

localparam int               INT_MAG_W       = hsf4esm_int_mag_width(EXPONENT_WIDTH, MANTISSA_WIDTH);
localparam int               Z_KEEP_W        = hsf4esm_z_keep_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int               EXP_SFT_DATA_W  = Z_KEEP_W;

// Split log2(e) into high / mid / low slices
localparam int               KEEP_FRAC_W     = SCALE_PP_HI_W - 2;
localparam int               LOG2E_FRAC_W    = hsf4esm_log2e_frac_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int               LOG2E_TOTAL_W   = 1 + LOG2E_FRAC_W;
localparam int               LOG2E_HI_W      = hsf4esm_log2e_hi_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int               LOG2E_MID_W     = hsf4esm_log2e_mid_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int               LOG2E_LO_W      = hsf4esm_log2e_lo_width(EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS);

localparam int               MANT_FULL_W     = MANTISSA_WIDTH + 1;
localparam int               MANT_MID_W      = (MANT_FULL_W < (LOG2E_MID_W + LOG2E_LO_W + 2)) ?
MANT_FULL_W : (LOG2E_MID_W + LOG2E_LO_W + 2);
localparam int               MANT_LO_W       = (MANT_FULL_W < (LOG2E_LO_W + 2)) ?
MANT_FULL_W : (LOG2E_LO_W + 2);

localparam int               PROD_HI_W       = MANT_FULL_W + LOG2E_HI_W;
localparam int               PROD_HI_FRAC_W  = MANTISSA_WIDTH + LOG2E_HI_W - 1;
localparam int               PROD_MID_W      = MANT_MID_W + LOG2E_MID_W;
localparam int               PROD_MID_FRAC_W = (MANT_MID_W - 1) + (LOG2E_HI_W + LOG2E_MID_W - 1);
localparam int               PROD_LO_W       = MANT_LO_W + LOG2E_LO_W;
localparam int               PROD_LO_FRAC_W  = (MANT_LO_W - 1) + LOG2E_FRAC_W;

localparam int               LZC_WIDTH       = $clog2(MANTISSA_WIDTH + 1 + 1);
localparam int               REXP_WIDTH      = max(EXPONENT_WIDTH, LZC_WIDTH) + 1;
localparam int               SFT_CALC_W      = max(OUT_EXP_W + 1, EXP_SFT_AMT_W + 2);

typedef logic        [EXPONENT_WIDTH - 1:0] exp_u_t;
typedef logic signed [OUT_EXP_W - 1:0]      out_exp_t;
typedef logic signed [REXP_WIDTH - 1:0]     rexp_t;
typedef logic        [LZC_WIDTH - 1:0]      lzc_cnt_t;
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

localparam out_exp_t         EXP_BIAS_S      = (out_exp_t'(1) << (EXPONENT_WIDTH - 1)) - out_exp_t'(1);
localparam sft_calc_t        SFT_BIAS_S      = (sft_calc_t'(1) << (EXPONENT_WIDTH - 1)) - sft_calc_t'(1);
localparam sft_calc_t        RSHIFT_BASE_S   = SFT_BIAS_S + sft_calc_t'(INT_MAG_W - 1);
localparam sft_calc_t        SAT_EXP_EFF_S   = SFT_BIAS_S + sft_calc_t'(INT_MAG_W);
localparam sft_calc_t        MIN_EXP_EFF_S   = RSHIFT_BASE_S - sft_calc_t'(EXP_SFT_DATA_W);

localparam hsf4es_log2e_hp_t LOG2E_Q1_RAW    = hsf4es_log2e_q1_const(LOG2E_FRAC_W);
localparam log2e_t           LOG2E_CONST     = LOG2E_Q1_RAW[LOG2E_TOTAL_W - 1:0];
localparam log2e_hi_t        LOG2E_SLICE_HI  = LOG2E_CONST[LOG2E_TOTAL_W - 1 -: LOG2E_HI_W];
localparam log2e_mid_t       LOG2E_SLICE_MID = LOG2E_CONST[LOG2E_LO_W +: LOG2E_MID_W];
localparam log2e_lo_t        LOG2E_SLICE_LO  = LOG2E_CONST[LOG2E_LO_W - 1:0];

// For linter
logic                        _unused_ok;

// Unpacked and optional DAZ-masked operands
fp_s                         x_raw_fp;
fp_s                         x_eff_fp;
fp_s                         c_raw_fp;
fp_s                         c_eff_fp;

// Opcode and boundary classification flags
logic                        is_silu;
logic                        x_is_nan;
logic                        x_is_inf;
logic                        x_is_denorm;
logic                        x_is_zero;
logic                        c_is_nan;
logic                        c_is_inf;
logic                        c_is_denorm;
logic                        c_is_zero;

// Exponent and mantissa extraction for log2(e) scaling
exp_u_t                      exp_eff;
sft_calc_t                   exp_eff_s;
fp_ext_mant_t                mant_raw;

// Constant multiplication and shift-amount calculation
mant_mid_t                   mant_mid;
mant_lo_t                    mant_lo;
prod_hi_t                    prod_hi;
prod_mid_t                   prod_mid;
prod_lo_t                    prod_lo;
exp_sft_amt_t                raw_rshift;
logic                        fast_sat;

assign x_raw_fp                              = fp_s'(op_x_in);
assign c_raw_fp                              = fp_s'(op_c_in);
assign is_silu                               = (opcode_in == SFU_ES_OP_SILU);

// DAZ input masking
`GENERATE_START
if (EN_DAZ_MODE == BOOL_FALSE) begin : g_prec_input_pass
    assign x_eff_fp           = x_raw_fp;
    assign c_eff_fp           = c_raw_fp;
end : g_prec_input_pass
else begin : g_daz_mask
    always_comb begin : daz_mask
        if (x_raw_fp.exp == '0) begin
            x_eff_fp.sign     = x_raw_fp.sign;
            x_eff_fp.exp      = '0;
            x_eff_fp.mantissa = '0;
        end
        else begin
            x_eff_fp          = x_raw_fp;
        end

        if (c_raw_fp.exp == '0) begin
            c_eff_fp.sign     = c_raw_fp.sign;
            c_eff_fp.exp      = '0;
            c_eff_fp.mantissa = '0;
        end
        else begin
            c_eff_fp          = c_raw_fp;
        end
    end : daz_mask
end : g_daz_mask
`GENERATE_END

// Boundary value detectors for x and c
hsf4_bvd #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH)
)
x_bvd_inst (
    .op_in    (x_eff_fp   ),
    .is_nan   (x_is_nan   ),
    .is_inf   (x_is_inf   ),
    .is_denorm(x_is_denorm),
    .is_zero  (x_is_zero  )
);

hsf4_bvd #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH)
)
c_bvd_inst (
    .op_in    (c_eff_fp   ),
    .is_nan   (c_is_nan   ),
    .is_inf   (c_is_inf   ),
    .is_denorm(c_is_denorm),
    .is_zero  (c_is_zero  )
);

// Two-operand special-value classification
always_comb begin : sp_classify
    flags_out.is_silu            = is_silu;
    flags_out.x_sign             = x_eff_fp.sign;
    flags_out.result_sign        = is_silu ? (c_eff_fp.sign ^ x_eff_fp.sign) : c_eff_fp.sign;
    flags_out.fast_sat           = fast_sat;
    flags_out.result_pass        = 1'b0;
    flags_out.pass_nan           = 1'b0;
    flags_out.pass_inf           = 1'b0;
    flags_out.pass_zero          = 1'b0;
    flags_out.exp_zero_exact_one = 1'b0;

    if (x_is_nan || c_is_nan) begin
        flags_out.result_pass = 1'b1;
        flags_out.pass_nan    = 1'b1;
    end
    else if (x_is_inf) begin
        flags_out.result_pass = 1'b1;
        if (!x_eff_fp.sign) begin
            // x = +Inf: f(+Inf) = +Inf -> 0 * Inf = NaN, else Inf
            flags_out.pass_nan           = c_is_zero;
            flags_out.pass_inf           = !c_is_zero;
        end
        else begin
            // x = -Inf: f(-Inf) = 0 -> Inf * 0 = NaN, else 0
            flags_out.pass_nan           = c_is_inf;
            flags_out.pass_zero          = !c_is_inf;
        end
    end
    else if (x_is_zero) begin
        if (is_silu) begin
            // SiLU(0) = 0 -> Inf * 0 = NaN, else 0
            flags_out.result_pass        = 1'b1;
            flags_out.pass_nan           = c_is_inf;
            flags_out.pass_zero          = !c_is_inf;
        end
        else if (c_is_inf || c_is_zero) begin
            // exp(0) = 1 -> c * 1 = c
            flags_out.result_pass        = 1'b1;
            flags_out.pass_inf           = c_is_inf;
            flags_out.pass_zero          = c_is_zero;
        end
        else begin
            flags_out.exp_zero_exact_one = 1'b1;
        end
    end
    else if (c_is_inf || c_is_zero) begin
        // Finite non-zero x -> f(x) is finite non-zero
        flags_out.result_pass = 1'b1;
        flags_out.pass_inf    = c_is_inf;
        flags_out.pass_zero   = c_is_zero;
    end
end : sp_classify

// Operand scaling and subnormal normalization for x and c
`GENERATE_START
if (EN_DAZ_MODE == BOOL_FALSE) begin : g_prec_scale_and_norm
    logic         exp_is_zero;
    fp_ext_mant_t x_ext_mant_in;
    fp_ext_mant_t x_ext_mant_norm;
    lzc_cnt_t     x_lzc_cnt;
    rexp_t        x_real_exp_biased;
    out_exp_t     x_exp_full;

    fp_ext_mant_t c_ext_mant_in;
    fp_ext_mant_t c_ext_mant_norm;
    lzc_cnt_t     c_lzc_cnt;
    rexp_t        c_real_exp_biased;
    out_exp_t     c_exp_full;

    // For linter
    logic         _unused_prec_xc;

    assign exp_is_zero        = (x_eff_fp.exp == '0);
    assign mant_raw           = {~exp_is_zero, x_eff_fp.mantissa};
    assign exp_eff            = x_eff_fp.exp | exp_u_t'(exp_is_zero);

    assign x_ext_mant_in      = {~x_is_denorm, x_eff_fp.mantissa};
    assign c_ext_mant_in      = {~c_is_denorm, c_eff_fp.mantissa};

    hsf4_hblzc #(
        .DATA_WIDTH        (MANTISSA_WIDTH + 1),
        .LZC_BLK_WIDTH_EXP2(3                 )
    )
    x_hblzc_inst (
        .din(x_ext_mant_in),
        .lzc(x_lzc_cnt    )
    );

    hsf4_lshift #(
        .DATA_WIDTH      (MANTISSA_WIDTH + 1),
        .SFT_AMOUNT_WIDTH(LZC_WIDTH         ),
        .RADIX_EXP2      (2                 )
    )
    x_lshift_inst (
        .data_in (x_ext_mant_in  ),
        .sft_in  (x_lzc_cnt      ),
        .data_out(x_ext_mant_norm)
    );

    hsf4_exp_extract #(
        .EXPONENT_WIDTH(EXPONENT_WIDTH),
        .LZC_WIDTH     (LZC_WIDTH     )
    )
    x_exp_extract_inst (
        .exp_in   (x_eff_fp.exp     ),
        .denorm_in(x_is_denorm      ),
        .lzc_in   (x_lzc_cnt        ),
        .real_exp (x_real_exp_biased)
    );

    hsf4_hblzc #(
        .DATA_WIDTH        (MANTISSA_WIDTH + 1),
        .LZC_BLK_WIDTH_EXP2(3                 )
    )
    c_hblzc_inst (
        .din(c_ext_mant_in),
        .lzc(c_lzc_cnt    )
    );

    hsf4_lshift #(
        .DATA_WIDTH      (MANTISSA_WIDTH + 1),
        .SFT_AMOUNT_WIDTH(LZC_WIDTH         ),
        .RADIX_EXP2      (2                 )
    )
    c_lshift_inst (
        .data_in (c_ext_mant_in  ),
        .sft_in  (c_lzc_cnt      ),
        .data_out(c_ext_mant_norm)
    );

    hsf4_exp_extract #(
        .EXPONENT_WIDTH(EXPONENT_WIDTH),
        .LZC_WIDTH     (LZC_WIDTH     )
    )
    c_exp_extract_inst (
        .exp_in   (c_eff_fp.exp     ),
        .denorm_in(c_is_denorm      ),
        .lzc_in   (c_lzc_cnt        ),
        .real_exp (c_real_exp_biased)
    );

    assign x_mant_out         = is_silu ? x_ext_mant_norm[MANTISSA_WIDTH - 1:0] : '0;
    assign x_exp_full         = out_exp_t'(x_real_exp_biased) - EXP_BIAS_S;
    assign x_exp_out          = is_silu ? x_exp_full[X_EXP_W - 1:0] : '0;

    assign c_mant_out         = c_ext_mant_norm[MANTISSA_WIDTH - 1:0];
    assign c_exp_full         = out_exp_t'(c_real_exp_biased) - EXP_BIAS_S;
    assign c_exp_out          = c_exp_full[X_EXP_W - 1:0];

    // For linter
    assign _unused_prec_xc    = &{1'b0,
            x_ext_mant_norm[MANTISSA_WIDTH],
            x_exp_full,
            c_ext_mant_norm[MANTISSA_WIDTH],
            c_exp_full
        };
end : g_prec_scale_and_norm
else begin : g_daz_scale_and_norm
    // For linter
    logic     _unused_daz;

    out_exp_t x_exp_unsigned_s;
    out_exp_t x_exp_full;
    out_exp_t c_exp_unsigned_s;
    out_exp_t c_exp_full;

    assign mant_raw           = {1'b1, x_raw_fp.mantissa};
    assign exp_eff            = x_raw_fp.exp;

    assign x_exp_unsigned_s   = signed'({{(OUT_EXP_W - EXPONENT_WIDTH){1'b0}}, x_raw_fp.exp});
    assign x_mant_out         = is_silu ? x_raw_fp.mantissa : '0;
    assign x_exp_full         = x_exp_unsigned_s - EXP_BIAS_S;
    assign x_exp_out          = is_silu ? x_exp_full[X_EXP_W - 1:0] : '0;

    assign c_exp_unsigned_s   = signed'({{(OUT_EXP_W - EXPONENT_WIDTH){1'b0}}, c_raw_fp.exp});
    assign c_mant_out         = c_raw_fp.mantissa;
    assign c_exp_full         = c_exp_unsigned_s - EXP_BIAS_S;
    assign c_exp_out          = c_exp_full[X_EXP_W - 1:0];

    // For linter
    assign _unused_daz        = &{1'b0, x_is_denorm, c_is_denorm, x_exp_full, c_exp_full};
end : g_daz_scale_and_norm
`GENERATE_END

assign exp_eff_s                             = signed'({{(SFT_CALC_W - EXPONENT_WIDTH){1'b0}}, exp_eff});

// 3-slice mantissa * log2(e) multiplication
always_comb begin : mant_mult
    mant_mid = mant_raw[MANT_FULL_W - 1 -: MANT_MID_W];
    mant_lo  = mant_raw[MANT_FULL_W - 1 -: MANT_LO_W];
    prod_hi  = prod_hi_t'(mant_raw) * prod_hi_t'(LOG2E_SLICE_HI);
    prod_mid = prod_mid_t'(mant_mid) * prod_mid_t'(LOG2E_SLICE_MID);
    prod_lo  = prod_lo_t'(mant_lo) * prod_lo_t'(LOG2E_SLICE_LO);
end : mant_mult

`GENERATE_START
if (PROD_HI_FRAC_W >= KEEP_FRAC_W) begin : g_pp_hi_trunc
    assign scale_pp_hi_out    = prod_hi[PROD_HI_W - 1 -: SCALE_PP_HI_W];
end : g_pp_hi_trunc
else begin : g_pp_hi_pad
    assign scale_pp_hi_out    = {prod_hi, {(KEEP_FRAC_W - PROD_HI_FRAC_W){1'b0}}};
end : g_pp_hi_pad

if (PROD_MID_FRAC_W >= KEEP_FRAC_W) begin : g_pp_mid_trunc
    assign scale_pp_mid_out   = prod_mid[PROD_MID_W - 1 -: SCALE_PP_MID_W];
end : g_pp_mid_trunc
else begin : g_pp_mid_pad
    assign scale_pp_mid_out   = {prod_mid, {(KEEP_FRAC_W - PROD_MID_FRAC_W){1'b0}}};
end : g_pp_mid_pad

if (PROD_LO_FRAC_W >= KEEP_FRAC_W) begin : g_pp_lo_trunc
    assign scale_pp_lo_out    = prod_lo[PROD_LO_W - 1 -: SCALE_PP_LO_W];
end : g_pp_lo_trunc
else begin : g_pp_lo_pad
    assign scale_pp_lo_out    = {prod_lo, {(KEEP_FRAC_W - PROD_LO_FRAC_W){1'b0}}};
end : g_pp_lo_pad
`GENERATE_END

// Range-reduction right-shift amount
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

// For linter
assign _unused_ok                            = &{1'b0,
        prod_hi,
        prod_mid,
        prod_lo
    };

endmodule : hsf4esm_scale
