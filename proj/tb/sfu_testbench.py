#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: sfu_testbench.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.0
# VERSION DESCRIPTION: First Edition
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3)
#-------------------------------------------------------------------------
# PURPOSE: Testbench coordinator for streaming SFU DUV verification.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

import random
from typing import Callable

import cocotb

from floating_point import FloatingPointRoundingMode as Rounding, SfuOp
from sfu_agent import SfuAgent
from sfu_scoreboard import SfuScoreboard
from sfu_transactions import SfuInput


class SfuTestbench:
    def __init__(
        self,
        duv,
        *,
        exponent_width: int,
        mantissa_width: int,
        rounding_mode: Rounding,
        pipeline_latency: int,
        predictor,
        source_rng: random.Random,
        sink_rng: random.Random,
        max_stall_cycles: int = 1024,
        min_drain_cycles: int = 64,
        ext_lut_rom: list[int] | None = None,
        opcode_encoder: Callable[[SfuOp], int] | None = None,
        context: str = "",
    ):
        assert max_stall_cycles > 0, (
            f"max_stall_cycles must be > 0, got {max_stall_cycles}"
        )
        assert min_drain_cycles > 0, (
            f"min_drain_cycles must be > 0, got {min_drain_cycles}"
        )

        self.duv = duv
        self.pipeline_latency = pipeline_latency
        self.max_stall_cycles = max_stall_cycles
        self.min_drain_cycles = min_drain_cycles
        self.context = context or f"E={exponent_width} M={mantissa_width}"

        self.source_rng = source_rng
        self.sink_rng = sink_rng

        self.agent = SfuAgent(
            duv,
            self.context,
            ext_lut_rom=ext_lut_rom,
            opcode_encoder=opcode_encoder,
        )
        self.scoreboard = SfuScoreboard(
            exponent_width, mantissa_width, rounding_mode, predictor, self.context
        )
        self._reset_counts()

    def _reset_counts(self) -> None:
        self.accepted = self.stalled_output = self.stalled_input = 0
        self.first_in_cycle = self.first_out_cycle = self.last_out_cycle = None

    async def reset(self, cycles: int = 1) -> None:
        await self.agent.reset(cycles=cycles)
        self.scoreboard.reset()
        self._reset_counts()

    async def step(
        self, inputs: SfuInput | None = None, ready: bool = True
    ) -> bool:
        accepted, output = await self.agent.step(inputs, ready)
        cycle = self.agent.cycle
        self.stalled_input += int(inputs is not None and not accepted)
        self.stalled_output += int(output is not None and not ready)

        if output is not None and ready:
            self.scoreboard.check_one(output, cycle)
            if self.first_out_cycle is None:
                self.first_out_cycle = cycle
            self.last_out_cycle = cycle
        if accepted:
            if self.first_in_cycle is None:
                self.first_in_cycle = cycle
            self.accepted += 1
            self.scoreboard.push_expected(inputs)
        return accepted

    async def run(
        self,
        vectors,
        *,
        source_probability: float = 1.0,
        ready_probability: float = 1.0,
    ) -> None:
        cases = iter(vectors)
        current = next(cases, None)
        offered = False
        last_progress = self.agent.cycle

        while current is not None:
            offered = offered or self.source_rng.random() < source_probability
            ready = self.sink_rng.random() < ready_probability
            if await self.step(current if offered else None, ready):
                current = next(cases, None)
                offered = False
                last_progress = self.agent.cycle
            assert self.agent.cycle - last_progress < self.max_stall_cycles, (
                f"{self.context}: input handshake stalled for "
                f"{self.max_stall_cycles} cycles"
            )

        drain_limit = max(self.min_drain_cycles, self.pipeline_latency + 2)
        for _ in range(drain_limit):
            if not self.scoreboard.pending:
                break
            await self.step()
        assert not self.scoreboard.pending, (
            f"{self.context}: drain timeout with "
            f"{self.scoreboard.pending} pending"
        )
        assert self.scoreboard.checked == self.accepted, (
            f"{self.context}: accepted={self.accepted}, "
            f"checked={self.scoreboard.checked}"
        )

        # Run extra idle cycles after drain to verify no unexpected result_valid
        for _ in range(self.pipeline_latency + 1):
            await self.step()

        exact_pct = (
            100.0 * self.scoreboard.exact_matches / self.scoreboard.checked
            if self.scoreboard.checked
            else 100.0
        )
        cocotb.log.info(
            "%s checked=%d exact=%.2f%% max_ulp=%.4f input_stalls=%d "
            "output_stalls=%d class_combos=%d",
            self.context,
            self.scoreboard.checked,
            exact_pct,
            self.scoreboard.max_ulp_error,
            self.stalled_input,
            self.stalled_output,
            len(self.scoreboard.coverage),
        )
        cocotb.log.debug(
            "%s coverage=%s",
            self.context,
            dict(sorted(self.scoreboard.coverage.items())),
        )
