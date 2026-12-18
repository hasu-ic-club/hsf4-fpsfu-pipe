//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_postproc.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition
//                                        This module is adapted from
//                                        hsf2_postproc and hsf3_rndpack
//-------------------------------------------------------------------------
// PURPOSE: Post-processing unit of HSF4 pipelined FPSFU (subnormal right
//          shift, IEEE 754 GRS rounding, result packing, and exception flags).
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32            Exponent bit width          8
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// FP_ROUND_MODE      fp_round_mode_e IEEE 754 rounding mode      FP_ROUND_MODE_TIES_TO_EVEN
// EN_FTZ_MODE        bool_e          Enable FTZ output flushing  BOOL_FALSE
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Post-processing unit of HSF4 pipelined FPSFU.
module hsf4_postproc
import hs_ifr_misc_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH = 8,
    parameter int             MANTISSA_WIDTH = 23,
    parameter fp_round_mode_e FP_ROUND_MODE  = FP_ROUND_MODE_TIES_TO_EVEN,
    parameter bool_e          EN_FTZ_MODE    = BOOL_FALSE,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int SFT_DATA_W     = MANTISSA_WIDTH + 4,
    `LP_MODULE int SFT_AMT_W      = $clog2(SFT_DATA_W + 1)
)
(
    input  logic [SFT_DATA_W - 1:0]     sft_data_in,
    input  logic [SFT_AMT_W - 1:0]      rsft_amount_in,
    input  logic [EXPONENT_WIDTH - 1:0] exp_post_in,
    input  pacc_flags_s                 flags_in,

    output logic [OP_WIDTH - 1:0]       result_out,
    output exception_flags_s            exception_out
);

`HSF4_FP_TYPEDEF(EXPONENT_WIDTH, MANTISSA_WIDTH);
`HSF4_MANTISSA_TYPEDEF(MANTISSA_WIDTH);
`HSF4_EXPONENT_TYPEDEF(EXPONENT_WIDTH);
`HSF4_EXT_MANT_TYPEDEF(MANTISSA_WIDTH);

localparam fp_exp_t MAX_EXPONENT  = {EXPONENT_WIDTH{1'b1}};      // All-1 exponent (Inf / NaN)
localparam fp_exp_t EDGE_EXPONENT = MAX_EXPONENT - fp_exp_t'(1); // Maximum finite normal exponent

typedef logic [SFT_DATA_W - 1:0] sft_data_t;

// For linter
logic               _unused_ok;

// Subnormal right-shifted data and unpacked GRS
sft_data_t          rsfted_data;
fp_ext_mant_t       mant_pre_rnd;
grs_s               rsfted_grs;

// Rounding outputs and parallel carry / overflow detection
fp_ext_mant_t       rnd_mant;
logic               rnd_cout;
logic               grs_rnd_up;
logic               exp_carry;
logic               finite_ovfl;
logic               ovfl_to_inf;

// Final result fields
fp_exp_t            result_exp;
fp_mant_t           result_mant;
fp_s                result_fp;

// Subnormal right shifter (bypassed in FTZ mode)
`GENERATE_START
if (EN_FTZ_MODE == BOOL_FALSE) begin : g_prec_jam_rshift
    hsf4_jam_rshift #(
        .DATA_WIDTH       (SFT_DATA_W),
        .SFT_AMOUNT_WIDTH (SFT_AMT_W ),
        .RADIX_EXP2       (2         ),
        .JAM_GRP_SIZE_EXP2(2         )
    )
    post_jam_rshift_inst (
        .data_in (sft_data_in   ),
        .sft_in  (rsft_amount_in),
        .data_out(rsfted_data   )
    );
end : g_prec_jam_rshift
else begin : g_ftz_skip_rshift
    // For linter
    logic _unused_rsft;

    assign rsfted_data  = sft_data_in;

    // For linter
    assign _unused_rsft = &{1'b0, rsft_amount_in};
end : g_ftz_skip_rshift
`GENERATE_END

// Unpack mantissa and GRS from shifted data
assign mant_pre_rnd = rsfted_data[3 +: MANTISSA_WIDTH + 1];
assign rsfted_grs   = grs_s'(rsfted_data[0 +: $bits(grs_s)]);

// GRS rounding
hsf4_grs_round #(
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .FP_ROUND_MODE (FP_ROUND_MODE )
)
grs_round_inst (
    .sign_in     (flags_in.result_sign),
    .ext_mant_in (mant_pre_rnd        ),
    .grs_in      (rsfted_grs          ),
    .rnd_mant_out(rnd_mant            ),
    .rnd_cout    (rnd_cout            ),
    .rnd_up_out  (grs_rnd_up          )
);

// Exponent carry and post-round overflow detection
assign exp_carry    = (&mant_pre_rnd[MANTISSA_WIDTH - 1:0]) && grs_rnd_up;
assign finite_ovfl  = flags_in.finite_ovfl ||
    (!flags_in.result_pass && !flags_in.finite_udfl && exp_carry && (exp_post_in == EDGE_EXPONENT));

assign result_exp   = exp_post_in + fp_exp_t'(exp_carry);
assign result_mant  = rnd_mant[MANTISSA_WIDTH - 1:0];

assign ovfl_to_inf  = (FP_ROUND_MODE == FP_ROUND_MODE_TIES_TO_EVEN) ||
    ((FP_ROUND_MODE == FP_ROUND_MODE_TOWARD_POSITIVE) && !flags_in.result_sign) ||
    ((FP_ROUND_MODE == FP_ROUND_MODE_TOWARD_NEGATIVE) && flags_in.result_sign);

// Priority output multiplexer
always_comb begin : out_mux
    if (flags_in.result_pass && flags_in.pass_nan) begin
        result_fp.sign     = 1'b0;
        result_fp.exp      = MAX_EXPONENT;
        result_fp.mantissa = fp_mant_t'(1);
    end
    else if (flags_in.result_pass && flags_in.pass_inf) begin
        result_fp.sign     = flags_in.result_sign;
        result_fp.exp      = MAX_EXPONENT;
        result_fp.mantissa = '0;
    end
    else if (flags_in.result_pass && flags_in.pass_zero) begin
        result_fp.sign     = flags_in.result_sign;
        result_fp.exp      = '0;
        result_fp.mantissa = '0;
    end
    else if (flags_in.finite_udfl) begin
        result_fp.sign     = flags_in.result_sign;
        result_fp.exp      = '0;
        result_fp.mantissa = '0;
    end
    else if (finite_ovfl) begin
        result_fp.sign     = flags_in.result_sign;
        result_fp.exp      = ovfl_to_inf ? MAX_EXPONENT : EDGE_EXPONENT;
        result_fp.mantissa = ovfl_to_inf ? '0 : '1;
    end
    else begin
        result_fp.sign     = flags_in.result_sign;
        result_fp.exp      = result_exp;
        result_fp.mantissa = result_mant;
    end
end : out_mux

assign result_out   = result_fp;

// Exception flag classification
always_comb begin : e_flag_out
    exception_out.is_nan      = flags_in.result_pass && flags_in.pass_nan;
    exception_out.is_inf      = (flags_in.result_pass && !flags_in.pass_nan && flags_in.pass_inf) ||
        (!flags_in.result_pass && !flags_in.finite_udfl && finite_ovfl && ovfl_to_inf);
    exception_out.is_div_zero = flags_in.result_pass && !flags_in.pass_nan && flags_in.pass_div_zero;
end : e_flag_out

// For linter
assign _unused_ok   = &{1'b0, rnd_cout, rnd_mant[MANTISSA_WIDTH]};

endmodule : hsf4_postproc
