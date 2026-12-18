#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#
# Licensed under the Solderpad Hardware License v 2.1 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# https://solderpad.org/licenses/SHL-2.1/
#-------------------------------------------------------------------------
# FILE NAME: gen_lut.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 0.1
# VERSION DESCRIPTION: First Edition
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 0.1        O. Tsusaki    2026/12/16    First Edition
#-------------------------------------------------------------------------
# PURPOSE: Script to generate Minimax (Remez) LUT coefficient.
#          This script can also evaluate the bit-accurate error of the LUT,
#          and export the HDL packages for hsf4_fpsfu_pipe.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

import argparse
from dataclasses import dataclass
from decimal import Decimal, getcontext
from enum import IntEnum
from pathlib import Path
import sys
from typing import Callable

# LICENSE for generated verilog files
LICENSE : str = "\n".join([ 
    "// Copyright 2025-2026 Hasunosora IC Design Club",
    "// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1",
    "//",
    "// Licensed under the Solderpad Hardware License v 2.1 (the \"License\");",
    "// you may not use this file except in compliance with the License, or,",
    "// at your option, the Apache License version 2.0.",
    "// You may obtain a copy of the License at",
    "// https://solderpad.org/licenses/SHL-2.1/"
])

# High-precision arithmetic context for exact reference & Remez fitting
getcontext().prec = 50

DEC_ZERO = Decimal(0)
DEC_HALF = Decimal("0.5")
DEC_ONE = Decimal(1)
DEC_TWO = Decimal(2)
DEC_LN2 = DEC_TWO.ln()
DEC_SQRT2 = DEC_TWO.sqrt()

MIN_MANTISSA_WIDTH = 1
MAX_MANTISSA_WIDTH = 23
DEFAULT_GUARD_BITS = 4
MIN_GUARD_BITS = 4


class PolyType(IntEnum):
    """Polynomial approximation degree matching RTL lut_poly_type_e."""

    AUTO = 0
    LINEAR = 1
    QUADRATIC = 2


class CurveId(IntEnum):
    """6-curve prefix-packed LUT layout (4 * (2 ^ k) total entries).

    For k >= 2, rsqrt_even and rsqrt_odd use a non-uniform split at u = 0.5:
      00   + k bits     : RCP        [0.0, 1.0), 2 ^ k       entries (k_eff = k)
      010  + (k-1) bits : RSQRT_EVEN [0.0, 0.5), 2 ^ (k - 1) entries (k_eff = k)
      011  + (k-1) bits : RSQRT_ODD  [0.0, 0.5), 2 ^ (k - 1) entries (k_eff = k)
      1000 + (k-2) bits : RSQRT_EVEN [0.5, 1.0), 2 ^ (k - 2) entries (k_eff = k - 1)
      1001 + (k-2) bits : RSQRT_ODD  [0.5, 1.0), 2 ^ (k - 2) entries (k_eff = k - 1)
      101  + (k-1) bits : EXP2       [0.0, 1.0), 2 ^ (k - 1) entries (k_eff = k - 1)
      110  + (k-1) bits : SQRT_EVEN  [0.0, 1.0), 2 ^ (k - 1) entries (k_eff = k - 1)
      111  + (k-1) bits : SQRT_ODD   [0.0, 1.0), 2 ^ (k - 1) entries (k_eff = k - 1)
    """

    RCP = 0         # g(u) = 2 / (1 + u)
    RSQRT_EVEN = 1  # g(u) = 2 / sqrt(1 + u)
    RSQRT_ODD = 2   # g(u) = sqrt(2) / sqrt(1 + u)
    EXP2 = 3        # g(u) = 2 ^ u
    SQRT_EVEN = 4   # g(u) = sqrt(1 + u)
    SQRT_ODD = 5    # g(u) = sqrt(2 * (1 + u))


CURVE_NAMES: dict[CurveId, str] = {
    CurveId.RCP: "rcp",
    CurveId.RSQRT_EVEN: "rsqrt_even",
    CurveId.RSQRT_ODD: "rsqrt_odd",
    CurveId.EXP2: "exp2",
    CurveId.SQRT_EVEN: "sqrt_even",
    CurveId.SQRT_ODD: "sqrt_odd",
}


@dataclass(frozen=True)
class LutRegion:
    """Contiguous ROM address region for one curve sub-domain."""

    curve: CurveId
    u_start: Decimal    # Sub-domain start in [0, 1)
    depth_shift: int    # 0 for full-depth (k_eff = k), 1 for half-depth (k_eff = k - 1)
    entry_count: int    # Number of ROM entries in this region


# This is for HSF4 built-in LUT 
@dataclass(frozen=True)
class TierSpec:
    """Built-in LUT tier specification covering a range of MANTISSA_WIDTH."""

    tier_id: int
    name: str
    min_mantissa: int
    max_mantissa: int
    depth_exp2: int
    poly_type: PolyType
    guard_bits: int = DEFAULT_GUARD_BITS


BUILTIN_TIERS: tuple[TierSpec, ...] = (
    TierSpec(
        tier_id=0,
        name="TIER0",
        min_mantissa=1,
        max_mantissa=7,
        depth_exp2=4,
        poly_type=PolyType.LINEAR,
    ),
    TierSpec(
        tier_id=1,
        name="TIER1",
        min_mantissa=8,
        max_mantissa=11,
        depth_exp2=6,
        poly_type=PolyType.LINEAR,
    ),
    TierSpec(
        tier_id=2,
        name="TIER2",
        min_mantissa=12,
        max_mantissa=23,
        depth_exp2=7,
        poly_type=PolyType.QUADRATIC,
    ),
)


@dataclass(frozen=True)
class LutGeometry:
    """LUT and datapath bit widths shared with RTL."""

    mantissa_width: int  # Target floating-point mantissa width M
    depth_exp2: int      # Base segment index width k
    poly_type: PolyType  # Polynomial degree (LINEAR or QUADRATIC)
    guard_bits: int      # Internal fractional guard bits G

    frac_width: int      # Internal fractional width W_F = M + G
    addr_width: int      # LUT address width = 2 + k
    total_entries: int   # Total LUT entries = 4 * (2 ^ k)

    delta_width: int     # Centered residual width (signed)
    sq_in_width: int     # Truncated squarer input width (0 when LINEAR)
    sq_out_width: int    # Truncated squarer output width (0 when LINEAR)

    c0_width: int        # Constant coeff c0 width (unsigned Q0.W_F)
    c1_frac_width: int   # Linear coeff c1 fractional width F1
    c1_width: int        # Linear coeff c1 total width (signed Q3.F1)
    c2_frac_width: int   # Quadratic coeff c2 fractional width F2 (0 when LINEAR)
    c2_width: int        # Quadratic coeff c2 total width (signed Q3.F2; 0 when LINEAR)
    data_width: int      # Packed LUT word width = c0 + c1 + c2


@dataclass(frozen=True)
class QuantizedEntry:
    """Quantized fixed-point polynomial coefficients for a single segment."""

    curve: CurveId
    segment: int
    c0_u: int   # Unsigned Q0.W_F representing (c0 - 1.0) * (2 ^ W_F)
    c1_s: int   # Signed Q3.F1 representing (2 ^ shift) * c1 * (2 ^ F1)
    c2_s: int   # Signed Q3.F2 representing (4 ^ shift) * c2 * (2 ^ F2) (0 when LINEAR)
    packed: int


@dataclass(frozen=True)
class CurveErrorStats:
    """Bit-accurate error statistics for one normalized curve."""

    curve: CurveId
    max_pre_round_ulp: float
    max_rne_ulp: float
    max_directed_ulp: float
    rne_exact_rate: float
    worst_u: float
    samples: int


