#!/usr/bin/env python3
"""Download and locally archive all 3 real public physical datasets with SHA-256 provenance:
  1. UCI Optical Recognition of Handwritten Digits (1,797 real 8x8 images, 10 classes)
  2. Case Western Reserve University (CWRU) 12 kHz Drive-End Bearing Vibration (10 .mat files, 10 classes)
  3. Free Spoken Digit Dataset (FSDD, 3,000 real 8 kHz human .wav recordings, 6 speakers, 10 classes)

All raw files are saved under `data/<dataset>_raw/` for local inspection (gitignored for bulk size),
while `data/DATASET_MANIFEST.json` (tracked in Git) records official URLs, citations, and SHA-256 hashes.
"""
from __future__ import annotations

import csv
import hashlib
import io
import json
import tarfile
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

from sklearn.datasets import load_digits

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data"

CWRU_CLASSES = [
    (0, "97",  "normal_0hp",        "Normal Baseline (0 HP, 1797 RPM)"),
    (1, "105", "ir_007_0hp",        "Inner Race Fault 0.007 in (0 HP)"),
    (2, "118", "ball_007_0hp",      "Ball Fault 0.007 in (0 HP)"),
    (3, "130", "or_007_6oclock",    "Outer Race Fault 0.007 in @6:00 (0 HP)"),
    (4, "169", "ir_014_0hp",        "Inner Race Fault 0.014 in (0 HP)"),
    (5, "185", "ball_014_0hp",      "Ball Fault 0.014 in (0 HP)"),
    (6, "197", "or_014_6oclock",    "Outer Race Fault 0.014 in @6:00 (0 HP)"),
    (7, "209", "ir_021_0hp",        "Inner Race Fault 0.021 in (0 HP)"),
    (8, "222", "ball_021_0hp",      "Ball Fault 0.021 in (0 HP)"),
    (9, "234", "or_021_6oclock",    "Outer Race Fault 0.021 in @6:00 (0 HP)"),
]

