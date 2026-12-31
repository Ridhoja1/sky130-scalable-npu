/* Bare-Metal ARM Cortex-M3 Edge-AI Firmware for Sipeed Tang Nano 4K (GW1NSR-LV4C)
 * Hardware: Hard EMCU (27 MHz) + APB2-to-Wishbone + npu_p2_simd4_ppu (4-Lane SIMD + PPU Lite)
 *
 * Boot Self-Test & Real Edge-AI Inference Suites:
 *   Suite 1: 8 KB SRAM integrity + APB2 ID_REG ("NPU2") + ECHO_REG (~X) + NPU PHASE_ID (0x0204)
 *   Suite 2: 4 exact Phase 0 yekvo8 parity workloads (56, 1110, 0, 65153) via NPU
 *   Suite 3: Layer 1 Quantized FC (64 -> 16, bit-exact with tb/golden_p2.py PPU_MODE=0)
 *   Suite 4: Layer 2 Chained Classifier (16 -> 8, consuming Layer 1 out_buf[0..15])
 *            + Hardware CYCLE_CNT vs Cortex-M3 software baseline cycle measurement
 *
 * Standalone Pin 10 LED Indicator (zero external USB-TTL required):
 *   - Solid ON          : ALL 4 SUITES PASS BIT-EXACT (real 2-layer MLP verified!)
 *   - Slow blink (~1Hz) : Suites 1-2 PASS, Suite 3-4 MLP mismatch
 *   - Fast blink (~8Hz) : Suite 1-2 Bus/SRAM/YEKVO FAIL
 *   - Button key[1] (Pin 15): Re-run all 4 suites + reprint optional UART0 Pin 44 telemetry
 */

#include <stdint.h>
#include "npu_driver.h"
#include "mlp_model_data.h"

static volatile uint32_t g_sram_probe[16];
static volatile uint32_t g_last_l1_npu_cyc = 0U;
static volatile uint32_t g_last_l2_npu_cyc = 0U;
static volatile uint32_t g_last_sw_cyc     = 0U;
static volatile uint32_t g_last_pred_cls   = 0U;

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

/* Pure Cortex-M3 software baseline for Layer 1 (64 -> 16) to measure real speedup */
static uint32_t run_sw_l1_baseline(int8_t out_sw[MLP_L1_OUT_NEUR]) {
    SYST_CSR = 0U;
    SYST_RVR = 0x00FFFFFFU;
    SYST_CVR = 0U;
    SYST_CSR = 5U; /* Enable + Processor Clock */
    uint32_t t0 = SYST_CVR;

    for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
        int32_t acc = 0;
        const uint32_t wt_off = n * MLP_L1_IN_WORDS;
        for (uint32_t w = 0U; w < MLP_L1_IN_WORDS; ++w) {
            uint32_t aw = MLP_L1_ACT_WORDS[w];
            uint32_t ww = MLP_L1_WT_WORDS[wt_off + w];
            acc += (int32_t)(int8_t)(aw & 0xFFU)         * (int32_t)(int8_t)(ww & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 8) & 0xFFU)  * (int32_t)(int8_t)((ww >> 8) & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 16) & 0xFFU) * (int32_t)(int8_t)((ww >> 16) & 0xFFU);
            acc += (int32_t)(int8_t)((aw >> 24) & 0xFFU) * (int32_t)(int8_t)((ww >> 24) & 0xFFU);
        }
        int32_t v = acc + MLP_L1_BIAS[n];
        if (v < 0) {
            v = 0;
        }
        v = rne_rshift_sw(v, MLP_L1_SHIFT) + MLP_L1_ZP;
        out_sw[n] = clamp_s8_sw(v);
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
    NPU_CFG_DIM  = 0x04010001U; /* K_WORDS=1 */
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
                            uint32_t out_n, uint32_t relu_en, uint32_t shift, int8_t zp,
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
        NPU_CFG_PPU  = npu_pack_cfg_ppu(relu_en, 1U, shift, zp, n);
        NPU_CTRL     = NPU_CTRL_CLR_ACC | NPU_CTRL_START;
        if (!npu_wait_done(&cyc)) {
            return 0;
        }
        cyc_sum += cyc;
    }

    for (uint32_t n = 0U; n < out_n; ++n) {
        out_i8[n] = (int8_t)(NPU_OUTBUF_BASE[n] & 0xFFU);
    }
    *cyc_sum_out = cyc_sum;
    return 1;
}

