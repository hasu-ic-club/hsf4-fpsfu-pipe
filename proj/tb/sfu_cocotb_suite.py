#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
#-------------------------------------------------------------------------
# FILE NAME: sfu_cocotb_suite.py
# AUTHOR:    Onodera Tsusaki
# EMAIL:     apertureelectronic@outlook.com
#-------------------------------------------------------------------------
# RELEASE VERSION: 1.1
# VERSION DESCRIPTION: Add dual-operand op_x_in / op_c_in test support for HSF4ESM
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/19    First Edition
# 1.1        O. Tsusaki    2026/12/23    Add dual-operand test support.
#-------------------------------------------------------------------------
# PURPOSE: Reusable Cocotb test runners for HSF4 SFU verification.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal, localcontext
from itertools import product
import math
from pathlib import Path
import sys
from typing import Callable

import cocotb

from floating_point import (
    FloatingPoint,
    FloatingPointRoundingMode as Rounding,
    SfuOp,
)
from hs_test.cocotb_utils import read_uint, settle, start_clock
from hs_test.sim_config import SimConfig, get_sim_config
from sfu_testbench import SfuTestbench
from sfu_transactions import SfuInput

# Make proj/scripts/gen_lut.py importable for external ROM test cases
_SCRIPTS_DIR = Path(__file__).resolve().parent.parent / "scripts"
if str(_SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS_DIR))

from gen_lut import PolyType, compute_lut_geometry, generate_lut_table  # noqa: E402


_EXT_LUT_CACHE: dict[tuple[str, int, int, int, int], list[int]] = {}


@dataclass(frozen=True)
class VariantTestSpec:
    """Testbench specification for an HSF4-family core."""

    name: str
    lut_preset: str
    supported_ops: tuple[SfuOp, ...]
    opcode_width: int
    pipeline_latency: int
    opcode_encoder: Callable[[SfuOp], int] | None = None
    has_div_zero: bool = True
    has_op_c: bool = False


@dataclass(frozen=True)
class Format:
    exp_bits: int
    mant_bits: int
    mode: Rounding
    en_last_ctrl_pipe: bool
    en_daz_ftz_mode: bool
    en_ext_lut_rom: bool
    ext_lut_depth_exp2: int
    ext_lut_poly_type: int
    ext_lut_guard_bits: int
    latency: int

    @property
    def width(self) -> int:
        return 1 + self.exp_bits + self.mant_bits

    @property
    def exp_max(self) -> int:
        return (1 << self.exp_bits) - 1

    @property
    def min_normal(self) -> int:
        return 1 << self.mant_bits

    @property
    def sign_bit(self) -> int:
        return 1 << (self.exp_bits + self.mant_bits)

    @property
    def inf(self) -> int:
        return self.exp_max << self.mant_bits

    @property
    def capacity(self) -> int:
        # Enabling last-stage control pipe turns final stage into 2-entry skid buffer
        return self.latency + int(self.en_last_ctrl_pipe)

    def encode_pow2(self, biased_exp: int) -> int:
        """Encode 2 ^ (biased_exp - bias) as unsigned magnitude, or 0 on underflow."""
        if 1 <= biased_exp < self.exp_max:
            return biased_exp << self.mant_bits
        if 1 - self.mant_bits <= biased_exp <= 0:
            return self.min_normal >> (1 - biased_exp)
        return 0

    def encode_positive_real(self, value: Decimal) -> int | None:
        """Encode positive finite Decimal to nearest unsigned magnitude bits."""
        if value <= 0 or self.exp_max <= 1:
            return None
        bias = self.exp_max // 2
        max_e = self.exp_max - 1 - bias
        min_e = 1 - bias
        with localcontext() as ctx:
            ctx.prec = 40
            ln2 = Decimal(2).ln()
            e_est = int(math.floor(float(value.ln() / ln2)))
            scaled = value * (
                Decimal(1) / Decimal(1 << e_est)
                if e_est >= 0
                else Decimal(1 << (-e_est))
            )
            while scaled >= Decimal(2):
                scaled /= Decimal(2)
                e_est += 1
            while scaled < Decimal(1):
                scaled *= Decimal(2)
                e_est -= 1
            if e_est > max_e:
                return None
            if e_est >= min_e:
                mant = int(((scaled - Decimal(1)) * Decimal(1 << self.mant_bits)).to_integral_value())
                b_exp = e_est + bias
                if mant >= (1 << self.mant_bits):
                    mant = 0
                    b_exp += 1
                if b_exp >= self.exp_max:
                    return None
                return (b_exp << self.mant_bits) | mant
            sub_shift = min_e - e_est
            if sub_shift > self.mant_bits:
                return None
            mant = int((scaled * Decimal(1 << (self.mant_bits - sub_shift))).to_integral_value())
            if mant == 0 or mant >= (1 << self.mant_bits):
                return None
            return mant


