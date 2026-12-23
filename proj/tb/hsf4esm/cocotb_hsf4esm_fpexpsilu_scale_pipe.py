#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: cocotb_hsf4esm_fpexpsilu_scale_pipe.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.0
# VERSION DESCRIPTION: First Edition
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/23    First Edition
#-------------------------------------------------------------------------
# PURPOSE: Cocotb unit tests for hsf4esm_fpexpsilu_scale_pipe RTL module.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from pathlib import Path
import sys

import cocotb

_TB_COMMON_DIR = Path(__file__).resolve().parent.parent
if str(_TB_COMMON_DIR) not in sys.path:
    sys.path.insert(0, str(_TB_COMMON_DIR))

from floating_point import SfuOp  # noqa: E402
from sfu_cocotb_suite import (  # noqa: E402
    VariantTestSpec,
    run_directed_extremes,
    run_exhaustive_small_width,
    run_flow_control,
    run_random_binary,
    run_random_finite,
)

HSF4ESM_SPEC = VariantTestSpec(
    name="fpexpsilu_scale",
    lut_preset="hsf4es",
    supported_ops=(SfuOp.EXP_MUL, SfuOp.SILU_MUL),
    opcode_width=1,
    pipeline_latency=10,
    opcode_encoder=lambda op: 1 if op == SfuOp.SILU_MUL else 0,
    has_div_zero=False,
    has_op_c=True,
)


@cocotb.test()
async def directed_extremes(duv) -> None:
    await run_directed_extremes(duv, HSF4ESM_SPEC)


@cocotb.test()
async def random_binary(duv) -> None:
    await run_random_binary(duv, HSF4ESM_SPEC)


@cocotb.test()
async def random_finite(duv) -> None:
    await run_random_finite(duv, HSF4ESM_SPEC)


@cocotb.test()
async def exhaustive_small_width(duv) -> None:
    await run_exhaustive_small_width(duv, HSF4ESM_SPEC)


@cocotb.test()
async def flow_control(duv) -> None:
    await run_flow_control(duv, HSF4ESM_SPEC)
