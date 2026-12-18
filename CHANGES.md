# Changes of HSF4-FPSFU-PIPE

## v0.1
- Implemented 5-stage pipelined parameterized floating-point special function unit (`hsf4_fpsfu_pipe`) supporting dynamic per-transaction `exp2`, `sqrt`, `rcp`, and `rsqrt` (`EXPONENT_WIDTH`: 1–32, `MANTISSA_WIDTH`: 1–23, `< 1 ULP` in RNE).
- Added built-in 3-tier prefix-packed Remez minimax LUT ROM (`hsf4_lut_tables_pkg` + `hsf4_lut_rom`) with compile-time tier truncation, optional external 1-cycle synchronous LUT ROM interface (`EN_EXT_LUT_ROM`), DAZ/FTZ mode (`EN_DAZ_FTZ_MODE`), and optional last-stage control pipeline registers (`EN_LAST_CTRL_PIPE`).
- Added `proj/scripts/gen_lut.py` for Remez minimax LUT generation, fixed-point ULP verification, and external ROM export (`.hex`, `.mem`, `.sv`).
- Added Pytest + Cocotb verification flow (46 configurations across formats, rounding modes, DAZ/FTZ, control pipe, and external LUT ROM) and static lint (`Slang`, `Verilator`, `Verible`).
- Added FPGA (`Synplify`) and 16nm ASIC (`Design Compiler`) synthesis flows and evaluation results (`EVALUATION_RESULT.md`).
