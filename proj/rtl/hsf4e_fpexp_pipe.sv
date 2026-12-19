//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4e_fpexp_pipe.sv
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
// PURPOSE: Pipelined parameterized floating-point natural exponential unit (FPEXP)
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME     RANGE           DESCRIPTION                 DEFAULT VALUE
// EXPONENT_WIDTH     1-32            Exponent bit width          8
// MANTISSA_WIDTH     1-23            Mantissa bit width          23
// FP_ROUND_MODE      fp_round_mode_e IEEE 754 rounding mode      FP_ROUND_MODE_TIES_TO_EVEN
// EN_LAST_CTRL_PIPE  bool_e          Enable last-stage READY     BOOL_FALSE
//                                    control pipeline register
// EN_DAZ_FTZ_MODE    bool_e          Enable DAZ/FTZ mode         BOOL_FALSE
// EN_EXT_LUT_ROM     bool_e          Use external 1-cycle sync   BOOL_FALSE
//                                    LUT ROM instead of built-in
// EXT_LUT_DEPTH_EXP2 0-12            External ROM depth exp2     0 (auto)
//                                    (2 ^ N total, 0 = auto)
// EXT_LUT_POLY_TYPE  lut_poly_type_e External polynomial type    LUT_POLY_AUTO
// EXT_LUT_GUARD_BITS >=4             External internal guard     4
//                                    bits
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"
`include "hsf4_macros.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Pipelined parameterized floating-point natural exponential unit (FPEXP)
module hsf4e_fpexp_pipe
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4e_typedef_pkg::*;
#(
    parameter int             EXPONENT_WIDTH     = 8,
    parameter int             MANTISSA_WIDTH     = 23,
    parameter fp_round_mode_e FP_ROUND_MODE      = FP_ROUND_MODE_TIES_TO_EVEN,
    parameter bool_e          EN_LAST_CTRL_PIPE  = BOOL_FALSE,
    parameter bool_e          EN_DAZ_FTZ_MODE    = BOOL_FALSE,
    parameter bool_e          EN_EXT_LUT_ROM     = BOOL_FALSE,
    parameter int             EXT_LUT_DEPTH_EXP2 = 0,
    parameter lut_poly_type_e EXT_LUT_POLY_TYPE  = LUT_POLY_AUTO,
    parameter int             EXT_LUT_GUARD_BITS = HSF4_DEFAULT_GUARD_BITS,
    `LP_MODULE int OP_WIDTH       = 1 + EXPONENT_WIDTH + MANTISSA_WIDTH,
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4e_lut_addr_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4e_lut_data_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2,
                              EXT_LUT_POLY_TYPE,
                              EXT_LUT_GUARD_BITS
    )
)
(
    // Clock & reset
    input  logic                        clk,
    input  logic                        aresetn,

    // Operand input
    input  logic [OP_WIDTH - 1:0]       op_in,
    input  logic                        op_valid,
    output logic                        op_ready,

    // Result output
    output logic [OP_WIDTH - 1:0]       result_out,
    output logic                        result_valid,
    input  logic                        result_ready,

    // Exception output
    output logic                        exception_out,
    output logic                        nan_out,
    output logic                        inf_out,

    // External LUT ROM
    output logic                        ext_lut_ce,
    output logic [LUT_ADDR_WIDTH - 1:0] ext_lut_addr,
    input  logic [LUT_DATA_WIDTH - 1:0] ext_lut_data
);

// LUT and polynomial configuration
localparam int LUT_DEPTH_EXP2            = hsf4e_resolve_lut_depth_exp2(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2
);
localparam lut_poly_type_e LUT_POLY_TYPE = hsf4_resolve_lut_poly_type(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_POLY_TYPE
);
localparam int LUT_GUARD_BITS            = hsf4_resolve_lut_guard_bits(
    EN_EXT_LUT_ROM, EXT_LUT_GUARD_BITS
);

