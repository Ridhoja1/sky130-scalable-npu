#!/usr/bin/env python3
"""Deterministic golden reference generator for Phase 1 npu_p1_mac32."""
import json
import random
from pathlib import Path

INT32_MAX = 0x7FFF_FFFF
INT32_MIN = -0x8000_0000


def clamp_int32(val: int) -> tuple[int, int]:
    if val > INT32_MAX:
        return INT32_MAX, 1
    if val < INT32_MIN:
        return INT32_MIN, 1
    return val, 0


def pack_words(byte_list: list[int], unsigned: bool) -> list[int]:
    """Pack up to 256 bytes into 64 little-endian 32-bit words (zero-padded)."""
    buf = [0] * 256
    for i, v in enumerate(byte_list[:256]):
        buf[i] = (v & 0xFF) if unsigned else (v & 0xFF)
    words = []
    for w in range(64):
        b0, b1, b2, b3 = buf[4 * w : 4 * w + 4]
        words.append((b3 << 24) | (b2 << 16) | (b1 << 8) | b0)
    return words


def compute_golden(x: list[int], w: list[int], k_len: int, unsigned: bool) -> tuple[int, int]:
    eff_k = min(k_len, 256)
    acc = 0
    sat = 0
    for i in range(eff_k):
        a = x[i] if i < len(x) else 0
        b = w[i] if i < len(w) else 0
        if unsigned:
            a_v = a & 0xFF
            b_v = b & 0xFF
        else:
            a_v = ((a + 128) % 256) - 128
            b_v = ((b + 128) % 256) - 128
        acc, s = clamp_int32(acc + a_v * b_v)
        sat |= s
    return acc & 0xFFFF_FFFF, sat


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    tb_dir = root / "tb"
    res_dir = root / "results" / "p1_mac32"
    res_dir.mkdir(parents=True, exist_ok=True)

    rng = random.Random(42)
    cases = []

    # 1. Four exact Phase 0 yekvo8 unsigned workloads
    yekvo_workloads = [
        ("yekvo_w1", [2, 3, 4], [5, 6, 7], 3, 1),
        ("yekvo_w2", [200, 255], [3, 2], 2, 1),
        ("yekvo_w3", [0], [255], 1, 1),
        ("yekvo_w4", [127, 1, 255], [1, 1, 255], 3, 1),
    ]
    yekvo_summary = []
    for name, x, w, k, uns in yekvo_workloads:
        acc_u32, sat = compute_golden(x, w, k, bool(uns))
        cases.append((name, x, w, k, uns, 1, acc_u32, sat))
        yekvo_summary.append({
            "name": name,
            "k": k,
            "yekvo8_mod256": acc_u32 & 0xFF,
            "npu_p1_exact32": acc_u32,
            "overflow_eliminated": (acc_u32 != (acc_u32 & 0xFF)),
        })

    # 2. 100 randomized signed INT8 dot-products (K = 1..256)
    for idx in range(100):
        k = rng.randint(1, 256)
        x = [rng.randint(-128, 127) for _ in range(k)]
        w = [rng.randint(-128, 127) for _ in range(k)]
        acc_u32, sat = compute_golden(x, w, k, False)
        cases.append((f"rand_s8_{idx:03d}", x, w, k, 0, 1, acc_u32, sat))

    # 3. Review Focus edge cases (4 vectorized cases; 2 more directed in TB)
    # RF#1a: K_LEN = 0 -> ACC_OUT = 0, DONE cleanly
    cases.append(("edge_k0", [10, 20], [30, 40], 0, 0, 1, 0, 0))
    # RF#1b: K_LEN = 300 (> 256) -> clamped cleanly to 256
    x_clamp = [1] * 256
    w_clamp = [2] * 256
    acc_u32, sat = compute_golden(x_clamp, w_clamp, 300, False)
    cases.append(("edge_k300_clamp", x_clamp, w_clamp, 300, 0, 1, acc_u32, sat))
    # RF#2a: Signed extreme -128 * -128 * 256 = +4,194,304
    x_smin = [-128] * 256
    w_smin = [-128] * 256
    acc_u32, sat = compute_golden(x_smin, w_smin, 256, False)
    cases.append(("edge_signed_min_sq", x_smin, w_smin, 256, 0, 1, acc_u32, sat))
    # RF#2b: Unsigned extreme 255 * 255 * 256 = 16,646,400
    x_umax = [255] * 256
    w_umax = [255] * 256
    acc_u32, sat = compute_golden(x_umax, w_umax, 256, True)
    cases.append(("edge_unsigned_max_sq", x_umax, w_umax, 256, 1, 1, acc_u32, sat))

    assert len(cases) == 108, f"Expected 108 vectorized cases, got {len(cases)}"

    meta_lines = []
    act_lines = []
    wt_lines = []
    for _name, x, w, k, uns, clr, acc_u32, sat in cases:
        flags = (clr << 1) | uns
        meta_lines.append(f"{flags:08x}{k:08x}{acc_u32:08x}{sat:08x}")
        for word in pack_words(x, bool(uns)):
            act_lines.append(f"{word:08x}")
        for word in pack_words(w, bool(uns)):
            wt_lines.append(f"{word:08x}")

    (tb_dir / "vectors_p1_meta.hex").write_text("\n".join(meta_lines) + "\n", encoding="utf-8")
    (tb_dir / "vectors_p1_act.hex").write_text("\n".join(act_lines) + "\n", encoding="utf-8")
    (tb_dir / "vectors_p1_wt.hex").write_text("\n".join(wt_lines) + "\n", encoding="utf-8")

    summary = {
        "seed": 42,
        "vectorized_cases": len(cases),
        "directed_cases_in_tb": 2,
        "total_cases": len(cases) + 2,
        "yekvo8_parity_comparison": yekvo_summary,
    }
    (res_dir / "golden_p1_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"GOLDEN_P1_OK vectorized={len(cases)} total={len(cases) + 2}")


if __name__ == "__main__":
    main()