FSDD_URL = "https://codeload.github.com/Jakobovski/free-spoken-digit-dataset/tar.gz/refs/heads/master"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch_url(url: str, dst: Path) -> None:
    if dst.is_file() and dst.stat().st_size > 1000:
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    req = urllib.request.Request(url, headers={"User-Agent": "sky130-scalable-npu/1.0"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = resp.read()
    assert len(data) > 1000, f"Unexpected small download ({len(data)} B) from {url}"
    dst.write_bytes(data)


def acquire_uci_digits() -> dict:
    out_dir = DATA_DIR / "uci_digits_raw"
    out_dir.mkdir(parents=True, exist_ok=True)
    csv_path = out_dir / "uci_digits_1797x64.csv"
    digits = load_digits()
    with csv_path.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["label"] + [f"px_{i}" for i in range(64)])
        for row, lbl in zip(digits.data, digits.target):
            w.writerow([int(lbl)] + [int(v) for v in row])
    return {
        "name": "UCI Optical Recognition of Handwritten Digits",
        "modality": "optical_vision_8x8",
        "citation": "Alpaydin, E. & Kaynak, C. (1998). Optical Recognition of Handwritten Digits. UCI Machine Learning Repository. DOI: 10.24432/C50P49",
        "license": "CC BY 4.0",
        "local_path": "data/uci_digits_raw/uci_digits_1797x64.csv",
        "samples": int(digits.data.shape[0]),
        "classes": 10,
        "size_bytes": csv_path.stat().st_size,
        "sha256": sha256_file(csv_path),
    }


def acquire_cwru() -> dict:
    out_dir = DATA_DIR / "cwru_raw"
    out_dir.mkdir(parents=True, exist_ok=True)
    files_info = []
    total_bytes = 0
    for cid, fid, cname, desc in CWRU_CLASSES:
        url = f"https://engineering.case.edu/sites/default/files/{fid}.mat"
        dst = out_dir / f"{fid}.mat"
        print(f"Fetching CWRU class {cid} ({cname}): {url}", flush=True)
        fetch_url(url, dst)
        header = dst.read_bytes()[:10]
        assert b"MATLAB" in header, f"Invalid MAT header in {dst}: {header!r}"
        sz = dst.stat().st_size
        total_bytes += sz
        files_info.append({
            "class_id": cid,
            "class_name": cname,
            "description": desc,
            "file": f"data/cwru_raw/{fid}.mat",
            "url": url,
            "size_bytes": sz,
            "sha256": sha256_file(dst),
        })
    return {
        "name": "Case Western Reserve University (CWRU) Bearing Vibration Dataset (12 kHz Drive-End, 0 HP)",
        "modality": "industrial_vibration_accelerometer_12khz",
        "citation": "Smith, W. A. & Randall, R. B. (2015). Rolling element bearing diagnostics using the Case Western Reserve University data: A benchmark study. Mechanical Systems and Signal Processing, 64-65, 100-131. DOI: 10.1016/j.ymssp.2015.04.021",
        "license": "Public Academic Research Benchmark (Case Western Reserve University Bearing Data Center)",
        "local_dir": "data/cwru_raw",
        "classes": 10,
        "total_size_bytes": total_bytes,
        "files": files_info,
    }


def acquire_fsdd() -> dict:
    out_dir = DATA_DIR / "fsdd_raw"
    rec_dir = out_dir / "recordings"
    rec_dir.mkdir(parents=True, exist_ok=True)
    tar_path = out_dir / "fsdd_master.tar.gz"

    existing_wavs = sorted(rec_dir.glob("*.wav"))
    if len(existing_wavs) < 3000:
        print(f"Fetching FSDD audio archive: {FSDD_URL}", flush=True)
        fetch_url(FSDD_URL, tar_path)
        with tarfile.open(tar_path, "r:gz") as tf:
            for member in tf.getmembers():
                if member.isfile() and "/recordings/" in member.name and member.name.endswith(".wav"):
                    fname = Path(member.name).name
                    raw = tf.extractfile(member)
                    assert raw is not None
                    data = raw.read()
                    assert data[:4] == b"RIFF", f"Invalid WAV header in {fname}"
                    (rec_dir / fname).write_bytes(data)
        existing_wavs = sorted(rec_dir.glob("*.wav"))

    assert len(existing_wavs) == 3000, f"Expected 3000 FSDD WAV files, got {len(existing_wavs)}"
    # Deterministic directory manifest hash across all 3000 sorted filenames + byte lengths
    h = hashlib.sha256()
    total_wav_bytes = 0
    speakers: set[str] = set()
    for wp in existing_wavs:
        sz = wp.stat().st_size
        total_wav_bytes += sz
        parts = wp.stem.split("_")
        if len(parts) >= 2:
            speakers.add(parts[1])
        h.update(f"{wp.name}:{sz}\n".encode("utf-8"))

    return {
        "name": "Free Spoken Digit Dataset (FSDD)",
        "modality": "human_speech_audio_8khz",
        "citation": "Jackson, Z. et al. (2018). Jakobovski/free-spoken-digit-dataset (v1.0.10). Zenodo. DOI: 10.5281/zenodo.1342401",
        "license": "CC BY-SA 4.0",
        "url": FSDD_URL,
        "local_dir": "data/fsdd_raw/recordings",
        "recordings": len(existing_wavs),
        "speakers": sorted(speakers),
        "classes": 10,
        "total_wav_bytes": total_wav_bytes,
        "archive_sha256": sha256_file(tar_path) if tar_path.is_file() else None,
        "recordings_index_sha256": h.hexdigest(),
    }


def main() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    manifest = {
        "generated_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "note": "All raw datasets are archived locally under data/*_raw/ (gitignored) for direct inspection and full reproducibility.",
        "datasets": {
            "uci_digits": acquire_uci_digits(),
            "cwru_bearing_12khz": acquire_cwru(),
            "fsdd_spoken_audio": acquire_fsdd(),
        },
    }
    manifest_path = DATA_DIR / "DATASET_MANIFEST.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(
        f"DATASETS_READY | UCI={manifest['datasets']['uci_digits']['samples']} samples | "
        f"CWRU={len(manifest['datasets']['cwru_bearing_12khz']['files'])} .mat files "
        f"({manifest['datasets']['cwru_bearing_12khz']['total_size_bytes']/1e6:.2f} MB) | "
        f"FSDD={manifest['datasets']['fsdd_spoken_audio']['recordings']} .wav files "
        f"({manifest['datasets']['fsdd_spoken_audio']['total_wav_bytes']/1e6:.2f} MB)"
    )


if __name__ == "__main__":
    main()