static int suite3_and_4_mlp_2layer(void) {
    int8_t l1_out[MLP_L1_OUT_NEUR];
    int8_t l1_sw[MLP_L1_OUT_NEUR];
    int8_t l2_out[MLP_L2_OUT_CLASS];
    uint32_t l2_act_words[MLP_L2_IN_WORDS];
    uint32_t l1_cyc_sum = 0U;
    uint32_t l2_cyc_sum = 0U;

    /* Layer 1 (64 -> 16) */
    if (!run_npu_fc_layer(MLP_L1_ACT_WORDS, MLP_L1_IN_WORDS, MLP_L1_WT_WORDS, MLP_L1_BIAS,
                          MLP_L1_OUT_NEUR, 1U, MLP_L1_SHIFT, (int8_t)MLP_L1_ZP,
                          l1_out, &l1_cyc_sum)) {
        return 0;
    }
    for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
        if (l1_out[n] != MLP_L1_EXP_OUT[n]) {
            return 0;
        }
    }

    /* Compare against Cortex-M3 SW baseline (proves both bit-exactness & NPU cycle speedup) */
    g_last_sw_cyc = run_sw_l1_baseline(l1_sw);
    for (uint32_t n = 0U; n < MLP_L1_OUT_NEUR; ++n) {
        if (l1_sw[n] != l1_out[n]) {
            return 0;
        }
    }

    /* Layer 2 (16 -> 8): pack Layer 1 outputs into 4 activation words (chaining!) */
    for (uint32_t w = 0U; w < MLP_L2_IN_WORDS; ++w) {
        l2_act_words[w] = ((uint32_t)(uint8_t)l1_out[w * 4U + 0U]) |
                          (((uint32_t)(uint8_t)l1_out[w * 4U + 1U]) << 8) |
                          (((uint32_t)(uint8_t)l1_out[w * 4U + 2U]) << 16) |
                          (((uint32_t)(uint8_t)l1_out[w * 4U + 3U]) << 24);
    }
    if (!run_npu_fc_layer(l2_act_words, MLP_L2_IN_WORDS, MLP_L2_WT_WORDS, MLP_L2_BIAS,
                          MLP_L2_OUT_CLASS, 0U, MLP_L2_SHIFT, (int8_t)MLP_L2_ZP,
                          l2_out, &l2_cyc_sum)) {
        return 0;
    }

    uint32_t best_cls = 0U;
    int8_t best_val = -128;
    for (uint32_t c = 0U; c < MLP_L2_OUT_CLASS; ++c) {
        if (l2_out[c] != MLP_L2_EXP_OUT[c]) {
            return 0;
        }
        if (c == 0U || l2_out[c] > best_val) {
            best_val = l2_out[c];
            best_cls = c;
        }
    }
    if (best_cls != MLP_EXPECTED_CLS) {
        return 0;
    }

    g_last_l1_npu_cyc = l1_cyc_sum;
    g_last_l2_npu_cyc = l2_cyc_sum;
    g_last_pred_cls   = best_cls;
    return 1;
}

static int run_all_suites_and_log(void) {
    int status = 0; /* 0=FAIL, 1=PARTIAL(1-2 ok), 2=ALL PASS */
    uart0_puts("\r\n=== Tang Nano 4K EMCU + npu_p2_simd4_ppu ===\r\n");

    if (!suite1_bus_and_sram() || !suite2_yekvo_parity()) {
        uart0_puts("STATUS: FAIL (Suite 1/2 Bus or YEKVO)\r\n");
        return 0;
    }
    status = 1;
    if (suite3_and_4_mlp_2layer()) {
        status = 2;
        uart0_puts("STATUS: ALL PASS (4/4 Suites, 64->16->8 MLP)\r\n");
        uart0_puts("L1_NPU_CYC="); uart0_put_i32((int32_t)g_last_l1_npu_cyc);
        uart0_puts(" L1_SW_CYC=");  uart0_put_i32((int32_t)g_last_sw_cyc);
        uart0_puts(" L2_NPU_CYC="); uart0_put_i32((int32_t)g_last_l2_npu_cyc);
        uart0_puts(" PRED_CLS=");   uart0_put_i32((int32_t)g_last_pred_cls);
        uart0_puts("\r\n");
    } else {
        uart0_puts("STATUS: PARTIAL (Suite 3/4 MLP mismatch)\r\n");
    }
    return status;
}

int main(void) {
    uart0_init_115200();
    int res = run_all_suites_and_log();

    uint32_t led_state = 1U;
    uint32_t prev_btn1 = 1U;

    for (;;) {
        /* Poll key[1] (Pin 15, active-low) for manual re-run */
        uint32_t btn1 = (DIAG_BTN_STAT >> 1) & 1U;
        if (prev_btn1 == 1U && btn1 == 0U) {
            DIAG_LED_CTRL = 0U; /* Brief blink off to acknowledge re-run */
            busy_delay(200000U);
            res = run_all_suites_and_log();
        }
        prev_btn1 = btn1;

        if (res == 2) {
            DIAG_LED_CTRL = 1U; /* Solid ON = ALL 4 SUITES PASS */
            busy_delay(100000U);
        } else if (res == 1) {
            led_state ^= 1U;
            DIAG_LED_CTRL = led_state;
            busy_delay(2200000U); /* ~1 Hz slow blink = partial */
        } else {
            led_state ^= 1U;
            DIAG_LED_CTRL = led_state;
            busy_delay(280000U);  /* ~8 Hz fast blink = fail */
        }
    }
}
