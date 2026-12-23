//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_xc_mul_s1.sv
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
// PURPOSE: Part (stage) I of parallel operand multiplication (x * c for
//          SiLU, c pass-through for exp) of HSF4ESM.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH  1-32    Exponent bit width          8
// MANTISSA_WIDTH  1-23    Mantissa bit width          23
// EN_DAZ_MODE     bool_e  Enable DAZ input masking    BOOL_FALSE
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Part I of parallel operand multiplication for HSF4ESM
module hsf4esm_xc_mul_s1
import hs_ifr_misc_typedefs_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4esm_typedef_pkg::*;
#(
    parameter int    EXPONENT_WIDTH = 8,
    parameter int    MANTISSA_WIDTH = 23,
    parameter bool_e EN_DAZ_MODE    = BOOL_FALSE,
    `LP_MODULE int X_EXP_W   = hsf4es_x_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    ),
    `LP_MODULE int PROD_W    = 2 * (MANTISSA_WIDTH + 1),
    `LP_MODULE int MUL_EXP_W = hsf4esm_mul_exp_width(EXPONENT_WIDTH,
                     MANTISSA_WIDTH,
                     EN_DAZ_MODE
    )
)
(
    // Normalized operands x and c (x masked to 1.0 / exp 0 in exp mode)
    input  logic        [MANTISSA_WIDTH - 1:0] x_mant_in,
    input  logic signed [X_EXP_W - 1:0]        x_exp_in,
    input  logic        [MANTISSA_WIDTH - 1:0] c_mant_in,
    input  logic signed [X_EXP_W - 1:0]        c_exp_in,

    // Raw product and unbiased exponent
    output logic        [PROD_W - 1:0]         mul_prod_out,
    output logic signed [MUL_EXP_W - 1:0]      mul_exp_out
);

typedef logic        [PROD_W - 1:0]    prod_t;
typedef logic signed [MUL_EXP_W - 1:0] mul_exp_t;

// Mantissa multiplication and exponent addition
assign mul_prod_out = prod_t'({1'b1, x_mant_in}) * prod_t'({1'b1, c_mant_in});
assign mul_exp_out  = mul_exp_t'(x_exp_in) + mul_exp_t'(c_exp_in);

endmodule : hsf4esm_xc_mul_s1
