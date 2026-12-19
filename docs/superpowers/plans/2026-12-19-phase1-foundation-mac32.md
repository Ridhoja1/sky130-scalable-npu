# Scalable SKY130A NPU — Phase 1 (Foundation + `npu_p1_mac32` + Dual-Env Parity) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the reusable Wishbone-Lite CSR + portable `1RW1R` memory foundation and deliver a tapeout-clean `SKY130A` `met4` hard macro for Phase 1 (`npu_p1_mac32`), verified bit-exact against Phase 0 (`yekvo8`) and signed INT8 dot-products, with Tang Nano 4K synthesis smoke and 100% deterministic Local WSL2 ↔ Google Colab `.ipynb` parity.

**Architecture:** `npu_p1_mac32` sits behind a 32-bit Wishbone-Lite slave (`wb_csr.v`) connected to two 256-byte banks inside `npu_sram_wrap.v` (matching the exact `1RW1R` port shape of `sky130_sram_1kbyte_1rw1r_32x256_8` so Phase 2 swaps in OpenRAM with zero core changes). A single CLI driver (`scripts/run_phase.py`) executes simulation, synthesis, LibreLane `3.0.16` `met4` GDSII sign-off, KLayout `.oas` export, and `evidence_manifest.json` generation identically on local WSL2 and Google Colab.

**Tech Stack:** Verilog-2001 / SystemVerilog, Icarus Verilog (`iverilog`/`vvp`), Yosys 0.62, `netlistsvg` + `resvg-py`, LibreLane 3.0.16 (`OpenROAD`, `OpenSTA`, `Magic`, `KLayout 0.30.7`, `Netgen`), `sky130A` (`sky130_fd_sc_hd`), OSS CAD Suite (`synth_gowin` + `nextpnr-himbaechel` + `gowin_pack`), Python 3 (`numpy`, `nbclient`), GitHub Actions.

**Spec:** [2026-12-19-scalable-npu-sky130a-design.md](../specs/2026-12-19-scalable-npu-sky130a-design.md)

**Scope Decomposition Note:** The approved spec spans 4 engineering phases. This plan covers **Phase 1 (Foundation + `npu_p1_mac32` + Dual-Env Parity)** as a complete, independently tapeout-verified deliverable. Follow-up plans for **Phase 2 (`simd4 + PPU + OpenRAM`)**, **Phase 3 (`N×N systolic`)**, and **Phase 4 (`Caravel + Tiny Tapeout full GDSII + VCD Power + Tang Nano 4K hardware`)** will be authored sequentially after Phase 1 sign-off and any Tutor Intake files are normalized.

