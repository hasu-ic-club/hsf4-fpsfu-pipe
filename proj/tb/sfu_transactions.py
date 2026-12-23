#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: sfu_transactions.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.1
# VERSION DESCRIPTION: Add optional operand C for dual-operand variants
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3)
# 1.1        O. Tsusaki    2026/12/23    Add optional operand C for
#                                        dual-operand variants.
#-------------------------------------------------------------------------
# PURPOSE: Input and output transaction types for the SFU DUV interface.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass

from floating_point import SfuOp


@dataclass(frozen=True)
class SfuInput:
    op: int
    opcode: SfuOp
    op_c: int | None = None

    def __post_init__(self) -> None:
        object.__setattr__(self, "opcode", SfuOp(self.opcode))

    def as_tuple(self) -> tuple[int, int] | tuple[int, int, int]:
        if self.op_c is None:
            return self.op, int(self.opcode)
        return self.op, int(self.opcode), self.op_c


@dataclass(frozen=True)
class SfuOutput:
    result: int
    exception: int = 0
    is_nan: int = 0
    is_inf: int = 0
    is_div_zero: int = 0

    def as_tuple(self) -> tuple[int, int, int, int, int]:
        return (
            self.result,
            self.is_nan,
            self.is_inf,
            self.is_div_zero,
            self.exception,
        )
