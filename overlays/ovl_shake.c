/* ovl_shake.c  overlay 5, the first stage of the recorder pipeline:
 * listen to the ADXL355 and, when a shake starts (|X| over a
 * threshold), record it - and the recording is the SPI access itself:
 * every sample is one DMA SPI_MEM transfer, and while the shake lasts
 * its destination is the log cursor, so the part's bytes land in the
 * recording without ever passing through the CPU. While shaking, the
 * only UART traffic is one tick ('#') per sample kept. When the motion
 * quiets down the overlay leaves the recording in the scratch area
 * (REC_CNT, REC_DATA - layout.h, the pipeline's contract) and chains to
 * ovl_sdwr, which parks it on the SD card: one overlay in memory at a
 * time, the data handed on in RAM. The testbench model acts the motion
 * out: two quiet samples, five shake samples, quiet again (ovl_accel
 * consumed sample 0 before this overlay runs). */
#include "layout.h"

#define REG(a)    (*(volatile uint32_t *)(a))
#define SPI_DATA  REG(SPI_BASE + 0x00)
#define SPI_STAT  REG(SPI_BASE + 0x04)
#define SPI_DIV   REG(SPI_BASE + 0x0C)
#define GPIO_SET  REG(GPIO_BASE + 0x04)
#define GPIO_CLR  REG(GPIO_BASE + 0x08)
#define DMA_DST   REG(DMA_BASE + 0x04)
#define DMA_LEN   REG(DMA_BASE + 0x08)
#define DMA_CTRL  REG(DMA_BASE + 0x0C)
#define DMA_STAT  REG(DMA_BASE + 0x10)

#define TH       0x10000                     /* |X| above this is a shake */
#define MAX_SMP  32u                         /* give up, motion or not */
#define LOG_MAX  ((OVL_SCRATCH_SZ - 4u) / 9u)  /* 56 samples after REC_CNT */

static uint32_t xfer(uint32_t b)
{
    SPI_DATA = b;
    while (SPI_STAT & 1u) ;                  /* BUSY */
    return SPI_DATA & 0xFFu;
}

/* 3 bytes, 20 bits left justified, MSB first, to a signed sample */
static int32_t axis(const volatile uint8_t *p)
{
    uint32_t v = (uint32_t)p[0] << 12 | (uint32_t)p[1] << 4 | p[2] >> 4;
    return (int32_t)(v << 12) >> 12;
}

/* one sample, XDATA3..ZDATA1, nine bytes by DMA straight to dst */
static uint32_t sample(volatile uint8_t *dst)
{
    uint32_t r;
    GPIO_CLR = PIN_ACC_CS;
    xfer(0x08u << 1 | 1u);                   /* XDATA3, and it increments */
    DMA_DST  = (uint32_t)dst;
    DMA_LEN  = 9;
    DMA_CTRL = DMA_START | DMA_FILL(0xFF) | DMA_SPI_MEM;
    while ((r = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    GPIO_SET = PIN_ACC_CS;
    return r & 4u;                           /* ERROR */
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    volatile uint8_t *log = (volatile uint8_t *)REC_DATA;
    uint32_t i, j, n = 0, bad = 0;
    int rec = 0;

    api->dma_zero((void *)OVL_SCRATCH, OVL_SCRATCH_SZ);
    SPI_DIV = 9;                             /* 10 MHz, the part's limit */
    api->puts("ovl5:");

    for (i = 0; i < MAX_SMP; i++) {
        volatile uint8_t *at = log + n * 9u;
        if (sample(at)) {
            bad = 1;
            break;
        }
        int32_t x = axis(at);
        if (x < 0)
            x = -x;
        if (x > TH) {                        /* shaking: keep it, tick */
            rec = 1;
            if (n < LOG_MAX - 1u)
                n++;
            api->putc('#');
        } else if (rec)
            break;                           /* the shake ended */
    }
    api->puts("\r\n");
    if (i == MAX_SMP || n == 0)
        bad = 1;

    for (j = 0; j < 9; j++)                  /* the sample that ended it */
        log[n * 9u + j] = 0;
    *(volatile uint32_t *)REC_CNT = n;       /* the hand-off */

    api->ovl_next(6);                        /* park it on the SD card */
    api->puts(bad ? "ovl5: fail\r\n" : "ovl5: rec ok\r\n");
    return (int)bad;
}
