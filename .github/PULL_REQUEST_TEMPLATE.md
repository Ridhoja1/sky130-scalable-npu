## Summary
- Briefly describe what changed and why.

## Affected Scope
- [ ] RTL (`rtl/`)
- [ ] Target Wrappers (`wrappers/caravel/`, `wrappers/tinytapeout/`, `wrappers/fpga_tangnano4k/`)
- [ ] Firmware (`firmware/`)
- [ ] ML / Datasets (`ml/`, `data/DATASET_MANIFEST.json`)
- [ ] ASIC Sign-Off / Power Scripts (`config/`, `scripts/`, `results/`)
- [ ] Notebooks / Docs (`notebooks/`, `README.md`, `docs/`)

## Verification Evidence
- [ ] All relevant Icarus Verilog testbenches pass (`TB_*_PASS`)
- [ ] Zero raw binaries, bulky `.gds`/`.def`/`.spef`/`.fs`/`.bin`, or `.venv/` files staged
- [ ] If RTL/constraints changed: LibreLane 3.0.16 SKY130A `0` DRC/LVS/Antenna/PDN/XOR and `9/9` PVT pass
- [ ] If ML changed: real physical dataset provenance updated in `data/DATASET_MANIFEST.json`

### Paste Fresh Verification Output
```text
(paste command and summary output here)
```
