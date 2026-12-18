//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_squarer.sv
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
// PURPOSE: Truncated signed squarer for quadratic polynomial evaluation
//
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                        DEFAULT VALUE
// DELTA_W         >=2     Input centered residual width      18
// SQ_IN_W         >=4     Upper signed bits fed to squarer   14
// SQ_OUT_W        >=4     Truncated unsigned square width    13
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Truncated signed squarer for quadratic polynomial evaluation
module hsf4_squarer
#(
    parameter int DELTA_W  = 18,
    parameter int SQ_IN_W  = 14,
    parameter int SQ_OUT_W = 13
)
(
    input  logic signed [DELTA_W - 1:0]  poly_delta_s_in,
    output logic        [SQ_OUT_W - 1:0] poly_delta_sq_out
);

// Non-negative square of SQ_IN_W-bit signed value fits in (2 * SQ_IN_W - 1) unsigned bits
localparam int SQ_FULL_W     = 2 * SQ_IN_W;
localparam int SQ_UNSIGNED_W = 2 * SQ_IN_W - 1;
localparam int SQ_DROP_W     = (SQ_UNSIGNED_W > SQ_OUT_W) ? (SQ_UNSIGNED_W - SQ_OUT_W) : 0;

typedef logic signed [SQ_IN_W - 1:0]       sq_in_t;
typedef logic signed [SQ_FULL_W - 1:0]     sq_full_s_t;
typedef logic        [SQ_UNSIGNED_W - 1:0] sq_unsigned_t;

// For linter
logic         _unused_ok;

sq_in_t       delta_sq_in;
sq_full_s_t   sq_full_s;
sq_unsigned_t sq_unsigned;

// Slice upper SQ_IN_W signed bits
assign delta_sq_in = poly_delta_s_in[DELTA_W - 1 -: SQ_IN_W];

// Signed square
assign sq_full_s   = sq_full_s_t'(delta_sq_in) * sq_full_s_t'(delta_sq_in);
assign sq_unsigned = sq_full_s[SQ_UNSIGNED_W - 1:0];

// Truncate lower bits to retain top SQ_OUT_W bits
`GENERATE_START
if (SQ_DROP_W > 0) begin : g_sq_trunc
    assign poly_delta_sq_out = sq_unsigned[SQ_UNSIGNED_W - 1 -: SQ_OUT_W];

    // For linter
    assign _unused_ok        = &{
        1'b0, sq_full_s[SQ_FULL_W - 1], sq_unsigned[SQ_DROP_W - 1:0]
    };
end : g_sq_trunc
else if (SQ_UNSIGNED_W == SQ_OUT_W) begin : g_sq_exact
    assign poly_delta_sq_out = sq_unsigned;

    // For linter
    assign _unused_ok        = &{1'b0, sq_full_s[SQ_FULL_W - 1]};
end : g_sq_exact
else begin : g_sq_pad
    assign poly_delta_sq_out = {{(SQ_OUT_W - SQ_UNSIGNED_W){1'b0}}, sq_unsigned};

    // For linter
    assign _unused_ok        = &{1'b0, sq_full_s[SQ_FULL_W - 1]};
end : g_sq_pad

if (DELTA_W > SQ_IN_W) begin : g_unused_delta_lsb
    // For linter
    logic _unused_delta_lsb;

    // For linter
    assign _unused_delta_lsb = &{1'b0, poly_delta_s_in[DELTA_W - SQ_IN_W - 1:0]};
end : g_unused_delta_lsb
`GENERATE_END

endmodule : hsf4_squarer