// Assertion of parameters
`GENERATE_START
if ((EXPONENT_WIDTH < 1) || (EXPONENT_WIDTH > 32)) begin : g_exp_oor
    initial $fatal(1, "EXPONENT_WIDTH must be in [1, 32], got %0d", EXPONENT_WIDTH);
end : g_exp_oor

if ((MANTISSA_WIDTH < HSF4_MIN_MANTISSA_WIDTH) ||
        (MANTISSA_WIDTH > HSF4_MAX_MANTISSA_WIDTH)) begin : g_mant_oor
    initial $fatal(
            1,
            "MANTISSA_WIDTH must be in [%0d, %0d], got %0d",
            HSF4_MIN_MANTISSA_WIDTH,
            HSF4_MAX_MANTISSA_WIDTH,
            MANTISSA_WIDTH
        );
end : g_mant_oor

if ((LUT_DEPTH_EXP2 < HSF4_MIN_DEPTH_EXP2) ||
        (LUT_DEPTH_EXP2 > HSF4_MAX_DEPTH_EXP2)) begin : g_lut_depth_oor
    initial $fatal(
            1,
            "LUT_DEPTH_EXP2 must be in [%0d, %0d], got %0d",
            HSF4_MIN_DEPTH_EXP2,
            HSF4_MAX_DEPTH_EXP2,
            LUT_DEPTH_EXP2
        );
end : g_lut_depth_oor

if (LUT_GUARD_BITS < HSF4_MIN_GUARD_BITS) begin : g_guard_oor
    initial $fatal(
            1,
            "LUT_GUARD_BITS must be >= %0d, got %0d",
            HSF4_MIN_GUARD_BITS,
            LUT_GUARD_BITS
        );
end : g_guard_oor

if ((LUT_POLY_TYPE != LUT_POLY_LINEAR) &&
        (LUT_POLY_TYPE != LUT_POLY_QUADRATIC)) begin : g_poly_invalid
    initial $fatal(1, "Resolved LUT_POLY_TYPE must be LINEAR or QUADRATIC");
end : g_poly_invalid
`GENERATE_END

// Pipeline depth constants
localparam int     NUM_STAGES            = 6;
localparam int     NUM_STAGE_EXCEPT_SKID = NUM_STAGES - 1;

// log2(e) scaling and range-reduction bus widths
localparam int SCALE_PP_HI_W             = hsf4e_scale_pp_hi_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int SCALE_PP_MID_W            = hsf4e_scale_pp_mid_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int SCALE_PP_LO_W             = hsf4e_scale_pp_lo_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int EXP_SFT_AMT_W             = hsf4e_exp_sft_amt_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);

// Datapath bit widths for piecewise polynomial evaluation
localparam int     POLY_FRAC_W           = hsf4_calc_lut_frac_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int POLY_DELTA_W              = hsf4_calc_lut_delta_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_DELTA_SQ_W           = hsf4_calc_lut_sq_out_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_POLY_TYPE, LUT_GUARD_BITS
);
localparam int POLY_C1_FRAC_W            = hsf4_calc_lut_c1_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_COEFF_C1_W           = hsf4_calc_lut_c1_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_COEFF_C2_W           = hsf4_calc_lut_c2_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_POLY_TYPE, LUT_GUARD_BITS
);

// Non-zero port widths for buses unused in LINEAR mode (tied to 0)
localparam int     POLY_DELTA_SQ_PORT_W  = (POLY_DELTA_SQ_W > 0) ? POLY_DELTA_SQ_W : 1;
localparam int     POLY_COEFF_C2_PORT_W  = (POLY_COEFF_C2_W > 0) ? POLY_COEFF_C2_W : 1;

// Polynomial term widths
localparam int     POLY_C0_ADJ_W         = POLY_FRAC_W + 2;
localparam int     POLY_P1_SHIFT         = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W;
localparam int     POLY_P1_RAW_W         = POLY_COEFF_C1_W + POLY_DELTA_W;
localparam int POLY_TERM_P1_W            = (POLY_P1_RAW_W > POLY_P1_SHIFT) ?
(POLY_P1_RAW_W - POLY_P1_SHIFT) : 1;
localparam int POLY_TERM_P2_W            = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
(max(POLY_FRAC_W - 2 * LUT_DEPTH_EXP2, 1) + 2) : 1;

// Signed unbiased output exponent width
localparam int     EXP_BASE_W            = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4));
localparam int     OUT_EXP_W             = EXP_BASE_W + 2;
localparam int     EXP_SUM_W             = OUT_EXP_W + 1;

// Post-processing subnormal shift bus width
localparam int     SFT_DATA_W            = MANTISSA_WIDTH + 4;
localparam int     SFT_AMT_W             = $clog2(SFT_DATA_W + 1);

