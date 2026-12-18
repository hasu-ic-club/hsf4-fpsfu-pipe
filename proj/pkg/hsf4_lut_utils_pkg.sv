//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_lut_utils_pkg.sv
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
// PURPOSE: Compile-time LUT entry RNE truncation helpers shared by
//          built-in ROM modules.
//
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Compile-time LUT entry truncation helpers
package hsf4_lut_utils_pkg;
    import hs_ifr_int_typedefs_pkg::*;
    import hsf4_typedef_pkg::*;

    // Wide container supporting packed LUT words > 64 bits (e.g. 66-bit HSF4E TIER2)
    typedef logic [127:0] lut_word_u128_t;

    // Round-to-nearest-even right shift for non-negative integers
    function automatic uint64_t hsf4_rne_rshift_u64(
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
    endfunction : hsf4_rne_rshift_u64

    // Round-to-nearest-even right shift for signed integers
    function automatic int64_t hsf4_rne_rshift_s64(
        input int64_t val,
        input int     shift
    );
        uint64_t mag;
        uint64_t rnd_mag;
        if (shift <= 0) begin
            return val;
        end
        if (val >= 0) begin
            return int64_t'(hsf4_rne_rshift_u64(uint64_t'(val), shift));
        end
        else begin
            mag     = uint64_t'(-val);
            rnd_mag = hsf4_rne_rshift_u64(mag, shift);
            return -int64_t'(rnd_mag);
        end
    endfunction : hsf4_rne_rshift_s64

    // Compile-time RNE truncation of a packed tier-peak LUT entry to a narrower M
    function automatic lut_word_u128_t hsf4_trunc_lut_entry(
        input lut_word_u128_t raw_entry,
        input lut_poly_type_e poly_type,
        input int             src_c0_w,
        input int             src_c1_frac_w,
        input int             src_c1_w,
        input int             src_c2_frac_w,
        input int             src_c2_w,
        input int             dst_c0_w,
        input int             dst_c1_frac_w,
        input int             dst_c1_w,
        input int             dst_c2_frac_w,
        input int             dst_c2_w
    );
        int             c0_shift;
        int             c1_shift;
        int             c2_shift;
        int             src_c2_sign_bit;
        int             dst_c2_sign_bit;

        uint64_t        src_c0;
        uint64_t        src_c1_raw;
        int64_t         src_c1_s;
        uint64_t        src_c2_raw;
        int64_t         src_c2_s;

        uint64_t        dst_c0;
        int64_t         dst_c1_s;
        int64_t         dst_c2_s;

        uint64_t        c0_max;
        int64_t         c1_min;
        int64_t         c1_max;
        int64_t         c2_min;
        int64_t         c2_max;
        lut_word_u128_t packed_word;

        c0_shift        = src_c0_w - dst_c0_w;
        c1_shift        = src_c1_frac_w - dst_c1_frac_w;
        c2_shift        = src_c2_frac_w - dst_c2_frac_w;
        src_c2_sign_bit = (src_c2_w > 0) ? (src_c2_w - 1) : 0;
        dst_c2_sign_bit = (dst_c2_w > 0) ? (dst_c2_w - 1) : 0;

        if (poly_type == LUT_POLY_QUADRATIC) begin
            src_c2_raw = uint64_t'(raw_entry & ((128'd1 << src_c2_w) - 128'd1));
            src_c1_raw = uint64_t'((raw_entry >> src_c2_w) & ((128'd1 << src_c1_w) - 128'd1));
            src_c0     = uint64_t'((raw_entry >> (src_c1_w + src_c2_w)) &
                ((128'd1 << src_c0_w) - 128'd1));
        end
        else begin
            src_c2_raw = 64'd0;
            src_c1_raw = uint64_t'(raw_entry & ((128'd1 << src_c1_w) - 128'd1));
            src_c0     = uint64_t'((raw_entry >> src_c1_w) & ((128'd1 << src_c0_w) - 128'd1));
        end

        // Sign-extend src_c1_raw from src_c1_w bits to 64-bit signed
        if ((src_c1_raw & (64'd1 << (src_c1_w - 1))) != 64'd0) begin
            src_c1_s = int64_t'(src_c1_raw) - int64_t'(64'd1 << src_c1_w);
        end
        else begin
            src_c1_s = int64_t'(src_c1_raw);
        end

        c0_max   = (64'd1 << dst_c0_w) - 64'd1;
        c1_min   = -int64_t'(64'd1 << (dst_c1_w - 1));
        c1_max   = int64_t'(64'd1 << (dst_c1_w - 1)) - 64'sd1;
        c2_min   = (dst_c2_w > 0) ? (-int64_t'(64'd1 << dst_c2_sign_bit)) : 64'sd0;
        c2_max   = (dst_c2_w > 0) ? (int64_t'(64'd1 << dst_c2_sign_bit) - 64'sd1) : 64'sd0;

        dst_c0   = hsf4_rne_rshift_u64(src_c0, c0_shift);
        if (dst_c0 > c0_max) begin
            dst_c0 = c0_max;
        end

        dst_c1_s = hsf4_rne_rshift_s64(src_c1_s, c1_shift);
        if (dst_c1_s < c1_min) begin
            dst_c1_s = c1_min;
        end
        else if (dst_c1_s > c1_max) begin
            dst_c1_s = c1_max;
        end

        if (poly_type == LUT_POLY_QUADRATIC) begin
            if ((src_c2_raw & (64'd1 << src_c2_sign_bit)) != 64'd0) begin
                src_c2_s = int64_t'(src_c2_raw) - int64_t'(64'd1 << src_c2_w);
            end
            else begin
                src_c2_s = int64_t'(src_c2_raw);
            end

            dst_c2_s = hsf4_rne_rshift_s64(src_c2_s, c2_shift);
            if (dst_c2_s < c2_min) begin
                dst_c2_s = c2_min;
            end
            else if (dst_c2_s > c2_max) begin
                dst_c2_s = c2_max;
            end

            packed_word =
                (lut_word_u128_t'(dst_c0) << (dst_c1_w + dst_c2_w)) |
                ((lut_word_u128_t'(uint64_t'(dst_c1_s)) & ((128'd1 << dst_c1_w) - 128'd1)) << dst_c2_w) |
                (lut_word_u128_t'(uint64_t'(dst_c2_s)) & ((128'd1 << dst_c2_w) - 128'd1));
        end
        else begin
            packed_word =
                (lut_word_u128_t'(dst_c0) << dst_c1_w) |
                (lut_word_u128_t'(uint64_t'(dst_c1_s)) & ((128'd1 << dst_c1_w) - 128'd1));
        end

        return packed_word;
    endfunction : hsf4_trunc_lut_entry

endpackage : hsf4_lut_utils_pkg