def select_builtin_tier(mantissa_width: int) -> TierSpec:
    """Return the built-in LUT tier for a given MANTISSA_WIDTH."""
    if not (MIN_MANTISSA_WIDTH <= mantissa_width <= MAX_MANTISSA_WIDTH):
        raise ValueError(
            f"MANTISSA_WIDTH must be in [{MIN_MANTISSA_WIDTH}, {MAX_MANTISSA_WIDTH}], "
            f"got {mantissa_width}"
        )
    for tier in BUILTIN_TIERS:
        if tier.min_mantissa <= mantissa_width <= tier.max_mantissa:
            return tier
    raise ValueError(f"No built-in tier covers MANTISSA_WIDTH={mantissa_width}")


def compute_lut_geometry(
    mantissa_width: int,
    depth_exp2: int = 0,
    poly_type: PolyType = PolyType.AUTO,
    guard_bits: int = DEFAULT_GUARD_BITS,
) -> LutGeometry:
    """Compute exact LUT and datapath bit widths matching hsf4_typedef_pkg."""
    tier = select_builtin_tier(mantissa_width)
    eff_k = tier.depth_exp2 if depth_exp2 == 0 else depth_exp2
    eff_poly = tier.poly_type if poly_type == PolyType.AUTO else poly_type
    eff_guard = guard_bits

    if not (1 <= eff_k <= 12):
        raise ValueError(f"depth_exp2 must be in [1, 12], got {eff_k}")
    if eff_poly not in (PolyType.LINEAR, PolyType.QUADRATIC):
        raise ValueError(f"Unsupported poly_type: {eff_poly}")
    if eff_guard < MIN_GUARD_BITS:
        raise ValueError(
            f"guard_bits must be >= {MIN_GUARD_BITS}, got {eff_guard}"
        )

    frac_width = mantissa_width + eff_guard
    addr_width = 2 + eff_k
    total_entries = 4 * (1 << eff_k)

    # Cap delta width at 18 bits when G == 4
    if guard_bits == DEFAULT_GUARD_BITS and (frac_width - eff_k) > 18:
        delta_width = 18
    else:
        delta_width = max(frac_width - eff_k - 1, 2)

    # Truncated squarer widths (quadratic mode only)
    sq_in_width = (
        min(delta_width, max(frac_width - 2 * eff_k + 1, 4))
        if eff_poly == PolyType.QUADRATIC
        else 0
    )
    sq_out_width = (
        max(frac_width - 2 * eff_k, 4)
        if eff_poly == PolyType.QUADRATIC
        else 0
    )

    c0_width = frac_width
    c1_frac_width = max(frac_width - eff_k - 1, 1)
    c1_width = c1_frac_width + 3  # Signed Q3.F1 in [-4, 4) (pre-scaled for half-depth curves)

    if eff_poly == PolyType.QUADRATIC:
        c2_frac_width = max(frac_width - 2 * eff_k - 2, 1)
        c2_width = c2_frac_width + 3  # Signed Q3.F2 in [-4, 4) (negative for sqrt)
    else:
        c2_frac_width = 0
        c2_width = 0

    data_width = c0_width + c1_width + c2_width
    return LutGeometry(
        mantissa_width=mantissa_width,
        depth_exp2=eff_k,
        poly_type=eff_poly,
        guard_bits=eff_guard,
        frac_width=frac_width,
        addr_width=addr_width,
        total_entries=total_entries,
        delta_width=delta_width,
        sq_in_width=sq_in_width,
        sq_out_width=sq_out_width,
        c0_width=c0_width,
        c1_frac_width=c1_frac_width,
        c1_width=c1_width,
        c2_frac_width=c2_frac_width,
        c2_width=c2_width,
        data_width=data_width,
    )


def build_lut_regions(geom: LutGeometry) -> tuple[LutRegion, ...]:
    """Return ordered ROM address regions matching RTL prefix packing."""
    k = geom.depth_exp2
    full_cnt = 1 << k
    half_cnt = 1 << (k - 1)

    if k >= 2:
        quarter_cnt = 1 << (k - 2)
        return (
            LutRegion(CurveId.RCP, DEC_ZERO, 0, full_cnt),
            LutRegion(CurveId.RSQRT_EVEN, DEC_ZERO, 0, half_cnt),
            LutRegion(CurveId.RSQRT_ODD, DEC_ZERO, 0, half_cnt),
            LutRegion(CurveId.RSQRT_EVEN, DEC_HALF, 1, quarter_cnt),
            LutRegion(CurveId.RSQRT_ODD, DEC_HALF, 1, quarter_cnt),
            LutRegion(CurveId.EXP2, DEC_ZERO, 1, half_cnt),
            LutRegion(CurveId.SQRT_EVEN, DEC_ZERO, 1, half_cnt),
            LutRegion(CurveId.SQRT_ODD, DEC_ZERO, 1, half_cnt),
        )

    # Fallback uniform layout for k == 1 (8 total entries)
    return (
        LutRegion(CurveId.RCP, DEC_ZERO, 0, full_cnt),
        LutRegion(CurveId.RSQRT_EVEN, DEC_ZERO, 0, full_cnt),
        LutRegion(CurveId.RSQRT_ODD, DEC_ZERO, 1, half_cnt),
        LutRegion(CurveId.EXP2, DEC_ZERO, 1, half_cnt),
        LutRegion(CurveId.SQRT_EVEN, DEC_ZERO, 1, half_cnt),
        LutRegion(CurveId.SQRT_ODD, DEC_ZERO, 1, half_cnt),
    )


def eval_curve(curve: CurveId, u: Decimal) -> Decimal:
    """Evaluate exact target function g(u) on u in [0, 1]."""
    one_plus_u = DEC_ONE + u
    if curve == CurveId.RCP:
        return DEC_TWO / one_plus_u
    if curve == CurveId.RSQRT_EVEN:
        return DEC_TWO / one_plus_u.sqrt()
    if curve == CurveId.RSQRT_ODD:
        return DEC_SQRT2 / one_plus_u.sqrt()
    if curve == CurveId.EXP2:
        return (u * DEC_LN2).exp()
    if curve == CurveId.SQRT_EVEN:
        return one_plus_u.sqrt()
    if curve == CurveId.SQRT_ODD:
        return DEC_SQRT2 * one_plus_u.sqrt()
    raise ValueError(f"Unknown curve: {curve}")


def eval_curve_deriv(curve: CurveId, u: Decimal) -> Decimal:
    """Evaluate exact first derivative g'(u) on u in [0, 1]."""
    one_plus_u = DEC_ONE + u
    if curve == CurveId.RCP:
        return -DEC_TWO / (one_plus_u * one_plus_u)
    if curve == CurveId.RSQRT_EVEN:
        return -DEC_ONE / (one_plus_u * one_plus_u.sqrt())
    if curve == CurveId.RSQRT_ODD:
        return -(DEC_SQRT2 * DEC_HALF) / (one_plus_u * one_plus_u.sqrt())
    if curve == CurveId.EXP2:
        return DEC_LN2 * (u * DEC_LN2).exp()
    if curve == CurveId.SQRT_EVEN:
        return DEC_HALF / one_plus_u.sqrt()
    if curve == CurveId.SQRT_ODD:
        return (DEC_SQRT2 * DEC_HALF) / one_plus_u.sqrt()
    raise ValueError(f"Unknown curve: {curve}")