## Global Constraints
- **Project Root (Approach 1A):** `D:\Undip\Undip Materi Smt 7 + TA\VLSI\sky130-scalable-npu\` (never run `git init` in parent folders).
- **ASIC PDK & Engine:** `sky130A` (`sky130_fd_sc_hd`), `LibreLane 3.0.16` at WSL2 `/home/ridhojati/yekvo_runtime/` == Colab `/content/drive/MyDrive/YEKVO_STUDENT_8051_V1/00_ENGINE/` (`devshell` auto-extract shim required on Colab).
- **Caravel-Droppable Macro Rules:** `RT_MAX_LAYER = "met4"`, `USE_POWER_PINS` (`vccd1`/`vssd1`), `CLOCK_PERIOD = 25.0` ns (`40 MHz`), `FP_SIZING = "relative"`.
- **Sign-Off Gate:** `0` Magic DRC, `0` KLayout DRC, `0` Route DRC, `0` Netgen LVS, `0` Antenna, `0` setup/hold violations across all 9 PVT corners.
- **Windows Tool Path:** Always prepend BOTH `C:\oss-cad-suite\oss-cad-suite\bin` and `C:\oss-cad-suite\oss-cad-suite\lib` to `PATH` before invoking `iverilog`/`vvp`/`yosys`/`nextpnr-himbaechel`.
- **FPGA Hardware Rule:** Tang Nano 4K (`GW1NSR-LV4CQN48PC6/I5`, `27 MHz`) standalone without external USB-TTL; NEVER flash hardware without explicit user confirmation.
- **Git Safety Rule:** NEVER run `git commit`, `git push`, `git config`, or `gh repo create` without explicit user confirmation (commit steps below are approval-gated checkpoints).

## Review Focus
1. **Zero/Over-range `K_LEN` (`K_LEN == 0` or `K_LEN > 256`):** Must complete cleanly in 1–2 cycles (`ACC_OUT` unchanged if `CLEAR_ACC=0`, `0` if `CLEAR_ACC=1`) or clamp to `256` without ever hanging `BUSY=1` — pinned in **Task 3**.
2. **Signed Extreme & Accumulator Saturation Boundary (`-128 × -128 × 256`, `UNSIGNED_MODE=1` `255 × 255 × 256`, and `INT32_MAX`/`INT32_MIN` saturation with `STATUS[2] SAT_FLAG`):** Must produce bit-exact signed/unsigned results and set sticky `SAT_FLAG` on signed 32-bit overflow — pinned in **Task 3**.
3. **Wishbone Write-While-Busy Guard:** Host writes to Activation/Weight RAM or duplicate `START` while `STATUS[0] BUSY == 1` must return clean single-cycle `wb_ack_o` without corrupting in-flight accumulation or deadlocking the bus — pinned in **Task 2 & Task 3**.
4. **Back-to-Back Multi-Tile Accumulation (`CLEAR_ACC=1` vs `CLEAR_ACC=0` without `SOFT_RST`):** `CLEAR_ACC=1` resets accumulator before cycle 0; `CLEAR_ACC=0` preserves prior `ACC_OUT` for host-managed outer K-tiling — pinned in **Task 3**.
5. **Dual-Env Runtime Discovery & Failure Diagnostics:** `scripts/run_phase.py` must cleanly detect WSL2 vs Colab `00_ENGINE`, fail loudly with an explicit message if `sky130A` Liberty or `devshell` is missing, and emit identical `evidence_manifest.json` keys — pinned in **Task 4 & Task 6**.

---

## File Structure Map

| File | Responsibility |
| :--- | :--- |
| `rtl/common/npu_sram_wrap.v` | Parameterized `1RW1R` dual-port memory (`MEM_TYPE`: `"DFF"` or `"FPGA_BSRAM"`, `ADDR_W`, `DATA_W=32`) with byte write-mask (`p0_wmask[3:0]`), port-compatible with `sky130_sram_1kbyte_1rw1r_32x256_8`. |
| `rtl/common/wb_csr.v` | 32-bit Wishbone-Lite slave decoding CSRs (`0x0000`–`0x001C`) and memory windows (`0x1000` Act, `0x2000` Wt, `0x3000` Out), single-cycle `wb_ack_o`, sticky W1C `DONE`, `CYCLE_CNT`, and busy-write gating. |
| `rtl/p1_mac32/npu_p1_mac32.v` | Phase 1 top-level Caravel-droppable macro (`USE_POWER_PINS`): integrates `wb_csr`, `npu_sram_wrap` (Act `256 B` + Wt `256 B`), and `1×1` signed/unsigned `8×8 -> 32-bit` saturating MAC FSM. |
| `tb/tb_sram_wrap.v` | Unit testbench for `npu_sram_wrap` (byte-masked writes, simultaneous Port-0 + Port-1 reads, address boundaries). |
| `tb/tb_wb_csr.v` | Unit testbench for `wb_csr` (all CSR addresses, W1C `DONE`, `CYCLE_CNT`, busy-write protection, single-cycle `wb_ack_o`). |
| `tb/golden_p1.py` | Deterministic NumPy/Python golden reference generator emitting test vector hex files (`4` exact `yekvo8` unsigned workloads + `100` random signed INT8 vectors + all Review Focus edge cases). |
| `tb/tb_p1_mac32.v` | End-to-end Wishbone-Lite simulation testbench verifying `npu_p1_mac32` against `golden_p1.py` vectors and dumping `results/p1_mac32/sim_p1.vcd`. |
| `config/p1_mac32/config.json` & `constraints.sdc` | LibreLane 3.0.16 `sky130A` `met4` Caravel-droppable hardening config (`25.0 ns` clock, `vccd1`/`vssd1`). |
| `scripts/run_phase.py` | Shared WSL2 & Colab CLI driver (`--phase p1 --mode sim|rtl_svg|synth|gds|fpga|all`) writing `results/p1_mac32/evidence_manifest.json`. |
| `wrappers/fpga_tangnano4k/npu_p1_tangnano4k.v` & `tangnano4k.cst` | Standalone Tang Nano 4K wrapper (`27 MHz`, preloaded BSRAM/ROM vectors, onboard button start + LED pass/fail, zero USB-TTL). |
| `notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb` | Executable Colab notebook mirroring `scripts/run_phase.py` with Cell 0 Drive mount + `devshell` auto-extract shim. |
| `.github/workflows/ci_rtl.yml`, `gds_3d_viewer.yml`, `.gitignore`, `README.md`, `docs/tutor_intake/README.md` | CI regression, Tiny Tapeout 3D WebGL `.oas` viewer deployment, repo hygiene, and Tutor Intake Gate template. |

---

### Task 1: Portable `1RW1R` Memory Wrapper (`npu_sram_wrap.v`)

**Files:**
- Create: `rtl/common/npu_sram_wrap.v`
- Test: `tb/tb_sram_wrap.v`

**Interfaces:**
- Consumes: none.
- Produces:
  ```verilog
  module npu_sram_wrap #(
      parameter ADDR_W   = 7,        // 128 x 32-bit words = 512 B (Act+Wt)
      parameter DATA_W   = 32,
      parameter MEM_TYPE = "DFF"     // "DFF" | "FPGA_BSRAM" (P2 adds "OPENRAM")
  ) (
      input  wire                  clk,
      // Port 0: Read/Write (matches sky130_sram_1kbyte_1rw1r Port 0)
      input  wire                  p0_en,
      input  wire                  p0_we,
      input  wire [3:0]            p0_wmask,
      input  wire [ADDR_W-1:0]     p0_addr,
      input  wire [DATA_W-1:0]     p0_din,
      output reg  [DATA_W-1:0]     p0_dout,
      // Port 1: Read-Only (simultaneous 0-stall read)
      input  wire                  p1_en,
      input  wire [ADDR_W-1:0]     p1_addr,
      output reg  [DATA_W-1:0]     p1_dout
  );
  ```

- [ ] **Step 1: Write failing unit testbench `tb/tb_sram_wrap.v`**
  Test cases asserting exact outputs (`$fatal(1, ...)` on mismatch):
  1. Full 32-bit word write (`p0_wmask=4'b1111`) at addr `0` (`32'hA1B2_C3D4`) and addr `64` (`32'h1122_3344`), followed by simultaneous `p0_en=1, p0_we=0, p0_addr=0` and `p1_en=1, p1_addr=64` returning both words on the very next clock edge.
  2. Byte-masked write (`p0_wmask=4'b0100`, `p0_din=32'h00FF_0000`) at addr `0` updating ONLY bits `[23:16]` to yield `32'hA1FF_C3D4`.
  3. Boundary write/read at `addr = (1 << ADDR_W) - 1` (`127`).
  4. Print `TB_SRAM_WRAP_PASS` on success.

