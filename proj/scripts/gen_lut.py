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
# RELEASE VERSION: 0.3
# VERSION DESCRIPTION: Add custom overrides and direct LUT mode
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 0.1        O. Tsusaki    2026/12/16    First Edition
# 0.2        O. Tsusaki    2026/12/19    Supported custom curve, function and
#                                        generation presets.
# 0.3        O. Tsusaki    2026/12/19    Added DIRECT LUT mode, tier width
#                                        overrides, and custom parameter prefix.
#-------------------------------------------------------------------------
# PURPOSE: Script to generate Minimax (Remez) LUT coefficients and evaluate
#          bit-accurate fixed-point ULP error. 
#          Inspect prefix address maps and export HDL packages / 
#          external ROM images for HSF4-family IPs.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

import argparse
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path
import sys

# Ensure sibling scripts (lut_funcs.py) are importable regardless of CWD
_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from lut_funcs import (  # noqa: E402
    CURVE_REGISTRY,
    DEC_HALF,
    DEC_ONE,
    DEC_TWO,
    DEC_ZERO,
    DEFAULT_GUARD_BITS,
    FUNC_REGISTRY,
    MAX_MANTISSA_WIDTH,
    MIN_GUARD_BITS,
    MIN_MANTISSA_WIDTH,
    PRESET_REGISTRY,
    CurveSpec,
    LutProfile,
    LutRegion,
    PolyType,
    TierSpec,
    build_custom_profile,
    find_root_newton_bisect,
    get_curve_spec,
    get_preset_profile,
    load_extra_funcs_module,
    validate_curve_hardware_bounds,
)

# LICENSE for generated verilog files
LICENSE: str = "\n".join(
    [
        "// Copyright 2025-2026 Hasunosora IC Design Club",
        "// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1",
        "//",
        "// Licensed under the Solderpad Hardware License v 2.1 (the \"License\");",
        "// you may not use this file except in compliance with the License, or,",
        "// at your option, the Apache License version 2.0.",
        "// You may obtain a copy of the License at",
        "// https://solderpad.org/licenses/SHL-2.1/",
    ]
)

DEFAULT_PRESET = "hsf4"


@dataclass(frozen=True)
class LutGeometry:
    """LUT and datapath bit widths shared with RTL."""

    mantissa_width: int  # Target floating-point mantissa width M
    depth_exp2: int      # Base segment index width k
    poly_type: PolyType  # Polynomial degree (LINEAR or QUADRATIC)
    guard_bits: int      # Internal fractional guard bits G

    frac_width: int      # Internal fractional width W_F = M + G
    addr_width: int      # LUT address width = ceil(log2(total_entries))
    total_entries: int   # Total LUT entries across all active regions

    delta_width: int     # Centered residual width (signed)
    sq_in_width: int     # Truncated squarer input width (0 when LINEAR)
    sq_out_width: int    # Truncated squarer output width (0 when LINEAR)

    c0_width: int        # Constant coeff c0 width (unsigned Q0.W_F)
    c1_frac_width: int   # Linear coeff c1 fractional width F1
    c1_width: int        # Linear coeff c1 total width (signed Q3.F1)
    c2_frac_width: int   # Quadratic coeff c2 fractional width F2 (0 when LINEAR)
    c2_width: int        # Quadratic coeff c2 total width (signed Q3.F2; 0 when LINEAR)
    data_width: int      # Packed LUT word width = c0 + c1 + c2

    profile: LutProfile
    regions: tuple[LutRegion, ...]


@dataclass(frozen=True)
class QuantizedEntry:
    """Quantized fixed-point polynomial coefficients for a single segment."""

    curve: str
    segment: int
    c0_u: int   # Unsigned Q0.W_F representing (c0 - 1.0) * (2 ^ W_F)
    c1_s: int   # Signed Q3.F1 representing (2 ^ shift) * c1 * (2 ^ F1)
    c2_s: int   # Signed Q3.F2 representing (4 ^ shift) * c2 * (2 ^ F2) (0 when LINEAR)
    packed: int


@dataclass(frozen=True)
class CurveErrorStats:
    """Bit-accurate error statistics for one normalized curve."""

    curve: str
    max_pre_round_ulp: float
    max_rne_ulp: float
    max_directed_ulp: float
    rne_exact_rate: float
    worst_u: float
    samples: int


def select_builtin_tier(
    mantissa_width: int,
    profile: LutProfile | None = None,
) -> TierSpec:
    """Return the built-in LUT tier for a given MANTISSA_WIDTH and profile."""
    if not (MIN_MANTISSA_WIDTH <= mantissa_width <= MAX_MANTISSA_WIDTH):
        raise ValueError(
            f"MANTISSA_WIDTH must be in [{MIN_MANTISSA_WIDTH}, {MAX_MANTISSA_WIDTH}], "
            f"got {mantissa_width}"
        )
    active_profile = profile if profile is not None else get_preset_profile(DEFAULT_PRESET)
    for tier in active_profile.tiers:
        if tier.min_mantissa <= mantissa_width <= tier.max_mantissa:
            return tier
    raise ValueError(
        f"No built-in tier in profile {active_profile.name!r} covers "
        f"MANTISSA_WIDTH={mantissa_width}"
    )


