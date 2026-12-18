//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4r_lut_rom.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.2
// VERSION DESCRIPTION: Power-of-two synchronous ROM wrapper for BRAM inference
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/19    First Edition
// 0.2        O. Tsusaki    2026/12/19    Align ROM array to power-of-two depth
//                                        with mirrored upper-half padding
//-------------------------------------------------------------------------
// PURPOSE: Built-in 3-tier LUT ROM for HSF4R rcp/rsqrt unit.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME  RANGE   DESCRIPTION                        DEFAULT VALUE
// MANTISSA_WIDTH  1-23    Mantissa bit width                 23
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Built-in 3-tier LUT ROM for HSF4R rcp/rsqrt unit
module hsf4r_lut_rom
import hs_ifr_misc_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
import hsf4_lut_utils_pkg::*;
import hsf4r_typedef_pkg::*;
import hsf4r_lut_tables_pkg::*;
#(
    parameter int MANTISSA_WIDTH          = 23,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4r_lut_addr_width(MANTISSA_WIDTH,
                  BOOL_FALSE,
                  0
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4r_lut_data_width(MANTISSA_WIDTH,
                  BOOL_FALSE,
                  0,
                  LUT_POLY_AUTO,
                  HSF4_DEFAULT_GUARD_BITS
    )
)
(
    input  logic                        clk,
    input  logic                        ce,
    input  logic [LUT_ADDR_WIDTH - 1:0] addr_in,

    output logic [LUT_DATA_WIDTH - 1:0] rdata_out
);

localparam int             TIER_ID        = hsf4_builtin_tier_id(MANTISSA_WIDTH);
localparam int             TIER_MAX_M     = hsf4_builtin_tier_max_m(MANTISSA_WIDTH);
localparam int             LUT_DEPTH_EXP2 = hsf4r_resolve_lut_depth_exp2(
    MANTISSA_WIDTH, BOOL_FALSE, 0
);
localparam int             LUT_ENTRIES    = hsf4r_lut_entries(LUT_DEPTH_EXP2);
localparam int             ROM_DEPTH      = 1 << LUT_ADDR_WIDTH;
localparam int             ROM_HALF_BASE  = 1 << (LUT_ADDR_WIDTH - 1);
localparam int             ROM_TAIL_MASK  = (LUT_ENTRIES - ROM_HALF_BASE) - 1;
localparam lut_poly_type_e POLY_TYPE      = hsf4_resolve_lut_poly_type(
    MANTISSA_WIDTH, BOOL_FALSE, LUT_POLY_AUTO
);

// Source (tier peak) and destination (MANTISSA_WIDTH) coefficient bit widths
localparam int             SRC_C0_W      = hsf4_calc_lut_c0_width(TIER_MAX_M, HSF4_DEFAULT_GUARD_BITS);
localparam int             SRC_C1_FRAC_W = hsf4_calc_lut_c1_frac_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C1_W      = hsf4_calc_lut_c1_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C2_FRAC_W = hsf4_calc_lut_c2_frac_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C2_W      = hsf4_calc_lut_c2_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);

localparam int             DST_C0_W      = hsf4_calc_lut_c0_width(
    MANTISSA_WIDTH, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C1_FRAC_W = hsf4_calc_lut_c1_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C1_W      = hsf4_calc_lut_c1_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C2_FRAC_W = hsf4_calc_lut_c2_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C2_W      = hsf4_calc_lut_c2_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);

typedef logic [LUT_ADDR_WIDTH - 1:0] lut_addr_t;
typedef logic [LUT_DATA_WIDTH - 1:0] lut_data_t;
typedef lut_data_t                   lut_table_t [ROM_DEPTH];

lut_addr_t addr_reg;

// Build power-of-two ROM table; mirror valid upper-half slice across unused tail
// so upper-half unused address bits become redundant in combinational synthesis
function automatic lut_table_t build_rom_table();
    lut_table_t     tbl;
    lut_word_u128_t raw_word;
    for (int i = 0; i < ROM_DEPTH; i++) begin
        if (i < LUT_ENTRIES) begin
            if (TIER_ID == 0) begin
                raw_word = lut_word_u128_t'(TIER0_LUT[i]);
            end
            else if (TIER_ID == 1) begin
                raw_word = lut_word_u128_t'(TIER1_LUT[i]);
            end
            else begin
                raw_word = lut_word_u128_t'(TIER2_LUT[i]);
            end

            if (MANTISSA_WIDTH == TIER_MAX_M) begin
                tbl[i] = lut_data_t'(raw_word);
            end
            else begin
                tbl[i] = lut_data_t'(hsf4_trunc_lut_entry(
                    raw_word, POLY_TYPE,
                    SRC_C0_W, SRC_C1_FRAC_W, SRC_C1_W, SRC_C2_FRAC_W, SRC_C2_W,
                    DST_C0_W, DST_C1_FRAC_W, DST_C1_W, DST_C2_FRAC_W, DST_C2_W
                ));
            end
        end
        else begin
            tbl[i] = tbl[ROM_HALF_BASE + (i & ROM_TAIL_MASK)];
        end
    end
    return tbl;
endfunction : build_rom_table

localparam lut_table_t ROM_TABLE = build_rom_table();

// Register read address before table lookup (synchronous BRAM template)
always_ff @(posedge clk) begin : rom_addr_reg
    if (ce) begin
        addr_reg <= addr_in;
    end
end : rom_addr_reg

assign rdata_out = ROM_TABLE[addr_reg];

endmodule : hsf4r_lut_rom