// Scaling & polynomial data types
typedef logic        [SCALE_PP_HI_W - 1:0]        scale_pp_hi_t;
typedef logic        [SCALE_PP_MID_W - 1:0]       scale_pp_mid_t;
typedef logic        [SCALE_PP_LO_W - 1:0]        scale_pp_lo_t;
typedef logic        [EXP_SFT_AMT_W - 1:0]        exp_sft_amt_t;
typedef logic signed [POLY_DELTA_W - 1:0]         poly_delta_s_t;
typedef logic        [POLY_DELTA_SQ_PORT_W - 1:0] poly_delta_sq_t;
typedef logic        [POLY_C0_ADJ_W - 1:0]        poly_c0_adj_t;
typedef logic signed [POLY_COEFF_C1_W - 1:0]      poly_coeff_c1_t;
typedef logic signed [POLY_COEFF_C2_PORT_W - 1:0] poly_coeff_c2_t;
typedef logic signed [POLY_TERM_P1_W - 1:0]       poly_term_p1_t;
typedef logic signed [POLY_TERM_P2_W - 1:0]       poly_term_p2_t;

// Floating point data types
typedef logic        [POLY_FRAC_W - 1:0]          norm_frac_t;
typedef logic signed [OUT_EXP_W - 1:0]            out_exp_t;
typedef logic signed [EXP_SUM_W - 1:0]            exp_sum_t;
typedef logic        [SFT_DATA_W - 1:0]           sft_data_t;
typedef logic        [SFT_AMT_W - 1:0]            sft_amt_t;
typedef logic        [EXPONENT_WIDTH - 1:0]       post_exp_t;

// LUT
typedef logic        [LUT_ADDR_WIDTH - 1:0]       lut_addr_t;
typedef logic        [LUT_DATA_WIDTH - 1:0]       lut_data_t;

// Packed structures for inter-stage data paths
typedef struct packed
{
    scale_pp_hi_t     scale_pp_hi;
    scale_pp_mid_t    scale_pp_mid;
    scale_pp_lo_t     scale_pp_lo;
    exp_sft_amt_t     rshift_amt;
    exp_scale_flags_s flags;
} exp_scale_rr_dp_s;

typedef struct packed
{
    poly_delta_s_t  poly_delta_s;
    logic           poly_delta_lsb;
    out_exp_t       exp_out;
    preproc_flags_s flags;
} preproc_lut_dp_s;

typedef struct packed
{
    poly_c0_adj_t   poly_c0_adj;
    poly_coeff_c1_t poly_coeff_c1;
    poly_coeff_c2_t poly_coeff_c2;
    poly_delta_s_t  poly_delta_s;
    poly_delta_sq_t poly_delta_sq;
    out_exp_t       exp_out;
    lut_flags_s     flags;
} lut_pmul_dp_s;

typedef struct packed
{
    poly_c0_adj_t   poly_c0_adj;
    poly_term_p1_t  poly_term_p1;
    poly_term_p2_t  poly_term_p2;
    out_exp_t       exp_out;
    pmul_flags_s    flags;
} pmul_pacc_dp_s;

typedef struct packed
{
    norm_frac_t     norm_frac;
    exp_sum_t       exp_adj;
    pacc_s1_flags_s flags;
} pacc_s1_s2_dp_s;

typedef struct packed
{
    sft_data_t   sft_data;
    sft_amt_t    rsft_amount;
    post_exp_t   exp_post;
    pacc_flags_s flags;
} pacc_postproc_dp_s;

typedef struct packed
{
    logic [OP_WIDTH - 1:0] result;
    exception_flags_s      exception_flags;
} postproc_out_dp_s;

// For linter
logic              _unused_div_zero;

// Pipeline global enable & output skid handshake
logic              pipe_en;
logic              out_skid_valid;
logic              out_skid_ready;

// LUT ROM address and synchronous output data
lut_addr_t         preproc_lut_addr;
lut_data_t         lut_rom_data;

// Inter-stage data path signals
exp_scale_rr_dp_s  scale_out;
exp_scale_rr_dp_s  rr_in;

preproc_lut_dp_s   preproc_out;
preproc_lut_dp_s   lut_in;

lut_pmul_dp_s      lut_out;
lut_pmul_dp_s      pmul_in;

pmul_pacc_dp_s     pmul_out;
pmul_pacc_dp_s     pacc_in;

pacc_s1_s2_dp_s    pacc_s1_out;
pacc_s1_s2_dp_s    pacc_s2_in;

pacc_postproc_dp_s pacc_out;
pacc_postproc_dp_s postproc_in;

postproc_out_dp_s  postproc_out;
postproc_out_dp_s  output_dp;

// Centralized valid shift register and global pipeline enable
hs_dpath_sfr_ce #(
    .RESET_VALUE(1'b0                 ),
    .LATENCY    (NUM_STAGE_EXCEPT_SKID),
    .DATA_TYPE  (logic                )
)
in_valid_sfr_inst (
    .clk    (clk           ),
    .aresetn(aresetn       ),
    .ce     (pipe_en       ),
    .din    (op_valid      ),
    .dout   (out_skid_valid)
);

