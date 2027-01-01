# Design Document: Scalable Host-Agnostic INT8 NPU on SKY130A (Approach A)

- **Date:** 2026-12-19
- **Status:** Approved by User (2026-12-19)
- **Baseline Reference (Phase 0):** `yekvo8` (`Ridhoja1/yekvo8051-8isa-sky130a_RidhoJati`, SKY130A, `0.1555 mm²`, `4.75 mW`, 0 DRC/LVS, 9-corner STA PASS)

---

## 1. Intent & Why

Build a modular, parameterized **INT8 Neural Processing Unit (`npu_core`)** targeting SkyWater `SKY130A` (130 nm) that achieves three objectives without architecture rewrites:
1. **Full Physical ASIC Tapeout Readiness:** Hardened, sign-off clean GDSII/OASIS macros (`LibreLane 3.0.16`, 0 DRC/LVS/STA violations) progressing through **full GDSII sign-off** inside both **Caravel OpenMPW (`user_project_wrapper`)** and **Tiny Tapeout multi-tile (`tt_um_*`)** in Phase 4.
2. **Real FPGA Hardware Execution:** Runnable on **Sipeed Tang Nano 4K (`GW1NSR-LV4CQN48PC6/I5`)** standalone (preloaded Gowin BSRAM + onboard button/LED, zero external USB-TTL required; optional UART compile-time hook).
3. **Publication-Ready PPA Evidence:** Reproducible Area/Timing/Power (`GOP/s/mm²`, `pJ/MAC`) scaling across Phase 0–3 using post-layout OpenRCX parasitics, OpenSTA VCD power, and verifiable public physical ML datasets.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- **Host-Agnostic Core:** Decouple `npu_core` from 8051 via a 32-bit **Wishbone-Lite / MMIO** slave bus so one RTL core targets Standalone Macro, Caravel RISC-V, Tiny Tapeout SPI bridge, and Tang Nano 4K FPGA.
- **Parameterized Scalability:** Compile-time parameters `N` (array/lane size), `DATA_W=8`, `ACC_W=32`, `MEM_DEPTH`, `MEM_TYPE` (`DFF | OPENRAM | FPGA_BSRAM`), and `PPU_MODE` (`0=Lite Power-of-2 | 1=Full TFLite/PyTorch`).
- **Caravel-Droppable Hard Macros from Phase 1:** Harden Phases 1–3 with `RT_MAX_LAYER = met4` and `USE_POWER_PINS` (`vccd1`/`vssd1`) so zero re-hardening is needed when integrating into `user_project_wrapper`.
- **100% Local-to-Colab Parity:** Single GitHub repo (`Single Source of Truth`) with shared driver scripts and identical `LibreLane 3.0.16` + `sky130A` binaries across WSL2 and Google Colab (`.ipynb`).
- **Standardized Interface Hygiene:** Strict normalization across `Wishbone-Lite`, `APB2`, SPI Mode 0, and `sky130A` `met4` (`vccd1`/`vssd1`) without vendor-specific harness lock-in.

### Non-Goals (Current Scope)
- Floating-point (`FP16`/`BF16`/`FP32`) or on-chip training/backpropagation hardware.
- Modifying the completed Phase 0 repository (`Ridhoja1/yekvo8051-8isa-sky130a_RidhoJati`).

### Anti-Goals
- Tying NPU datapath/memory addressing to 8051 8-bit or 128-byte limits.
- Divergent Colab notebooks that only display static charts instead of running the actual RTL-to-GDSII pipeline.
- Claiming tapeout cleanliness with any Magic/KLayout DRC, Netgen LVS, or 9-corner STA violation.
- Running `git commit`, `git push`, `gh repo create`, or FPGA flashing without explicit user approval.

---

## 3. Verified Environment Constraints

