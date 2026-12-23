#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: sfu_scoreboard.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.1
# VERSION DESCRIPTION: Add dual-operand transaction support
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3
#                                        with < 1 ULP accuracy checking)
# 1.1        O. Tsusaki    2026/12/23    Add dual-operand support.
#-------------------------------------------------------------------------
# PURPOSE: Reference-model scoreboard for the SFU DUV in cocotb tests.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from collections import Counter, deque
from decimal import localcontext

from floating_point import (
    FloatingPoint,
    FloatingPointRoundingMode as Rounding,
    SFU_REF_DEC_PREC,
    SfuOp,
    SfuPrediction,
)
from sfu_transactions import SfuInput, SfuOutput


class SfuScoreboard:
    """Checks SFU outputs: exact 0 ULP on special/exact points, < 1 ULP elsewhere."""

    def __init__(
        self,
        exponent_width: int,
        mantissa_width: int,
        rounding_mode: Rounding,
        predictor,
        context: str = "",
    ):
        assert predictor is not None, "SfuScoreboard requires a predictor"

        self.exponent_width = exponent_width
        self.mantissa_width = mantissa_width
        self.rounding_mode = rounding_mode

        width = 1 + exponent_width + mantissa_width
        self.hex_digits = (width + 3) // 4
        self.sign_bit = 1 << (width - 1)
        self.magnitude_mask = self.sign_bit - 1
        self.min_normal = 1 << mantissa_width
        self.inf_mag = ((1 << exponent_width) - 1) << mantissa_width
        self.max_finite_mag = self.inf_mag - 1

        self.predictor = predictor
        self.context = context

        self.expected_queue: deque[tuple[SfuInput, SfuPrediction]] = deque()
        self.coverage: Counter[tuple[str, ...]] = Counter()
        self.checked = 0
        self.exact_matches = 0
        self.max_ulp_error = 0.0

    @property
    def pending(self) -> int:
        return len(self.expected_queue)

    def reset(self) -> None:
        self.expected_queue.clear()
        self.coverage.clear()
        self.checked = 0
        self.exact_matches = 0
        self.max_ulp_error = 0.0

    def push_expected(self, inputs: SfuInput) -> None:
        if inputs.op_c is None:
            pred = self.predictor(inputs.op, inputs.opcode)
        else:
            pred = self.predictor(inputs.op, inputs.op_c, inputs.opcode)
        self.expected_queue.append((inputs, pred))

    def check_one(self, actual: SfuOutput, cycle: int) -> None:
        assert self.expected_queue, (
            f"{self.context}: unexpected output at cycle {cycle}: "
            f"{actual.as_tuple()}"
        )

        inputs, pred = self.expected_queue.popleft()
        op_name = SfuOp(inputs.opcode).name
        call_desc = self._fmt_call(inputs)
        actual_cat = self._classify(actual.result)

        # Verify exception flags match actual result bits
        exp_nan = int(actual_cat == "nan")
        exp_inf = int(actual_cat == "inf")
        assert actual.is_nan == exp_nan and actual.is_inf == exp_inf, (
            f"{self.context} tx={self.checked + 1} cycle={cycle}: "
            f"{call_desc} flag/result mismatch: "
            f"result={self._hex(actual.result)} ({actual_cat}) "
            f"flags={actual.as_tuple()[1:]}"
        )

        assert actual.is_div_zero == pred.is_div_zero, (
            f"{self.context} tx={self.checked + 1} cycle={cycle}: "
            f"{call_desc} div_zero mismatch: "
            f"got {actual.is_div_zero} expected {pred.is_div_zero}"
        )

        assert actual.exception == (
            actual.is_nan | actual.is_inf | actual.is_div_zero
        ), (
            f"{self.context} tx={self.checked + 1} cycle={cycle}: "
            f"exception_out disagrees with nan/inf/div_zero: {actual.as_tuple()}"
        )

        if actual.result == pred.bits:
            self.exact_matches += 1
        elif pred.exact_match_required:
            self._fail(inputs, actual, pred, cycle, "exact bit match required")
        elif pred.near_ovfl_boundary and self._is_valid_ovfl_boundary(actual, pred):
            pass
        elif pred.near_ftz_boundary and self._is_valid_ftz_boundary(actual, pred):
            pass
        else:
            self._check_ulp_bound(inputs, actual, pred, cycle)

        if inputs.op_c is None:
            self.coverage[(op_name, self._classify(inputs.op), actual_cat)] += 1
        else:
            self.coverage[
                (
                    op_name,
                    self._classify(inputs.op),
                    self._classify(inputs.op_c),
                    actual_cat,
                )
            ] += 1
        self.checked += 1

    def _is_valid_ovfl_boundary(
        self, actual: SfuOutput, pred: SfuPrediction
    ) -> bool:
        """Accept either max_finite or Inf of matching sign at overflow threshold."""
        sign_mask = self.sign_bit if pred.result_sign else 0
        allowed = {
            sign_mask | self.max_finite_mag,
            sign_mask | self.inf_mag,
        }
        return actual.result in allowed

    def _is_valid_ftz_boundary(
        self, actual: SfuOutput, pred: SfuPrediction
    ) -> bool:
        """Accept either signed zero or min_normal at FTZ threshold."""
        sign_mask = self.sign_bit if pred.result_sign else 0
        allowed = {
            sign_mask,
            sign_mask | self.min_normal,
        }
        return actual.result in allowed

    def _check_ulp_bound(
        self,
        inputs: SfuInput,
        actual: SfuOutput,
        pred: SfuPrediction,
        cycle: int,
    ) -> None:
        if actual.is_nan or actual.is_inf:
            self._fail(inputs, actual, pred, cycle, "unexpected NaN/Inf")

        actual_sign = int(bool(actual.result & self.sign_bit))
        if actual_sign != pred.result_sign:
            self._fail(inputs, actual, pred, cycle, "result sign mismatch")

        actual_ord = FloatingPoint.to_ordered_int(
            self.mantissa_width, self.exponent_width, actual.result
        )
        ref_ord = FloatingPoint.to_ordered_int(
            self.mantissa_width, self.exponent_width, pred.bits
        )
        ord_diff = abs(actual_ord - ref_ord)

        # Bound check against rounded reference (<= 1 ULP)
        if ord_diff > 1:
            self._fail(
                inputs,
                actual,
                pred,
                cycle,
                f"ordered ULP diff {ord_diff} > 1",
            )

        # Check ULP error against exact mathematical value
        if pred.exact_value is not None and pred.ulp_step is not None:
            actual_fp = FloatingPoint(
                self.mantissa_width, self.exponent_width, actual.result
            )
            with localcontext() as ctx:
                ctx.prec = SFU_REF_DEC_PREC
                ulp_err = float(
                    abs(actual_fp.to_decimal() - pred.exact_value)
                    / pred.ulp_step
                )
            if ulp_err > self.max_ulp_error:
                self.max_ulp_error = ulp_err
            limit = 1.0 if self.rounding_mode == Rounding.NEAREST_EVEN else 1.5
            if ulp_err >= limit:
                self._fail(
                    inputs,
                    actual,
                    pred,
                    cycle,
                    f"ULP error {ulp_err:.4f} >= {limit:.1f}",
                )

    def _fail(
        self,
        inputs: SfuInput,
        actual: SfuOutput,
        pred: SfuPrediction,
        cycle: int,
        reason: str,
    ) -> None:
        raise AssertionError(
            f"{self.context} tx={self.checked + 1} cycle={cycle}: "
            f"{self._fmt_call(inputs)} {reason}: "
            f"got {self._hex(actual.result)} flags={actual.as_tuple()[1:]} "
            f"expected {self._hex(pred.bits)} "
            f"flags={(pred.is_nan, pred.is_inf, pred.is_div_zero, pred.exception)}"
        )

    def _fmt_call(self, inputs: SfuInput) -> str:
        op_name = SfuOp(inputs.opcode).name
        if inputs.op_c is None:
            return f"{op_name}({self._hex(inputs.op)})"
        return f"{op_name}(x={self._hex(inputs.op)}, c={self._hex(inputs.op_c)})"

    def _classify(self, bits: int) -> str:
        magnitude = bits & self.magnitude_mask
        if magnitude >= self.inf_mag:
            return "nan" if magnitude > self.inf_mag else "inf"
        if magnitude < self.min_normal:
            return "subnormal" if magnitude else "zero"
        return "normal"

    def _hex(self, bits: int) -> str:
        return f"0x{bits:0{self.hex_digits}X}"
