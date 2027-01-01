#!/usr/bin/env python3
"""Real PyTorch Quantization-Aware Training (QAT) & Hardware-Exact INT8 Exporter
for SKY130A npu_p2_simd4_ppu (PPU_MODE=1 TFLite M0 & PPU_MODE=0 Power-of-2 Lite).

Uses 100% REAL PUBLIC PHYSICAL DATASETS archived locally in `data/` (via ml/download_datasets.py):
  1. Optical Vision:        UCI Handwritten Digits (1,797 real 8x8 images, 64 -> 16 -> 10)
  2. Industrial Vibration:  CWRU 12 kHz Drive-End Bearing Faults (10 official .mat files, 64-bin log-FFT,
                            strict chronological 75%/25% split with 1,024-sample anti-leakage guard gap)
  3. Human Speech Audio:    FSDD Free Spoken Digit Dataset (3,000 real 8 kHz .wav recordings, 6 speakers,
                            strict per-speaker 80/20 split, 8x8 = 64-feature log-Mel spectrogram)

Run via WSL2 `uv run` with CPU-only PyTorch (zero .venv committed):
  uv run --extra-index-url https://download.pytorch.org/whl/cpu --index-strategy first-index \
    --with torch --with numpy --with scipy --with scikit-learn --with matplotlib \
    python3 ml/train_export_int8.py --sync-firmware
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import scipy.io
import scipy.io.wavfile
import torch
import torch.nn as nn
from sklearn.metrics import confusion_matrix, f1_score
from sklearn.model_selection import train_test_split

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data"
sys.path.insert(0, str(ROOT / "tb"))
from golden_p2 import compute_mac_simd4, compute_ppu, pack_words, to_s8  # noqa: E402

CWRU_SPEC = [
    (0, "97",  "normal_0hp"),
    (1, "105", "ir_007"),
    (2, "118", "ball_007"),
    (3, "130", "or_007"),
    (4, "169", "ir_014"),
    (5, "185", "ball_014"),
    (6, "197", "or_014"),
    (7, "209", "ir_021"),
    (8, "222", "ball_021"),
    (9, "234", "or_021"),
]


def set_deterministic(seed: int = 42) -> None:
    np.random.seed(seed)
    torch.manual_seed(seed)
    torch.use_deterministic_algorithms(True)


def fake_quant_sym_ste(x: torch.Tensor, scale: torch.Tensor, qmin: int, qmax: int) -> torch.Tensor:
    q = torch.clamp(torch.round(x / scale), qmin, qmax)
    return x + (q * scale - x).detach()


class QATMLP(nn.Module):
    """2-layer 64 -> 16 -> 10 MLP with symmetric STE fake quantization."""

    def __init__(self, in_dim: int = 64, hid_dim: int = 16, out_dim: int = 10) -> None:
        super().__init__()
        self.fc1 = nn.Linear(in_dim, hid_dim)
        self.fc2 = nn.Linear(hid_dim, out_dim)
        self.register_buffer("act_scale_h", torch.tensor(1.0))

    def forward(self, x: torch.Tensor, qat: bool = False) -> torch.Tensor:
        if qat:
            sw1 = torch.clamp(self.fc1.weight.detach().abs().max() / 127.0, min=1e-6)
            w1 = fake_quant_sym_ste(self.fc1.weight, sw1, -127, 127)
            h = torch.relu(nn.functional.linear(x, w1, self.fc1.bias))
            if self.training:
                cur_max = torch.clamp(h.detach().max() / 127.0, min=1e-6)
                self.act_scale_h.mul_(0.9).add_(0.1 * cur_max)
            sh = torch.clamp(self.act_scale_h, min=1e-6)
            h_q = fake_quant_sym_ste(h, sh, 0, 127)
            sw2 = torch.clamp(self.fc2.weight.detach().abs().max() / 127.0, min=1e-6)
            w2 = fake_quant_sym_ste(self.fc2.weight, sw2, -127, 127)
            return nn.functional.linear(h_q, w2, self.fc2.bias)
        return self.fc2(torch.relu(self.fc1(x)))


def load_uci_digits_local(seed: int = 42) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, list[str]]:
    csv_path = DATA_DIR / "uci_digits_raw/uci_digits_1797x64.csv"
    assert csv_path.is_file(), f"Missing {csv_path}; run ml/download_datasets.py first"
    rows_x: list[list[float]] = []
    rows_y: list[int] = []
    with csv_path.open("r", encoding="utf-8") as f:
        rdr = csv.reader(f)
        next(rdr)
        for row in rdr:
            rows_y.append(int(row[0]))
            rows_x.append([float(v) for v in row[1:]])
    X = np.array(rows_x, dtype=np.float32)
    y = np.array(rows_y, dtype=np.int64)
    X_tr, X_te, y_tr, y_te = train_test_split(X, y, test_size=0.2, random_state=seed, stratify=y)
    return X_tr, X_te, y_tr, y_te, [str(i) for i in range(10)]


def load_cwru_local() -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, list[str], dict]:
    """Load real 12 kHz CWRU Drive-End .mat recordings with strict chronological anti-leakage split.

    Per recording:
      - First 75% continuous samples -> non-overlapping 128-sample Hann windows -> 64-bin log1p(|rfft[1:65]|)
      - 1,024-sample chronological guard gap (zero overlap between train & test)
      - Final 25% continuous samples -> non-overlapping 128-sample Hann windows -> 64-bin log1p(|rfft[1:65]|)
    """
    raw_dir = DATA_DIR / "cwru_raw"
    win = np.hanning(128).astype(np.float32)
    X_tr_l, y_tr_l, X_te_l, y_te_l = [], [], [], []
    diag_plot: dict[str, np.ndarray] = {}

    def extract_frames(sig: np.ndarray) -> np.ndarray:
        n_frames = len(sig) // 128
        frames = sig[: n_frames * 128].reshape(n_frames, 128)
        frames = frames - frames.mean(axis=1, keepdims=True)
        mag = np.abs(np.fft.rfft(frames * win[None, :], axis=1))[:, 1:65]
        return np.log1p(mag).astype(np.float32)

    for cid, fid, cname in CWRU_SPEC:
        mat_path = raw_dir / f"{fid}.mat"
        assert mat_path.is_file(), f"Missing {mat_path}; run ml/download_datasets.py first"
        mat = scipy.io.loadmat(str(mat_path))
        de_keys = [k for k in mat.keys() if k.endswith("_DE_time")]
        assert de_keys, f"No *_DE_time channel in {mat_path}: {list(mat.keys())}"
        sig = np.asarray(mat[de_keys[0]], dtype=np.float32).reshape(-1)

        # Cap huge normal baseline (97.mat has ~244k samples vs ~121k for faults) so classes are balanced
        max_len = min(len(sig), 122000)
        sig = sig[:max_len]
        split_idx = int(max_len * 0.75)
        gap = 1024
        tr_sig = sig[: split_idx - gap // 2]
        te_sig = sig[split_idx + gap // 2 :]

        f_tr = extract_frames(tr_sig)
        f_te = extract_frames(te_sig)
        X_tr_l.append(f_tr)
        y_tr_l.append(np.full(len(f_tr), cid, dtype=np.int64))
        X_te_l.append(f_te)
        y_te_l.append(np.full(len(f_te), cid, dtype=np.int64))
        if cid in (0, 1, 2, 3):
            diag_plot[cname] = f_te.mean(axis=0)

    X_tr = np.concatenate(X_tr_l, axis=0)
    y_tr = np.concatenate(y_tr_l, axis=0)
    X_te = np.concatenate(X_te_l, axis=0)
    y_te = np.concatenate(y_te_l, axis=0)
    return X_tr, X_te, y_tr, y_te, [c[2] for c in CWRU_SPEC], diag_plot


def _mel_filterbank(sr: int, n_fft: int, n_mels: int = 8, fmin: float = 100.0, fmax: float = 3800.0) -> np.ndarray:
    def hz2mel(f: float) -> float:
        return 2595.0 * math.log10(1.0 + f / 700.0)

    def mel2hz(m: float) -> float:
        return 700.0 * (10.0 ** (m / 2595.0) - 1.0)

    m_pts = np.linspace(hz2mel(fmin), hz2mel(fmax), n_mels + 2)
    hz_pts = np.array([mel2hz(m) for m in m_pts])
    bins = np.floor((n_fft + 1) * hz_pts / sr).astype(int)
    fb = np.zeros((n_mels, n_fft // 2 + 1), dtype=np.float32)
    for m in range(1, n_mels + 1):
        b_l, b_c, b_r = bins[m - 1], bins[m], bins[m + 1]
        if b_c <= b_l:
            b_c = b_l + 1
        if b_r <= b_c:
            b_r = b_c + 1
        for k in range(b_l, min(b_c, fb.shape[1])):
            fb[m - 1, k] = (k - b_l) / (b_c - b_l)
        for k in range(b_c, min(b_r, fb.shape[1])):
            fb[m - 1, k] = (b_r - k) / (b_r - b_c)
    return fb


def load_fsdd_local(seed: int = 42) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, list[str], np.ndarray]:
    """Load real 8 kHz FSDD human speech .wav files -> 8 time frames x 8 Mel bands = 64 features.

    Strict per-speaker stratified 80/20 recording split (zero shared audio files).
    """
    rec_dir = DATA_DIR / "fsdd_raw/recordings"
    wavs = sorted(rec_dir.glob("*.wav"))
    assert len(wavs) == 3000, f"Expected 3000 FSDD WAVs in {rec_dir}, found {len(wavs)}"

    n_fft = 256
    win = np.hanning(n_fft).astype(np.float32)
    fb = _mel_filterbank(8000, n_fft, n_mels=8, fmin=100.0, fmax=3800.0)

    xs: list[np.ndarray] = []
    ys: list[int] = []
    strata: list[str] = []
    sample_spec = np.zeros((8, 8), dtype=np.float32)

    for idx, wp in enumerate(wavs):
        parts = wp.stem.split("_")
        digit = int(parts[0])
        spk = parts[1]
        sr, raw = scipy.io.wavfile.read(str(wp))
        sig = raw.astype(np.float32)
        if sig.ndim > 1:
            sig = sig.mean(axis=1)
        peak = float(np.max(np.abs(sig))) + 1e-8
        sig = sig / peak

        # Trim leading/trailing silence conservatively
        nz = np.where(np.abs(sig) > 0.025)[0]
        if len(nz) >= 32:
            sig = sig[nz[0] : nz[-1] + 1]
        rms = float(np.sqrt(np.mean(sig * sig))) + 1e-8
        sig = sig / rms

        # Extract 8 evenly spaced Hann-windowed 256-sample frames across the utterance
        if len(sig) < n_fft:
            sig = np.pad(sig, (0, n_fft - len(sig)))
        starts = np.linspace(0, len(sig) - n_fft, 8).astype(int)
        mel_grid = np.zeros((8, 8), dtype=np.float32)
        for fi, st in enumerate(starts):
            frame = sig[st : st + n_fft] * win
            spec = np.abs(np.fft.rfft(frame))
            mel_grid[fi] = np.log1p(fb @ spec)

        if idx == 0:
            sample_spec = mel_grid.copy()
        xs.append(mel_grid.reshape(64))
        ys.append(digit)
        strata.append(f"{spk}_{digit}")

    X = np.stack(xs, axis=0)
    y = np.array(ys, dtype=np.int64)
    X_tr, X_te, y_tr, y_te = train_test_split(X, y, test_size=0.2, random_state=seed, stratify=strata)
    return X_tr, X_te, y_tr, y_te, [f"spoken_{i}" for i in range(10)], sample_spec


def dyadic_m0_shift(real_scale: float) -> tuple[int, int]:
    assert real_scale > 0.0
    mant, exp = math.frexp(real_scale)
    m0 = int(round(mant * 65536.0))
    shift = 16 - exp
    if m0 >= 65536:
        m0 //= 2
        shift -= 1
    while shift > 47 and m0 > 1:
        m0 = (m0 + 1) // 2
        shift -= 1
    while shift < 0:
        m0 = min(65535, m0 * 2)
        shift += 1
    return max(1, min(65535, m0)), max(0, min(47, shift))


def run_hw_inference_batch(
    x_q: np.ndarray,
    w1_q: np.ndarray,
    b1_q: np.ndarray,
    w2_q: np.ndarray,
    b2_q: np.ndarray,
    m0_l1: int,
    sh_l1: int,
    m0_l2: int,
    sh_l2: int,
    ppu_mode: int,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Bit-exact hardware simulation using tb/golden_p2.py primitives."""
    n_samples = x_q.shape[0]
    n_hid = w1_q.shape[0]
    n_cls = w2_q.shape[0]
    l1_outs = np.zeros((n_samples, n_hid), dtype=np.int8)
    l2_outs = np.zeros((n_samples, n_cls), dtype=np.int8)
    preds = np.zeros(n_samples, dtype=np.int64)

    w1_rows = [row.tolist() for row in w1_q]
    w2_rows = [row.tolist() for row in w2_q]
    b1_list = [int(v) for v in b1_q]
    b2_list = [int(v) for v in b2_q]

    for i in range(n_samples):
        xv = x_q[i].tolist()
        h_vec: list[int] = []
        for n in range(n_hid):
            acc, _ = compute_mac_simd4(xv, w1_rows[n], k_words=16, unsigned=False)
            q_u8, _, _ = compute_ppu(acc, b1_list[n], 1, 1, sh_l1, 0, m0_l1, ppu_mode=ppu_mode)
            h_s8 = to_s8(q_u8)
            l1_outs[i, n] = h_s8
            h_vec.append(h_s8)

        logits: list[int] = []
        for c in range(n_cls):
            acc, _ = compute_mac_simd4(h_vec, w2_rows[c], k_words=4, unsigned=False)
            q_u8, _, _ = compute_ppu(acc, b2_list[c], 0, 1, sh_l2, 0, m0_l2, ppu_mode=ppu_mode)
            y_s8 = to_s8(q_u8)
            l2_outs[i, c] = y_s8
            logits.append(y_s8)
        preds[i] = int(np.argmax(logits))

    return l1_outs, l2_outs, preds


