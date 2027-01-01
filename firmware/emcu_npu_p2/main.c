/* Bare-Metal ARM Cortex-M3 Tri-Modality Edge-AI Firmware for Sipeed Tang Nano 4K (GW1NSR-LV4C)
 * Hardware: Hard EMCU (27 MHz) + APB2-to-Wishbone + npu_p2_simd4_ppu (4-Lane SIMD + PPU Lite)
 *
 * 5 Boot Verification Suites (60 Real Held-Out Test Samples across 3 Physical Modalities):
 *   Suite 1: 8 KB SRAM integrity + APB2 ID_REG ("NPU2") + ECHO_REG (~X) + NPU PHASE_ID (0x0204)
 *   Suite 2: 4 exact Phase 0 yekvo8 parity workloads (56, 1110, 0, 65153) via NPU
 *   Suite 3: Real CWRU 12 kHz Bearing Vibration (20 held-out samples, 2/class, 64->16->10)
 *            + ARM Cortex-M3 SW baseline cycle benchmark via SysTick (SW == NPU bit-exact!)
 *   Suite 4: Real UCI Handwritten Digits        (20 held-out samples, 2/class, 64->16->10)
 *   Suite 5: Real FSDD 8 kHz Spoken Audio       (20 held-out samples, 2/class, 64->16->10)
 *
 * Standalone Pin 10 User LED near HDMI (active-high: 1=ON; LED near USB-C is PWR):
 *   - Solid ON          : ALL 5 SUITES + 60/60 REAL INFERENCES (600/600 LOGITS) PASS BIT-EXACT!
 *   - Slow blink (~1Hz) : Suites 1-2 PASS, Suite 3/4/5 ML mismatch
 *   - Fast blink (~8Hz) : Suite 1-2 Bus/SRAM/YEKVO FAIL
 *   - Button key[1] (Pin 15): Re-run all 5 suites live + optional UART0 Pin 44 telemetry
 */

#include <stdint.h>
#include "npu_driver.h"
#include "mlp_model_data.h"

static volatile uint32_t g_sram_probe[16];
static volatile uint32_t g_cwru_ok   = 0U;
static volatile uint32_t g_uci_ok    = 0U;
static volatile uint32_t g_fsdd_ok   = 0U;
static volatile uint32_t g_l1_npu_c  = 0U;
static volatile uint32_t g_l1_sw_c   = 0U;

static void busy_delay(uint32_t iters) {
    for (volatile uint32_t i = 0U; i < iters; ++i) {
        __asm__ volatile ("nop");
    }
}

static int32_t rne_rshift_sw(int32_t v, uint32_t sh) {
    if (sh == 0U) {
        return v;
    }
    int32_t q = v >> sh;
    uint32_t half = 1U << (sh - 1U);
    uint32_t rem = ((uint32_t)v) & ((1U << sh) - 1U);
    if (rem > half || (rem == half && (q & 1) != 0)) {
        q += 1;
    }
    return q;
}

static int8_t clamp_s8_sw(int32_t v) {
    if (v > 127) {
        return 127;
    }
    if (v < -128) {
        return -128;
    }
    return (int8_t)v;
}

/* Pure ARM Cortex-M3 software baseline for Layer 1 (64 -> 16) to measure real NPU speedup */
static uint32_t run_sw_l1_baseline(const uint32_t *act_w, const uint32_t *wt_w,
                                   const int32_t *bias, uint32_t shift,
                                   int8_t out_sw[MLP_L1_OUT_NEUR]) {
    SYST_CSR = 0U;
    SYST_RVR = 0x00FFFFFFU;
    SYST_CVR = 0U;
    SYST_CSR = 5U;
    uint32_t t0 = SYST_CVR;

    for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
        int32_t acc = 0;
        const uint32_t wt_off = n * MLP_L1_IN_WORDS;
        for (uint32_t w = 0U; w < MLP_L1_IN_WORDS; ++w) {
            uint32_t aw = act_w[w];
            uint32_t ww = wt_w[wt_off + w];
            acc += (int32_t)(int8_t)(aw & 0xFFU)         * (int32_t)(int8_t)(ww & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 8) & 0xFFU)  * (int32_t)(int8_t)((ww >> 8) & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 16) & 0xFFU) * (int32_t)(int8_t)((ww >> 16) & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 24) & 0xFFU) * (int32_t)(int8_t)((ww >> 24) & 0xFFU);
        }
        int32_t v = acc + bias[n];
        if (v < 0) {
            v = 0;
        }
        out_sw[n] = clamp_s8_sw(rne_rshift_sw(v, shift));
    }

    uint32_t t1 = SYST_CVR;
    SYST_CSR = 0U;
    return (t0 >= t1) ? (t0 - t1) : (t0 + (0x01000000U - t1));
}