def _get_ext_lut_image(fmt: Format, spec: VariantTestSpec) -> list[int]:
    key = (
        spec.lut_preset,
        fmt.mant_bits,
        fmt.ext_lut_depth_exp2,
        fmt.ext_lut_poly_type,
        fmt.ext_lut_guard_bits,
    )
    if key not in _EXT_LUT_CACHE:
        geom = compute_lut_geometry(
            mantissa_width=fmt.mant_bits,
            depth_exp2=fmt.ext_lut_depth_exp2,
            poly_type=PolyType(fmt.ext_lut_poly_type),
            guard_bits=fmt.ext_lut_guard_bits,
            preset=spec.lut_preset,
        )
        entries = generate_lut_table(geom)
        _EXT_LUT_CACHE[key] = [entry.packed for entry in entries]
    return _EXT_LUT_CACHE[key]


async def read_format(duv, spec: VariantTestSpec) -> Format:
    await settle()

    fmt = Format(
        exp_bits=read_uint(duv.tb_exponent_width),
        mant_bits=read_uint(duv.tb_mantissa_width),
        mode=Rounding(read_uint(duv.tb_fp_round_mode)),
        en_last_ctrl_pipe=bool(read_uint(duv.tb_en_last_ctrl_pipe)),
        en_daz_ftz_mode=bool(read_uint(duv.tb_en_daz_ftz_mode)),
        en_ext_lut_rom=bool(read_uint(duv.tb_en_ext_lut_rom)),
        ext_lut_depth_exp2=read_uint(duv.tb_ext_lut_depth_exp2),
        ext_lut_poly_type=read_uint(duv.tb_ext_lut_poly_type),
        ext_lut_guard_bits=read_uint(duv.tb_ext_lut_guard_bits),
        latency=spec.pipeline_latency,
    )

    assert 1 <= fmt.exp_bits <= 32 and 1 <= fmt.mant_bits <= 23, (
        f"Unsupported RTL format {fmt}"
    )
    if spec.has_op_c:
        assert hasattr(duv, "op_x_in") and hasattr(duv, "op_c_in"), (
            f"Variant {spec.name} expects op_x_in and op_c_in ports"
        )
        assert not hasattr(duv, "op_in"), (
            f"Variant {spec.name} expects op_in port to be absent"
        )
        data_ports = (duv.op_x_in, duv.op_c_in, duv.result_out)
    else:
        assert not hasattr(duv, "op_x_in") and not hasattr(duv, "op_c_in"), (
            f"Variant {spec.name} expects op_x_in/op_c_in ports to be absent"
        )
        data_ports = (duv.op_in, duv.result_out)
    for port in data_ports:
        assert len(port) == fmt.width, (
            f"Port width {len(port)} disagrees with {fmt}"
        )
    if spec.opcode_width == 0:
        assert not hasattr(duv, "opcode_in"), (
            f"Variant {spec.name} expects no opcode_in port"
        )
    else:
        assert len(duv.opcode_in) == spec.opcode_width, (
            f"Unexpected opcode_in width {len(duv.opcode_in)} "
            f"(expected {spec.opcode_width})"
        )
    if spec.has_div_zero:
        assert hasattr(duv, "div_zero_out"), (
            f"Variant {spec.name} expects div_zero_out port"
        )
    else:
        assert not hasattr(duv, "div_zero_out"), (
            f"Variant {spec.name} expects div_zero_out port to be absent"
        )
    return fmt