def eval_curve_deriv2(curve: CurveId, u: Decimal) -> Decimal:
    """Evaluate exact second derivative g''(u) on u in [0, 1]."""
    one_plus_u = DEC_ONE + u
    if curve == CurveId.RCP:
        return Decimal(4) / (one_plus_u * one_plus_u * one_plus_u)
    if curve == CurveId.RSQRT_EVEN:
        return Decimal("1.5") / (one_plus_u * one_plus_u * one_plus_u.sqrt())
    if curve == CurveId.RSQRT_ODD:
        return (
            Decimal("0.75")
            * DEC_SQRT2
            / (one_plus_u * one_plus_u * one_plus_u.sqrt())
        )
    if curve == CurveId.EXP2:
        return DEC_LN2 * DEC_LN2 * (u * DEC_LN2).exp()
    if curve == CurveId.SQRT_EVEN:
        return -Decimal("0.25") / (one_plus_u * one_plus_u.sqrt())
    if curve == CurveId.SQRT_ODD:
        return -(Decimal("0.25") * DEC_SQRT2) / (one_plus_u * one_plus_u.sqrt())
    raise ValueError(f"Unknown curve: {curve}")


def eval_curve_inv_deriv(curve: CurveId, slope: Decimal) -> Decimal:
    """Solve g'(u) = slope for u in [0, 1]."""
    if curve == CurveId.RCP:
        return (-DEC_TWO / slope).sqrt() - DEC_ONE
    if curve == CurveId.RSQRT_EVEN:
        # (-1 / slope) = (1 + u) ^ (3 / 2) => 1 + u = (-1 / slope) ^ (2 / 3)
        base = -DEC_ONE / slope
        return (base.ln() * Decimal(2) / Decimal(3)).exp() - DEC_ONE
    if curve == CurveId.RSQRT_ODD:
        # (-sqrt(2) / (2 * slope)) = (1 + u) ^ (3 / 2)
        base = -(DEC_SQRT2 * DEC_HALF) / slope
        return (base.ln() * Decimal(2) / Decimal(3)).exp() - DEC_ONE
    if curve == CurveId.EXP2:
        return (slope / DEC_LN2).ln() / DEC_LN2
    if curve == CurveId.SQRT_EVEN:
        # 1 / (2 * sqrt(1 + u)) = slope => 1 + u = 1 / (4 * slope ^ 2)
        return DEC_ONE / (Decimal(4) * slope * slope) - DEC_ONE
    if curve == CurveId.SQRT_ODD:
        # sqrt(2) / (2 * sqrt(1 + u)) = slope => 1 + u = 1 / (2 * slope ^ 2)
        return DEC_ONE / (DEC_TWO * slope * slope) - DEC_ONE
    raise ValueError(f"Unknown curve: {curve}")


def _solve_linear_system(
    matrix: list[list[Decimal]],
    rhs: list[Decimal],
) -> list[Decimal]:
    """Solve dense NxN linear system via Gaussian elimination with pivoting."""
    size = len(rhs)
    aug = [row[:] + [rhs[idx]] for idx, row in enumerate(matrix)]

    for col in range(size):
        # Partial pivoting
        pivot = max(range(col, size), key=lambda row: abs(aug[row][col]))
        aug[col], aug[pivot] = aug[pivot], aug[col]

        # Normalize pivot row
        pivot_val = aug[col][col]
        for j in range(col, size + 1):
            aug[col][j] /= pivot_val

        # Eliminate current column from all other rows
        for row in range(size):
            if row == col:
                continue
            factor = aug[row][col]
            for j in range(col, size + 1):
                aug[row][j] -= factor * aug[col][j]

    return [aug[i][size] for i in range(size)]


def _find_root_newton_bisect(
    func: Callable[[Decimal], Decimal],
    dfunc: Callable[[Decimal], Decimal],
    left: Decimal,
    right: Decimal,
    tol: Decimal = Decimal("1e-36"),
    max_iters: int = 30,
) -> Decimal:
    """Newton-Raphson with bisection fallback on [left, right]."""
    f_left = func(left)
    lo = left
    hi = right
    x_cur = (lo + hi) * DEC_HALF

    for _ in range(max_iters):
        f_val = func(x_cur)
        if abs(f_val) <= tol or (hi - lo) <= tol:
            return x_cur

        # Narrow root interval
        if (f_left > DEC_ZERO) == (f_val > DEC_ZERO):
            lo = x_cur
            f_left = f_val
        else:
            hi = x_cur

        # Try Newton step; fall back to bisection if outside interval
        df_val = dfunc(x_cur)
        if df_val != DEC_ZERO:
            x_next = x_cur - f_val / df_val
            if lo < x_next < hi:
                if abs(x_next - x_cur) <= tol:
                    return x_next
                x_cur = x_next
                continue

        x_cur = (lo + hi) * DEC_HALF

    return x_cur


def fit_minimax_linear(
    curve: CurveId,
    seg_lo: Decimal,
    seg_hi: Decimal,
) -> tuple[Decimal, Decimal]:
    """Compute exact degree-1 minimax polynomial centered at segment midpoint."""
    # Secant slope across [seg_lo, seg_hi] and tangent point with matching slope
    mid = (seg_lo + seg_hi) * DEC_HALF
    y_lo = eval_curve(curve, seg_lo)
    y_hi = eval_curve(curve, seg_hi)
    c1 = (y_hi - y_lo) / (seg_hi - seg_lo)

    u_tan = eval_curve_inv_deriv(curve, c1)
    y_tan = eval_curve(curve, u_tan)

    # Average secant and tangent intercepts at segment midpoint
    c0_sec = y_lo + c1 * (mid - seg_lo)
    c0_tan = y_tan + c1 * (mid - u_tan)
    c0 = (c0_sec + c0_tan) * DEC_HALF

    return c0, c1


def fit_minimax_quadratic(
    curve: CurveId,
    seg_lo: Decimal,
    seg_hi: Decimal,
    max_iters: int = 12,
) -> tuple[Decimal, Decimal, Decimal]:
    """Compute degree-2 Remez minimax polynomial centered at segment midpoint."""
    mid = (seg_lo + seg_hi) * DEC_HALF
    half_h = (seg_hi - seg_lo) * DEC_HALF

    # Chebyshev extrema on [-half_h, +half_h]: -1, -0.5, +0.5, +1
    nodes = [-half_h, -half_h * DEC_HALF, half_h * DEC_HALF, half_h]
    c0 = DEC_ZERO
    c1 = DEC_ZERO
    c2 = DEC_ZERO

    for _ in range(max_iters):
        # Solve equioscillation system: c0 + c1 * x + c2 * x ^ 2 + (-1) ^ i * E = g(mid + x)
        matrix = [
            [
                DEC_ONE,
                x_val,
                x_val * x_val,
                DEC_ONE if (idx % 2 == 0) else -DEC_ONE,
            ]
            for idx, x_val in enumerate(nodes)
        ]
        rhs = [eval_curve(curve, mid + x_val) for x_val in nodes]
        c0, c1, c2, _err = _solve_linear_system(matrix, rhs)

        # Interior extrema satisfy e'(x) = g'(mid + x) - c1 - 2 * c2 * x = 0.
        # Because g''' has constant sign on [0, 1], e''(x) = g''(mid + x) - 2 * c2
        # is monotonic and splits (-half_h, +half_h) into two halves, each
        # containing one interior extremum.
        def err_deriv(x_val: Decimal) -> Decimal:
            return (
                eval_curve_deriv(curve, mid + x_val)
                - c1
                - DEC_TWO * c2 * x_val
            )

        def err_deriv2(x_val: Decimal) -> Decimal:
            return eval_curve_deriv2(curve, mid + x_val) - DEC_TWO * c2

        # Locate inflection point where e''(x) = 0, then solve each side
        x_inflect = _find_root_newton_bisect(
            err_deriv2,
            lambda x_val: (
                eval_curve_deriv2(curve, mid + x_val + Decimal("1e-18"))
                - eval_curve_deriv2(curve, mid + x_val)
            )
            * Decimal("1e18"),
            -half_h,
            half_h,
        )

        d_lo = err_deriv(-half_h)
        d_inf = err_deriv(x_inflect)
        d_hi = err_deriv(half_h)
        if (d_lo > DEC_ZERO) == (d_inf > DEC_ZERO) or (
            d_inf > DEC_ZERO
        ) == (d_hi > DEC_ZERO):
            break

        root_left = _find_root_newton_bisect(
            err_deriv, err_deriv2, -half_h, x_inflect
        )
        root_right = _find_root_newton_bisect(
            err_deriv, err_deriv2, x_inflect, half_h
        )

        # Update nodes and check convergence
        new_nodes = [-half_h, root_left, root_right, half_h]
        delta_max = max(
            abs(new_nodes[i] - nodes[i]) for i in range(4)
        )
        nodes = new_nodes
        if delta_max < Decimal("1e-34"):
            break

    return c0, c1, c2


