# Synthesis Evaluation Results (HSF4E)

This document records the post-synthesis evaluation for `hsf4e_fpexp_pipe` (`v0.1`):
- Formats: `FP32` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 23`), `BF16` (`EXPONENT_WIDTH = 8, MANTISSA_WIDTH = 7`), `FP8 E4M3` (`EXPONENT_WIDTH = 4, MANTISSA_WIDTH = 3`)
- Pipeline Latency: `6 cycles` (`II = 1`)
- Subnormal Handling: `EN_DAZ_FTZ_MODE = 0` (full IEEE 754) and `EN_DAZ_FTZ_MODE = 1` (DAZ/FTZ)
- Fixed Parameters: `FP_ROUND_MODE = 0` (RNE), `EN_LAST_CTRL_PIPE = 0`, `EN_EXT_LUT_ROM = 0` (built-in 3-tier LUT ROM)

## FPGA

Post-synthesis estimates from Synplify (`W-2024.09`) targeting Xilinx Kintex UltraScale+ `XCKU5P-FFVA676-1-E` (`disable_io_insertion = true`, [`eval_timing_constraint.sdc`](proj/constraints/fpga_eval/eval_timing_constraint.sdc)).

- Values in `LUTs` are shown as `unpacked (packed Total LUTs)` as reported by Synplify.
- `Max RNE ULP` is the worst-case round-to-nearest-even error on the normalized `exp2` curve (`exp(x) = 2^(x * log2(e))`), evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4e`, `samples = 512` per segment).
- For `FP32` (TIER2, `64 x 66b`), the built-in LUT maps into distributed LUTs (`0 BRAM36`), and the squarer and two polynomial multipliers map to 3 `DSP48E2` blocks.
- For `BF16` (TIER0, `8 x 21b`) and `FP8 E4M3` (TIER0 truncated, `8 x 13b`), the linear-degree LUT maps into distributed LUTs (`0 BRAM36`) and uses 1 `DSP48E2` block.

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 6 cycles | 350 MHz | 1 | 978 (820) | 361 | 3 | 0 | 0.8868 | 331.7 MHz |
| FP32 RNE (DAZ/FTZ) | `1` | 6 cycles | 350 MHz | 1 | 810 (720) | 333 | 3 | 0 | 0.8868 | 329.5 MHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 6 cycles | 420 MHz | 1 | 336 (307) | 203 | 1 | 0 | 0.6736 | 478.0 MHz |
| BF16 RNE (DAZ/FTZ) | `1` | 6 cycles | 450 MHz | 1 | 278 (266) | 206 | 1 | 0 | 0.6736 | 498.8 MHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | LUTs | FFs | DSP48 | BRAM36 | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 6 cycles | 500 MHz | 1 | 182 (171) | 139 | 1 | 0 | 0.6078 | 539.9 MHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 6 cycles | 500 MHz | 1 | 145 (138) | 134 | 1 | 0 | 0.6078 | 525.4 MHz |

## ASIC

Post-synthesis estimates from Synopsys Design Compiler (`O-2018.06-SP1`, `compile_ultra`, `DC_RETIME_MODE = off`, `DC_GATE_CLOCK = 0`) targeting the TSMC 16FFC standard cell library (`tcbn16ffcllbwp16p90`, `TT`, `0.8 V`, `85 °C`, CCS, `ZeroWireload`, `50 ps` setup uncertainty, `15%` I/O delay, [`eval_timing_constraint_16nm.sdc`](proj/constraints/asic_eval/tcbn16/eval_timing_constraint_16nm.sdc)).

- Gate equivalents (`kGE`) are normalized to `ND2D1BWP16P90` (`0.20736 μm²`).
- The built-in LUT ROM is synthesized into standard cells and included in total cell area.
- `Est. Power` is evaluated at each row's constrained clock frequency with default switching activity.
- `Est. fMax` includes `50 ps` setup clock uncertainty.
- `Max RNE ULP` is evaluated by [`proj/scripts/gen_lut.py`](proj/scripts/gen_lut.py) (`--preset hsf4e`, `samples = 512` per segment).

### FP32 (`E=8, M=23`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP32 RNE (IEEE 754) | `0` | 6 cycles | 2.00 GHz | 1 | 2990.3 | 14.42 | 414 | 7.51 | 0.8868 | 1.91 GHz |
| FP32 RNE (DAZ/FTZ) | `1` | 6 cycles | 2.00 GHz | 1 | 2864.6 | 13.81 | 410 | 7.50 | 0.8868 | 1.93 GHz |

### BF16 (`E=8, M=7`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| BF16 RNE (IEEE 754) | `0` | 6 cycles | 2.63 GHz | 1 | 780.5 | 3.76 | 210 | 2.55 | 0.6736 | 2.63 GHz |
| BF16 RNE (DAZ/FTZ) | `1` | 6 cycles | 2.78 GHz | 1 | 757.3 | 3.65 | 206 | 2.67 | 0.6736 | 2.63 GHz |

### FP8 E4M3 (`E=4, M=3`)

| Configuration | `EN_DAZ_FTZ_MODE` | Latency | Constraint | II | Cell Area (μm²) | Gate Equiv. (kGE) | FFs | Est. Power (mW) | Max RNE ULP | Est. fMax |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| FP8 E4M3 RNE (IEEE 754) | `0` | 6 cycles | 3.33 GHz | 1 | 395.9 | 1.91 | 139 | 1.78 | 0.6078 | 3.04 GHz |
| FP8 E4M3 RNE (DAZ/FTZ) | `1` | 6 cycles | 3.57 GHz | 1 | 402.7 | 1.94 | 135 | 1.84 | 0.6078 | 3.17 GHz |
