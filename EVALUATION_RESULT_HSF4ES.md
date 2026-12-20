# Synthesis Evaluation Results (HSF4ES)

This document records the post-synthesis evaluation for `hsf4es_fpexpsilu_pipe` (`v0.1`):
- Formats: `FP32` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 23`), `BF16` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 7`), `FP8 E4M3` (`EXPONENT_WIDTH = 4, MANTISSA_WIDTH = 3`)
- Pipeline Latency: `10 cycles` (`II = 1`)
- Subnormal Handling: `EN_DAZ_FTZ_MODE = 0` (full IEEE 754) and `EN_DAZ_FTZ_MODE = 1` (DAZ/FTZ)
- Fixed Parameters: `FP_ROUND_MODE = 0` (RNE), `EN_LAST_CTRL_PIPE = 0`, `EN_EXT_LUT_ROM = 0` (built-in 3-tier `exp2` LUT ROM and Goldschmidt seed LUT)

## FPGA

Post-synthesis estimates from Synplify (`W-2024.09`) targeting Xilinx Kintex UltraScale+ `XCKU5P-FFVA676-1-E` (`disable_io_insertion = true`, [`eval_timing_constraint.sdc`](proj/constraints/fpga_eval/eval_timing_constraint.sdc)).

- Values in `LUTs` are shown as `unpacked (packed Total LUTs)` as reported by Synplify (including inferred `SRL16E` shift registers).
- `Max RNE ULP` is the worst-case round-to-nearest-even error on the normalized `exp2` curve evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4es`, `samples = 512` per segment).
- The Goldschmidt reciprocal seed table (`--preset hsf4es_gs`) achieves `0.6540` ULP for `FP32` (TIER2, `64 x 26b` linear), `0.5539` ULP for `BF16` (TIER1, `32 x 19b` linear), and `0.6286` ULP for `FP8 E4M3` (TIER0, `64 x 7b` direct).
- For `FP32`, the built-in `exp2` LUT (`128 x 63b`) maps to 1 `RAMB36E2`, while the Goldschmidt seed LUT (`64 x 26b`) maps into distributed LUTs.
- For `BF16` and `FP8 E4M3`, both built-in LUTs map into distributed LUTs (`0 BRAM36`).

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 10 cycles | 350 MHz | 1 | 1629 (1423) | 730 | 7 | 1 | 0.6827 | 293.4 MHz |
| FP32 RNE (DAZ/FTZ) | `1` | 10 cycles | 350 MHz | 1 | 1393 (1216) | 836 | 7 | 1 | 0.6827 | 294.0 MHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 10 cycles | 420 MHz | 1 | 643 (551) | 450 | 3 | 0 | 0.5910 | 362.5 MHz |
| BF16 RNE (DAZ/FTZ) | `1` | 10 cycles | 450 MHz | 1 | 589 (526) | 492 | 3 | 0 | 0.5910 | 362.5 MHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 10 cycles | 500 MHz | 1 | 356 (327) | 279 | 1 | 0 | 0.5928 | 500.7 MHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 10 cycles | 500 MHz | 1 | 337 (316) | 304 | 1 | 0 | 0.5928 | 579.4 MHz |

## ASIC

Post-synthesis estimates from Synopsys Design Compiler (`O-2018.06-SP1`, `compile_ultra`, `DC_RETIME_MODE = off`, `DC_GATE_CLOCK = 0`) targeting the TSMC 16FFC standard cell library (`tcbn16ffcllbwp16p90`, `TT`, `0.8 V`, `85 °C`, CCS, `ZeroWireload`, `50 ps` setup uncertainty, `15%` I/O delay, [`eval_timing_constraint_16nm.sdc`](proj/constraints/asic_eval/tcbn16/eval_timing_constraint_16nm.sdc)).

- Gate equivalents (`kGE`) are normalized to `ND2D1BWP16P90` (`0.20736 μm²`).
- The built-in `exp2` LUT ROM and Goldschmidt seed LUT are synthesized into standard cells and included in total cell area.
- `Est. Power` is evaluated at each row's constrained clock frequency with default switching activity.
- `Est. fMax` includes `50 ps` setup clock uncertainty.
- `Max RNE ULP` is evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4es`, `samples = 512` per segment).

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 10 cycles | 2.00 GHz | 1 | 6246.4 | 30.12 | 1087 | 15.16 | 0.6827 | 1.80 GHz |
| FP32 RNE (DAZ/FTZ) | `1` | 10 cycles | 2.00 GHz | 1 | 6200.9 | 29.90 | 1083 | 15.09 | 0.6827 | 1.81 GHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 10 cycles | 2.63 GHz | 1 | 1953.8 | 9.42 | 587 | 6.77 | 0.5910 | 2.31 GHz |
| BF16 RNE (DAZ/FTZ) | `1` | 10 cycles | 2.78 GHz | 1 | 1818.4 | 8.77 | 583 | 6.81 | 0.5910 | 2.30 GHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 10 cycles | 3.33 GHz | 1 | 982.0 | 4.74 | 384 | 4.78 | 0.5928 | 2.60 GHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 10 cycles | 3.57 GHz | 1 | 931.5 | 4.49 | 380 | 4.88 | 0.5928 | 2.52 GHz |