async def make_testbench(
    duv,
    spec: VariantTestSpec,
    tag: str,
    fmt: Format | None = None,
) -> tuple[SfuTestbench, Format, SimConfig]:
    if fmt is None:
        fmt = await read_format(duv, spec)

    cfg = get_sim_config()
    context = (
        f"{spec.name} E={fmt.exp_bits} M={fmt.mant_bits} mode={fmt.mode.name} "
        f"ctrl_pipe={int(fmt.en_last_ctrl_pipe)} "
        f"daz_ftz={int(fmt.en_daz_ftz_mode)} "
        f"ext_lut={int(fmt.en_ext_lut_rom)} seed={cfg.seed}"
    )
    cocotb.log.info("Test %s: %s", tag, context)

    if spec.has_op_c:
        predictor = lambda op_x, op_c, opcode: FloatingPoint.sf_eval_mul(
            fmt.mant_bits,
            fmt.exp_bits,
            op_x,
            op_c,
            opcode,
            fmt.mode,
            fmt.en_daz_ftz_mode,
        )
    else:
        predictor = lambda op, opcode: FloatingPoint.sf_eval(
            fmt.mant_bits,
            fmt.exp_bits,
            op,
            opcode,
            fmt.mode,
            fmt.en_daz_ftz_mode,
        )

    bench = SfuTestbench(
        duv,
        exponent_width=fmt.exp_bits,
        mantissa_width=fmt.mant_bits,
        rounding_mode=fmt.mode,
        pipeline_latency=fmt.latency,
        predictor=predictor,
        source_rng=cfg.make_rng(f"{tag}.source"),
        sink_rng=cfg.make_rng(f"{tag}.sink"),
        max_stall_cycles=int(cfg.extra.get("max_stall_cycles", 1024)),
        min_drain_cycles=int(cfg.extra.get("min_drain_cycles", 64)),
        ext_lut_rom=_get_ext_lut_image(fmt, spec) if fmt.en_ext_lut_rom else None,
        opcode_encoder=spec.opcode_encoder,
        context=context,
    )
    start_clock(duv.clk)
    return bench, fmt, cfg


