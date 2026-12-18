//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_jam_rshift.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: Cloned from hsf2_jam_rshift v0.1
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    Cloned from hsf2_jam_rshift v0.1
//-------------------------------------------------------------------------
// PURPOSE: Right-shift unit with sticky-bit generation for floating-point
//          range reduction and subnormal renormalization
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                       DEFAULT VALUE
// DATA_WIDTH          >=1         Shifted data and jam width        24
// SFT_AMOUNT_WIDTH    >=1         Shift amount width                8
// RADIX_EXP2          1..30       Radix of each shift stage (2^N)   2
// JAM_GRP_SIZE_EXP2   2..30       Bits in each sticky reduce group  2
//                                 (2^N)
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Right-shift unit with parallel sticky-bit generation
// Output bit 0 includes the bit shifted into it and all bits shifted out.
module hsf4_jam_rshift
#(
    parameter int DATA_WIDTH        = 24,
    parameter int SFT_AMOUNT_WIDTH  = 8,
    parameter int RADIX_EXP2        = 2,
    parameter int JAM_GRP_SIZE_EXP2 = 2
)
(
    input  logic [DATA_WIDTH - 1:0]       data_in,
    input  logic [SFT_AMOUNT_WIDTH - 1:0] sft_in,

    output logic [DATA_WIDTH - 1:0]       data_out
);

genvar             stage;
genvar             bit_idx;
genvar             grp_idx;

// Keep both powers of two representable as positive int values.
localparam     bit VALID_RADIX_EXP2   = (RADIX_EXP2 >= 1) && (RADIX_EXP2 <= 30);
localparam     bit VALID_JAM_GRP_EXP2 = (JAM_GRP_SIZE_EXP2 >= 2) && (JAM_GRP_SIZE_EXP2 <= 30);
localparam     int RADIX              = 2 ** (VALID_RADIX_EXP2 ? RADIX_EXP2 : 1);
localparam     int SHIFT_LIMIT_WIDTH  = $clog2(DATA_WIDTH + 1);
localparam     int LOW_SHIFT_WIDTH    = (SFT_AMOUNT_WIDTH < SHIFT_LIMIT_WIDTH) ?
    SFT_AMOUNT_WIDTH : SHIFT_LIMIT_WIDTH;
localparam     int SFT_BIT_WIDTH      = $clog2(RADIX);
localparam     int SFT_STAGES         = 1 + (LOW_SHIFT_WIDTH - 1) / SFT_BIT_WIDTH;

localparam     int JAM_GROUP_SIZE     = 2 ** (VALID_JAM_GRP_EXP2 ? JAM_GRP_SIZE_EXP2 : 2);
localparam     int JAM_OFFSET_WIDTH   = $clog2(JAM_GROUP_SIZE);
localparam     int JAM_GROUPS         = 1 + (DATA_WIDTH - 1) / JAM_GROUP_SIZE;
localparam     int JAM_INDEX_WIDTH    = (SHIFT_LIMIT_WIDTH > JAM_OFFSET_WIDTH) ?
    SHIFT_LIMIT_WIDTH - JAM_OFFSET_WIDTH : 1;
localparam     int JAM_MASK_WIDTH     = (JAM_GROUP_SIZE < DATA_WIDTH) ? JAM_GROUP_SIZE : DATA_WIDTH;

typedef logic [DATA_WIDTH - 1:0]       data_t;
typedef logic [LOW_SHIFT_WIDTH - 1:0]  shift_select_t;
typedef logic [JAM_OFFSET_WIDTH - 1:0] jam_offset_t;
typedef logic [JAM_INDEX_WIDTH - 1:0]  jam_index_t;
typedef logic [JAM_GROUPS - 1:0]       jam_groups_t;
typedef logic [JAM_MASK_WIDTH - 1:0]   jam_mask_t;

shift_select_t     shift_select;
jam_offset_t       jam_offset;
jam_index_t        shift_group;
jam_mask_t         jam_mask;
jam_groups_t       jam_groups;
data_t             jammed_data;

assign shift_select = sft_in[LOW_SHIFT_WIDTH - 1:0];
assign jam_offset   = jam_offset_t'(shift_select);
assign shift_group  = jam_index_t'(shift_select >> JAM_OFFSET_WIDTH);