def compute_lut_geometry(
    mantissa_width: int,
    depth_exp2: int = 0,
    poly_type: PolyType = PolyType.AUTO,
    guard_bits: int = DEFAULT_GUARD_BITS,
    profile: LutProfile | None = None,
    preset: str | None = None,
) -> LutGeometry:
    """Compute exact LUT and datapath bit widths matching hsf4_typedef_pkg."""
    if profile is not None and preset is not None:
        raise ValueError("Specify at most one of 'profile' and 'preset'")
    if profile is None:
        active_profile = get_preset_profile(preset or DEFAULT_PRESET)
    else:
        active_profile = profile

    tier = select_builtin_tier(mantissa_width, profile=active_profile)
    eff_k = tier.depth_exp2 if depth_exp2 == 0 else depth_exp2
    eff_poly = tier.poly_type if poly_type == PolyType.AUTO else poly_type
    eff_guard = guard_bits

    if not (1 <= eff_k <= 12):
        raise ValueError(f"depth_exp2 must be in [1, 12], got {eff_k}")
    if eff_poly not in (PolyType.LINEAR, PolyType.QUADRATIC, PolyType.DIRECT):
        raise ValueError(f"Unsupported poly_type: {eff_poly}")
    if eff_guard < MIN_GUARD_BITS:
        raise ValueError(
            f"guard_bits must be >= {MIN_GUARD_BITS}, got {eff_guard}"
        )

    regions = active_profile.build_regions(eff_k)
    total_entries = sum(region.entry_count for region in regions)
    addr_width = max((total_entries - 1).bit_length(), 1)

    use_tier_override = (
        (depth_exp2 in (0, tier.depth_exp2)) and (guard_bits == tier.guard_bits)
    )
    frac_width = (
        tier.frac_width
        if (use_tier_override and tier.frac_width is not None)
        else mantissa_width + eff_guard
    )

    # Cap delta width at 18 bits when G == 4
    if eff_poly == PolyType.DIRECT:
        delta_width = 0
    elif use_tier_override and tier.delta_width is not None:
        delta_width = tier.delta_width
    elif guard_bits == DEFAULT_GUARD_BITS and (frac_width - eff_k) > 18:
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
    if eff_poly == PolyType.DIRECT:
        c1_frac_width = 0
        c1_width = 0
    else:
        c1_frac_width = (
            tier.c1_frac_width
            if (use_tier_override and tier.c1_frac_width is not None)
            else max(frac_width - eff_k - 1, 1)
        )
        c1_width = c1_frac_width + (tier.c1_int_bits if use_tier_override else 3)

    if eff_poly == PolyType.QUADRATIC:
        c2_frac_width = max(frac_width - 2 * eff_k - 2, 1)
        c2_width = c2_frac_width + 3  # Signed Q3.F2 in [-4, 4)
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
        profile=active_profile,
        regions=regions,
    )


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


def fit_minimax_linear(
    curve: CurveSpec,
    seg_lo: Decimal,
    seg_hi: Decimal,
) -> tuple[Decimal, Decimal]:
    """Compute exact degree-1 minimax polynomial centered at segment midpoint."""
    mid = (seg_lo + seg_hi) * DEC_HALF
    y_lo = curve.eval(seg_lo)
    y_hi = curve.eval(seg_hi)
    c1 = (y_hi - y_lo) / (seg_hi - seg_lo)

    u_tan = curve.inv_deriv(c1, seg_lo, seg_hi)
    y_tan = curve.eval(u_tan)

    # Average secant and tangent intercepts at segment midpoint
    c0_sec = y_lo + c1 * (mid - seg_lo)
    c0_tan = y_tan + c1 * (mid - u_tan)
    c0 = (c0_sec + c0_tan) * DEC_HALF

    return c0, c1