def round_nearest_int(value: Decimal) -> int:
    """Round Decimal to nearest integer (ties to even)."""
    return int(value.to_integral_value())


def round_shift_right_unsigned(value: int, shift: int) -> int:
    """Round-to-nearest-even right shift for non-negative integers."""
    if shift <= 0:
        return value
    half = 1 << (shift - 1)
    rem = value & ((1 << shift) - 1)
    quot = value >> shift
    if rem > half or (rem == half and (quot & 1)):
        return quot + 1
    return quot


def round_shift_right_signed(value: int, shift: int) -> int:
    """Round-to-nearest-even right shift for signed integers."""
    if shift <= 0:
        return value
    if value >= 0:
        return round_shift_right_unsigned(value, shift)
    return -round_shift_right_unsigned(-value, shift)


def pack_entry(geom: LutGeometry, c0_u: int, c1_s: int, c2_s: int) -> int:
    """Pack {c0, c1[, c2]} from MSB to LSB matching RTL unpack order."""
    c0_mask = (1 << geom.c0_width) - 1
    c1_mask = (1 << geom.c1_width) - 1
    c0_bits = c0_u & c0_mask
    c1_bits = c1_s & c1_mask

    if geom.poly_type == PolyType.QUADRATIC:
        c2_mask = (1 << geom.c2_width) - 1
        c2_bits = c2_s & c2_mask
        return (
            (c0_bits << (geom.c1_width + geom.c2_width))
            | (c1_bits << geom.c2_width)
            | c2_bits
        )

    return (c0_bits << geom.c1_width) | c1_bits


def unpack_entry(geom: LutGeometry, packed: int) -> tuple[int, int, int]:
    """Unpack {c0_u, c1_s, c2_s} from packed ROM word."""
    if geom.poly_type == PolyType.QUADRATIC:
        c2_raw = packed & ((1 << geom.c2_width) - 1)
        c2_sign = 1 << (geom.c2_width - 1)
        c2_s = c2_raw - (1 << geom.c2_width) if (c2_raw & c2_sign) else c2_raw
        rest = packed >> geom.c2_width
    else:
        c2_s = 0
        rest = packed

    c1_raw = rest & ((1 << geom.c1_width) - 1)
    c1_sign = 1 << (geom.c1_width - 1)
    c1_s = c1_raw - (1 << geom.c1_width) if (c1_raw & c1_sign) else c1_raw

    c0_u = (rest >> geom.c1_width) & ((1 << geom.c0_width) - 1)
    return c0_u, c1_s, c2_s


def eval_hw_poly_fixed(
    geom: LutGeometry,
    c0_u: int,
    c1_s: int,
    c2_s: int,
    delta_raw: int,
    delta_lsb: int = 0,
) -> int:
    """Fixed-point polynomial evaluation model.

    Args:
        geom: Active LUT & datapath geometry.
        c0_u: Unsigned Q0.W_F stored c0 (implicit leading 1.xxx).
        c1_s: Signed Q3.F1 pre-scaled stored c1.
        c2_s: Signed Q3.F2 pre-scaled stored c2 (unused when LINEAR).
        delta_raw: Unsigned DELTA_W-bit segment residual in [0, 2^DELTA_W).
        delta_lsb: Optional 1-bit sub-LSB of residual folded into c0.

    Returns:
        Unsigned fixed-point polynomial value scaled by 2^W_F (Q2.W_F).
    """
    # Centered residual: invert MSB -> signed integer in [-2 ^ (D - 1), 2 ^ (D - 1) - 1]
    half_d = 1 << (geom.delta_width - 1)
    delta_s = delta_raw - half_d

    # c0 term: 1.0 + c0_u * (2 ^ -W_F) + rounded 0.5 * c1 * delta_lsb
    p1_shift = (geom.c1_frac_width + geom.depth_exp2 + geom.delta_width) - geom.frac_width
    y_acc = (1 << geom.frac_width) + c0_u
    if delta_lsb:
        y_acc += (c1_s + (1 << p1_shift)) >> (p1_shift + 1)

    # Linear term: c1_s * delta_s aligned to 2 ^ -W_F
    p1_raw = c1_s * delta_s
    y_acc += p1_raw >> p1_shift  # Arithmetic right shift matches SV >>>

    # Quadratic term: truncated squarer + signed multiply
    if geom.poly_type == PolyType.QUADRATIC:
        # Take top SQ_IN_W signed bits of delta_s
        in_drop = geom.delta_width - geom.sq_in_width
        delta_sq_in = delta_s >> in_drop

        # Square is in [0, 2 ^ (2 * (SQ_IN_W - 1))], scale 2 ^ (-2 * (k + SQ_IN_W))
        sq_full = delta_sq_in * delta_sq_in

        # Keep top SQ_OUT_W bits representing delta ^ 2 in [0, 2 ^ (-2 * (k + 1))]
        # Max value 2 ^ (2 * (SQ_IN_W - 1)) fits in (2 * SQ_IN_W - 1) bits
        sq_full_bits = 2 * geom.sq_in_width - 1
        sq_drop = max(sq_full_bits - geom.sq_out_width, 0)
        delta_sq = sq_full >> sq_drop

        # Scale of delta_sq is 2 ^ -(2 * (k + SQ_IN_W) - sq_drop)
        sq_frac = 2 * (geom.depth_exp2 + geom.sq_in_width) - sq_drop
        p2_raw = c2_s * delta_sq
        p2_shift = (geom.c2_frac_width + sq_frac) - geom.frac_width
        y_acc += p2_raw >> p2_shift

    return y_acc


def _curve_residual_spec(
    geom: LutGeometry,
    curve: CurveId,
    k_eff: int,
) -> tuple[tuple[int, ...], tuple[Decimal, ...]]:
    """Return active delta_lsb values and worst-case sub-LSB u tails for a curve."""
    u_src_bits = geom.frac_width if curve == CurveId.EXP2 else geom.mantissa_width
    has_lsb = (k_eff + geom.delta_width) < u_src_bits
    lsb_vals: tuple[int, ...] = (0, 1) if has_lsb else (0,)
    eff_bits = k_eff + geom.delta_width + int(has_lsb)

    if curve == CurveId.EXP2:
        # Real-valued x -> continuous u tail in [0, 2 ^ -eff_bits)
        sub_step = DEC_ONE / Decimal(1 << eff_bits)
        return lsb_vals, (DEC_ZERO, sub_step)

    sub_lsb_bits = max(geom.mantissa_width - eff_bits, 0)
    if sub_lsb_bits > 0:
        max_tail = Decimal((1 << sub_lsb_bits) - 1) / Decimal(1 << geom.mantissa_width)
        return lsb_vals, (DEC_ZERO, max_tail)
    return lsb_vals, (DEC_ZERO,)