- [ ] **Step 2: Run test to verify it fails**
  Run (PowerShell with OSS CAD Suite `bin` + `lib` in `PATH`):
  `iverilog -g2012 -o tb/sim_sram.vvp rtl/common/npu_sram_wrap.v tb/tb_sram_wrap.v`
  Expected: FAIL (`rtl/common/npu_sram_wrap.v: No such file or directory`).

- [ ] **Step 3: Implement `rtl/common/npu_sram_wrap.v`**
  Synchronous 1-cycle read on both `p0` and `p1`; byte-enable write loop (`for (b=0; b<4; b=b+1)`) when `p0_en && p0_we && p0_wmask[b]`. Keep synthesis-clean single-clock array style so Yosys infers DFFs under `"DFF"` and Gowin DPB BSRAM under `"FPGA_BSRAM"`.

- [ ] **Step 4: Run test to verify it passes**
  Run:
  `iverilog -g2012 -o tb/sim_sram.vvp rtl/common/npu_sram_wrap.v tb/tb_sram_wrap.v; vvp tb/sim_sram.vvp`
  Expected: `TB_SRAM_WRAP_PASS` (exit code 0).

---

### Task 2: Wishbone-Lite 32-Bit CSR & Memory Decode Bridge (`wb_csr.v`)

**Files:**
- Create: `rtl/common/wb_csr.v`
- Test: `tb/tb_wb_csr.v`

