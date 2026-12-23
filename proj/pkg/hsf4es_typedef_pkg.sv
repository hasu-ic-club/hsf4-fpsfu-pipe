//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4es_typedef_pkg.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.2
// VERSION DESCRIPTION: Merge mutually exclusive datapaths
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/19    First Edition
// 0.2        O. Tsusaki    2026/12/23    Merge mutually exclusive datapaths
//                                        to reduce pipeline registers
//-------------------------------------------------------------------------
// PURPOSE: Type definitions, LUT geometry, log2(e) scaling, and
//          Goldschmidt datapath helpers for HSF4ES.
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Type definitions and helpers for HSF4ES
package hsf4es_typedef_pkg;
    import hs_ifr_misc_typedefs_pkg::*;
    import hsf4_typedef_pkg::*;

    // Operation code
    typedef enum logic
    {
        SFU_ES_OP_EXP  = 1'b0,
        SFU_ES_OP_SILU = 1'b1
    } sfu_es_op_e;

    // High-precision log2(e) in unsigned Q1.HP
    localparam int HSF4ES_HIGH_PREC_BITS            = 96; // HP + 1

    typedef logic [HSF4ES_HIGH_PREC_BITS - 1:0] hsf4es_log2e_hp_t;

    localparam hsf4es_log2e_hp_t HSF4ES_LOG2E_Q1_HP = 96'hb8aa_3b29_5c17_f0bb_be87_fed0;

    // Guard bits for split log2(e) product
    localparam int HSF4ES_SCALE_MUL_GUARD           = 2;

    // Minimum coefficient fractional width and residual width for Goldschmidt seed/iteration
    localparam int HSF4ES_GS_MIN_C1_FRAC_W          = 4;
    localparam int HSF4ES_GS_MIN_EPS_W              = 4;

    // Flags from scale to exp_rr
    typedef struct packed
    {
        logic is_silu;
        logic sign;
        logic fast_sat;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic exp_zero_exact_one;
    } es_scale_flags_s;

    // Sideband flags from exp_rr to pacc_denom
    typedef struct packed
    {
        logic is_silu;
        logic pass_x;
    } es_sideband_flags_s;

    // Flags from exp_rr to lut
    typedef struct packed
    {
        preproc_flags_s     preproc;
        es_sideband_flags_s sideband;
    } es_rr_flags_s;

    // Flags from lut to pmul
    typedef struct packed
    {
        lut_flags_s         lut;
        es_sideband_flags_s sideband;
    } es_lut_flags_s;

    // Flags from pmul to pacc_denom
    typedef struct packed
    {
        pmul_flags_s        pmul;
        es_sideband_flags_s sideband;
    } es_pmul_flags_s;

    // Flags across Goldschmidt stages
    typedef struct packed
    {
        logic result_sign;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic pass_div_zero;
        logic norm_sticky_extra;
        logic fast_ovfl;
        logic fast_udfl;
        logic is_silu;
        logic rcp_exact_one;
    } es_gs_flags_s;

    // Effective exp2 LUT index width
    function automatic int hsf4es_resolve_lut_depth_exp2(
            input int    mantissa_width,
            input bool_e en_ext_lut_rom,
            input int    ext_lut_depth_exp2
        );
        if ((en_ext_lut_rom == BOOL_TRUE) && (ext_lut_depth_exp2 > 0)) begin
            return ext_lut_depth_exp2;
        end
        else if (mantissa_width <= 7) begin
            return 4;
        end
        else if (mantissa_width <= 11) begin
            return 6;
        end
        else begin
            return 7;
        end
    endfunction : hsf4es_resolve_lut_depth_exp2

    // LUT address width
    function automatic int hsf4es_lut_addr_width(
            input int    mantissa_width,
            input bool_e en_ext_lut_rom,
            input int    ext_lut_depth_exp2
        );
        return hsf4es_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2);
    endfunction : hsf4es_lut_addr_width

    // Packed LUT ROM data width
    function automatic int hsf4es_lut_data_width(
            input int             mantissa_width,
            input bool_e          en_ext_lut_rom,
            input int             ext_lut_depth_exp2,
            input lut_poly_type_e ext_lut_poly_type,
            input int             ext_lut_guard_bits
        );
        return hsf4_calc_lut_data_width(
            mantissa_width,
            hsf4es_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4es_lut_data_width

    // Goldschmidt iteration count
    function automatic int hsf4es_gs_iters(input int mantissa_width);
        return (mantissa_width <= 11) ? 0 : 1;
    endfunction : hsf4es_gs_iters

    // Reciprocal seed LUT tier index
    function automatic int hsf4es_gs_seed_tier_id(input int mantissa_width);
        if (mantissa_width <= 4) begin
            return 0;
        end
        else if (mantissa_width <= 7) begin
            return 1;
        end
        else begin
            return 2;
        end
    endfunction : hsf4es_gs_seed_tier_id

    // Reciprocal seed LUT depth exponent
    function automatic int hsf4es_gs_seed_depth_exp2(input int mantissa_width);
        if (mantissa_width <= 4) begin
            return 6;
        end
        else if (mantissa_width <= 7) begin
            return 5;
        end
        else begin
            return 6;
        end
    endfunction : hsf4es_gs_seed_depth_exp2

    // Fractional width of reciprocal seed
    function automatic int hsf4es_gs_seed_frac_width(input int mantissa_width);
        if (mantissa_width <= 4) begin
            return 7;
        end
        else if (mantissa_width <= 7) begin
            return 11;
        end
        else begin
            return 15;
        end
    endfunction : hsf4es_gs_seed_frac_width

    // Total width of reciprocal seed
    function automatic int hsf4es_gs_rcp_seed_width(input int mantissa_width);
        return 1 + hsf4es_gs_seed_frac_width(mantissa_width);
    endfunction : hsf4es_gs_rcp_seed_width

    // Signed residual eps width
    function automatic int hsf4es_gs_eps_width(
            input int mantissa_width,
            input int lut_guard_bits
        );
        int frac_w;
        int seed_frac_w;
        int eps_w;
        frac_w      = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        seed_frac_w = hsf4es_gs_seed_frac_width(mantissa_width);
        eps_w       = frac_w - seed_frac_w + 3;
        return (eps_w > HSF4ES_GS_MIN_EPS_W) ? eps_w : HSF4ES_GS_MIN_EPS_W;
    endfunction : hsf4es_gs_eps_width

    // Signed Goldschmidt correction term width
    function automatic int hsf4es_gs_corr_term_width(
            input int mantissa_width,
            input int lut_guard_bits
        );
        if (hsf4es_gs_iters(mantissa_width) > 0) begin
            return hsf4es_gs_eps_width(mantissa_width, lut_guard_bits) + 3;
        end
        else begin
            return 1;
        end
    endfunction : hsf4es_gs_corr_term_width

    function automatic int hsf4es_clog2(input int val);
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
    endfunction : hsf4es_clog2

    // Signed unbiased input operand exponent width
    function automatic int hsf4es_x_exp_width(
            input int    exponent_width,
            input int    mantissa_width,
            input bool_e en_daz_mode
        );
        int min_mag;
        int neg_w;
        int min_w;
        min_w = (exponent_width >= 2) ? exponent_width : 2;
        if (en_daz_mode == BOOL_TRUE) begin
            return min_w;
        end
        else if (exponent_width > hsf4es_clog2(mantissa_width)) begin
            return exponent_width + 1;
        end
        else begin
            min_mag = (1 << (exponent_width - 1)) + mantissa_width - 2;
            neg_w   = (min_mag > 0) ? (hsf4es_clog2(min_mag) + 1) : 2;
            return (neg_w > min_w) ? neg_w : min_w;
        end
    endfunction : hsf4es_x_exp_width

    // Integer magnitude width covering non-saturating exp(x) exponents
    function automatic int hsf4es_int_mag_width(
            input int exponent_width,
            input int mantissa_width
        );
        if (exponent_width > hsf4es_clog2(mantissa_width + 1)) begin
            return exponent_width;
        end
        else begin
            return hsf4es_clog2((1 << (exponent_width - 1)) + mantissa_width + 1);
        end
    endfunction : hsf4es_int_mag_width

    // Scaled integer width (extra bit for Q2 carry of mant_raw * log2(e))
    function automatic int hsf4es_z_int_width(
            input int exponent_width,
            input int mantissa_width
        );
        return hsf4es_int_mag_width(exponent_width, mantissa_width) + 1;
    endfunction : hsf4es_z_int_width

    // Retained scaled-product width for range reduction
    function automatic int hsf4es_z_keep_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4es_z_int_width(exponent_width, mantissa_width)
        + hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
    endfunction : hsf4es_z_keep_width

    // Fractional bit width of the log2(e) constant used for scaling
    function automatic int hsf4es_log2e_frac_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        keep_frac = hsf4es_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
            + HSF4ES_SCALE_MUL_GUARD - 2;
        return (keep_frac < (HSF4ES_HIGH_PREC_BITS - 1)) ?
        keep_frac : (HSF4ES_HIGH_PREC_BITS - 1);
    endfunction : hsf4es_log2e_frac_width

    // Bit widths of the high / mid / low slices of log2(e)
    function automatic int hsf4es_log2e_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        log2e_total_w = 1 + hsf4es_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        return (log2e_total_w + 2) / 3;
    endfunction : hsf4es_log2e_hi_width

    function automatic int hsf4es_log2e_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        log2e_total_w = 1 + hsf4es_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        return (log2e_total_w - hi_w + 1) / 2;
    endfunction : hsf4es_log2e_mid_width

    function automatic int hsf4es_log2e_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        int mid_w;
        log2e_total_w = 1 + hsf4es_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        mid_w         = (log2e_total_w - hi_w + 1) / 2;
        return log2e_total_w - hi_w - mid_w;
    endfunction : hsf4es_log2e_lo_width

    // High-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4es_scale_pp_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4es_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
        + HSF4ES_SCALE_MUL_GUARD;
    endfunction : hsf4es_scale_pp_hi_width

    // Mid-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4es_scale_pp_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int mid_w;
        int lo_w;
        keep_frac    = hsf4es_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4es_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        mid_w        = hsf4es_log2e_mid_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4es_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return mid_w + lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4es_scale_pp_mid_width

    // Low-slice partial product width for 3-slice mant_raw * log2(e)
    function automatic int hsf4es_scale_pp_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int lo_w;
        keep_frac    = hsf4es_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4es_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4es_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4es_scale_pp_lo_width

    // Right-shift amount width for range reduction
    function automatic int hsf4es_exp_sft_amt_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int sft_data_w;
        sft_data_w = hsf4es_z_keep_width(exponent_width, mantissa_width, lut_guard_bits);
        return hsf4es_clog2(sft_data_w + 1);
    endfunction : hsf4es_exp_sft_amt_width

    // Rounded Q1.frac_w log2(e) constant
    function automatic hsf4es_log2e_hp_t hsf4es_log2e_q1_const(input int frac_w);
        int               shift;
        hsf4es_log2e_hp_t half;
        hsf4es_log2e_hp_t mask;
        hsf4es_log2e_hp_t rem;
        hsf4es_log2e_hp_t quot;
        shift = (HSF4ES_HIGH_PREC_BITS - 1) - frac_w;
        if (shift <= 0) begin
            return HSF4ES_LOG2E_Q1_HP;
        end
        half  = hsf4es_log2e_hp_t'(1) << (shift - 1);
        mask  = (hsf4es_log2e_hp_t'(1) << shift) - hsf4es_log2e_hp_t'(1);
        rem   = HSF4ES_LOG2E_Q1_HP & mask;
        quot  = HSF4ES_LOG2E_Q1_HP >> shift;
        if ((rem > half) || ((rem == half) && quot[0])) begin
            return quot + hsf4es_log2e_hp_t'(1);
        end
        else begin
            return quot;
        end
    endfunction : hsf4es_log2e_q1_const

endpackage : hsf4es_typedef_pkg
