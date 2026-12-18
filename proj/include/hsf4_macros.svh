//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_macros.svh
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
// PURPOSE: Macros for HSF4 pipelined floating-point special function unit
//
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                 DEFAULT VALUE
// N/A
//-FHDR--------------------------------------------------------------------

`ifndef HSF4_MACROS_SVH
`define HSF4_MACROS_SVH

`define HSF4_MANTISSA_TYPEDEF(MANT_BW) typedef logic [MANT_BW - 1:0] fp_mant_t
`define HSF4_EXPONENT_TYPEDEF(EXP_BW) typedef logic [EXP_BW - 1:0] fp_exp_t

`define HSF4_EXT_MANT_TYPEDEF(MANT_BW) typedef logic [MANT_BW + 1 - 1:0] fp_ext_mant_t

`define HSF4_FP_TYPEDEF(EXP_BW, MANT_BW) typedef struct packed \
{ \
    logic sign; \
    logic [EXP_BW  - 1:0] exp; \
    logic [MANT_BW - 1:0] mantissa; \
} fp_s

`endif // HSF4_MACROS_SVH