static int suite1_bus_and_sram(void) {
    for (uint32_t i = 0U; i < 16U; ++i) {
        g_sram_probe[i] = 0xA55A1234U ^ (i * 0x01010101U);
    }
    for (uint32_t i = 0U; i < 16U; ++i) {
        if (g_sram_probe[i] != (0xA55A1234U ^ (i * 0x01010101U))) {
            return 0;
        }
    }
    if (DIAG_ID_REG != DIAG_EXPECTED_ID) {
        return 0;
    }
    const uint32_t probe = 0xCAFEBABEU;
    DIAG_ECHO_REG = probe;
    if (DIAG_ECHO_REG != (~probe)) {
        return 0;
    }
    if ((NPU_STATUS >> 16) != 0x0204U) {
        return 0;
    }
    return 1;
}

static int suite2_yekvo_parity(void) {
    static const uint32_t act[4] = {0x00040302U, 0x0000FFC8U, 0x00000000U, 0x00FF017FU};
    static const uint32_t wt[4]  = {0x00070605U, 0x00000203U, 0x000000FFU, 0x00FF0101U};
    static const uint32_t exp[4] = {56U, 1110U, 0U, 65153U};

    NPU_BIAS_VAL = 0U;
    NPU_CFG_PPU  = 0U;
    NPU_CFG_DIM  = 0x04010001U;
    for (uint32_t i = 0U; i < 4U; ++i) {
        NPU_ACT_BASE[0] = act[i];
        NPU_WT_BASE[0]  = wt[i];
        NPU_CTRL        = NPU_CTRL_UNSIGNED | NPU_CTRL_CLR_ACC | NPU_CTRL_START;
        if (!npu_wait_done(0)) {
            return 0;
        }
        if (NPU_ACC_OUT != exp[i]) {
            return 0;
        }
    }
    return 1;
}

static int run_npu_fc_layer(const uint32_t *act_words, uint32_t in_words,
                            const uint32_t *wt_words, const int32_t *bias,
                            uint32_t out_n, uint32_t relu_en, uint32_t shift,
                            int8_t *out_i8, uint32_t *cyc_sum_out) {
    uint32_t cyc_sum = 0U;
    uint32_t cyc = 0U;

    for (uint32_t w = 0U; w < in_words; ++w) {
        NPU_ACT_BASE[w] = act_words[w];
    }
    NPU_CFG_DIM = 0x04010000U | in_words;

    for (uint32_t n = 0U; n < out_n; ++n) {
        const uint32_t wt_off = n * in_words;
        for (uint32_t w = 0U; w < in_words; ++w) {
            NPU_WT_BASE[w] = wt_words[wt_off + w];
        }
        NPU_BIAS_VAL = (uint32_t)bias[n];
        NPU_CFG_PPU  = npu_pack_cfg_ppu(relu_en, 1U, shift, 0, n);
        NPU_CTRL     = NPU_CTRL_CLR_ACC | NPU_CTRL_START;
        if (!npu_wait_done(&cyc)) {
            return 0;
        }
        cyc_sum += cyc;
    }

    for (uint32_t n = 0U; n < out_n; ++n) {
        out_i8[n] = (int8_t)(NPU_OUTBUF_BASE[n] & 0xFFU);
    }
    if (cyc_sum_out != 0) {
        *cyc_sum_out = cyc_sum;
    }
    return 1;
}

/* Shared 2-layer batch verifier for all 3 real modalities (20 samples x 10 logits = 200 bit-exact checks each) */
static int run_model_batch(uint32_t n_samples, const uint32_t *act_all,
                           const uint32_t *w1, const int32_t *b1, uint32_t sh1,
                           const int8_t *s0_l1_exp,
                           const uint32_t *w2, const int32_t *b2, uint32_t sh2,
                           const int8_t *exp_logits, const uint8_t *labels,
                           int run_sw_bench, uint32_t *correct_out) {
    int8_t l1_out[MLP_L1_OUT_NEUR];
    int8_t l1_sw[MLP_L1_OUT_NEUR];
    int8_t l2_out[MLP_L2_OUT_CLASS];
    uint32_t l2_act[MLP_L2_IN_WORDS];
    uint32_t correct = 0U;
    uint32_t l1_cyc = 0U;

    for (uint32_t s = 0U; s < n_samples; ++s) {
        const uint32_t *s_act = &act_all[s * MLP_L1_IN_WORDS];
        if (!run_npu_fc_layer(s_act, MLP_L1_IN_WORDS, w1, b1, MLP_L1_OUT_NEUR, 1U, sh1, l1_out, &l1_cyc)) {
            return 0;
        }
        if (s == 0U) {
            for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
                if (l1_out[n] != s0_l1_exp[n]) {
                    return 0;
                }
            }
            if (run_sw_bench) {
                g_l1_npu_c = l1_cyc;
                g_l1_sw_c  = run_sw_l1_baseline(s_act, w1, b1, sh1, l1_sw);
                for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
                    if (l1_sw[n] != l1_out[n]) {
                        return 0;
                    }
                }
            }
        }

        for (uint32_t w = 0U; w < MLP_L2_IN_WORDS; ++w) {
            l2_act[w] = ((uint32_t)(uint8_t)l1_out[w * 4U + 0U]) |
                        (((uint32_t)(uint8_t)l1_out[w * 4U + 1U]) << 8) |
                        (((uint32_t)(uint8_t)l1_out[w * 4U + 2U]) << 16) |
                        (((uint32_t)(uint8_t)l1_out[w * 4U + 3U]) << 24);
        }
        if (!run_npu_fc_layer(l2_act, MLP_L2_IN_WORDS, w2, b2, MLP_L2_OUT_CLASS, 0U, sh2, l2_out, 0)) {
            return 0;
        }

        uint32_t best_cls = 0U;
        int8_t best_val = -128;
        const int8_t *s_exp = &exp_logits[s * MLP_L2_OUT_CLASS];
        for (uint32_t c = 0U; c < MLP_L2_OUT_CLASS; ++c) {
            if (l2_out[c] != s_exp[c]) {
                return 0;
            }
            if (c == 0U || l2_out[c] > best_val) {
                best_val = l2_out[c];
                best_cls = c;
            }
        }
        if (best_cls == (uint32_t)labels[s]) {
            correct += 1U;
        }
    }
    *correct_out = correct;
    return 1;
}

