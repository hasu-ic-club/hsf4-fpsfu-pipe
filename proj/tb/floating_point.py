#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: floating_point.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.2
# VERSION DESCRIPTION: Add dual-operand c*exp(x) and c*SiLU(x) reference models
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (reused FP codec from
#                                        HSF3 and added SFU reference model)
# 1.1        O. Tsusaki    2026/12/19    Update to support more functions.
# 1.2        O. Tsusaki    2026/12/23    Add dual-operand c*exp(x) and
#                                        c*SiLU(x) reference models.
#-------------------------------------------------------------------------
# PURPOSE: Arbitrary-format floating-point codec and high-precision SFU
#          reference model for cocotb verification.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal, ROUND_FLOOR, localcontext
from enum import Enum, IntEnum
import math
import struct


# Working precision (decimal digits) for exact SFU mathematical evaluation
SFU_REF_DEC_PREC = 60


class FloatingPointRoundingMode(Enum):
    NEAREST_EVEN = 0
    TOWARD_ZERO = 1
    TOWARD_POSITIVE = 2
    TOWARD_NEGATIVE = 3


class SfuOp(IntEnum):
    """Logical SFU operation code (independent of per-DUV RTL pin encoding)."""

    EXP2 = 0
    SQRT = 1
    RCP = 2
    RSQRT = 3
    EXP = 4
    SILU = 5
    EXP_MUL = 6
    SILU_MUL = 7


@dataclass(frozen=True)
class SfuPrediction:
    """High-precision SFU reference prediction for a single (op, opcode)."""

    bits: int
    is_nan: int
    is_inf: int
    is_div_zero: int
    exact_match_required: bool
    exact_value: Decimal | None = None
    ulp_step: Decimal | None = None
    near_ovfl_boundary: bool = False
    near_ftz_boundary: bool = False
    result_sign: int = 0

    @property
    def exception(self) -> int:
        return int(bool(self.is_nan or self.is_inf or self.is_div_zero))


class FloatingPoint:
    """Arbitrary-precision IEEE-style binary floating-point codec (from HSF3)."""

    def __init__(self, M: int = 23, E: int = 8, data: int = 0):
        assert E > 0 and M > 0 and (E + M + 1) <= 64, (
            "Invalid floating point format specification."
        )

        self.M = M
        self.E = E

        self.EXPONENT_ALL_ONES_MASK = (1 << E) - 1
        self.MANTISSA_HIDDEN_BIT_MASK = 1 << M
        self.MANTISSA_ALL_ONES_MASK = (1 << M) - 1
        self.SIGN_BIT_MASK = 1 << (E + M)

        self.EXPONENT_BIAS = (1 << (E - 1)) - 1
        self.MAXIMUM_EXP = (1 << E) - 2 - self.EXPONENT_BIAS
        self.MINIMUM_EXP = 1 - self.EXPONENT_BIAS
        self.MINIMUM_SUBNORMALIZED_EXP = self.MINIMUM_EXP - M

        self.data = data

    def set_value(self, sign: int = 0, exponent: int = 0, mantissa: int = 0) -> None:
        self.data = (
            ((sign & 0x1) << (self.E + self.M))
            | ((exponent & self.EXPONENT_ALL_ONES_MASK) << self.M)
            | (mantissa & self.MANTISSA_ALL_ONES_MASK)
        )

    def set_binary(self, binary: int) -> None:
        self.data = binary

    def get_binary(self) -> int:
        return self.data

    def get_sign(self) -> int:
        return (self.data >> (self.E + self.M)) & 0x1

    def get_exponent(self) -> int:
        return (self.data >> self.M) & self.EXPONENT_ALL_ONES_MASK

    def get_mantissa(self) -> int:
        return self.data & self.MANTISSA_ALL_ONES_MASK

    def is_zero(self) -> bool:
        return self.get_exponent() == 0 and self.get_mantissa() == 0

    def is_sub_normalized(self) -> bool:
        return self.get_exponent() == 0 and self.get_mantissa() != 0

    def is_normalized(self) -> bool:
        exp = self.get_exponent()
        return exp != 0 and exp != self.EXPONENT_ALL_ONES_MASK

    def is_infinity(self) -> bool:
        return (
            self.get_exponent() == self.EXPONENT_ALL_ONES_MASK
            and self.get_mantissa() == 0
        )

    def is_nan(self) -> bool:
        return (
            self.get_exponent() == self.EXPONENT_ALL_ONES_MASK
            and self.get_mantissa() != 0
        )

    @staticmethod
    def ZERO(M: int, E: int, sign: int = 0) -> FloatingPoint:
        return FloatingPoint(M, E, 0 if sign == 0 else (1 << (M + E)))

    @staticmethod
    def INF(M: int, E: int, sign: int = 0) -> FloatingPoint:
        fp = FloatingPoint(M, E)
        fp.set_value(sign, fp.EXPONENT_ALL_ONES_MASK, 0)
        return fp

    @staticmethod
    def NaN(M: int, E: int) -> FloatingPoint:
        fp = FloatingPoint(M, E)
        fp.set_value(0, fp.EXPONENT_ALL_ONES_MASK, 1)
        return fp

    @staticmethod
    def MAX_FINITE(M: int, E: int, sign: int = 0) -> FloatingPoint:
        fp = FloatingPoint(M, E)
        fp.set_value(sign, fp.EXPONENT_ALL_ONES_MASK - 1, fp.MANTISSA_ALL_ONES_MASK)
        return fp

    @staticmethod
    def MIN_SUBNORMAL(M: int, E: int, sign: int = 0) -> FloatingPoint:
        fp = FloatingPoint(M, E)
        fp.set_value(sign, 0, 1)
        return fp

    @staticmethod
    def from_fp32(value: float) -> FloatingPoint:
        raw = struct.pack("!f", value)
        fp = FloatingPoint(23, 8)
        fp.set_binary(struct.unpack("!I", raw)[0])
        return fp

    def to_decimal(self) -> Decimal:
        """Convert finite floating-point encoding to exact Decimal value."""
        assert not self.is_nan() and not self.is_infinity(), (
            "Cannot convert NaN/Inf to finite Decimal"
        )
        if self.is_zero():
            return Decimal("-0") if self.get_sign() else Decimal("0")

        with localcontext() as ctx:
            ctx.prec = SFU_REF_DEC_PREC
            sign = Decimal(-1) if self.get_sign() else Decimal(1)
            if self.is_sub_normalized():
                exp_val = self.MINIMUM_EXP - self.M
                sig = Decimal(self.get_mantissa())
            else:
                exp_val = self.get_exponent() - self.EXPONENT_BIAS - self.M
                sig = Decimal(self.MANTISSA_HIDDEN_BIT_MASK | self.get_mantissa())
            return sign * sig * _pow2_decimal(exp_val)

    def to_float(self) -> float:
        if self.is_nan():
            return float("nan")
        if self.is_infinity():
            return float("-inf") if self.get_sign() else float("inf")
        if self.is_zero():
            return -0.0 if self.get_sign() else 0.0
        return float(self.to_decimal())

    @staticmethod
    def to_ordered_int(M: int, E: int, bits: int) -> int:
        """Map non-NaN IEEE encoding to monotonic integer order (1 step = 1 ULP)."""
        sign_bit = 1 << (E + M)
        mag_mask = sign_bit - 1
        mag = bits & mag_mask
        return -mag if (bits & sign_bit) else mag

    @staticmethod
    def sf_eval(
        M: int,
        E: int,
        bits: int,
        opcode: SfuOp | int,
        rounding_mode: FloatingPointRoundingMode = FloatingPointRoundingMode.NEAREST_EVEN,
        en_daz_ftz: bool = False,
    ) -> SfuPrediction:
        """Evaluate exact high-precision SFU reference for (op, opcode)."""
        op = SfuOp(opcode)
        x = FloatingPoint(M, E, bits)
        # DAZ masks subnormal inputs to signed zero before classification
        if en_daz_ftz and x.is_sub_normalized():
            x = FloatingPoint.ZERO(M, E, x.get_sign())

        special = _eval_sfu_special(x, op, rounding_mode, en_daz_ftz)
        if special is not None:
            return special

        if op == SfuOp.EXP2:
            return _eval_sfu_exp2(x, rounding_mode, en_daz_ftz)
        if op == SfuOp.EXP:
            return _eval_sfu_exp(x, rounding_mode, en_daz_ftz)
        if op == SfuOp.SILU:
            return _eval_sfu_silu(x, rounding_mode, en_daz_ftz)
        if op == SfuOp.SQRT:
            return _eval_sfu_sqrt(x, rounding_mode, en_daz_ftz)
        if op == SfuOp.RCP:
            return _eval_sfu_rcp(x, rounding_mode, en_daz_ftz)
        return _eval_sfu_rsqrt(x, rounding_mode, en_daz_ftz)

    @staticmethod
    def sf_eval_mul(
        M: int,
        E: int,
        op_x_bits: int,
        op_c_bits: int,
        opcode: SfuOp | int,
        rounding_mode: FloatingPointRoundingMode = FloatingPointRoundingMode.NEAREST_EVEN,
        en_daz_ftz: bool = False,
    ) -> SfuPrediction:
        """Evaluate exact high-precision SFU reference for c * f(x)."""
        op = SfuOp(opcode)
        assert op in (SfuOp.EXP_MUL, SfuOp.SILU_MUL), (
            f"sf_eval_mul requires EXP_MUL or SILU_MUL, got {op}"
        )
        x = FloatingPoint(M, E, op_x_bits)
        c = FloatingPoint(M, E, op_c_bits)

        # DAZ masks subnormal inputs to signed zero before classification
        if en_daz_ftz and x.is_sub_normalized():
            x = FloatingPoint.ZERO(M, E, x.get_sign())
        if en_daz_ftz and c.is_sub_normalized():
            c = FloatingPoint.ZERO(M, E, c.get_sign())

        special = _eval_sfu_mul_special(x, c, op)
        if special is not None:
            return special

        if op == SfuOp.EXP_MUL:
            return _eval_sfu_exp(x, rounding_mode, en_daz_ftz, c=c)
        return _eval_sfu_silu(x, rounding_mode, en_daz_ftz, c=c)


def _normalize_finite(fp: FloatingPoint) -> tuple[int, int, int]:
    """Normalize finite non-zero operand to (norm_mant, frac, unbiased_e)."""
    mant = fp.get_mantissa()
    exp_field = fp.get_exponent()
    if exp_field == 0:
        lz = (fp.M + 1) - mant.bit_length()
        norm_mant = mant << lz
        unbiased_e = fp.MINIMUM_EXP - lz
    else:
        norm_mant = fp.MANTISSA_HIDDEN_BIT_MASK | mant
        unbiased_e = exp_field - fp.EXPONENT_BIAS
    return norm_mant, norm_mant & fp.MANTISSA_ALL_ONES_MASK, unbiased_e


def _eval_sfu_mul_special(
    x: FloatingPoint,
    c: FloatingPoint,
    op: SfuOp,
) -> SfuPrediction | None:
    """Handle two-operand NaN, Inf, and Zero special cases for c * f(x)."""
    M, E = x.M, x.E
    sign_x = x.get_sign()
    sign_c = c.get_sign()
    is_silu = op == SfuOp.SILU_MUL
    result_sign = (sign_c ^ sign_x) if is_silu else sign_c

    if x.is_nan() or c.is_nan():
        return _pred_nan(M, E)

    if x.is_infinity():
        if sign_x == 0:
            # f(+Inf) = +Inf -> 0 * Inf = NaN, else Inf
            if c.is_zero():
                return _pred_nan(M, E)
            return _pred_inf(M, E, result_sign, div_zero=0)
        # f(-Inf) = 0 -> Inf * 0 = NaN, else 0
        if c.is_infinity():
            return _pred_nan(M, E)
        return _pred_zero(M, E, result_sign)

    if x.is_zero():
        if is_silu:
            if c.is_infinity():
                return _pred_nan(M, E)
            return _pred_zero(M, E, result_sign)
        # c * exp(+-0) == c exact (after DAZ)
        if c.is_infinity():
            return _pred_inf(M, E, sign_c, div_zero=0)
        if c.is_zero():
            return _pred_zero(M, E, sign_c)
        return SfuPrediction(
            bits=c.get_binary(),
            is_nan=0,
            is_inf=0,
            is_div_zero=0,
            exact_match_required=True,
            result_sign=sign_c,
        )

    if c.is_infinity():
        return _pred_inf(M, E, result_sign, div_zero=0)
    if c.is_zero():
        return _pred_zero(M, E, result_sign)

    return None


def _eval_sfu_special(
    x: FloatingPoint,
    op: SfuOp,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction | None:
    """Handle NaN, Inf, Zero, and negative-domain special cases."""
    M, E = x.M, x.E
    sign_x = x.get_sign()

    if x.is_nan():
        return _pred_nan(M, E)

    if x.is_infinity():
        if op in (SfuOp.EXP2, SfuOp.EXP):
            if sign_x == 0:
                return _pred_inf(M, E, 0, div_zero=0)
            return _pred_zero(M, E, 0)
        if op == SfuOp.SILU:
            if sign_x == 0:
                return _pred_inf(M, E, 0, div_zero=0)
            return _pred_zero(M, E, 1)
        if op == SfuOp.SQRT:
            if sign_x == 0:
                return _pred_inf(M, E, 0, div_zero=0)
            return _pred_nan(M, E)
        if op == SfuOp.RCP:
            return _pred_zero(M, E, sign_x)
        if sign_x == 0:
            return _pred_zero(M, E, 0)
        return _pred_nan(M, E)

    if x.is_zero():
        if op in (SfuOp.EXP2, SfuOp.EXP):
            return _round_pow2_exact(M, E, 0, 0, rounding_mode, en_daz_ftz)
        if op in (SfuOp.SQRT, SfuOp.SILU):
            return _pred_zero(M, E, sign_x)
        return _pred_inf(M, E, sign_x, div_zero=1)

    if op in (SfuOp.SQRT, SfuOp.RSQRT) and sign_x == 1:
        return _pred_nan(M, E)

    return None


def _eval_sfu_exp2(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for 2^x."""
    M, E = x.M, x.E
    sign_x = x.get_sign()
    norm_mant, _, unbiased_e = _normalize_finite(x)

    if _is_exact_integer(norm_mant, unbiased_e, M):
        int_val = _exact_integer_value(sign_x, norm_mant, unbiased_e, M)
        return _round_pow2_exact(M, E, 0, int_val, rounding_mode, en_daz_ftz)

    with localcontext() as ctx:
        ctx.prec = SFU_REF_DEC_PREC
        ovfl_lim = Decimal(x.MAXIMUM_EXP + 4)
        udfl_lim = Decimal(x.MINIMUM_SUBNORMALIZED_EXP - 4)

        x_dec = x.to_decimal()
        if x_dec > ovfl_lim:
            return _pred_overflow(M, E, 0, rounding_mode)
        if x_dec < udfl_lim:
            return _pred_underflow(M, E, 0, rounding_mode, en_daz_ftz)

        y_abs = (x_dec * Decimal(2).ln()).exp()
        return _pack_positive_decimal(M, E, 0, y_abs, rounding_mode, en_daz_ftz)


def _eval_sfu_exp(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
    c: FloatingPoint | None = None,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for c * e^x (defaults to c = 1)."""
    M, E = x.M, x.E
    sign_x = x.get_sign()
    _, _, unbiased_e = _normalize_finite(x)
    if c is None:
        c_sign, c_frac, c_exp = 0, 0, 0
    else:
        c_sign = c.get_sign()
        _, c_frac, c_exp = _normalize_finite(c)

    with localcontext() as ctx:
        ctx.prec = max(SFU_REF_DEC_PREC, 80)
        ovfl_delta = x.MAXIMUM_EXP - c_exp + 4
        udfl_delta = x.MINIMUM_SUBNORMALIZED_EXP - c_exp - 4
        sat_exp_bound = max(abs(ovfl_delta), abs(udfl_delta), 4).bit_length() + 1

        if unbiased_e >= sat_exp_bound:
            if sign_x == 0:
                return _pred_overflow(M, E, c_sign, rounding_mode)
            return _pred_underflow(M, E, c_sign, rounding_mode, en_daz_ftz)

        ln2 = Decimal(2).ln()
        z_dec = x.to_decimal() / ln2

        if z_dec > Decimal(ovfl_delta):
            return _pred_overflow(M, E, c_sign, rounding_mode)
        if z_dec < Decimal(udfl_delta):
            return _pred_underflow(M, E, c_sign, rounding_mode, en_daz_ftz)

        n_int = int(z_dec.to_integral_value(rounding=ROUND_FLOOR))
        r_dec = z_dec - Decimal(n_int)
        c_mantissa = Decimal(1) + Decimal(c_frac) / Decimal(1 << M)
        g_val = c_mantissa * (r_dec * ln2).exp()
        return _pack_factored_decimal(
            M, E, c_sign, g_val, c_exp + n_int, rounding_mode, en_daz_ftz
        )


def _eval_sfu_silu(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
    c: FloatingPoint | None = None,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for c * SiLU(x) (defaults to c = 1)."""
    M, E = x.M, x.E
    sign_x = x.get_sign()
    _, frac, unbiased_e = _normalize_finite(x)
    if c is None:
        c_sign, c_frac, c_exp = 0, 0, 0
    else:
        c_sign = c.get_sign()
        _, c_frac, c_exp = _normalize_finite(c)
    result_sign = c_sign ^ sign_x

    with localcontext() as ctx:
        ctx.prec = max(SFU_REF_DEC_PREC, 80)
        x_mantissa = Decimal(1) + Decimal(frac) / Decimal(1 << M)
        c_mantissa = Decimal(1) + Decimal(c_frac) / Decimal(1 << M)
        xc_mantissa = x_mantissa * c_mantissa
        xc_exp = unbiased_e + c_exp

        udfl_margin = xc_exp - x.MINIMUM_SUBNORMALIZED_EXP + 8
        sat_exp_bound = max(
            abs(x.MAXIMUM_EXP) + 4,
            abs(x.MINIMUM_SUBNORMALIZED_EXP) + 4,
            abs(udfl_margin),
            M + 8,
        ).bit_length() + 2

        if unbiased_e >= sat_exp_bound:
            if sign_x == 0:
                g_val = xc_mantissa * (Decimal(1) - Decimal("1e-35"))
                return _pack_factored_decimal(
                    M, E, result_sign, g_val, xc_exp, rounding_mode, en_daz_ftz
                )
            return _pred_underflow(M, E, result_sign, rounding_mode, en_daz_ftz)

        if unbiased_e < -(M + 40):
            tiny_delta = Decimal("1e-35")
            denom = Decimal(2) - tiny_delta if sign_x == 0 else Decimal(2) + tiny_delta
            return _pack_factored_decimal(
                M, E, result_sign, xc_mantissa / denom, xc_exp, rounding_mode, en_daz_ftz
            )

        ln2 = Decimal(2).ln()
        x_abs = x_mantissa * _pow2_decimal(unbiased_e)
        z_abs = x_abs / ln2

        if sign_x == 0:
            if z_abs > Decimal(M + 60):
                g_val = xc_mantissa * (Decimal(1) - Decimal("1e-35"))
                return _pack_factored_decimal(
                    M, E, result_sign, g_val, xc_exp, rounding_mode, en_daz_ftz
                )
            denom = Decimal(1) + (-x_abs).exp()
            return _pack_factored_decimal(
                M, E, result_sign, xc_mantissa / denom, xc_exp, rounding_mode, en_daz_ftz
            )

        if z_abs > Decimal(udfl_margin):
            return _pred_underflow(M, E, result_sign, rounding_mode, en_daz_ftz)

        n_int = int(z_abs.to_integral_value(rounding=ROUND_FLOOR))
        r_dec = z_abs - Decimal(n_int)
        exp_frac = (r_dec * ln2).exp()
        denom_scaled = (
            exp_frac if n_int > (M + 80) else (_pow2_decimal(-n_int) + exp_frac)
        )
        return _pack_factored_decimal(
            M,
            E,
            result_sign,
            xc_mantissa / denom_scaled,
            xc_exp - n_int,
            rounding_mode,
            en_daz_ftz,
        )


def _eval_sfu_sqrt(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for sqrt(x)."""
    M, E = x.M, x.E
    _, frac, unbiased_e = _normalize_finite(x)
    if frac == 0 and (unbiased_e & 1) == 0:
        return _round_pow2_exact(
            M, E, 0, unbiased_e // 2, rounding_mode, en_daz_ftz
        )

    with localcontext() as ctx:
        ctx.prec = SFU_REF_DEC_PREC
        one_plus_f = Decimal(1) + Decimal(frac) / Decimal(1 << M)
        base_e = unbiased_e >> 1
        g_val = (Decimal(2) * one_plus_f).sqrt() if (unbiased_e & 1) else one_plus_f.sqrt()
        return _pack_factored_decimal(
            M, E, 0, g_val, base_e, rounding_mode, en_daz_ftz
        )


def _eval_sfu_rcp(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for 1 / x."""
    M, E = x.M, x.E
    sign_x = x.get_sign()
    _, frac, unbiased_e = _normalize_finite(x)
    if frac == 0:
        return _round_pow2_exact(
            M, E, sign_x, -unbiased_e, rounding_mode, en_daz_ftz
        )

    with localcontext() as ctx:
        ctx.prec = SFU_REF_DEC_PREC
        one_plus_f = Decimal(1) + Decimal(frac) / Decimal(1 << M)
        g_val = Decimal(2) / one_plus_f
        return _pack_factored_decimal(
            M, E, sign_x, g_val, -unbiased_e - 1, rounding_mode, en_daz_ftz
        )


def _eval_sfu_rsqrt(
    x: FloatingPoint,
    rounding_mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Evaluate exact high-precision reference for 1 / sqrt(x)."""
    M, E = x.M, x.E
    _, frac, unbiased_e = _normalize_finite(x)
    if frac == 0 and (unbiased_e & 1) == 0:
        return _round_pow2_exact(
            M, E, 0, -(unbiased_e // 2), rounding_mode, en_daz_ftz
        )

    with localcontext() as ctx:
        ctx.prec = SFU_REF_DEC_PREC
        one_plus_f = Decimal(1) + Decimal(frac) / Decimal(1 << M)
        base_e = -(unbiased_e >> 1) - 1
        g_val = (
            Decimal(2).sqrt() / one_plus_f.sqrt()
            if (unbiased_e & 1)
            else Decimal(2) / one_plus_f.sqrt()
        )
        return _pack_factored_decimal(
            M, E, 0, g_val, base_e, rounding_mode, en_daz_ftz
        )


def _pow2_decimal(exp_val: int) -> Decimal:
    """Compute exact 2^exp_val in current Decimal context."""
    if exp_val >= 0:
        return Decimal(1 << exp_val)
    return Decimal(1) / Decimal(1 << (-exp_val))


def _is_exact_integer(norm_mant: int, unbiased_e: int, M: int) -> bool:
    """Return True if 2^unbiased_e * (norm_mant / 2^M) is an exact integer."""
    if unbiased_e < 0:
        return False
    if unbiased_e >= M:
        return True
    frac_bits = M - unbiased_e
    return (norm_mant & ((1 << frac_bits) - 1)) == 0


def _exact_integer_value(sign: int, norm_mant: int, unbiased_e: int, M: int) -> int:
    """Return signed integer value when _is_exact_integer is True."""
    if unbiased_e >= M:
        mag = norm_mant << (unbiased_e - M)
    else:
        mag = norm_mant >> (M - unbiased_e)
    return -mag if sign else mag


def _ovfl_to_inf(sign: int, mode: FloatingPointRoundingMode) -> bool:
    return (
        mode == FloatingPointRoundingMode.NEAREST_EVEN
        or (mode == FloatingPointRoundingMode.TOWARD_POSITIVE and sign == 0)
        or (mode == FloatingPointRoundingMode.TOWARD_NEGATIVE and sign == 1)
    )


def _udfl_to_min_subnormal(sign: int, mode: FloatingPointRoundingMode) -> bool:
    return (
        (mode == FloatingPointRoundingMode.TOWARD_POSITIVE and sign == 0)
        or (mode == FloatingPointRoundingMode.TOWARD_NEGATIVE and sign == 1)
    )


def _pred_nan(M: int, E: int) -> SfuPrediction:
    return SfuPrediction(
        bits=FloatingPoint.NaN(M, E).get_binary(),
        is_nan=1,
        is_inf=0,
        is_div_zero=0,
        exact_match_required=True,
    )


def _pred_inf(M: int, E: int, sign: int, div_zero: int = 0) -> SfuPrediction:
    return SfuPrediction(
        bits=FloatingPoint.INF(M, E, sign).get_binary(),
        is_nan=0,
        is_inf=1,
        is_div_zero=div_zero,
        exact_match_required=True,
        result_sign=sign,
    )


def _pred_zero(M: int, E: int, sign: int) -> SfuPrediction:
    return SfuPrediction(
        bits=FloatingPoint.ZERO(M, E, sign).get_binary(),
        is_nan=0,
        is_inf=0,
        is_div_zero=0,
        exact_match_required=True,
        result_sign=sign,
    )


def _pred_overflow(
    M: int,
    E: int,
    sign: int,
    mode: FloatingPointRoundingMode,
    near_boundary: bool = False,
) -> SfuPrediction:
    if _ovfl_to_inf(sign, mode):
        return SfuPrediction(
            bits=FloatingPoint.INF(M, E, sign).get_binary(),
            is_nan=0,
            is_inf=1,
            is_div_zero=0,
            exact_match_required=not near_boundary,
            near_ovfl_boundary=near_boundary,
            result_sign=sign,
        )
    return SfuPrediction(
        bits=FloatingPoint.MAX_FINITE(M, E, sign).get_binary(),
        is_nan=0,
        is_inf=0,
        is_div_zero=0,
        exact_match_required=not near_boundary,
        near_ovfl_boundary=near_boundary,
        result_sign=sign,
    )


def _pred_underflow(
    M: int,
    E: int,
    sign: int,
    mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
    near_ftz_boundary: bool = False,
) -> SfuPrediction:
    if not en_daz_ftz and _udfl_to_min_subnormal(sign, mode):
        bits = FloatingPoint.MIN_SUBNORMAL(M, E, sign).get_binary()
    else:
        bits = FloatingPoint.ZERO(M, E, sign).get_binary()
    return SfuPrediction(
        bits=bits,
        is_nan=0,
        is_inf=0,
        is_div_zero=0,
        exact_match_required=not near_ftz_boundary,
        near_ftz_boundary=near_ftz_boundary,
        result_sign=sign,
    )


def _round_pow2_exact(
    M: int,
    E: int,
    sign: int,
    exp_val: int,
    mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Encode exact (-1)^sign * 2^exp_val (handles normal, subnormal, E = 1, ovfl/udfl)."""
    fp = FloatingPoint(M, E)
    if exp_val > fp.MAXIMUM_EXP:
        return _pred_overflow(M, E, sign, mode)
    if exp_val >= fp.MINIMUM_EXP:
        fp.set_value(sign, exp_val + fp.EXPONENT_BIAS, 0)
        return SfuPrediction(
            bits=fp.get_binary(),
            is_nan=0,
            is_inf=0,
            is_div_zero=0,
            exact_match_required=True,
            result_sign=sign,
        )
    if en_daz_ftz:
        return _pred_zero(M, E, sign)
    if exp_val >= fp.MINIMUM_SUBNORMALIZED_EXP:
        shift = fp.MINIMUM_EXP - exp_val
        fp.set_value(sign, 0, fp.MANTISSA_HIDDEN_BIT_MASK >> shift)
        return SfuPrediction(
            bits=fp.get_binary(),
            is_nan=0,
            is_inf=0,
            is_div_zero=0,
            exact_match_required=True,
            result_sign=sign,
        )
    # Exact non-zero power of two smaller than min_subnormal
    return _pred_underflow(M, E, sign, mode, en_daz_ftz)


def _pack_positive_decimal(
    M: int,
    E: int,
    sign: int,
    y_abs: Decimal,
    mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Factor positive finite Decimal into g in [1, 2) * 2^e and pack."""
    # Estimate floor(log2(y_abs)) via natural log, then adjust to [1, 2)
    e_est = int(math.floor(float(y_abs.ln() / Decimal(2).ln())))
    g_val = y_abs * _pow2_decimal(-e_est)
    while g_val >= Decimal(2):
        g_val /= Decimal(2)
        e_est += 1
    while g_val < Decimal(1):
        g_val *= Decimal(2)
        e_est -= 1
    return _pack_factored_decimal(M, E, sign, g_val, e_est, mode, en_daz_ftz)


def _round_decimal_int(
    scaled: Decimal,
    sign: int,
    mode: FloatingPointRoundingMode,
) -> int:
    """Round positive Decimal `scaled` to integer according to IEEE 754 mode."""
    floor_int = int(scaled)
    frac = scaled - Decimal(floor_int)
    if frac == Decimal(0):
        return floor_int
    if mode == FloatingPointRoundingMode.NEAREST_EVEN:
        half = Decimal("0.5")
        if frac > half or (frac == half and (floor_int & 1) == 1):
            return floor_int + 1
        return floor_int
    if mode == FloatingPointRoundingMode.TOWARD_ZERO:
        return floor_int
    if mode == FloatingPointRoundingMode.TOWARD_POSITIVE:
        return floor_int + (1 if sign == 0 else 0)
    if mode == FloatingPointRoundingMode.TOWARD_NEGATIVE:
        return floor_int + (1 if sign == 1 else 0)
    raise ValueError(f"Unsupported rounding mode: {mode}")


def _pack_factored_decimal(
    M: int,
    E: int,
    sign: int,
    g_val: Decimal,
    exp_val: int,
    mode: FloatingPointRoundingMode,
    en_daz_ftz: bool,
) -> SfuPrediction:
    """Round and pack (-1)^sign * g_val * 2^exp_val (g_val in [1, 2))."""
    fp = FloatingPoint(M, E)

    # Normalize g_val strictly into [1, 2)
    while g_val >= Decimal(2):
        g_val /= Decimal(2)
        exp_val += 1
    while g_val < Decimal(1):
        g_val *= Decimal(2)
        exp_val -= 1

    # Overflow check (allow 0.5 ULP margin at overflow boundary)
    max_exp_ulp_scale = Decimal(1 << M)
    if exp_val > fp.MAXIMUM_EXP:
        near_ovfl = (
            exp_val == fp.MAXIMUM_EXP + 1
            and (g_val - Decimal(1)) * max_exp_ulp_scale < Decimal("0.5")
        )
        return _pred_overflow(M, E, sign, mode, near_boundary=near_ovfl)

    # FTZ mode: flush any result with exp_val < MINIMUM_EXP to signed zero
    if en_daz_ftz and exp_val < fp.MINIMUM_EXP:
        near_ftz = (
            exp_val == fp.MINIMUM_EXP - 1
            and (Decimal(2) - g_val) * max_exp_ulp_scale < Decimal("0.5")
        )
        return _pred_underflow(
            M, E, sign, mode, en_daz_ftz=True, near_ftz_boundary=near_ftz
        )

    # Underflow below subnormal range
    if exp_val < fp.MINIMUM_SUBNORMALIZED_EXP - 1:
        return _pred_underflow(M, E, sign, mode, en_daz_ftz)

    exact_val = (Decimal(-1) if sign else Decimal(1)) * g_val * _pow2_decimal(exp_val)

    # Normal range vs subnormal range
    if exp_val >= fp.MINIMUM_EXP:
        scaled = g_val * Decimal(1 << M)
        rounded = _round_decimal_int(scaled, sign, mode)
        out_exp = exp_val
        if rounded >= (1 << (M + 1)):
            rounded >>= 1
            out_exp += 1
        # Use upper binade ULP when directed/RNE rounding crosses 2^(exp_val+1) within 0.5 ULP
        if out_exp > exp_val and (Decimal(2) - g_val) * max_exp_ulp_scale < Decimal("0.5"):
            ulp_step = _pow2_decimal(out_exp - M)
        else:
            ulp_step = _pow2_decimal(exp_val - M)

        near_ovfl = (
            exp_val == fp.MAXIMUM_EXP
            and (Decimal(2) - g_val) * max_exp_ulp_scale < Decimal("1.0")
        )
        if out_exp > fp.MAXIMUM_EXP:
            return _pred_overflow(M, E, sign, mode, near_boundary=near_ovfl)

        near_ftz = (
            en_daz_ftz
            and exp_val == fp.MINIMUM_EXP
            and (g_val - Decimal(1)) * max_exp_ulp_scale < Decimal("0.5")
        )
        fp.set_value(sign, out_exp + fp.EXPONENT_BIAS, rounded & fp.MANTISSA_ALL_ONES_MASK)
        return SfuPrediction(
            bits=fp.get_binary(),
            is_nan=0,
            is_inf=0,
            is_div_zero=0,
            exact_match_required=False,
            exact_value=exact_val,
            ulp_step=ulp_step,
            near_ovfl_boundary=near_ovfl,
            near_ftz_boundary=near_ftz,
            result_sign=sign,
        )

    # Subnormal range (non-FTZ)
    ulp_step = _pow2_decimal(fp.MINIMUM_SUBNORMALIZED_EXP)
    sub_shift = fp.MINIMUM_EXP - exp_val
    scaled = g_val * _pow2_decimal(M - sub_shift)
    rounded = _round_decimal_int(scaled, sign, mode)

    if rounded >= (1 << M):
        # Subnormal rounds up to minimum normal (or overflows when E = 1)
        if fp.MINIMUM_EXP > fp.MAXIMUM_EXP:
            near_ovfl = (Decimal(1 << M) - scaled) < Decimal("1.0")
            return _pred_overflow(M, E, sign, mode, near_boundary=near_ovfl)
        fp.set_value(sign, 1, 0)
    else:
        fp.set_value(sign, 0, rounded)

    near_ovfl = (
        fp.MINIMUM_EXP > fp.MAXIMUM_EXP
        and (Decimal(1 << M) - scaled) < Decimal("1.0")
    )
    return SfuPrediction(
        bits=fp.get_binary(),
        is_nan=0,
        is_inf=0,
        is_div_zero=0,
        exact_match_required=False,
        exact_value=exact_val,
        ulp_step=ulp_step,
        near_ovfl_boundary=near_ovfl,
        result_sign=sign,
    )
