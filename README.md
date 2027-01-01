# SKY130A Scalable INT8 NPU (`sky130-scalable-npu`)

[![RTL CI](https://img.shields.io/github/actions/workflow/status/Ridhoja1/sky130-scalable-npu/ci_rtl.yml?branch=main&style=flat-square&label=RTL%20CI)](https://github.com/Ridhoja1/sky130-scalable-npu/actions/workflows/ci_rtl.yml)
[![3D GDS Viewer](https://img.shields.io/github/actions/workflow/status/Ridhoja1/sky130-scalable-npu/gds_3d_viewer.yml?branch=main&style=flat-square&label=3D%20GDS%20Viewer)](https://github.com/Ridhoja1/sky130-scalable-npu/actions/workflows/gds_3d_viewer.yml)
[![PDK SKY130A](https://img.shields.io/badge/PDK-SKY130A%20130nm-0F4C81?style=flat-square)](https://skywater-pdk.readthedocs.io/)
[![License Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-2E7D32?style=flat-square)](LICENSE)
[![Phase 2 Colab](https://img.shields.io/badge/Colab-Phase%202%20OpenRAM-F9AB00?style=flat-square&logo=googlecolab&logoColor=white)](https://colab.research.google.com/github/Ridhoja1/sky130-scalable-npu/blob/main/notebooks/NPU_P2_SIMD4_OPENRAM_SKY130A_Colab.ipynb)
[![Phase 1 Colab](https://img.shields.io/badge/Colab-Phase%201%20Baseline-F9AB00?style=flat-square&logo=googlecolab&logoColor=white)](https://colab.research.google.com/github/Ridhoja1/sky130-scalable-npu/blob/main/notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb)

Host-agnostic, parameterized **INT8 Neural Processing Unit (`npu_core`)** built on **SkyWater `SKY130A` (130 nm)** with deterministic **Local WSL2 and Google Colab** parity, real tri-modality **PyTorch QAT INT8 ML-to-Silicon verification**, **OpenSTA 2.7.0 post-layout gate-level VCD power (`51.76 pJ/MAC`)**, full physical sign-off across **four silicon targets** (Standalone Macro, **Caravel `user_project_wrapper`**, **Tiny Tapeout `6x2` tile**), and **physically verified Sipeed Tang Nano 4K Hard ARM `EMCU` FPGA execution**.

---

## Architecture Overview (Modular IP + Swappable Wrappers)

```mermaid
flowchart LR
    subgraph Targets["Multi-Target Wrappers (Zero Core Edits)"]
        T1["Caravel OpenMPW\nuser_project_wrapper\n2,920 x 3,520 um\n0x3000_0000 WB"]
        T2["Tiny Tapeout 6x2\ntt_um_ridhoja1_npu_p2_lite\n1,007.4 x 225.76 um\nSPI Mode 0 -> WB"]
        T3["Standalone Macro\nnpu_p2_simd4_ppu\n760 x 720 um\nSKY130A met4"]
        T4["Tang Nano 4K FPGA\nHard ARM EMCU 52.11 MHz\nAPB2 0x4000_2400 -> WB"]
    end

    subgraph Core["npu_p2_simd4_ppu (32-bit Wishbone-Lite Core)"]
        CSR["wb_csr_p2\nBanks 0..3 | Sticky W1C\nCYCLE_CNT | Busy Guard"]
        MEM["npu_sram_wrap\nOPENRAM 1KB 1RW1R\nFPGA_BSRAM | DFF 64B"]
        SIMD["4-Lane 9x9 SIMD MAC\nS_PIPE Decoupled\n4.0 MAC/cycle Peak"]
        PPU["Dual-Mode npu_ppu\nM0 Lite 2-cyc\nM1 TFLite 4-cyc M0_u16"]
    end

    Targets -->|"32-bit Wishbone-Lite"| CSR
    CSR --> MEM
    MEM --> SIMD
    SIMD --> PPU
    PPU --> CSR
```

- **Bus Standard:** 32-bit **Wishbone-Lite** slave (`rtl/common/wb_csr.v` for Phase 1; `rtl/common/wb_csr_p2.v` for Phase 2 covering `0x0000`-`0x403C`, banks `0..3`, single-cycle synchronous `wb_ack_o`, sticky W1C `DONE`/`SAT_FLAG`, `CYCLE_CNT`, `PHASE_ID=0x02`, `ARRAY_N=4`, and busy-write protection).
- **Parameterized Memory & Output Abstraction:** `rtl/common/npu_sram_wrap.v` (`MEM_TYPE = "OPENRAM" | "FPGA_BSRAM" | "DFF"`, `SRAM_ADDR_W = 8` for `1 KB` OpenRAM/FPGA or `4` for `64 B` multi-tile Tiny Tapeout, `OUT_BUF_AW = 4 | 2`) with `CLEAR_ACC=0` multi-tile chaining.
- **Compute & Post-Processing (Phase 2):** 4-lane unified `9x9` signed/unsigned SIMD MAC (`4.0 MAC/cycle` peak) with `S_PIPE` falling-edge SRAM decoupling (`act_pipe_q`/`wt_pipe_q`), paired with dual-mode `rtl/common/npu_ppu.v`:
  - `PPU_MODE=0` (Lite, 2-cycle): `Bias32 + ReLU -> RNE_Shift + ZP -> sat_int8` (FPGA & Tiny Tapeout).
  - `PPU_MODE=1` (TFLite/PyTorch, 4-cycle `S1a+S1b+S2+S3`): per-channel `Bias32 + ReLU -> 32x16 M0_u16 -> 49-bit RNE_Shift + ZP -> sat_int8` (Standalone Macro & Caravel).
- **Multi-Target Wrappers (Zero Core Rewrites):**
  - `wrappers/caravel/user_project_wrapper.v` (`2,920 x 3,520 um`, `0x3000_0000` Wishbone decode dropping hardened `npu_p2_simd4_ppu` OpenRAM macro).
  - `wrappers/tinytapeout/tt_um_ridhoja1_npu_p2_lite.v` + `tt_spi_to_wb.v` (`1,007.4 x 225.76 um` `6x2` tile, SPI Mode 0 to Wishbone bridge).
  - `wrappers/fpga_tangnano4k/{npu_p2_tangnano4k.v, npu_p2_emcu_top.v, apb2_to_wishbone_lite.v}` (Sipeed Tang Nano 4K standalone & Hard ARM Cortex-M3 `EMCU` SoC).

---

## Real Tri-Modality PyTorch QAT INT8 ML-to-Silicon Verification (`ml/train_export_int8.py`)

All three neural networks are trained from **100% real public physical datasets** (archived locally via `ml/download_datasets.py`, full provenance & SHA-256 checksums in `data/DATASET_MANIFEST.json`) using PyTorch 2.16 Quantization-Aware Training (STE symmetric INT8), exported to exact TFLite dyadic parameters (`M0_u16` error `<= 0.0012%`) and power-of-2 Lite shifts, and verified **100% bit-exact** across **`300` held-out real samples** in Icarus Verilog (`tb/tb_p2_ml_inference.v`, `OPENRAM PPU_MODE=1` + `DFF PPU_MODE=0`), post-layout routed `.nl.v` gate-level netlist, and **Tang Nano 4K Hard ARM `EMCU` Flash firmware** (`60` held-out samples = `600` bit-exact logits in `11,264 B` Flash):

| Benchmark (Real Public Physical Dataset) | Modality & Split Protocol | Topology / Footprint | FP32 Test | PyTorch QAT | HW Bit-Exact `PPU_MODE=1` (Macro-F1) | HW Bit-Exact `PPU_MODE=0` (Macro-F1) | RTL (`100`x) & FPGA (`20`x) Bit-Exact |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **UCI Handwritten Digits** (`1,797` real `8x8` images) | Optical Vision — Stratified `80/20` (`1,437` / `360` test) | `64->16->10` (`1,288 B`, `1,184` MACs) | `95.28%` | `95.83%` | **`95.83%`** (`95.75%`, `-0.56%` drop) | **`95.83%`** (`95.75%`) | `100/100` RTL (`94%` acc) \| `20/20` FPGA (`18/20` cls) |
| **CWRU `12 kHz` Bearing Faults** (`10` official `.mat`, `9,428` frames) | Industrial Vibration — Strict chronological `75%/25%` + `1,024`-sample guard gap (`7,093` / `2,335` test), `64`-bin log-FFT | `64->16->10` (`1,288 B`, `1,184` MACs) | `98.07%` | `98.20%` | **`98.16%`** (`98.16%`, `-0.09%` drop) | **`97.82%`** (`97.82%`, `0.26%` drop) | `100/100` RTL (`96%` acc) \| `20/20` FPGA (`19/20` cls) |
| **FSDD `8 kHz` Spoken Digits** (`3,000` real `.wav`, 6 speakers) | Human Speech Audio — Strict per-speaker `80/20` (`2,400` / `600` test), `8x8` log-Mel spectrogram | `64->16->10` (`1,288 B`, `1,184` MACs) | `94.00%` | `93.50%` | **`93.50%`** (`93.46%`, `0.50%` drop) | **`93.00%`** (`92.97%`, `1.00%` drop) | `100/100` RTL (`94%` acc) \| `20/20` FPGA (`20/20` cls) |

![Real Tri-Modality Physical Datasets Diagnostics](results/p2_simd4/figures/real_datasets_diagnostics.png)

Full quantization specs, per-layer `M0_u16`/`shift`, Macro-F1, and 10x10 confusion matrices are archived in `results/p2_simd4/ml_int8_report.json` (`data/DATASET_MANIFEST.json` records dataset URLs, citations, and SHA-256 digests).

---

## Post-Layout Gate-Level VCD Power & PPA Scaling (`OpenSTA 2.7.0` + `OpenRCX`)

Measured at `40.0 MHz` (`25.0 ns`, `TT 25C 1.80 V`) using post-layout routed `.nl.v` netlists, extracted `nom.spef` parasitics, and active gate-level VCD switching traces (`scripts/run_vcd_power.py`, archived in `results/p2_simd4/power_ppa_comparison.json`):

| Metric (`40 MHz`, `TT 25C 1.80 V`) | Phase 0: `yekvo8` (8-bit 8051 CPU) | Phase 1: `npu_p1_mac32` (Scalar DFF) | Phase 2: `npu_p2_simd4_ppu` (4-Lane SIMD + OpenRAM) | Gain (P2 vs P0 / P1) |
| :--- | :---: | :---: | :---: | :---: |
| **Die Area (`mm^2`)** | `0.15550` | `0.47425` | `0.54720` | `1x` OpenRAM (`-31.4%` stdcells vs P1) |
| **Active Stdcells / Macros** | `9,207` / `0` | `27,319` / `0` | `18,751` / `1` | `-31.4%` cells vs P1 |
| **Active Cycles (MAC Workload)** | `448` cyc (`16` MACs, `28.0` cyc/MAC) | `258` cyc (`256` MACs, `0.992` MAC/cyc) | **`136` cyc (`512` MACs, `3.765` MAC/cyc)** | **`103.9x` vs P0 / `3.8x` vs P1** |
| **Vectorless LibreLane Power** | `4.7538 mW` | `15.2917 mW` | `9.2150 mW` | `-39.7%` vs P1 |
| **Post-Layout VCD Active Power** | `3.9076 mW` | `15.3981 mW` | **`7.7946 mW`** (`1.54 mW` macro) | **`-49.4%` vs P1** |
| **Energy per MAC (`pJ/MAC`)** | `2,735.32 pJ` | `387.96 pJ` | **`51.76 pJ`** | **`52.85x` vs P0 / `7.50x` vs P1** |
| **Peak Area Efficiency (`GOP/s/mm^2`)** | `0.0184` | `0.1687` | **`0.5848`** (`0.320 GOP/s` peak) | **`31.8x` vs P0 / `3.47x` vs P1** |
| **Effective Energy Efficiency (`GOP/s/W`)** | `0.73` | `5.16` | **`38.64`** (`41.05` peak) | **`52.9x` vs P0 / `7.49x` vs P1** |
| **UCI Digits `64->16->10` Core Energy** | N/A | N/A | **`98.21 nJ / inference`** (`12.60 us`, gate-level verified) | End-to-end bus+core avg `7.05 mW` |

---

## Multi-Target Silicon Sign-Off Matrix (4 Hardened SKY130A Layouts + Tang Nano 4K FPGA)

| Target | Top Module | Die Area (`um`) | Memory / Interface | Stdcells / Macros | `9/9` PVT Timing (`25 ns` / 40 MHz) | DRC / LVS / Ant / PDN / XOR |
| :--- | :--- | :---: | :--- | :---: | :---: | :---: |
| **Caravel OpenMPW** | `user_project_wrapper` | `2,920.0 x 3,520.0` (`10.2784 mm^2`) | Hardened `npu_p2_simd4_ppu` OpenRAM `1 KB`, `0x3000_0000` WB | `4,493` / `1` | **PASS** (Nom `+4.43 ns`, SS `+1.62 ns`, Hold `+2.10 ns`) | **`0 / 0 / 0 / 0 / 0`** |
| **Tiny Tapeout `6x2`** | `tt_um_ridhoja1_npu_p2_lite` | `1,007.4 x 225.76` (`0.22743 mm^2`) | `64 B` DFF multi-tile + `4x32b` out_buf + `PPU_MODE=0` + SPI Mode 0 | `11,972` / `0` (`54.63%`) | **PASS** (Nom `+14.30 ns`, SS `+2.84 ns`, Hold `+0.11 ns`) | **`0 / 0 / 0 / 0 / 0`** |
| **Phase 2 Macro** | `npu_p2_simd4_ppu` | `760.0 x 720.0` (`0.54720 mm^2`) | `1x` OpenRAM `1 KB 1RW1R` (`479.78 x 397.5 um`), `PPU_MODE=1` | `18,751` / `1` (`56.81%`) | **PASS** (Nom `+4.44 ns`, SS `+1.33 ns`, Hold `+0.11 ns`) | **`0 / 0 / 0 / 0 / 0`** |
| **Phase 1 Baseline** | `npu_p1_mac32` | `683.32 x 694.04` (`0.47425 mm^2`) | `512 B` DFF (`256 B` Act + `256 B` Wt), scalar `1x1` MAC | `27,319` / `0` (`60.54%`) | **PASS** (Nom `+14.28 ns`, SS `+2.74 ns`, Hold `+0.11 ns`) | **`0 / 0 / 0 / 0 / 0`** |
| **Tang Nano 4K FPGA** | `npu_p2_emcu_top` / `npu_p2_tangnano4k` | `GW1NSR-LV4C` (`4,608` LUT4) | Hard ARM `EMCU` (`APB2 0x4000_2400`) + `8/10` BSRAM + `PPU_MODE=0` | `2,795` LUT4 (`60%`) | **Verified on Physical Silicon**: `52.11 MHz` EMCU SoC (`41.57 MHz` standalone) | `5/5` boot suites PASS on silicon: `60` real inferences (CWRU+UCI+FSDD, `600/600` bit-exact logits, `11,264 B` Flash) |

### Sign-Off Notes (OpenRAM & Hierarchical Caravel Macro Integration)
- **OpenRAM PDN (`npu_p2_simd4_ppu`):** Inside `sky130_sram_1kbyte_1rw1r_32x256_8.lef`, `vssd1` forms a sealed outer ring around `vccd1` with `OBS met1..met4`. Using `PDN_MULTILAYER=true` (`met4` vertical / `met5` horizontal) drops `via4` onto the macro's `vccd1` ring while `RT_MAX_LAYER="met4"` keeps zero signal routes on `met5`.
- **Caravel Hierarchical PDN (`user_project_wrapper`):** Top-level `met5` horizontal straps (`PDN_HPITCH=153.18`, `PDN_HOFFSET=54.62`) align directly through the `148 um` open `met5` gaps between `u_npu_p2`'s internal `met5` stripes, dropping `via4` cleanly onto all 5 vertical `met4` power trunks of `u_npu_p2` with `0` PDN/DRC/LVS violations.
- **DRC & Streamout Integrity:** `PRIMARY_GDSII_STREAMOUT_TOOL="klayout"` avoids Magic multi-top subcell leaks; `MAGIC_DRC_USE_GDS=true` with `sky130_sram_1kbyte_1rw1r_32x256_8.mag` plus zero-waiver full-GDS `KLayout sky130A_mr.drc` (`sram_exclude=false`) verify all 4 designs cleanly.

---

## Silicon Layout & RTL Schematics

### Multi-Target Tapeout Packaging (`Caravel OpenMPW` & `Tiny Tapeout 6x2`)
| Caravel `user_project_wrapper` (`2,920 x 3,520 um`, `1x` OpenRAM NPU) | Tiny Tapeout `6x2` (`1,007.4 x 225.76 um`, SPI + `64 B` Multi-Tile) |
| :---: | :---: |
| ![Caravel user_project_wrapper SKY130A Layout](results/caravel_p2/user_project_wrapper_gds_hd.png) | ![Tiny Tapeout 6x2 SKY130A Layout](results/tt_p2_lite/tt_um_ridhoja1_npu_p2_lite_gds_hd.png) |

### Core Macros (`Phase 2 OpenRAM` & `Phase 1 DFF Baseline`)
| Phase 2 `npu_p2_simd4_ppu` (`760.0 x 720.0 um`) | Phase 2 Synthesized RTL Schematic |
| :---: | :---: |
| ![npu_p2_simd4_ppu SKY130A Layout](results/p2_simd4/npu_p2_simd4_ppu_gds_hd.png) | ![npu_p2_simd4_ppu RTL Schematic](results/p2_simd4/rtl_p2_simd4.png) |

| Phase 1 `npu_p1_mac32` (`683.32 x 694.04 um`) | Phase 1 Synthesized RTL Schematic |
| :---: | :---: |
| ![npu_p1_mac32 SKY130A Layout](results/p1_mac32/npu_p1_mac32_gds_hd.png) | ![npu_p1_mac32 RTL Schematic](results/p1_mac32/rtl_p1_mac32.png) |

---

## Interactive 3D Silicon Viewer (Tiny Tapeout WebGL)

The `3D GDS Viewer` workflow packages all 4 `.oas` layouts, `2400x2400` HD renders, and the selector `index.html` into `sky130_npu_4target_3d_viewer_bundle`:

- **Caravel `user_project_wrapper`:** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fuser_project_wrapper.oas) | `results/caravel_p2/user_project_wrapper.oas`
- **Tiny Tapeout `6x2` (`tt_um_ridhoja1_npu_p2_lite`):** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Ftt_um_ridhoja1_npu_p2_lite.oas) | `results/tt_p2_lite/tt_um_ridhoja1_npu_p2_lite.oas`
- **Phase 2 Macro (`npu_p2_simd4_ppu`):** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p2_simd4_ppu.oas) | `results/p2_simd4/npu_p2_simd4_ppu.oas`
- **Phase 1 Baseline (`npu_p1_mac32`):** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p1_mac32.oas) | `results/p1_mac32/npu_p1_mac32.oas`

---

## Reproducibility (Local WSL2 == Google Colab)

```bash
# 1. Download & archive all 3 real public physical datasets locally (UCI + CWRU + FSDD)
uv run --with numpy --with scipy --with scikit-learn python3 ml/download_datasets.py

# 2. Train & export real PyTorch QAT INT8 models + 300 RTL vectors + 60-sample FPGA header
uv run --extra-index-url https://download.pytorch.org/whl/cpu --index-strategy first-index \
  --with torch --with numpy --with scipy --with scikit-learn --with matplotlib \
  python3 ml/train_export_int8.py --sync-firmware

# 3. Post-layout OpenRCX SPEF + OpenSTA 2.7.0 gate-level VCD power (Phase 0 vs 1 vs 2)
python3 scripts/run_vcd_power.py

# 4. Unified LibreLane 3.0.16 SKY130A sign-off driver (p1 | p2 | tt | caravel)
python3 scripts/run_phase.py --phase p2 --mode all
python3 scripts/run_phase.py --phase tt --mode all
python3 scripts/run_phase.py --phase caravel --mode gds
```

---

## Documentation Hub

| Document | Purpose |
| :--- | :--- |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Full Wishbone-Lite register map, dual-mode PPU spec, OpenRAM banking, and phased roadmap |
| [data/DATASET_MANIFEST.json](data/DATASET_MANIFEST.json) | Source URLs, academic citations, anti-leakage split protocols, and SHA-256 digests for UCI, CWRU, and FSDD |
| [results/p2_simd4/ml_int8_report.json](results/p2_simd4/ml_int8_report.json) | Per-layer TFLite dyadic quantization parameters (`M0_u16`, shift), Macro-F1, and 10x10 confusion matrices |
| [results/p2_simd4/power_ppa_comparison.json](results/p2_simd4/power_ppa_comparison.json) | Post-layout OpenRCX + OpenSTA 2.7.0 VCD dynamic power and `pJ/MAC` scaling across Phase 0, 1, and 2 |
| [CHANGELOG.md](CHANGELOG.md) | Versioned milestone history (`v0.1.0` -> `v0.3.0`) |
| [CONTRIBUTING.md](CONTRIBUTING.md) | RTL CI commands, LibreLane sign-off gates, and PR checklist |
| [SECURITY.md](SECURITY.md) | Private vulnerability reporting, offline data-flow boundaries, and supply-chain notes |

---

## Roadmap
- [x] **Phase 0:** `yekvo8` 8-bit 8051 dot-product baseline (`0.1555 mm^2`, `2,735.3 pJ/MAC`)
- [x] **Phase 1:** `npu_p1_mac32` Wishbone-Lite + `512 B` DFF + `met4` SKY130A GDSII (`388.0 pJ/MAC`) + Colab parity
- [x] **Phase 2 & Physical FPGA Bring-Up:** `npu_p2_simd4_ppu` (`4`-lane SIMD + Dual-Mode PPU + `1x` OpenRAM `1 KB` + 9/9 PVT `40 MHz` + `0` DRC/LVS/XOR + **physically verified Tang Nano 4K** standalone `41.57 MHz` & Hard ARM `EMCU` SoC `52.11 MHz`)
- [x] **Phase 2-Ext (Tri-Modality Real ML + VCD Power + Dual Shuttle Packaging):** 3 real public physical datasets (`95.83%` UCI Digits / `98.16%` CWRU `12 kHz` Bearing / `93.50%` FSDD Spoken Audio, `300/300` RTL bit-exact on `OPENRAM` & `DFF`, `60`-sample `11,264 B` Tang Nano 4K EMCU Flash suite), OpenSTA VCD power (`51.76 pJ/MAC`, `52.85x` vs P0 / `7.50x` vs P1), full **Caravel `user_project_wrapper`** (`2,920 x 3,520 um`, `0` DRC/LVS, `9/9` PVT `40 MHz`) & **Tiny Tapeout `6x2`** (`1,007.4 x 225.76 um`, `0` DRC/LVS, `9/9` PVT `40 MHz`) sign-off
- [ ] **Phase 3:** `npu_p3_systolic` (`N x N` output-stationary systolic array + `2x` OpenRAM)
- [ ] **Phase 4:** Caravel Hybrid Secure Edge-AI (`npu_p3_systolic` + `ASCON-128` crypto from `HeteroRV-4K`)
