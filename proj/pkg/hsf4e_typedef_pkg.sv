//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4e_typedef_pkg.sv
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
// PURPOSE: Variant-specific LUT geometry and log2(e) helpers for
//          HSF4E pipelined exp(x) unit.
//
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Type definitions and LUT helpers for HSF4E (exp)
package hsf4e_typedef_pkg;
    import hs_ifr_misc_typedefs_pkg::*;
    import hsf4_typedef_pkg::*;

    // High-precision log2(e) in unsigned Q1.HP (rounded to nearest even)
    localparam int HSF4E_HIGH_PREC_BITS           = 96;  // HP + 1

    typedef logic [HSF4E_HIGH_PREC_BITS - 1:0] hsf4e_log2e_hp_t;

    localparam hsf4e_log2e_hp_t HSF4E_LOG2E_Q1_HP = 96'hb8aa_3b29_5c17_f0bb_be87_fed0;

    typedef struct packed
    {
        logic sign;
        logic fast_sat;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic exp_zero_exact_one;
    } exp_scale_flags_s;

    // Resolve effective LUT index width k (k = 3 / 5 / 6 for built-in tiers)
    function automatic int hsf4e_resolve_lut_depth_exp2(
            input int    mantissa_width,
            input bool_e en_ext_lut_rom,
            input int    ext_lut_depth_exp2
        );
        if ((en_ext_lut_rom == BOOL_TRUE) && (ext_lut_depth_exp2 > 0)) begin
            return ext_lut_depth_exp2;
        end
        else if (mantissa_width <= 7) begin
            return 3;
        end
        else if (mantissa_width <= 11) begin
            return 5;
        end
        else begin
            return 6;
        end
    endfunction : hsf4e_resolve_lut_depth_exp2

    // LUT address width = k (single EXP2 curve, 2^k entries)
    function automatic int hsf4e_lut_addr_width(
            input int    mantissa_width,
            input bool_e en_ext_lut_rom,
            input int    ext_lut_depth_exp2
        );
        return hsf4e_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2);
    endfunction : hsf4e_lut_addr_width

    // Packed LUT ROM data width
    function automatic int hsf4e_lut_data_width(
            input int             mantissa_width,
            input bool_e          en_ext_lut_rom,
            input int             ext_lut_depth_exp2,
            input lut_poly_type_e ext_lut_poly_type,
            input int             ext_lut_guard_bits
        );
        return hsf4_calc_lut_data_width(
            mantissa_width,
            hsf4e_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4e_lut_data_width

    // Pure-SV ceil(log2(val)) helper (avoids $clog2 on function arguments in DC Presto)
    function automatic int hsf4e_clog2(input int val);
        int    v;
        int    res;
        if (val <= 1) begin
            return 0;
        end
        v   = val - 1;
        res = 0;
        for (int i = 0; i < 32; i++) begin
            if (v > 0) begin
                v   = v >> 1;
                res = res + 1;
            end
        end
        return res;
    endfunction : hsf4e_clog2

    // Integer magnitude width covering non-saturating exp(x) exponents
    function automatic int hsf4e_int_mag_width(
            input int exponent_width,
            input int mantissa_width
        );
        if (exponent_width >= 6) begin
            return exponent_width;
        end
        else begin
            return hsf4e_clog2((1 << (exponent_width - 1)) + mantissa_width + 1);
        end
    endfunction : hsf4e_int_mag_width

    // Scaled integer width (extra bit for Q2 carry of mant_raw * log2(e))
    function automatic int hsf4e_z_int_width(
            input int exponent_width,
            input int mantissa_width
        );
        return hsf4e_int_mag_width(exponent_width, mantissa_width) + 1;
    endfunction : hsf4e_z_int_width

    // Extra LSB guard bits retained before rounding the split log2(e) product
    localparam int HSF4E_SCALE_MUL_GUARD          = 2;

    // Retained scaled-product width for range reduction
    function automatic int hsf4e_z_keep_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4e_z_int_width(exponent_width, mantissa_width)
        + hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
    endfunction : hsf4e_z_keep_width

    // Fractional bit width of the log2(e) constant used for scaling
    function automatic int hsf4e_log2e_frac_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        keep_frac = hsf4e_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
            + HSF4E_SCALE_MUL_GUARD - 2;
        return (keep_frac < (HSF4E_HIGH_PREC_BITS - 1)) ?
            keep_frac : (HSF4E_HIGH_PREC_BITS - 1);
    endfunction : hsf4e_log2e_frac_width

    // Bit widths of the high / mid / low slices of log2(e)
    function automatic int hsf4e_log2e_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        log2e_total_w = 1 + hsf4e_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        return (log2e_total_w + 2) / 3;
    endfunction : hsf4e_log2e_hi_width

    function automatic int hsf4e_log2e_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        log2e_total_w = 1 + hsf4e_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        return (log2e_total_w - hi_w + 1) / 2;
    endfunction : hsf4e_log2e_mid_width

    function automatic int hsf4e_log2e_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        int mid_w;
        log2e_total_w = 1 + hsf4e_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        mid_w         = (log2e_total_w - hi_w + 1) / 2;
        return log2e_total_w - hi_w - mid_w;
    endfunction : hsf4e_log2e_lo_width

    // High-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4e_scale_pp_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4e_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
            + HSF4E_SCALE_MUL_GUARD;
    endfunction : hsf4e_scale_pp_hi_width

    // Mid-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4e_scale_pp_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int mid_w;
        int lo_w;
        keep_frac    = hsf4e_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4e_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        mid_w        = hsf4e_log2e_mid_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4e_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return mid_w + lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4e_scale_pp_mid_width

    // Low-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4e_scale_pp_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int lo_w;
        keep_frac    = hsf4e_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4e_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4e_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4e_scale_pp_lo_width

    // Right-shift amount width for range reduction
    function automatic int hsf4e_exp_sft_amt_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int sft_data_w;
        sft_data_w = hsf4e_z_keep_width(exponent_width, mantissa_width, lut_guard_bits);
        return hsf4e_clog2(sft_data_w + 1);
    endfunction : hsf4e_exp_sft_amt_width

    // Round Q1.HP log2(e) constant to Q1.frac_w (returned right-aligned)
    function automatic hsf4e_log2e_hp_t hsf4e_log2e_q1_const(input int frac_w);
        int              shift;
        hsf4e_log2e_hp_t half;
        hsf4e_log2e_hp_t mask;
        hsf4e_log2e_hp_t rem;
        hsf4e_log2e_hp_t quot;
        shift = (HSF4E_HIGH_PREC_BITS - 1) - frac_w;
        if (shift <= 0) begin
            return HSF4E_LOG2E_Q1_HP;
        end
        half  = hsf4e_log2e_hp_t'(1) << (shift - 1);
        mask  = (hsf4e_log2e_hp_t'(1) << shift) - hsf4e_log2e_hp_t'(1);
        rem   = HSF4E_LOG2E_Q1_HP & mask;
        quot  = HSF4E_LOG2E_Q1_HP >> shift;
        if ((rem > half) || ((rem == half) && quot[0])) begin
            return quot + hsf4e_log2e_hp_t'(1);
        end
        else begin
            return quot;
        end
    endfunction : hsf4e_log2e_q1_const

endpackage : hsf4e_typedef_pkg