def _polish_segment_coeffs(
    geom: LutGeometry,
    curve: CurveId,
    u_lo: Decimal,
    k_eff: int,
    c0_u: int,
    c1_s: int,
    c2_s: int,
) -> tuple[int, int, int]:
    """Search c0_u in [-8, +8] to minimize peak fixed-point error."""
    c0_max = (1 << geom.c0_width) - 1
    delta_count = 1 << geom.delta_width
    scale_wf = Decimal(1 << geom.frac_width)

    # Dense sample points including endpoints and evenly spaced interior points
    sample_step = max(delta_count // 32, 1)
    sample_deltas = list(range(0, delta_count, sample_step))
    if (delta_count - 1) not in sample_deltas:
        sample_deltas.append(delta_count - 1)

    lsb_vals, sub_tails = _curve_residual_spec(geom, curve, k_eff)
    delta_scale = Decimal(1 << (k_eff + geom.delta_width))
    lsb_step = DEC_ONE / Decimal(1 << (k_eff + geom.delta_width + 1))

    # Precompute exact reference values at sampled residual and sub-LSB tail points
    ref_vals: list[tuple[int, int, Decimal]] = []
    for d_raw in sample_deltas:
        for d_lsb in lsb_vals:
            for tail in sub_tails:
                # Skip exact u == 0 points handled by exact_pow2 bypass
                if (
                    u_lo == DEC_ZERO
                    and d_raw == 0
                    and d_lsb == 0
                    and tail == DEC_ZERO
                    and curve not in (CurveId.RSQRT_ODD, CurveId.SQRT_ODD)
                ):
                    continue

                u_val = (
                    u_lo
                    + Decimal(d_raw) / delta_scale
                    + (lsb_step if d_lsb else DEC_ZERO)
                    + tail
                )
                if u_val <= DEC_ONE:
                    ref_vals.append((d_raw, d_lsb, eval_curve(curve, u_val) * scale_wf))

    if not ref_vals:
        return c0_u, c1_s, c2_s

    # Pick c0 offset in [-8, +8] that minimizes peak fixed-point error
    best_c0 = c0_u
    best_err = Decimal("1e99")
    for cand_offset in range(-8, 9):
        cand_c0 = c0_u + cand_offset
        if not (0 <= cand_c0 <= c0_max):
            continue

        peak_err = DEC_ZERO
        for d_raw, d_lsb, ref_scaled in ref_vals:
            hw_val = eval_hw_poly_fixed(geom, cand_c0, c1_s, c2_s, d_raw, d_lsb)
            err = abs(Decimal(hw_val) - ref_scaled)
            if err > peak_err:
                peak_err = err

        if peak_err < best_err:
            best_err = peak_err
            best_c0 = cand_c0

    return best_c0, c1_s, c2_s


def generate_lut_table(geom: LutGeometry) -> list[QuantizedEntry]:
    """Generate full 6-curve prefix-packed quantized LUT table."""
    entries: list[QuantizedEntry] = []

    scale_c0 = Decimal(1 << geom.c0_width)
    scale_c1 = Decimal(1 << geom.c1_frac_width)
    scale_c2 = Decimal(1 << geom.c2_frac_width)

    c0_max = (1 << geom.c0_width) - 1
    c1_min = -(1 << (geom.c1_width - 1))
    c1_max = (1 << (geom.c1_width - 1)) - 1
    c2_min = -(1 << (geom.c2_width - 1)) if geom.c2_width > 0 else 0
    c2_max = (1 << (geom.c2_width - 1)) - 1 if geom.c2_width > 0 else 0

    for region in build_lut_regions(geom):
        curve = region.curve
        shift = region.depth_shift
        k_eff = geom.depth_exp2 - shift
        h_dec = DEC_ONE / Decimal(1 << k_eff)

        # Pre-scaling factors keep fixed-point shifts identical across full/half-depth regions
        c1_mult = Decimal(1 << shift)
        c2_mult = Decimal(1 << (2 * shift))

        _, sub_tails = _curve_residual_spec(geom, curve, k_eff)
        half_tail = Decimal("0.5") * sub_tails[-1]

        for seg in range(region.entry_count):
            seg_lo = region.u_start + Decimal(seg) * h_dec
            seg_hi = seg_lo + h_dec

            # Fit continuous minimax polynomial on [seg_lo, seg_hi]
            if geom.poly_type == PolyType.LINEAR:
                c0_dec, c1_dec = fit_minimax_linear(curve, seg_lo, seg_hi)
                c2_dec = DEC_ZERO
            else:
                c0_dec, c1_dec, c2_dec = fit_minimax_quadratic(
                    curve, seg_lo, seg_hi
                )

            # Center one-sided residual truncation bias when sub-LSB tail is non-zero
            if half_tail > DEC_ZERO:
                c0_dec += half_tail * c1_dec

            # Quantize and clamp coefficients to target bit widths
            c0_u = round_nearest_int((c0_dec - DEC_ONE) * scale_c0)
            c1_s = round_nearest_int(c1_dec * c1_mult * scale_c1)
            c2_s = (
                round_nearest_int(c2_dec * c2_mult * scale_c2)
                if geom.poly_type == PolyType.QUADRATIC
                else 0
            )

            c0_u = max(0, min(c0_max, c0_u))
            c1_s = max(c1_min, min(c1_max, c1_s))
            c2_s = max(c2_min, min(c2_max, c2_s))

            # Adjust c0 for fixed-point truncation error, then pack entry
            c0_u, c1_s, c2_s = _polish_segment_coeffs(
                geom, curve, seg_lo, k_eff, c0_u, c1_s, c2_s
            )

            packed = pack_entry(geom, c0_u, c1_s, c2_s)
            entries.append(
                QuantizedEntry(
                    curve=curve,
                    segment=seg,
                    c0_u=c0_u,
                    c1_s=c1_s,
                    c2_s=c2_s,
                    packed=packed,
                )
            )

    assert len(entries) == geom.total_entries
    return entries


def truncate_tier_table(
    src_geom: LutGeometry,
    src_entries: list[QuantizedEntry],
    dst_mantissa: int,
) -> tuple[LutGeometry, list[QuantizedEntry]]:
    """Model RTL compile-time round-to-nearest tier truncation for smaller M."""
    dst_geom = compute_lut_geometry(
        mantissa_width=dst_mantissa,
        depth_exp2=src_geom.depth_exp2,
        poly_type=src_geom.poly_type,
        guard_bits=src_geom.guard_bits,
    )

    c0_shift = src_geom.c0_width - dst_geom.c0_width
    c1_shift = src_geom.c1_frac_width - dst_geom.c1_frac_width
    c2_shift = src_geom.c2_frac_width - dst_geom.c2_frac_width

    c0_max = (1 << dst_geom.c0_width) - 1
    c1_min = -(1 << (dst_geom.c1_width - 1))
    c1_max = (1 << (dst_geom.c1_width - 1)) - 1
    c2_min = -(1 << (dst_geom.c2_width - 1)) if dst_geom.c2_width > 0 else 0
    c2_max = (1 << (dst_geom.c2_width - 1)) - 1 if dst_geom.c2_width > 0 else 0

    truncated: list[QuantizedEntry] = []
    for entry in src_entries:
        c0_u = min(c0_max, round_shift_right_unsigned(entry.c0_u, c0_shift))
        c1_s = max(
            c1_min,
            min(c1_max, round_shift_right_signed(entry.c1_s, c1_shift)),
        )
        c2_s = (
            max(
                c2_min,
                min(c2_max, round_shift_right_signed(entry.c2_s, c2_shift)),
            )
            if dst_geom.poly_type == PolyType.QUADRATIC
            else 0
        )

        packed = pack_entry(dst_geom, c0_u, c1_s, c2_s)
        truncated.append(
            QuantizedEntry(
                curve=entry.curve,
                segment=entry.segment,
                c0_u=c0_u,
                c1_s=c1_s,
                c2_s=c2_s,
                packed=packed,
            )
        )

    return dst_geom, truncated


def _round_hw_output_rne(y_fixed: int, guard_bits: int) -> int:
    """Round Q2.(M + G) fixed-point polynomial output to Q2.M using RNE."""
    guard_mask = (1 << guard_bits) - 1
    mant = y_fixed >> guard_bits
    rem = y_fixed & guard_mask
    half = 1 << (guard_bits - 1)
    if rem > half or (rem == half and (mant & 1)):
        return mant + 1
    return mant


def _round_hw_output_rtz(y_fixed: int, guard_bits: int) -> int:
    """Round Q2.(M + G) fixed-point polynomial output to Q2.M using RTZ."""
    return y_fixed >> guard_bits


def _round_hw_output_rup(y_fixed: int, guard_bits: int) -> int:
    """Round Q2.(M + G) fixed-point polynomial output to Q2.M away from zero."""
    guard_mask = (1 << guard_bits) - 1
    mant = y_fixed >> guard_bits
    return mant + (1 if (y_fixed & guard_mask) != 0 else 0)


def evaluate_lut_errors(
    geom: LutGeometry,
    entries: list[QuantizedEntry],
    samples_per_segment: int = 32,
) -> list[CurveErrorStats]:
    """Run ULP error evaluation across all 6 normalized curves."""
    mant_scale = Decimal(1 << geom.mantissa_width)
    delta_count = 1 << geom.delta_width

    # Per-curve accumulators (rsqrt_even / rsqrt_odd span two non-uniform regions)
    acc: dict[CurveId, list[float | int]] = {
        curve: [0.0, 0.0, 0.0, 0.0, 0, 0] for curve in CurveId
    }
    base_idx = 0

    for region in build_lut_regions(geom):
        curve = region.curve
        k_eff = geom.depth_exp2 - region.depth_shift
        h_dec = DEC_ONE / Decimal(1 << k_eff)
        lsb_vals, sub_tails = _curve_residual_spec(geom, curve, k_eff)
        delta_scale = Decimal(1 << (k_eff + geom.delta_width))
        lsb_step = DEC_ONE / Decimal(1 << (k_eff + geom.delta_width + 1))

        cur = acc[curve]

        for seg in range(region.entry_count):
            entry = entries[base_idx + seg]
            u_lo = region.u_start + Decimal(seg) * h_dec

            # Build residual sample grid for this segment
            if delta_count <= samples_per_segment:
                deltas = list(range(delta_count))
            else:
                step = max(delta_count // samples_per_segment, 1)
                deltas = list(range(0, delta_count, step))
                if (delta_count - 1) not in deltas:
                    deltas.append(delta_count - 1)

            for d_raw in deltas:
                for d_lsb in lsb_vals:
                    # Fixed-point evaluation and rounding outputs
                    hw_fixed = eval_hw_poly_fixed(
                        geom, entry.c0_u, entry.c1_s, entry.c2_s, d_raw, d_lsb
                    )

                    # Clamp values below 1.0 to 1.0
                    min_norm_fixed = 1 << geom.frac_width
                    if hw_fixed < min_norm_fixed:
                        hw_fixed = min_norm_fixed

                    hw_pre_ulps = Decimal(hw_fixed) / Decimal(
                        1 << geom.guard_bits
                    )
                    hw_rne = _round_hw_output_rne(hw_fixed, geom.guard_bits)
                    hw_rtz = _round_hw_output_rtz(hw_fixed, geom.guard_bits)
                    hw_rup = _round_hw_output_rup(hw_fixed, geom.guard_bits)

                    # Measure ULP error at worst-case sub-LSB tail endpoints
                    for tail in sub_tails:
                        # Skip exact u == 0 points handled by exact_pow2 bypass
                        if (
                            u_lo == DEC_ZERO
                            and d_raw == 0
                            and d_lsb == 0
                            and tail == DEC_ZERO
                            and curve not in (CurveId.RSQRT_ODD, CurveId.SQRT_ODD)
                        ):
                            continue

                        u_dec = (
                            u_lo
                            + Decimal(d_raw) / delta_scale
                            + (lsb_step if d_lsb else DEC_ZERO)
                            + tail
                        )
                        if u_dec > DEC_ONE:
                            continue

                        ref_val = eval_curve(curve, u_dec)
                        ref_ulps = ref_val * mant_scale

                        pre_err = float(abs(hw_pre_ulps - ref_ulps))
                        rne_err = float(abs(Decimal(hw_rne) - ref_ulps))
                        dir_err = max(
                            float(abs(Decimal(hw_rtz) - ref_ulps)),
                            float(abs(Decimal(hw_rup) - ref_ulps)),
                        )

                        ref_rne = round_nearest_int(ref_ulps)
                        if hw_rne == ref_rne:
                            cur[4] = int(cur[4]) + 1

                        if pre_err > float(cur[0]):
                            cur[0] = pre_err
                            cur[3] = float(u_dec)
                        if rne_err > float(cur[1]):
                            cur[1] = rne_err
                        if dir_err > float(cur[2]):
                            cur[2] = dir_err

                        cur[5] = int(cur[5]) + 1

        base_idx += region.entry_count

    results: list[CurveErrorStats] = []
    for curve in CurveId:
        max_pre, max_rne, max_dir, worst_u, rne_exact, total_samples = acc[curve]
        results.append(
            CurveErrorStats(
                curve=curve,
                max_pre_round_ulp=float(max_pre),
                max_rne_ulp=float(max_rne),
                max_directed_ulp=float(max_dir),
                rne_exact_rate=(
                    int(rne_exact) / int(total_samples)
                    if int(total_samples) > 0
                    else 1.0
                ),
                worst_u=float(worst_u),
                samples=int(total_samples),
            )
        )

    return results


def format_report(geom: LutGeometry, stats: list[CurveErrorStats]) -> str:
    """Format geometry and ULP error summary."""
    total_kbit = (geom.total_entries * geom.data_width) / 1024.0
    poly_name = "QUADRATIC" if geom.poly_type == PolyType.QUADRATIC else "LINEAR"
    header = (
        f"  {'Curve':<10s}  {'Pre-ULP':>7s}  {'RNE-ULP':>7s}  "
        f"{'Dir-ULP':>7s}  {'Exact':>7s}  {'Worst u':>8s}"
    )
    lines = [
        f"HSF4 LUT: M={geom.mantissa_width}, poly={poly_name}, "
        f"k={geom.depth_exp2} (6 curves prefix-packed, "
        f"{geom.total_entries} total), G={geom.guard_bits}",
        f"  Addr/Data : {geom.addr_width}b / {geom.data_width}b "
        f"(c0={geom.c0_width}b, c1={geom.c1_width}b"
        + (f", c2={geom.c2_width}b" if geom.c2_width else "")
        + ")",
        f"  Datapath  : W_F={geom.frac_width}b, delta={geom.delta_width}b"
        + (
            f", sq={geom.sq_in_width}b->{geom.sq_out_width}b"
            if geom.sq_in_width
            else ""
        ),
        f"  Footprint : {total_kbit:.2f} Kbit",
        header,
        "  " + "-" * (len(header) - 2),
    ]
    for item in stats:
        lines.append(
            f"  {CURVE_NAMES[item.curve]:<10s}  "
            f"{item.max_pre_round_ulp:>7.4f}  "
            f"{item.max_rne_ulp:>7.4f}  "
            f"{item.max_directed_ulp:>7.4f}  "
            f"{item.rne_exact_rate * 100:>6.2f}%  "
            f"{item.worst_u:>8.5f}"
        )
    return "\n".join(lines)


def export_hex(
    geom: LutGeometry,
    entries: list[QuantizedEntry],
    stats: list[CurveErrorStats],
    include_comments: bool = True,
) -> str:
    """Export ROM image in Verilog $readmemh (.hex / .mem) format."""
    hex_digits = (geom.data_width + 3) // 4
    lines: list[str] = []
    if include_comments:
        poly_enum = (
            "LUT_POLY_QUADRATIC"
            if geom.poly_type == PolyType.QUADRATIC
            else "LUT_POLY_LINEAR"
        )
        worst_rne = max(s.max_rne_ulp for s in stats)
        lines.extend(
            [
                f"// HSF4 External LUT ROM image (M={geom.mantissa_width}, "
                f"EXT_LUT_DEPTH_EXP2={geom.depth_exp2}, "
                f"EXT_LUT_POLY_TYPE={poly_enum}, "
                f"EXT_LUT_GUARD_BITS={geom.guard_bits})",
                f"// LUT_ADDR_WIDTH={geom.addr_width}, "
                f"LUT_DATA_WIDTH={geom.data_width}, "
                f"ENTRIES={geom.total_entries}, "
                f"MAX_RNE_ULP={worst_rne:.4f}",
            ]
        )
    for entry in entries:
        lines.append(f"{entry.packed:0{hex_digits}x}")
    return "\n".join(lines) + "\n"


def export_ext_sv_rom(
    geom: LutGeometry,
    entries: list[QuantizedEntry],
    stats: list[CurveErrorStats],
    module_name: str = "hsf4_ext_lut_rom",
) -> str:
    """Export a standalone synchronous 1-cycle external LUT ROM SV module."""
    hex_digits = (geom.data_width + 3) // 4
    worst_rne = max(s.max_rne_ulp for s in stats)
    poly_enum = (
        "LUT_POLY_QUADRATIC"
        if geom.poly_type == PolyType.QUADRATIC
        else "LUT_POLY_LINEAR"
    )
    lines = [
        f"//+FHDR--------------------------------------------------------------------",
        LICENSE,
        f"//-------------------------------------------------------------------------",
        f"// AUTO-GENERATED by gen_lut.py (M={geom.mantissa_width}, "
        f"k={geom.depth_exp2}, {poly_enum}, G={geom.guard_bits}, "
        f"max_rne_ulp={worst_rne:.4f})",
        f"//-FHDR--------------------------------------------------------------------",
        f"",
        f"module {module_name} (",
        f"    input  logic                  clk,",
        f"    input  logic                  ce,",
        f"    input  logic [{geom.addr_width - 1}:0]".ljust(34) + "addr,",
        f"    output logic [{geom.data_width - 1}:0]".ljust(34) + "rdata",
        f");",
        f"",
        f"localparam logic [{geom.data_width - 1}:0] ROM_DATA "
        f"[{geom.total_entries}] = '{{",
    ]
    for idx, entry in enumerate(entries):
        comma = "," if idx + 1 < len(entries) else ""
        lines.append(
            f"    {geom.data_width}'h{entry.packed:0{hex_digits}x}{comma}"
        )
    lines.extend(
        [
            "};",
            "",
            "always_ff @(posedge clk) begin : rom_read",
            "    if (ce) begin",
            "        rdata <= ROM_DATA[addr];",
            "    end",
            "end : rom_read",
            "",
            f"endmodule : {module_name}",
            "",
        ]
    )
    return "\n".join(lines)


def export_builtin_sv_pkg() -> tuple[
    str, list[tuple[TierSpec, LutGeometry, list[CurveErrorStats]]]
]:
    """Generate the built-in 3-tier SystemVerilog package hsf4_lut_tables_pkg.sv."""
    tier_summaries: list[tuple[TierSpec, LutGeometry, list[CurveErrorStats]]] = []
    body_lines: list[str] = []

    for tier in BUILTIN_TIERS:
        geom = compute_lut_geometry(
            mantissa_width=tier.max_mantissa,
            depth_exp2=tier.depth_exp2,
            poly_type=tier.poly_type,
            guard_bits=tier.guard_bits,
        )
        entries = generate_lut_table(geom)
        stats = evaluate_lut_errors(geom, entries, samples_per_segment=512)
        tier_summaries.append((tier, geom, stats))

        hex_digits = (geom.data_width + 3) // 4
        worst_pre = max(s.max_pre_round_ulp for s in stats)
        worst_rne = max(s.max_rne_ulp for s in stats)
        prefix = tier.name

        body_lines.extend(
            [
                f"    // {prefix}: MANTISSA_WIDTH in [{tier.min_mantissa}, {tier.max_mantissa}], "
                f"k={geom.depth_exp2}, poly={geom.poly_type.name}, G={geom.guard_bits}",
                f"    // Verified max error at M={tier.max_mantissa}: "
                f"pre_round={worst_pre:.4f} ULP, RNE={worst_rne:.4f} ULP",
                f"    localparam int {prefix}_DEPTH_EXP2 = {geom.depth_exp2};",
                f"    localparam int {prefix}_ENTRIES    = {geom.total_entries};",
                f"    localparam int {prefix}_DATA_WIDTH = {geom.data_width};",
                f"    localparam logic [{geom.data_width - 1}:0] {prefix}_LUT "
                f"[{geom.total_entries}] = '{{",
            ]
        )
        for idx, entry in enumerate(entries):
            comma = "," if idx + 1 < len(entries) else ""
            body_lines.append(
                f"        {geom.data_width}'h{entry.packed:0{hex_digits}x}{comma}"
            )
        body_lines.extend(["    };", ""])

    header = [
        "//+FHDR--------------------------------------------------------------------",
        LICENSE,
        "//-------------------------------------------------------------------------",
        "// FILE NAME: hsf4_lut_tables_pkg.sv",
        "// AUTHOR:    Onodera Tsusaki (generated by proj/scripts/gen_lut.py)",
        "// EMAIL:     apertureelectronic@outlook.com",
        "//-------------------------------------------------------------------------",
        "// PURPOSE: Built-in 3-tier Remez minimax LUT tables for hsf4_fpsfu_pipe.",
        "//          Do not edit manually; regenerate via proj/scripts/gen_lut.py.",
        "//-FHDR--------------------------------------------------------------------",
        "",
        "`ifndef USE_DEFAULT_NETTYPE_WIRE",
        "`default_nettype none",
        "`else",
        "`default_nettype wire",
        "`endif",
        "",
        "package hsf4_lut_tables_pkg;",
        "    // Only one tier is selected per elaboration; ignore unused tiers.",
        "    /* verilator lint_off UNUSEDPARAM */",
        "",
    ]
    footer = [
        "    /* verilator lint_on UNUSEDPARAM */",
        "endpackage : hsf4_lut_tables_pkg",
        "",
    ]
    return "\n".join(header + body_lines + footer), tier_summaries


def run_verify_tiers(samples_per_segment: int) -> int:
    """Verify all 3 built-in tiers across every M in [1, 23]."""
    print("Verifying built-in 3-tier LUT tables across M = 1..23:")
    header = (
        f"{'M':>2s}  {'Tier':<5s}  {'k':>2s}  {'Poly':<9s}  {'DataW':>5s}  "
        f"{'Pre-ULP':>7s}  {'RNE-ULP':>7s}  {'Dir-ULP':>7s}  Status"
    )
    print(header)
    print("-" * len(header))

    tier_cache: dict[int, tuple[LutGeometry, list[QuantizedEntry]]] = {}
    all_passed = True

    for mant in range(MIN_MANTISSA_WIDTH, MAX_MANTISSA_WIDTH + 1):
        tier = select_builtin_tier(mant)
        if tier.tier_id not in tier_cache:
            top_geom = compute_lut_geometry(
                mantissa_width=tier.max_mantissa,
                depth_exp2=tier.depth_exp2,
                poly_type=tier.poly_type,
                guard_bits=tier.guard_bits,
            )
            tier_cache[tier.tier_id] = (top_geom, generate_lut_table(top_geom))

        top_geom, top_entries = tier_cache[tier.tier_id]
        if mant == tier.max_mantissa:
            cur_geom, cur_entries = top_geom, top_entries
        else:
            cur_geom, cur_entries = truncate_tier_table(
                top_geom, top_entries, mant
            )

        stats = evaluate_lut_errors(
            cur_geom, cur_entries, samples_per_segment=samples_per_segment
        )
        worst_pre = max(s.max_pre_round_ulp for s in stats)
        worst_rne = max(s.max_rne_ulp for s in stats)
        worst_dir = max(s.max_directed_ulp for s in stats)
        passed = (worst_pre < 0.5) and (worst_rne < 1.0)
        if not passed:
            all_passed = False

        print(
            f"{mant:>2d}  {tier.name:<5s}  {cur_geom.depth_exp2:>2d}  "
            f"{cur_geom.poly_type.name:<9s}  {cur_geom.data_width:>5d}  "
            f"{worst_pre:>7.4f}  {worst_rne:>7.4f}  "
            f"{worst_dir:>7.4f}  {'PASS' if passed else 'FAIL'}"
        )

    return 0 if all_passed else 1


def run_recommend(mantissa_width: int, samples_per_segment: int) -> int:
    """Scan candidate (poly_type, k, G) options and print a comparison table."""
    candidates: list[tuple[PolyType, int, int]] = []
    if mantissa_width <= 7:
        candidates = [
            (PolyType.LINEAR, 3, 4),
            (PolyType.LINEAR, 4, 4),
            (PolyType.LINEAR, 5, 4),
            (PolyType.LINEAR, 5, 5),
        ]
    elif mantissa_width <= 11:
        candidates = [
            (PolyType.LINEAR, 5, 4),
            (PolyType.LINEAR, 6, 4),
            (PolyType.LINEAR, 7, 5),
            (PolyType.QUADRATIC, 4, 4),
            (PolyType.QUADRATIC, 5, 4),
        ]
    else:
        candidates = [
            (PolyType.QUADRATIC, 6, 4),
            (PolyType.QUADRATIC, 7, 4),
            (PolyType.QUADRATIC, 8, 4),
            (PolyType.QUADRATIC, 8, 5),
            (PolyType.QUADRATIC, 9, 5),
        ]

    print(f"LUT trade-off sweep for MANTISSA_WIDTH={mantissa_width}:")
    header = (
        f"{'Poly':<9s}  {'k':>2s}  {'G':>2s}  {'Entries':>7s}  {'DataW':>5s}  "
        f"{'Kbit':>6s}  {'Pre-ULP':>7s}  {'RNE-ULP':>7s}  {'Exact':>7s}"
    )
    print(header)
    print("-" * len(header))

    for poly_type, depth_exp2, guard_bits in candidates:
        geom = compute_lut_geometry(
            mantissa_width=mantissa_width,
            depth_exp2=depth_exp2,
            poly_type=poly_type,
            guard_bits=guard_bits,
        )
        entries = generate_lut_table(geom)
        stats = evaluate_lut_errors(
            geom, entries, samples_per_segment=samples_per_segment
        )
        kbit = (geom.total_entries * geom.data_width) / 1024.0
        worst_pre = max(s.max_pre_round_ulp for s in stats)
        worst_rne = max(s.max_rne_ulp for s in stats)
        min_exact = min(s.rne_exact_rate for s in stats) * 100.0
        print(
            f"{poly_type.name:<9s}  {depth_exp2:>2d}  {guard_bits:>2d}  "
            f"{geom.total_entries:>7d}  {geom.data_width:>5d}  "
            f"{kbit:>6.2f}  "
            f"{worst_pre:>7.4f}  {worst_rne:>7.4f}  {min_exact:>6.2f}%"
        )
    return 0


def parse_poly_type(raw: str) -> PolyType:
    """Parse CLI polynomial type string."""
    mapping = {
        "auto": PolyType.AUTO,
        "linear": PolyType.LINEAR,
        "quadratic": PolyType.QUADRATIC,
    }
    key = raw.strip().lower()
    if key not in mapping:
        raise argparse.ArgumentTypeError(
            f"Expected one of {tuple(mapping.keys())}, got {raw!r}"
        )
    return mapping[key]


def build_arg_parser() -> argparse.ArgumentParser:
    """Create CLI argument parser for gen_lut.py."""
    parser = argparse.ArgumentParser(
        description=(
            "Generate and verify Remez minimax LUT tables for hsf4_fpsfu_pipe."
        )
    )
    parser.add_argument(
        "-m",
        "--mantissa",
        type=int,
        default=23,
        help="MANTISSA_WIDTH in [1, 23] (default: 23 for FP32).",
    )
    parser.add_argument(
        "-k",
        "--depth-exp2",
        type=int,
        default=0,
        help="EXT_LUT_DEPTH_EXP2 (0 = auto by tier, else 4 * 2^k total entries).",
    )
    parser.add_argument(
        "-p",
        "--poly-type",
        type=parse_poly_type,
        default=PolyType.AUTO,
        help="Polynomial type: auto, linear, quadratic (default: auto).",
    )
    parser.add_argument(
        "-g",
        "--guard-bits",
        type=int,
        default=DEFAULT_GUARD_BITS,
        help=f"EXT_LUT_GUARD_BITS >= {MIN_GUARD_BITS} (default: {DEFAULT_GUARD_BITS}).",
    )
    parser.add_argument(
        "--samples",
        type=int,
        default=32,
        help="Verification samples per segment (default: 32).",
    )
    parser.add_argument(
        "--recommend",
        action="store_true",
        help="Sweep candidate (poly, k, G) options for --mantissa and exit.",
    )
    parser.add_argument(
        "--verify-tiers",
        action="store_true",
        help="Verify built-in 3-tier tables across all M = 1..23 and exit.",
    )
    parser.add_argument(
        "--gen-pkg",
        type=Path,
        default=None,
        help="Write built-in 3-tier SystemVerilog package to the given path.",
    )
    parser.add_argument(
        "--format",
        choices=("hex", "mem", "sv"),
        default="hex",
        help="Output format for --output external ROM export (default: hex).",
    )
    parser.add_argument(
        "--module-name",
        type=str,
        default="hsf4_ext_lut_rom",
        help="Module name when --format=sv (default: hsf4_ext_lut_rom).",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output path for external ROM image export.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    """CLI entry point."""
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    if args.verify_tiers:
        return run_verify_tiers(samples_per_segment=args.samples)

    if args.recommend:
        return run_recommend(
            mantissa_width=args.mantissa,
            samples_per_segment=args.samples,
        )

    if args.gen_pkg is not None:
        pkg_text, summaries = export_builtin_sv_pkg()
        args.gen_pkg.parent.mkdir(parents=True, exist_ok=True)
        args.gen_pkg.write_text(pkg_text, encoding="utf-8")
        print(f"Wrote built-in LUT package to {args.gen_pkg}")
        for tier, geom, stats in summaries:
            print(f"\n[{tier.name}]")
            print(format_report(geom, stats))
        return 0

    geom = compute_lut_geometry(
        mantissa_width=args.mantissa,
        depth_exp2=args.depth_exp2,
        poly_type=args.poly_type,
        guard_bits=args.guard_bits,
    )
    entries = generate_lut_table(geom)
    stats = evaluate_lut_errors(
        geom, entries, samples_per_segment=args.samples
    )
    print(format_report(geom, stats))

    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        if args.format in ("hex", "mem"):
            content = export_hex(geom, entries, stats)
        else:
            content = export_ext_sv_rom(
                geom, entries, stats, module_name=args.module_name
            )
        args.output.write_text(content, encoding="utf-8")
        print(f"\nWrote external LUT ({args.format}) to {args.output}")

    worst_rne = max(s.max_rne_ulp for s in stats)
    return 0 if worst_rne < 1.0 else 1


if __name__ == "__main__":
    sys.exit(main())
