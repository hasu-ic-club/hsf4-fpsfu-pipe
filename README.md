# HSF4 Pipelined Floating Point Special Function Unit (FPSFU-PIPE)

[![License: SHL-2.1](https://img.shields.io/badge/License-SHL--2.1-blue.svg)](LICENSE.SHL-2.1)
[![Language: SystemVerilog](https://img.shields.io/badge/Language-SystemVerilog-informational.svg)](proj)
[![Package Manager: FuseSoC](https://img.shields.io/badge/Package%20Manager-FuseSoC-success.svg)](https://github.com/olofk/fusesoc)
[![CI Lint & Sim](https://github.com/hasu-ic-club/hsf4-fpsfu-pipe/actions/workflows/ci-lint-sim-verilator.yml/badge.svg)](https://github.com/hasu-ic-club/hsf4-fpsfu-pipe/actions/workflows/ci-lint-sim-verilator.yml)

HSF4 is a pipelined parameterized floating point special function unit supporting dynamic per-transaction switching among `exp2`, `sqrt`, `rcp`, and `rsqrt`.
It can be configured for arbitrary floating point formats up to FP32 by adjusting the exponent and mantissa width parameters.

This IP uses a 5-stage pipeline (range reduction, prefix-packed LUT and squarer, polynomial multiplication, accumulation and normalization, and rounding/packing) with `< 1 ULP` accuracy in round-to-nearest-even mode.

## Recent Updates
See the [CHANGES](CHANGES.md) file for the full update log.

## Features
- Fully pipelined 5-stage architecture with II = 1
- Dynamic per-transaction function selection (`opcode_in`):
  - `exp2` (`00`): $2^x$
  - `sqrt` (`01`): $\sqrt{x}$
  - `rcp` (`10`): $1/x$
  - `rsqrt` (`11`): $1/\sqrt{x}$
- Parameterized floating-point format (`EXPONENT_WIDTH`: 1–32, `MANTISSA_WIDTH`: 1–23)
- Built-in 3-tier prefix-packed Remez minimax LUT ROM (TIER0 for `M <= 7`, TIER1 for `M <= 11`, TIER2 for `M <= 23`) with automatic compile-time truncation for intermediate mantissa widths
- Optional external 1-cycle synchronous LUT ROM interface (`EN_EXT_LUT_ROM`) with configurable depth (`EXT_LUT_DEPTH_EXP2`), polynomial degree (`EXT_LUT_POLY_TYPE`), and guard bits (`EXT_LUT_GUARD_BITS`)
- Accuracy `< 1 ULP` in RNE (`<= 0.8983 ULP` across `M = 1..23` with built-in LUT) and exact 0 ULP on special values and exact power-of-two points
- Parameterized IEEE 754 rounding modes (`FP_ROUND_MODE`):
  - Round to Nearest, Ties to Even (`0`)
  - Round Toward Zero (`1`)
  - Round Toward Positive Infinity (`2`)
  - Round Toward Negative Infinity (`3`)
- Optional last-stage control pipeline registers (`EN_LAST_CTRL_PIPE`) to break `READY` timing paths
- Optional DAZ/FTZ mode (`EN_DAZ_FTZ_MODE`) when subnormal support is not needed
- IEEE 754 special-value and exception flags (`exception_out`, `nan_out`, `inf_out`, `div_zero_out`)
- Multi-simulator Cocotb verification (Verilator, Cadence Xcelium, Synopsys VCS) and multi-tool static lint (Slang, Verilator, Verible)

## Variants

HSF4 has variants to support different functions (set) for different usage.

All variants share the same polynomial evaluation, accumulation/normalization, and rounding/packing backend. The only different is in range reduction (or called `preproc` unit) and the built-in LUT ROM tables. Top-level and opcode/exception ports may different, too.

| Variant | FuseSoC Core | Top Module | Supported Functions | `opcode_in` | Latency | Built-in LUT Entries (T0/T1/T2) |
| --- | --- | --- | --- | :---: | :---: | :---: |
| **HSF4** | `hasunosora:arith:fpsfu_pipe` | `hsf4_fpsfu_pipe` | `exp2`, `sqrt`, `rcp`, `rsqrt` | 2-bit | 5 | 64 / 256 / 512 |
| **HSF4R** | `hasunosora:arith:fprcp_pipe` | `hsf4r_fprcp_pipe` | `rcp` (`0`), `rsqrt` (`1`) | 1-bit | 5 | 40 / 160 / 320 |

## Performance

Summary of 5-stage evaluations (`FP_ROUND_MODE = 0` RNE, `EN_LAST_CTRL_PIPE = 0`, `EN_EXT_LUT_ROM = 0`). See [EVALUATION_RESULT.md](EVALUATION_RESULT.md) for the full breakdown across `FP32`, `BF16`, and `FP8 E4M3` (`EN_DAZ_FTZ_MODE = 0/1`).

### FPGA
Post-synthesis estimates from Synplify (`W-2024.09`) targeting Xilinx Kintex UltraScale+ `XCKU5P-FFVA676-1-E` (`disable_io_insertion = true`, [`eval_timing_constraint.sdc`](proj/constraints/fpga_eval/eval_timing_constraint.sdc)):

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 5 cycles | 350 MHz | 1 | 794 (739) | 234 | 3 | 1 | 0.8983 | 293.7 MHz |
| FP32 RNE (DAZ/FTZ) | `1` | 5 cycles | 350 MHz | 1 | 603 (558) | 253 | 3 | 1 | 0.8983 | 265.9 MHz |
| BF16 RNE (IEEE 754) | `0` | 5 cycles | 420 MHz | 1 | 414 (374) | 172 | 1 | 0 | 0.6876 | 340.3 MHz |
| BF16 RNE (DAZ/FTZ) | `1` | 5 cycles | 450 MHz | 1 | 411 (388) | 199 | 1 | 0 | 0.6876 | 359.2 MHz |
| FP8 E4M3 RNE (IEEE 754) | `0` | 5 cycles | 500 MHz | 1 | 239 (214) | 113 | 1 | 0 | 0.6078 | 390.2 MHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 5 cycles | 500 MHz | 1 | 167 (152) | 108 | 1 | 0 | 0.6078 | 443.2 MHz |

- Values in `LUTs` are shown as `unpacked (packed Total LUTs)` as reported by Synplify. `Max RNE ULP` is evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`samples = 512` per segment).

### ASIC
Post-synthesis estimates from Synopsys Design Compiler (`O-2018.06-SP1`, `compile_ultra`, `DC_RETIME_MODE = off`, `DC_GATE_CLOCK = 0`) targeting the TSMC 16FFC standard cell library (`tcbn16ffcllbwp16p90`, `TT`, `0.8 V`, `85 °C`, CCS, `ZeroWireload`, `50 ps` setup uncertainty, `15%` I/O delay, [`eval_timing_constraint_16nm.sdc`](proj/constraints/asic_eval/tcbn16/eval_timing_constraint_16nm.sdc)):

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 5 cycles | 2.00 GHz | 1 | 3689.0 | 17.79 | 338 | 6.52 | 0.8983 | 1.90 GHz |
| FP32 RNE (DAZ/FTZ) | `1` | 5 cycles | 2.00 GHz | 1 | 3660.5 | 17.65 | 334 | 6.67 | 0.8983 | 1.94 GHz |
| BF16 RNE (IEEE 754) | `0` | 5 cycles | 2.63 GHz | 1 | 844.0 | 4.07 | 178 | 2.19 | 0.6876 | 2.57 GHz |
| BF16 RNE (DAZ/FTZ) | `1` | 5 cycles | 2.78 GHz | 1 | 877.6 | 4.23 | 174 | 2.33 | 0.6876 | 2.56 GHz |
| FP8 E4M3 RNE (IEEE 754) | `0` | 5 cycles | 3.33 GHz | 1 | 467.0 | 2.25 | 125 | 1.73 | 0.6078 | 2.71 GHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 5 cycles | 3.57 GHz | 1 | 470.3 | 2.27 | 119 | 1.81 | 0.6078 | 3.03 GHz |

- Gate equivalents (`kGE`) are normalized to `ND2D1BWP16P90` (`0.20736 μm²`). The built-in LUT ROM is synthesized into standard cells and included in total area. `Est. Power` is evaluated at each row's constrained clock frequency with default switching activity, and `Est. fMax` includes `50 ps` setup clock uncertainty.

## Getting Started

### Environment Requirements
This IP is organized with [FuseSoC](https://github.com/olofk/fusesoc) and verified using Pytest, FuseSoC, Edalize, and Cocotb 2.0 (requires Python `>= 3.10`).

Install the Python environment with `uv` (recommended) or `pip`:

```bash
# Recommended: uv
uv sync

# Or standard pip inside a virtual environment
pip install -e .
```

External EDA tools expected on `PATH`:
- Simulation: `verilator` (default, `>= 5.x`), `xrun` (Cadence Xcelium), `vcs` (Synopsys VCS)
- Static lint: `slang`, `verilator`, `verible-verilog-lint` (missing linters are automatically skipped)
- Synthesis (optional): `synplify_premier_dp` (FPGA), `dc_shell-t` (ASIC, Synopsys Design Compiler)

### RTL Infrastructure Dependencies
This IP core depends on the [Hasunosora HDL Infrastructure Library](https://github.com/hasu-ic-club/hasunosora-hdl-infra).
The library is pre-configured in [`fusesoc.conf`](fusesoc.conf). Fetch or update it before running lint or simulation:

```bash
uv run fusesoc --config=fusesoc.conf library update
```

### LUT Generation Script
[`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (with curve/function/preset definitions in [`proj/scripts/lut_funcs.py`](proj/scripts/lut_funcs.py)) generates Remez minimax LUT tables, evaluates bit-accurate ULP errors, exports external ROM images (`.hex`, `.mem`, or standalone `.sv` modules), and regenerates built-in 3-tier SystemVerilog packages:

```bash
# List supported functions, curves, and built-in presets
uv run python proj/scripts/gen_lut.py --list-funcs

# Evaluate FP32 built-in LUT geometry and per-curve ULP error (default preset: hsf4)
uv run python proj/scripts/gen_lut.py -m 23 --show-map
uv run python proj/scripts/gen_lut.py --preset hsf4r -m 23 --show-map

# Verify all 3 built-in tiers across M = 1..23
uv run python proj/scripts/gen_lut.py --verify-tiers
uv run python proj/scripts/gen_lut.py --preset hsf4r --verify-tiers

# Compose a custom function subset and compare candidate (poly_type, k, G) options
uv run python proj/scripts/gen_lut.py --funcs rcp,rsqrt -m 23 --recommend

# Export a custom external ROM image (e.g. FP32 with k=8, G=5)
uv run python proj/scripts/gen_lut.py -m 23 -k 8 -p quadratic -g 5 --format hex -o fp32_k8_g5.hex
uv run python proj/scripts/gen_lut.py -m 23 -k 8 -p quadratic -g 5 --format sv -o fp32_ext_rom.sv

# Regenerate built-in 3-tier SystemVerilog packages
uv run python proj/scripts/gen_lut.py --preset hsf4  --gen-pkg proj/pkg/hsf4_lut_tables_pkg.sv
uv run python proj/scripts/gen_lut.py --preset hsf4r --gen-pkg proj/pkg/hsf4r_lut_tables_pkg.sv
```

### Running Lint and Simulation with Pytest

Run commands from the repository root:

```bash
# Run everything (static lint + all Cocotb simulations on Verilator)
uv run pytest

# Run static lint only (Slang, Verilator, Verible)
uv run pytest -m lint
uv run pytest -m lint --lint-tools=slang,verilator

# Run Cocotb simulations only (default simulator: Verilator)
uv run pytest -m sim

# Filter by variant, format, rounding mode, or special case name
uv run pytest -m sim -k "fpsfu_pipe"
uv run pytest -m sim -k "fprcp_pipe"
uv run pytest -m sim -k "fp32_rne"
uv run pytest -m sim -k "fp8"
uv run pytest -m sim -k "rtn"
uv run pytest -m sim -k "last_ctrl_pipe"
uv run pytest -m sim -k "daz_ftz"
uv run pytest -m sim -k "ext_lut"

# Switch simulator backend to Cadence Xcelium or Synopsys VCS
uv run pytest -m sim --tool=xcelium -k "fp32_rne"
uv run pytest -m sim --tool=vcs -k "fp32_rne"

# Choose a stimulus profile (defined in test/sim_config.yaml: quick, default, long)
uv run pytest -m sim --profile=quick
uv run pytest -m sim --profile=long -k "fp32_rne"

# Override RNG seed, random vector count, or extra simulation options
uv run pytest -m sim -k "fp32_rne" --seed=12345 --cycles=500
uv run pytest -m sim -k "e1m3_rne" --sim-opt exhaustive_bits=9 --sim-opt max_stall_cycles=2048

# Run a single Cocotb test function inside a case
COCOTB_TEST_FILTER=directed_extremes uv run pytest -m sim -k "fp32_rne"

# Dump waveforms (auto-selects format per simulator, saved under build/pytest/)
#   verilator -> dump.vcd | xcelium -> ida.db (fallback: waves.shm) | vcs -> waves.fsdb (fallback: waves.vpd)
uv run pytest -m sim -k "fp32_rne" --waves
uv run pytest -m sim -k "fp32_rne" --wave-format=fst
uv run pytest -m sim -k "fp32_rne" --tool=xcelium --waves
uv run pytest -m sim -k "fp32_rne" --tool=vcs --wave-format=vpd
```

#### Pytest CLI Options

| Option | Default | Description |
| --- | --- | --- |
| `--tool` | `verilator` | Simulator backend (`verilator`, `xcelium`, `vcs`, ...) |
| `--profile` | `default` | Stimulus profile in [`test/sim_config.yaml`](test/sim_config.yaml) (`quick`, `default`, `long`) |
| `--seed` | *(from config)* | Global RNG seed (integer or `random`) |
| `--cycles` | *(from config)* | Override `random_cycles` (number of random vectors per test) |
| `--sim-opt KEY=VALUE` | *(none)* | Repeatable override for `sim_config.yaml` options (e.g. `exhaustive_bits=9`, `max_stall_cycles=2048`, `min_drain_cycles=128`) |
| `--waves` | `false` | Enable waveform capture (`vcd` / `ida` / `shm` / `fsdb` / `vpd`) |
| `--wave-format` | `auto` | Explicit waveform format (`vcd`, `fst`, `ida`, `shm`, `fsdb`, `vpd`); implies `--waves` |
| `--lint-tools` | `slang,verilator,verible` | Comma-separated linters enabled for `test/test_ip.py` |
| `--sim-config` | `test/sim_config.yaml` | Path to global simulation config YAML |
| `--cases` | *(auto-discovered)* | Comma-separated path(s) to custom `cases.yaml` manifest(s) (defaults to all `proj/**/cases.yaml`) |

### Standalone Execution via FuseSoC

You can also invoke the `lint`, `sim`, `synth`, or `synth_dc` targets directly through FuseSoC for arbitrary parameter combinations:

```bash
# Static Verilator lint
uv run fusesoc --config=fusesoc.conf run --target=lint hasunosora:arith:fpsfu_pipe

# Standalone Cocotb simulation with Verilator
PYTHONPATH=proj/tb:test \
  uv run fusesoc --config=fusesoc.conf run --target=sim hasunosora:arith:fpsfu_pipe \
  --tool=verilator --EXPONENT_WIDTH=8 --MANTISSA_WIDTH=23 \
  --FP_ROUND_MODE=0 --EN_LAST_CTRL_PIPE=0 --EN_DAZ_FTZ_MODE=0 --EN_EXT_LUT_ROM=0

# FPGA synthesis with Synplify Premier
uv run fusesoc --config=fusesoc.conf run --target=synth \
  --build-root=build/fpga_fp32_rne hasunosora:arith:fpsfu_pipe

# ASIC synthesis with Synopsys Design Compiler (provide your own .db standard cell library)
uv run fusesoc --config=fusesoc.conf run --target=synth_dc \
  --build-root=build/dc_fp32_rne hasunosora:arith:fpsfu_pipe \
  --EXPONENT_WIDTH=8 --MANTISSA_WIDTH=23 --FP_ROUND_MODE=0 \
  --EN_LAST_CTRL_PIPE=0 --EN_DAZ_FTZ_MODE=0 --EN_EXT_LUT_ROM=0 \
  --target_library=/path/to/stdcell.db
```

For `synth_dc`, [`proj/scripts/dc/synth.tcl`](proj/scripts/dc/synth.tcl) also recognizes optional environment variables: `DC_TARGET_LIB` (fallback if `--target_library` is omitted), `DC_LINK_LIBS`, `DC_CLK_PERIOD` (clock period in ns), `DC_SDC_FILE` (custom SDC path), `DC_MAX_CORES` (default `8`), `DC_RETIME_MODE` (`off` [default] / `full`), and `DC_GATE_CLOCK` (`0` [default] / `1`). Reports, gate-level netlist, and `.ddc` are generated under `<build-root>/hasunosora_arith_fpsfu_pipe_*/synth_dc-design_compiler/reports/`.

#### Core Parameters (`sim` / `synth` / `synth_dc` Targets)

| Parameter | Default | Description |
| --- | --- | --- |
| `EXPONENT_WIDTH` | `8` | Exponent bit width (1–32) |
| `MANTISSA_WIDTH` | `23` | Mantissa bit width (1–23) |
| `FP_ROUND_MODE` | `0` | `0`: RNE (ties to even), `1`: RTZ, `2`: RTP (+inf), `3`: RTN (-inf) |
| `EN_LAST_CTRL_PIPE` | `0` | `0`: disabled, `1`: enable control-signal registers in the final pipeline stage |
| `EN_DAZ_FTZ_MODE` | `0` | `0`: full IEEE 754 subnormal support, `1`: enable DAZ/FTZ mode |
| `EN_EXT_LUT_ROM` | `0` | `0`: use built-in 3-tier LUT ROM, `1`: use external 1-cycle synchronous LUT ROM interface |
| `EXT_LUT_DEPTH_EXP2` | `0` | External ROM base depth exponent `k` (`4 * 2^k` total entries; `0` = auto, 1–12 when `EN_EXT_LUT_ROM = 1`) |
| `EXT_LUT_POLY_TYPE` | `0` | External polynomial degree (`0`: auto, `1`: linear, `2`: quadratic) |
| `EXT_LUT_GUARD_BITS` | `4` | External internal fractional guard bits (`>= 4`) |

## Testing

The regression manifests cover both variants (92 configurations total: 46 for [`fpsfu_pipe`](proj/tb/cases.yaml) and 46 for [`fprcp_pipe`](proj/tb/hsf4r/cases.yaml)):
- 8 formats × 4 rounding modes (32 cases per variant): FP32 (`8:23`), FP16 (`5:10`), BF16 (`8:7`), FP8 E4M3 (`4:3`), FP8 E5M2 (`5:2`), FP4 E2M1 (`2:1`), `E=1` edge (`1:3`), and `M=1` edge (`3:1`)
- Mid-tier built-in LUT truncation (1 case per variant): `e8m15_rne` (`8:15`, TIER2 downward truncation)
- Last-stage control pipe (1 case per variant): `fp32_rne_last_ctrl_pipe` (`EN_LAST_CTRL_PIPE=1`)
- DAZ/FTZ mode (8 cases per variant): FP32 (`8:23`) across all 4 rounding modes, plus BF16 (`8:7`), FP8 E4M3 (`4:3`), FP4 E2M1 (`2:1`), and `e1m3` (`1:3`) in RNE
- External synchronous LUT ROM (4 cases per variant): auto, high-depth `G=5`, control-pipe, and FP16 quadratic `k=4`

Each configuration runs the same 5 Cocotb tests in [`proj/tb/sfu_cocotb_suite.py`](proj/tb/sfu_cocotb_suite.py) against the high-precision `Decimal` reference model [`proj/tb/floating_point.py`](proj/tb/floating_point.py):

| Test Function | Description |
| --- | --- |
| `directed_extremes` | Checks signed zeros, NaNs, infinities, negative `sqrt`/`rsqrt`, exact powers of two, LUT segment boundaries/midpoints, and overflow/underflow edges across all 4 opcodes. |
| `random_binary` | Generates uniform random operand bit patterns and random opcodes across the entire encoding space, including special values. |
| `random_finite` | Generates finite operands biased toward boundary exponents, active `exp2` domain, and `rcp` subnormal range, with input gaps (`0.85`) and output backpressure (`0.70`). |
| `exhaustive_small_width` | Checks every operand encoding across all 4 opcodes for small formats up to `exhaustive_bits` total width (default `9` bits, covering `fp8_e4m3`, `fp8_e5m2`, `fp4_e2m1`, `e1m3`, and `e3m1`). |
| `flow_control` | Verifies exact 5-cycle latency and II = 1 streaming, stall stability and full-capacity buffering under output backpressure (accounting for `EN_LAST_CTRL_PIPE`), and mid-flight reset flushing. |

Stimulus profiles (`quick`: 200 random vectors, `default`: 2000, `long`: 100000), `seed`, `reset_cycles`, `clk_period_ns`, `exhaustive_bits`, `max_stall_cycles`, and `min_drain_cycles` are configured in [`test/sim_config.yaml`](test/sim_config.yaml).

## Known Issues
Currently, we have not found any known functional issues with this IP core. If you encounter any problems or bugs, please report them by opening an issue in this repository.

## License
All hardware designs, RTL sources, constraints, and scripts in this repository are licensed under the Solderpad Hardware License, Version 2.1 (`Apache-2.0 WITH SHL-2.1`).

- See [LICENSE.SHL-2.1](LICENSE.SHL-2.1) for the Solderpad Hardware License v2.1 terms.
- See [LICENSE](LICENSE) for the underlying Apache License, Version 2.0 terms.

At your option, you may also treat this work as licensed under the standard Apache License, Version 2.0.

## Contributing
Contributions are welcome! If you find any issues or have suggestions for improvements, please open an issue or submit a pull request.
