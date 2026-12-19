//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_typedef_pkg.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.3
// VERSION DESCRIPTION: Add pacc_s1_flags_s for split PACC S1/S2
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition
// 0.2        O. Tsusaki    2026/12/19    Split pure LUT geometry helpers
//                                        from tier resolvers
// 0.3        O. Tsusaki    2026/12/19    Add pacc_s1_flags_s for PACC S1/S2
//-------------------------------------------------------------------------
// PURPOSE: Type definitions, constants, and LUT geometry helper functions
//          for HSF4 pipelined floating-point special function units.
//
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Type definitions and LUT geometry helpers for HSF4-family FPSFU cores
package hsf4_typedef_pkg;
    import hs_ifr_misc_typedefs_pkg::*;

    // Supported parameter bounds and defaults
    localparam int          HSF4_MIN_MANTISSA_WIDTH = 1;
    localparam int          HSF4_MAX_MANTISSA_WIDTH = 23;
    localparam int          HSF4_DEFAULT_GUARD_BITS = 4;
    localparam int          HSF4_MIN_GUARD_BITS     = 4;
    localparam int          HSF4_MIN_DEPTH_EXP2     = 1;
    localparam int          HSF4_MAX_DEPTH_EXP2     = 12;

    // IEEE 754 rounding modes (shared across HSF1..4)
    typedef enum
    {
        FP_ROUND_MODE_TIES_TO_EVEN,
        FP_ROUND_MODE_TOWARD_ZERO,
        FP_ROUND_MODE_TOWARD_POSITIVE,
        FP_ROUND_MODE_TOWARD_NEGATIVE
    } fp_round_mode_e;

    // Dynamic per-transaction SFU operation code
    typedef enum logic [1:0]
    {
        SFU_OP_EXP2  = 2'b00,
        SFU_OP_SQRT  = 2'b01,
        SFU_OP_RCP   = 2'b10,
        SFU_OP_RSQRT = 2'b11
    } sfu_op_e;

    // Normalized LUT curve selector (prefix-packed ROM regions)
    typedef enum logic [2:0]
    {
        SFU_CURVE_RCP        = 3'd0, // 2'b00 (2 ^ k):                       g(u) = 2 / (1 + u)
        SFU_CURVE_RSQRT_EVEN = 3'd1, // 3'b010 [0, 0.5) / 4'b1000 [0.5, 1):  g(u) = 2 / sqrt(1 + u)
        SFU_CURVE_RSQRT_ODD  = 3'd2, // 3'b011 [0, 0.5) / 4'b1001 [0.5, 1):  g(u) = sqrt(2) / sqrt(1 + u)
        SFU_CURVE_EXP2       = 3'd3, // 3'b101 (2 ^ (k - 1)):                g(u) = 2 ^ u
        SFU_CURVE_SQRT_EVEN  = 3'd4, // 3'b110 (2 ^ (k - 1)):                g(u) = sqrt(1 + u)
        SFU_CURVE_SQRT_ODD   = 3'd5  // 3'b111 (2 ^ (k - 1)):                g(u) = sqrt(2 * (1 + u))
    } sfu_curve_e;

    // Polynomial approximation mode for LUT configuration
    typedef enum
    {
        LUT_POLY_AUTO      = 0,
        LUT_POLY_LINEAR    = 1,
        LUT_POLY_QUADRATIC = 2
    } lut_poly_type_e;

    typedef struct packed
    {
        logic guard;
        logic round;
        logic sticky;
    } grs_s;

    typedef struct packed
    {
        logic result_sign;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic pass_div_zero;
        logic exact_pow2;
        logic tiny_pos_sticky;
        logic fast_ovfl;
        logic fast_udfl;
    } preproc_flags_s;

    typedef struct packed
    {
        logic result_sign;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic pass_div_zero;
        logic exact_pow2;
        logic tiny_pos_sticky;
        logic fast_ovfl;
        logic fast_udfl;
    } lut_flags_s;

    typedef struct packed
    {
        logic result_sign;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic pass_div_zero;
        logic exact_pow2;
        logic tiny_pos_sticky;
        logic fast_ovfl;
        logic fast_udfl;
    } pmul_flags_s;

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
    } pacc_s1_flags_s;

    typedef struct packed
    {
        logic result_sign;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic pass_div_zero;
        logic finite_ovfl;
        logic finite_udfl;
    } pacc_flags_s;

    typedef struct packed
    {
        logic is_nan;
        logic is_inf;
        logic is_div_zero;
    } exception_flags_s;

    // -------------------------------------------------------------------------
    // Variant LUT & polynomial geometry helpers (mirrored in gen_lut.py)
    // -------------------------------------------------------------------------

    // Select built-in tier ID (0: M <= 7, 1: M <= 11, 2: M <= 23)
    function automatic int hsf4_builtin_tier_id(input int mantissa_width);
        if (mantissa_width <= 7) begin
            return 0;
        end
        else if (mantissa_width <= 11) begin
            return 1;
        end
        else begin
            return 2;
        end
    endfunction : hsf4_builtin_tier_id

    // Return maximum MANTISSA_WIDTH covered by the selected built-in tier
    function automatic int hsf4_builtin_tier_max_m(input int mantissa_width);
        if (mantissa_width <= 7) begin
            return 7;
        end
        else if (mantissa_width <= 11) begin
            return 11;
        end
        else begin
            return 23;
        end
    endfunction : hsf4_builtin_tier_max_m

    // Resolve effective polynomial degree (LUT_POLY_LINEAR or LUT_POLY_QUADRATIC)
    function automatic lut_poly_type_e hsf4_resolve_lut_poly_type(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input lut_poly_type_e ext_lut_poly_type
    );
        if ((en_ext_lut_rom == BOOL_TRUE) && (ext_lut_poly_type != LUT_POLY_AUTO)) begin
            return ext_lut_poly_type;
        end
        else if (mantissa_width <= 11) begin
            return LUT_POLY_LINEAR;
        end
        else begin
            return LUT_POLY_QUADRATIC;
        end
    endfunction : hsf4_resolve_lut_poly_type

    // Resolve effective internal fractional guard bits G
    function automatic int hsf4_resolve_lut_guard_bits(
        input bool_e en_ext_lut_rom,
        input int    ext_lut_guard_bits
    );
        if ((en_ext_lut_rom == BOOL_TRUE) && (ext_lut_guard_bits > 0)) begin
            return ext_lut_guard_bits;
        end
        else begin
            return HSF4_DEFAULT_GUARD_BITS;
        end
    endfunction : hsf4_resolve_lut_guard_bits

    // Effective internal fractional width W_F = M + G
    function automatic int hsf4_calc_lut_frac_width(
        input int mantissa_width,
        input int lut_guard_bits
    );
        return mantissa_width + lut_guard_bits;
    endfunction : hsf4_calc_lut_frac_width

    // Residual delta width (capped at 18 bits when G == 4)
    function automatic int hsf4_calc_lut_delta_width(
        input int mantissa_width,
        input int lut_depth_exp2,
        input int lut_guard_bits
    );
        int wf;
        int rem;
        wf  = mantissa_width + lut_guard_bits;
        rem = wf - lut_depth_exp2;
        if ((lut_guard_bits == HSF4_DEFAULT_GUARD_BITS) && (rem > 18)) begin
            return 18;
        end
        else begin
            return ((rem - 1) > 2) ? (rem - 1) : 2;
        end
    endfunction : hsf4_calc_lut_delta_width

    // Truncated squarer input width (0 when LINEAR)
    function automatic int hsf4_calc_lut_sq_in_width(
        input int             mantissa_width,
        input int             lut_depth_exp2,
        input lut_poly_type_e lut_poly_type,
        input int             lut_guard_bits
    );
        int wf;
        int delta_w;
        int req_w;
        if (lut_poly_type != LUT_POLY_QUADRATIC) begin
            return 0;
        end
        wf      = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        delta_w = hsf4_calc_lut_delta_width(mantissa_width, lut_depth_exp2, lut_guard_bits);
        req_w   = ((wf - 2 * lut_depth_exp2 + 1) > 4) ? (wf - 2 * lut_depth_exp2 + 1) : 4;
        return (delta_w < req_w) ? delta_w : req_w;
    endfunction : hsf4_calc_lut_sq_in_width

    // Truncated squarer output width (0 when LINEAR)
    function automatic int hsf4_calc_lut_sq_out_width(
        input int             mantissa_width,
        input int             lut_depth_exp2,
        input lut_poly_type_e lut_poly_type,
        input int             lut_guard_bits
    );
        int wf;
        if (lut_poly_type != LUT_POLY_QUADRATIC) begin
            return 0;
        end
        wf = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        return ((wf - 2 * lut_depth_exp2) > 4) ? (wf - 2 * lut_depth_exp2) : 4;
    endfunction : hsf4_calc_lut_sq_out_width

    // c0 width (unsigned Q0.W_F with implicit leading 1.xxx)
    function automatic int hsf4_calc_lut_c0_width(
        input int mantissa_width,
        input int lut_guard_bits
    );
        return hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
    endfunction : hsf4_calc_lut_c0_width

    // c1 fractional width F1 = max(W_F - k - 1, 1)
    function automatic int hsf4_calc_lut_c1_frac_width(
        input int mantissa_width,
        input int lut_depth_exp2,
        input int lut_guard_bits
    );
        int wf;
        int f1;
        wf = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        f1 = wf - lut_depth_exp2 - 1;
        return (f1 > 1) ? f1 : 1;
    endfunction : hsf4_calc_lut_c1_frac_width

    // c1 total width (signed Q3.F1 in [-4, 4))
    function automatic int hsf4_calc_lut_c1_width(
        input int mantissa_width,
        input int lut_depth_exp2,
        input int lut_guard_bits
    );
        return hsf4_calc_lut_c1_frac_width(mantissa_width, lut_depth_exp2, lut_guard_bits) + 3;
    endfunction : hsf4_calc_lut_c1_width

    // c2 fractional width F2 = max(W_F - 2 * k - 2, 1) (0 when LINEAR)
    function automatic int hsf4_calc_lut_c2_frac_width(
        input int             mantissa_width,
        input int             lut_depth_exp2,
        input lut_poly_type_e lut_poly_type,
        input int             lut_guard_bits
    );
        int wf;
        int f2;
        if (lut_poly_type != LUT_POLY_QUADRATIC) begin
            return 0;
        end
        wf = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        f2 = wf - 2 * lut_depth_exp2 - 2;
        return (f2 > 1) ? f2 : 1;
    endfunction : hsf4_calc_lut_c2_frac_width

    // c2 total width (signed Q3.F2 in [-4, 4); 0 when LINEAR)
    function automatic int hsf4_calc_lut_c2_width(
        input int             mantissa_width,
        input int             lut_depth_exp2,
        input lut_poly_type_e lut_poly_type,
        input int             lut_guard_bits
    );
        if (lut_poly_type != LUT_POLY_QUADRATIC) begin
            return 0;
        end
        return hsf4_calc_lut_c2_frac_width(
            mantissa_width, lut_depth_exp2, lut_poly_type, lut_guard_bits
        ) + 3;
    endfunction : hsf4_calc_lut_c2_width

    // Packed LUT ROM data width = C0_W + C1_W (+ C2_W when QUADRATIC)
    function automatic int hsf4_calc_lut_data_width(
        input int             mantissa_width,
        input int             lut_depth_exp2,
        input lut_poly_type_e lut_poly_type,
        input int             lut_guard_bits
    );
        return hsf4_calc_lut_c0_width(mantissa_width, lut_guard_bits)
            + hsf4_calc_lut_c1_width(mantissa_width, lut_depth_exp2, lut_guard_bits)
            + hsf4_calc_lut_c2_width(
                mantissa_width, lut_depth_exp2, lut_poly_type, lut_guard_bits
            );
    endfunction : hsf4_calc_lut_data_width

    // -------------------------------------------------------------------------
    // HSF4 steep-tier resolvers (k = 4 / 6 / 7, addr = 2 + k)
    // -------------------------------------------------------------------------

    function automatic int hsf4_resolve_lut_depth_exp2(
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
    endfunction : hsf4_resolve_lut_depth_exp2

    function automatic int hsf4_lut_frac_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_guard_bits
    );
        return hsf4_calc_lut_frac_width(
            mantissa_width, hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_frac_width

    function automatic int hsf4_lut_addr_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2
    );
        int k;
        k = hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2);
        return 2 + k;
    endfunction : hsf4_lut_addr_width

    function automatic int hsf4_lut_delta_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2,
        input int    ext_lut_guard_bits
    );
        return hsf4_calc_lut_delta_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_delta_width

    function automatic int hsf4_lut_sq_in_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_sq_in_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_sq_in_width

    function automatic int hsf4_lut_sq_out_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_sq_out_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_sq_out_width

    function automatic int hsf4_lut_c0_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_guard_bits
    );
        return hsf4_calc_lut_c0_width(
            mantissa_width, hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_c0_width

    function automatic int hsf4_lut_c1_frac_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2,
        input int    ext_lut_guard_bits
    );
        return hsf4_calc_lut_c1_frac_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_c1_frac_width

    function automatic int hsf4_lut_c1_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2,
        input int    ext_lut_guard_bits
    );
        return hsf4_calc_lut_c1_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_c1_width

    function automatic int hsf4_lut_c2_frac_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_c2_frac_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_c2_frac_width

    function automatic int hsf4_lut_c2_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_c2_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_c2_width

    function automatic int hsf4_lut_data_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_data_width(
            mantissa_width,
            hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4_lut_data_width

endpackage : hsf4_typedef_pkg