| Dimension | Verified Local / Cloud Spec |
| :--- | :--- |
| **PDK & Cell Lib** | `sky130A`, `sky130_fd_sc_hd` |
| **Verified OpenRAM Macros in PDK** | Already present in both WSL2 & Colab Drive `00_ENGINE`: `sky130_sram_1kbyte_1rw1r_32x256_8` (`1RW1R`, 256×32b), `sky130_sram_1kbyte_1rw1r_8x1024_8`, `sky130_sram_2kbyte_1rw1r_32x512_8` |
| **ASIC Sign-off Engine** | `LibreLane 3.0.16` (Yosys 0.62, OpenROAD, OpenSTA, Magic, KLayout 0.30.7, Netgen, Icarus Verilog) |
| **Local WSL2 Runtime** | `~/yekvo_runtime/extracted/squashfs-root/AppRun` + `~/yekvo_runtime/pdk/sky130A` |
| **Colab Runtime** | Reuses `G:\My Drive\YEKVO_STUDENT_8051_V1\00_ENGINE\` via proven `devshell` auto-extract shim (no `unshare` error) |
| **Target Clocks** | ASIC: `25.0 ns` (`40 MHz`) nominal across P0–P4. Tang Nano 4K FPGA: `27 MHz` onboard crystal (`37.04 ns`) |
| **FPGA Hardware** | Sipeed Tang Nano 4K (`GW1NSR-LV4CQN48PC6/I5`, ~4,608 LUT4, 10× 18Kb BSRAM), OSS CAD Suite (`C:\oss-cad-suite`), **no external USB-TTL required**, SRAM-first testing |
| **Phase 0 Reference Files** | Read-only access to `Result Ridho (8051)/04_asic_gdsii_librelane/{yekvo8.nl.v, yekvo8.pnl.v, yekvo8.def, yekvo8__nom_tt_025C_1v80.sdf, final_metrics.json}` |

---

## 4. Approaches Considered

| Option | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **A: Host-Agnostic Modular NPU IP + Multi-Target Wrappers** | Parameterized `npu_core` behind 32-bit Wishbone-Lite MMIO + `npu_sram_wrap` + dual-mode `PPU_MODE=0/1`. Swappable wrappers for Caravel, Tiny Tapeout, and Tang Nano 4K. | Requires upfront CSR & memory wrapper discipline in P1; zero core rewrite across all 3 targets. | **CHOSEN** |
| **B: Tiny Tapeout-First 24-Pin Compact NPU** | Lock top-level to `tt_um_*` 24-pin SPI interface from P1. | Cheapest TT entry, but 24-pin & tile cap block OpenRAM and `4×4` systolic scaling; requires full rewrite for Caravel. | Rejected |
| **C: 8051-Coupled ISA Extension** | Add MAC/SIMD opcodes inside `yekvo8`. | Fast P1 delta, but permanently trapped in 8-bit 8051 ISA & 128 B RAM. | Rejected |

---

## 5. System Architecture (Approach A)

### 5.1 Layered Block Diagram
```text
+-----------------------------------------------------------------------------+
|  Target Wrappers (Full Sign-Off / Hardware in Phase 4, Zero Core Edits)     |
|  1. Standalone Macro (LibreLane SKY130A, met4, FP_SIZING=relative)          |
|  2. Caravel OpenMPW (user_project_wrapper 2.92x3.52mm, direct 32b Wishbone) |
|  3. Tiny Tapeout (tt_um_* multi-tile 6x2, SPI-to-WB, SRAM_ADDR_W=4, PPU=0)  |
|  4. Tang Nano 4K FPGA (Standalone BSRAM+Button/LED, N=2, PPU_MODE=0, 27MHz) |
+--------------------------------------+--------------------------------------+
                                       | 32-bit Wishbone-Lite (MMIO)
                                       v