def fit_minimax_quadratic(
    curve: CurveSpec,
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
        rhs = [curve.eval(mid + x_val) for x_val in nodes]
        c0, c1, c2, _err = _solve_linear_system(matrix, rhs)

        def err_deriv(x_val: Decimal) -> Decimal:
            return curve.deriv(mid + x_val) - c1 - DEC_TWO * c2 * x_val

        def err_deriv2(x_val: Decimal) -> Decimal:
            return curve.deriv2(mid + x_val) - DEC_TWO * c2

        # Locate inflection point where e''(x) = 0, then solve each side
        x_inflect = find_root_newton_bisect(
            err_deriv2,
            lambda x_val: (
                curve.deriv2(mid + x_val + Decimal("1e-18"))
                - curve.deriv2(mid + x_val)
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

        root_left = find_root_newton_bisect(
            err_deriv, err_deriv2, -half_h, x_inflect
        )
        root_right = find_root_newton_bisect(
            err_deriv, err_deriv2, x_inflect, half_h
        )

        # Update nodes and check convergence
        new_nodes = [-half_h, root_left, root_right, half_h]
        delta_max = max(abs(new_nodes[i] - nodes[i]) for i in range(4))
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
    """Pack {c0[, c1[, c2]]} from MSB to LSB matching RTL unpack order."""
    c0_mask = (1 << geom.c0_width) - 1
    c0_bits = c0_u & c0_mask
    if geom.poly_type == PolyType.DIRECT:
        return c0_bits

    c1_mask = (1 << geom.c1_width) - 1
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
    if geom.poly_type == PolyType.DIRECT:
        return packed & ((1 << geom.c0_width) - 1), 0, 0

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
    """Fixed-point polynomial evaluation model matching RTL Stage II-IV."""
    if geom.poly_type == PolyType.DIRECT:
        return (1 << geom.frac_width) + c0_u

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
        in_drop = geom.delta_width - geom.sq_in_width
        delta_sq_in = delta_s >> in_drop

        sq_full = delta_sq_in * delta_sq_in
        sq_full_bits = 2 * geom.sq_in_width - 1
        sq_drop = max(sq_full_bits - geom.sq_out_width, 0)
        delta_sq = sq_full >> sq_drop

        sq_frac = 2 * (geom.depth_exp2 + geom.sq_in_width) - sq_drop
        p2_raw = c2_s * delta_sq
        p2_shift = (geom.c2_frac_width + sq_frac) - geom.frac_width
        y_acc += p2_raw >> p2_shift

    return y_acc


def _curve_residual_spec(
    geom: LutGeometry,
    curve: CurveSpec,
    k_eff: int,
) -> tuple[tuple[int, ...], tuple[Decimal, ...]]:
    """Return active delta_lsb values and worst-case sub-LSB u tails for a curve."""
    if geom.poly_type == PolyType.DIRECT:
        return (0,), (DEC_ZERO, DEC_ONE / Decimal(1 << k_eff))

    has_custom_frac_width = geom.frac_width != (geom.mantissa_width + geom.guard_bits)
    u_src_bits = (
        geom.frac_width
        if (curve.continuous_u or has_custom_frac_width)
        else geom.mantissa_width
    )
    has_lsb = (k_eff + geom.delta_width) < u_src_bits
    lsb_vals: tuple[int, ...] = (0, 1) if has_lsb else (0,)
    eff_bits = k_eff + geom.delta_width + int(has_lsb)

    if curve.continuous_u:
        sub_step = DEC_ONE / Decimal(1 << eff_bits)
        return lsb_vals, (DEC_ZERO, sub_step)

    sub_lsb_bits = max(geom.mantissa_width - eff_bits, 0)
    if sub_lsb_bits > 0:
        max_tail = Decimal((1 << sub_lsb_bits) - 1) / Decimal(1 << geom.mantissa_width)
        return lsb_vals, (DEC_ZERO, max_tail)
    return lsb_vals, (DEC_ZERO,)


def _polish_segment_coeffs(
    geom: LutGeometry,
    curve: CurveSpec,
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

    sample_step = max(delta_count // 32, 1)
    sample_deltas = list(range(0, delta_count, sample_step))
    if (delta_count - 1) not in sample_deltas:
        sample_deltas.append(delta_count - 1)

    lsb_vals, sub_tails = _curve_residual_spec(geom, curve, k_eff)
    delta_scale = Decimal(1 << (k_eff + geom.delta_width))
    lsb_step = DEC_ONE / Decimal(1 << (k_eff + geom.delta_width + 1))

    ref_vals: list[tuple[int, int, Decimal]] = []
    for d_raw in sample_deltas:
        for d_lsb in lsb_vals:
            for tail in sub_tails:
                if (
                    u_lo == DEC_ZERO
                    and d_raw == 0
                    and d_lsb == 0
                    and tail == DEC_ZERO
                    and curve.skip_u0_exact
                ):
                    continue

                u_val = (
                    u_lo
                    + Decimal(d_raw) / delta_scale
                    + (lsb_step if d_lsb else DEC_ZERO)
                    + tail
                )
                if u_val <= DEC_ONE:
                    ref_vals.append((d_raw, d_lsb, curve.eval(u_val) * scale_wf))

    if not ref_vals:
        return c0_u, c1_s, c2_s

    max_valid_hw = (2 << geom.frac_width) - 1
    enforce_upper_bound = (
        geom.profile.tier_prefix == "GS_" and geom.poly_type == PolyType.LINEAR
    )

    best_c0 = c0_u
    best_err = Decimal("1e99")
    for cand_offset in range(-8, 9):
        cand_c0 = c0_u + cand_offset
        if not (0 <= cand_c0 <= c0_max):
            continue

        if enforce_upper_bound:
            hi_hw = max(
                eval_hw_poly_fixed(geom, cand_c0, c1_s, c2_s, 0, 0),
                eval_hw_poly_fixed(geom, cand_c0, c1_s, c2_s, delta_count - 1, 0),
            )
            if hi_hw > max_valid_hw:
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
    """Generate quantized LUT table for all regions in geom."""
    entries: list[QuantizedEntry] = []

    scale_c0 = Decimal(1 << geom.c0_width)
    scale_c1 = Decimal(1 << geom.c1_frac_width)
    scale_c2 = Decimal(1 << geom.c2_frac_width)

    c0_max = (1 << geom.c0_width) - 1
    c1_min = -(1 << (geom.c1_width - 1)) if geom.c1_width > 0 else 0
    c1_max = (1 << (geom.c1_width - 1)) - 1 if geom.c1_width > 0 else 0
    c2_min = -(1 << (geom.c2_width - 1)) if geom.c2_width > 0 else 0
    c2_max = (1 << (geom.c2_width - 1)) - 1 if geom.c2_width > 0 else 0

    for region in geom.regions:
        curve = get_curve_spec(region.curve)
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

            if geom.poly_type == PolyType.DIRECT:
                c0_dec = Decimal("0.5") * (curve.eval(seg_lo) + curve.eval(seg_hi))
                c1_dec = DEC_ZERO
                c2_dec = DEC_ZERO
            elif geom.poly_type == PolyType.LINEAR:
                c0_dec, c1_dec = fit_minimax_linear(curve, seg_lo, seg_hi)
                c2_dec = DEC_ZERO
            else:
                c0_dec, c1_dec, c2_dec = fit_minimax_quadratic(
                    curve, seg_lo, seg_hi
                )

            if half_tail > DEC_ZERO and geom.poly_type != PolyType.DIRECT:
                c0_dec += half_tail * c1_dec

            c0_u = round_nearest_int((c0_dec - DEC_ONE) * scale_c0)
            c1_s = (
                round_nearest_int(c1_dec * c1_mult * scale_c1)
                if geom.c1_width > 0
                else 0
            )
            c2_s = (
                round_nearest_int(c2_dec * c2_mult * scale_c2)
                if geom.poly_type == PolyType.QUADRATIC
                else 0
            )

            c0_u = max(0, min(c0_max, c0_u))
            c1_s = max(c1_min, min(c1_max, c1_s))
            c2_s = max(c2_min, min(c2_max, c2_s))

            c0_u, c1_s, c2_s = _polish_segment_coeffs(
                geom, curve, seg_lo, k_eff, c0_u, c1_s, c2_s
            )

            packed = pack_entry(geom, c0_u, c1_s, c2_s)
            entries.append(
                QuantizedEntry(
                    curve=region.curve,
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
        profile=src_geom.profile,
    )

    c0_shift = src_geom.c0_width - dst_geom.c0_width
    c1_shift = src_geom.c1_frac_width - dst_geom.c1_frac_width
    c2_shift = src_geom.c2_frac_width - dst_geom.c2_frac_width

    c0_max = (1 << dst_geom.c0_width) - 1
    c1_min = -(1 << (dst_geom.c1_width - 1)) if dst_geom.c1_width > 0 else 0
    c1_max = (1 << (dst_geom.c1_width - 1)) - 1 if dst_geom.c1_width > 0 else 0
    c2_min = -(1 << (dst_geom.c2_width - 1)) if dst_geom.c2_width > 0 else 0
    c2_max = (1 << (dst_geom.c2_width - 1)) - 1 if dst_geom.c2_width > 0 else 0

    truncated: list[QuantizedEntry] = []
    for entry in src_entries:
        c0_u = min(c0_max, round_shift_right_unsigned(entry.c0_u, c0_shift))
        c1_s = (
            max(
                c1_min,
                min(c1_max, round_shift_right_signed(entry.c1_s, c1_shift)),
            )
            if dst_geom.c1_width > 0
            else 0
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
    """Run ULP error evaluation across all active curves in geom."""
    effective_mantissa_width = geom.frac_width - geom.guard_bits
    mant_scale = Decimal(1 << effective_mantissa_width)
    delta_count = 1 << geom.delta_width

    active_curves: list[str] = []
    for region in geom.regions:
        if region.curve not in active_curves:
            active_curves.append(region.curve)

    acc: dict[str, list[float | int]] = {
        cid: [0.0, 0.0, 0.0, 0.0, 0, 0] for cid in active_curves
    }

    for region in geom.regions:
        curve = get_curve_spec(region.curve)
        k_eff = geom.depth_exp2 - region.depth_shift
        h_dec = DEC_ONE / Decimal(1 << k_eff)
        lsb_vals, sub_tails = _curve_residual_spec(geom, curve, k_eff)
        delta_scale = Decimal(1 << (k_eff + geom.delta_width))
        lsb_step = DEC_ONE / Decimal(1 << (k_eff + geom.delta_width + 1))

        cur = acc[region.curve]

        for seg in range(region.entry_count):
            entry = entries[region.base_addr + seg]
            u_lo = region.u_start + Decimal(seg) * h_dec

            if delta_count <= samples_per_segment:
                deltas = list(range(delta_count))
            else:
                step = max(delta_count // samples_per_segment, 1)
                deltas = list(range(0, delta_count, step))
                if (delta_count - 1) not in deltas:
                    deltas.append(delta_count - 1)

            for d_raw in deltas:
                for d_lsb in lsb_vals:
                    hw_fixed = eval_hw_poly_fixed(
                        geom, entry.c0_u, entry.c1_s, entry.c2_s, d_raw, d_lsb
                    )

                    min_norm_fixed = 1 << geom.frac_width
                    if hw_fixed < min_norm_fixed:
                        hw_fixed = min_norm_fixed

                    hw_pre_ulps = Decimal(hw_fixed) / Decimal(1 << geom.guard_bits)
                    hw_rne = _round_hw_output_rne(hw_fixed, geom.guard_bits)
                    hw_rtz = _round_hw_output_rtz(hw_fixed, geom.guard_bits)
                    hw_rup = _round_hw_output_rup(hw_fixed, geom.guard_bits)

                    for tail in sub_tails:
                        if (
                            u_lo == DEC_ZERO
                            and d_raw == 0
                            and d_lsb == 0
                            and tail == DEC_ZERO
                            and curve.skip_u0_exact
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

                        ref_val = curve.eval(u_dec)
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

    results: list[CurveErrorStats] = []
    for cid in active_curves:
        max_pre, max_rne, max_dir, worst_u, rne_exact, total_samples = acc[cid]
        results.append(
            CurveErrorStats(
                curve=cid,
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


def format_address_map(geom: LutGeometry) -> str:
    """Format prefix-packed ROM address map for RTL preproc integration."""
    header = (
        f"  {'Curve':<12s}  {'Domain':<11s}  {'Shift':>5s}  {'Prefix':<10s}  "
        f"{'IdxW':>4s}  {'Addr Range':<15s}  {'Entries':>7s}"
    )
    lines = [
        f"Address Map ({geom.profile.name}, k={geom.depth_exp2}, "
        f"addr={geom.addr_width}b, total={geom.total_entries}):",
        header,
        "  " + "-" * (len(header) - 2),
    ]
    for region in geom.regions:
        dom = f"[{float(region.u_start):.1f}, {float(region.u_end):.1f})"
        end_addr = region.base_addr + region.entry_count - 1
        addr_rng = f"{region.base_addr}..{end_addr}"
        lines.append(
            f"  {region.curve:<12s}  {dom:<11s}  {region.depth_shift:>5d}  "
            f"{region.prefix_str(geom.addr_width):<10s}  {region.idx_bits:>4d}  "
            f"{addr_rng:<15s}  {region.entry_count:>7d}"
        )
    return "\n".join(lines)


def format_report(
    geom: LutGeometry,
    stats: list[CurveErrorStats],
    *,
    show_map: bool = False,
) -> str:
    """Format geometry and ULP error summary."""
    total_kbit = (geom.total_entries * geom.data_width) / 1024.0
    poly_name = geom.poly_type.name
    num_curves = len(stats)
    header = (
        f"  {'Curve':<12s}  {'Pre-ULP':>7s}  {'RNE-ULP':>7s}  "
        f"{'Dir-ULP':>7s}  {'Exact':>7s}  {'Worst u':>8s}"
    )
    lines = [
        f"LUT [{geom.profile.name}]: M={geom.mantissa_width}, poly={poly_name}, "
        f"k={geom.depth_exp2} ({num_curves} curve{'s' if num_curves != 1 else ''}, "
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
            f"  {item.curve:<12s}  "
            f"{item.max_pre_round_ulp:>7.4f}  "
            f"{item.max_rne_ulp:>7.4f}  "
            f"{item.max_directed_ulp:>7.4f}  "
            f"{item.rne_exact_rate * 100:>6.2f}%  "
            f"{item.worst_u:>8.5f}"
        )
    if show_map:
        lines.append("")
        lines.append(format_address_map(geom))
    return "\n".join(lines)


def format_supported_list() -> str:
    """Format a human-readable catalog of registered functions and presets."""
    lines: list[str] = ["Supported Functions:"]
    fn_hdr = (
        f"  {'Function':<10s}  {'Aliases':<8s}  {'Curves':<22s}  "
        f"{'Mode':<11s}  Description"
    )
    lines.append(fn_hdr)
    lines.append("  " + "-" * (len(fn_hdr) - 2))
    for fname, fspec in FUNC_REGISTRY.items():
        aliases = ",".join(fspec.aliases) if fspec.aliases else "-"
        curves_str = ",".join(fspec.curves)
        specs = [get_curve_spec(cid) for cid in fspec.curves]
        if any(s.split_u is not None for s in specs):
            mode = "steep/split"
        elif any(s.steep for s in specs):
            mode = "steep"
        else:
            mode = "smooth"
        lines.append(
            f"  {fname:<10s}  {aliases:<8s}  {curves_str:<22s}  "
            f"{mode:<11s}  {fspec.description}"
        )

    lines.extend(["", "Registered Curves:"])
    cv_hdr = (
        f"  {'Curve':<12s}  {'Formula':<22s}  {'Deriv':<8s}  "
        f"{'Steep':<5s}  {'Split':<5s}  {'ContU':<5s}"
    )
    lines.append(cv_hdr)
    lines.append("  " + "-" * (len(cv_hdr) - 2))
    for cid, cspec in CURVE_REGISTRY.items():
        deriv_kind = "analytic" if cspec.deriv_fn is not None else "numeric"
        split_s = f"{float(cspec.split_u):.1f}" if cspec.split_u is not None else "-"
        lines.append(
            f"  {cid:<12s}  {cspec.formula:<22s}  {deriv_kind:<8s}  "
            f"{'yes' if cspec.steep else 'no':<5s}  {split_s:<5s}  "
            f"{'yes' if cspec.continuous_u else 'no':<5s}"
        )

    lines.extend(["", "Built-in Presets:"])
    pr_hdr = (
        f"  {'Preset':<8s}  {'Functions':<22s}  {'Tiers(k)':<9s}  "
        f"{'M23 Entries':>11s}  {'Package':<24s}  Description"
    )
    lines.append(pr_hdr)
    lines.append("  " + "-" * (len(pr_hdr) - 2))
    for pname, prof in PRESET_REGISTRY.items():
        tier_ks = "/".join(str(t.depth_exp2) for t in prof.tiers)
        m23_geom = compute_lut_geometry(MAX_MANTISSA_WIDTH, profile=prof)
        lines.append(
            f"  {pname:<8s}  {','.join(prof.funcs):<22s}  {tier_ks:<9s}  "
            f"{m23_geom.total_entries:>11d}  {prof.pkg_name:<24s}  "
            f"{prof.description}"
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
                f"// {geom.profile.name.upper()} External LUT ROM image "
                f"(M={geom.mantissa_width}, "
                f"EXT_LUT_DEPTH_EXP2={geom.depth_exp2}, "
                f"EXT_LUT_POLY_TYPE={poly_enum}, "
                f"EXT_LUT_GUARD_BITS={geom.guard_bits})",
                f"// LUT_ADDR_WIDTH={geom.addr_width}, "
                f"LUT_DATA_WIDTH={geom.data_width}, "
                f"ENTRIES={geom.total_entries}, "
                f"MAX_RNE_ULP={worst_rne:.4f}",
            ]
        )
        for region in geom.regions:
            lines.append(
                f"//   {region.prefix_str(geom.addr_width):<10s} "
                f"{region.curve:<12s} [{float(region.u_start):.1f}, {float(region.u_end):.1f}) "
                f"shift={region.depth_shift} entries={region.entry_count} "
                f"addr={region.base_addr}..{region.base_addr + region.entry_count - 1}"
            )
    for entry in entries:
        lines.append(f"{entry.packed:0{hex_digits}x}")
    return "\n".join(lines) + "\n"


def export_ext_sv_rom(
    geom: LutGeometry,
    entries: list[QuantizedEntry],
    stats: list[CurveErrorStats],
    module_name: str | None = None,
) -> str:
    """Export a standalone synchronous 1-cycle external LUT ROM SV module."""
    eff_module = module_name or geom.profile.default_ext_module
    hex_digits = (geom.data_width + 3) // 4
    worst_rne = max(s.max_rne_ulp for s in stats)
    poly_enum = (
        "LUT_POLY_QUADRATIC"
        if geom.poly_type == PolyType.QUADRATIC
        else "LUT_POLY_LINEAR"
    )
    lines = [
        "//+FHDR--------------------------------------------------------------------",
        LICENSE,
        "//-------------------------------------------------------------------------",
        f"// AUTO-GENERATED by gen_lut.py (profile={geom.profile.name}, "
        f"M={geom.mantissa_width}, k={geom.depth_exp2}, {poly_enum}, "
        f"G={geom.guard_bits}, max_rne_ulp={worst_rne:.4f})",
        "//-FHDR--------------------------------------------------------------------",
        "",
        f"module {eff_module} (",
        "    input  logic                  clk,",
        "    input  logic                  ce,",
        f"    input  logic [{geom.addr_width - 1}:0]".ljust(34) + "addr,",
        f"    output logic [{geom.data_width - 1}:0]".ljust(34) + "rdata",
        ");",
        "",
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
            f"endmodule : {eff_module}",
            "",
        ]
    )
    return "\n".join(lines)


def export_builtin_sv_pkg(
    profile: LutProfile | None = None,
    *,
    pkg_name: str | None = None,
    rtl_top: str | None = None,
) -> tuple[str, list[tuple[TierSpec, LutGeometry, list[CurveErrorStats]]]]:
    """Generate a built-in 3-tier SystemVerilog LUT table package."""
    active_profile = profile if profile is not None else get_preset_profile(DEFAULT_PRESET)
    eff_pkg = pkg_name or active_profile.pkg_name
    eff_top = rtl_top or active_profile.rtl_top

    tier_summaries: list[tuple[TierSpec, LutGeometry, list[CurveErrorStats]]] = []
    body_lines: list[str] = []

    for tier in active_profile.tiers:
        geom = compute_lut_geometry(
            mantissa_width=tier.max_mantissa,
            depth_exp2=tier.depth_exp2,
            poly_type=tier.poly_type,
            guard_bits=tier.guard_bits,
            profile=active_profile,
        )
        entries = generate_lut_table(geom)
        stats = evaluate_lut_errors(geom, entries, samples_per_segment=512)
        tier_summaries.append((tier, geom, stats))

        hex_digits = (geom.data_width + 3) // 4
        worst_pre = max(s.max_pre_round_ulp for s in stats)
        worst_rne = max(s.max_rne_ulp for s in stats)
        prefix = f"{active_profile.tier_prefix}{tier.name}"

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
        f"// FILE NAME: {eff_pkg}.sv",
        "// AUTHOR:    Onodera Tsusaki (generated by proj/scripts/gen_lut.py)",
        "// EMAIL:     apertureelectronic@outlook.com",
        "//-------------------------------------------------------------------------",
        f"// PURPOSE: Built-in 3-tier Remez minimax LUT tables for {eff_top}.",
        "//          Do not edit manually; regenerate via proj/scripts/gen_lut.py.",
        "//-FHDR--------------------------------------------------------------------",
        "",
        "`ifndef USE_DEFAULT_NETTYPE_WIRE",
        "`default_nettype none",
        "`else",
        "`default_nettype wire",
        "`endif",
        "",
        f"package {eff_pkg};",
        "    // Only one tier is selected per elaboration; ignore unused tiers.",
        "    /* verilator lint_off UNUSEDPARAM */",
        "",
    ]
    footer = [
        "    /* verilator lint_on UNUSEDPARAM */",
        f"endpackage : {eff_pkg}",
        "",
    ]
    return "\n".join(header + body_lines + footer), tier_summaries


def _warn_curve_bounds(profile: LutProfile) -> None:
    """Emit warnings to stderr if any curve violates HSF4 datapath bounds."""
    for cid in profile.curves:
        issues = validate_curve_hardware_bounds(get_curve_spec(cid))
        for msg in issues:
            print(f"WARNING: {msg}", file=sys.stderr)


def run_verify_tiers(
    samples_per_segment: int,
    profile: LutProfile,
) -> int:
    """Verify all 3 built-in tiers across every M in [1, 23]."""
    _warn_curve_bounds(profile)
    print(f"Verifying built-in 3-tier LUT tables for [{profile.name}] across M = 1..23:")
    header = (
        f"{'M':>2s}  {'Tier':<5s}  {'k':>2s}  {'Entries':>7s}  {'Poly':<9s}  "
        f"{'DataW':>5s}  {'Pre-ULP':>7s}  {'RNE-ULP':>7s}  {'Dir-ULP':>7s}  Status"
    )
    print(header)
    print("-" * len(header))

    tier_cache: dict[int, tuple[LutGeometry, list[QuantizedEntry]]] = {}
    all_passed = True

    for mant in range(MIN_MANTISSA_WIDTH, MAX_MANTISSA_WIDTH + 1):
        tier = select_builtin_tier(mant, profile=profile)
        if tier.tier_id not in tier_cache:
            top_geom = compute_lut_geometry(
                mantissa_width=tier.max_mantissa,
                depth_exp2=tier.depth_exp2,
                poly_type=tier.poly_type,
                guard_bits=tier.guard_bits,
                profile=profile,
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
            f"{cur_geom.total_entries:>7d}  {cur_geom.poly_type.name:<9s}  "
            f"{cur_geom.data_width:>5d}  {worst_pre:>7.4f}  {worst_rne:>7.4f}  "
            f"{worst_dir:>7.4f}  {'PASS' if passed else 'FAIL'}"
        )

    return 0 if all_passed else 1


def run_recommend(
    mantissa_width: int,
    samples_per_segment: int,
    profile: LutProfile,
) -> int:
    """Scan candidate (poly_type, k, G) options and print a comparison table."""
    _warn_curve_bounds(profile)
    base_tier = select_builtin_tier(mantissa_width, profile=profile)
    base_k = base_tier.depth_exp2

    candidates: list[tuple[PolyType, int, int]] = []
    if mantissa_width <= 7:
        candidates = [
            (PolyType.LINEAR, max(base_k - 1, 1), 4),
            (PolyType.LINEAR, base_k, 4),
            (PolyType.LINEAR, base_k + 1, 4),
            (PolyType.LINEAR, base_k + 1, 5),
        ]
    elif mantissa_width <= 11:
        candidates = [
            (PolyType.LINEAR, max(base_k - 1, 1), 4),
            (PolyType.LINEAR, base_k, 4),
            (PolyType.LINEAR, base_k + 1, 5),
            (PolyType.QUADRATIC, max(base_k - 2, 2), 4),
            (PolyType.QUADRATIC, max(base_k - 1, 2), 4),
        ]
    else:
        candidates = [
            (PolyType.QUADRATIC, max(base_k - 1, 2), 4),
            (PolyType.QUADRATIC, base_k, 4),
            (PolyType.QUADRATIC, base_k + 1, 4),
            (PolyType.QUADRATIC, base_k + 1, 5),
            (PolyType.QUADRATIC, base_k + 2, 5),
        ]

    print(
        f"LUT trade-off sweep for [{profile.name}], MANTISSA_WIDTH={mantissa_width}:"
    )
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
            profile=profile,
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
        "direct": PolyType.DIRECT,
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
            "Generate and verify Remez minimax LUT tables for HSF4-family IPs."
        )
    )
    parser.add_argument(
        "--list-funcs",
        action="store_true",
        help="List all supported functions, curves, and built-in presets and exit.",
    )
    parser.add_argument(
        "--extra-funcs",
        type=Path,
        action="append",
        default=[],
        help="Optional Python file(s) registering additional custom curves/functions.",
    )
    sel_group = parser.add_mutually_exclusive_group()
    sel_group.add_argument(
        "--preset",
        type=str,
        default=None,
        help=f"Named LUT preset (default: {DEFAULT_PRESET}; use --list-funcs to list).",
    )
    sel_group.add_argument(
        "--funcs",
        type=str,
        default=None,
        help="Comma-separated custom function list (e.g. 'exp', 'rcp,rsqrt', 'sqrt').",
    )
    parser.add_argument(
        "--layout",
        choices=("packed", "uniform"),
        default="packed",
        help="Region packing policy for --funcs (default: packed).",
    )
    parser.add_argument(
        "--show-map",
        action="store_true",
        help="Print the prefix-packed ROM address map table.",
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
        help="Base LUT depth exponent k (0 = auto by tier).",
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
        "--pkg-name",
        type=str,
        default=None,
        help="Override SystemVerilog package name for --gen-pkg.",
    )
    parser.add_argument(
        "--rtl-top",
        type=str,
        default=None,
        help="Override target RTL top name in --gen-pkg header comments.",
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
        default=None,
        help="Module name when --format=sv (default: profile-specific).",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output path for external ROM image export.",
    )
    return parser


def _resolve_cli_profile(args: argparse.Namespace) -> LutProfile:
    """Resolve active LutProfile from --preset / --funcs CLI arguments."""
    if args.funcs is not None:
        raw_funcs = [tok.strip() for tok in args.funcs.split(",") if tok.strip()]
        return build_custom_profile(
            raw_funcs,
            layout=args.layout,
            pkg_name=args.pkg_name,
            rtl_top=args.rtl_top,
            default_ext_module=args.module_name,
        )
    preset_name = args.preset if args.preset is not None else DEFAULT_PRESET
    return get_preset_profile(preset_name)


def main(argv: list[str] | None = None) -> int:
    """CLI entry point."""
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    for extra_path in args.extra_funcs:
        load_extra_funcs_module(extra_path)

    if args.list_funcs:
        print(format_supported_list())
        return 0

    try:
        profile = _resolve_cli_profile(args)
    except ValueError as exc:
        parser.error(str(exc))

    if args.verify_tiers:
        return run_verify_tiers(samples_per_segment=args.samples, profile=profile)

    if args.recommend:
        return run_recommend(
            mantissa_width=args.mantissa,
            samples_per_segment=args.samples,
            profile=profile,
        )

    if args.gen_pkg is not None:
        _warn_curve_bounds(profile)
        pkg_text, summaries = export_builtin_sv_pkg(
            profile=profile,
            pkg_name=args.pkg_name,
            rtl_top=args.rtl_top,
        )
        args.gen_pkg.parent.mkdir(parents=True, exist_ok=True)
        args.gen_pkg.write_text(pkg_text, encoding="utf-8")
        print(f"Wrote built-in LUT package to {args.gen_pkg}")
        for tier, geom, stats in summaries:
            print(f"\n[{tier.name}]")
            print(format_report(geom, stats, show_map=args.show_map))
        return 0

    _warn_curve_bounds(profile)
    geom = compute_lut_geometry(
        mantissa_width=args.mantissa,
        depth_exp2=args.depth_exp2,
        poly_type=args.poly_type,
        guard_bits=args.guard_bits,
        profile=profile,
    )
    entries = generate_lut_table(geom)
    stats = evaluate_lut_errors(
        geom, entries, samples_per_segment=args.samples
    )
    print(format_report(geom, stats, show_map=args.show_map))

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
