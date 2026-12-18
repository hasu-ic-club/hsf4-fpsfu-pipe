//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_hblzc.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: Cloned from hsf2_hblzc v0.3
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    Cloned from hsf2_hblzc v0.3
//-------------------------------------------------------------------------
// PURPOSE: Hierarchical block leading zero counter for
//          de-normalized operands of floating point SFU
//
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                 DEFAULT VALUE
// DATA_WIDTH          1-128       Width to calculate the      23
//                                 leading zeros
// LZC_BLK_WIDTH_EXP2  1-8         Bit width in 2^N of         3
//                                 each block
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Hierarchical block leading zero counter
module hsf4_hblzc
#(
    parameter  int DATA_WIDTH         = 23,
    parameter  int LZC_BLK_WIDTH_EXP2 = 3,
    `LP_MODULE int LZC_WIDTH  = $clog2(DATA_WIDTH + 1)
)
(
    input  logic [DATA_WIDTH - 1:0] din,
    output logic [LZC_WIDTH - 1:0]  lzc
);

genvar         idx;

localparam int LZC_BLOCK_WIDTH            = 2 ** LZC_BLK_WIDTH_EXP2;
localparam int NUM_BLOCKS                 = (DATA_WIDTH + LZC_BLOCK_WIDTH - 1) / LZC_BLOCK_WIDTH;
localparam int EXT_DWIDTH                 = NUM_BLOCKS * LZC_BLOCK_WIDTH;
localparam int PAD_BITS                   = EXT_DWIDTH - DATA_WIDTH;
localparam int BLK_LZC_WIDTH              = $clog2(LZC_BLOCK_WIDTH);
localparam int BLK_IDX_WIDTH              = (NUM_BLOCKS > 1) ? $clog2(NUM_BLOCKS) : 1;

typedef logic [EXT_DWIDTH - 1:0]      ext_data_t;
typedef logic [LZC_BLOCK_WIDTH - 1:0] blk_t;
typedef logic [BLK_LZC_WIDTH - 1:0]   blk_lzc_t;
typedef logic [BLK_IDX_WIDTH - 1:0]   blk_idx_t;

// Padded data with trailing zeros
ext_data_t     ext_data;

// LZC result for each block
logic          blk_non_zero  [NUM_BLOCKS];
blk_lzc_t      blk_lzc       [NUM_BLOCKS];

// Assign and padding the input data
`GENERATE_START
if (PAD_BITS > 0) begin : g_pad_lsb
    assign ext_data = {din, {PAD_BITS{1'b0}}};
end : g_pad_lsb
else begin : g_no_pad
    assign ext_data = din;
end : g_no_pad

// LZC blocks
for (idx = 0; idx < NUM_BLOCKS; idx++) begin : gen_lzc_blk
    blk_t blk_bits;

    // Assign block 0 -> MSB, ...
    assign blk_bits          = ext_data[$bits(ext_data_t) - 1 - idx * LZC_BLOCK_WIDTH -: LZC_BLOCK_WIDTH];

    // Detect the block non-zero
    assign blk_non_zero[idx] = |blk_bits;

    // Leading zero count inside block
    always_comb begin : lzc_in_blk
        blk_lzc[idx] = '0;

        for (int bidx = 0; bidx < $bits(blk_t); bidx++) begin
            if (blk_bits[LZC_BLOCK_WIDTH - 1 - bidx]) begin
                blk_lzc[idx] = BLK_LZC_WIDTH'(bidx);
                break;
            end
        end
    end : lzc_in_blk
end : gen_lzc_blk

if (NUM_BLOCKS == 1) begin : g_single_block
    assign lzc = blk_non_zero[0] ? LZC_WIDTH'(blk_lzc[0]) : LZC_WIDTH'(DATA_WIDTH);
end : g_single_block
else begin : g_multi_block
    // Block priority encoding
    always_comb begin : blk_prio_enc
        lzc = LZC_WIDTH'(DATA_WIDTH);

        for (int blk = 0; blk < NUM_BLOCKS; blk++) begin
            if (blk_non_zero[blk]) begin
                lzc = LZC_WIDTH'({blk_idx_t'(blk), blk_lzc[blk]});
                break;
            end
        end
    end : blk_prio_enc
end : g_multi_block
`GENERATE_END

endmodule : hsf4_hblzc
