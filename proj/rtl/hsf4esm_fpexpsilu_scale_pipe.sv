//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4esm_fpexpsilu_scale_pipe.sv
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
// PURPOSE: Pipelined parameterized floating-point c * exp(x) / c * SiLU(x)
//          unit (FPEXPSILU_SCALE / HSF4ESM)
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
//                                    exp2 LUT ROM
// EXT_LUT_DEPTH_EXP2 0-12            External ROM depth exp2     0 (auto)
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

// Pipelined parameterized floating-point c * exp(x) / c * SiLU(x) unit (HSF4ESM)
module hsf4esm_fpexpsilu_scale_pipe
import hs_ifr_misc_typedefs_pkg::*;
import hs_math_basic_pkg::max;
import hsf4_typedef_pkg::*;
import hsf4es_typedef_pkg::*;
import hsf4esm_typedef_pkg::*;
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
    `LP_MODULE int LUT_ADDR_WIDTH = hsf4es_lut_addr_width(MANTISSA_WIDTH,
                              EN_EXT_LUT_ROM,
                              EXT_LUT_DEPTH_EXP2
    ),
    `LP_MODULE int LUT_DATA_WIDTH = hsf4es_lut_data_width(MANTISSA_WIDTH,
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

    // Operands and opcode input
    input  logic [OP_WIDTH - 1:0]       op_x_in,
    input  logic [OP_WIDTH - 1:0]       op_c_in,
    input  sfu_es_op_e                  opcode_in,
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

    // External exp2 LUT ROM
    output logic                        ext_lut_ce,
    output logic [LUT_ADDR_WIDTH - 1:0] ext_lut_addr,
    input  logic [LUT_DATA_WIDTH - 1:0] ext_lut_data
);

// LUT configuration
localparam int             LUT_DEPTH_EXP2        = hsf4es_resolve_lut_depth_exp2(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_DEPTH_EXP2
);
localparam lut_poly_type_e LUT_POLY_TYPE         = hsf4_resolve_lut_poly_type(
    MANTISSA_WIDTH, EN_EXT_LUT_ROM, EXT_LUT_POLY_TYPE
);
localparam int             LUT_GUARD_BITS        = hsf4_resolve_lut_guard_bits(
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
localparam int             NUM_STAGES                 = 10;
localparam int             NUM_STAGE_EXCEPT_SKID      = NUM_STAGES - 1;

// Widened log2(e) scaling and range-reduction bus widths
localparam int SCALE_PP_HI_W                     = hsf4esm_scale_pp_hi_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int SCALE_PP_MID_W                    = hsf4esm_scale_pp_mid_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int SCALE_PP_LO_W                     = hsf4esm_scale_pp_lo_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);
localparam int EXP_SFT_AMT_W                     = hsf4esm_exp_sft_amt_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, LUT_GUARD_BITS
);

// Parallel x * c operand-multiply bus widths
localparam int             XC_PROD_W                  = 2 * (MANTISSA_WIDTH + 1);
localparam int             MUL_FRAC_W                 = hsf4esm_mul_frac_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int             DENOM_MUL_FRAC_W           = hsf4esm_denom_mul_frac_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int             C_LO_W                     = hsf4esm_c_lo_width(MANTISSA_WIDTH);
localparam int             C_LO_PORT_W                = max(C_LO_W, 1);
localparam int MUL_EXP_W                         = hsf4esm_mul_exp_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, EN_DAZ_FTZ_MODE
);

// Datapath bit widths for shared exp2 polynomial evaluation
localparam int             POLY_FRAC_W                = hsf4_calc_lut_frac_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int POLY_DELTA_W                      = hsf4_calc_lut_delta_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_DELTA_SQ_W                   = hsf4_calc_lut_sq_out_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_POLY_TYPE, LUT_GUARD_BITS
);
localparam int POLY_C1_FRAC_W                    = hsf4_calc_lut_c1_frac_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_COEFF_C1_W                   = hsf4_calc_lut_c1_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_GUARD_BITS
);
localparam int POLY_COEFF_C2_W                   = hsf4_calc_lut_c2_width(
    MANTISSA_WIDTH, LUT_DEPTH_EXP2, LUT_POLY_TYPE, LUT_GUARD_BITS
);

