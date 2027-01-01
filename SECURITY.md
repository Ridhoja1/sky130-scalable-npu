# Security Policy

## Reporting a Vulnerability

Please report security or supply-chain issues privately via **GitHub Private Vulnerability Reporting** at:

- https://github.com/Ridhoja1/sky130-scalable-npu/security/advisories/new

Do not open public issues for suspected vulnerabilities in build scripts, dataset downloaders, firmware, or CI workflows.

## Supported Scope

Security maintenance applies to the latest commit on the `main` branch across:
- Hardware RTL (`rtl/`, `wrappers/`) and bare-metal firmware (`firmware/`)
- Python tooling (`scripts/`, `ml/`, `tb/`)
- GitHub Actions workflows (`.github/workflows/`) and Jupyter notebooks (`notebooks/`)

## Data-Flow & Privacy Summary

- **Offline Simulation & Hardware Execution:** RTL simulation (`iverilog`), ASIC synthesis/PnR (`LibreLane`), FPGA build (`OSS CAD Suite`), and bare-metal ARM firmware (`emcu_npu_p2`) operate strictly offline with zero telemetry, analytics, or external network calls.
- **Public Dataset Acquisition (`ml/download_datasets.py`):** Explicitly downloads only three public academic datasets (UCI Handwritten Digits via `scikit-learn`, CWRU `12 kHz` `.mat` files from CWRU Bearing Data Center, and FSDD `.wav` recordings from `Jakobovski/free-spoken-digit-dataset`) into local gitignored `data/*_raw/` directories and records SHA-256 checksums in `data/DATASET_MANIFEST.json`.
- **Google Colab Notebooks (`notebooks/*.ipynb`):** Mount only the user's own Google Drive inside their private Colab session when executed interactively. No credentials or tokens are stored in this repository.

## Execution Surface & Supply-Chain Notes

- **FPGA Flashing (`openFPGALoader`):** Hardware programming is never triggered automatically by CI or build scripts; users invoke `openFPGALoader` explicitly on their own hardware.
- **Dependency Hygiene:** Python ML scripts use ephemeral `uv run` CPU-only wheels (`torch`, `numpy`, `scipy`, `scikit-learn`, `matplotlib`) rather than committing virtual environments. GitHub Actions workflows pin standard official actions (`actions/checkout@v4`, `actions/upload-pages-artifact@v3`, `actions/deploy-pages@v4`).
- **Known Scanner Notes:** Static scanners may flag `.mat` loading via `scipy.io.loadmat` or `subprocess.run` invocations inside `scripts/run_phase.py` and `scripts/run_vcd_power.py`. All subprocess calls execute fixed argument lists (`shell=False`) against local EDA tools (`iverilog`, `yosys`, `openroad`, `opensta`, `klayout`, `librelane`), and `.mat` inputs are verified by SHA-256 in `data/DATASET_MANIFEST.json`.
