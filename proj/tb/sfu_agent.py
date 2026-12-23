#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: sfu_agent.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.1
# VERSION DESCRIPTION: Add dual-operand op_x_in / op_c_in port support
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3
#                                        with Cocotb external ROM model)
# 1.1        O. Tsusaki    2026/12/23    Add op_x_in / op_c_in port support.
#-------------------------------------------------------------------------
# PURPOSE: Handshake driver/monitor agent and optional 1-cycle synchronous
#          external LUT ROM model for the SFU DUV interface.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from typing import Callable

from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge

from floating_point import SfuOp
from hs_test.cocotb_utils import read_uint
from sfu_transactions import SfuInput, SfuOutput


class SfuAgent:
    """Drives operand/opcode, controls result_ready, and models external ROM."""

    def __init__(
        self,
        duv,
        context: str = "",
        ext_lut_rom: list[int] | None = None,
        opcode_encoder: Callable[[SfuOp], int] | None = None,
    ):
        self.duv = duv
        self.context = context
        self.ext_lut_rom = ext_lut_rom

        self._has_opcode = hasattr(duv, "opcode_in")
        self._has_op_c = hasattr(duv, "op_c_in")
        self._op_x_port = duv.op_x_in if hasattr(duv, "op_x_in") else duv.op_in
        self._has_div_zero = hasattr(duv, "div_zero_out")
        if self._has_opcode:
            self._opcode_encoder: Callable[[SfuOp], int] | None = (
                opcode_encoder if opcode_encoder is not None else int
            )
        else:
            self._opcode_encoder = None

        self.cycle = 0
        self.held_input: tuple[int, int] | tuple[int, int, int] | None = None
        self.held_output: tuple[int, int, int, int, int] | None = None
        self._ext_rom_q = 0

    def _drive_input(self, item: SfuInput | None) -> None:
        self.duv.op_valid.value = int(item is not None)
        if item is not None:
            self._op_x_port.value = item.op
            if self._has_op_c:
                assert item.op_c is not None, (
                    f"{self.context}: op_c operand missing for dual-operand DUV"
                )
                self.duv.op_c_in.value = item.op_c
            if self._has_opcode and self._opcode_encoder is not None:
                self.duv.opcode_in.value = self._opcode_encoder(item.opcode)

    def _sample_output(self) -> SfuOutput | None:
        if not read_uint(self.duv.result_valid):
            return None
        return SfuOutput(
            result=read_uint(self.duv.result_out),
            exception=read_uint(self.duv.exception_out),
            is_nan=read_uint(self.duv.nan_out),
            is_inf=read_uint(self.duv.inf_out),
            is_div_zero=(
                read_uint(self.duv.div_zero_out) if self._has_div_zero else 0
            ),
        )

    def _sample_ext_rom(self) -> None:
        """Model 1-cycle synchronous external ROM read with clock enable."""
        rom_ce = read_uint(self.duv.ext_lut_ce)
        rom_addr = read_uint(self.duv.ext_lut_addr)
        if self.ext_lut_rom is None:
            assert rom_ce == 0 and rom_addr == 0, (
                f"{self.context}: ext_lut port active when EN_EXT_LUT_ROM=0 "
                f"(ce={rom_ce}, addr={rom_addr:#x})"
            )
            self._ext_rom_q = 0
            return
        if rom_ce:
            assert rom_addr < len(self.ext_lut_rom), (
                f"{self.context}: ext_lut_addr {rom_addr:#x} out of range "
                f"({len(self.ext_lut_rom)} entries)"
            )
            self._ext_rom_q = self.ext_lut_rom[rom_addr]

    async def reset(self, cycles: int = 1) -> None:
        assert cycles > 0, f"reset cycles must be > 0, got {cycles}"

        self.duv.aresetn.value = 0
        self._op_x_port.value = 0
        if self._has_op_c:
            self.duv.op_c_in.value = 0
        if self._has_opcode:
            self.duv.opcode_in.value = 0
        self.duv.ext_lut_data.value = 0
        self._drive_input(None)
        self.duv.result_ready.value = 0
        self._ext_rom_q = 0

        await FallingEdge(self.duv.clk)
        await ReadOnly()
        assert not read_uint(self.duv.result_valid), (
            f"{self.context}: valid stayed high in reset"
        )

        for _ in range(cycles):
            await RisingEdge(self.duv.clk)

        await FallingEdge(self.duv.clk)
        self.duv.aresetn.value = 1
        await ReadOnly()
        assert not read_uint(self.duv.result_valid), (
            f"{self.context}: stale output after reset"
        )

        self.held_input = None
        self.held_output = None

    async def step(
        self,
        inputs: SfuInput | None = None,
        ready: bool = True,
    ) -> tuple[bool, SfuOutput | None]:
        input_bits = inputs.as_tuple() if inputs is not None else None
        if self.held_input is not None:
            assert input_bits == self.held_input, (
                f"{self.context}: input changed during stall at cycle "
                f"{self.cycle + 1}"
            )

        await FallingEdge(self.duv.clk)
        self._drive_input(inputs)
        self.duv.result_ready.value = int(ready)
        self.duv.ext_lut_data.value = self._ext_rom_q
        await ReadOnly()

        # Sample signals just before the rising edge latches the handshake.
        accepted = inputs is not None and bool(read_uint(self.duv.op_ready))
        output = self._sample_output()
        output_bits = output.as_tuple() if output is not None else None
        if self.held_output is not None:
            assert output_bits == self.held_output, (
                f"{self.context}: output changed during stall at cycle "
                f"{self.cycle + 1}"
            )
        self.held_input = None if accepted else input_bits
        self.held_output = None if ready else output_bits

        # Latch external ROM address on this clock edge (output appears next cycle)
        self._sample_ext_rom()

        await RisingEdge(self.duv.clk)
        self.cycle += 1
        return accepted, output
