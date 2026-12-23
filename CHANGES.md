# Changes of HSF4-FPSFU-PIPE

## Dec 24, 2026: Variant HSF4ESM released

Added the `HSF4ESM` variant, supporting dynamic switching between `c*exp(x)` and `c*SiLU(x)` with II = 1 and < 1 ULP accuracy in RNE.

We reused the built-in exp2 and Goldschmidt LUTs, polynomial evaluation, denominator accumulation, and post-processing units from HSF4/HSF4ES. 

Operand C's preprocessing and multiplication is run in parallel with `exp(x)` and `SiLU(x)`.

## Dec 23, 2026: HSF4ES v0.2 - Datapath Bypass Optimization
Merged mutually exclusive `exp` and `SiLU` datapaths across Stages V–IX to eliminate redundant inter-stage bypass channels.

Folded exact power-of-2 denominator bypasses (`pass_x` and `denom_exact_one`) into `rcp_exact_one` (`rcp_seed = 1.0`), removing `x_mant` and `x_exp` pass-through registers after Stage VII and simplifying the Stage IX output mux.

Trimmed redundant operand and bypass bit widths (`x_mant` hidden bit, `x_exp` signed range, and early sticky folding for `exp(x)` fraction bypass), reducing flip-flop count by ~16%–19% on 16nm ASIC and ~14%–26% on FPGA.

## Dec 21, 2026: Variants HSF4R, HSF4E, HSF4ES released
We have released variants of HSF4 series SFU: `HSF4R`, `HSF4E` and `HSF4ES`.

`HSF4R` is a simplified core to calculate `rcp`($1/x$) and `rsqrt`($1/\sqrt x$).
We removed `exp2` and `sqrt` function from `HSF4` to build it, so it achieves a small area
footprint while supporting these two reciprocal functions.

`HSF4E` is a dedicated natural exponential (`exp`) compute core. Instead of calculate `exp2` (power of 2), 
`HSF4E` calculate the power of `e`. It's actually a `exp2` core with a $\log_2e$ scaling frontend, and we optimized
dataflow and performance for scaling and range reduce unit. 

`HSF4ES` is a AI-dedicated core supports popular function `SiLU(x)` and natural exponential (`exp`). 
The $\text{SiLU}(x)=\frac{x}{1+e^{-x}}$ function is a very popular activate function in modern LLM AI models.
And `exp` function can solve `softmax` related tasks. This core provides a tightly coupled combination, built with 
a dedicated Goldschmidt division backend, can completes both `SiLU` and `exp` computations within a 10-stage pipeline (supports dynamic function switching). This core may reduces the design complexity of AI processor SFU/VPUs.

All these variants maximize processing units (stages) sharing, their architectures can serve as references for one another.

We also provides new verification models and scripts for these new variants to ensure their functional correctness and 
floating-point precision (`<1 ULP RNE`).

## v0.1
- Implemented 5-stage pipelined parameterized floating-point special function unit (`hsf4_fpsfu_pipe`) supporting dynamic per-transaction `exp2`, `sqrt`, `rcp`, and `rsqrt` (`EXPONENT_WIDTH`: 1–32, `MANTISSA_WIDTH`: 1–23, `< 1 ULP` in RNE).
- Added built-in 3-tier prefix-packed Remez minimax LUT ROM (`hsf4_lut_tables_pkg` + `hsf4_lut_rom`) with compile-time tier truncation, optional external 1-cycle synchronous LUT ROM interface (`EN_EXT_LUT_ROM`), DAZ/FTZ mode (`EN_DAZ_FTZ_MODE`), and optional last-stage control pipeline registers (`EN_LAST_CTRL_PIPE`).
- Added `proj/scripts/gen_lut.py` for Remez minimax LUT generation, fixed-point ULP verification, and external ROM export (`.hex`, `.mem`, `.sv`).
- Added Pytest + Cocotb verification flow (46 configurations across formats, rounding modes, DAZ/FTZ, control pipe, and external LUT ROM) and static lint (`Slang`, `Verilator`, `Verible`).
- Added FPGA (`Synplify`) and 16nm ASIC (`Design Compiler`) synthesis flows and evaluation results (`EVALUATION_RESULT.md`).