`GENERATE_START
if (!VALID_RADIX_EXP2) begin : g_invalid_radix
    initial $fatal(1, "hsf4_jam_rshift RADIX_EXP2 must be between 1 and 30, got %0d", RADIX_EXP2);
end : g_invalid_radix

if (!VALID_JAM_GRP_EXP2) begin : g_invalid_jam_group
    initial $fatal(
        1, "hsf4_jam_rshift JAM_GRP_SIZE_EXP2 must be between 2 and 30, got %0d", JAM_GRP_SIZE_EXP2
    );
end : g_invalid_jam_group

for (stage = 1; stage <= SFT_STAGES; stage++) begin : g_radix_stage
    localparam int BIT_OFFSET     = SFT_BIT_WIDTH * (stage - 1);
    localparam int REMAINING_BITS = LOW_SHIFT_WIDTH - BIT_OFFSET;
    localparam int DIGIT_WIDTH    = (REMAINING_BITS < SFT_BIT_WIDTH) ? REMAINING_BITS : SFT_BIT_WIDTH;
    localparam int SFT_CANDIDATES = 1 << DIGIT_WIDTH;

    data_t prev_stage_data;
    data_t stage_data;
    data_t candidate [SFT_CANDIDATES];

    if (stage == 1) begin : g_first_stage
        assign prev_stage_data = data_in;
    end : g_first_stage
    else begin : g_later_stages
        assign prev_stage_data = g_radix_stage[stage - 1].stage_data;
    end : g_later_stages

    assign candidate[0] = prev_stage_data;

    for (bit_idx = 1; bit_idx < SFT_CANDIDATES; bit_idx++) begin : g_fixed_shift
        localparam int SHIFT_COUNT = bit_idx << BIT_OFFSET;
        assign candidate[bit_idx]  = prev_stage_data >> SHIFT_COUNT;
    end : g_fixed_shift

    assign stage_data = candidate[shift_select[BIT_OFFSET +: DIGIT_WIDTH]];
end : g_radix_stage

// Reduce the original input in parallel with shifting. Groups below the shift
// boundary contribute all bits. The offset selects the prefix of the boundary group.
for (bit_idx = 0; bit_idx < JAM_MASK_WIDTH; bit_idx++) begin : g_jam_prefix_mask
    if (bit_idx == 0) begin : g_jam_prefix_bit0
        assign jam_mask[bit_idx] = 1'b1;
    end : g_jam_prefix_bit0
    else begin : g_jam_prefix_bits
        assign jam_mask[bit_idx] = (bit_idx <= jam_offset);
    end : g_jam_prefix_bits
end : g_jam_prefix_mask

for (grp_idx = 0; grp_idx < JAM_GROUPS; grp_idx++) begin : g_jam_grp
    localparam jam_index_t GROUP_INDEX    = jam_index_t'(grp_idx);
    localparam int         GRP_BASE       = JAM_GROUP_SIZE * grp_idx;
    localparam int         REMAINING_BITS = DATA_WIDTH - GRP_BASE;
    localparam int         GRP_WIDTH      = (REMAINING_BITS < JAM_GROUP_SIZE) ?
        REMAINING_BITS : JAM_GROUP_SIZE;
    logic [GRP_WIDTH - 1:0] grp_data;
    logic                   grp_prefix;

    assign grp_data   = data_in[GRP_BASE +: GRP_WIDTH];
    assign grp_prefix = |(grp_data & jam_mask[GRP_WIDTH - 1:0]);

    if (grp_idx < ((1 << JAM_INDEX_WIDTH) - 1)) begin : g_grp_idx_in_range
        assign jam_groups[grp_idx] = ((shift_group > GROUP_INDEX) && (|grp_data)) ||
            ((shift_group == GROUP_INDEX) && grp_prefix);
    end : g_grp_idx_in_range
    else begin : g_grp_idx_out_range
        assign jam_groups[grp_idx] = ((shift_group == GROUP_INDEX) && grp_prefix);
    end : g_grp_idx_out_range
end : g_jam_grp

// Bit zero is the jam bit even when the data width is one.
assign jammed_data[0] = |jam_groups;
if (DATA_WIDTH > 1) begin : g_shifted_upper_bits
    // For linter
    logic _unused_ok;

    assign jammed_data[DATA_WIDTH - 1:1] = g_radix_stage[SFT_STAGES].stage_data[DATA_WIDTH - 1:1];

    // For linter
    assign _unused_ok                    = &{1'b0, g_radix_stage[SFT_STAGES].stage_data[0]};
end : g_shifted_upper_bits
else begin : g_shifted_bit0_only
    // For linter
    logic _unused_ok;

    // For linter
    assign _unused_ok = &{1'b0, g_radix_stage[SFT_STAGES].stage_data};
end : g_shifted_bit0_only

if (SFT_AMOUNT_WIDTH > LOW_SHIFT_WIDTH) begin : g_large_shift
    logic high_shift;

    assign high_shift = |sft_in[SFT_AMOUNT_WIDTH - 1:LOW_SHIFT_WIDTH];
    assign data_out   = high_shift ? data_t'(|data_in) : jammed_data;
end : g_large_shift
else begin : g_low_shift
    assign data_out = jammed_data;
end : g_low_shift
`GENERATE_END

endmodule : hsf4_jam_rshift
