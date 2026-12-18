#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: cocotb_hsf4_fpsfu_pipe.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.1
# VERSION DESCRIPTION: Use shared sfu_cocotb_suite
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3)
# 1.1        O. Tsusaki    2026/12/19    Use shared sfu_cocotb_suite
#-------------------------------------------------------------------------
# PURPOSE: Cocotb unit tests for hsf4_fpsfu_pipe RTL module.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

import cocotb

from floating_point import SfuOp
from sfu_cocotb_suite import (
    VariantTestSpec,
    run_directed_extremes,
    run_exhaustive_small_width,
    run_flow_control,
    run_random_binary,
    run_random_finite,
)

HSF4_SPEC = VariantTestSpec(
    name="fpsfu",
    lut_preset="hsf4",
    supported_ops=(SfuOp.EXP2, SfuOp.SQRT, SfuOp.RCP, SfuOp.RSQRT),
    opcode_width=2,
    pipeline_latency=5,
    opcode_encoder=int,
    has_div_zero=True,
)


@cocotb.test()
async def directed_extremes(duv) -> None:
    await run_directed_extremes(duv, HSF4_SPEC)


@cocotb.test()
async def random_binary(duv) -> None:
    await run_random_binary(duv, HSF4_SPEC)


@cocotb.test()
async def random_finite(duv) -> None:
    await run_random_finite(duv, HSF4_SPEC)


@cocotb.test()
async def exhaustive_small_width(duv) -> None:
    await run_exhaustive_small_width(duv, HSF4_SPEC)


@cocotb.test()
async def flow_control(duv) -> None:
    await run_flow_control(duv, HSF4_SPEC)
