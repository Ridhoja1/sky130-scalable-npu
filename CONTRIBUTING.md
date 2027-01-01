# Contributing to `sky130-scalable-npu`

Thank you for your interest in contributing to `sky130-scalable-npu`. Every contribution must preserve hardware determinism, open-source EDA reproducibility, and clean physical sign-off.

## Development Workflow

1. Fork the repository and create a focused feature or fix branch off `main`.
2. Keep RTL changes modular under `rtl/common/` or `rtl/<phase>/`, and place platform integration inside `wrappers/<target>/`.
3. Never commit bulky generated binaries or raw third-party datasets (`.gds`, `.def`, `.spef`, `.sdf`, `.nl.v`, `.pnl.v`, `.fs`, `.bin`, `.elf`, `.mat`, `.wav`, `.npz`, `.venv/`). See `.gitignore`.

## Required Verification Before Opening a Pull Request

### 1. RTL & Golden Model Regression
Run the complete Icarus Verilog simulation matrix (mirrors `.github/workflows/ci_rtl.yml`):

```bash
python3 tb/golden_p1.py
python3 tb/golden_p2.py
iverilog -g2012 -o /tmp/sim_p1.vvp rtl/common/npu_sram_wrap.v rtl/common/wb_csr.v rtl/p1_mac32/npu_p1_mac32.v tb/tb_p1_mac32.v && vvp /tmp/sim_p1.vvp
iverilog -g2012 -Ptb_p2_simd4_ppu.PPU_MODE=1 -Ptb_p2_simd4_ppu.MEM_TYPE=\"DFF\" -Ptb_p2_simd4_ppu.VCD_ENABLE=0 -o /tmp/sim_p2.vvp rtl/common/npu_sram_wrap.v rtl/common/npu_ppu.v rtl/common/wb_csr_p2.v rtl/p2_simd4/npu_p2_simd4_ppu.v tb/tb_p2_simd4_ppu.v && vvp /tmp/sim_p2.vvp
iverilog -g2012 -Ptb_p2_ml_inference.PPU_MODE=1 -Ptb_p2_ml_inference.MEM_TYPE=\"DFF\" -Ptb_p2_ml_inference.VCD_ENABLE=0 -o /tmp/sim_ml.vvp rtl/common/npu_sram_wrap.v rtl/common/npu_ppu.v rtl/common/wb_csr_p2.v rtl/p2_simd4/npu_p2_simd4_ppu.v tb/tb_p2_ml_inference.v && vvp /tmp/sim_ml.vvp
```

### 2. ASIC Physical Sign-Off (When Modifying Synthesized RTL or Constraints)
Hardened layouts (`p1`, `p2`, `tt`, `caravel`) must close **LibreLane 3.0.16 (`sky130A`)** with:
- `0` Magic DRC, `0` KLayout DRC, `0` Route DRC, `0` Netgen LVS, `0` Antenna, `0` PDN, and `0` XOR errors
- `9/9` PVT corners passing setup and hold at `40 MHz` (`25.0 ns`)
- Updated `evidence_manifest.json`, `final_metrics.json`, `.oas`, and `_gds_hd.png`

### 3. ML Dataset & Quantization Changes
- Use only verifiable public physical datasets with documented provenance and SHA-256 checksums in `data/DATASET_MANIFEST.json`.
- Enforce strict anti-leakage splits (chronological guard gaps for time series, per-speaker splits for speech) and train-only quantization calibration.

## Commit & Pull Request Guidelines
- Use Conventional Commits (`feat(rtl): ...`, `fix(caravel): ...`, `docs: ...`).
- Complete all items in `.github/PULL_REQUEST_TEMPLATE.md` and attach empirical test output.
