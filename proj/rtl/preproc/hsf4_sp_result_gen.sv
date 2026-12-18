//+FHDR--------------------------------------------------------------------
// Copyright 2025-2026 Hasunosora IC Design Club
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
//
// Licensed under the Solderpad Hardware License v 2.1 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// https://solderpad.org/licenses/SHL-2.1/
//-------------------------------------------------------------------------
// FILE NAME: hsf4_sp_result_gen.sv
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
// PURPOSE: Special-value bypass and sign classification for HSF4 FPSFU
//          (exp2, sqrt, rcp, rsqrt).
//-------------------------------------------------------------------------
// PARAMETERS:
// PARAMETER NAME      RANGE       DESCRIPTION                 DEFAULT VALUE
// N/A
//-FHDR--------------------------------------------------------------------

`include "hs_ifr_global.svh"

`ifndef USE_DEFAULT_NETTYPE_WIRE
`default_nettype none
`else
`default_nettype wire
`endif

// Special-value bypass generator for HSF4 FPSFU
module hsf4_sp_result_gen
import hsf4_typedef_pkg::*;
(
    input  logic    sign_in,
    input  sfu_op_e opcode_in,
    input  logic    is_nan_in,
    input  logic    is_inf_in,
    input  logic    is_zero_in,

    output logic    result_sign_out,
    output logic    result_pass_out,
    output logic    pass_nan_out,
    output logic    pass_inf_out,
    output logic    pass_zero_out,
    output logic    pass_div_zero_out,
    output logic    exp2_zero_exact_one_out
);

always_comb begin : sp_classify
    if (is_nan_in) begin
        result_sign_out        = 1'b0;
        result_pass_out        = 1'b1;
        pass_nan_out           = 1'b1;
        pass_inf_out           = 1'b0;
        pass_zero_out          = 1'b0;
        pass_div_zero_out      = 1'b0;
        exp2_zero_exact_one_out = 1'b0;
    end
    else if (is_inf_in) begin
        case (opcode_in)
            SFU_OP_EXP2: begin
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b0;
                pass_inf_out           = !sign_in;
                pass_zero_out          = sign_in;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
            SFU_OP_SQRT: begin
                // sqrt(+Inf) = +Inf, sqrt(-Inf) = qNaN
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b1;
                pass_nan_out           = sign_in;
                pass_inf_out           = !sign_in;
                pass_zero_out          = 1'b0;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
            SFU_OP_RCP: begin
                result_sign_out        = sign_in;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b0;
                pass_inf_out           = 1'b0;
                pass_zero_out          = 1'b1;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
            SFU_OP_RSQRT: begin
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b1;
                pass_nan_out           = sign_in;
                pass_inf_out           = 1'b0;
                pass_zero_out          = !sign_in;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
            default: begin
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b1;
                pass_inf_out           = 1'b0;
                pass_zero_out          = 1'b0;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
        endcase
    end
    else if (is_zero_in) begin
        case (opcode_in)
            SFU_OP_EXP2: begin
                // exp2(+-0) = +1.0 via exact_pow2
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b0;
                pass_nan_out           = 1'b0;
                pass_inf_out           = 1'b0;
                pass_zero_out          = 1'b0;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b1;
            end
            SFU_OP_SQRT: begin
                // sqrt(+-0) = +-0
                result_sign_out        = sign_in;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b0;
                pass_inf_out           = 1'b0;
                pass_zero_out          = 1'b1;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
            SFU_OP_RCP,
            SFU_OP_RSQRT: begin
                // rcp(+-0) / rsqrt(+-0) = +-Inf, div_zero = 1
                result_sign_out        = sign_in;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b0;
                pass_inf_out           = 1'b1;
                pass_zero_out          = 1'b0;
                pass_div_zero_out      = 1'b1;
                exp2_zero_exact_one_out = 1'b0;
            end
            default: begin
                result_sign_out        = 1'b0;
                result_pass_out        = 1'b1;
                pass_nan_out           = 1'b1;
                pass_inf_out           = 1'b0;
                pass_zero_out          = 1'b0;
                pass_div_zero_out      = 1'b0;
                exp2_zero_exact_one_out = 1'b0;
            end
        endcase
    end
    else if (((opcode_in == SFU_OP_SQRT) || (opcode_in == SFU_OP_RSQRT)) && sign_in) begin
        // Negative finite sqrt / rsqrt -> qNaN
        result_sign_out        = 1'b0;
        result_pass_out        = 1'b1;
        pass_nan_out           = 1'b1;
        pass_inf_out           = 1'b0;
        pass_zero_out          = 1'b0;
        pass_div_zero_out      = 1'b0;
        exp2_zero_exact_one_out = 1'b0;
    end
    else begin
        result_sign_out        = (opcode_in == SFU_OP_RCP) ? sign_in : 1'b0;
        result_pass_out        = 1'b0;
        pass_nan_out           = 1'b0;
        pass_inf_out           = 1'b0;
        pass_zero_out          = 1'b0;
        pass_div_zero_out      = 1'b0;
        exp2_zero_exact_one_out = 1'b0;
    end
end : sp_classify

endmodule : hsf4_sp_result_gen
