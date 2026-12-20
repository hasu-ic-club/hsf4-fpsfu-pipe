#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#
# Licensed under the Solderpad Hardware License v 2.1 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# https://solderpad.org/licenses/SHL-2.1/
#-------------------------------------------------------------------------
# FILE NAME: lut_funcs.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 0.1
# VERSION DESCRIPTION: Initial version
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 0.1        O. Tsusaki    2026/12/19    Initial version
#                                        Extracted declarative curve,
#                                        function, preset, and prefix-
#                                        packing layout registry from
#                                        gen_lut.py.
#-------------------------------------------------------------------------
# PURPOSE: Declarative curve/function/preset definitions.
#          Support automatic numerical differentiation/root-finding for curves.
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal, getcontext
from enum import IntEnum
import importlib.util
from pathlib import Path
from typing import Callable, Sequence


# High-precision arithmetic context for exact reference & Remez fitting.
# Must be configured before computing DEC_LN2 and DEC_SQRT2.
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

# Finite-difference steps for 50-digit Decimal numerical differentiation
_NUM_DIFF_H1 = Decimal("1e-16")
_NUM_DIFF_H2 = Decimal("1e-11")


class PolyType(IntEnum):
    """Polynomial approximation degree matching RTL lut_poly_type_e."""

    AUTO = 0
    LINEAR = 1
    QUADRATIC = 2
    DIRECT = 3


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
    frac_width: int | None = None      # Override internal fractional width W_F (default: M + G)
    delta_width: int | None = None     # Override centered residual width (default: derived from W_F and k)
    c1_frac_width: int | None = None   # Override c1 fractional width F1 (default: max(W_F - k - 1, 1))
    c1_int_bits: int = 3               # Signed integer bits of c1 including sign (3: Q3.F1, 2: Q2.F1)


