//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_lshift.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: Cloned from hsf2_lshift v1.0
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    Cloned from hsf2_lshift v1.0
//-------------------------------------------------------------------------
// PURPOSE: Unsigned left shifter (radix-N shifter)
//
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                     DEFAULT VALUE
// DATA_WIDTH          1-128       Shifted data width              24
// SFT_AMOUNT_WIDTH    1-128       Shift amount width              8
// RADIX_EXP2          1..30       Radix of each shift stage (2^N) 2
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Unsigned left shifter (radix-N shifter)
module hsf4_lshift
#(
    parameter int DATA_WIDTH       = 24,
    parameter int SFT_AMOUNT_WIDTH = 8,
    parameter int RADIX_EXP2       = 2
)
(
    input  logic [DATA_WIDTH - 1:0]       data_in,
    input  logic [SFT_AMOUNT_WIDTH - 1:0] sft_in,

    output logic [DATA_WIDTH - 1:0]       data_out
);

genvar         stg;
genvar         bit_idx;

localparam bit VALID_RADIX_EXP2  = (RADIX_EXP2 >= 1) && (RADIX_EXP2 <= 30);
localparam int RADIX             = 2 ** (VALID_RADIX_EXP2 ? RADIX_EXP2 : 1);
localparam int SHIFT_LIMIT_WIDTH = $clog2(DATA_WIDTH + 1);
localparam int LOW_SHIFT_WIDTH   = (SFT_AMOUNT_WIDTH < SHIFT_LIMIT_WIDTH) ?
    SFT_AMOUNT_WIDTH : SHIFT_LIMIT_WIDTH;
localparam int SFT_BIT_WIDTH     = $clog2(RADIX);
localparam int SFT_STAGES        = 1 + (LOW_SHIFT_WIDTH - 1) / SFT_BIT_WIDTH;

typedef logic [DATA_WIDTH - 1:0]      data_t;
typedef logic [LOW_SHIFT_WIDTH - 1:0] sft_sel_t;

sft_sel_t      sft_sel;

assign sft_sel = sft_in[LOW_SHIFT_WIDTH - 1:0];

`GENERATE_START
if (!VALID_RADIX_EXP2) begin : g_invalid_radix
    initial $fatal(1, "hsf4_lshift RADIX_EXP2 must be between 1 and 30, got %0d", RADIX_EXP2);
end : g_invalid_radix

for (stg = 1; stg <= SFT_STAGES; stg++) begin : g_radix_stage
    localparam int BIT_OFFSET     = SFT_BIT_WIDTH * (stg - 1);
    localparam int REMAINING_BITS = LOW_SHIFT_WIDTH - BIT_OFFSET;
    localparam int DIGIT_WIDTH    = (REMAINING_BITS < SFT_BIT_WIDTH) ? REMAINING_BITS : SFT_BIT_WIDTH;
    localparam int SFT_CANDIDATES = 1 << DIGIT_WIDTH;

    data_t prev_stage_data;
    data_t stage_data;
    data_t candidate [SFT_CANDIDATES];

    if (stg == 1) begin : g_first_stage
        assign prev_stage_data = data_in;
    end : g_first_stage
    else begin : g_later_stages
        assign prev_stage_data = g_radix_stage[stg - 1].stage_data;
    end : g_later_stages

    assign candidate[0] = prev_stage_data;

    for (bit_idx = 1; bit_idx < SFT_CANDIDATES; bit_idx++) begin : g_fixed_shift
        localparam int SHIFT_COUNT = bit_idx << BIT_OFFSET;

        if (SHIFT_COUNT < DATA_WIDTH) begin : g_sft_in_range
            assign candidate[bit_idx] = prev_stage_data << SHIFT_COUNT;
        end : g_sft_in_range
        else begin : g_sft_zero
            assign candidate[bit_idx] = '0;
        end : g_sft_zero
    end : g_fixed_shift

    assign stage_data = candidate[sft_sel[BIT_OFFSET +: DIGIT_WIDTH]];
end : g_radix_stage

if (SFT_AMOUNT_WIDTH > LOW_SHIFT_WIDTH) begin : g_large_sft
    logic high_sft;

    assign high_sft = |sft_in[SFT_AMOUNT_WIDTH - 1:LOW_SHIFT_WIDTH];
    assign data_out = high_sft ? '0 : g_radix_stage[SFT_STAGES].stage_data;
end : g_large_sft
else begin : g_low_sft
    assign data_out = g_radix_stage[SFT_STAGES].stage_data;
end : g_low_sft
`GENERATE_END

endmodule : hsf4_lshift
