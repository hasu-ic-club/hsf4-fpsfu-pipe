//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_fpsfu_pipe_tb_wrap.sv
// AUTHOR:    Onodera Tsusaki
// EMAIL:     apertureelectronic@outlook.com
//-------------------------------------------------------------------------
// RELEASE VERSION: 0.1
// VERSION DESCRIPTION: First Edition
//-------------------------------------------------------------------------
// RELEASES:
// VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
// 0.1        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3)
//-------------------------------------------------------------------------
// PURPOSE: Cocotb testbench DUV wrapper for HSF4.
//          Converts int vlogparams and logic opcode to strong enum types
//          and exposes the optional external LUT ROM ports directly to
//          Cocotb for behavioral ROM modeling.
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE   DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32    Exponent bit width          8
// MANTISSA_WIDTH     1-23    Mantissa bit width          23
// FP_ROUND_MODE      0-3     IEEE 754 rounding mode      0 (RNE)
// EN_LAST_CTRL_PIPE  0-1     Enable last-stage READY     0
//                            control pipeline register
// EN_DAZ_FTZ_MODE    0-1     Enable DAZ/FTZ mode         0
// EN_EXT_LUT_ROM     0-1     Use external 1-cycle sync   0
//                            LUT ROM instead of built-in
// EXT_LUT_DEPTH_EXP2 0-12    External ROM depth exp2     0 (auto)
//                            (4 * 2 ^ N total, 0 = auto)
// EXT_LUT_POLY_TYPE  0-2     External polynomial type    0 (AUTO)
// EXT_LUT_GUARD_BITS >=4     External internal guard     4
//                            bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Cocotb testbench DUV wrapper for HSF4
module hsf4_fpsfu_pipe_tb_wrap
import hs_ifr_misc_typedefs_pkg::*;
import hsf4_typedef_pkg::*;
#(
    parameter int EXPONENT_WIDTH     = 8,
    parameter int MANTISSA_WIDTH     = 23,
    parameter int FP_ROUND_MODE      = 0,
    parameter int EN_LAST_CTRL_PIPE  = 0,
    parameter int EN_DAZ_FTZ_MODE    = 0,
    parameter int EN_EXT_LUT_ROM     = 0,
    parameter int EXT_LUT_DEPTH_EXP2 = 0,
    parameter int EXT_LUT_POLY_TYPE  = 0,
    parameter int EXT_LUT_GUARD_BITS = 4,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4_lut_addr_width(
        MANTISSA_WIDTH, bool_e'(EN_EXT_LUT_ROM), EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4_lut_data_width(
                  MANTISSA_WIDTH,
        bool_e'(EN_EXT_LUT_ROM),
                  EXT_LUT_DEPTH_EXP2,
        lut_poly_type_e'(EXT_LUT_POLY_TYPE),
                  EXT_LUT_GUARD_BITS
    )
)
(
    // Clock & reset
    input  logic                        clk,
    input  logic                        aresetn,

    // Operand and operator input (handshake)
    input  logic [OP_WIDTH - 1:0]       op_in,
    input  logic [1:0]                  opcode_in,
    input  logic                        op_valid,
    output logic                        op_ready,

    // Result output (handshake)
    output logic [OP_WIDTH - 1:0]       result_out,
    output logic                        result_valid,
    input  logic                        result_ready,

    // Exception output (sync with result)
    output logic                        exception_out,
    output logic                        nan_out,
    output logic                        inf_out,
    output logic                        div_zero_out,

    // External synchronous LUT ROM interface (modeled in Cocotb)
    output logic                        ext_lut_ce,
    output logic [LUT_ADDR_WIDTH - 1:0] ext_lut_addr,
    input  logic [LUT_DATA_WIDTH - 1:0] ext_lut_data,

    // Testbench inspection ports
    output logic [31:0]                 tb_exponent_width,
    output logic [31:0]                 tb_mantissa_width,
    output logic [31:0]                 tb_fp_round_mode,
    output logic [31:0]                 tb_en_last_ctrl_pipe,
    output logic [31:0]                 tb_en_daz_ftz_mode,
    output logic [31:0]                 tb_en_ext_lut_rom,
    output logic [31:0]                 tb_ext_lut_depth_exp2,
    output logic [31:0]                 tb_ext_lut_poly_type,
    output logic [31:0]                 tb_ext_lut_guard_bits
);

hsf4_fpsfu_pipe #(
    .EXPONENT_WIDTH    (EXPONENT_WIDTH                     ),
    .MANTISSA_WIDTH    (MANTISSA_WIDTH                     ),
    .FP_ROUND_MODE     (fp_round_mode_e'(FP_ROUND_MODE)    ),
    .EN_LAST_CTRL_PIPE (bool_e'(EN_LAST_CTRL_PIPE)         ),
    .EN_DAZ_FTZ_MODE   (bool_e'(EN_DAZ_FTZ_MODE)           ),
    .EN_EXT_LUT_ROM    (bool_e'(EN_EXT_LUT_ROM)            ),
    .EXT_LUT_DEPTH_EXP2(EXT_LUT_DEPTH_EXP2                 ),
    .EXT_LUT_POLY_TYPE (lut_poly_type_e'(EXT_LUT_POLY_TYPE)),
    .EXT_LUT_GUARD_BITS(EXT_LUT_GUARD_BITS                 )
)
duv
(
    .clk          (clk                 ),
    .aresetn      (aresetn             ),
    .op_in        (op_in               ),
    .opcode_in    (sfu_op_e'(opcode_in)),
    .op_valid     (op_valid            ),
    .op_ready     (op_ready            ),
    .result_out   (result_out          ),
    .result_valid (result_valid        ),
    .result_ready (result_ready        ),
    .exception_out(exception_out       ),
    .nan_out      (nan_out             ),
    .inf_out      (inf_out             ),
    .div_zero_out (div_zero_out        ),
    .ext_lut_ce   (ext_lut_ce          ),
    .ext_lut_addr (ext_lut_addr        ),
    .ext_lut_data (ext_lut_data        )
);

assign tb_exponent_width     = 32'(EXPONENT_WIDTH);
assign tb_mantissa_width     = 32'(MANTISSA_WIDTH);
assign tb_fp_round_mode      = 32'(FP_ROUND_MODE);
assign tb_en_last_ctrl_pipe  = 32'(EN_LAST_CTRL_PIPE);
assign tb_en_daz_ftz_mode    = 32'(EN_DAZ_FTZ_MODE);
assign tb_en_ext_lut_rom     = 32'(EN_EXT_LUT_ROM);
assign tb_ext_lut_depth_exp2 = 32'(EXT_LUT_DEPTH_EXP2);
assign tb_ext_lut_poly_type  = 32'(EXT_LUT_POLY_TYPE);
assign tb_ext_lut_guard_bits = 32'(EXT_LUT_GUARD_BITS);

endmodule : hsf4_fpsfu_pipe_tb_wrap