# Default 3-tier schedules:
# - STEEP_TIERS: for function sets containing rcp or rsqrt (k = 4 / 6 / 7)
# - SMOOTH_TIERS: for smooth-only function sets like exp/exp2 or sqrt (k = 3 / 5 / 6)
STEEP_BUILTIN_TIERS: tuple[TierSpec, ...] = (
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

SMOOTH_BUILTIN_TIERS: tuple[TierSpec, ...] = (
    TierSpec(
        tier_id=0,
        name="TIER0",
        min_mantissa=1,
        max_mantissa=7,
        depth_exp2=3,
        poly_type=PolyType.LINEAR,
    ),
    TierSpec(
        tier_id=1,
        name="TIER1",
        min_mantissa=8,
        max_mantissa=11,
        depth_exp2=5,
        poly_type=PolyType.LINEAR,
    ),
    TierSpec(
        tier_id=2,
        name="TIER2",
        min_mantissa=12,
        max_mantissa=23,
        depth_exp2=6,
        poly_type=PolyType.QUADRATIC,
    ),
)


def find_root_newton_bisect(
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


@dataclass(frozen=True)
class CurveSpec:
    """Declarative specification for one normalized LUT curve g(u) on u in [0, 1].

    Hardware datapath invariants:
      - g(u) must lie in [1, 2] on [0, 1] (implicit leading 1.xxx in c0).
      - Scaled polynomial coefficients c1, c2 must fit in signed Q3.F [-4, 4).
      - deriv_fn, deriv2_fn, and inv_deriv_fn are optional; high-precision
        numerical differentiation and root finding are used automatically when
        omitted.
    """

    id: str
    formula: str
    eval_fn: Callable[[Decimal], Decimal]
    deriv_fn: Callable[[Decimal], Decimal] | None = None
    deriv2_fn: Callable[[Decimal], Decimal] | None = None
    inv_deriv_fn: Callable[[Decimal], Decimal] | None = None
    steep: bool = False
    split_u: Decimal | None = None
    continuous_u: bool = False
    skip_u0_exact: bool = False

    def eval(self, u: Decimal) -> Decimal:
        """Evaluate g(u) on u in [0, 1]."""
        return self.eval_fn(u)

    def deriv(self, u: Decimal) -> Decimal:
        """Evaluate first derivative g'(u) (analytic or 50-digit numeric)."""
        if self.deriv_fn is not None:
            return self.deriv_fn(u)

        h = _NUM_DIFF_H1
        if u - h >= DEC_ZERO and u + h <= DEC_ONE:
            return (self.eval_fn(u + h) - self.eval_fn(u - h)) / (DEC_TWO * h)
        if u + DEC_TWO * h <= DEC_ONE:
            return (
                -Decimal(3) * self.eval_fn(u)
                + Decimal(4) * self.eval_fn(u + h)
                - self.eval_fn(u + DEC_TWO * h)
            ) / (DEC_TWO * h)
        return (
            Decimal(3) * self.eval_fn(u)
            - Decimal(4) * self.eval_fn(u - h)
            + self.eval_fn(u - DEC_TWO * h)
        ) / (DEC_TWO * h)

    def deriv2(self, u: Decimal) -> Decimal:
        """Evaluate second derivative g''(u) (analytic or 50-digit numeric)."""
        if self.deriv2_fn is not None:
            return self.deriv2_fn(u)

        h = _NUM_DIFF_H2
        if u - h >= DEC_ZERO and u + h <= DEC_ONE:
            return (
                self.eval_fn(u + h)
                - DEC_TWO * self.eval_fn(u)
                + self.eval_fn(u - h)
            ) / (h * h)
        if u + DEC_TWO * h <= DEC_ONE:
            return (
                self.eval_fn(u)
                - DEC_TWO * self.eval_fn(u + h)
                + self.eval_fn(u + DEC_TWO * h)
            ) / (h * h)
        return (
            self.eval_fn(u)
            - DEC_TWO * self.eval_fn(u - h)
            + self.eval_fn(u - DEC_TWO * h)
        ) / (h * h)

    def inv_deriv(
        self,
        slope: Decimal,
        seg_lo: Decimal,
        seg_hi: Decimal,
    ) -> Decimal:
        """Solve g'(u) = slope on [seg_lo, seg_hi]."""
        if self.inv_deriv_fn is not None:
            return self.inv_deriv_fn(slope)

        return find_root_newton_bisect(
            lambda u: self.deriv(u) - slope,
            self.deriv2,
            seg_lo,
            seg_hi,
        )


@dataclass(frozen=True)
class FuncSpec:
    """User-selectable mathematical function mapped to one or more LUT curves."""

    name: str
    curves: tuple[str, ...]
    description: str
    aliases: tuple[str, ...] = ()


@dataclass(frozen=True)
class LutRegion:
    """Contiguous ROM address region for one curve sub-domain."""

    curve: str          # CurveSpec.id
    u_start: Decimal    # Sub-domain start in [0, 1)
    u_end: Decimal      # Sub-domain end in (0, 1]
    depth_shift: int    # 0 for full-depth (k_eff = k), 1 for half-depth (k_eff = k - 1)
    entry_count: int    # Power-of-two number of ROM entries in this region
    base_addr: int = 0  # Contiguous start address in ROM

    @property
    def idx_bits(self) -> int:
        return self.entry_count.bit_length() - 1

    def prefix_str(self, addr_width: int) -> str:
        """Return SystemVerilog binary prefix literal (or '(none)' if no prefix)."""
        prefix_bits = addr_width - self.idx_bits
        if prefix_bits <= 0:
            return "(none)"
        prefix_val = self.base_addr >> self.idx_bits
        return f"{prefix_bits}'b{prefix_val:0{prefix_bits}b}"


@dataclass(frozen=True)
class LutProfile:
    """Complete LUT layout & packaging configuration for a preset or custom set."""

    name: str
    funcs: tuple[str, ...]
    description: str
    tiers: tuple[TierSpec, ...]
    layout: str = "packed"
    pkg_name: str = "hsf4_lut_tables_pkg"
    rtl_top: str = "hsf4_fpsfu_pipe"
    default_ext_module: str = "hsf4_ext_lut_rom"
    fixed_region_builder: Callable[[int], tuple[LutRegion, ...]] | None = None
    tier_prefix: str = ""

    @property
    def curves(self) -> tuple[str, ...]:
        ordered: list[str] = []
        seen: set[str] = set()
        for fname in self.funcs:
            fspec = get_func_spec(fname)
            for cid in fspec.curves:
                if cid not in seen:
                    seen.add(cid)
                    ordered.append(cid)
        return tuple(ordered)

    def build_regions(self, depth_exp2: int) -> tuple[LutRegion, ...]:
        """Build ordered, prefix-aligned ROM regions for base depth k."""
        if self.fixed_region_builder is not None:
            return self.fixed_region_builder(depth_exp2)
        return build_composed_regions(
            self.curves, depth_exp2=depth_exp2, layout=self.layout
        )


# -----------------------------------------------------------------------------
# Global registries
# -----------------------------------------------------------------------------

CURVE_REGISTRY: dict[str, CurveSpec] = {}
FUNC_REGISTRY: dict[str, FuncSpec] = {}
FUNC_ALIASES: dict[str, str] = {}
PRESET_REGISTRY: dict[str, LutProfile] = {}

# Canonical tie-breaker order for built-in curves when packing identical block sizes
_CANONICAL_CURVE_ORDER: dict[str, int] = {
    "rcp": 0,
    "rsqrt_even": 1,
    "rsqrt_odd": 2,
    "exp2": 3,
    "sqrt_even": 4,
    "sqrt_odd": 5,
}


def register_curve(spec: CurveSpec, *, overwrite: bool = False) -> CurveSpec:
    """Register a normalized curve specification in CURVE_REGISTRY."""
    key = spec.id.strip().lower()
    if not key:
        raise ValueError("CurveSpec.id must be non-empty")
    if key in CURVE_REGISTRY and not overwrite:
        raise ValueError(f"Curve {key!r} is already registered")
    if spec.split_u is not None and not (DEC_ZERO < spec.split_u < DEC_ONE):
        raise ValueError(
            f"Curve {key!r} split_u must be strictly in (0, 1), got {spec.split_u}"
        )
    if spec.split_u is not None and spec.split_u != DEC_HALF:
        raise ValueError(
            f"Curve {key!r} split_u currently supports only 0.5 for power-of-two "
            f"prefix packing, got {spec.split_u}"
        )
    normalized = CurveSpec(
        id=key,
        formula=spec.formula,
        eval_fn=spec.eval_fn,
        deriv_fn=spec.deriv_fn,
        deriv2_fn=spec.deriv2_fn,
        inv_deriv_fn=spec.inv_deriv_fn,
        steep=spec.steep,
        split_u=spec.split_u,
        continuous_u=spec.continuous_u,
        skip_u0_exact=spec.skip_u0_exact,
    )
    CURVE_REGISTRY[key] = normalized
    return normalized


def register_func(
    name: str,
    curves: Sequence[CurveSpec | str],
    description: str,
    aliases: Sequence[str] = (),
    *,
    overwrite: bool = False,
) -> FuncSpec:
    """Register a user-selectable function (and any inline CurveSpec definitions)."""
    key = name.strip().lower()
    if not key:
        raise ValueError("Function name must be non-empty")
    if key in FUNC_REGISTRY and not overwrite:
        raise ValueError(f"Function {key!r} is already registered")

    curve_ids: list[str] = []
    for item in curves:
        if isinstance(item, CurveSpec):
            reg = register_curve(item, overwrite=overwrite)
            curve_ids.append(reg.id)
        else:
            cid = item.strip().lower()
            if cid not in CURVE_REGISTRY:
                raise ValueError(
                    f"Function {key!r} references unknown curve {cid!r}"
                )
            curve_ids.append(cid)

    if not curve_ids:
        raise ValueError(f"Function {key!r} must map to at least one curve")

    norm_aliases = tuple(a.strip().lower() for a in aliases if a.strip())
    for alias in norm_aliases:
        if alias in FUNC_REGISTRY and alias != key and not overwrite:
            raise ValueError(
                f"Alias {alias!r} collides with existing function"
            )
        if alias in FUNC_ALIASES and FUNC_ALIASES[alias] != key and not overwrite:
            raise ValueError(
                f"Alias {alias!r} already points to {FUNC_ALIASES[alias]!r}"
            )
        FUNC_ALIASES[alias] = key

    spec = FuncSpec(
        name=key,
        curves=tuple(curve_ids),
        description=description,
        aliases=norm_aliases,
    )
    FUNC_REGISTRY[key] = spec
    return spec


def register_preset(profile: LutProfile, *, overwrite: bool = False) -> LutProfile:
    """Register a named preset profile in PRESET_REGISTRY."""
    key = profile.name.strip().lower()
    if not key:
        raise ValueError("Preset name must be non-empty")
    if key in PRESET_REGISTRY and not overwrite:
        raise ValueError(f"Preset {key!r} is already registered")
    PRESET_REGISTRY[key] = profile
    return profile


def resolve_func_name(name: str) -> str:
    """Resolve function name or alias to its canonical FUNC_REGISTRY key."""
    key = name.strip().lower()
    if key in FUNC_REGISTRY:
        return key
    if key in FUNC_ALIASES:
        return FUNC_ALIASES[key]
    available = ", ".join(sorted(FUNC_REGISTRY.keys()))
    raise ValueError(
        f"Unknown function {name!r}. Available functions: {available} "
        f"(use --list-funcs for details)."
    )


def get_func_spec(name: str) -> FuncSpec:
    return FUNC_REGISTRY[resolve_func_name(name)]


def get_curve_spec(curve_id: str) -> CurveSpec:
    key = curve_id.strip().lower()
    if key not in CURVE_REGISTRY:
        raise ValueError(f"Unknown curve {curve_id!r}")
    return CURVE_REGISTRY[key]


def get_preset_profile(name: str) -> LutProfile:
    key = name.strip().lower()
    if key not in PRESET_REGISTRY:
        available = ", ".join(sorted(PRESET_REGISTRY.keys()))
        raise ValueError(
            f"Unknown preset {name!r}. Available presets: {available} "
            f"(use --list-funcs for details)."
        )
    return PRESET_REGISTRY[key]


def load_extra_funcs_module(path: Path) -> None:
    """Dynamically load a user Python file that registers custom curves/functions."""
    resolved = path.resolve()
    if not resolved.is_file():
        raise FileNotFoundError(f"Extra function file not found: {resolved}")
    mod_name = f"hsf4_extra_funcs_{resolved.stem}"
    spec = importlib.util.spec_from_file_location(mod_name, resolved)
    if spec is None or spec.loader is None:
        raise ImportError(f"Unable to load Python module from {resolved}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)


# -----------------------------------------------------------------------------
# Region assignment & prefix packing
# -----------------------------------------------------------------------------

def _assign_contiguous_addresses(
    regions: Sequence[LutRegion],
) -> tuple[LutRegion, ...]:
    """Assign contiguous base_addr values and verify power-of-two prefix alignment."""
    placed: list[LutRegion] = []
    offset = 0
    for region in regions:
        cnt = region.entry_count
        if cnt <= 0 or (cnt & (cnt - 1)) != 0:
            raise ValueError(
                f"Region entry_count must be a power of two, got {cnt} "
                f"for curve {region.curve!r}"
            )
        if offset % cnt != 0:
            raise ValueError(
                f"Region for curve {region.curve!r} (entries={cnt}) at "
                f"base_addr={offset} is not aligned to its entry_count"
            )
        placed.append(
            LutRegion(
                curve=region.curve,
                u_start=region.u_start,
                u_end=region.u_end,
                depth_shift=region.depth_shift,
                entry_count=cnt,
                base_addr=offset,
            )
        )
        offset += cnt
    return tuple(placed)


def build_hsf4_fixed_regions(depth_exp2: int) -> tuple[LutRegion, ...]:
    """Fixed 6-curve prefix-packed ROM layout matching hsf4_preproc RTL exactly."""
    k = depth_exp2
    full_cnt = 1 << k
    half_cnt = 1 << (k - 1)

    if k >= 2:
        quarter_cnt = 1 << (k - 2)
        raw = (
            LutRegion("rcp", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_even", DEC_ZERO, DEC_HALF, 0, half_cnt),
            LutRegion("rsqrt_odd", DEC_ZERO, DEC_HALF, 0, half_cnt),
            LutRegion("rsqrt_even", DEC_HALF, DEC_ONE, 1, quarter_cnt),
            LutRegion("rsqrt_odd", DEC_HALF, DEC_ONE, 1, quarter_cnt),
            LutRegion("exp2", DEC_ZERO, DEC_ONE, 1, half_cnt),
            LutRegion("sqrt_even", DEC_ZERO, DEC_ONE, 1, half_cnt),
            LutRegion("sqrt_odd", DEC_ZERO, DEC_ONE, 1, half_cnt),
        )
    else:
        # Fallback uniform layout for k == 1 (8 total entries)
        raw = (
            LutRegion("rcp", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_even", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_odd", DEC_ZERO, DEC_ONE, 1, half_cnt),
            LutRegion("exp2", DEC_ZERO, DEC_ONE, 1, half_cnt),
            LutRegion("sqrt_even", DEC_ZERO, DEC_ONE, 1, half_cnt),
            LutRegion("sqrt_odd", DEC_ZERO, DEC_ONE, 1, half_cnt),
        )
    return _assign_contiguous_addresses(raw)


def build_hsf4r_fixed_regions(depth_exp2: int) -> tuple[LutRegion, ...]:
    """Fixed 3-curve prefix-packed ROM layout for HSF4R (rcp + rsqrt).

    Matches the first 2.5 * 2^k contiguous entries of HSF4 (zero address holes).
    """
    k = depth_exp2
    full_cnt = 1 << k
    half_cnt = 1 << (k - 1)

    if k >= 2:
        quarter_cnt = 1 << (k - 2)
        raw = (
            LutRegion("rcp", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_even", DEC_ZERO, DEC_HALF, 0, half_cnt),
            LutRegion("rsqrt_odd", DEC_ZERO, DEC_HALF, 0, half_cnt),
            LutRegion("rsqrt_even", DEC_HALF, DEC_ONE, 1, quarter_cnt),
            LutRegion("rsqrt_odd", DEC_HALF, DEC_ONE, 1, quarter_cnt),
        )
    else:
        raw = (
            LutRegion("rcp", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_even", DEC_ZERO, DEC_ONE, 0, full_cnt),
            LutRegion("rsqrt_odd", DEC_ZERO, DEC_ONE, 1, half_cnt),
        )
    return _assign_contiguous_addresses(raw)


def build_composed_regions(
    curve_ids: Sequence[str],
    depth_exp2: int,
    layout: str = "packed",
) -> tuple[LutRegion, ...]:
    """Build prefix-aligned ROM regions for an arbitrary curve subset.

    In 'packed' mode:
      - If all curves are smooth (steep == False), every curve uses full depth
        (depth_shift = 0, 2^k entries).
      - If any steep curve is present, smooth curves use half depth
        (depth_shift = 1, 2^(k-1) entries), and steep curves with split_u == 0.5
        split into [0, 0.5) at depth_shift = 0 (2^(k-1)) and [0.5, 1) at
        depth_shift = 1 (2^(k-2)) when k >= 2.
      - Regions are sorted by descending entry_count (canonical tie-break),
        guaranteeing zero address holes and pure bit-concatenation addressing.

    In 'uniform' mode:
      - Every curve uses a single full-depth region (depth_shift = 0, 2^k).
    """
    if layout not in ("packed", "uniform"):
        raise ValueError(f"Unsupported layout {layout!r}; expected 'packed' or 'uniform'")

    specs = [get_curve_spec(cid) for cid in curve_ids]
    if not specs:
        raise ValueError("Cannot build LUT regions for an empty curve set")

    k = depth_exp2
    full_cnt = 1 << k
    half_cnt = 1 << (k - 1)

    has_steep = any(spec.steep for spec in specs)
    raw: list[tuple[int, int, LutRegion]] = []

    for input_idx, spec in enumerate(specs):
        tie_key = _CANONICAL_CURVE_ORDER.get(spec.id, 1000 + input_idx)
        if layout == "uniform":
            raw.append(
                (
                    -full_cnt,
                    tie_key,
                    LutRegion(spec.id, DEC_ZERO, DEC_ONE, 0, full_cnt),
                )
            )
            continue

        if not has_steep:
            # All curves are smooth: run every curve at full depth k
            raw.append(
                (
                    -full_cnt,
                    tie_key,
                    LutRegion(spec.id, DEC_ZERO, DEC_ONE, 0, full_cnt),
                )
            )
        elif spec.steep:
            if spec.split_u == DEC_HALF and k >= 2:
                quarter_cnt = 1 << (k - 2)
                raw.append(
                    (
                        -half_cnt,
                        tie_key,
                        LutRegion(spec.id, DEC_ZERO, DEC_HALF, 0, half_cnt),
                    )
                )
                raw.append(
                    (
                        -quarter_cnt,
                        tie_key,
                        LutRegion(spec.id, DEC_HALF, DEC_ONE, 1, quarter_cnt),
                    )
                )
            else:
                raw.append(
                    (
                        -full_cnt,
                        tie_key,
                        LutRegion(spec.id, DEC_ZERO, DEC_ONE, 0, full_cnt),
                    )
                )
        else:
            # Smooth curve paired with steep curve(s): half depth saves 50% ROM
            raw.append(
                (
                    -half_cnt,
                    tie_key,
                    LutRegion(spec.id, DEC_ZERO, DEC_ONE, 1, half_cnt),
                )
            )

    # Descending entry_count guarantees every base_addr is aligned to entry_count
    raw.sort(key=lambda item: (item[0], item[1]))
    return _assign_contiguous_addresses([item[2] for item in raw])


def build_custom_profile(
    funcs: Sequence[str],
    *,
    layout: str = "packed",
    name: str | None = None,
    pkg_name: str | None = None,
    rtl_top: str | None = None,
    default_ext_module: str | None = None,
) -> LutProfile:
    """Create a composable LutProfile from an arbitrary sequence of function names."""
    resolved: list[str] = []
    seen: set[str] = set()
    for raw_name in funcs:
        canon = resolve_func_name(raw_name)
        if canon not in seen:
            seen.add(canon)
            resolved.append(canon)
    if not resolved:
        raise ValueError("At least one function must be specified")

    # Determine whether any curve in the selection is steep
    curves: list[str] = []
    for fname in resolved:
        for cid in get_func_spec(fname).curves:
            if cid not in curves:
                curves.append(cid)
    has_steep = any(get_curve_spec(cid).steep for cid in curves)
    tiers = STEEP_BUILTIN_TIERS if has_steep else SMOOTH_BUILTIN_TIERS

    joined = "_".join(resolved)
    prof_name = name or f"custom({','.join(resolved)})"
    return LutProfile(
        name=prof_name,
        funcs=tuple(resolved),
        description=f"Custom function set: {', '.join(resolved)} ({layout} layout)",
        tiers=tiers,
        layout=layout,
        pkg_name=pkg_name or f"hsf4_{joined}_lut_tables_pkg",
        rtl_top=rtl_top or f"hsf4_{joined}_pipe",
        default_ext_module=default_ext_module or f"hsf4_{joined}_ext_lut_rom",
        fixed_region_builder=None,
    )


def validate_curve_hardware_bounds(
    spec: CurveSpec,
    samples: int = 65,
) -> list[str]:
    """Check whether a curve satisfies HSF4 datapath bounds on u in [0, 1].

    Returns a list of human-readable warning/error messages (empty if valid).
    """
    issues: list[str] = []
    min_y = Decimal("1e99")
    max_y = Decimal("-1e99")
    max_abs_d1 = DEC_ZERO
    max_abs_d2 = DEC_ZERO

    denom = Decimal(max(samples - 1, 1))
    for i in range(samples):
        u = Decimal(i) / denom
        y = spec.eval(u)
        if y < min_y:
            min_y = y
        if y > max_y:
            max_y = y
        d1 = abs(spec.deriv(u))
        if d1 > max_abs_d1:
            max_abs_d1 = d1
        d2 = abs(spec.deriv2(u))
        if d2 > max_abs_d2:
            max_abs_d2 = d2

    eps = Decimal("1e-12")
    if min_y < DEC_ONE - eps or max_y > DEC_TWO + eps:
        issues.append(
            f"Curve {spec.id!r}: g(u) range [{float(min_y):.6f}, {float(max_y):.6f}] "
            f"lies outside HSF4 datapath [1.0, 2.0] (implicit leading 1.xxx in c0)."
        )
    if max_abs_d1 >= Decimal(4):
        issues.append(
            f"Curve {spec.id!r}: max |g'(u)| = {float(max_abs_d1):.4f} >= 4.0 "
            f"(exceeds signed Q3.F1 range [-4, 4))."
        )
    if max_abs_d2 >= Decimal(8):
        issues.append(
            f"Curve {spec.id!r}: max |g''(u)|/2 = {float(max_abs_d2 / DEC_TWO):.4f} >= 4.0 "
            f"(c2 may exceed signed Q3.F2 range [-4, 4))."
        )
    return issues


# -----------------------------------------------------------------------------
# Built-in HSF4 curve, function, and preset definitions
# -----------------------------------------------------------------------------

def _register_builtins() -> None:
    # 1. Built-in curves with closed-form analytic derivatives

    # rcp(x), 1/x
    register_curve(
        CurveSpec(
            id="rcp",
            formula="2 / (1 + u)",
            eval_fn=lambda u: DEC_TWO / (DEC_ONE + u),
            deriv_fn=lambda u: -DEC_TWO / ((DEC_ONE + u) * (DEC_ONE + u)),
            deriv2_fn=lambda u: Decimal(4) / ((DEC_ONE + u) * (DEC_ONE + u) * (DEC_ONE + u)),
            inv_deriv_fn=lambda s: (-DEC_TWO / s).sqrt() - DEC_ONE,
            steep=True,
            split_u=None,
            continuous_u=False,
            skip_u0_exact=True,
        )
    )

    # rsqrt(x), 1/sqrt(x), even exponent of x
    register_curve(
        CurveSpec(
            id="rsqrt_even",
            formula="2 / sqrt(1 + u)",
            eval_fn=lambda u: DEC_TWO / (DEC_ONE + u).sqrt(),
            deriv_fn=lambda u: -DEC_ONE / ((DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            deriv2_fn=lambda u: Decimal("1.5") / ((DEC_ONE + u) * (DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            inv_deriv_fn=lambda s: (((-DEC_ONE / s).ln() * Decimal(2) / Decimal(3)).exp() - DEC_ONE),
            steep=True,
            split_u=DEC_HALF,
            continuous_u=False,
            skip_u0_exact=True,
        )
    )

    # rsqrt(x), 1/sqrt(x), odd exponent of x
    register_curve(
        CurveSpec(
            id="rsqrt_odd",
            formula="sqrt(2) / sqrt(1 + u)",
            eval_fn=lambda u: DEC_SQRT2 / (DEC_ONE + u).sqrt(),
            deriv_fn=lambda u: -(DEC_SQRT2 * DEC_HALF) / ((DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            deriv2_fn=lambda u: Decimal("0.75") * DEC_SQRT2 / ((DEC_ONE + u) * (DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            inv_deriv_fn=lambda s: (
                (((-(DEC_SQRT2 * DEC_HALF) / s).ln() * Decimal(2) / Decimal(3)).exp())
                - DEC_ONE
            ),
            steep=True,
            split_u=DEC_HALF,
            continuous_u=False,
            skip_u0_exact=False,
        )
    )

    # exp2(x), 2^x
    register_curve(
        CurveSpec(
            id="exp2",
            formula="2^u",
            eval_fn=lambda u: (u * DEC_LN2).exp(),
            deriv_fn=lambda u: DEC_LN2 * (u * DEC_LN2).exp(),
            deriv2_fn=lambda u: DEC_LN2 * DEC_LN2 * (u * DEC_LN2).exp(),
            inv_deriv_fn=lambda s: (s / DEC_LN2).ln() / DEC_LN2,
            steep=False,
            split_u=None,
            continuous_u=True,
            skip_u0_exact=True,
        )
    )

    # sqrt(x), even exponent of x
    register_curve(
        CurveSpec(
            id="sqrt_even",
            formula="sqrt(1 + u)",
            eval_fn=lambda u: (DEC_ONE + u).sqrt(),
            deriv_fn=lambda u: DEC_HALF / (DEC_ONE + u).sqrt(),
            deriv2_fn=lambda u: -Decimal("0.25") / ((DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            inv_deriv_fn=lambda s: DEC_ONE / (Decimal(4) * s * s) - DEC_ONE,
            steep=False,
            split_u=None,
            continuous_u=False,
            skip_u0_exact=True,
        )
    )

    # sqrt(x), odd exponent of x
    register_curve(
        CurveSpec(
            id="sqrt_odd",
            formula="sqrt(2 * (1 + u))",
            eval_fn=lambda u: DEC_SQRT2 * (DEC_ONE + u).sqrt(),
            deriv_fn=lambda u: (DEC_SQRT2 * DEC_HALF) / (DEC_ONE + u).sqrt(),
            deriv2_fn=lambda u: -(Decimal("0.25") * DEC_SQRT2) / ((DEC_ONE + u) * (DEC_ONE + u).sqrt()),
            inv_deriv_fn=lambda s: DEC_ONE / (DEC_TWO * s * s) - DEC_ONE,
            steep=False,
            split_u=None,
            continuous_u=False,
            skip_u0_exact=False,
        )
    )

    # 2. Built-in functions
    # exp2(x), 2^x and exp(x), e^x shared same curves
    register_func(
        name="exp2",
        curves=("exp2",),
        description="Base-2 / natural exponential (2^x and e^x both use g(u) = 2^u)",
        aliases=("exp",),
    )

    # sqrt(x)
    register_func(
        name="sqrt",
        curves=("sqrt_even", "sqrt_odd"),
        description="Square root sqrt(x) (even & odd exponent curves)",
    )

    # rcp(x), 1/x
    register_func(
        name="rcp",
        curves=("rcp",),
        description="Reciprocal 1/x",
    )

    # rsqrt(x), 1/sqrt(x)
    register_func(
        name="rsqrt",
        curves=("rsqrt_even", "rsqrt_odd"),
        description="Reciprocal square root 1/sqrt(x) (non-uniform split at u = 0.5)",
    )

    # 3. IP presets

    # HSF4: rcp, rsqrt, exp2, sqrt
    register_preset(
        LutProfile(
            name="hsf4",
            funcs=("rcp", "rsqrt", "exp2", "sqrt"),
            description="HSF4 full 4-op SFU (exp2, sqrt, rcp, rsqrt; fixed 6-curve order)",
            tiers=STEEP_BUILTIN_TIERS,
            layout="packed",
            pkg_name="hsf4_lut_tables_pkg",
            rtl_top="hsf4_fpsfu_pipe",
            default_ext_module="hsf4_ext_lut_rom",
            fixed_region_builder=build_hsf4_fixed_regions,
        )
    )

    # HSF4E: exp
    register_preset(
        LutProfile(
            name="hsf4e",
            funcs=("exp",),
            description="HSF4E natural exp(x) unit (single 2^u curve, k=3/5/6)",
            tiers=SMOOTH_BUILTIN_TIERS,
            layout="packed",
            pkg_name="hsf4e_lut_tables_pkg",
            rtl_top="hsf4e_fpexp_pipe",
            default_ext_module="hsf4e_ext_lut_rom",
            fixed_region_builder=None,
        )
    )

    # HSF4R: rcp/rsqrt
    register_preset(
        LutProfile(
            name="hsf4r",
            funcs=("rcp", "rsqrt"),
            description="HSF4R rcp/rsqrt unit (3 curves, 2.5 * 2^k entries, k=4/6/7)",
            tiers=STEEP_BUILTIN_TIERS,
            layout="packed",
            pkg_name="hsf4r_lut_tables_pkg",
            rtl_top="hsf4r_fprcp_pipe",
            default_ext_module="hsf4r_ext_lut_rom",
            fixed_region_builder=build_hsf4r_fixed_regions,
        )
    )

    # HSF4ES: fused exp / SiLU
    register_preset(
        LutProfile(
            name="hsf4es",
            funcs=("exp",),
            description="HSF4ES fused exp(x)/SiLU(x) unit (single 2^u curve, k=4/6/7)",
            tiers=STEEP_BUILTIN_TIERS,
            layout="packed",
            pkg_name="hsf4es_lut_tables_pkg",
            rtl_top="hsf4es_fpexpsilu_pipe",
            default_ext_module="hsf4es_ext_lut_rom",
            fixed_region_builder=None,
        )
    )

    # HSF4ES Goldschmidt reciprocal seed LUT
    register_preset(
        LutProfile(
            name="hsf4es_gs",
            funcs=("rcp",),
            description="HSF4ES Goldschmidt reciprocal seed LUT (2/(1+u), k=6/5/6)",
            tiers=(
                TierSpec(
                    tier_id=0,
                    name="TIER0",
                    min_mantissa=1,
                    max_mantissa=4,
                    depth_exp2=6,
                    poly_type=PolyType.DIRECT,
                    frac_width=7,
                    delta_width=0,
                    c1_frac_width=0,
                    c1_int_bits=0,
                ),
                TierSpec(
                    tier_id=1,
                    name="TIER1",
                    min_mantissa=5,
                    max_mantissa=7,
                    depth_exp2=5,
                    poly_type=PolyType.LINEAR,
                    frac_width=11,
                    delta_width=7,
                    c1_frac_width=6,
                    c1_int_bits=2,
                ),
                TierSpec(
                    tier_id=2,
                    name="TIER2",
                    min_mantissa=8,
                    max_mantissa=23,
                    depth_exp2=6,
                    poly_type=PolyType.LINEAR,
                    frac_width=15,
                    delta_width=10,
                    c1_frac_width=9,
                    c1_int_bits=2,
                ),
            ),
            layout="packed",
            pkg_name="hsf4es_gs_lut_tables_pkg",
            rtl_top="hsf4es_gs_seed",
            default_ext_module="hsf4es_gs_ext_lut_rom",
            fixed_region_builder=None,
            tier_prefix="GS_",
        )
    )


_register_builtins()