def select_balanced_indices(y: np.ndarray, n_per_class: int, n_cls: int = 10) -> np.ndarray:
    """Pick exact balanced indices (n_per_class per class) in deterministic order."""
    idxs: list[int] = []
    for c in range(n_cls):
        c_idx = np.where(y == c)[0][:n_per_class]
        assert len(c_idx) == n_per_class, f"Class {c} only has {len(c_idx)} test samples"
        idxs.extend(c_idx.tolist())
    return np.array(idxs, dtype=np.int64)


def train_and_export_benchmark(
    tag: str,
    title: str,
    modality: str,
    split_note: str,
    X_tr: np.ndarray,
    X_te: np.ndarray,
    y_tr: np.ndarray,
    y_te: np.ndarray,
    class_names: list[str],
    n_rtl_per_class: int = 10,
    n_fpga_per_class: int = 2,
    epochs_fp32: int = 200,
    epochs_qat: int = 80,
    seed: int = 42,
) -> dict:
    set_deterministic(seed)
    n_cls = len(class_names)

    # Strict train-only symmetric input quantization (zp_in = 0 -> zero-point-free INT8 MAC)
    s_in = float(np.quantile(np.abs(X_tr), 0.999) / 127.0)
    s_in = max(s_in, 1e-6)
    X_tr_q = np.clip(np.round(X_tr / s_in), -127, 127).astype(np.int8)
    X_te_q = np.clip(np.round(X_te / s_in), -127, 127).astype(np.int8)

    # Save processed feature splits locally for direct inspection
    proc_dir = DATA_DIR / "processed"
    proc_dir.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(
        proc_dir / f"{tag}_64feat_splits.npz",
        X_train=X_tr, y_train=y_tr, X_test=X_te, y_test=y_te,
        X_train_int8=X_tr_q, X_test_int8=X_te_q, scale_in=np.array([s_in], dtype=np.float32),
    )

    xtr_t = torch.tensor(X_tr_q.astype(np.float32) * s_in)
    ytr_t = torch.tensor(y_tr, dtype=torch.long)
    xte_t = torch.tensor(X_te_q.astype(np.float32) * s_in)

    model = QATMLP(64, 16, n_cls)
    opt = torch.optim.Adam(model.parameters(), lr=0.012, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=epochs_fp32)
    crit = nn.CrossEntropyLoss()

    # Phase 1: Full FP32 convergence (mini-batch for large datasets, full-batch for compact)
    bs = 256 if len(X_tr) > 2000 else len(X_tr)
    model.train()
    gen = torch.Generator().manual_seed(seed)
    for _ in range(epochs_fp32):
        perm = torch.randperm(len(X_tr), generator=gen)
        for i0 in range(0, len(X_tr), bs):
            bi = perm[i0 : i0 + bs]
            opt.zero_grad()
            loss = crit(model(xtr_t[bi], qat=False), ytr_t[bi])
            loss.backward()
            opt.step()
        sched.step()

    model.eval()
    with torch.no_grad():
        fp32_preds = model(xte_t, qat=False).argmax(dim=1).numpy()
        h_cal = torch.relu(model.fc1(xtr_t))
        model.act_scale_h.copy_(torch.clamp(torch.quantile(h_cal, 0.999) / 127.0, min=1e-6))
    acc_fp32 = float((fp32_preds == y_te).mean())

    # Phase 2: QAT fine-tuning with STE fake quantization
    opt_qat = torch.optim.Adam(model.parameters(), lr=0.003, weight_decay=1e-4)
    model.train()
    for _ in range(epochs_qat):
        perm = torch.randperm(len(X_tr), generator=gen)
        for i0 in range(0, len(X_tr), bs):
            bi = perm[i0 : i0 + bs]
            opt_qat.zero_grad()
            loss = crit(model(xtr_t[bi], qat=True), ytr_t[bi])
            loss.backward()
            opt_qat.step()

    model.eval()
    with torch.no_grad():
        qat_preds = model(xte_t, qat=True).argmax(dim=1).numpy()
        w1_f = model.fc1.weight.detach().numpy()
        b1_f = model.fc1.bias.detach().numpy()
        w2_f = model.fc2.weight.detach().numpy()
        b2_f = model.fc2.bias.detach().numpy()
        h_tr_f = np.maximum(0.0, (X_tr_q.astype(np.float32) * s_in) @ w1_f.T + b1_f)
        s_h = float(max(np.quantile(h_tr_f, 0.999) / 127.0, 1e-6))
        y_tr_f = h_tr_f @ w2_f.T + b2_f
        s_out = float(max(np.max(np.abs(y_tr_f)) / 120.0, 1e-6))
    acc_qat = float((qat_preds == y_te).mean())

    # Export symmetric INT8 weights + INT32 biases (exact TFLite integer quantization)
    s_w1 = float(max(np.max(np.abs(w1_f)) / 127.0, 1e-6))
    w1_q = np.clip(np.round(w1_f / s_w1), -127, 127).astype(np.int8)
    b1_q = np.round(b1_f / (s_in * s_w1)).astype(np.int32)

    s_w2 = float(max(np.max(np.abs(w2_f)) / 127.0, 1e-6))
    w2_q = np.clip(np.round(w2_f / s_w2), -127, 127).astype(np.int8)
    b2_q = np.round(b2_f / (s_h * s_w2)).astype(np.int32)

    # PPU_MODE=1 (TFLite dyadic M0_u16 / 2^shift)
    m_real_l1 = (s_in * s_w1) / s_h
    m_real_l2 = (s_h * s_w2) / s_out
    m0_l1, sh_m1_l1 = dyadic_m0_shift(m_real_l1)
    m0_l2, sh_m1_l2 = dyadic_m0_shift(m_real_l2)

    # PPU_MODE=0 (Power-of-2 Lite): calibrate shift on train subset only (zero test leakage)
    sh_m0_l1_nom = max(0, min(31, int(round(-math.log2(m_real_l1)))))
    sh_m0_l2_nom = max(0, min(31, int(round(-math.log2(m_real_l2)))))
    cal_idx = select_balanced_indices(y_tr, min(25, int(np.min(np.bincount(y_tr)))), n_cls)
    best_m0_cfg = (sh_m0_l1_nom, sh_m0_l2_nom)
    best_m0_tr = -1.0
    for d1 in (-1, 0, 1):
        s1 = max(0, min(31, sh_m0_l1_nom + d1))
        for d2 in (-1, 0, 1):
            s2 = max(0, min(31, sh_m0_l2_nom + d2))
            _, _, tr_p = run_hw_inference_batch(
                X_tr_q[cal_idx], w1_q, b1_q, w2_q, b2_q, 1, s1, 1, s2, ppu_mode=0
            )
            score = float((tr_p == y_tr[cal_idx]).mean())
            if score > best_m0_tr:
                best_m0_tr = score
                best_m0_cfg = (s1, s2)
    sh_m0_l1, sh_m0_l2 = best_m0_cfg

    # Bit-exact hardware evaluation on FULL held-out test set
    l1_m1_te, l2_m1_te, preds_m1 = run_hw_inference_batch(
        X_te_q, w1_q, b1_q, w2_q, b2_q, m0_l1, sh_m1_l1, m0_l2, sh_m1_l2, ppu_mode=1
    )
    l1_m0_te, l2_m0_te, preds_m0 = run_hw_inference_batch(
        X_te_q, w1_q, b1_q, w2_q, b2_q, 1, sh_m0_l1, 1, sh_m0_l2, ppu_mode=0
    )

    acc_hw_m1 = float((preds_m1 == y_te).mean())
    acc_hw_m0 = float((preds_m0 == y_te).mean())
    f1_m1 = float(f1_score(y_te, preds_m1, average="macro"))
    f1_m0 = float(f1_score(y_te, preds_m0, average="macro"))
    cm_m1 = confusion_matrix(y_te, preds_m1, labels=list(range(n_cls))).tolist()

    # Export balanced 100-sample RTL verification hex vectors (10 per class x 10 classes)
    rtl_idx = select_balanced_indices(y_te, n_rtl_per_class, n_cls)
    n_exp = len(rtl_idx)
    tb_dir = ROOT / "tb"
    act_words = [f"{w:08x}" for i in rtl_idx for w in pack_words(X_te_q[i].tolist(), total_words=16)]
    w1_words = [f"{w:08x}" for row in w1_q for w in pack_words(row.tolist(), total_words=16)]
    w2_words = [f"{w:08x}" for row in w2_q for w in pack_words(row.tolist(), total_words=4)]
    b1_hex = [f"{(int(v) & 0xFFFF_FFFF):08x}" for v in b1_q]
    b2_hex = [f"{(int(v) & 0xFFFF_FFFF):08x}" for v in b2_q]
    exp_m1_hex = [f"{(int(v) & 0xFF):02x}" for i in rtl_idx for v in l2_m1_te[i]]
    exp_m0_hex = [f"{(int(v) & 0xFF):02x}" for i in rtl_idx for v in l2_m0_te[i]]
    lbl_hex = [f"{int(y_te[i]):02x}" for i in rtl_idx]
    meta_words = [
        f"{n_exp:08x}", f"{n_cls:08x}", f"{m0_l1:08x}", f"{sh_m1_l1:08x}",
        f"{m0_l2:08x}", f"{sh_m1_l2:08x}", f"{sh_m0_l1:08x}", f"{sh_m0_l2:08x}",
    ]

    for suffix, lines in [
        ("act", act_words), ("w1", w1_words), ("b1", b1_hex),
        ("w2", w2_words), ("b2", b2_hex), ("exp_m1", exp_m1_hex),
        ("exp_m0", exp_m0_hex), ("labels", lbl_hex), ("meta", meta_words),
    ]:
        (tb_dir / f"vectors_ml_{tag}_{suffix}.hex").write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Select balanced 20-sample FPGA test batch (2 per class x 10 classes)
    fpga_idx = select_balanced_indices(y_te, n_fpga_per_class, n_cls)

    param_bytes = int(w1_q.size + w2_q.size + 4 * (b1_q.size + b2_q.size))
    return {
        "tag": tag,
        "title": title,
        "modality": modality,
        "split_protocol": split_note,
        "topology": f"64 -> 16 -> {n_cls}",
        "classes": class_names,
        "dataset": {
            "total_samples": int(len(X_tr) + len(X_te)),
            "train_samples": int(len(X_tr)),
            "test_samples": int(len(X_te)),
            "rtl_exported_samples": int(n_exp),
            "fpga_flash_samples": int(len(fpga_idx)),
        },
        "footprint": {
            "weight_bytes_int8": int(w1_q.size + w2_q.size),
            "bias_bytes_int32": int(4 * (b1_q.size + b2_q.size)),
            "total_model_bytes": param_bytes,
            "macs_per_inference": int(64 * 16 + 16 * n_cls),
            "core_cycles_per_inference_m1": 504,
            "core_cycles_per_inference_m0": 452,
        },
        "accuracy": {
            "fp32_test_pct": round(acc_fp32 * 100.0, 2),
            "pytorch_qat_fake_quant_pct": round(acc_qat * 100.0, 2),
            "hw_bit_exact_ppu_mode1_pct": round(acc_hw_m1 * 100.0, 2),
            "hw_bit_exact_ppu_mode0_pct": round(acc_hw_m0 * 100.0, 2),
            "macro_f1_hw_m1_pct": round(f1_m1 * 100.0, 2),
            "macro_f1_hw_m0_pct": round(f1_m0 * 100.0, 2),
            "drop_fp32_to_hw_m1_pct": round((acc_fp32 - acc_hw_m1) * 100.0, 2),
            "drop_fp32_to_hw_m0_pct": round((acc_fp32 - acc_hw_m0) * 100.0, 2),
            "rtl_subset_hw_m1_pct": round(float((preds_m1[rtl_idx] == y_te[rtl_idx]).mean()) * 100.0, 2),
            "rtl_subset_hw_m0_pct": round(float((preds_m0[rtl_idx] == y_te[rtl_idx]).mean()) * 100.0, 2),
            "fpga_batch_hw_m0_correct": int((preds_m0[fpga_idx] == y_te[fpga_idx]).sum()),
            "fpga_batch_total": int(len(fpga_idx)),
        },
        "tflite_quantization_spec": {
            "input": {"scale": s_in, "zero_point": 0, "dtype": "int8"},
            "layer1": {
                "weight_scale": s_w1, "output_scale": s_h, "output_zero_point": 0,
                "effective_real_scale": m_real_l1,
                "ppu_mode1_m0_u16": m0_l1, "ppu_mode1_shift": sh_m1_l1,
                "ppu_mode1_rel_err_pct": round(abs((m0_l1 / (2**sh_m1_l1)) - m_real_l1) / m_real_l1 * 100.0, 4),
                "ppu_mode0_shift": sh_m0_l1,
            },
            "layer2": {
                "weight_scale": s_w2, "output_scale": s_out, "output_zero_point": 0,
                "effective_real_scale": m_real_l2,
                "ppu_mode1_m0_u16": m0_l2, "ppu_mode1_shift": sh_m1_l2,
                "ppu_mode1_rel_err_pct": round(abs((m0_l2 / (2**sh_m1_l2)) - m_real_l2) / m_real_l2 * 100.0, 4),
                "ppu_mode0_shift": sh_m0_l2,
            },
        },
        "confusion_matrix_hw_m1": cm_m1,
        "_fpga": {
            "x_q": X_te_q[fpga_idx],
            "y": y_te[fpga_idx],
            "w1_q": w1_q, "b1_q": b1_q,
            "w2_q": w2_q, "b2_q": b2_q,
            "l1_m0": l1_m0_te[fpga_idx],
            "l2_m0": l2_m0_te[fpga_idx],
            "preds_m0": preds_m0[fpga_idx],
            "sh_m0_l1": sh_m0_l1, "sh_m0_l2": sh_m0_l2,
        },
    }


