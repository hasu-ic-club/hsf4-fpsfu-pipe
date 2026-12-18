//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_lut.sv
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
// PURPOSE: Polynomial coefficient look-up-table unit of HSF4 pipelined FPSFU.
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

// Polynomial coefficient look-up-table unit of HSF4 pipelined FPSFU.
module hsf4_lut
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH      = 8,
    parameter int             MANTISSA_WIDTH      = 23,
    parameter bool_e          EN_EXT_LUT_ROM      = BOOL_FALSE,
    parameter int             EXT_LUT_DEPTH_EXP2  = 0,
    parameter lut_poly_type_e EXT_LUT_POLY_TYPE   = LUT_POLY_AUTO,
    parameter int             EXT_LUT_GUARD_BITS  = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int LUT_DEPTH_EXP2       = hsf4_resolve_lut_depth_exp2(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE lut_poly_type_e LUT_POLY_TYPE = hsf4_resolve_lut_poly_type(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_POLY_TYPE
    ),
    `LP_MODULE int LUT_DATA_WIDTH       = hsf4_lut_data_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_FRAC_W          = hsf4_lut_frac_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_W         = hsf4_lut_delta_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_SQ_W      = hsf4_lut_sq_out_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_DELTA_SQ_PORT_W = (POLY_DELTA_SQ_W > 0) ? POLY_DELTA_SQ_W : 1,
    `LP_MODULE int POLY_COEFF_C0_W      = hsf4_lut_c0_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_C1_FRAC_W       = hsf4_lut_c1_frac_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C1_W      = hsf4_lut_c1_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C2_W      = hsf4_lut_c2_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    ),
    `LP_MODULE int POLY_COEFF_C2_PORT_W = (POLY_COEFF_C2_W > 0) ? POLY_COEFF_C2_W : 1,
    `LP_MODULE int POLY_P1_SHIFT        = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W,
    `LP_MODULE int POLY_C0_ADJ_W        = POLY_FRAC_W + 2,
    `LP_MODULE int EXP_BASE_W           = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4)),
    `LP_MODULE int OUT_EXP_W            = EXP_BASE_W + 2
)
(
    input  logic        [LUT_DATA_WIDTH - 1:0]       lut_data_in,
    input  logic signed [POLY_DELTA_W - 1:0]         poly_delta_s_in,
    input  logic                                     poly_delta_lsb_in,
    input  logic signed [OUT_EXP_W - 1:0]            exp_in,
    input  preproc_flags_s                           flags_in,

    output logic        [POLY_C0_ADJ_W - 1:0]        poly_c0_adj_out,
    output logic signed [POLY_COEFF_C1_W - 1:0]      poly_coeff_c1_out,
    output logic signed [POLY_COEFF_C2_PORT_W - 1:0] poly_coeff_c2_out,
    output logic signed [POLY_DELTA_W - 1:0]         poly_delta_s_out,
    output logic        [POLY_DELTA_SQ_PORT_W - 1:0] poly_delta_sq_out,
    output logic signed [OUT_EXP_W - 1:0]            exp_out,
    output lut_flags_s                               flags_out
);

localparam int POLY_SQ_IN_W = hsf4_lut_sq_in_width(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2, EXT_LUT_POLY_TYPE, EXT_LUT_GUARD_BITS
);
localparam int C1_EXT_W     = max(POLY_COEFF_C1_W, POLY_P1_SHIFT + 2) + 1;

typedef logic        [POLY_COEFF_C0_W - 1:0] poly_coeff_c0_t;
typedef logic signed [POLY_COEFF_C1_W - 1:0] poly_coeff_c1_t;
typedef logic signed [C1_EXT_W - 1:0]        c1_ext_s_t;
typedef logic signed [POLY_C0_ADJ_W - 1:0]   poly_c0_adj_s_t;

poly_coeff_c0_t poly_coeff_c0;
poly_coeff_c1_t poly_coeff_c1;
c1_ext_s_t      c1_lsb_rounded;
poly_c0_adj_s_t c1_lsb_corr;

// Unpack LUT coefficients
`GENERATE_START
if (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) begin : g_unpack_quadratic
    assign poly_coeff_c2_out = signed'(lut_data_in[0 +: POLY_COEFF_C2_W]);
    assign poly_coeff_c1     = signed'(lut_data_in[POLY_COEFF_C2_W +: POLY_COEFF_C1_W]);
    assign poly_coeff_c0     = lut_data_in[(POLY_COEFF_C1_W + POLY_COEFF_C2_W) +: POLY_COEFF_C0_W];

    hsf4_squarer #(
        .DELTA_W (POLY_DELTA_W   ),
        .SQ_IN_W (POLY_SQ_IN_W   ),
        .SQ_OUT_W(POLY_DELTA_SQ_W)
    )
    squarer_inst (
        .poly_delta_s_in  (poly_delta_s_in  ),
        .poly_delta_sq_out(poly_delta_sq_out)
    );
end : g_unpack_quadratic
else begin : g_unpack_linear
    assign poly_coeff_c2_out = '0;
    assign poly_coeff_c1     = signed'(lut_data_in[0 +: POLY_COEFF_C1_W]);
    assign poly_coeff_c0     = lut_data_in[POLY_COEFF_C1_W +: POLY_COEFF_C0_W];
    assign poly_delta_sq_out = '0;
end : g_unpack_linear
`GENERATE_END

// Fold rounded 0.5 * c1 * delta_lsb correction into (1 + c0) in Q2.W_F
assign poly_coeff_c1_out     = poly_coeff_c1;
assign c1_lsb_rounded        = (c1_ext_s_t'(poly_coeff_c1) + (c1_ext_s_t'(1) << POLY_P1_SHIFT)) >>>
    (POLY_P1_SHIFT + 1);
assign c1_lsb_corr           = poly_c0_adj_s_t'(c1_lsb_rounded);
assign poly_c0_adj_out       = {2'b01, poly_coeff_c0} +
    (poly_delta_lsb_in ? unsigned'(c1_lsb_corr) : '0);

// Pass exponent and residual delta
always_comb begin : pass_poly_delta_exp
    poly_delta_s_out = poly_delta_s_in;
    exp_out          = exp_in;
end : pass_poly_delta_exp

// Pass the flags
always_comb begin : pass_flags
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
end : pass_flags

endmodule : hsf4_lut
