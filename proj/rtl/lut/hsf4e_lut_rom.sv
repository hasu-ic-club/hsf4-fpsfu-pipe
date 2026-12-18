//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4e_lut_rom.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/19    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Built-in 3-tier LUT ROM for HSF4E exp(x) unit.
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

// Built-in 3-tier LUT ROM for HSF4E exp(x) unit
module hsf4e_lut_rom
import hs_ifr_misc_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
import hsf4_lut_utils_pkg::*;
import hsf4e_typedef_pkg::*;
import hsf4e_lut_tables_pkg::*;
#(
    parameter int MANTISSA_WIDTH          = 23,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4e_lut_addr_width(MANTISSA_WIDTH,
                  BOOL_FALSE,
                  0
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4e_lut_data_width(MANTISSA_WIDTH,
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

localparam int               TIER_ID        = hsf4_builtin_tier_id(MANTISSA_WIDTH);
localparam int               TIER_MAX_M     = hsf4_builtin_tier_max_m(MANTISSA_WIDTH);
localparam int             LUT_DEPTH_EXP2 = hsf4e_resolve_lut_depth_exp2(
    MANTISSA_WIDTH, BOOL_FALSE, 0
);
localparam int               LUT_ENTRIES    = 1 << LUT_ADDR_WIDTH;
localparam lut_poly_type_e POLY_TYPE      = hsf4_resolve_lut_poly_type(
    MANTISSA_WIDTH, BOOL_FALSE, LUT_POLY_AUTO
);

// Source (tier peak) and destination (MANTISSA_WIDTH) coefficient bit widths
localparam int               SRC_C0_W       = hsf4_calc_lut_c0_width(TIER_MAX_M, HSF4_DEFAULT_GUARD_BITS);
localparam int             SRC_C1_FRAC_W  = hsf4_calc_lut_c1_frac_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C1_W       = hsf4_calc_lut_c1_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C2_FRAC_W  = hsf4_calc_lut_c2_frac_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);
localparam int             SRC_C2_W       = hsf4_calc_lut_c2_width(
    TIER_MAX_M, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);

localparam int             DST_C0_W       = hsf4_calc_lut_c0_width(
    MANTISSA_WIDTH, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C1_FRAC_W  = hsf4_calc_lut_c1_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C1_W       = hsf4_calc_lut_c1_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C2_FRAC_W  = hsf4_calc_lut_c2_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);
localparam int             DST_C2_W       = hsf4_calc_lut_c2_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, POLY_TYPE, HSF4_DEFAULT_GUARD_BITS
);

typedef logic [LUT_DATA_WIDTH - 1:0] lut_data_t;
typedef lut_data_t                   lut_table_t [LUT_ENTRIES];

logic [LUT_ADDR_WIDTH - 1:0] addr_reg;

// Build truncated ROM table (128-bit container supports 66-bit TIER2 words)
function automatic lut_table_t build_trunc_rom();
    lut_table_t     tbl;
    lut_word_u128_t raw_word;
    for (int i = 0; i < LUT_ENTRIES; i++) begin
        if (TIER_ID == 0) begin
            raw_word = lut_word_u128_t'(TIER0_LUT[i]);
        end
        else if (TIER_ID == 1) begin
            raw_word = lut_word_u128_t'(TIER1_LUT[i]);
        end
        else begin
            raw_word = lut_word_u128_t'(TIER2_LUT[i]);
        end
        tbl[i] = lut_data_t'(hsf4_trunc_lut_entry(
                raw_word, POLY_TYPE,
                SRC_C0_W, SRC_C1_FRAC_W, SRC_C1_W, SRC_C2_FRAC_W, SRC_C2_W,
                DST_C0_W, DST_C1_FRAC_W, DST_C1_W, DST_C2_FRAC_W, DST_C2_W
            ));
    end
    return          tbl;
endfunction : build_trunc_rom

// Register read address before table lookup
always_ff @(posedge clk) begin : rom_addr_reg
    if (ce) begin
        addr_reg <= addr_in;
    end
end : rom_addr_reg

// Select built-in tier table
`GENERATE_START
if ((TIER_ID == 0) && (MANTISSA_WIDTH == TIER_MAX_M)) begin : g_tier0_direct
    assign rdata_out                 = TIER0_LUT[addr_reg];
end : g_tier0_direct
else if ((TIER_ID == 1) && (MANTISSA_WIDTH == TIER_MAX_M)) begin : g_tier1_direct
    assign rdata_out                 = TIER1_LUT[addr_reg];
end : g_tier1_direct
else if ((TIER_ID == 2) && (MANTISSA_WIDTH == TIER_MAX_M)) begin : g_tier2_direct
    assign rdata_out                 = TIER2_LUT[addr_reg];
end : g_tier2_direct
else begin : g_tier_truncated
    localparam lut_table_t TRUNC_ROM = build_trunc_rom();

    assign rdata_out                 = TRUNC_ROM[addr_reg];
end : g_tier_truncated
`GENERATE_END

endmodule : hsf4e_lut_rom