def save_diagnostics_figure(
    res_uci: dict,
    res_cwru: dict,
    res_fsdd: dict,
    cwru_spectra: dict[str, np.ndarray],
    fsdd_spec: np.ndarray,
) -> Path:
    fig_dir = ROOT / "results/p2_simd4/figures"
    fig_dir.mkdir(parents=True, exist_ok=True)
    out_png = fig_dir / "real_datasets_diagnostics.png"

    fig, axes = plt.subplots(2, 3, figsize=(15, 9), dpi=180)
    fig.patch.set_facecolor("#ffffff")

    # (0,0) CWRU real 64-bin log-FFT mean signatures across 4 bearing conditions
    ax = axes[0, 0]
    freqs_khz = np.arange(1, 65) * (12.0 / 128.0)
    for cname, spec in cwru_spectra.items():
        ax.plot(freqs_khz, spec, linewidth=1.6, label=cname)
    ax.set_title("CWRU 12 kHz Real Vibration (64-Bin Log-FFT)", fontsize=10, fontweight="bold")
    ax.set_xlabel("Frequency (kHz)")
    ax.set_ylabel("log(1 + |FFT|)")
    ax.grid(True, alpha=0.25)
    ax.legend(fontsize=8)

    # (0,1) FSDD 8x8 real log-Mel spectrogram
    ax = axes[0, 1]
    im = ax.imshow(fsdd_spec.T, origin="lower", aspect="auto", cmap="viridis")
    ax.set_title("FSDD 8 kHz Real Speech (8x8 Log-Mel)", fontsize=10, fontweight="bold")
    ax.set_xlabel("Time Frame (0..7)")
    ax.set_ylabel("Mel Band (0..7)")
    fig.colorbar(im, ax=ax, fraction=0.046, pad=0.04)

    # (0,2) FP32 vs QAT vs HW M1 vs HW M0 accuracy comparison across all 3 real datasets
    ax = axes[0, 2]
    bms = [("UCI Digits\n(Vision)", res_uci), ("CWRU 12kHz\n(Vibration)", res_cwru), ("FSDD 8kHz\n(Audio)", res_fsdd)]
    x_pos = np.arange(len(bms))
    w = 0.2
    ax.bar(x_pos - 1.5 * w, [b[1]["accuracy"]["fp32_test_pct"] for b in bms], w, label="FP32", color="#1e293b")
    ax.bar(x_pos - 0.5 * w, [b[1]["accuracy"]["pytorch_qat_fake_quant_pct"] for b in bms], w, label="PyTorch QAT", color="#2563eb")
    ax.bar(x_pos + 0.5 * w, [b[1]["accuracy"]["hw_bit_exact_ppu_mode1_pct"] for b in bms], w, label="HW PPU M1 (ASIC)", color="#0f766e")
    ax.bar(x_pos + 1.5 * w, [b[1]["accuracy"]["hw_bit_exact_ppu_mode0_pct"] for b in bms], w, label="HW PPU M0 (FPGA/TT)", color="#d97706")
    ax.set_ylim(75, 102)
    ax.set_xticks(x_pos)
    ax.set_xticklabels([b[0] for b in bms], fontsize=9)
    ax.set_ylabel("Held-Out Test Accuracy (%)")
    ax.set_title("Tri-Modality Real INT8 Hardware Parity", fontsize=10, fontweight="bold")
    ax.grid(True, axis="y", alpha=0.25)
    ax.legend(fontsize=7.5, loc="lower right")

    # (1,0..2) Hardware M1 Confusion Matrices
    for col, (lbl, bm) in enumerate([
        (f"UCI Digits HW M1 ({res_uci['accuracy']['hw_bit_exact_ppu_mode1_pct']}%)", res_uci),
        (f"CWRU 12kHz HW M1 ({res_cwru['accuracy']['hw_bit_exact_ppu_mode1_pct']}%)", res_cwru),
        (f"FSDD Audio HW M1 ({res_fsdd['accuracy']['hw_bit_exact_ppu_mode1_pct']}%)", res_fsdd),
    ]):
        ax = axes[1, col]
        cm = np.array(bm["confusion_matrix_hw_m1"], dtype=np.int32)
        ax.imshow(cm, cmap="Blues")
        ax.set_title(lbl, fontsize=9.5, fontweight="bold")
        ax.set_xlabel("Predicted Class")
        ax.set_ylabel("True Class")
        ax.set_xticks(range(10))
        ax.set_yticks(range(10))
        thresh = cm.max() * 0.5
        for r in range(10):
            for c in range(10):
                if cm[r, c] > 0:
                    ax.text(c, r, str(cm[r, c]), ha="center", va="center",
                            fontsize=6.5, color="white" if cm[r, c] > thresh else "#0f172a")

    fig.tight_layout()
    fig.savefig(out_png, dpi=180)
    plt.close(fig)
    return out_png