assign pipe_en                           = out_skid_ready || !out_skid_valid;
assign op_ready                          = pipe_en;

// Stage I: Special classification and log2(e) constant multiplication
hsf4e_exp_scale #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
exp_scale_inst (
    .op_in           (op_in                 ),
    .scale_pp_hi_out (scale_out.scale_pp_hi ),
    .scale_pp_mid_out(scale_out.scale_pp_mid),
    .scale_pp_lo_out (scale_out.scale_pp_lo ),
    .rshift_amt_out  (scale_out.rshift_amt  ),
    .flags_out       (scale_out.flags       )
);

// Pipeline register between exp_scale and exp_rr
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(exp_scale_rr_dp_s)
)
exp_scale_rr_pipe_inst (
    .clk (clk      ),
    .ce  (pipe_en  ),
    .din (scale_out),
    .dout(rr_in    )
);

// Stage II: Range reduction and LUT address generation
hsf4e_exp_rr #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
exp_rr_inst (
    .scale_pp_hi_in    (rr_in.scale_pp_hi         ),
    .scale_pp_mid_in   (rr_in.scale_pp_mid        ),
    .scale_pp_lo_in    (rr_in.scale_pp_lo         ),
    .rshift_amt_in     (rr_in.rshift_amt          ),
    .flags_in          (rr_in.flags               ),
    .lut_addr_out      (preproc_lut_addr          ),
    .poly_delta_s_out  (preproc_out.poly_delta_s  ),
    .poly_delta_lsb_out(preproc_out.poly_delta_lsb),
    .exp_out           (preproc_out.exp_out       ),
    .flags_out         (preproc_out.flags         )
);

// Pipeline register between exp_rr and lut
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(preproc_lut_dp_s)
)
preproc_lut_pipe_inst (
    .clk (clk        ),
    .ce  (pipe_en    ),
    .din (preproc_out),
    .dout(lut_in     )
);

// Built-in or external 1-cycle synchronous LUT ROM
`GENERATE_START
if (EN_EXT_LUT_ROM == BOOL_FALSE) begin : g_builtin_lut_rom
    // For linter
    logic _unused_ext_lut_data;

    assign ext_lut_ce           = 1'b0;
    assign ext_lut_addr         = '0;

    hsf4e_lut_rom #(
        .MANTISSA_WIDTH(MANTISSA_WIDTH)
    )
    lut_rom_inst (
        .clk      (clk             ),
        .ce       (pipe_en         ),
        .addr_in  (preproc_lut_addr),
        .rdata_out(lut_rom_data    )
    );

    // For linter
    assign _unused_ext_lut_data = &{1'b0, ext_lut_data};
end : g_builtin_lut_rom
else begin : g_ext_lut_rom
    assign ext_lut_ce           = pipe_en;
    assign ext_lut_addr         = preproc_lut_addr;
    assign lut_rom_data         = ext_lut_data;
end : g_ext_lut_rom
`GENERATE_END

// Stage III: LUT coefficient unpack and parallel truncated squarer
hsf4_lut #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_POLY_TYPE (LUT_POLY_TYPE ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
lut_inst (
    .lut_data_in       (lut_rom_data         ),
    .poly_delta_s_in   (lut_in.poly_delta_s  ),
    .poly_delta_lsb_in (lut_in.poly_delta_lsb),
    .exp_in            (lut_in.exp_out       ),
    .flags_in          (lut_in.flags         ),
    .poly_c0_adj_out   (lut_out.poly_c0_adj  ),
    .poly_coeff_c1_out (lut_out.poly_coeff_c1),
    .poly_coeff_c2_out (lut_out.poly_coeff_c2),
    .poly_delta_s_out  (lut_out.poly_delta_s ),
    .poly_delta_sq_out (lut_out.poly_delta_sq),
    .exp_out           (lut_out.exp_out      ),
    .flags_out         (lut_out.flags        )
);

// Pipeline register between lut and pmul
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(lut_pmul_dp_s)
)
lut_pmul_pipe_inst (
    .clk (clk    ),
    .ce  (pipe_en),
    .din (lut_out),
    .dout(pmul_in)
);

