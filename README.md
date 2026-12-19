# SKY130A Scalable INT8 NPU (`sky130-scalable-npu`)

[![Open In Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/Ridhoja1/sky130-scalable-npu/blob/main/notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb)

Host-agnostic, parameterized **INT8 Neural Processing Unit (`npu_core`)** built on **SkyWater `SKY130A` (130 nm)** with deterministic **Local WSL2 ↔ Google Colab** parity, **Caravel-droppable `met4`** hard macros (`vccd1`/`vssd1`), **Tiny Tapeout** compact target support, and standalone **Sipeed Tang Nano 4K FPGA** execution.

---

## Architecture Overview (Approach A — Modular IP + Swappable Wrappers)

- **Bus Standard:** 32-bit **Wishbone-Lite** slave (`rtl/common/wb_csr.v`) — single-cycle synchronous `wb_ack_o`, sticky W1C `DONE`/`SAT_FLAG`, `CYCLE_CNT`, and busy-write protection.
- **Memory Abstraction:** Dual-port `1RW1R` wrapper (`rtl/common/npu_sram_wrap.v`) port-compatible with `sky130_sram_1kbyte_1rw1r_32x256_8` (0-stall simultaneous Activation + Weight fetch; automatically infers Gowin `DPB` BSRAM on Tang Nano 4K).
- **Precision:** Unified signed `INT8` (`[-128, +127]`) and unsigned `UINT8` (`UNSIGNED_MODE=1` for exact Phase 0 `yekvo8` parity) into a **32-bit saturating accumulator** (`INT32_MIN/MAX`, `SAT_FLAG`).

---

## Phase 0 (`yekvo8`) vs Phase 1 (`npu_p1_mac32`) — Verified Sign-Off Comparison

| Metric | Phase 0: `yekvo8` (8-bit 8051 Loop) | Phase 1: `npu_p1_mac32` (32-bit MAC Core) | Delta / Architectural Insight |
| :--- | :---: | :---: | :--- |
| **PDK & Flow** | `sky130A`, LibreLane `3.0.16` | `sky130A`, LibreLane `3.0.16` (`met4` Caravel-ready) | Identical sign-off stack (`vccd1`/`vssd1`) |
| **4-Workload Precision** | Mod-256 (`56, 86, 0, 129`) | **Exact 32-bit (`56, 1110, 0, 65153`)** | Eliminates modulo-256 overflow |
| **4-Workload Cycles** | `256` cycles | **`17` cycles** | **`15.1×` speedup** (`1.0 MAC/cycle`) |
| **RTL Verification** | `72/72` PASS | **`110/110` PASS** + Unit TBs + FPGA Smoke | Covers signed extremes, `K=0/300`, busy guard, `INT32` sat |
| **Internal RAM** | `128 B` (`1,024` DFF) | `512 B` (`4,096` DFF, `256 B` Act + `256 B` Wt) | 4× capacity; motivates Phase 2 OpenRAM (`1 KB` in `~0.23 mm²`) |
| **Die Dimensions** | `389.01 × 399.73 µm` (`0.1555 mm²`) | `683.32 × 694.04 µm` (`0.47425 mm²`) | `RT_MAX_LAYER=met4`, `FP_PDN_MULTILAYER=false` |
| **Active Stdcells / Util** | `9,207` (`62.49%`) | `27,319` (`60.54%`) | `873,480 µm` wirelength, `163,476` vias |
| **Timing (`25 ns` / 40 MHz)** | Nom `+13.28 ns` (`85.3 MHz`) / SS `+1.77 ns` (`43.0 MHz`) | **Nom `+14.28 ns` (`93.3 MHz`) / SS `+2.74 ns` (`44.9 MHz`)** | **9/9 PVT corners PASS**, worst hold `+0.107 ns` |
| **Vectorless Power & IR** | `4.75 mW` / `0.271 mV` | `15.29 mW` / `0.401 mV` (`0.022%` VDD) | 0 power grid violations |
| **DRC / LVS / Antenna** | `0 / 0 / 0` | **`0 / 0 / 0`** (Magic, KLayout, Route, Netgen) | **100% Tapeout Clean** |
| **Tang Nano 4K FPGA** | N/A | **`561 / 4,608` LUT4 (`12%`)**, Gowin BSRAM, **`65.02 MHz`** | Standalone self-test (`27 MHz`, no USB-TTL required) |

---

## Silicon Layout & RTL Schematic (Phase 1)

| SKY130A `met4` GDSII Layout (`2400×2400`) | Synthesized RTL Schematic (`npu_p1_mac32`) |
| :---: | :---: |
| ![npu_p1_mac32 SKY130A Layout](results/p1_mac32/npu_p1_mac32_gds_hd.png) | ![npu_p1_mac32 RTL Schematic](results/p1_mac32/rtl_p1_mac32.png) |

---

## Interactive 3D Silicon Viewer (SKY130A WebGL)

- **GitHub Actions (`3D GDS Viewer` workflow):** Packages `results/p1_mac32/npu_p1_mac32.oas` (KLayout `0.30.7`) into `npu_p1_mac32_3d_viewer_bundle` and deploys GitHub Pages once Pages (`Settings -> Pages -> Source: GitHub Actions`) is enabled:
  - **Open 3D Viewer:** [gds-viewer.tinytapeout.com (SKY130A)](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p1_mac32.oas)
  - **Open in Tiny Tapeout Explorer:** [gds-explorer.tinytapeout.com (SKY130A)](https://gds-explorer.tinytapeout.com/viewer?file=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p1_mac32.oas&pdk=sky130A)
- **Local / Private Inspection:** Open [gds-viewer.tinytapeout.com](https://gds-viewer.tinytapeout.com/), select `sky130A`, and load `results/p1_mac32/npu_p1_mac32.oas`.

---

## Dual-Environment Reproducibility (Local WSL2 == Google Colab)

Both environments run the exact same CLI driver (`scripts/run_phase.py`) and `LibreLane 3.0.16` + `sky130A` engine:

```bash
# Run simulation + RTL schematic + full SKY130A met4 GDSII sign-off
python3 scripts/run_phase.py --phase p1 --mode all
```

- **Google Colab Notebook:** Open `notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb` (synced to Google Drive `Colab Notebooks/`). Cell 0 mounts `YEKVO_STUDENT_8051_V1/00_ENGINE`, applies the `devshell` auto-extract shim, and invokes `scripts/run_phase.py`.
- **Evidence Audit:** Every run emits `results/p1_mac32/evidence_manifest.json` with RTL SHA-256, Liberty SHA-256, timing slacks, and DRC/LVS counters.

---

## Roadmap
- [x] **Phase 0:** `yekvo8` 8-bit 8051 dot-product baseline (`0.1555 mm²`)
- [x] **Phase 1:** `npu_p1_mac32` Wishbone-Lite + `1RW1R` wrapper + `met4` SKY130A GDSII + Tang Nano 4K smoke + Colab parity
- [ ] **Phase 2:** `npu_p2_simd4_ppu` (4-lane SIMD + Dual-Mode PPU Lite/TFLite + `1×` OpenRAM `sky130_sram_1kbyte_1rw1r_32x256_8`)
- [ ] **Phase 3:** `npu_p3_systolic` (`N×N` output-stationary systolic array + `2×` OpenRAM)
- [ ] **Phase 4:** Full GDSII sign-off in Caravel `user_project_wrapper` & Tiny Tapeout `tt_um_*`, post-layout VCD power (`pJ/MAC`, `GOP/s/mm²`), and live Tang Nano 4K hardware demo