def export_fpga_tri_modality_header(res_cwru: dict, res_uci: dict, res_fsdd: dict) -> None:
    """Export ALL 3 real trained models + 60 held-out test samples (20 each) to Tang Nano 4K Flash header."""

    def fmt_c(c_type: str, name: str, vals: list[int], fmt: str, cols: int = 8) -> str:
        lines = [f"static const {c_type} {name}[{len(vals)}] = {{"]
        for i in range(0, len(vals), cols):
            chunk = ", ".join(fmt.format(v & 0xFFFF_FFFF if "X" in fmt else v) for v in vals[i : i + cols])
            lines.append(f"    {chunk},")
        lines.append("};")
        return "\n".join(lines)

    sections: list[str] = []
    for prefix, bm in [("CWRU", res_cwru), ("UCI", res_uci), ("FSDD", res_fsdd)]:
        d = bm["_fpga"]
        n_s = len(d["y"])
        act_w = [w for row in d["x_q"] for w in pack_words(row.tolist(), total_words=16)]
        w1_w = [w for row in d["w1_q"] for w in pack_words(row.tolist(), total_words=16)]
        w2_w = [w for row in d["w2_q"] for w in pack_words(row.tolist(), total_words=4)]
        exp_l2 = [int(v) for row in d["l2_m0"] for v in row]
        exp_l1_s0 = [int(v) for v in d["l1_m0"][0]]
        lbls = [int(v) for v in d["y"]]

        sections.append(f"""/* --- {bm['title']} ({n_s} held-out real samples, HW M0 test={bm['accuracy']['hw_bit_exact_ppu_mode0_pct']}%) --- */
#define {prefix}_SAMPLES     {n_s}U
#define {prefix}_L1_SHIFT    {d['sh_m0_l1']}U
#define {prefix}_L2_SHIFT    {d['sh_m0_l2']}U
#define {prefix}_EXP_CORRECT {bm['accuracy']['fpga_batch_hw_m0_correct']}U

{fmt_c("uint32_t", f"{prefix}_ACT_WORDS", act_w, "0x{:08X}U")}
{fmt_c("uint32_t", f"{prefix}_W1_WORDS", w1_w, "0x{:08X}U")}
{fmt_c("int32_t",  f"{prefix}_B1", [int(v) for v in d["b1_q"]], "{}")}
{fmt_c("int8_t",   f"{prefix}_S0_L1_EXP", exp_l1_s0, "{}")}
{fmt_c("uint32_t", f"{prefix}_W2_WORDS", w2_w, "0x{:08X}U")}
{fmt_c("int32_t",  f"{prefix}_B2", [int(v) for v in d["b2_q"]], "{}")}
{fmt_c("int8_t",   f"{prefix}_EXP_LOGITS", exp_l2, "{}", cols=10)}
{fmt_c("uint8_t",  f"{prefix}_LABELS", lbls, "{}", cols=10)}
""")

    hdr = f"""/* Auto-generated by ml/train_export_int8.py --sync-firmware (DO NOT EDIT BY HAND)
 * Tri-Modality Real Public Datasets for Sipeed Tang Nano 4K (Hard ARM EMCU + npu_p2_simd4_ppu):
 *   1. CWRU 12 kHz Bearing Vibration (20 held-out samples, 2/class, 64->16->10)
 *   2. UCI Handwritten Digits        (20 held-out samples, 2/class, 64->16->10)
 *   3. FSDD 8 kHz Spoken Audio       (20 held-out samples, 2/class, 64->16->10)
 * Total: 3 real PyTorch QAT INT8 models + 60 real held-out inferences (600 bit-exact logits) in <13 KB FLASH!
 */
#ifndef MLP_MODEL_DATA_H
#define MLP_MODEL_DATA_H

#include <stdint.h>

#define MLP_L1_IN_WORDS   16U
#define MLP_L1_OUT_NEUR   16U
#define MLP_L2_IN_WORDS   4U
#define MLP_L2_OUT_CLASS  10U

""" + "\n".join(sections) + "\n#endif /* MLP_MODEL_DATA_H */\n"

    out_hdr = ROOT / "firmware/emcu_npu_p2/mlp_model_data.h"
    out_hdr.write_text(hdr, encoding="utf-8")

    # Export matching CWRU Sample 0 vectors for tb/tb_emcu_npu_p2.v (mirrors Suite 3 over APB2)
    d = res_cwru["_fpga"]
    tb_dir = ROOT / "tb"
    s0_act = pack_words(d["x_q"][0].tolist(), total_words=16)
    w1_w = [w for row in d["w1_q"] for w in pack_words(row.tolist(), total_words=16)]
    w2_w = [w for row in d["w2_q"] for w in pack_words(row.tolist(), total_words=4)]
    meta = [d["sh_m0_l1"], d["sh_m0_l2"], int(d["preds_m0"][0]), int(d["y"][0])]
    hex_map = {
        "vectors_emcu_meta.hex":    (meta, "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l1_act.hex":  (s0_act, "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l1_wt.hex":   (w1_w, "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l1_bias.hex": ([int(v) for v in d["b1_q"]], "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l1_exp.hex":  ([int(v) for v in d["l1_m0"][0]], "{:02x}", 0xFF),
        "vectors_emcu_l2_wt.hex":   (w2_w, "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l2_bias.hex": ([int(v) for v in d["b2_q"]], "{:08x}", 0xFFFF_FFFF),
        "vectors_emcu_l2_exp.hex":  ([int(v) for v in d["l2_m0"][0]], "{:02x}", 0xFF),
    }
    for fname, (vals, fmt, mask) in hex_map.items():
        (tb_dir / fname).write_text("\n".join(fmt.format(v & mask) for v in vals) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train & export 3 real public PyTorch QAT INT8 MLPs")
    parser.add_argument("--sync-firmware", action="store_true", help="Write 60-sample tri-modality firmware/emcu_npu_p2/mlp_model_data.h")
    args = parser.parse_args()

    manifest = json.loads((DATA_DIR / "DATASET_MANIFEST.json").read_text(encoding="utf-8"))

    X_u_tr, X_u_te, y_u_tr, y_u_te, u_names = load_uci_digits_local(seed=42)
    res_uci = train_and_export_benchmark(
        tag="digits",
        title="UCI Optical Recognition of Handwritten Digits (8x8 Real)",
        modality="optical_vision",
        split_note="Stratified 80/20 split (1,437 train / 360 held-out test, train-only quant calibration)",
        X_tr=X_u_tr, X_te=X_u_te, y_tr=y_u_tr, y_te=y_u_te, class_names=u_names,
        epochs_fp32=180, epochs_qat=60,
    )

    X_c_tr, X_c_te, y_c_tr, y_c_te, c_names, cwru_spectra = load_cwru_local()
    res_cwru = train_and_export_benchmark(
        tag="cwru",
        title="CWRU 12 kHz Drive-End Bearing Fault Vibration (64-Bin Log-FFT)",
        modality="industrial_vibration",
        split_note="Strict chronological block split per .mat recording (first 75% train, 1,024-sample guard gap, final 25% test; non-overlapping 128-sample Hann frames)",
        X_tr=X_c_tr, X_te=X_c_te, y_tr=y_c_tr, y_te=y_c_te, class_names=c_names,
        epochs_fp32=120, epochs_qat=50,
    )

    X_f_tr, X_f_te, y_f_tr, y_f_te, f_names, fsdd_spec = load_fsdd_local(seed=42)
    res_fsdd = train_and_export_benchmark(
        tag="fsdd",
        title="FSDD 8 kHz Real Human Spoken Digits (8x8 Log-Mel Spectrogram)",
        modality="human_speech_audio",
        split_note="Strict per-speaker stratified 80/20 recording split (2,400 train .wav / 600 held-out test .wav, zero shared audio files)",
        X_tr=X_f_tr, X_te=X_f_te, y_tr=y_f_tr, y_te=y_f_te, class_names=f_names,
        epochs_fp32=220, epochs_qat=80,
    )

    fig_path = save_diagnostics_figure(res_uci, res_cwru, res_fsdd, cwru_spectra, fsdd_spec)
    if args.sync_firmware:
        export_fpga_tri_modality_header(res_cwru, res_uci, res_fsdd)

    # Gate checks
    assert res_uci["accuracy"]["fp32_test_pct"] >= 92.0
    assert res_cwru["accuracy"]["fp32_test_pct"] >= 92.0
    assert res_fsdd["accuracy"]["fp32_test_pct"] >= 86.0
    for bm in (res_uci, res_cwru, res_fsdd):
        assert bm["accuracy"]["drop_fp32_to_hw_m1_pct"] <= 1.8, f"{bm['tag']} M1 drop too high: {bm['accuracy']}"

    report = {
        "framework": f"PyTorch {torch.__version__} (QAT/STE -> TFLite-compatible Symmetric INT8)",
        "hardware_golden_ref": "tb/golden_p2.py (npu_p2_simd4_ppu PPU_MODE=1 & PPU_MODE=0)",
        "dataset_manifest_path": "data/DATASET_MANIFEST.json",
        "diagnostics_figure": str(fig_path.relative_to(ROOT)).replace("\\", "/"),
        "all_datasets_real_physical": True,
        "benchmarks": {
            "uci_digits_64_16_10": {k: v for k, v in res_uci.items() if k != "_fpga"},
            "cwru_bearing_12khz_64_16_10": {k: v for k, v in res_cwru.items() if k != "_fpga"},
            "fsdd_spoken_audio_64_16_10": {k: v for k, v in res_fsdd.items() if k != "_fpga"},
        },
        "provenance_summary": {
            "uci_sha256": manifest["datasets"]["uci_digits"]["sha256"],
            "cwru_mat_count": len(manifest["datasets"]["cwru_bearing_12khz"]["files"]),
            "fsdd_wav_count": manifest["datasets"]["fsdd_spoken_audio"]["recordings"],
            "fsdd_index_sha256": manifest["datasets"]["fsdd_spoken_audio"]["recordings_index_sha256"],
        },
    }
    report_path = ROOT / "results/p2_simd4/ml_int8_report.json"
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    for name, bm in report["benchmarks"].items():
        a = bm["accuracy"]
        print(
            f"ML_REAL_OK {name}: train={bm['dataset']['train_samples']} test={bm['dataset']['test_samples']} | "
            f"FP32={a['fp32_test_pct']}% QAT={a['pytorch_qat_fake_quant_pct']}% "
            f"HW_M1={a['hw_bit_exact_ppu_mode1_pct']}% (drop={a['drop_fp32_to_hw_m1_pct']}%) "
            f"HW_M0={a['hw_bit_exact_ppu_mode0_pct']}% | "
            f"FPGA_20={a['fpga_batch_hw_m0_correct']}/20"
        )


if __name__ == "__main__":
    main()
