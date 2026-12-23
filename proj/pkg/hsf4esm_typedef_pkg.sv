//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_typedef_pkg.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/23    First Edition
//-------------------------------------------------------------------------
// PURPOSE: Type definitions, widened log2(e) scaling geometry, and
//          operand-multiply helpers for HSF4ESM (c * exp(x) / c * SiLU(x)).
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Type definitions and helpers for HSF4ESM
package hsf4esm_typedef_pkg;
    import hs_ifr_misc_typedefs_pkg::*;
    import hsf4_typedef_pkg::*;
    import hsf4es_typedef_pkg::*;

    // Control flags from scaling to range reduction
    typedef struct packed
    {
        logic is_silu;
        logic x_sign;
        logic result_sign;
        logic fast_sat;
        logic result_pass;
        logic pass_nan;
        logic pass_inf;
        logic pass_zero;
        logic exp_zero_exact_one;
    } esm_scale_flags_s;

    // Fractional bit width of the primary multiplication mantissa (M + GRS)
    function automatic int hsf4esm_mul_frac_width(
            input int mantissa_width,
            input int lut_guard_bits
        );
        int wf;
        int target_w;
        wf       = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        target_w = mantissa_width + 3;
        return (wf > target_w) ? target_w : wf;
    endfunction : hsf4esm_mul_frac_width

    // Fractional bit width of the secondary multiplication mantissa (M + GR)
    function automatic int hsf4esm_denom_mul_frac_width(
            input int mantissa_width,
            input int lut_guard_bits
        );
        int wf;
        int seed_fw;
        int target_w;
        int min_w;
        wf       = hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
        seed_fw  = hsf4es_gs_seed_frac_width(mantissa_width);
        min_w    = wf - seed_fw;
        target_w = mantissa_width + 2;
        if (min_w > target_w) begin
            target_w = min_w;
        end
        return (wf > target_w) ? target_w : wf;
    endfunction : hsf4esm_denom_mul_frac_width

    // Low-slice width of operand C mantissa for split exp(x) multiplication
    function automatic int hsf4esm_c_lo_width(input int mantissa_width);
        int full_w;
        int seed_w;
        full_w = mantissa_width + 1;
        seed_w = hsf4es_gs_rcp_seed_width(mantissa_width);
        return (full_w > seed_w) ? (full_w - seed_w) : 0;
    endfunction : hsf4esm_c_lo_width

    // Signed unbiased exponent width for x * c product (or bypassed C)
    function automatic int hsf4esm_mul_exp_width(
            input int    exponent_width,
            input int    mantissa_width,
            input bool_e en_daz_mode
        );
        return hsf4es_x_exp_width(exponent_width, mantissa_width, en_daz_mode) + 1;
    endfunction : hsf4esm_mul_exp_width

    // Widened integer magnitude width covering (x, c) exponent cancellation
    function automatic int hsf4esm_int_mag_width(
            input int exponent_width,
            input int mantissa_width
        );
        if (exponent_width >= hsf4es_clog2(mantissa_width + 2)) begin
            return exponent_width + 1;
        end
        else begin
            return hsf4es_clog2((1 << exponent_width) + mantissa_width + 2);
        end
    endfunction : hsf4esm_int_mag_width

    // Scaled integer width including Q2 carry bit
    function automatic int hsf4esm_z_int_width(
            input int exponent_width,
            input int mantissa_width
        );
        return hsf4esm_int_mag_width(exponent_width, mantissa_width) + 1;
    endfunction : hsf4esm_z_int_width

    // Retained scaled-product width for range reduction
    function automatic int hsf4esm_z_keep_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4esm_z_int_width(exponent_width, mantissa_width)
        + hsf4_calc_lut_frac_width(mantissa_width, lut_guard_bits);
    endfunction : hsf4esm_z_keep_width

    // Fractional bit width of the log2(e) constant used for scaling
    function automatic int hsf4esm_log2e_frac_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        keep_frac = hsf4esm_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
            + HSF4ES_SCALE_MUL_GUARD - 2;
        return (keep_frac < (HSF4ES_HIGH_PREC_BITS - 1)) ?
        keep_frac : (HSF4ES_HIGH_PREC_BITS - 1);
    endfunction : hsf4esm_log2e_frac_width

    // Bit widths of the high / mid / low slices of log2(e)
    function automatic int hsf4esm_log2e_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        log2e_total_w = 1 + hsf4esm_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        return (log2e_total_w + 2) / 3;
    endfunction : hsf4esm_log2e_hi_width

    function automatic int hsf4esm_log2e_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        log2e_total_w = 1 + hsf4esm_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        return (log2e_total_w - hi_w + 1) / 2;
    endfunction : hsf4esm_log2e_mid_width

    function automatic int hsf4esm_log2e_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int log2e_total_w;
        int hi_w;
        int mid_w;
        log2e_total_w = 1 + hsf4esm_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        hi_w          = (log2e_total_w + 2) / 3;
        mid_w         = (log2e_total_w - hi_w + 1) / 2;
        return log2e_total_w - hi_w - mid_w;
    endfunction : hsf4esm_log2e_lo_width

    // High-slice partial product width for 3-slice mantissa * log2(e)
    function automatic int hsf4esm_scale_pp_hi_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        return hsf4esm_z_keep_width(exponent_width, mantissa_width, lut_guard_bits)
        + HSF4ES_SCALE_MUL_GUARD;
    endfunction : hsf4esm_scale_pp_hi_width

    // Mid-slice partial product width for 3-slice mantissa * log2(e)
    function automatic int hsf4esm_scale_pp_mid_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int mid_w;
        int lo_w;
        keep_frac    = hsf4esm_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4esm_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        mid_w        = hsf4esm_log2e_mid_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4esm_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return mid_w + lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4esm_scale_pp_mid_width

    // Low-slice partial product width for 3-slice mantissa * log2(e)
    function automatic int hsf4esm_scale_pp_lo_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int keep_frac;
        int log2e_frac_w;
        int lo_w;
        keep_frac    = hsf4esm_scale_pp_hi_width(exponent_width, mantissa_width, lut_guard_bits) - 2;
        log2e_frac_w = hsf4esm_log2e_frac_width(exponent_width, mantissa_width, lut_guard_bits);
        lo_w         = hsf4esm_log2e_lo_width(exponent_width, mantissa_width, lut_guard_bits);
        return lo_w + 1 + (keep_frac - log2e_frac_w);
    endfunction : hsf4esm_scale_pp_lo_width

    // Right-shift amount width for range reduction
    function automatic int hsf4esm_exp_sft_amt_width(
            input int exponent_width,
            input int mantissa_width,
            input int lut_guard_bits
        );
        int sft_data_w;
        sft_data_w = hsf4esm_z_keep_width(exponent_width, mantissa_width, lut_guard_bits);
        return hsf4es_clog2(sft_data_w + 1);
    endfunction : hsf4esm_exp_sft_amt_width

endpackage : hsf4esm_typedef_pkg