// Port widths for LINEAR mode
localparam int             POLY_DELTA_SQ_PORT_W       = (POLY_DELTA_SQ_W > 0) ? POLY_DELTA_SQ_W : 1;
localparam int             POLY_COEFF_C2_PORT_W       = (POLY_COEFF_C2_W > 0) ? POLY_COEFF_C2_W : 1;

// Polynomial term widths
localparam int             POLY_C0_ADJ_W              = POLY_FRAC_W + 2;
localparam int             POLY_C0_EFF_W              = POLY_FRAC_W + 5;
localparam int             POLY_P1_SHIFT              = (POLY_C1_FRAC_W + LUT_DEPTH_EXP2 + POLY_DELTA_W) - POLY_FRAC_W;
localparam int             POLY_P1_RAW_W              = POLY_COEFF_C1_W + POLY_DELTA_W;
localparam int POLY_TERM_P1_W                    = (POLY_P1_RAW_W > POLY_P1_SHIFT) ?
(POLY_P1_RAW_W - POLY_P1_SHIFT) : 1;
localparam int POLY_TERM_P2_W                    = (LUT_POLY_TYPE == LUT_POLY_QUADRATIC) ?
(max(POLY_FRAC_W - 2 * LUT_DEPTH_EXP2, 1) + 2) : 1;

// Goldschmidt datapath widths
localparam int             GS_RCP_SEED_W              = hsf4es_gs_rcp_seed_width(MANTISSA_WIDTH);
localparam int             GS_NUM_W                   = POLY_FRAC_W + 2;
localparam int             GS_EPS_W                   = hsf4es_gs_eps_width(MANTISSA_WIDTH, LUT_GUARD_BITS);
localparam int             GS_CORR_TERM_W             = hsf4es_gs_corr_term_width(MANTISSA_WIDTH, LUT_GUARD_BITS);

// Signed unbiased exponent widths
localparam int             EXP_BASE_W                 = max(EXPONENT_WIDTH, $clog2(MANTISSA_WIDTH + 4));
localparam int             OUT_EXP_W                  = EXP_BASE_W + 2;
localparam int             EXP_SUM_W                  = OUT_EXP_W + 1;
localparam int             X_EXP_W               = hsf4es_x_exp_width(
    EXPONENT_WIDTH, MANTISSA_WIDTH, EN_DAZ_FTZ_MODE
);

// Post-processing subnormal shift bus widths
localparam int             SFT_DATA_W                 = MANTISSA_WIDTH + 4;
localparam int             SFT_AMT_W                  = $clog2(SFT_DATA_W + 1);

// Scaling, polynomial, operand-multiply, and Goldschmidt data types
typedef logic        [SCALE_PP_HI_W - 1:0]        scale_pp_hi_t;
typedef logic        [SCALE_PP_MID_W - 1:0]       scale_pp_mid_t;
typedef logic        [SCALE_PP_LO_W - 1:0]        scale_pp_lo_t;

typedef logic        [EXP_SFT_AMT_W - 1:0]        exp_sft_amt_t;
typedef logic        [XC_PROD_W - 1:0]            xc_prod_t;
typedef logic        [MUL_FRAC_W - 1:0]           mul_frac_t;
typedef logic        [DENOM_MUL_FRAC_W - 1:0]     denom_mul_frac_t;
typedef logic        [C_LO_PORT_W - 1:0]          c_lo_t;
typedef logic signed [MUL_EXP_W - 1:0]            mul_exp_t;