static int run_all_suites_and_log(void) {
    uart0_puts("\r\n=== Tang Nano 4K EMCU + npu_p2_simd4_ppu (60-Sample Tri-Modality Real ML) ===\r\n");

    if (!suite1_bus_and_sram() || !suite2_yekvo_parity()) {
        uart0_puts("STATUS: FAIL (Suite 1/2 Bus or YEKVO)\r\n");
        return 0;
    }

    uint32_t c_ok = 0U, u_ok = 0U, f_ok = 0U;
    int ok3 = run_model_batch(CWRU_SAMPLES, CWRU_ACT_WORDS, CWRU_W1_WORDS, CWRU_B1, CWRU_L1_SHIFT,
                              CWRU_S0_L1_EXP, CWRU_W2_WORDS, CWRU_B2, CWRU_L2_SHIFT,
                              CWRU_EXP_LOGITS, CWRU_LABELS, 1, &c_ok);
    int ok4 = run_model_batch(UCI_SAMPLES, UCI_ACT_WORDS, UCI_W1_WORDS, UCI_B1, UCI_L1_SHIFT,
                              UCI_S0_L1_EXP, UCI_W2_WORDS, UCI_B2, UCI_L2_SHIFT,
                              UCI_EXP_LOGITS, UCI_LABELS, 0, &u_ok);
    int ok5 = run_model_batch(FSDD_SAMPLES, FSDD_ACT_WORDS, FSDD_W1_WORDS, FSDD_B1, FSDD_L1_SHIFT,
                              FSDD_S0_L1_EXP, FSDD_W2_WORDS, FSDD_B2, FSDD_L2_SHIFT,
                              FSDD_EXP_LOGITS, FSDD_LABELS, 0, &f_ok);

    g_cwru_ok = c_ok;
    g_uci_ok  = u_ok;
    g_fsdd_ok = f_ok;

    if (ok3 && ok4 && ok5 && (c_ok == CWRU_EXP_CORRECT) && (u_ok == UCI_EXP_CORRECT) && (f_ok == FSDD_EXP_CORRECT)) {
        uart0_puts("STATUS: ALL PASS (5/5 Suites, 60/60 Real Bit-Exact, 600/600 Logits)\r\n");
        uart0_puts("CWRU="); uart0_put_i32((int32_t)c_ok); uart0_puts("/20 UCI=");
        uart0_put_i32((int32_t)u_ok); uart0_puts("/20 FSDD=");
        uart0_put_i32((int32_t)f_ok); uart0_puts("/20 L1_NPU_CYC=");
        uart0_put_i32((int32_t)g_l1_npu_c); uart0_puts(" L1_SW_CYC=");
        uart0_put_i32((int32_t)g_l1_sw_c); uart0_puts("\r\n");
        return 2;
    }

    uart0_puts("STATUS: PARTIAL (Suite 3/4/5 ML mismatch)\r\n");
    return 1;
}

int main(void) {
    uart0_init_115200();
    int res = run_all_suites_and_log();

    uint32_t led_state = 1U;
    uint32_t prev_btn1 = 1U;

    for (;;) {
        uint32_t btn1 = (DIAG_BTN_STAT >> 1) & 1U;
        if (prev_btn1 == 1U && btn1 == 0U) {
            DIAG_LED_CTRL = 0U; /* Brief blink off while re-executing 60 real inferences */
            busy_delay(200000U);
            res = run_all_suites_and_log();
        }
        prev_btn1 = btn1;

        if (res == 2) {
            DIAG_LED_CTRL = 1U; /* Solid ON = ALL 5 SUITES + 60/60 REAL BIT-EXACT PASS */
            busy_delay(100000U);
        } else if (res == 1) {
            led_state ^= 1U;
            DIAG_LED_CTRL = led_state;
            busy_delay(2200000U); /* ~1 Hz slow blink = ML mismatch */
        } else {
            led_state ^= 1U;
            DIAG_LED_CTRL = led_state;
            busy_delay(280000U);  /* ~8 Hz fast blink = bus/YEKVO fail */
        }
    }
}
