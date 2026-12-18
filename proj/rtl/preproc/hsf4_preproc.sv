//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_preproc.sv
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
// PURPOSE: Operand preprocessing & reduction unit of HSF4 pipelined FPSFU.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32    Exponent bit width          8
// MANTISSA_WIDTH     1-23    Mantissa bit width          23
// EN_DAZ_MODE        bool_e  Enable DAZ input masking    BOOL_FALSE
// EN_EXT_LUT_ROM     bool_e  Use external 1-cycle sync   BOOL_FALSE
//                            LUT ROM instead of built-in
// EXT_LUT_DEPTH_EXP2 0-12    External ROM depth exp2     0 (auto)
//                            (4 * 2 ^ N total, 0 = auto)
// EXT_LUT_GUARD_BITS >=4     External internal guard     4
//                            bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Operand preprocessing & reduction unit of HSF4 pipelined FPSFU
module hsf4_preproc
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH                                                         = 8,
    parameter int    MANTISSA_WIDTH                                                         = 23,
    parameter bool_e EN_DAZ_MODE                                                            = BOOL_FALSE,
    parameter bool_e EN_EXT_LUT_ROM                                                         = BOOL_FALSE,
    parameter int    EXT_LUT_DEPTH_EXP2                                                     = 0,
    parameter int    EXT_LUT_GUARD_BITS                                                     = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4_lut_addr_width(
                     MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE int POLY_DELTA_W   = hsf4_lut_delta_width(
                     MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2, EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int EXP_BASE_W     = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W      = EXP_BASE_W + 2
)
(
    input  logic        [OP_WIDTH - 1:0]       op_in,
    input  sfu_op_e                            opcode_in,

    output logic        [LUT_ADDR_WIDTH - 1:0] lut_addr_out,
    output logic signed [POLY_DELTA_W - 1:0]   poly_delta_s_out,
    output logic                               poly_delta_lsb_out,
    output logic signed [OUT_EXP_W - 1:0]      exp_out,
    output preproc_flags_s                     flags_out
);

`HSF4_FP_TYPEDEF(EXPONENT_WIDTH, MANTISSA_WIDTH);
`HSF4_MANTISSA_TYPEDEF(MANTISSA_WIDTH);
`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

localparam int LUT_DEPTH_EXP2    = hsf4_resolve_lut_depth_exp2(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2
);
localparam int LUT_GUARD_BITS    = hsf4_resolve_lut_guard_bits(
    EN_EXT_LUT_ROM, EXT_LUT_GUARD_BITS
);
localparam int POLY_FRAC_W       = hsf4_lut_frac_width(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_GUARD_BITS
);

localparam int       LZC_WIDTH               = $clog2(MANTISSA_WIDTH + 1 + 1);
localparam int       REXP_WIDTH              = max(EXPONENT_WIDTH, LZC_WIDTH) + 1;

typedef logic signed [OUT_EXP_W - 1:0]      out_exp_t;      // Signed output exponent
typedef logic signed [REXP_WIDTH - 1:0]     rexp_t;         // Biased real exponent from exp_extract
typedef logic        [LZC_WIDTH - 1:0]      lzc_cnt_t;      // Leading-zero count of ext_mant
typedef logic        [POLY_FRAC_W - 1:0]    poly_frac_t;    // Normalized fraction u in Q0.W_F
typedef logic        [LUT_DEPTH_EXP2 - 1:0] lut_seg_idx_t;  // LUT segment index (k bits)
typedef logic        [POLY_DELTA_W - 1:0]   poly_delta_u_t; // Unsigned segment residual delta
typedef logic signed [POLY_DELTA_W - 1:0]   poly_delta_s_t; // Centered signed residual

localparam out_exp_t BIAS_S                  = (out_exp_t'(1) << (EXPONENT_WIDTH - 1)) - out_exp_t'(1);

// Unpacked and optional DAZ-masked operand
fp_s                 op_raw_fp;
fp_s                 op_eff_fp;

// Boundary classification flags
logic                is_nan;
logic                is_inf;
logic                is_denorm;
logic                is_zero;

// Special-value generator output
logic                exp2_zero_exact_one;

// sqrt / rcp / rsqrt path: pre-normalized mantissa & exponent
fp_mant_t            mul_frac;
out_exp_t            mul_unbiased_e;
out_exp_t            mul_half_e;
logic                mul_frac_zero;
logic                mul_e_is_odd;

// exp2 path: range reduction outputs
out_exp_t            exp2_rr_int;
poly_frac_t          exp2_rr_frac;
logic                exp2_rr_exact_int;
logic                exp2_rr_tiny_pos_sticky;
logic                exp2_rr_fast_ovfl;
logic                exp2_rr_fast_udfl;

// LUT input u in [0, 1) and curve select
sfu_curve_e          table_sel;
poly_frac_t          u_frac;
lut_seg_idx_t        u_seg_idx;
poly_delta_u_t       delta_u_full;
poly_delta_u_t       delta_u;
logic                delta_lsb_full;
logic                is_half_depth;

assign op_raw_fp                 = fp_s'(op_in);

// Optional DAZ masking: flush subnormal input to signed zero before classification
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

// Special-value bypass and sign classification
hsf4_sp_result_gen sp_result_gen_inst (
    .sign_in                (op_eff_fp.sign         ),
    .opcode_in              (opcode_in              ),
    .is_nan_in              (is_nan                 ),
    .is_inf_in              (is_inf                 ),
    .is_zero_in             (is_zero                ),
    .result_sign_out        (flags_out.result_sign  ),
    .result_pass_out        (flags_out.result_pass  ),
    .pass_nan_out           (flags_out.pass_nan     ),
    .pass_inf_out           (flags_out.pass_inf     ),
    .pass_zero_out          (flags_out.pass_zero    ),
    .pass_div_zero_out      (flags_out.pass_div_zero),
    .exp2_zero_exact_one_out(exp2_zero_exact_one    )
);

// Subnormal normalization for sqrt / rcp / rsqrt
`GENERATE_START
if (EN_DAZ_MODE == BOOL_FALSE) begin : g_prec_subnorm_norm
    // For linter
    logic         _unused_norm_msb;

    fp_ext_mant_t ext_mant_in;
    fp_ext_mant_t ext_mant_norm;
    lzc_cnt_t     lzc_cnt;
    rexp_t        real_exp_biased;

    assign ext_mant_in      = {~is_denorm, op_eff_fp.mantissa};

    hsf4_hblzc #(
        .DATA_WIDTH        (MANTISSA_WIDTH + 1),
        .LZC_BLK_WIDTH_EXP2(3                 )
    )
    hblzc_inst (
        .din(ext_mant_in),
        .lzc(lzc_cnt    )
    );

    hsf4_lshift #(
        .DATA_WIDTH      (MANTISSA_WIDTH + 1),
        .SFT_AMOUNT_WIDTH(LZC_WIDTH         ),
        .RADIX_EXP2      (2                 )
    )
    lshift_inst (
        .data_in (ext_mant_in  ),
        .sft_in  (lzc_cnt      ),
        .data_out(ext_mant_norm)
    );

    hsf4_exp_extract #(
        .EXPONENT_WIDTH(EXPONENT_WIDTH),
        .LZC_WIDTH     (LZC_WIDTH     )
    )
    exp_extract_inst (
        .exp_in   (op_eff_fp.exp  ),
        .denorm_in(is_denorm      ),
        .lzc_in   (lzc_cnt        ),
        .real_exp (real_exp_biased)
    );

    assign mul_frac         = ext_mant_norm[MANTISSA_WIDTH - 1:0];
    assign mul_unbiased_e   = out_exp_t'(real_exp_biased) - BIAS_S;

    // For linter
    assign _unused_norm_msb = ext_mant_norm[MANTISSA_WIDTH];
