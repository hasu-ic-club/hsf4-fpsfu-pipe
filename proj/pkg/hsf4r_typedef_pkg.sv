//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4r_typedef_pkg.sv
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
// PURPOSE: Variant-specific typedefs and LUT geometry helpers for
//          HSF4R pipelined rcp/rsqrt unit.
//
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Type definitions and LUT helpers for HSF4R (rcp / rsqrt)
package hsf4r_typedef_pkg;
    import hs_ifr_misc_typedefs_pkg::*;
    import hsf4_typedef_pkg::*;

    // Dynamic per-transaction operation code for HSF4R
    typedef enum logic
    {
        SFU_RCP_OP_RCP   = 1'b0,
        SFU_RCP_OP_RSQRT = 1'b1
    } sfu_rcp_op_e;

    // Resolve effective LUT index width k (k = 4 / 6 / 7 for built-in tiers)
    function automatic int hsf4r_resolve_lut_depth_exp2(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2
    );
        return hsf4_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2);
    endfunction : hsf4r_resolve_lut_depth_exp2

    // Compact prefix-packed entry count: 2.5 * 2^k (k >= 2), or 5 (k == 1)
    function automatic int hsf4r_lut_entries(input int lut_depth_exp2);
        return (lut_depth_exp2 >= 2) ? (5 << (lut_depth_exp2 - 1)) : 5;
    endfunction : hsf4r_lut_entries

    // LUT address width = 2 + k (covers 2.5 * 2^k contiguous entries)
    function automatic int hsf4r_lut_addr_width(
        input int    mantissa_width,
        input bool_e en_ext_lut_rom,
        input int    ext_lut_depth_exp2
    );
        return 2 + hsf4r_resolve_lut_depth_exp2(
            mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2
        );
    endfunction : hsf4r_lut_addr_width

    // Packed LUT ROM data width
    function automatic int hsf4r_lut_data_width(
        input int             mantissa_width,
        input bool_e          en_ext_lut_rom,
        input int             ext_lut_depth_exp2,
        input lut_poly_type_e ext_lut_poly_type,
        input int             ext_lut_guard_bits
    );
        return hsf4_calc_lut_data_width(
            mantissa_width,
            hsf4r_resolve_lut_depth_exp2(mantissa_width, en_ext_lut_rom, ext_lut_depth_exp2),
            hsf4_resolve_lut_poly_type(mantissa_width, en_ext_lut_rom, ext_lut_poly_type),
            hsf4_resolve_lut_guard_bits(en_ext_lut_rom, ext_lut_guard_bits)
        );
    endfunction : hsf4r_lut_data_width

endpackage : hsf4r_typedef_pkg
