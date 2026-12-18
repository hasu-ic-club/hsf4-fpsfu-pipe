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
# RELEASE VERSION: 1.0
# VERSION DESCRIPTION: First Edition
#-------------------------------------------------------------------------
# RELEASES:
# VERSION    AUTHOR        RELEASE DATE  DESCRIPTION
# 1.0        O. Tsusaki    2026/12/17    First Edition (adapted from HSF3)
#-------------------------------------------------------------------------
# PURPOSE: Cocotb unit tests for hsf4_fpsfu_pipe RTL module.
#
#-FHDR--------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass
from itertools import product
from pathlib import Path
import sys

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


FIXED_PIPELINE_LATENCY = 5
_EXT_LUT_CACHE: dict[tuple[int, int, int, int], list[int]] = {}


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
    latency: int = FIXED_PIPELINE_LATENCY

    @property
    def width(self) -> int:
        return 1 + self.exp_bits + self.mant_bits

    @property
    def exp_max(self) -> int:
        return (1 << self.exp_bits) - 1

    @property
    def min_normal(self) -> int:
        # Bit pattern of the smallest positive normal number (exp = 1, frac = 0)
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


def _get_ext_lut_image(fmt: Format) -> list[int]:
    key = (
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
        )
        entries = generate_lut_table(geom)
        _EXT_LUT_CACHE[key] = [entry.packed for entry in entries]
    return _EXT_LUT_CACHE[key]


async def _read_format(duv) -> Format:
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
    )

    assert 1 <= fmt.exp_bits <= 32 and 1 <= fmt.mant_bits <= 23, (
        f"Unsupported RTL format {fmt}"
    )
    for port in (duv.op_in, duv.result_out):
        assert len(port) == fmt.width, (
            f"Port width {len(port)} disagrees with {fmt}"
        )
    assert len(duv.opcode_in) == 2, f"Unexpected opcode_in width {len(duv.opcode_in)}"
    return fmt


async def _make_testbench(
    duv,
    tag: str,
    fmt: Format | None = None,
) -> tuple[SfuTestbench, Format, SimConfig]:
    if fmt is None:
        fmt = await _read_format(duv)

    cfg = get_sim_config()
    context = (
        f"E={fmt.exp_bits} M={fmt.mant_bits} mode={fmt.mode.name} "
        f"ctrl_pipe={int(fmt.en_last_ctrl_pipe)} "
        f"daz_ftz={int(fmt.en_daz_ftz_mode)} "
        f"ext_lut={int(fmt.en_ext_lut_rom)} seed={cfg.seed}"
    )
    cocotb.log.info("Test %s: %s", tag, context)

    bench = SfuTestbench(
        duv,
        exponent_width=fmt.exp_bits,
        mantissa_width=fmt.mant_bits,
        rounding_mode=fmt.mode,
        pipeline_latency=fmt.latency,
        predictor=lambda op, opcode: FloatingPoint.sf_eval(
            fmt.mant_bits,
            fmt.exp_bits,
            op,
            opcode,
            fmt.mode,
            fmt.en_daz_ftz_mode,
        ),
        source_rng=cfg.make_rng(f"{tag}.source"),
        sink_rng=cfg.make_rng(f"{tag}.sink"),
        max_stall_cycles=int(cfg.extra.get("max_stall_cycles", 1024)),
        min_drain_cycles=int(cfg.extra.get("min_drain_cycles", 64)),
        ext_lut_rom=_get_ext_lut_image(fmt) if fmt.en_ext_lut_rom else None,
        context=context,
    )
    start_clock(duv.clk)
    return bench, fmt, cfg


def _directed_vectors(fmt: Format):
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

        # Powers of 2 around 1.0, segment boundaries, and exp2 thresholds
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

    signed = sorted(magnitudes | {val | fmt.sign_bit for val in magnitudes})
    for val, opcode in product(signed, SfuOp):
        yield SfuInput(val, int(opcode))