typedef logic signed [POLY_DELTA_W - 1:0]         poly_delta_s_t;
typedef logic        [POLY_DELTA_SQ_PORT_W - 1:0] poly_delta_sq_t;
typedef logic        [POLY_C0_ADJ_W - 1:0]        poly_c0_adj_t;
typedef logic signed [POLY_C0_EFF_W - 1:0]        poly_c0_eff_t;
typedef logic signed [POLY_COEFF_C1_W - 1:0]      poly_coeff_c1_t;
typedef logic signed [POLY_COEFF_C2_PORT_W - 1:0] poly_coeff_c2_t;
typedef logic signed [POLY_TERM_P1_W - 1:0]       poly_term_p1_t;
typedef logic signed [POLY_TERM_P2_W - 1:0]       poly_term_p2_t;

typedef logic        [GS_RCP_SEED_W - 1:0]        gs_rcp_seed_t;
typedef logic        [GS_NUM_W - 1:0]             gs_num_t;
typedef logic signed [GS_EPS_W - 1:0]             gs_eps_t;
typedef logic signed [GS_CORR_TERM_W - 1:0]       gs_corr_term_t;

// Floating point & sideband data types
typedef logic        [MANTISSA_WIDTH - 1:0]       x_mant_t;
typedef logic signed [X_EXP_W - 1:0]              x_exp_t;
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
    x_mant_t          x_mant;
    x_exp_t           x_exp;
    x_mant_t          c_mant;
    x_exp_t           c_exp;
    esm_scale_flags_s flags;
} scale_rr_dp_s;

typedef struct packed
{
    poly_delta_s_t poly_delta_s;
    logic          poly_delta_lsb;
    out_exp_t      exp_out;
    xc_prod_t      xc_prod;
    mul_exp_t      mul_exp;
    es_rr_flags_s  flags;
} rr_lut_dp_s;

typedef struct packed
{
    poly_c0_adj_t   poly_c0_adj;
    poly_coeff_c1_t poly_coeff_c1;
    poly_coeff_c2_t poly_coeff_c2;
    poly_delta_s_t  poly_delta_s;
    poly_delta_sq_t poly_delta_sq;
    out_exp_t       exp_out;
    mul_frac_t      mul_frac;
    mul_exp_t       mul_exp;
    logic           mul_sticky;
    es_lut_flags_s  flags;
} lut_pmul_dp_s;

typedef struct packed
{
    poly_c0_eff_t   c0_eff;
    poly_term_p1_t  poly_term_p1;
    poly_term_p2_t  poly_term_p2;
    out_exp_t       exp_out;
    mul_frac_t      mul_frac;
    mul_exp_t       mul_exp;
    logic           mul_sticky;
    es_pmul_flags_s flags;
} pmul_pacc_dp_s;

typedef struct packed
{
    norm_frac_t   norm_frac;
    exp_sum_t     norm_exp;
    mul_frac_t    mul_frac;
    mul_exp_t     mul_exp;
    logic         mul_sticky;
    es_gs_flags_s flags;
} pacc_denom_seed_dp_s;

typedef struct packed
{
    mul_frac_t       num_a_frac;
    gs_rcp_seed_t    num_b;
    denom_mul_frac_t denom_a_frac;
    c_lo_t           c_lo;
    exp_sum_t        norm_exp;
    mul_exp_t        mul_exp;
    logic            mul_sticky;
    es_gs_flags_s    flags;
} seed_mul_dp_s;

typedef struct packed
{
    gs_num_t      gs_num;
    gs_eps_t      gs_eps;
    exp_sum_t     result_exp;
    es_gs_flags_s flags;
} gs_mul_corr_mul_dp_s;

typedef struct packed
{
    gs_num_t       gs_num;
    gs_corr_term_t corr_term;
    exp_sum_t      result_exp;
    es_gs_flags_s  flags;
} gs_corr_mul_acc_dp_s;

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
logic                      _unused_div_zero;

