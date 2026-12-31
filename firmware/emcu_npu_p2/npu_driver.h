/* Hardware MMIO Driver for Tang Nano 4K Hard ARM Cortex-M3 (EMCU) + npu_p2_simd4_ppu
 * APBTARGEXP2 Window: 0x4000_2400 - 0x4000_2BFF (via apb2_to_wishbone_lite)
 * Hard UART0 Base:    0x4000_4000 (optional 115200 8N1 telemetry on Pin 44)
 */
#ifndef NPU_DRIVER_H
#define NPU_DRIVER_H

#include <stdint.h>

/* Board Diagnostic CSRs (0x4000_2400..0x4000_240C) */
#define DIAG_LED_CTRL     (*(volatile uint32_t *)0x40002400U)
#define DIAG_ECHO_REG     (*(volatile uint32_t *)0x40002404U)
#define DIAG_ID_REG       (*(volatile uint32_t *)0x40002408U)
#define DIAG_BTN_STAT     (*(volatile uint32_t *)0x4000240CU)
#define DIAG_EXPECTED_ID  0x4E505532U /* ASCII "NPU2" */

/* Phase 2 NPU CSRs (0x4000_2500..0x4000_2524 -> WB 0x0000..0x0024) */
#define NPU_CTRL          (*(volatile uint32_t *)0x40002500U)
#define NPU_STATUS        (*(volatile uint32_t *)0x40002504U)
#define NPU_CFG_DIM       (*(volatile uint32_t *)0x40002508U)
#define NPU_CFG_PPU       (*(volatile uint32_t *)0x4000250CU)
#define NPU_ACC_OUT       (*(volatile uint32_t *)0x40002510U)
#define NPU_BIAS_VAL      (*(volatile uint32_t *)0x40002514U)
#define NPU_QUANT_M0      (*(volatile uint32_t *)0x40002518U)
#define NPU_CYCLE_CNT     (*(volatile uint32_t *)0x4000251CU)
#define NPU_PPU_OUT       (*(volatile uint32_t *)0x40002520U)
#define NPU_PPU_RAW32     (*(volatile uint32_t *)0x40002524U)

/* NPU Memory Windows (32-bit word arrays) */
#define NPU_OUTBUF_BASE   ((volatile uint32_t *)0x40002600U) /* 16 words  -> WB 0x3000 */
#define NPU_ACT_BASE      ((volatile uint32_t *)0x40002800U) /* 128 words -> WB 0x1000 */
#define NPU_WT_BASE       ((volatile uint32_t *)0x40002A00U) /* 128 words -> WB 0x2000 */

/* CTRL bitfields */
#define NPU_CTRL_START    (1U << 0)
#define NPU_CTRL_CLR_ACC  (1U << 1)
#define NPU_CTRL_SOFT_RST (1U << 2)
#define NPU_CTRL_UNSIGNED (1U << 4)

/* STATUS bitfields */
#define NPU_ST_BUSY       (1U << 0)
#define NPU_ST_DONE       (1U << 1)
#define NPU_ST_SAT        (1U << 2)

/* GW1NSR-4C CMSDK Hard UART0 @ 0x4000_4000 (FCLK = 27 MHz -> BAUDDIV = 234 for 115200) */
#define UART0_DATA        (*(volatile uint32_t *)0x40004000U)
#define UART0_STATE       (*(volatile uint32_t *)0x40004004U)
#define UART0_CTRL        (*(volatile uint32_t *)0x40004008U)
#define UART0_BAUDDIV     (*(volatile uint32_t *)0x40004010U)

/* ARM Cortex-M3 Core SysTick (24-bit down-counter for SW vs NPU cycle benchmarking) */
#define SYST_CSR          (*(volatile uint32_t *)0xE000E010U)
#define SYST_RVR          (*(volatile uint32_t *)0xE000E014U)
#define SYST_CVR          (*(volatile uint32_t *)0xE000E018U)

static inline uint32_t npu_pack_cfg_ppu(uint32_t relu_en, uint32_t quant_en,
                                        uint32_t shift_amt, int8_t zp, uint32_t ch_idx) {
    return ((ch_idx & 0xFU) << 17) |
           (((uint32_t)(uint8_t)zp) << 8) |
           ((shift_amt & 0x3FU) << 2) |
           ((quant_en & 1U) << 1) |
           (relu_en & 1U);
}

static inline int npu_wait_done(uint32_t *cycles_out) {
    for (uint32_t guard = 0U; guard < 50000U; ++guard) {
        uint32_t st = NPU_STATUS;
        if ((st & NPU_ST_DONE) != 0U) {
            if (cycles_out != 0) {
                *cycles_out = NPU_CYCLE_CNT;
            }
            return 1;
        }
    }
    return 0;
}

static inline void uart0_init_115200(void) {
    UART0_BAUDDIV = 234U; /* 27,000,000 / 115,200 = 234.375 */
    UART0_CTRL    = 1U;   /* TX enable */
}

static inline void uart0_putc(char c) {
    /* Bounded wait ensures firmware never stalls even without UART host */
    for (uint32_t g = 0U; g < 10000U; ++g) {
        if ((UART0_STATE & 1U) == 0U) {
            break;
        }
    }
    UART0_DATA = (uint32_t)(uint8_t)c;
}

static inline void uart0_puts(const char *s) {
    while (*s != '\0') {
        uart0_putc(*s++);
    }
}

static inline void uart0_put_i32(int32_t v) {
    char buf[12];
    int idx = 0;
    uint32_t u;
    if (v < 0) {
        uart0_putc('-');
        u = (uint32_t)(-(v + 1)) + 1U;
    } else {
        u = (uint32_t)v;
    }
    if (u == 0U) {
        uart0_putc('0');
        return;
    }
    while (u > 0U && idx < 11) {
        buf[idx++] = (char)('0' + (u % 10U));
        u /= 10U;
    }
    while (idx > 0) {
        uart0_putc(buf[--idx]);
    }
}

#endif /* NPU_DRIVER_H */
