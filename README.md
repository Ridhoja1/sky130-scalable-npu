# SKY130A Scalable INT8 NPU (`sky130-scalable-npu`)

[![Phase 2 Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/Ridhoja1/sky130-scalable-npu/blob/main/notebooks/NPU_P2_SIMD4_OPENRAM_SKY130A_Colab.ipynb)
[![Phase 1 Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/Ridhoja1/sky130-scalable-npu/blob/main/notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb)

Host-agnostic, parameterized **INT8 Neural Processing Unit (`npu_core`)** built on **SkyWater `SKY130A` (130 nm)** with deterministic **Local WSL2 and Google Colab** parity, `met4` signal routing, Caravel-ready `vccd1`/`vssd1` power rails, OpenRAM `1KB 1RW1R` integration, Tiny Tapeout compact target support, and standalone **Sipeed Tang Nano 4K FPGA** execution.

---

## Architecture Overview (Approach A: Modular IP + Swappable Wrappers)

- **Bus Standard:** 32-bit **Wishbone-Lite** slave (`rtl/common/wb_csr.v` for Phase 1; `rtl/common/wb_csr_p2.v` for Phase 2 covering `0x0000`-`0x403C`, banks `0..3`, single-cycle synchronous `wb_ack_o`, sticky W1C `DONE`/`SAT_FLAG`, `CYCLE_CNT`, `PHASE_ID=0x02`, `ARRAY_N=4`, and busy-write protection).
- **Memory Abstraction:** Dual-port `1RW1R` wrapper (`rtl/common/npu_sram_wrap.v`) supporting `DFF`, inferred Gowin `DPB`/`DPX9B` BSRAM, and hardened OpenRAM `sky130_sram_1kbyte_1rw1r_32x256_8` (`u_sram.gen_openram.u_openram`, 0-stall simultaneous Activation + Weight fetch).
- **Compute & Post-Processing (Phase 2):** 4-lane unified `9x9` signed/unsigned SIMD MAC (`4.0 MAC/cycle` peak) with `S_PIPE` falling-edge SRAM decoupling (`act_pipe_q`/`wt_pipe_q`), paired with dual-mode `rtl/common/npu_ppu.v`:
  - `PPU_MODE=0` (Lite, 2-cycle): `Bias32 + ReLU -> RNE_Shift + ZP -> sat_int8` (compact FPGA and Tiny Tapeout target).
  - `PPU_MODE=1` (TFLite/PyTorch, 4-cycle `S1a+S1b+S2+S3`): per-channel `Bias32 + ReLU -> 32x16 M0_u16 -> 49-bit RNE_Shift + ZP -> sat_int8`.
- **Precision:** Unified signed `INT8` (`[-128, +127]`) and unsigned `UINT8` (`UNSIGNED_MODE=1` for Phase 0 `yekvo8` parity) into a **32-bit saturating accumulator** (`INT32_MIN/MAX`, `SAT_FLAG`).

---

## Phase 0 vs Phase 1 vs Phase 2: Verified Sign-Off Comparison

| Metric | Phase 0: `yekvo8` (8-bit 8051 Loop) | Phase 1: `npu_p1_mac32` (Scalar MAC32) | Phase 2: `npu_p2_simd4_ppu` (4-Lane SIMD + OpenRAM + PPU) |
| :--- | :---: | :---: | :---: |
| **PDK & Flow** | `sky130A`, LibreLane `3.0.16` | `sky130A`, LibreLane `3.0.16` | `sky130A`, LibreLane `3.0.16` (`PRIMARY_GDSII_STREAMOUT_TOOL=klayout`) |
| **Metal & PDN Stack** | `RT_MAX_LAYER=met4`, `PDN_MULTILAYER=false` | `RT_MAX_LAYER=met4`, `PDN_MULTILAYER=false` | `RT_MAX_LAYER=met4` (0 signals on `met5`), `PDN_MULTILAYER=true` (`met4/met5` PDN straps only) |
| **4-Workload Precision** | Mod-256 (`56, 86, 0, 129`) | Exact 32-bit (`56, 1110, 0, 65153`) | Exact 32-bit (`56, 1110, 0, 65153`) + 16-neuron FC INT8 |
| **Peak MAC Rate / 512-Elem Latency** | 8-bit loop (`256` cyc for 4 small workloads) | `1.0 MAC/cyc` (`17` cyc 4-w; `~516` cyc 2-tile 512-elem eq.) | **`4.0 MAC/cyc`** (`134` cyc M0 / `136` cyc M1 single-pass 512-elem; 4-w: `28`/`36` cyc w/ PPU) |
| **RTL Verification** | `72/72` PASS | `110/110` PASS + Unit TBs + FPGA Smoke | **`128/128` PASS** (DFF M0, DFF M1, real OpenRAM `.v` M1) + 3 Unit TBs + FPGA Smoke |
| **On-Chip RAM** | `128 B` (`1,024` DFF) | `512 B` (`4,096` DFF) | **`1,024 B`** (`1x sky130_sram_1kbyte_1rw1r_32x256_8`, `479.78 x 397.5 um`) |
| **Die Dimensions** | `389.01 x 399.73 um` (`0.1555 mm^2`) | `683.32 x 694.04 um` (`0.47425 mm^2`) | `760.0 x 720.0 um` (`0.5472 mm^2`; macro `190,713 um^2` + stdcell `176,163 um^2`) |
| **Active Stdcells / Util** | `9,207` (`62.49%`) | `27,319` (`60.54%`) | **`18,751`** (**`-31.4%`** vs P1, `56.81%` stdcell util, `73.26%` total) |
| **Wirelength / Vias** | N/R | `873,480 um` / `163,476` vias | **`645,589 um` (`-26.1%`)** / **`116,439` vias (`-28.8%`)** |
| **Timing (`25 ns` / 40 MHz)** | Nom `+13.28 ns` (`85.3 MHz`) / SS `+1.77 ns` (`43.0 MHz`) | Nom `+14.28 ns` (`93.3 MHz`) / SS `+2.74 ns` (`44.9 MHz`) | **9/9 PVT PASS**: Nom `+4.44 ns` (`48.6 MHz` IO-bound; r2r `+10.31 ns` / `68.1 MHz`), SS `+1.33 ns` (`42.3 MHz`), Hold `+0.109 ns` |
| **Vectorless Power & IR** | `4.75 mW` / `0.271 mV` | `15.2917 mW` / `0.401 mV` | **`9.2150 mW` (`-39.7%` vs P1)** / `0.599 mV` (`0.03%` VDD) |
| **DRC / LVS / Antenna / XOR** | `0 / 0 / 0` / N/A | `0 / 0 / 0` / `0` | **`0 / 0 / 0 / 0`** (0 PDN violations, zero design waivers) |
| **Tang Nano 4K FPGA (No Flash)** | N/A | `561 / 4,608` LUT4 (`12%`), Gowin BSRAM, `65.02 MHz` | Standalone: **`2,820 / 4,608` LUT4 (`61%`)**, `4/10` BSRAM, **`40.87 MHz`**; Hard ARM `EMCU` SoC: **`2,796` LUT4 (`60%`)**, `8/10` BSRAM, `4/32` MULT9X9, **`53.16 MHz`** (bare-metal 2-layer `64->16->8` MLP firmware) |

### Phase 2 OpenRAM Sign-Off Notes
- **PDN & Signal Metal Layers:** Inside `sky130_sram_1kbyte_1rw1r_32x256_8.lef`, `vssd1` forms a sealed outer ring around `vccd1` with `OBS met1..met4`. Setting `PDN_MULTILAYER=true` (`PDN_VERTICAL_LAYER="met4"`, `PDN_HORIZONTAL_LAYER="met5"`) lets `via4` drop power straps natively onto the macro's inner `vccd1` ring while `RT_MAX_LAYER="met4"` keeps zero signal routes on `met5`.
- **DRC & Streamout Integrity:** `PRIMARY_GDSII_STREAMOUT_TOOL="klayout"` emits a single top cell (`npu_p2_simd4_ppu`), avoiding multi-top subcell leaks. `MAGIC_DRC_USE_GDS=true` with `MAGIC_DRC_MAGLEFS` checks full stdcells, routing, vias, PDN, and macro boundary (`0` errors) while abstracting foundry OpenRAM bitcells, verified without waiver by full-GDS `KLayout sky130A_mr.drc` (`sram_exclude=false`) reporting `0` errors.
- **Post-GRT Timing Closure:** `RUN_POST_GRT_DESIGN_REPAIR=false` (avoids an OpenROAD `RSZ-0090` trip on the SRAM `.lib` LUT `index_1`) with `RUN_POST_GRT_RESIZER_TIMING=true` closes all 9/9 PVT corners at `40 MHz`.

---

## Silicon Layout & RTL Schematics

### Phase 2 (`npu_p2_simd4_ppu`, OpenRAM `1KB 1RW1R` + 4-Lane SIMD + TFLite PPU)
| SKY130A Layout (`2400x2400`, `760.0 x 720.0 um`) | Synthesized RTL Schematic (`npu_p2_simd4_ppu`) |
| :---: | :---: |
| ![npu_p2_simd4_ppu SKY130A Layout](results/p2_simd4/npu_p2_simd4_ppu_gds_hd.png) | ![npu_p2_simd4_ppu RTL Schematic](results/p2_simd4/rtl_p2_simd4.png) |

### Phase 1 (`npu_p1_mac32`, `512 B` DFF Baseline)
| SKY130A `met4` Layout (`2400x2400`, `683.32 x 694.04 um`) | Synthesized RTL Schematic (`npu_p1_mac32`) |
| :---: | :---: |
| ![npu_p1_mac32 SKY130A Layout](results/p1_mac32/npu_p1_mac32_gds_hd.png) | ![npu_p1_mac32 RTL Schematic](results/p1_mac32/rtl_p1_mac32.png) |

---

## Interactive 3D Silicon Viewer (Tiny Tapeout WebGL)

The `3D GDS Viewer` GitHub Actions workflow packages both `results/p1_mac32/npu_p1_mac32.oas` and `results/p2_simd4/npu_p2_simd4_ppu.oas`, both `2400x2400` HD renders, and a dual-phase selector `index.html` into `sky130_npu_dual_phase_3d_viewer_bundle` (deployed to GitHub Pages when Pages Source is set to `GitHub Actions`):

- **Phase 2 (`npu_p2_simd4_ppu`, OpenRAM):** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p2_simd4_ppu.oas) | [GDS Explorer](https://gds-explorer.tinytapeout.com/viewer?file=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p2_simd4_ppu.oas&pdk=sky130A)
- **Phase 1 (`npu_p1_mac32`, DFF):** [3D WebGL Viewer](https://gds-viewer.tinytapeout.com/?pdk=sky130A&model=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p1_mac32.oas) | [GDS Explorer](https://gds-explorer.tinytapeout.com/viewer?file=https%3A%2F%2Fridhoja1.github.io%2Fsky130-scalable-npu%2Fnpu_p1_mac32.oas&pdk=sky130A)
- **Local / Offline Inspection:** Open [gds-viewer.tinytapeout.com](https://gds-viewer.tinytapeout.com/), select `sky130A`, and load either `.oas` file from `results/`.

---

## Dual-Environment Reproducibility (Local WSL2 == Google Colab)

Both environments run the shared CLI driver (`scripts/run_phase.py`) with `LibreLane 3.0.16` and `sky130A`:

```bash
# Phase 2 simulation + RTL schematic + full SKY130A OpenRAM sign-off
python3 scripts/run_phase.py --phase p2 --mode all

# Phase 1 regression
python3 scripts/run_phase.py --phase p1 --mode all
```

- **Phase 2 Colab Notebook (Hardware-Agnostic ASIC):** `notebooks/NPU_P2_SIMD4_OPENRAM_SKY130A_Colab.ipynb` (synced to Google Drive `Colab Notebooks/`). Auto-discovers `00_ENGINE/cache/public_candidate_v1/` archives, extracts once to `/content/pdk/`, symlinks `/nix`, runs via `devshell`, live-streams LibreLane stdout (`stream=True`), and includes 3-phase PPA charts and 16-neuron FC layer verification plots.
- **Phase 1 Colab Notebook:** `notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb`.
- **Evidence Audit:** Every run emits `results/<phase>/evidence_manifest.json` with RTL SHA-256, Liberty SHA-256, OpenRAM Liberty SHA-256 (Phase 2), timing slacks, power, IR drop, and DRC/LVS/XOR counters.

---

## Roadmap
- [x] **Phase 0:** `yekvo8` 8-bit 8051 dot-product baseline (`0.1555 mm^2`)
- [x] **Phase 1:** `npu_p1_mac32` Wishbone-Lite + `1RW1R` wrapper + `met4` SKY130A GDSII + Tang Nano 4K smoke + Colab parity
- [x] **Phase 2:** `npu_p2_simd4_ppu` (4-lane SIMD + Dual-Mode PPU Lite/TFLite + `1x` OpenRAM `sky130_sram_1kbyte_1rw1r_32x256_8` + 9/9 PVT `40 MHz` + 0 DRC/LVS/XOR + Tang Nano 4K `40.87 MHz` standalone / `53.16 MHz` Hard ARM `EMCU` SoC + hardware-agnostic Colab notebook)
- [ ] **Phase 3:** `npu_p3_systolic` (`N x N` output-stationary systolic array + `2x` OpenRAM)
- [ ] **Phase 4:** Full GDSII sign-off in Caravel `user_project_wrapper` and Tiny Tapeout `tt_um_*`, post-layout VCD power (`pJ/MAC`, `GOP/s/mm^2`), and live Tang Nano 4K hardware demo
