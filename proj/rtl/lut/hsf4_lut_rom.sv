//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_lut_rom.sv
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
// PURPOSE: Built-in 3-tier LUT ROM for HSF4 FPSFU.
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

// Built-in 3-tier LUT ROM for HSF4 FPSFU.
module hsf4_lut_rom
import hs_ifr_misc_typedefs_pkg::*;
import hs_ifr_int_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
import hsf4_lut_tables_pkg::*;
#(
    parameter int MANTISSA_WIDTH          = 23,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4_lut_addr_width(MANTISSA_WIDTH,
                  BOOL_FALSE,
                  0
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4_lut_data_width(MANTISSA_WIDTH,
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

localparam int             TIER_ID         = hsf4_builtin_tier_id(MANTISSA_WIDTH);
localparam int             TIER_MAX_M      = hsf4_builtin_tier_max_m(MANTISSA_WIDTH);
localparam int             LUT_ENTRIES     = 1 << LUT_ADDR_WIDTH;
localparam lut_poly_type_e POLY_TYPE   = hsf4_resolve_lut_poly_type(
    MANTISSA_WIDTH, BOOL_FALSE, LUT_POLY_AUTO
);

// Source (tier peak) and destination (MANTISSA_WIDTH) coefficient bit widths
localparam int             SRC_C0_W        = hsf4_lut_c0_width(TIER_MAX_M, BOOL_FALSE, HSF4_DEFAULT_GUARD_BITS);
localparam int SRC_C1_FRAC_W           = hsf4_lut_c1_frac_width(
    TIER_MAX_M, BOOL_FALSE, 0, HSF4_DEFAULT_GUARD_BITS
);
localparam int SRC_C1_W                = hsf4_lut_c1_width(
    TIER_MAX_M, BOOL_FALSE, 0, HSF4_DEFAULT_GUARD_BITS
);
localparam int SRC_C2_FRAC_W           = hsf4_lut_c2_frac_width(
    TIER_MAX_M, BOOL_FALSE, 0, LUT_POLY_AUTO, HSF4_DEFAULT_GUARD_BITS
);
localparam int SRC_C2_W                = hsf4_lut_c2_width(
    TIER_MAX_M, BOOL_FALSE, 0, LUT_POLY_AUTO, HSF4_DEFAULT_GUARD_BITS
);

localparam int DST_C0_W                = hsf4_lut_c0_width(
    MANTISSA_WIDTH, BOOL_FALSE, HSF4_DEFAULT_GUARD_BITS
);
localparam int DST_C1_FRAC_W           = hsf4_lut_c1_frac_width(
    MANTISSA_WIDTH, BOOL_FALSE, 0, HSF4_DEFAULT_GUARD_BITS
);
localparam int DST_C1_W                = hsf4_lut_c1_width(
    MANTISSA_WIDTH, BOOL_FALSE, 0, HSF4_DEFAULT_GUARD_BITS
);
localparam int DST_C2_FRAC_W           = hsf4_lut_c2_frac_width(
    MANTISSA_WIDTH, BOOL_FALSE, 0, LUT_POLY_AUTO, HSF4_DEFAULT_GUARD_BITS
);
localparam int DST_C2_W                = hsf4_lut_c2_width(
    MANTISSA_WIDTH, BOOL_FALSE, 0, LUT_POLY_AUTO, HSF4_DEFAULT_GUARD_BITS
);

// Downward truncation shift counts and sign-bit indices for compile-time tier scaling
//  Right shift to truncate c0 from tier peak to M
localparam int             C0_SHIFT        = SRC_C0_W - DST_C0_W;
//  Right shift to truncate c1 fractional bits
localparam int             C1_SHIFT        = SRC_C1_FRAC_W - DST_C1_FRAC_W;
//  Right shift to truncate c2 fractional bits
localparam int             C2_SHIFT        = SRC_C2_FRAC_W - DST_C2_FRAC_W;
//  Sign-bit index of tier-peak c2 (0 in LINEAR)
localparam int             SRC_C2_SIGN_BIT = (SRC_C2_W > 0) ? (SRC_C2_W - 1) : 0;
//  Sign-bit index of target c2 (0 in LINEAR)
localparam int             DST_C2_SIGN_BIT = (DST_C2_W > 0) ? (DST_C2_W - 1) : 0;

typedef logic [LUT_DATA_WIDTH - 1:0] lut_data_t;
typedef lut_data_t                   lut_table_t [LUT_ENTRIES];

logic [LUT_ADDR_WIDTH - 1:0] addr_reg;

// Round-to-nearest-even right shift for non-negative integers
function automatic uint64_t rne_rshift_u64(
        input uint64_t val,
        input int      shift
    );
    uint64_t half;
    uint64_t mask;
    uint64_t rem;
    uint64_t quot;
    if (shift <= 0) begin
        return val;
    end
    half = 64'd1 << (shift - 1);
    mask = (64'd1 << shift) - 64'd1;
    rem  = val & mask;
    quot = val >> shift;
    if ((rem > half) || ((rem == half) && quot[0])) begin
        return quot + 64'd1;
    end
    else begin
        return quot;
    end
endfunction : rne_rshift_u64

// Round-to-nearest-even right shift for signed integers
function automatic int64_t rne_rshift_s64(
        input int64_t val,
        input int     shift
    );
    uint64_t mag;
    uint64_t rnd_mag;
    if (shift <= 0) begin
        return val;
    end
    if (val >= 0) begin
        return int64_t'(rne_rshift_u64(uint64_t'(val), shift));
    end
    else begin
        mag     = uint64_t'(-val);
        rnd_mag = rne_rshift_u64(mag, shift);
        return -int64_t'(rnd_mag);
    end
endfunction : rne_rshift_s64

// Compile-time round-to-nearest truncation of a tier peak entry down to MANTISSA_WIDTH
function automatic lut_data_t trunc_tier_entry(
        input uint64_t raw_entry
    );
    uint64_t   src_c0;
    uint64_t   src_c1_raw;
    int64_t    src_c1_s;
    uint64_t   src_c2_raw;
    int64_t    src_c2_s;

    uint64_t   dst_c0;
    int64_t    dst_c1_s;
    int64_t    dst_c2_s;

    uint64_t   c0_max;
    int64_t    c1_min;
    int64_t    c1_max;
    int64_t    c2_min;
    int64_t    c2_max;
    lut_data_t packed_word;

    if (POLY_TYPE == LUT_POLY_QUADRATIC) begin
        src_c2_raw  = raw_entry & ((64'd1 << SRC_C2_W) - 64'd1);
        src_c1_raw  = (raw_entry >> SRC_C2_W) & ((64'd1 << SRC_C1_W) - 64'd1);
        src_c0      = (raw_entry >> (SRC_C1_W + SRC_C2_W)) & ((64'd1 << SRC_C0_W) - 64'd1);
    end
    else begin
        src_c2_raw  = 64'd0;
        src_c1_raw  = raw_entry & ((64'd1 << SRC_C1_W) - 64'd1);
        src_c0      = (raw_entry >> SRC_C1_W) & ((64'd1 << SRC_C0_W) - 64'd1);
    end

    // Sign-extend src_c1_raw from SRC_C1_W bits to 64-bit signed
    if (src_c1_raw[SRC_C1_W - 1]) begin
        src_c1_s    = int64_t'(src_c1_raw) - int64_t'(64'd1 << SRC_C1_W);
    end
    else begin
        src_c1_s    = int64_t'(src_c1_raw);
    end

    c0_max   = (64'd1 << DST_C0_W) - 64'd1;
    c1_min   = -int64_t'(64'd1 << (DST_C1_W - 1));
    c1_max   = int64_t'(64'd1 << (DST_C1_W - 1)) - 64'sd1;
    c2_min   = (DST_C2_W > 0) ? (-int64_t'(64'd1 << DST_C2_SIGN_BIT)) : 64'sd0;
    c2_max   = (DST_C2_W > 0) ? (int64_t'(64'd1 << DST_C2_SIGN_BIT) - 64'sd1) : 64'sd0;

    dst_c0   = rne_rshift_u64(src_c0, C0_SHIFT);
    if (dst_c0 > c0_max) begin
        dst_c0      = c0_max;
    end

    dst_c1_s = rne_rshift_s64(src_c1_s, C1_SHIFT);
    if (dst_c1_s < c1_min) begin
        dst_c1_s    = c1_min;
    end
    else if (dst_c1_s > c1_max) begin
        dst_c1_s    = c1_max;
    end

    if (POLY_TYPE == LUT_POLY_QUADRATIC) begin
        // Sign-extend src_c2_raw from SRC_C2_W bits to 64-bit signed
        if (src_c2_raw[SRC_C2_SIGN_BIT]) begin
            src_c2_s = int64_t'(src_c2_raw) - int64_t'(64'd1 << SRC_C2_W);
        end
        else begin
            src_c2_s = int64_t'(src_c2_raw);
        end

        dst_c2_s    = rne_rshift_s64(src_c2_s, C2_SHIFT);
        if (dst_c2_s < c2_min) begin
            dst_c2_s = c2_min;
        end
        else if (dst_c2_s > c2_max) begin
            dst_c2_s = c2_max;
        end

        packed_word = lut_data_t'(
            (dst_c0 << (DST_C1_W + DST_C2_W)) |
            ((uint64_t'(dst_c1_s) & ((64'd1 << DST_C1_W) - 64'd1)) << DST_C2_W) |
            (uint64_t'(dst_c2_s) & ((64'd1 << DST_C2_W) - 64'd1))
        );
    end
    else begin
        packed_word = lut_data_t'(
            (dst_c0 << DST_C1_W) |
            (uint64_t'(dst_c1_s) & ((64'd1 << DST_C1_W) - 64'd1))
        );
    end

    return     packed_word;
endfunction : trunc_tier_entry

// Build truncated ROM table
function automatic lut_table_t build_trunc_rom();
    lut_table_t tbl;
    for (int i = 0; i < LUT_ENTRIES; i++) begin
        if (TIER_ID == 0) begin
            tbl[i] = trunc_tier_entry(uint64_t'(TIER0_LUT[i]));
        end
        else if (TIER_ID == 1) begin
            tbl[i] = trunc_tier_entry(uint64_t'(TIER1_LUT[i]));
        end
        else begin
            tbl[i] = trunc_tier_entry(uint64_t'(TIER2_LUT[i]));
        end
    end
    return      tbl;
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
    assign rdata_out = TIER0_LUT[addr_reg];
end : g_tier0_direct
else if ((TIER_ID == 1) && (MANTISSA_WIDTH == TIER_MAX_M)) begin : g_tier1_direct
    assign rdata_out = TIER1_LUT[addr_reg];
end : g_tier1_direct
else if ((TIER_ID == 2) && (MANTISSA_WIDTH == TIER_MAX_M)) begin : g_tier2_direct
    assign rdata_out = TIER2_LUT[addr_reg];
end : g_tier2_direct
else begin : g_tier_truncated
    localparam lut_table_t TRUNC_ROM = build_trunc_rom();

    assign rdata_out = TRUNC_ROM[addr_reg];
end : g_tier_truncated
`GENERATE_END

endmodule : hsf4_lut_rom
