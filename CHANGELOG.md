# Changelog

All notable milestones of `sky130-scalable-npu` are documented here.

## [0.3.0] - 2027-01-01

### Added
- **Tri-Modality Real Physical ML Benchmarks (`ml/download_datasets.py`, `ml/train_export_int8.py`):**
  - UCI Handwritten Digits (`1,797` real `8x8` images): `95.28%` FP32 -> **`95.83%`** HW `PPU_MODE=1` (Macro-F1 `95.75%`, `-0.56%` drop).
  - CWRU `12 kHz` Drive-End Bearing Faults (`10` official `.mat` files, `9,428` frames, strict chronological `75%/25%` + `1,024`-sample guard gap, `64`-bin log-FFT): `98.07%` FP32 -> **`98.16%`** HW `PPU_MODE=1` (`97.82%` `PPU_MODE=0`).
  - FSDD `8 kHz` Human Spoken Digits (`3,000` real `.wav` files, 6 speakers, strict per-speaker `80/20` split, `8x8` log-Mel spectrogram): `94.00%` FP32 -> **`93.50%`** HW `PPU_MODE=1` (`93.00%` `PPU_MODE=0`).
  - Provenance manifest (`data/DATASET_MANIFEST.json`), diagnostic plots (`results/p2_simd4/figures/real_datasets_diagnostics.png`), and **`300/300` bit-exact RTL verification** (`tb/tb_p2_ml_inference.v` on `OPENRAM` and `DFF`).
- **Post-Layout Gate-Level VCD Power (`scripts/run_vcd_power.py`):**
  - OpenSTA `2.7.0` + OpenRCX `nom.spef` + routed `.nl.v` gate-level VCD switching analysis at `40 MHz` (`TT 25C 1.80 V`): Phase 2 achieves **`7.7946 mW`**, **`51.76 pJ/MAC`** (**`52.85x` vs Phase 0**, **`7.50x` vs Phase 1**), **`0.5848 GOP/s/mm^2`**, and **`98.21 nJ/inference`** on gate-level UCI Digits.
- **Dual Physical Shuttle Packaging (Full SKY130A GDSII Sign-Off, `0` DRC/LVS/Antenna/PDN/XOR, `9/9` PVT `40 MHz`):**
  - **Caravel OpenMPW (`wrappers/caravel/user_project_wrapper.v`, `2,920 x 3,520 um`):** Hardened `npu_p2_simd4_ppu` OpenRAM macro dropped onto `0x3000_0000` Wishbone with gap-aligned `met5` PDN straps (`Nom +4.43 ns`, `SS +1.62 ns`, `Hold +2.10 ns`).
  - **Tiny Tapeout `6x2` (`wrappers/tinytapeout/tt_um_ridhoja1_npu_p2_lite.v`, `1,007.4 x 225.76 um`):** Parameterized `SRAM_ADDR_W=4` (`64 B` multi-tile `CLEAR_ACC=0`) + `OUT_BUF_AW=2` (`4x32b`) + SPI Mode 0 bridge (`11,972` cells, `54.63%` util, `4.26 mW`, `Nom +14.30 ns`, `SS +2.84 ns`).
- **Physically Verified Tang Nano 4K Tri-Modality Firmware (`firmware/emcu_npu_p2/`):**
  - Hard ARM Cortex-M3 bare-metal image (`11,264 B`, `34.38%` of `32 KB FLASH256K`, `0` warnings) running 5 boot suites (`60` real held-out inferences = `600/600` bit-exact logits across CWRU + UCI + FSDD + `SysTick` SW-vs-NPU speedup) verified live on physical `GW1NSR-LV4C` silicon (`52.11 MHz`).
- **4-Target 3D GDS Viewer Workflow (`.github/workflows/gds_3d_viewer.yml`)** and **18-TB RTL CI (`.github/workflows/ci_rtl.yml`)**.

### Changed
- Parameterized `npu_p2_simd4_ppu.v` and `npu_sram_wrap.v` with backward-compatible `SRAM_ADDR_W` and `OUT_BUF_AW` (zero OpenRAM regression: `2602638500 ps`).
- Fixed Tang Nano 4K LED polarity (`Pin 10` near HDMI = Active-High) across all FPGA wrappers and smoke testbenches.
- Removed superseded synthetic `firmware/emcu_npu_p2/gen_mlp_model.py` and workshop intake residue.

## [0.2.0] - 2027-01-01

### Added
- Phase 2 `npu_p2_simd4_ppu`: 4-lane unified `9x9` SIMD MAC, Dual-Mode PPU (`PPU_MODE=0` Lite & `PPU_MODE=1` TFLite), `1x` OpenRAM `sky130_sram_1kbyte_1rw1r_32x256_8` (`760 x 720 um`, `0` DRC/LVS/XOR, `9/9` PVT `40 MHz`).
- Sipeed Tang Nano 4K standalone wrapper (`41.57 MHz`) and Hard ARM `EMCU` APB2-to-Wishbone SoC (`52.11 MHz`).
- Phase 2 self-contained Google Colab parity notebook (`notebooks/NPU_P2_SIMD4_OPENRAM_SKY130A_Colab.ipynb`).

## [0.1.0] - 2026-12-19

### Added
- Phase 1 `npu_p1_mac32`: Host-agnostic 32-bit Wishbone-Lite scalar `INT8 -> INT32` MAC with `512 B` DFF buffers (`683.32 x 694.04 um`, `met4`, `0` DRC/LVS/STA violations).
- Unified `scripts/run_phase.py` driver, `tb/golden_p1.py` 110-case verification, Phase 1 Colab notebook, and GitHub Actions RTL CI + 3D GDS Viewer.