**Interfaces:**
- Consumes: none (connects externally to `npu_sram_wrap` and compute core).
- Produces:
  ```verilog
  module wb_csr #(
      parameter [7:0] PHASE_ID     = 8'h01,
      parameter [7:0] ARRAY_N      = 8'h01,
      parameter       PPU_MODE_CAP = 1'b0
  ) (
      input  wire        clk,
      input  wire        rst_n,
      // Wishbone-Lite 32-bit Slave
      input  wire        wb_cyc_i,
      input  wire        wb_stb_i,
      input  wire        wb_we_i,
      input  wire [3:0]  wb_sel_i,
      input  wire [15:0] wb_adr_i,
      input  wire [31:0] wb_dat_i,
      output reg  [31:0] wb_dat_o,
      output reg         wb_ack_o,
      output wire        irq_o,
      // Control/Config outputs to Compute Engine
      output reg         start_pulse_o,
      output reg         clear_acc_o,
      output reg         soft_rst_o,
      output reg         unsigned_mode_o,
      output reg  [15:0] k_len_o,
      output reg  [7:0]  tile_m_o,
      output reg  [7:0]  tile_n_o,
      // Status inputs from Compute Engine
      input  wire        core_busy_i,
      input  wire        core_done_pulse_i,
      input  wire        core_sat_flag_i,
      input  wire [31:0] core_acc_out_i,
      // Host-side Memory Window Port (gated when core_busy_i == 1)
      output wire        mem_en_o,
      output wire        mem_we_o,
      output wire [3:0]  mem_wmask_o,
      output wire [1:0]  mem_bank_o,   // 0=Act(0x1000), 1=Wt(0x2000), 2=Out(0x3000)
      output wire [9:0]  mem_word_addr_o,
      output wire [31:0] mem_din_o,
      input  wire [31:0] mem_dout_i
  );
  ```

- [ ] **Step 1: Write failing unit testbench `tb/tb_wb_csr.v`**
  Test cases asserting exact outputs:
  1. Read `STATUS (0x0004)` after reset → verifies `PHASE_ID=8'h01`, `ARRAY_N=8'h01`, `BUSY=0`, `DONE=0`.
  2. Write `CFG_DIM (0x0008)` (`32'h0101_0010`), read back exact value; single-cycle `wb_ack_o` asserted for exactly 1 cycle per valid `wb_cyc_i & wb_stb_i` transaction.
  3. Issue `CTRL (0x0000)` with `START=1, CLEAR_ACC=1, IRQ_EN=1, UNSIGNED_MODE=1` → verifies 1-cycle `start_pulse_o`, `CYCLE_CNT (0x001C)` increments every cycle while `core_busy_i=1`, latches final count on `core_done_pulse_i`, sets sticky `STATUS[1] DONE=1` and `irq_o=1`, clears `DONE` on W1C write to `STATUS (0x0004)`.
  4. **Review Focus #3 (Busy-Write Guard):** While `core_busy_i == 1`, issue Wishbone write to `0x1000` (Act RAM) and duplicate `CTRL START=1` → verifies `wb_ack_o` still asserts cleanly (no bus hang), `mem_we_o == 0`, and `start_pulse_o == 0`.
  5. Print `TB_WB_CSR_PASS`.

- [ ] **Step 2: Run test to verify it fails**
  Run: `iverilog -g2012 -o tb/sim_csr.vvp rtl/common/wb_csr.v tb/tb_wb_csr.v`
  Expected: FAIL (`rtl/common/wb_csr.v: No such file or directory`).

- [ ] **Step 3: Implement `rtl/common/wb_csr.v`**
  Decode Spec Section 5.3 addresses (`0x0000..0x001C`, `0x1000..0x3FFF`). Gate `start_pulse_o` and `mem_we_o` with `!core_busy_i`. Reset `CYCLE_CNT` on `start_pulse_o` and increment while `core_busy_i`. Ensure `wb_ack_o` drops cleanly between back-to-back or single transactions (1-cycle strobe per request; 1-cycle wait state on memory read so `mem_dout_i` is valid on `wb_dat_o`).

- [ ] **Step 4: Run test to verify it passes**
  Run: `iverilog -g2012 -o tb/sim_csr.vvp rtl/common/wb_csr.v tb/tb_wb_csr.v; vvp tb/sim_csr.vvp`
  Expected: `TB_WB_CSR_PASS` (exit code 0).

---

### Task 3: Phase 1 `1×1` MAC32 Core (`npu_p1_mac32.v`) + Golden Verification & RTL Schematic

**Files:**
- Create: `rtl/p1_mac32/npu_p1_mac32.v`
- Create: `tb/golden_p1.py`
- Test: `tb/tb_p1_mac32.v`
- Output (generated): `results/p1_mac32/sim_p1.vcd`, `results/p1_mac32/rtl_p1_mac32.svg`, `results/p1_mac32/rtl_p1_mac32.png`

