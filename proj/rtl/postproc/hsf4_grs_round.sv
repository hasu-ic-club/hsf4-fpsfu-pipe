//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_grs_round.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: Cloned from hsf2_grs_round v0.2
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    Cloned from hsf2_grs_round v0.2
//-------------------------------------------------------------------------
// PURPOSE: Floating-point mantissa rounding with GRS bits
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// FP_ROUND_MODE      fp_round_mode_e IEEE 754 rounding mode      FP_ROUND_MODE_TIES_TO_EVEN
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Floating-point mantissa rounding with GRS bits
module hsf4_grs_round
import hsf4_typedef_pkg::*;
#(
    parameter int             MANTISSA_WIDTH = 23,
    parameter fp_round_mode_e FP_ROUND_MODE  = FP_ROUND_MODE_TIES_TO_EVEN
)
(
    input  logic                        sign_in,
    input  logic [MANTISSA_WIDTH:0]     ext_mant_in,
    input  grs_s                        grs_in,

    output logic [MANTISSA_WIDTH:0]     rnd_mant_out,
    output logic                        rnd_cout,
    output logic                        rnd_up_out
);

typedef logic [MANTISSA_WIDTH + 1:0] rnd_sum_t;

logic rnd_up;

`GENERATE_START
if (FP_ROUND_MODE == FP_ROUND_MODE_TIES_TO_EVEN) begin : g_round_tte
    // For linter
    logic _unused_ok;

    logic lsb_mant;

    assign lsb_mant                 = ext_mant_in[0];
    assign rnd_up                   = grs_in.guard && (grs_in.round || grs_in.sticky || lsb_mant);
    assign {rnd_cout, rnd_mant_out} = rnd_sum_t'(ext_mant_in) + rnd_sum_t'(rnd_up);

    // For linter
    assign _unused_ok               = &{1'b0, sign_in};
end : g_round_tte
else if (FP_ROUND_MODE == FP_ROUND_MODE_TOWARD_ZERO) begin : g_round_tz
    // For linter
    logic _unused_ok;

    assign rnd_up                   = 1'b0;
    assign {rnd_cout, rnd_mant_out} = {1'b0, ext_mant_in};

    // For linter
    assign _unused_ok               = &{1'b0, sign_in, grs_in};
end : g_round_tz
else if (FP_ROUND_MODE == FP_ROUND_MODE_TOWARD_POSITIVE) begin : g_round_tp
    assign rnd_up                   = !sign_in && (grs_in.guard || grs_in.round || grs_in.sticky);
    assign {rnd_cout, rnd_mant_out} = rnd_sum_t'(ext_mant_in) + rnd_sum_t'(rnd_up);
end : g_round_tp
else begin : g_round_tn
    assign rnd_up                   = sign_in && (grs_in.guard || grs_in.round || grs_in.sticky);
    assign {rnd_cout, rnd_mant_out} = rnd_sum_t'(ext_mant_in) + rnd_sum_t'(rnd_up);
end : g_round_tn
`GENERATE_END

assign rnd_up_out = rnd_up;

endmodule : hsf4_grs_round
