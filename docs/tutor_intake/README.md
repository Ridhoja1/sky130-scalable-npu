# Tutor Reference Audit & Normalize Gate

Incoming reference files from the VLSI workshop (`.ipynb`, `.json`, RTL, constraints, or scripts) are audited here before any technical pattern is adopted into an NPU phase.

## 4-Step Intake Checklist
1. **Inventory:** Record source filename, date, and reusable technical assets (e.g., OpenRAM configs, OpenSTA power scripts, verification patterns) in this folder.
2. **Sanitize Lock-In:** Strip class-specific hardcoded attempt IDs, mentor hashes, and non-standard harness wrappers.
3. **Normalize Interface:** Adapt accepted patterns to the repository's standard `Wishbone-Lite` / `npu_sram_wrap` / `met4` (`vccd1`/`vssd1`) LibreLane conventions.
4. **Verify:** Pass full unit + phase regression (`scripts/run_phase.py`) and 0 DRC/LVS/STA sign-off before merging into a phase.