**Interfaces:**
- Consumes: `wb_csr` (Task 2), `npu_sram_wrap` (Task 1, `ADDR_W=7` -> 64 words = `256 B` Act at `[0..63]` + 64 words = `256 B` Wt at `[64..127]`).
- Produces:
  ```verilog
  module npu_p1_mac32 #(
      parameter MEM_TYPE = "DFF"
  ) (
  `ifdef USE_POWER_PINS
      inout wire vccd1,
      inout wire vssd1,
  `endif
      input  wire        clk,
      input  wire        rst_n,
      input  wire        wb_cyc_i,
      input  wire        wb_stb_i,
      input  wire        wb_we_i,
      input  wire [3:0]  wb_sel_i,
      input  wire [15:0] wb_adr_i,
      input  wire [31:0] wb_dat_i,
      output wire [31:0] wb_dat_o,
      output wire        wb_ack_o,
      output wire        irq_o
  );
  ```

- [ ] **Step 1: Write golden vector generator `tb/golden_p1.py` and failing testbench `tb/tb_p1_mac32.v`**
  `tb/golden_p1.py` (fixed seed `42`) generates `tb/vectors_p1.hex` covering:
  1. **4 exact Phase 0 `yekvo8` unsigned parity workloads** (`UNSIGNED_MODE=1`): exact dot-products `56`, `86`, `0`, `129` (plus full unclipped `32-bit` sum vs `yekvo8` mod-256 comparison logged to JSON).
  2. **100 randomized signed INT8 dot-products** (`K = 1..256`, `UNSIGNED_MODE=0`, `CLEAR_ACC=1`).
  3. **Review Focus #1:** `K_LEN = 0` (`ACC_OUT = 0`, `DONE = 1` in `<= 2` cycles) and `K_LEN = 300 > 256` (clamped cleanly to `256`, no hang).
  4. **Review Focus #2:** Extreme signed `-128 × -128 × 256 = +4,194,304`, extreme unsigned `255 × 255 × 256 = 16,646,400`, and repeated `CLEAR_ACC=0` runs driving `ACC_OUT` past `+2^31 - 1` asserting `STATUS[2] SAT_FLAG == 1` with clamped `32'h7FFF_FFFF`.
  5. **Review Focus #3:** Host Wishbone write to `0x1000` and duplicate `START` mid-run (`BUSY=1`) verifying zero corruption of expected `ACC_OUT`.
  6. **Review Focus #4:** Back-to-back two-tile run (`CLEAR_ACC=1` then `CLEAR_ACC=0`) verifying exact cumulative sum `tile0 + tile1`.
  `tb/tb_p1_mac32.v` drives Wishbone-Lite transactions for all cases, asserts `0` mismatches, dumps `results/p1_mac32/sim_p1.vcd`, and prints `TB_P1_MAC32_PASS total_cases=110`.

- [ ] **Step 2: Run golden generator + failing testbench**
  Run: `python tb/golden_p1.py; iverilog -g2012 -o tb/sim_p1.vvp rtl/common/npu_sram_wrap.v rtl/common/wb_csr.v rtl/p1_mac32/npu_p1_mac32.v tb/tb_p1_mac32.v`
  Expected: `golden_p1.py` succeeds; `iverilog` FAILS (`rtl/p1_mac32/npu_p1_mac32.v: No such file or directory`).

- [ ] **Step 3: Implement `rtl/p1_mac32/npu_p1_mac32.v`**
  - Instantiate `wb_csr` (`PHASE_ID=8'h01, ARRAY_N=8'h01, PPU_MODE_CAP=1'b0`) and single `npu_sram_wrap #(.ADDR_W(7), .DATA_W(32), .MEM_TYPE(MEM_TYPE))` where words `0..63` store Activation bytes `0..255` and words `64..127` store Weight bytes `0..255`.
  - During `IDLE`: Host Wishbone drives `p0` (`Act` -> `addr[5:0]`, `Wt` -> `{1'b1, addr[5:0]}`).
  - During `RUN`: Core reads 32-bit Act word via `p0` and 32-bit Wt word via `p1` simultaneously once every 4 bytes (or per byte index `idx[7:0]` selecting byte `idx[1:0]`), computes `9-bit × 9-bit` unified signed/unsigned product (`{unsigned_mode ? 1'b0 : a[7], a} * {unsigned_mode ? 1'b0 : w[7], w}`), accumulates into signed `33-bit` temp sum with saturation to `32'h7FFF_FFFF` / `32'h8000_0000` setting `sat_flag`.
  - Clamp `eff_k = (k_len > 16'd256) ? 16'd256 : k_len`. If `eff_k == 0`, pulse `done` cleanly in 1 cycle (`acc <= clear_acc ? 32'd0 : acc`).

