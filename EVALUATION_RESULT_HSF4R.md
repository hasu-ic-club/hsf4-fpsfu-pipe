# Synthesis Evaluation Results (HSF4R)

This document records the post-synthesis evaluation for `hsf4r_fprcp_pipe` (`v0.1`):
- Formats: `FP32` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 23`), `BF16` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 7`), `FP8 E4M3` (`EXPONENT_WIDTH = 4, MANTISSA_WIDTH = 3`)
- Pipeline Latency: `5 cycles` (`II = 1`)
- Subnormal Handling: `EN_DAZ_FTZ_MODE = 0` (full IEEE 754) and `EN_DAZ_FTZ_MODE = 1` (DAZ/FTZ)
- Fixed Parameters: `FP_ROUND_MODE = 0` (RNE), `EN_LAST_CTRL_PIPE = 0`, `EN_EXT_LUT_ROM = 0` (built-in 3-tier LUT ROM)

## FPGA

Post-synthesis estimates from Synplify (`W-2024.09`) targeting Xilinx Kintex UltraScale+ `XCKU5P-FFVA676-1-E` (`disable_io_insertion = true`, [`eval_timing_constraint.sdc`](proj/constraints/fpga_eval/eval_timing_constraint.sdc)).

- Values in `LUTs` are shown as `unpacked (packed Total LUTs)` as reported by Synplify.
- `Max RNE ULP` is the worst-case round-to-nearest-even error across all 3 normalized curves (`rcp`, `rsqrt_even`, `rsqrt_odd`), evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4r`, `samples = 512` per segment).
- For `FP32` (TIER2, `320 x 63b` active entries in a `512 x 63b` power-of-two ROM), the built-in LUT maps to 1 `RAMB36E2`, and the squarer and two polynomial multipliers map to 3 `DSP48E2` blocks.
- For `BF16` (TIER0, `40 x 20b`), the linear-degree LUT maps into distributed LUTs (`0 BRAM36`) and uses 1 `DSP48E2` block; for `FP8 E4M3` (TIER0 truncated, `40 x 12b`), both the LUT and narrow linear multiplier map into fabric LUTs (`0 BRAM36`, `0 DSP48E2`).

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 5 cycles | 350 MHz | 1 | 550 (523) | 276 | 3 | 1 | 0.8107 | 336.0 MHz |
| FP32 RNE (DAZ/FTZ) | `1` | 5 cycles | 350 MHz | 1 | 268 (252) | 215 | 3 | 1 | 0.8107 | 362.5 MHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 5 cycles | 420 MHz | 1 | 250 (235) | 137 | 1 | 0 | 0.5946 | 443.6 MHz |
| BF16 RNE (DAZ/FTZ) | `1` | 5 cycles | 450 MHz | 1 | 169 (164) | 132 | 1 | 0 | 0.5946 | 484.6 MHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 5 cycles | 500 MHz | 1 | 127 (116) | 96 | 0 | 0 | 0.5567 | 885.6 MHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 5 cycles | 500 MHz | 1 | 93 (85) | 93 | 0 | 0 | 0.5567 | 1127.6 MHz |

## ASIC

Post-synthesis estimates from Synopsys Design Compiler (`O-2018.06-SP1`, `compile_ultra`, `DC_RETIME_MODE = off`, `DC_GATE_CLOCK = 0`) targeting the TSMC 16FFC standard cell library (`tcbn16ffcllbwp16p90`, `TT`, `0.8 V`, `85 °C`, CCS, `ZeroWireload`, `50 ps` setup uncertainty, `15%` I/O delay, [`eval_timing_constraint_16nm.sdc`](proj/constraints/asic_eval/tcbn16/eval_timing_constraint_16nm.sdc)).

- Gate equivalents (`kGE`) are normalized to `ND2D1BWP16P90` (`0.20736 μm²`).
- The built-in LUT ROM is synthesized into standard cells and included in total cell area.
- `Est. Power` is evaluated at each row's constrained clock frequency with default switching activity.
- `Est. fMax` includes `50 ps` setup clock uncertainty.
- `Max RNE ULP` is evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4r`, `samples = 512` per segment).

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 5 cycles | 2.00 GHz | 1 | 2702.3 | 13.03 | 318 | 5.64 | 0.8107 | 1.94 GHz |
| FP32 RNE (DAZ/FTZ) | `1` | 5 cycles | 2.00 GHz | 1 | 2493.0 | 12.02 | 314 | 5.42 | 0.8107 | 1.92 GHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 5 cycles | 2.63 GHz | 1 | 492.1 | 2.37 | 158 | 1.51 | 0.5946 | 2.63 GHz |
| BF16 RNE (DAZ/FTZ) | `1` | 5 cycles | 2.78 GHz | 1 | 433.2 | 2.09 | 154 | 1.57 | 0.5946 | 2.72 GHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 5 cycles | 3.33 GHz | 1 | 292.4 | 1.41 | 103 | 1.25 | 0.5567 | 3.17 GHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 5 cycles | 3.57 GHz | 1 | 232.6 | 1.12 | 100 | 1.15 | 0.5567 | 3.58 GHz |
