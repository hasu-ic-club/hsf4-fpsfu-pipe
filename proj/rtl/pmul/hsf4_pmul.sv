//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_pmul.sv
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
// PURPOSE: Polynomial multiplication unit of HSF4 pipelined FPSFU.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32            Exponent bit width          8
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// EN_EXT_LUT_ROM     bool_e          Use external 1-cycle sync   BOOL_FALSE
//                                    LUT ROM instead of built-in
// EXT_LUT_DEPTH_EXP2 0-12            External ROM depth exp2     0 (auto)
//                                    (4 * 2 ^ N total, 0 = auto)
// EXT_LUT_POLY_TYPE  lut_poly_type_e External polynomial type    LUT_POLY_AUTO
// EXT_LUT_GUARD_BITS >=4             External internal guard     4
//                                    bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Polynomial multiplication unit of HSF4 pipelined FPSFU.
module hsf4_pmul
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH     = 8,
    parameter int             MANTISSA_WIDTH     = 23,
    parameter bool_e          EN_EXT_LUT_ROM     = BOOL_FALSE,
    parameter int             EXT_LUT_DEPTH_EXP2 = 0,
    parameter lut_poly_type_e EXT_LUT_POLY_TYPE  = LUT_POLY_AUTO,
    parameter int             EXT_LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int LUT_DEPTH_EXP2            = hsf4_resolve_lut_depth_exp2(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE lut_poly_type_e LUT_POLY_TYPE = hsf4_resolve_lut_poly_type(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_POLY_TYPE
    ),
    `LP_MODULE int POLY_FRAC_W               = hsf4_lut_frac_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_W              = hsf4_lut_delta_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_SQ_W           = hsf4_lut_sq_out_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_SQ_PORT_W      = (POLY_DELTA_SQ_W > 0) ? POLY_DELTA_SQ_W : 1,
    `LP_MODULE int POLY_C1_FRAC_W            = hsf4_lut_c1_frac_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C1_W           = hsf4_lut_c1_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C2_W           = hsf4_lut_c2_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C2_PORT_W      = (POLY_COEFF_C2_W > 0) ? POLY_COEFF_C2_W : 1,
    `LP_MODULE int POLY_C0_ADJ_W             = POLY_FRAC_W + 2,
    `LP_MODULE int POLY_P1_SHIFT             = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W,
    `LP_MODULE int POLY_P1_RAW_W             = POLY_COEFF_C1_W + POLY_DELTA_W,
    `LP_MODULE int POLY_TERM_P1_W            = (POLY_P1_RAW_W > POLY_P1_SHIFT) ?
        (POLY_P1_RAW_W - POLY_P1_SHIFT) : 1,
    `LP_MODULE int POLY_TERM_P2_W            = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
        (max(POLY_FRAC_W - 2 * LUT_DEPTH_EXP2, 1) + 2) : 1,
    `LP_MODULE int EXP_BASE_W                = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W                 = EXP_BASE_W + 2
)
(
    input  logic        [POLY_C0_ADJ_W - 1:0]        poly_c0_adj_in,
    input  logic signed [POLY_COEFF_C1_W - 1:0]      poly_coeff_c1_in,
    input  logic signed [POLY_COEFF_C2_PORT_W - 1:0] poly_coeff_c2_in,
    input  logic signed [POLY_DELTA_W - 1:0]         poly_delta_s_in,
    input  logic        [POLY_DELTA_SQ_PORT_W - 1:0] poly_delta_sq_in,
    input  logic signed [OUT_EXP_W - 1:0]            exp_in,
    input  lut_flags_s                               flags_in,

    output logic        [POLY_C0_ADJ_W - 1:0]        poly_c0_adj_out,
    output logic signed [POLY_TERM_P1_W - 1:0]       poly_term_p1_out,
    output logic signed [POLY_TERM_P2_W - 1:0]       poly_term_p2_out,
    output logic signed [OUT_EXP_W - 1:0]            exp_out,
    output pmul_flags_s                              flags_out
);

typedef logic signed [POLY_P1_RAW_W - 1:0] p1_res_s_t;

p1_res_s_t p1_mul_res;

// Linear term: c1 * delta_s
hsf4_scmul #(
    .OP_A_WIDTH(POLY_COEFF_C1_W),
    .OP_B_WIDTH(POLY_DELTA_W   )
)
p1_scmul_inst (
    .op_a_in   (poly_coeff_c1_in),
    .op_b_in   (poly_delta_s_in ),
    .result_out(p1_mul_res      )
);