- [ ] **Step 4: Run full simulation & generate RTL diagram**
  Run:
  `iverilog -g2012 -o tb/sim_p1.vvp rtl/common/npu_sram_wrap.v rtl/common/wb_csr.v rtl/p1_mac32/npu_p1_mac32.v tb/tb_p1_mac32.v; vvp tb/sim_p1.vvp`
  Expected: `TB_P1_MAC32_PASS total_cases=110` and `results/p1_mac32/sim_p1.vcd` written.

---

### Task 4: Unified Dual-Env Driver (`scripts/run_phase.py`) & LibreLane `met4` SKY130A Sign-Off

**Files:**
- Create: `config/p1_mac32/config.json`
- Create: `config/p1_mac32/constraints.sdc`
- Create: `scripts/run_phase.py`
- Output (generated): `results/p1_mac32/final_metrics.json`, `results/p1_mac32/evidence_manifest.json`, `results/p1_mac32/npu_p1_mac32.oas`, `results/p1_mac32/npu_p1_mac32_gds_hd.png`, `results/p1_mac32/rtl_p1_mac32.svg`, `results/p1_mac32/rtl_p1_mac32.png`

**Interfaces:**
- Consumes: `rtl/common/npu_sram_wrap.v`, `rtl/common/wb_csr.v`, `rtl/p1_mac32/npu_p1_mac32.v`, `tb/golden_p1.py`, `tb/tb_p1_mac32.v`.
- Produces: CLI `python3 scripts/run_phase.py --phase p1 --mode <sim|rtl_svg|gds|all>` outputting standardized `results/p1_mac32/evidence_manifest.json` with keys `phase, runtime_env, rtl_sha256, liberty_sha256, sim_pass, sim_cases, die_area_um2, stdcell_count, worst_setup_slack_ns, worst_hold_slack_ns, magic_drc, klayout_drc, lvs_errors, antenna_violations, oas_path`.

- [ ] **Step 1: Create LibreLane Caravel-droppable `config/p1_mac32/config.json` & `constraints.sdc`**
  Pin exact spec parameters in `config.json`:
  - `"DESIGN_NAME": "npu_p1_mac32"`
  - `"VERILOG_FILES": ["dir::../../rtl/common/npu_sram_wrap.v", "dir::../../rtl/common/wb_csr.v", "dir::../../rtl/p1_mac32/npu_p1_mac32.v"]`
  - `"CLOCK_PORT": "clk"`, `"CLOCK_PERIOD": 25.0`
  - `"FP_SIZING": "relative"`, `"FP_CORE_UTIL": 45`, `"RT_MAX_LAYER": "met4"`
  - `"VDD_NETS": ["vccd1"]`, `"GND_NETS": ["vssd1"]`, `"VERILOG_POWER_DEFINE": "USE_POWER_PINS"`
  - `"PNR_SDC_FILE": "dir::constraints.sdc"`, `"SIGNOFF_SDC_FILE": "dir::constraints.sdc"`

- [ ] **Step 2: Write `scripts/run_phase.py` with Review Focus #5 runtime auto-detection & fail-loud checks**
  - Auto-detects runtime in order: (1) `LIBRELANE_RUNNER` env override, (2) Colab `/nix/store/*-devshell/bin/devshell` + `/content/drive/MyDrive/YEKVO_STUDENT_8051_V1/00_ENGINE/pdk`, (3) WSL2 `/home/ridhojati/yekvo_runtime/extracted/squashfs-root/AppRun` + `/home/ridhojati/yekvo_runtime/pdk`.
  - Raises explicit `RuntimeError` naming missing path if `sky130_fd_sc_hd__tt_025C_1v80.lib` or runner binary is absent.
  - Subcommands: `sim` (runs `golden_p1.py` + `iverilog`/`vvp`), `rtl_svg` (Yosys JSON + `netlistsvg` + `resvg-py` full-frame PNG), `gds` (LibreLane 3.0.16 full flow + KLayout `.gds -> .oas` + KLayout HD PNG `2400x2400` + parses `final_metrics.json` asserting 0 DRC/LVS/Antenna/STA violations), `all` (runs all + writes `evidence_manifest.json`).