def directed_vectors(fmt: Format, spec: VariantTestSpec):
    """Generate special values, exact powers of two, and domain/range edges."""
    min_subnormal = 1
    max_subnormal = fmt.min_normal - 1
    max_finite = fmt.inf - 1
    min_nan = fmt.inf | 1
    max_nan = fmt.inf | max_subnormal

    magnitudes = {
        0,
        min_subnormal,
        max_subnormal,
        max_finite,
        fmt.inf,
        min_nan,
        max_nan,
    }

    if fmt.exp_max > 1:
        bias = fmt.exp_max // 2
        magnitudes.update((fmt.min_normal, fmt.min_normal + 1, max_finite - 1))

        # Powers of 2 around 1.0, segment boundaries, and exp/exp2 thresholds
        for exp_off in range(-fmt.mant_bits - 4, min(fmt.exp_max - bias, 16)):
            p2 = fmt.encode_pow2(bias + exp_off)
            if p2:
                magnitudes.add(p2)
                if p2 > 1:
                    magnitudes.add(p2 - 1)
                if p2 + 1 < fmt.inf:
                    magnitudes.add(p2 + 1)

        # Segment midpoints and edges across [1.0, 2.0) and [2.0, 4.0)
        one = fmt.encode_pow2(bias)
        two = fmt.encode_pow2(bias + 1)
        half_mant = fmt.min_normal >> 1
        for base in (one, two):
            if base:
                magnitudes.add(base | 1)
                magnitudes.add(base | max_subnormal)
                if half_mant:
                    magnitudes.add(base | half_mant)
                    magnitudes.add(base | (half_mant - 1))
                    if half_mant + 1 <= max_subnormal:
                        magnitudes.add(base | (half_mant + 1))

        # Near-overflow and near-underflow exponents for exp2
        max_e = fmt.exp_max - 1 - bias
        min_sub_mag = abs(1 - bias - fmt.mant_bits)
        for target_int in (max_e - 1, max_e, max_e + 1, max_e + fmt.mant_bits):
            if target_int > 0:
                bit_len = target_int.bit_length()
                b_exp = bias + bit_len - 1
                if 1 <= b_exp < fmt.exp_max:
                    shifted = (
                        target_int << (fmt.mant_bits - (bit_len - 1))
                        if fmt.mant_bits >= bit_len - 1
                        else target_int >> ((bit_len - 1) - fmt.mant_bits)
                    )
                    val = (b_exp << fmt.mant_bits) | (shifted & max_subnormal)
                    magnitudes.update((max(0, val - 1), val, min(max_finite, val + 1)))

        # Targeted natural-exp and SiLU boundaries: multiples of ln(2), SiLU minimum, ovfl/udfl edges
        has_exp_ops = any(
            op in spec.supported_ops
            for op in (SfuOp.EXP, SfuOp.SILU, SfuOp.EXP_MUL, SfuOp.SILU_MUL)
        )
        has_silu_ops = any(
            op in spec.supported_ops for op in (SfuOp.SILU, SfuOp.SILU_MUL)
        )
        if has_exp_ops:
            with localcontext() as ctx:
                ctx.prec = 40
                ln2 = Decimal(2).ln()
                k_targets = {
                    1,
                    2,
                    3,
                    max(1, max_e - 1),
                    max(1, max_e),
                    max(1, max_e + 1),
                    max(1, min_sub_mag - 1),
                    max(1, min_sub_mag),
                    max(1, min_sub_mag + 1),
                }
                if spec.has_op_c:
                    cancel_k = max_e + min_sub_mag
                    k_targets.update(
                        (
                            max(1, cancel_k - 1),
                            max(1, cancel_k),
                            max(1, cancel_k + 1),
                            max(1, max_e + max_e),
                        )
                    )
                for k_int in k_targets:
                    enc = fmt.encode_positive_real(Decimal(k_int) * ln2)
                    if enc is not None:
                        magnitudes.update(
                            (max(0, enc - 1), enc, min(max_finite, enc + 1))
                        )
                if has_silu_ops:
                    for real_val in (
                        Decimal("1.2784645427610738"),
                        Decimal("2.39935728051547"),
                    ):
                        enc = fmt.encode_positive_real(real_val)
                        if enc is not None:
                            magnitudes.update(
                                (max(0, enc - 1), enc, min(max_finite, enc + 1))
                            )

    signed = sorted(magnitudes | {val | fmt.sign_bit for val in magnitudes})
    if not spec.has_op_c:
        for val, opcode in product(signed, spec.supported_ops):
            yield SfuInput(val, opcode)
        return

    # Dual-operand directed matrix: special cross-product + x sweep + exact c*exp(0)
    bias = fmt.exp_max // 2
    one = fmt.encode_pow2(bias) if fmt.exp_max > 1 else min_subnormal
    near_two = (one | max_subnormal) if fmt.exp_max > 1 else max_finite
    core_mags = {
        0,
        min_subnormal,
        max_subnormal,
        one,
        near_two,
        max_finite,
        fmt.inf,
        min_nan,
    }
    if fmt.exp_max > 1:
        core_mags.add(fmt.min_normal)
    core_signed = sorted(core_mags | {val | fmt.sign_bit for val in core_mags})

    seen: set[tuple[int, int, SfuOp]] = set()

    def _emit(x_val: int, c_val: int, op: SfuOp):
        key = (x_val, c_val, op)
        if key not in seen:
            seen.add(key)
            return SfuInput(x_val, op, op_c=c_val)
        return None

    # 1. Exhaustive special-value and boundary cross-product
    for x_val, c_val, opcode in product(core_signed, core_signed, spec.supported_ops):
        item = _emit(x_val, c_val, opcode)
        if item is not None:
            yield item

    # 2. Sweep full x edge set against representative operand C values
    rep_c_vals = sorted(
        {
            one,
            one | fmt.sign_bit,
            near_two,
            min_subnormal,
            max_finite | fmt.sign_bit,
        }
    )
    for x_val, c_val, opcode in product(signed, rep_c_vals, spec.supported_ops):
        item = _emit(x_val, c_val, opcode)
        if item is not None:
            yield item

    # 3. Exact c * exp(+-0) == c across all operand C edge values
    for x_val in (0, fmt.sign_bit):
        for c_val, opcode in product(signed, spec.supported_ops):
            item = _emit(x_val, c_val, opcode)
            if item is not None:
                yield item