`GENERATE_START
if (POLY_P1_RAW_W > POLY_P1_SHIFT) begin : g_p1_slice
    // For linter
    logic _unused_p1_lsb;

    assign poly_term_p1_out = p1_mul_res[POLY_P1_RAW_W - 1:POLY_P1_SHIFT];

    // For linter
    assign _unused_p1_lsb   = &{1'b0, p1_mul_res[POLY_P1_SHIFT - 1:0]};
end : g_p1_slice
else begin : g_p1_sign_only
    // For linter
    logic _unused_p1_low;

    assign poly_term_p1_out = p1_mul_res[POLY_P1_RAW_W - 1];

    // For linter
    assign _unused_p1_low   = &{1'b0, p1_mul_res[POLY_P1_RAW_W - 2:0]};
end : g_p1_sign_only
`GENERATE_END

// Quadratic term: c2 * delta_sq
`GENERATE_START
if (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) begin : g_poly_p2
    // Quadratic multiply alignment
    localparam int POLY_C2_FRAC_W = hsf4_lut_c2_frac_width( // Fractional width F2 of c2 (Q3.F2)
        MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2, EXT_LUT_POLY_TYPE, EXT_LUT_GUARD_BITS
    );
    localparam int POLY_SQ_IN_W   = hsf4_lut_sq_in_width( // Signed input width fed to squarer
        MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2, EXT_LUT_POLY_TYPE, EXT_LUT_GUARD_BITS
    );
    localparam int SQ_FULL_BITS   = 2 * POLY_SQ_IN_W - 1;                            // Full unsigned square width (2 * SQ_IN_W - 1)
    localparam int SQ_DROP_W      = (SQ_FULL_BITS > POLY_DELTA_SQ_W) ?               // LSBs truncated inside squarer
        (SQ_FULL_BITS - POLY_DELTA_SQ_W) : 0;
    localparam int SQ_FRAC_W      = 2 * (LUT_DEPTH_EXP2 + POLY_SQ_IN_W) - SQ_DROP_W; // Fractional scale bits of delta_sq
    localparam int P2_B_W         = POLY_DELTA_SQ_W + 1;                             // Signed width of delta_sq
    localparam int P2_SHIFT       = (POLY_C2_FRAC_W + SQ_FRAC_W) - POLY_FRAC_W;      // Right shift to align P2 to 2 ^ -W_F
    localparam int P2_RES_W       = POLY_COEFF_C2_W + P2_B_W;                        // Full signed product width

    typedef logic signed [P2_B_W - 1:0]   p2_b_s_t;
    typedef logic signed [P2_RES_W - 1:0] p2_res_s_t;

    p2_b_s_t   delta_sq_s;
    p2_res_s_t p2_mul_res;

    assign delta_sq_s             = signed'({1'b0, poly_delta_sq_in});

    hsf4_scmul #(
        .OP_A_WIDTH(POLY_COEFF_C2_W),
        .OP_B_WIDTH(P2_B_W         )
    )
    p2_scmul_inst (
        .op_a_in   (poly_coeff_c2_in),
        .op_b_in   (delta_sq_s      ),
        .result_out(p2_mul_res      )
    );

    assign poly_term_p2_out       = p2_mul_res[P2_SHIFT +: POLY_TERM_P2_W];

    if (P2_RES_W > (P2_SHIFT + POLY_TERM_P2_W)) begin : g_p2_unused_msb_lsb
        // For linter
        logic _unused_p2_bits;

        // For linter
        assign _unused_p2_bits    = &{
                1'b0, p2_mul_res[P2_RES_W - 1:(P2_SHIFT + POLY_TERM_P2_W)], p2_mul_res[P2_SHIFT - 1:0]
            };
    end : g_p2_unused_msb_lsb
    else begin : g_p2_unused_lsb
        // For linter
        logic _unused_p2_lsb;

        // For linter
        assign _unused_p2_lsb     = &{1'b0, p2_mul_res[P2_SHIFT - 1:0]};
    end : g_p2_unused_lsb
end : g_poly_p2
else begin : g_poly_linear
    // For linter
    logic _unused_quad_in;

    assign poly_term_p2_out       = '0;

    // For linter
    assign _unused_quad_in        = &{1'b0, poly_coeff_c2_in, poly_delta_sq_in};
end : g_poly_linear
`GENERATE_END

// Forward adjusted constant term and exponent
always_comb begin : pass_c0_exp
    poly_c0_adj_out = poly_c0_adj_in;
    exp_out         = exp_in;
end : pass_c0_exp

// Pass the flags
always_comb begin : flags_pass
    flags_out.result_sign     = flags_in.result_sign;
    flags_out.result_pass     = flags_in.result_pass;
    flags_out.pass_nan        = flags_in.pass_nan;
    flags_out.pass_inf        = flags_in.pass_inf;
    flags_out.pass_zero       = flags_in.pass_zero;
    flags_out.pass_div_zero   = flags_in.pass_div_zero;
    flags_out.exact_pow2      = flags_in.exact_pow2;
    flags_out.tiny_pos_sticky = flags_in.tiny_pos_sticky;
    flags_out.fast_ovfl       = flags_in.fast_ovfl;
    flags_out.fast_udfl       = flags_in.fast_udfl;
end : flags_pass

endmodule : hsf4_pmul