- [ ] **Step 3: Execute `scripts/run_phase.py --phase p1 --mode all` in WSL2**
  Run via WSL2 Ubuntu:
  `wsl -d Ubuntu -e bash -c "cd '/mnt/d/Undip/Undip Materi Smt 7 + TA/VLSI/sky130-scalable-npu' && python3 scripts/run_phase.py --phase p1 --mode all"`
  Expected:
  - `TB_P1_MAC32_PASS total_cases=110`
  - LibreLane finishes `Flow complete` with `magic_drc=0, klayout_drc=0, lvs_errors=0, antenna_violations=0`, `worst_setup_slack_ns > 0`, `worst_hold_slack_ns >= 0` across all 9 PVT corners.
  - `results/p1_mac32/npu_p1_mac32.oas`, `npu_p1_mac32_gds_hd.png`, `rtl_p1_mac32.png`, and `evidence_manifest.json` created and non-empty.

- [ ] **Step 4: Verify Review Focus #5 negative check**
  Run: `wsl -d Ubuntu -e bash -c "cd '/mnt/d/Undip/Undip Materi Smt 7 + TA/VLSI/sky130-scalable-npu' && PDK_ROOT=/nonexistent python3 scripts/run_phase.py --phase p1 --mode gds"`
  Expected: Exits non-zero immediately with clear message citing missing `sky130_fd_sc_hd__tt_025C_1v80.lib`.

---

### Task 5: Tang Nano 4K Standalone FPGA Synthesis Smoke (`wrappers/fpga_tangnano4k/`)

**Files:**
- Create: `wrappers/fpga_tangnano4k/npu_p1_tangnano4k.v`
- Create: `wrappers/fpga_tangnano4k/tangnano4k.cst`
- Test: `tb/tb_fpga_p1_smoke.v`

**Interfaces:**
- Consumes: `npu_p1_mac32` (`MEM_TYPE="FPGA_BSRAM"`).
- Produces: Standalone Gowin top module `npu_p1_tangnano4k(input wire clk_27m, input wire btn_rst_n, input wire btn_next_n, output wire led_pass_n)` (plus optional `ifdef ENABLE_UART` port stub) that self-loads the 4 `yekvo8` + signed INT8 test vectors via an internal Wishbone master ROM FSM, verifies all expected 32-bit `ACC_OUT` values on hardware reset/button press, and drives the onboard Tang Nano 4K LED (`active-low` solid ON = all vectors PASS, blink = FAIL). Zero USB-TTL required.

- [ ] **Step 1: Write failing simulation testbench `tb/tb_fpga_p1_smoke.v`**
  Drives `clk_27m`, pulses `btn_rst_n`, waits for self-test completion, asserts `led_pass_n == 1'b0` (PASS) and prints `TB_FPGA_P1_SMOKE_PASS`.

- [ ] **Step 2: Run testbench to verify failure**
  Run: `iverilog -g2012 -o tb/sim_fpga_p1.vvp rtl/common/npu_sram_wrap.v rtl/common/wb_csr.v rtl/p1_mac32/npu_p1_mac32.v wrappers/fpga_tangnano4k/npu_p1_tangnano4k.v tb/tb_fpga_p1_smoke.v`
  Expected: FAIL (`npu_p1_tangnano4k.v: No such file or directory`).

- [ ] **Step 3: Implement `wrappers/fpga_tangnano4k/npu_p1_tangnano4k.v` and `tangnano4k.cst`**
  Reuse verified Tang Nano 4K pin constraints (`clk_27m` pin 45, onboard button & LED pins matching `GW1NSR-LV4CQN48PC6/I5` from `Tugas Desain Vending Machine`).

- [ ] **Step 4: Verify simulation + OSS CAD Suite synthesis, PnR & bitstream pack (NO FLASH)**
  Run:
  1. `iverilog`/`vvp` on `tb/tb_fpga_p1_smoke.v` -> Expected: `TB_FPGA_P1_SMOKE_PASS`.
  2. `yosys -p "read_verilog -sv rtl/common/npu_sram_wrap.v rtl/common/wb_csr.v rtl/p1_mac32/npu_p1_mac32.v wrappers/fpga_tangnano4k/npu_p1_tangnano4k.v; synth_gowin -top npu_p1_tangnano4k -json results/p1_mac32/fpga_p1.json"`
  3. `nextpnr-himbaechel --json results/p1_mac32/fpga_p1.json --write results/p1_mac32/fpga_p1_pnr.json --device GW1NSR-LV4CQN48PC6/I5 --vopt family=GW1NS-4 --vopt cst=wrappers/fpga_tangnano4k/tangnano4k.cst`
  4. `gowin_pack -d GW1NS-4 -o results/p1_mac32/npu_p1_tangnano4k.fs results/p1_mac32/fpga_p1_pnr.json`
  Expected: `0` errors, LUT4 utilization `< 100%` of 4,608, timing `>= 27.0 MHz`, `.fs` bitstream generated. *(Do NOT run `openFPGALoader` without explicit user release.)*

