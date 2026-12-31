#!/usr/bin/env python3
"""Deterministic golden reference generator for Phase 2 npu_p2_simd4_ppu.

Uses Python stdlib only (random.Random(42), zero numpy dependency).
Covers:
  - 4 exact Phase 0 yekvo8 unsigned parity workloads (56, 1110, 0, 65153)
  - 100 random signed 4-lane INT8 dot-products (K_WORDS = 1..128, up to 512 elems)
  - 16-neuron Quantized FC Layer (K_WORDS = 16 -> 64 inputs x 16 outputs),
    bit-exact for BOTH PPU_MODE=0 (Lite) and PPU_MODE=1 (Full TFLite M0 + per-ch bias)
  - 6 vectorized edge cases + 2 directed TB cases = 128 total cases (>= 126)
"""
from __future__ import annotations

import json
import random
from pathlib import Path

INT32_MAX = 0x7FFF_FFFF
INT32_MIN = -0x8000_0000
INT8_MAX = 127
INT8_MIN = -128
MAX_K_WORDS = 128


def to_s8(val: int) -> int:
    return ((val + 128) % 256) - 128


def to_s32(val: int) -> int:
    val &= 0xFFFF_FFFF
    return val - 0x1_0000_0000 if val >= 0x8000_0000 else val


def clamp_int32(val: int) -> tuple[int, int]:
    if val > INT32_MAX:
        return INT32_MAX, 1
    if val < INT32_MIN:
        return INT32_MIN, 1
    return val, 0


def clamp_int8(val: int) -> tuple[int, int]:
    if val > INT8_MAX:
        return INT8_MAX, 1
    if val < INT8_MIN:
        return INT8_MIN, 1
    return val, 0


def rne_rshift(val: int, shift: int) -> int:
    """Two's-complement round-to-nearest-even right shift matching npu_ppu.v."""
    if shift <= 0:
        return val
    quot = val >> shift  # Python arithmetic shift == floor(val / 2^shift)
    g = (val >> (shift - 1)) & 1
    if shift > 1:
        s = 1 if (val & ((1 << (shift - 1)) - 1)) != 0 else 0
    else:
        s = 0
    round_up = 1 if (g and (s or (quot & 1))) else 0
    return quot + round_up


def pack_words(byte_list: list[int], total_words: int = MAX_K_WORDS) -> list[int]:
    """Pack bytes into little-endian 32-bit words (zero-padded to total_words)."""
    buf = [0] * (total_words * 4)
    for i, v in enumerate(byte_list[: total_words * 4]):
        buf[i] = v & 0xFF
    words = []
    for w in range(total_words):
        b0, b1, b2, b3 = buf[4 * w : 4 * w + 4]
        words.append((b3 << 24) | (b2 << 16) | (b1 << 8) | b0)
    return words


def compute_mac_simd4(
    x: list[int], w: list[int], k_words: int, unsigned: bool
) -> tuple[int, int]:
    """Exact 4-lane word-level 33-bit saturating dot-product."""
    eff_kw = min(k_words, MAX_K_WORDS)
    x_words = pack_words(x, MAX_K_WORDS)
    w_words = pack_words(w, MAX_K_WORDS)
    acc = 0
    sat = 0
    for wi in range(eff_kw):
        xw = x_words[wi]
        ww = w_words[wi]
        lane_sum = 0
        for lane in range(4):
            xb = (xw >> (8 * lane)) & 0xFF
            wb = (ww >> (8 * lane)) & 0xFF
            if unsigned:
                av, bv = xb, wb
            else:
                av, bv = to_s8(xb), to_s8(wb)
            lane_sum += av * bv
        acc, s = clamp_int32(acc + lane_sum)
        sat |= s
    return acc, sat


def compute_ppu(
    acc_s32: int,
    bias_s32: int,
    relu_en: int,
    quant_en: int,
    shift_amt: int,
    zero_point_s8: int,
    mult_m0_u16: int,
    ppu_mode: int,
) -> tuple[int, int, int]:
    """Exact dual-mode PPU matching rtl/common/npu_ppu.v contract.

    Returns (out_int8_u8, out_raw32_u32, ppu_sat_flag).
    """
    biased, bias_sat = clamp_int32(acc_s32 + bias_s32)
    after_relu = 0 if (relu_en and biased < 0) else biased
    if quant_en == 0:
        q_val, q_sat = clamp_int8(after_relu)
    else:
        if ppu_mode == 0:
            sh = min(shift_amt & 0x3F, 31)
            rounded = rne_rshift(after_relu, sh)
        else:
            prod = after_relu * (mult_m0_u16 & 0xFFFF)
            sh = min(shift_amt & 0x3F, 47)
            rounded = rne_rshift(prod, sh)
        q_val, q_sat = clamp_int8(rounded + to_s8(zero_point_s8))
    return q_val & 0xFF, after_relu & 0xFFFF_FFFF, (bias_sat | q_sat)