// Stage IV: Polynomial multiplication
hsf4_pmul #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_POLY_TYPE (LUT_POLY_TYPE ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
pmul_inst (
    .poly_c0_adj_in   (pmul_in.poly_c0_adj  ),
    .poly_coeff_c1_in (pmul_in.poly_coeff_c1),
    .poly_coeff_c2_in (pmul_in.poly_coeff_c2),
    .poly_delta_s_in  (pmul_in.poly_delta_s ),
    .poly_delta_sq_in (pmul_in.poly_delta_sq),
    .exp_in           (pmul_in.exp_out      ),
    .flags_in         (pmul_in.flags        ),
    .poly_c0_adj_out  (pmul_out.poly_c0_adj ),
    .poly_term_p1_out (pmul_out.poly_term_p1),
    .poly_term_p2_out (pmul_out.poly_term_p2),
    .exp_out          (pmul_out.exp_out     ),
    .flags_out        (pmul_out.flags       )
);

// Pipeline register between pmul and pacc
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(pmul_pacc_dp_s)
)
pmul_pacc_pipe_inst (
    .clk (clk     ),
    .ce  (pipe_en ),
    .din (pmul_out),
    .dout(pacc_in )
);

// Stage V: Polynomial accumulation and normalization
hsf4_pacc #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_FTZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2 ),
    .LUT_POLY_TYPE (LUT_POLY_TYPE  ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
pacc_inst (
    .poly_c0_adj_in  (pacc_in.poly_c0_adj  ),
    .poly_term_p1_in (pacc_in.poly_term_p1 ),
    .poly_term_p2_in (pacc_in.poly_term_p2 ),
    .exp_in          (pacc_in.exp_out      ),
    .flags_in        (pacc_in.flags        ),

    .s1_norm_frac_out(pacc_s1_out.norm_frac),
    .s1_exp_adj_out  (pacc_s1_out.exp_adj  ),
    .s1_flags_out    (pacc_s1_out.flags    ),

    .s2_norm_frac_in (pacc_s2_in.norm_frac ),
    .s2_exp_adj_in   (pacc_s2_in.exp_adj   ),
    .s2_flags_in     (pacc_s2_in.flags     ),

    .sft_data_out    (pacc_out.sft_data    ),
    .rsft_amount_out (pacc_out.rsft_amount ),
    .exp_post_out    (pacc_out.exp_post    ),
    .flags_out       (pacc_out.flags       )
);

// Intra-stage connection between PACC S1 and S2
// TODO: We can insert register slice here for parameterized pipeline depth
assign pacc_s2_in                        = pacc_s1_out;

// Pipeline register between pacc and postproc
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(pacc_postproc_dp_s)
)
pacc_postproc_pipe_inst (
    .clk (clk        ),
    .ce  (pipe_en    ),
    .din (pacc_out   ),
    .dout(postproc_in)
);

// Stage VI: Subnormal shift, rounding, and packing
hsf4_postproc #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .FP_ROUND_MODE (FP_ROUND_MODE  ),
    .EN_FTZ_MODE   (EN_DAZ_FTZ_MODE)
)
postproc_inst (
    .sft_data_in   (postproc_in.sft_data        ),
    .rsft_amount_in(postproc_in.rsft_amount     ),
    .exp_post_in   (postproc_in.exp_post        ),
    .flags_in      (postproc_in.flags           ),
    .result_out    (postproc_out.result         ),
    .exception_out (postproc_out.exception_flags)
);

// Output skid buffer
hs_dpath_skid_buffer #(
    .FULL_THROUGHPUT(BOOL_TRUE               ),
    .CTRL_PIPE      (EN_LAST_CTRL_PIPE       ),
    .DATA_PIPE      (BOOL_TRUE               ),
    .STROBE_UNIT    ($bits(postproc_out_dp_s)),
    .DATA_TYPE      (postproc_out_dp_s       )
)
postproc_out_pipe_inst (
    .clk       (clk           ),
    .aresetn   (aresetn       ),
    .in_data   (postproc_out  ),
    .in_valid  (out_skid_valid),
    .in_last   ('0            ),
    .in_ready  (out_skid_ready),
    .in_strobe ('0            ),
    .out_data  (output_dp     ),
    .out_valid (result_valid  ),
    .out_last  (              ),
    .out_ready (result_ready  ),
    .out_strobe(              )
);

assign result_out                        = output_dp.result;
assign exception_out                     = output_dp.exception_flags.is_nan || output_dp.exception_flags.is_inf;
assign nan_out                           = output_dp.exception_flags.is_nan;
assign inf_out                           = output_dp.exception_flags.is_inf;

// For linter
assign _unused_div_zero                  = output_dp.exception_flags.is_div_zero;

endmodule : hsf4e_fpexp_pipe