---

### Task 6: Google Colab Parity Notebook, GitHub CI + 3D Viewer & Approval-Gated Repo Release

**Files:**
- Create: `notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb` (mirrored to `G:\My Drive\Colab Notebooks\NPU_P1_MAC32_SKY130A_Colab.ipynb`)
- Create: `.github/workflows/ci_rtl.yml`
- Create: `.github/workflows/gds_3d_viewer.yml`
- Create: `.gitignore`, `README.md`, `docs/tutor_intake/README.md`

**Interfaces:**
- Consumes: `scripts/run_phase.py`, `results/p1_mac32/{evidence_manifest.json, npu_p1_mac32.oas, npu_p1_mac32_gds_hd.png, rtl_p1_mac32.png, sim_p1.vcd}`.
- Produces: Self-contained Colab `.ipynb` that runs Cell 0 (`00_ENGINE` `devshell` auto-extract shim) -> `scripts/run_phase.py --phase p1 --mode all` -> renders live VCD waveform, PPA comparison table vs Phase 0 (`yekvo8`), and GDSII layout; plus GitHub Actions CI + Tiny Tapeout 3D WebGL `.oas` viewer workflow.

- [ ] **Step 1: Author `.gitignore`, `docs/tutor_intake/README.md`, and `README.md`**
  `.gitignore` blocks `*.gds`, `*.def`, `*.sdf`, `*.pnl.v`, `runs/`, `.venv/`, `*.vvp`, `__pycache__/`, and secrets, while tracking lightweight `.oas`, `metrics.json`, `evidence_manifest.json`, `.svg`, and `.png`. `docs/tutor_intake/README.md` documents the 4-step Audit & Normalize checklist from Spec Section 7.3.

- [ ] **Step 2: Author `.github/workflows/ci_rtl.yml` and `.github/workflows/gds_3d_viewer.yml`**
  - `ci_rtl.yml`: installs `iverilog` + `python3` + `numpy`, runs `tb_sram_wrap`, `tb_wb_csr`, `golden_p1.py` + `tb_p1_mac32`, and `tb_fpga_p1_smoke`.
  - `gds_3d_viewer.yml`: bundles `results/p1_mac32/npu_p1_mac32.oas` into artifact + GitHub Pages deployment for `gds-viewer.tinytapeout.com` (matching proven `yekvo8` workflow).

- [ ] **Step 3: Author and verify `notebooks/NPU_P1_MAC32_SKY130A_Colab.ipynb`**
  Include:
  - Cell 0: Colab Drive mount + `00_ENGINE` `devshell` auto-extract shim (with safe local-mode skip when executed outside Colab).
  - Cell 1: Repo sync / path verification & `scripts/run_phase.py --phase p1 --mode sim` (optional `--mode all` toggle for full Colab PnR rebuild).
  - Cell 2: `evidence_manifest.json` audit + Phase 0 (`yekvo8`) vs Phase 1 (`npu_p1_mac32`) PPA comparison table.
  - Cell 3: Live `sim_p1.vcd` Wishbone + MAC waveform plot + RTL schematic & GDSII HD silicon render.
  Execute locally with `nbclient` (`jupyter nbconvert --to notebook --execute --inplace`) to verify `0` cell errors, then copy to `G:\My Drive\Colab Notebooks\NPU_P1_MAC32_SKY130A_Colab.ipynb` and verify SHA-256 match.

- [ ] **Step 4: Approval-Gated Git & GitHub Release Checkpoint**
  **STOP & REQUEST EXPLICIT USER CONFIRMATION** before running:
  - `git init -b main` inside `D:\Undip\Undip Materi Smt 7 + TA\VLSI\sky130-scalable-npu`
  - `git add` & `git -c user.name="Ridhoja1" -c user.email="168271037+Ridhoja1@users.noreply.github.com" commit -m "feat(p1): add host-agnostic npu_p1_mac32 SKY130A met4 macro, Tang Nano 4K smoke & Colab parity"`
  - `gh repo create Ridhoja1/sky130-scalable-npu --private --source=. --push`
  - Verify both GitHub Actions workflows (`ci_rtl.yml`, `gds_3d_viewer.yml`) finish green.