def _random_finite_vectors(fmt: Format, rng, count: int):
    """Mix boundary exponents, active exp2 domain, rcp subnormal range, and uniform."""
    max_exp = fmt.exp_max - 1
    bias = fmt.exp_max // 2
    edges = sorted({0, min(1, max_exp), bias, max(0, max_exp - 1), max_exp})

    # In-range exponent window for exp2: roughly [-M - 3, E]
    exp_win_lo = max(0, bias - fmt.mant_bits - 3)
    exp_win_hi = min(max_exp, bias + fmt.exp_bits)

    for index in range(count):
        opcode = int(SfuOp(index % 4))
        bucket = (index // 4) % 4
        sign = rng.choice((0, fmt.sign_bit))

        if bucket == 0:
            exp_val = rng.randint(0, max_exp)
        elif bucket == 1:
            exp_val = rng.choice(edges)
        elif bucket == 2 and opcode == SfuOp.EXP2:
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
        yield SfuInput(bits, opcode)


@cocotb.test()
async def directed_extremes(duv) -> None:
    bench, fmt, cfg = await _make_testbench(duv, "fpsfu.directed_extremes")
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(_directed_vectors(fmt))


@cocotb.test()
async def random_binary(duv) -> None:
    bench, fmt, cfg = await _make_testbench(duv, "fpsfu.random_binary")
    rng = cfg.make_rng("fpsfu.random_binary.vectors")
    vectors = (
        SfuInput(rng.getrandbits(fmt.width), rng.getrandbits(2))
        for _ in range(cfg.random_cycles)
    )
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(vectors)


@cocotb.test()
async def random_finite(duv) -> None:
    bench, fmt, cfg = await _make_testbench(duv, "fpsfu.random_finite")
    rng = cfg.make_rng("fpsfu.random_finite.vectors")
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(
        _random_finite_vectors(fmt, rng, cfg.random_cycles),
        source_probability=0.85,
        ready_probability=0.70,
    )


@cocotb.test()
async def exhaustive_small_width(duv) -> None:
    fmt = await _read_format(duv)
    cfg = get_sim_config()
    limit = int(cfg.extra.get("exhaustive_bits", 9))
    assert 0 <= limit <= 12, (
        f"exhaustive_bits must be between 0 and 12, got {limit}"
    )

    if fmt.width > limit:
        cocotb.log.info(
            "E=%d M=%d width=%d exceeds %d-bit exhaustive limit; skipping",
            fmt.exp_bits,
            fmt.mant_bits,
            fmt.width,
            limit,
        )
        return

    bench, _, _ = await _make_testbench(duv, "fpsfu.exhaustive_small", fmt)
    await bench.reset(cycles=cfg.reset_cycles)
    await bench.run(
        SfuInput(op, int(opcode))
        for op, opcode in product(range(1 << fmt.width), SfuOp)
    )


@cocotb.test()
async def flow_control(duv) -> None:
    bench, fmt, cfg = await _make_testbench(duv, "fpsfu.flow_control")
    bias = fmt.exp_max // 2
    one = fmt.encode_pow2(bias) if fmt.exp_max > 1 else 1
    stall_vectors = [
        SfuInput(0, int(SfuOp.RCP)),
        SfuInput(fmt.sign_bit, int(SfuOp.RSQRT)),
        SfuInput(one, int(SfuOp.EXP2)),
        SfuInput(one | 1, int(SfuOp.SQRT)),
        SfuInput(fmt.inf, int(SfuOp.EXP2)),
        SfuInput(fmt.inf | fmt.sign_bit, int(SfuOp.RSQRT)),
        SfuInput(fmt.min_normal, int(SfuOp.RCP)),
        SfuInput(fmt.inf - 1, int(SfuOp.RSQRT)),
    ]
    needed = max(0, fmt.capacity + 2 - len(stall_vectors))
    if needed:
        stall_rng = cfg.make_rng("fpsfu.flow_control.stall")
        stall_vectors.extend(_random_finite_vectors(fmt, stall_rng, needed))
    assert len(stall_vectors) > fmt.capacity, (
        f"Need > {fmt.capacity} stall_vectors to trigger backpressure"
    )

    # Streaming throughput check: verify exact latency and II = 1
    await bench.reset(cycles=cfg.reset_cycles)
    stream_rng = cfg.make_rng("fpsfu.flow_control.stream")
    await bench.run(_random_finite_vectors(fmt, stream_rng, 32))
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
    await bench.run(
        [
            SfuInput(0, int(SfuOp.EXP2)),
            SfuInput(one, int(SfuOp.SQRT)),
            SfuInput(one, int(SfuOp.RCP)),
            SfuInput(one, int(SfuOp.RSQRT)),
        ]
    )
    assert bench.scoreboard.checked == 4, bench.context