def make_case(
    name: str,
    x: list[int],
    w: list[int],
    k_words: int,
    unsigned: int,
    clear_acc: int,
    relu_en: int,
    quant_en: int,
    shift_amt: int,
    zero_point: int,
    per_ch_bias_en: int,
    ch_idx: int,
    bias_val: int,
    mult_m0: int,
) -> dict:
    acc_s32, mac_sat = compute_mac_simd4(x, w, k_words, bool(unsigned))
    # Mode 0 always uses scalar bias_val; Mode 1 uses per-ch bias table (populated with bias_val at ch_idx)
    m0_int8, m0_raw32, m0_psat = compute_ppu(
        acc_s32, bias_val, relu_en, quant_en, shift_amt, zero_point, mult_m0, ppu_mode=0
    )
    m1_int8, m1_raw32, m1_psat = compute_ppu(
        acc_s32, bias_val, relu_en, quant_en, shift_amt, zero_point, mult_m0, ppu_mode=1
    )
    m0_outbuf = m0_int8 if quant_en else m0_raw32
    m1_outbuf = m1_int8 if quant_en else m1_raw32
    return {
        "name": name,
        "x": x,
        "w": w,
        "k_words": k_words,
        "unsigned": unsigned,
        "clear_acc": clear_acc,
        "relu_en": relu_en,
        "quant_en": quant_en,
        "shift_amt": shift_amt,
        "zero_point": to_s8(zero_point),
        "per_ch_bias_en": per_ch_bias_en,
        "ch_idx": ch_idx & 0xF,
        "bias_val": to_s32(bias_val),
        "mult_m0": mult_m0 & 0xFFFF,
        "acc_u32": acc_s32 & 0xFFFF_FFFF,
        "acc_s32": acc_s32,
        "mac_sat": mac_sat,
        "m0_int8": m0_int8,
        "m0_raw32": m0_raw32,
        "m0_sat": mac_sat | m0_psat,
        "m0_outbuf": m0_outbuf,
        "m1_int8": m1_int8,
        "m1_raw32": m1_raw32,
        "m1_sat": mac_sat | m1_psat,
        "m1_outbuf": m1_outbuf,
    }


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    tb_dir = root / "tb"
    res_dir = root / "results" / "p2_simd4"
    res_dir.mkdir(parents=True, exist_ok=True)

    rng = random.Random(42)
    cases: list[dict] = []

    # 1. Four exact Phase 0 yekvo8 unsigned parity workloads (K_WORDS=1)
    yekvo_workloads = [
        ("yekvo_w1", [2, 3, 4], [5, 6, 7]),
        ("yekvo_w2", [200, 255], [3, 2]),
        ("yekvo_w3", [0], [255]),
        ("yekvo_w4", [127, 1, 255], [1, 1, 255]),
    ]
    yekvo_summary = []
    for name, x, w in yekvo_workloads:
        c = make_case(
            name, x, w, k_words=1, unsigned=1, clear_acc=1,
            relu_en=0, quant_en=0, shift_amt=0, zero_point=0,
            per_ch_bias_en=0, ch_idx=0, bias_val=0, mult_m0=1,
        )
        cases.append(c)
        yekvo_summary.append({
            "name": name,
            "k_words": 1,
            "yekvo8_mod256": c["acc_u32"] & 0xFF,
            "npu_p2_exact32": c["acc_u32"],
            "overflow_eliminated": (c["acc_u32"] != (c["acc_u32"] & 0xFF)),
        })

    # 2. 100 randomized signed 4-lane INT8 dot-products (K_WORDS = 1..128)
    for idx in range(100):
        kw = rng.randint(1, MAX_K_WORDS)
        n_elem = kw * 4
        x = [rng.randint(-128, 127) for _ in range(n_elem)]
        w = [rng.randint(-128, 127) for _ in range(n_elem)]
        relu_en = rng.randint(0, 1)
        quant_en = rng.randint(0, 1)
        shift_amt = rng.randint(0, 31)
        zero_point = rng.randint(-128, 127)
        per_ch = rng.randint(0, 1)
        ch_idx = rng.randint(0, 15)
        bias_val = rng.randint(-200000, 200000)
        mult_m0 = rng.randint(1, 65535)
        cases.append(
            make_case(
                f"rand_s8_{idx:03d}", x, w, k_words=kw, unsigned=0, clear_acc=1,
                relu_en=relu_en, quant_en=quant_en, shift_amt=shift_amt,
                zero_point=zero_point, per_ch_bias_en=per_ch, ch_idx=ch_idx,
                bias_val=bias_val, mult_m0=mult_m0,
            )
        )

    # 3. 16-neuron Quantized FC Layer (K_WORDS = 16 -> 64 inputs x 16 outputs)
    # Fixed FC quantization parameters shared across the layer; per-channel bias in bank 3.
    fc_x = [rng.randint(-64, 63) for _ in range(64)]
    fc_m0 = 27307  # ~27307 / 2^21 ~= 0.01302 (representative TFLite fixed-point multiplier)
    fc_shift_m0 = 7
    fc_shift_m1 = 21
    fc_zp = -12
    fc_neurons = []
    for n in range(16):
        fc_w = [rng.randint(-64, 63) for _ in range(64)]
        # Mix negative, modest positive, and large positive biases to exercise ReLU, RNE, and sat
        if n == 0:
            fc_b = -50000  # forces ReLU clamp to 0 -> zp (-12)
        elif n == 1:
            fc_b = 350000  # forces positive INT8 saturation (+127)
        else:
            fc_b = rng.randint(-4000, 6000)
        c = make_case(
            f"fc_n{n:02d}", fc_x, fc_w, k_words=16, unsigned=0, clear_acc=1,
            relu_en=1, quant_en=1, shift_amt=fc_shift_m0, zero_point=fc_zp,
            per_ch_bias_en=1, ch_idx=n, bias_val=fc_b, mult_m0=fc_m0,
        )
        # Override Mode 1 with realistic TFLite shift=19 for full 32x16->49b->RNE path
        m1_i8, m1_r32, m1_ps = compute_ppu(
            c["acc_s32"], fc_b, 1, 1, fc_shift_m1, fc_zp, fc_m0, ppu_mode=1
        )
        c["m1_shift_override"] = fc_shift_m1
        c["m1_int8"] = m1_i8
        c["m1_raw32"] = m1_r32
        c["m1_sat"] = c["mac_sat"] | m1_ps
        c["m1_outbuf"] = m1_i8
        cases.append(c)
        fc_neurons.append({
            "neuron": n,
            "acc_s32": c["acc_s32"],
            "bias_s32": fc_b,
            "ppu_m0_out_s8": to_s8(c["m0_int8"]),
            "ppu_m1_out_s8": to_s8(c["m1_int8"]),
            "ppu_m0_raw32": to_s32(c["m0_raw32"]),
            "ppu_m1_raw32": to_s32(c["m1_raw32"]),
            "m0_sat": c["m0_sat"],
            "m1_sat": c["m1_sat"],
        })

    # 4. Six vectorized edge cases
    cases.append(make_case(
        "edge_k0", [10, 20, 30, 40], [5, 6, 7, 8], k_words=0, unsigned=0, clear_acc=1,
        relu_en=1, quant_en=0, shift_amt=0, zero_point=0, per_ch_bias_en=0, ch_idx=0,
        bias_val=100, mult_m0=1,
    ))
    cases.append(make_case(
        "edge_k150_clamp", [1] * 512, [2] * 512, k_words=150, unsigned=0, clear_acc=1,
        relu_en=0, quant_en=0, shift_amt=0, zero_point=0, per_ch_bias_en=0, ch_idx=1,
        bias_val=0, mult_m0=1,
    ))
    cases.append(make_case(
        "edge_signed_min_sq", [-128] * 512, [-128] * 512, k_words=128, unsigned=0, clear_acc=1,
        relu_en=0, quant_en=0, shift_amt=0, zero_point=0, per_ch_bias_en=0, ch_idx=2,
        bias_val=0, mult_m0=1,
    ))
    cases.append(make_case(
        "edge_unsigned_max_sq", [255] * 512, [255] * 512, k_words=128, unsigned=1, clear_acc=1,
        relu_en=0, quant_en=0, shift_amt=0, zero_point=0, per_ch_bias_en=0, ch_idx=3,
        bias_val=0, mult_m0=1,
    ))
    cases.append(make_case(
        "edge_bias_int32_sat", [25, 25, 25, 25], [1, 1, 1, 1], k_words=1, unsigned=0, clear_acc=1,
        relu_en=1, quant_en=0, shift_amt=0, zero_point=0, per_ch_bias_en=0, ch_idx=4,
        bias_val=INT32_MAX, mult_m0=1,
    ))
    cases.append(make_case(
        "edge_neg_relu_off_rne", [-3, -2, -1, 0, -1, -1, -1, -1], [1] * 8,
        k_words=2, unsigned=0, clear_acc=1, relu_en=0, quant_en=1,
        shift_amt=2, zero_point=-10, per_ch_bias_en=1, ch_idx=5,
        bias_val=0, mult_m0=4,
    ))

    # Sanity assertions
    assert len(cases) == 126, f"Expected 126 vectorized cases, got {len(cases)}"
    # Verify exact FC shift override works cleanly in both meta hex & TB
    meta_lines = []
    act_lines = []
    wt_lines = []
    for c in cases:
        # Pack CFG_DIM, CFG_PPU (M0), CFG_PPU (M1), BIAS, M0_MULT, EXP_ACC, M0_EXP, M1_EXP
        # 8 words (256 bits) per case:
        # [255:224] word0: {8'd0, m1_shift[5:0], flags_sat_unused, clear_acc, unsigned, k_words[15:0]}
        # [223:192] word1: cfg_ppu_m0 ({11'd0, ch_idx[3:0], per_ch, zp[7:0], shift[5:0], quant, relu})
        # [191:160] word2: {16'd0, mult_m0[15:0]}
        # [159:128] word3: bias_val[31:0]
        # [127:96]  word4: exp_acc[31:0]
        # [95:64]   word5: exp_m0_raw32[31:0]
        # [63:32]   word6: {14'd0, m1_sat, m0_sat, m1_int8[7:0], m0_int8[7:0]}
        # [31:0]    word7: exp_m1_raw32[31:0]
        m1_sh = c.get("m1_shift_override", c["shift_amt"])
        w0 = ((m1_sh & 0x3F) << 24) | ((c["clear_acc"] & 1) << 17) | ((c["unsigned"] & 1) << 16) | (c["k_words"] & 0xFFFF)
        w1 = (
            ((c["ch_idx"] & 0xF) << 17)
            | ((c["per_ch_bias_en"] & 1) << 16)
            | ((c["zero_point"] & 0xFF) << 8)
            | ((c["shift_amt"] & 0x3F) << 2)
            | ((c["quant_en"] & 1) << 1)
            | (c["relu_en"] & 1)
        )
        w2 = c["mult_m0"] & 0xFFFF
        w3 = c["bias_val"] & 0xFFFF_FFFF
        w4 = c["acc_u32"] & 0xFFFF_FFFF
        w5 = c["m0_raw32"] & 0xFFFF_FFFF
        w6 = ((c["m1_sat"] & 1) << 17) | ((c["m0_sat"] & 1) << 16) | ((c["m1_int8"] & 0xFF) << 8) | (c["m0_int8"] & 0xFF)
        w7 = c["m1_raw32"] & 0xFFFF_FFFF
        meta_lines.append(f"{w0:08x}{w1:08x}{w2:08x}{w3:08x}{w4:08x}{w5:08x}{w6:08x}{w7:08x}")
        for word in pack_words(c["x"], MAX_K_WORDS):
            act_lines.append(f"{word:08x}")
        for word in pack_words(c["w"], MAX_K_WORDS):
            wt_lines.append(f"{word:08x}")

    (tb_dir / "vectors_p2_meta.hex").write_text("\n".join(meta_lines) + "\n", encoding="utf-8")
    (tb_dir / "vectors_p2_act.hex").write_text("\n".join(act_lines) + "\n", encoding="utf-8")
    (tb_dir / "vectors_p2_wt.hex").write_text("\n".join(wt_lines) + "\n", encoding="utf-8")

    # Separate FC bias hex (16 words) for direct bank-3 preload verification
    fc_bias_lines = [f"{(n['bias_s32'] & 0xFFFF_FFFF):08x}" for n in fc_neurons]
    (tb_dir / "vectors_p2_fc_bias.hex").write_text("\n".join(fc_bias_lines) + "\n", encoding="utf-8")

    summary = {
        "seed": 42,
        "vectorized_cases": len(cases),
        "directed_cases_in_tb": 2,
        "total_cases": len(cases) + 2,
        "max_k_words": MAX_K_WORDS,
        "max_elems": MAX_K_WORDS * 4,
        "yekvo8_parity_comparison": yekvo_summary,
        "fc_layer_config": {
            "k_words": 16,
            "inputs": 64,
            "outputs": 16,
            "relu_en": 1,
            "quant_en": 1,
            "zero_point": fc_zp,
            "ppu_mode0_shift": fc_shift_m0,
            "ppu_mode1_shift": fc_shift_m1,
            "ppu_mode1_mult_m0": fc_m0,
        },
        "fc_layer_16_neurons": fc_neurons,
    }
    (res_dir / "golden_p2_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"GOLDEN_P2_OK vectorized={len(cases)} total={len(cases) + 2}")


if __name__ == "__main__":
    main()