// Pipeline global enable & output skid handshake
logic                      pipe_en;
logic                      out_skid_valid;
logic                      out_skid_ready;

// LUT ROM interface
lut_addr_t                 preproc_lut_addr;
lut_data_t                 lut_rom_data;

// Inter-stage data path signals
scale_rr_dp_s              scale_out;
scale_rr_dp_s              rr_in;

rr_lut_dp_s                rr_out;
rr_lut_dp_s                lut_in;

lut_pmul_dp_s              lut_out;
lut_pmul_dp_s              pmul_in;

pmul_pacc_dp_s             pmul_out;
pmul_pacc_dp_s             pacc_denom_in;

pacc_denom_seed_dp_s       pacc_denom_out;
pacc_denom_seed_dp_s       gs_seed_in;

seed_mul_dp_s              gs_seed_out;
seed_mul_dp_s              gs_mul_in;

gs_mul_corr_mul_dp_s       gs_mul_out;
gs_mul_corr_mul_dp_s       gs_corr_mul_in;

gs_corr_mul_acc_dp_s       gs_corr_mul_out;
gs_corr_mul_acc_dp_s       gs_corr_acc_in;

pacc_s1_s2_dp_s            gs_corr_acc_s1_out;
pacc_s1_s2_dp_s            gs_corr_acc_s2_in;

pacc_postproc_dp_s         gs_corr_acc_out;
pacc_postproc_dp_s         postproc_in;

postproc_out_dp_s          postproc_out;
postproc_out_dp_s          output_dp;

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

assign pipe_en                                   = out_skid_ready || !out_skid_valid;
assign op_ready                                  = pipe_en;

// Stage I: Dual-operand classification, normalization, and log2(e) scaling
hsf4esm_scale #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
scale_inst (
    .op_x_in         (op_x_in               ),
    .op_c_in         (op_c_in               ),
    .opcode_in       (opcode_in             ),
    .scale_pp_hi_out (scale_out.scale_pp_hi ),
    .scale_pp_mid_out(scale_out.scale_pp_mid),
    .scale_pp_lo_out (scale_out.scale_pp_lo ),
    .rshift_amt_out  (scale_out.rshift_amt  ),
    .x_mant_out      (scale_out.x_mant      ),
    .x_exp_out       (scale_out.x_exp       ),
    .c_mant_out      (scale_out.c_mant      ),
    .c_exp_out       (scale_out.c_exp       ),
    .flags_out       (scale_out.flags       )
);

// Pipeline register between scale and exp_rr
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(scale_rr_dp_s)
)
scale_rr_pipe_inst (
    .clk (clk      ),
    .ce  (pipe_en  ),
    .din (scale_out),
    .dout(rr_in    )
);

// Stage II: Range reduction, LUT address generation, and parallel operand multiply part I
hsf4esm_exp_rr #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
exp_rr_inst (
    .scale_pp_hi_in    (rr_in.scale_pp_hi    ),
    .scale_pp_mid_in   (rr_in.scale_pp_mid   ),
    .scale_pp_lo_in    (rr_in.scale_pp_lo    ),
    .rshift_amt_in     (rr_in.rshift_amt     ),
    .flags_in          (rr_in.flags          ),
    .lut_addr_out      (preproc_lut_addr     ),
    .poly_delta_s_out  (rr_out.poly_delta_s  ),
    .poly_delta_lsb_out(rr_out.poly_delta_lsb),
    .exp_out           (rr_out.exp_out       ),
    .flags_out         (rr_out.flags         )
);

hsf4esm_xc_mul_s1 #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE)
)
xc_mul_s1_inst (
    .x_mant_in   (rr_in.x_mant  ),
    .x_exp_in    (rr_in.x_exp   ),
    .c_mant_in   (rr_in.c_mant  ),
    .c_exp_in    (rr_in.c_exp   ),
    .mul_prod_out(rr_out.xc_prod),
    .mul_exp_out (rr_out.mul_exp)
);