def random_finite_vectors(fmt: Format, spec: VariantTestSpec, rng, count: int):
    """Mix boundary exponents, active exp/exp2 domain, rcp subnormal range, and uniform."""
    max_exp = fmt.exp_max - 1
    bias = fmt.exp_max // 2
    edges = sorted({0, min(1, max_exp), bias, max(0, max_exp - 1), max_exp})

    # In-range exponent window for exp / exp2: roughly [-M - 3, E]
    exp_win_lo = max(0, bias - fmt.mant_bits - 3)
    exp_win_hi = min(max_exp, bias + fmt.exp_bits + int(spec.has_op_c))
    c_mid_lo = max(0, bias - 8)
    c_mid_hi = min(max_exp, bias + 8)
    mant_mask = (1 << fmt.mant_bits) - 1
    hi_mant_mask = mant_mask ^ ((1 << max(0, fmt.mant_bits - 4)) - 1)

    num_ops = len(spec.supported_ops)
    for index in range(count):
        opcode = spec.supported_ops[index % num_ops]
        bucket = (index // num_ops) % 4
        sign = rng.choice((0, fmt.sign_bit))

        if bucket == 0:
            exp_val = rng.randint(0, max_exp)
        elif bucket == 1:
            exp_val = rng.choice(edges)
        elif bucket == 2 and opcode in (
            SfuOp.EXP2,
            SfuOp.EXP,
            SfuOp.SILU,
            SfuOp.EXP_MUL,
            SfuOp.SILU_MUL,
        ):
            exp_val = rng.randint(exp_win_lo, exp_win_hi)
        elif bucket == 2 and opcode == SfuOp.RCP:
            # Bias toward large exponents that generate subnormal reciprocals
            exp_val = rng.randint(max(0, max_exp - 2), max_exp)
        else:
            # Random exponents across the finite range (non-negative for sqrt / rsqrt)
            exp_val = rng.randint(0, max_exp)
            if opcode in (SfuOp.SQRT, SfuOp.RSQRT):
                sign = 0

        mant_val = rng.getrandbits(fmt.mant_bits)
        bits = sign | (exp_val << fmt.mant_bits) | mant_val
        if not spec.has_op_c:
            yield SfuInput(bits, opcode)
            continue

        c_sign = rng.choice((0, fmt.sign_bit))
        c_bucket = (index // num_ops) % 5
        if c_bucket == 0:
            c_exp = rng.randint(c_mid_lo, c_mid_hi)
            c_mant = rng.getrandbits(fmt.mant_bits)
        elif c_bucket == 1:
            c_exp = rng.choice(edges)
            c_mant = rng.getrandbits(fmt.mant_bits)
        elif c_bucket == 2:
            # Adversarial mantissa near 2.0 to stress multiplier precision
            c_exp = rng.randint(c_mid_lo, c_mid_hi)
            c_mant = hi_mant_mask | rng.getrandbits(fmt.mant_bits)
        else:
            c_exp = rng.randint(0, max_exp)
            c_mant = rng.getrandbits(fmt.mant_bits)
        op_c_bits = c_sign | (c_exp << fmt.mant_bits) | c_mant
        yield SfuInput(bits, opcode, op_c=op_c_bits)


async def run_directed_extremes(duv, spec: VariantTestSpec) -> None:
    bench, fmt, cfg = await make_testbench(duv, spec, f"{spec.name}.directed_extremes")
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(directed_vectors(fmt, spec))


async def run_random_binary(duv, spec: VariantTestSpec) -> None:
    bench, fmt, cfg = await make_testbench(duv, spec, f"{spec.name}.random_binary")
    rng = cfg.make_rng(f"{spec.name}.random_binary.vectors")
    ops = spec.supported_ops
    if spec.has_op_c:
        vectors = (
            SfuInput(
                rng.getrandbits(fmt.width),
                rng.choice(ops),
                op_c=rng.getrandbits(fmt.width),
            )
            for _ in range(cfg.random_cycles)
        )
    else:
        vectors = (
            SfuInput(rng.getrandbits(fmt.width), rng.choice(ops))
            for _ in range(cfg.random_cycles)
        )
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(vectors)


async def run_random_finite(duv, spec: VariantTestSpec) -> None:
    bench, fmt, cfg = await make_testbench(duv, spec, f"{spec.name}.random_finite")
    rng = cfg.make_rng(f"{spec.name}.random_finite.vectors")
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(
        random_finite_vectors(fmt, spec, rng, cfg.random_cycles),
        source_probability=0.85,
        ready_probability=0.70,
    )


async def run_exhaustive_small_width(duv, spec: VariantTestSpec) -> None:
    fmt = await read_format(duv, spec)
    cfg = get_sim_config()
    limit = int(cfg.extra.get("exhaustive_bits", 9))
    assert 0 <= limit <= 12, (
        f"exhaustive_bits must be between 0 and 12, got {limit}"
    )

    if spec.has_op_c:
        pair_limit = min(limit + 1, 10)
        if (2 * fmt.width) > pair_limit:
            cocotb.log.info(
                "E=%d M=%d pair_width=%d exceeds %d-bit dual-operand exhaustive limit; skipping",
                fmt.exp_bits,
                fmt.mant_bits,
                2 * fmt.width,
                pair_limit,
            )
            return

        bench, _, _ = await make_testbench(
            duv, spec, f"{spec.name}.exhaustive_small", fmt
        )
        await bench.reset(cycles=cfg.reset_cycles)
        await bench.run(
            SfuInput(op_x, opcode, op_c=op_c)
            for op_x, op_c, opcode in product(
                range(1 << fmt.width),
                range(1 << fmt.width),
                spec.supported_ops,
            )
        )
        return

    if fmt.width > limit:
        cocotb.log.info(
            "E=%d M=%d width=%d exceeds %d-bit exhaustive limit; skipping",
            fmt.exp_bits,
            fmt.mant_bits,
            fmt.width,
            limit,
        )
        return

    bench, _, _ = await make_testbench(
        duv, spec, f"{spec.name}.exhaustive_small", fmt
    )
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(
        SfuInput(op, opcode)
        for op, opcode in product(range(1 << fmt.width), spec.supported_ops)
    )


async def run_flow_control(duv, spec: VariantTestSpec) -> None:
    bench, fmt, cfg = await make_testbench(duv, spec, f"{spec.name}.flow_control")
    bias = fmt.exp_max // 2
    one = fmt.encode_pow2(bias) if fmt.exp_max > 1 else 1
    ops = spec.supported_ops

    base_operands = [
        0,
        fmt.sign_bit,
        one,
        one | 1,
        fmt.inf,
        fmt.inf | fmt.sign_bit,
        fmt.min_normal,
        fmt.inf - 1,
    ]
    stall_vectors = [
        SfuInput(
            op_bits,
            ops[idx % len(ops)],
            op_c=(one | (fmt.sign_bit if (idx & 1) else 0)) if spec.has_op_c else None,
        )
        for idx, op_bits in enumerate(base_operands)
    ]
    needed = max(0, fmt.capacity + 2 - len(stall_vectors))
    if needed:
        stall_rng = cfg.make_rng(f"{spec.name}.flow_control.stall")
        stall_vectors.extend(random_finite_vectors(fmt, spec, stall_rng, needed))
    assert len(stall_vectors) > fmt.capacity, (
        f"Need > {fmt.capacity} stall_vectors to trigger backpressure"
    )

    # Streaming throughput check: verify exact latency and II = 1
    await bench.reset(cycles=cfg.reset_cycles)
    stream_rng = cfg.make_rng(f"{spec.name}.flow_control.stream")
    await bench.run(random_finite_vectors(fmt, spec, stream_rng, 32))
    assert bench.scoreboard.checked == 32 and bench.stalled_input == 0, bench.context
    assert bench.first_out_cycle - bench.first_in_cycle == fmt.latency, bench.context
    assert bench.last_out_cycle - bench.first_out_cycle + 1 == bench.scoreboard.checked, (
        bench.context
    )

    # Backpressure check: stall pipeline, hold 4 cycles, then drain
    await bench.reset(cycles=cfg.reset_cycles)
    pending: SfuInput | None = None
    remaining: list[SfuInput] = []

    for idx, vector in enumerate(stall_vectors):
        if not await bench.step(vector, ready=False):
            pending = vector
            remaining = stall_vectors[idx + 1 :]
            break

    assert pending is not None, (
        f"{bench.context}: pipeline did not stall under backpressure"
    )
    for _ in range(4):
        assert not await bench.step(pending, ready=False), bench.context

    assert (
        bench.accepted == fmt.capacity
        and bench.stalled_input
        and bench.stalled_output
    ), bench.context

    await bench.run([pending, *remaining])
    assert bench.scoreboard.checked == len(stall_vectors), bench.context

    # Reset check: flush in-flight transactions and check recovery
    await bench.reset(cycles=cfg.reset_cycles)
    for vector in stall_vectors[: fmt.capacity]:
        assert await bench.step(vector, ready=False), bench.context

    assert (
        bench.scoreboard.pending == fmt.capacity
        and bench.scoreboard.checked == 0
    ), bench.context

    await bench.reset(cycles=cfg.reset_cycles)
    recovery_vectors = [
        SfuInput(
            0 if op in (SfuOp.EXP2, SfuOp.EXP, SfuOp.EXP_MUL) else one,
            op,
            op_c=one if spec.has_op_c else None,
        )
        for op in ops
    ]
    await bench.run(recovery_vectors)
    assert bench.scoreboard.checked == len(recovery_vectors), bench.context
