/* ovl_dma.c  overlay 1: prove the DMA from inside an overlay. Fill the
   scratch area, copy its first half over its second half with DMA COPY,
   check, zero the first half with DMA ZERO, check, blip GPIO 1. The
   overlay that ran this very code arrived by the same DMA. */
#include "layout.h"

#define WORDS 16u

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    volatile uint32_t *s = (volatile uint32_t *)OVL_SCRATCH;
    int bad = 0;

    for (uint32_t i = 0; i < WORDS; i++)
        s[i] = 0x5AA50000u + i;

    bad |= api->dma_copy((void *)(s + WORDS), (const void *)s, WORDS * 4u);
    for (uint32_t i = 0; i < WORDS; i++)
        if (s[WORDS + i] != 0x5AA50000u + i)
            bad = 1;

    bad |= api->dma_zero((void *)s, WORDS * 4u);
    for (uint32_t i = 0; i < WORDS; i++)
        if (s[i] != 0)
            bad = 1;

    *(volatile uint32_t *)(GPIO_BASE + 0x0C) = 2u;   /* TOGGLE pin 1 */

    if (bad) {
        api->puts("ovl1: fail\r\n");
        return 1;
    }
    api->puts("ovl1: dma ok\r\n");
    api->ovl_next(2);
    return 0;
}