// Pipeline register between exp_rr and lut
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(rr_lut_dp_s)
)
rr_lut_pipe_inst (
    .clk (clk    ),
    .ce  (pipe_en),
    .din (rr_out ),
    .dout(lut_in )
);

// Built-in or external 1-cycle synchronous LUT ROM
`GENERATE_START
if (EN_EXT_LUT_ROM == BOOL_FALSE) begin : g_builtin_lut_rom
    // For linter
    logic _unused_ext_lut_data;

    assign ext_lut_ce           = 1'b0;
    assign ext_lut_addr         = '0;

    hsf4es_lut_rom #(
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

// Stage III: LUT coefficient unpack, truncated squarer, and parallel operand multiply part II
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
    .flags_in          (lut_in.flags.preproc ),
    .poly_c0_adj_out   (lut_out.poly_c0_adj  ),
    .poly_coeff_c1_out (lut_out.poly_coeff_c1),
    .poly_coeff_c2_out (lut_out.poly_coeff_c2),
    .poly_delta_s_out  (lut_out.poly_delta_s ),
    .poly_delta_sq_out (lut_out.poly_delta_sq),
    .exp_out           (lut_out.exp_out      ),
    .flags_out         (lut_out.flags.lut    )
);

hsf4esm_xc_mul_s2 #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
xc_mul_s2_inst (
    .mul_prod_in   (lut_in.xc_prod    ),
    .mul_exp_in    (lut_in.mul_exp    ),
    .mul_frac_out  (lut_out.mul_frac  ),
    .mul_exp_out   (lut_out.mul_exp   ),
    .mul_sticky_out(lut_out.mul_sticky)
);

// Pass sideband flags across shared lut stage
always_comb begin : pass_lut_sideband
    lut_out.flags.sideband = lut_in.flags.sideband;
end : pass_lut_sideband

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

// Stage IV: Polynomial multiplication and SiLU denominator C0 preparation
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
    .flags_in         (pmul_in.flags.lut    ),

    .poly_c0_adj_out  (                     ),
    .poly_term_p1_out (pmul_out.poly_term_p1),
    .poly_term_p2_out (pmul_out.poly_term_p2),
    .exp_out          (pmul_out.exp_out     ),
    .flags_out        (pmul_out.flags.pmul  )
);

hsf4es_denom_c0_pre #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2),
    .LUT_POLY_TYPE (LUT_POLY_TYPE ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
denom_c0_pre_inst (
    .poly_c0_adj_in(pmul_in.poly_c0_adj           ),
    .exp_in        (pmul_in.exp_out               ),
    .exact_pow2_in (pmul_in.flags.lut.exact_pow2  ),
    .is_silu_in    (pmul_in.flags.sideband.is_silu),
    .c0_eff_out    (pmul_out.c0_eff               )
);

// Pass operand-multiply channel and sideband flags across shared pmul stage
always_comb begin : pass_pmul_sideband
    pmul_out.mul_frac       = pmul_in.mul_frac;
    pmul_out.mul_exp        = pmul_in.mul_exp;
    pmul_out.mul_sticky     = pmul_in.mul_sticky;
    pmul_out.flags.sideband = pmul_in.flags.sideband;
end : pass_pmul_sideband

// Pipeline register between pmul and pacc_denom
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(pmul_pacc_dp_s)
)
pmul_pacc_pipe_inst (
    .clk (clk          ),
    .ce  (pipe_en      ),
    .din (pmul_out     ),
    .dout(pacc_denom_in)
);

// Stage V: Polynomial accumulation and denominator normalization
hsf4es_pacc_denom #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_DEPTH_EXP2(LUT_DEPTH_EXP2 ),
    .LUT_POLY_TYPE (LUT_POLY_TYPE  ),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
pacc_denom_inst (
    .c0_eff_in      (pacc_denom_in.c0_eff      ),
    .poly_term_p1_in(pacc_denom_in.poly_term_p1),
    .poly_term_p2_in(pacc_denom_in.poly_term_p2),
    .exp_in         (pacc_denom_in.exp_out     ),
    .x_mant_in      ('0                        ),
    .x_exp_in       ('0                        ),
    .flags_in       (pacc_denom_in.flags       ),

    .norm_frac_out  (pacc_denom_out.norm_frac  ),
    .norm_exp_out   (pacc_denom_out.norm_exp   ),
    .x_mant_out     (                          ),
    .x_exp_out      (                          ),
    .flags_out      (pacc_denom_out.flags      )
);

// Pass operand-multiply channel across shared pacc_denom stage
always_comb begin : pass_pacc_sideband
    pacc_denom_out.mul_frac   = pacc_denom_in.mul_frac;
    pacc_denom_out.mul_exp    = pacc_denom_in.mul_exp;
    pacc_denom_out.mul_sticky = pacc_denom_in.mul_sticky;
end : pass_pacc_sideband

// Pipeline register between pacc_denom and gs_seed
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(pacc_denom_seed_dp_s)
)
pacc_denom_seed_pipe_inst (
    .clk (clk           ),
    .ce  (pipe_en       ),
    .din (pacc_denom_out),
    .dout(gs_seed_in    )
);

// Stage VI: Goldschmidt reciprocal seed approximation and multiplier operand selection
hsf4esm_gs_seed #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
gs_seed_inst (
    .norm_frac_in    (gs_seed_in.norm_frac    ),
    .norm_exp_in     (gs_seed_in.norm_exp     ),
    .mul_frac_in     (gs_seed_in.mul_frac     ),
    .mul_exp_in      (gs_seed_in.mul_exp      ),
    .mul_sticky_in   (gs_seed_in.mul_sticky   ),
    .flags_in        (gs_seed_in.flags        ),

    .num_a_frac_out  (gs_seed_out.num_a_frac  ),
    .num_b_out       (gs_seed_out.num_b       ),
    .denom_a_frac_out(gs_seed_out.denom_a_frac),
    .c_lo_out        (gs_seed_out.c_lo        ),
    .norm_exp_out    (gs_seed_out.norm_exp    ),
    .mul_exp_out     (gs_seed_out.mul_exp     ),
    .mul_sticky_out  (gs_seed_out.mul_sticky  ),
    .flags_out       (gs_seed_out.flags       )
);

// Pipeline register between gs_seed and gs_mul
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(seed_mul_dp_s)
)
seed_mul_pipe_inst (
    .clk (clk        ),
    .ce  (pipe_en    ),
    .din (gs_seed_out),
    .dout(gs_mul_in  )
);

// Stage VII: Shared Goldschmidt / c * exp(x) parallel multiplication
hsf4esm_gs_mul #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_DAZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
gs_mul_inst (
    .num_a_frac_in  (gs_mul_in.num_a_frac  ),
    .num_b_in       (gs_mul_in.num_b       ),
    .denom_a_frac_in(gs_mul_in.denom_a_frac),
    .c_lo_in        (gs_mul_in.c_lo        ),
    .mul_exp_in     (gs_mul_in.mul_exp     ),
    .mul_sticky_in  (gs_mul_in.mul_sticky  ),
    .norm_exp_in    (gs_mul_in.norm_exp    ),
    .flags_in       (gs_mul_in.flags       ),

    .gs_num_out     (gs_mul_out.gs_num     ),
    .gs_eps_out     (gs_mul_out.gs_eps     ),
    .result_exp_out (gs_mul_out.result_exp ),
    .flags_out      (gs_mul_out.flags      )
);

// Pipeline register between gs_mul and gs_corr_mul
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(gs_mul_corr_mul_dp_s)
)
gs_mul_corr_mul_pipe_inst (
    .clk (clk           ),
    .ce  (pipe_en       ),
    .din (gs_mul_out    ),
    .dout(gs_corr_mul_in)
);

// Stage VIII: Goldschmidt correction multiplication
hsf4esm_gs_corr_mul #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH),
    .MANTISSA_WIDTH(MANTISSA_WIDTH),
    .LUT_GUARD_BITS(LUT_GUARD_BITS)
)
gs_corr_mul_inst (
    .gs_num_in     (gs_corr_mul_in.gs_num     ),
    .gs_eps_in     (gs_corr_mul_in.gs_eps     ),
    .result_exp_in (gs_corr_mul_in.result_exp ),
    .flags_in      (gs_corr_mul_in.flags      ),

    .gs_num_out    (gs_corr_mul_out.gs_num    ),
    .corr_term_out (gs_corr_mul_out.corr_term ),
    .result_exp_out(gs_corr_mul_out.result_exp),
    .flags_out     (gs_corr_mul_out.flags     )
);

// Pipeline register between gs_corr_mul and gs_corr_acc
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(gs_corr_mul_acc_dp_s)
)
gs_corr_mul_acc_pipe_inst (
    .clk (clk            ),
    .ce  (pipe_en        ),
    .din (gs_corr_mul_out),
    .dout(gs_corr_acc_in )
);

// Stage IX: Correction accumulation, normalization, and GRS packing
hsf4esm_gs_corr_acc #(
    .EXPONENT_WIDTH(EXPONENT_WIDTH ),
    .MANTISSA_WIDTH(MANTISSA_WIDTH ),
    .EN_FTZ_MODE   (EN_DAZ_FTZ_MODE),
    .LUT_GUARD_BITS(LUT_GUARD_BITS )
)
gs_corr_acc_inst (
    .gs_num_in       (gs_corr_acc_in.gs_num       ),
    .corr_term_in    (gs_corr_acc_in.corr_term    ),
    .result_exp_in   (gs_corr_acc_in.result_exp   ),
    .flags_in        (gs_corr_acc_in.flags        ),

    .s1_norm_frac_out(gs_corr_acc_s1_out.norm_frac),
    .s1_exp_adj_out  (gs_corr_acc_s1_out.exp_adj  ),
    .s1_flags_out    (gs_corr_acc_s1_out.flags    ),

    .s2_norm_frac_in (gs_corr_acc_s2_in.norm_frac ),
    .s2_exp_adj_in   (gs_corr_acc_s2_in.exp_adj   ),
    .s2_flags_in     (gs_corr_acc_s2_in.flags     ),

    .sft_data_out    (gs_corr_acc_out.sft_data    ),
    .rsft_amount_out (gs_corr_acc_out.rsft_amount ),
    .exp_post_out    (gs_corr_acc_out.exp_post    ),
    .flags_out       (gs_corr_acc_out.flags       )
);

// Intra-stage connection between gs_corr_acc S1 and S2
// TODO: We can insert register slice here for parameterized pipeline depth
assign gs_corr_acc_s2_in                         = gs_corr_acc_s1_out;

// Pipeline register between gs_corr_acc and postproc
hs_unit_dff_noreset_ce #(
    .DATA_TYPE(pacc_postproc_dp_s)
)
gs_corr_postproc_pipe_inst (
    .clk (clk            ),
    .ce  (pipe_en        ),
    .din (gs_corr_acc_out),
    .dout(postproc_in    )
);

// Stage X: Subnormal shift, rounding, and packing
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

assign result_out                                = output_dp.result;
assign exception_out                             = output_dp.exception_flags.is_nan || output_dp.exception_flags.is_inf;
assign nan_out                                   = output_dp.exception_flags.is_nan;
assign inf_out                                   = output_dp.exception_flags.is_inf;

// For linter
assign _unused_div_zero                          = output_dp.exception_flags.is_div_zero;

endmodule : hsf4esm_fpexpsilu_scale_pipe