end : g_prec_subnorm_norm
else begin : g_daz_skip_norm
    // For linter
    logic     _unused_daz_denorm;

    // Bypass subnormal normalization in DAZ mode
    out_exp_t exp_unsigned_s;

    assign exp_unsigned_s     = signed'({{(OUT_EXP_W - EXPONENT_WIDTH){1'b0}}, op_eff_fp.exp});
    assign mul_frac           = op_eff_fp.mantissa;
    assign mul_unbiased_e     = exp_unsigned_s - BIAS_S;

    // For linter
    assign _unused_daz_denorm = is_denorm;
end : g_daz_skip_norm
`GENERATE_END

assign mul_frac_zero             = (mul_frac == '0);
assign mul_e_is_odd              = mul_unbiased_e[0];
assign mul_half_e                = mul_unbiased_e >>> 1;    // Arithmetic shift = floor(e / 2)

// Range reduction for exp2
hsf4_exp2_rr #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .POLY_FRAC_W   (POLY_FRAC_W   ),
    .OUT_EXP_W     (OUT_EXP_W     )
)
exp2_rr_inst (
    .sign_in            (op_eff_fp.sign         ),
    .exp_in             (op_eff_fp.exp          ),
    .mant_in            (op_eff_fp.mantissa     ),
    .exp_int_out        (exp2_rr_int            ),
    .frac_out           (exp2_rr_frac           ),
    .exact_int_out      (exp2_rr_exact_int      ),
    .tiny_pos_sticky_out(exp2_rr_tiny_pos_sticky),
    .fast_ovfl_out      (exp2_rr_fast_ovfl      ),
    .fast_udfl_out      (exp2_rr_fast_udfl      )
);

// Select curve, fraction, exponent, and flags by opcode
always_comb begin : op_path_mux
    case (opcode_in)
        SFU_OP_EXP2: begin
            table_sel                 = SFU_CURVE_EXP2;
            u_frac                    = exp2_rr_frac;
            exp_out                   = exp2_zero_exact_one ? '0 : exp2_rr_int;
            flags_out.exact_pow2      = exp2_zero_exact_one || exp2_rr_exact_int;
            flags_out.tiny_pos_sticky = !exp2_zero_exact_one && exp2_rr_tiny_pos_sticky;
            flags_out.fast_ovfl       = !exp2_zero_exact_one && exp2_rr_fast_ovfl;
            flags_out.fast_udfl       = !exp2_zero_exact_one && exp2_rr_fast_udfl;
        end
        SFU_OP_SQRT: begin
            table_sel                 = mul_e_is_odd ? SFU_CURVE_SQRT_ODD : SFU_CURVE_SQRT_EVEN;
            u_frac                    = {mul_frac, {LUT_GUARD_BITS{1'b0}}};
            exp_out                   = mul_half_e;
            flags_out.exact_pow2      = !mul_e_is_odd && mul_frac_zero;
            flags_out.tiny_pos_sticky = 1'b0;
            flags_out.fast_ovfl       = 1'b0;
            flags_out.fast_udfl       = 1'b0;
        end
        SFU_OP_RCP: begin
            table_sel                 = SFU_CURVE_RCP;
            u_frac                    = {mul_frac, {LUT_GUARD_BITS{1'b0}}};
            exp_out                   = mul_frac_zero ? (-mul_unbiased_e) : (-mul_unbiased_e - out_exp_t'(1));
            flags_out.exact_pow2      = mul_frac_zero;
            flags_out.tiny_pos_sticky = 1'b0;
            flags_out.fast_ovfl       = 1'b0;
            flags_out.fast_udfl       = 1'b0;
        end
        SFU_OP_RSQRT: begin
            table_sel                 = mul_e_is_odd ? SFU_CURVE_RSQRT_ODD : SFU_CURVE_RSQRT_EVEN;
            u_frac                    = {mul_frac, {LUT_GUARD_BITS{1'b0}}};
            exp_out                   = (!mul_e_is_odd && mul_frac_zero) ?
                (-mul_half_e) : (-mul_half_e - out_exp_t'(1));
            flags_out.exact_pow2      = !mul_e_is_odd && mul_frac_zero;
            flags_out.tiny_pos_sticky = 1'b0;
            flags_out.fast_ovfl       = 1'b0;
            flags_out.fast_udfl       = 1'b0;
        end
        default: begin
            table_sel                 = SFU_CURVE_EXP2;
            u_frac                    = '0;
            exp_out                   = '0;
            flags_out.exact_pow2      = 1'b0;
            flags_out.tiny_pos_sticky = 1'b0;
            flags_out.fast_ovfl       = 1'b0;
            flags_out.fast_udfl       = 1'b0;
        end
    endcase
end : op_path_mux

// Extract segment index and residual from u_frac
`GENERATE_START
if (LUT_DEPTH_EXP2 <= POLY_FRAC_W) begin : g_seg_in_range
    localparam int REM_BITS = POLY_FRAC_W - LUT_DEPTH_EXP2;

    assign u_seg_idx        = u_frac[POLY_FRAC_W - 1 -: LUT_DEPTH_EXP2];

    if (REM_BITS >= POLY_DELTA_W) begin : g_delta_full
        assign delta_u_full   = u_frac[REM_BITS - 1 -: POLY_DELTA_W];

        if (REM_BITS > POLY_DELTA_W) begin : g_delta_lsb_present
            assign delta_lsb_full = u_frac[REM_BITS - POLY_DELTA_W - 1];

            if (REM_BITS > (POLY_DELTA_W + 1)) begin : g_unused_sub_lsb
                // For linter
                logic _unused_sub_lsb;

                // For linter
                assign _unused_sub_lsb = &{1'b0, u_frac[REM_BITS - POLY_DELTA_W - 2:0]};
            end : g_unused_sub_lsb
        end : g_delta_lsb_present
        else begin : g_delta_lsb_zero
            assign delta_lsb_full = 1'b0;
        end : g_delta_lsb_zero
    end : g_delta_full
    else if (REM_BITS > 0) begin : g_delta_pad
        assign delta_u_full   = {u_frac[REM_BITS - 1:0], {(POLY_DELTA_W - REM_BITS){1'b0}}};
        assign delta_lsb_full = 1'b0;
    end : g_delta_pad
    else begin : g_delta_zero
        assign delta_u_full   = '0;
        assign delta_lsb_full = 1'b0;
    end : g_delta_zero
end : g_seg_in_range
else begin : g_seg_padded
    assign u_seg_idx        = {u_frac, {(LUT_DEPTH_EXP2 - POLY_FRAC_W){1'b0}}};
    assign delta_u_full     = '0;
    assign delta_lsb_full   = 1'b0;
end : g_seg_padded
`GENERATE_END

// Prefix-packed LUT address (4 * 2 ^ k entries)
// For k >= 2, rsqrt curves split non-uniformly at u = 0.5:
//   Full-depth (k_eff = k):     RCP (2'b00), RSQRT_EVEN [0, 0.5) (3'b010), RSQRT_ODD [0, 0.5) (3'b011)
//   Half-depth (k_eff = k - 1): RSQRT_EVEN [0.5, 1) (4'b1000), RSQRT_ODD [0.5, 1) (4'b1001),
//                               EXP2 (3'b101), SQRT_EVEN (3'b110), SQRT_ODD (3'b111)
`GENERATE_START
if (LUT_DEPTH_EXP2 > 2) begin : g_addr_k_gt_2
    always_comb begin : lut_addr_pack
        case (table_sel)
            SFU_CURVE_RCP: begin
                lut_addr_out  = {2'b00, u_seg_idx};
                is_half_depth = 1'b0;
            end
            SFU_CURVE_RSQRT_EVEN: begin
                if (u_seg_idx[LUT_DEPTH_EXP2 - 1]) begin
                    lut_addr_out  = {4'b1000, u_seg_idx[LUT_DEPTH_EXP2 - 2:1]};
                    is_half_depth = 1'b1;
                end
                else begin
                    lut_addr_out  = {3'b010, u_seg_idx[LUT_DEPTH_EXP2 - 2:0]};
                    is_half_depth = 1'b0;
                end
            end
            SFU_CURVE_RSQRT_ODD: begin
                if (u_seg_idx[LUT_DEPTH_EXP2 - 1]) begin
                    lut_addr_out  = {4'b1001, u_seg_idx[LUT_DEPTH_EXP2 - 2:1]};
                    is_half_depth = 1'b1;
                end
                else begin
                    lut_addr_out  = {3'b011, u_seg_idx[LUT_DEPTH_EXP2 - 2:0]};
                    is_half_depth = 1'b0;
                end
            end
            SFU_CURVE_EXP2: begin
                lut_addr_out  = {3'b101, u_seg_idx[LUT_DEPTH_EXP2 - 1:1]};
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_EVEN: begin
                lut_addr_out  = {3'b110, u_seg_idx[LUT_DEPTH_EXP2 - 1:1]};
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_ODD: begin
                lut_addr_out  = {3'b111, u_seg_idx[LUT_DEPTH_EXP2 - 1:1]};
                is_half_depth = 1'b1;
            end
            default: begin
                lut_addr_out  = '0;
                is_half_depth = 1'b0;
            end
        endcase
    end : lut_addr_pack
end : g_addr_k_gt_2
else if (LUT_DEPTH_EXP2 == 2) begin : g_addr_k_eq_2
    always_comb begin : lut_addr_pack
        case (table_sel)
            SFU_CURVE_RCP: begin
                lut_addr_out  = {2'b00, u_seg_idx};
                is_half_depth = 1'b0;
            end
            SFU_CURVE_RSQRT_EVEN: begin
                if (u_seg_idx[1]) begin
                    lut_addr_out  = 4'b1000;
                    is_half_depth = 1'b1;
                end
                else begin
                    lut_addr_out  = {3'b010, u_seg_idx[0]};
                    is_half_depth = 1'b0;
                end
            end
            SFU_CURVE_RSQRT_ODD: begin
                if (u_seg_idx[1]) begin
                    lut_addr_out  = 4'b1001;
                    is_half_depth = 1'b1;
                end
                else begin
                    lut_addr_out  = {3'b011, u_seg_idx[0]};
                    is_half_depth = 1'b0;
                end
            end
            SFU_CURVE_EXP2: begin
                lut_addr_out  = {3'b101, u_seg_idx[1]};
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_EVEN: begin
                lut_addr_out  = {3'b110, u_seg_idx[1]};
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_ODD: begin
                lut_addr_out  = {3'b111, u_seg_idx[1]};
                is_half_depth = 1'b1;
            end
            default: begin
                lut_addr_out  = '0;
                is_half_depth = 1'b0;
            end
        endcase
    end : lut_addr_pack
end : g_addr_k_eq_2
else begin : g_addr_k_eq_1
    always_comb begin : lut_addr_pack
        case (table_sel)
            SFU_CURVE_RCP: begin
                lut_addr_out  = {2'b00, u_seg_idx};
                is_half_depth = 1'b0;
            end
            SFU_CURVE_RSQRT_EVEN: begin
                lut_addr_out  = {2'b01, u_seg_idx};
                is_half_depth = 1'b0;
            end
            SFU_CURVE_RSQRT_ODD: begin
                lut_addr_out  = 3'b100;
                is_half_depth = 1'b1;
            end
            SFU_CURVE_EXP2: begin
                lut_addr_out  = 3'b101;
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_EVEN: begin
                lut_addr_out  = 3'b110;
                is_half_depth = 1'b1;
            end
            SFU_CURVE_SQRT_ODD: begin
                lut_addr_out  = 3'b111;
                is_half_depth = 1'b1;
            end
            default: begin
                lut_addr_out  = '0;
                is_half_depth = 1'b0;
            end
        endcase
    end : lut_addr_pack
end : g_addr_k_eq_1
`GENERATE_END

// Half-depth regions slice residual 1 bit higher ({u_seg_idx[0], delta_u_full[W - 1:1]})
assign delta_u                   = is_half_depth ?
    {u_seg_idx[0], delta_u_full[POLY_DELTA_W - 1:1]} : delta_u_full;
assign poly_delta_lsb_out        = is_half_depth ? delta_u_full[0] : delta_lsb_full;

// Midpoint-centered residual delta~ = delta - 2 ^ -(k + 1) by inverting MSB
assign poly_delta_s_out          = poly_delta_s_t'({~delta_u[POLY_DELTA_W - 1], delta_u[POLY_DELTA_W - 2:0]});

endmodule : hsf4_preproc