+-----------------------------------------------------------------------------+
|  npu_core #(N, DATA_W=8, ACC_W=32, MEM_DEPTH, MEM_TYPE, PPU_MODE)           |
|  +------------------+   +--------------------+   +-----------------------+  |
|  | Wishbone-Lite    |-->| Compute Engine     |-->| Dual-Mode PPU (P2+)   |  |
|  | CSR / FSM /      |   | P1: 1x1 MAC32      |   | MODE 0 (Lite):        |  |
|  | CYCLE_CNT        |   | P2: 4-Lane SIMD    |   |   Bias32+ReLU+Shift   |  |
|  +------------------+   | P3: NxN Systolic   |   | MODE 1 (TFLite Full): |  |
|           |             +---------+----------+   |   Per-Ch Bias32 +     |  |
|           v                       v              |   32x16 M0 + Shift+ZP |  |
|  +-------------------------------------------+   +-----------+-----------+  |
|  | npu_sram_wrap (1RW1R Dual-Port Memory)                    |              |
|  | - P2 ASIC: 1x sky130_sram_1kbyte_1rw1r_32x256_8 (Act+Wt 0-stall)         |
|  | - P3 ASIC: 2x sky130_sram_1kbyte_1rw1r_32x256_8 (Act/Wt + Out/Bias)      |
|  | - TT / P1: DFF regfile  |  FPGA: Gowin inferred DPB BSRAM                |
|  +--------------------------------------------------------------------------+
+-----------------------------------------------------------------------------+
```

### 5.2 Execution Model & Memory Packing
- **Host-Managed Single-Tile Execution:** One `START` pulse computes **one hardware tile** (`1×K` dot-product in P1/P2; `<= N×N` output tile over depth `K` in P3). Outer matrix tiling and multi-layer buffer chaining (`Out -> Act`) are orchestrated by the host/driver.
- **Canonical 32-Bit Word Packing:** Activations and weights are packed **4× INT8 per 32-bit word** (little-endian: byte 0 in `[7:0]`, byte 3 in `[31:24]`). Tail bytes when `K` is not a multiple of 4 are zero-padded by the host/compiler.
- **OpenRAM Banking (`1RW1R`):**
  - **Phase 2:** `1×` `sky130_sram_1kbyte_1rw1r_32x256_8` (words `0..127` Act on Port 0, `128..255` Wt on Port 1 — 0-stall simultaneous reads).
  - **Phase 3:** `2×` `sky130_sram_1kbyte_1rw1r_32x256_8` (Bank A Act+Wt, Bank B Per-Ch Bias + Output).

### 5.3 Wishbone-Lite 32-Bit CSR & Memory Map
- **Signals:** `clk`, `rst_n`, `wb_cyc_i`, `wb_stb_i`, `wb_we_i`, `wb_sel_i[3:0]`, `wb_adr_i[15:0]`, `wb_dat_i[31:0]`, `wb_dat_o[31:0]`, `wb_ack_o`, `irq_o`. Single-cycle synchronous `wb_ack_o`.
- **Registers:**
  - `0x0000` `CTRL` (R/W): `[0] START` (self-clearing), `[1] CLEAR_ACC`, `[2] SOFT_RST`, `[3] IRQ_EN`, `[4] UNSIGNED_MODE`.
  - `0x0004` `STATUS` (RO/W1C): `[0] BUSY`, `[1] DONE` (sticky, W1C), `[2] SAT_FLAG`, `[3] PPU_MODE_CAP`, `[23:16] ARRAY_N`, `[31:24] PHASE_ID`.
  - `0x0008` `CFG_DIM` (R/W): `[15:0] K_LEN` (`K_BYTES` in P1; `K_WORDS` in P2–P3), `[23:16] TILE_M` (`1..N`), `[31:24] TILE_N` (`1..N`).
  - `0x000C` `CFG_PPU` (R/W, P2+): `[0] RELU_EN`, `[1] QUANT_EN`, `[7:2] SHIFT_AMT` (`0..31`), `[15:8] ZERO_POINT` (signed INT8), `[16] PER_CH_BIAS_EN` (`PPU_MODE=1`).
  - `0x0010` `ACC_OUT` (RO): 32-bit signed scalar accumulator readout.
  - `0x0014` `BIAS_VAL` (R/W, P2+): 32-bit signed scalar bias.
  - `0x0018` `QUANT_MULT_M0` (R/W, `PPU_MODE=1`): 16-bit unsigned fixed-point multiplier `M0`.
  - `0x001C` `CYCLE_CNT` (RO): 32-bit cycle counter (`START` → `DONE`).
  - `0x1000–0x1FFF`: Activation Buffer window (4×INT8 / word).
  - `0x2000–0x2FFF`: Weight Buffer window (4×INT8 / word).
  - `0x3000–0x3FFF`: Output Buffer window (INT32 or INT8).
  - `0x4000–0x40FF`: Per-Channel Bias Table (`PPU_MODE=1`, up to 64× INT32).

### 5.4 Dual-Mode PPU Specification
- **Rounding Rule:** Round-to-nearest-even (**RNE**) with signed saturation to `[-128, +127]`.
- **`PPU_MODE = 0` (Lite — FPGA & Tiny Tapeout):** 2-cycle registered pipeline (`acc32 + BIAS_VAL -> ReLU -> RNE_Shift(SHIFT_AMT)` | `+ ZERO_POINT -> sat_int8`).
- **`PPU_MODE = 1` (Full TFLite/PyTorch — Standalone & Caravel):** 4-cycle registered pipeline (`S1a` bias+ReLU | `S1b` `32x16` `M0_u16` | `S2` 49-bit `RNE_Shift` | `S3` `+ ZERO_POINT -> sat_int8`).

---

## 6. Phased Engineering Roadmap

| Phase | Target Module | Architecture & Config | Sign-Off / Verification Gate |
| :--- | :--- | :--- | :--- |
| **Phase 0 (Done)** | `yekvo8` | 8-bit 8051 loop, 128 B DFF RAM (`0.1555 mm²`) | 72/72 RTL PASS, 0 DRC/LVS, 9-corner STA PASS |
| **Phase 1** | `npu_p1_mac32` | `1×1` MAC (`INT8→INT32`), Wishbone-Lite CSR, `256 B` Act + `256 B` Wt DFF, `met4` | Python golden vs Icarus (4 YEKVO + 100 random signed), LibreLane 0 DRC/LVS/STA, Tang Nano 4K synth smoke |
| **Phase 2** | `npu_p2_simd4_ppu` | `4`-lane SIMD + Dual-Mode PPU + `1×` OpenRAM `1kbyte_1rw1r_32x256_8`, `met4` (`SRAM_ADDR_W`/`OUT_BUF_AW` parameterized) | Tri-Modality Real PyTorch QAT INT8 (`95.83%` UCI Digits, `98.16%` CWRU `12 kHz` Bearing, `93.50%` FSDD Spoken Audio; `300/300` RTL bit-exact on `OPENRAM` & `DFF`, `60`-sample `11,264 B` Tang Nano 4K EMCU Flash suite), OpenSTA VCD `51.76 pJ/MAC` (`52.85×` vs P0 / `7.50×` vs P1), Tang Nano 4K silicon bring-up (`41.57 MHz` / `52.11 MHz` EMCU), Caravel UPW (`10.28 mm²`) & Tiny Tapeout `6×2` (`0.227 mm²`) full GDSII `0` DRC/LVS, `9/9` PVT `40 MHz` |
| **Phase 3** | `npu_p3_systolic` | Parameterized `N×N` output-stationary systolic array (`N=4, PPU_MODE=1` + `2×` OpenRAM `met4`; `N=2, PPU_MODE=0` compact) | GEMM + TinyML MLP/Conv2D (im2col), LibreLane 0 DRC/LVS/STA |
| **Phase 4** | Caravel Hybrid Secure Edge-AI | Dual Caravel integration options: `U4A` (`npu_p3_systolic`) and `U4B` (`npu_p3_systolic` + `ASCON-128` from `HeteroRV-4K`) | 0 DRC/LVS/STA on Caravel GDSII; full PPA publication package |
