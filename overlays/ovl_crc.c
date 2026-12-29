/* ovl_crc.c  overlay 2: the Xicrc instruction. The chip decodes one
 * custom instruction (rtl/RV_DECODE.v, custom-0):
 *
 *     crc rd, rs1, rs2    rd = CRC-16/CCITT-FALSE in rs1[15:0]
 *                         updated with the byte in rs2[7:0]
 *
 * encoded funct7 0, funct3 0, opcode 0x0B (the half and word forms in
 * RV_XICRC are not decoded on this chip and would trap). Two checks:
 * the published check string "123456789" must give 0x29B1, and the
 * overlay sums its own loaded image - this very code, read back from
 * the overlay area - and must get its directory entry's CRC, the value
 * the DMA's CRC engine checked as it loaded it. The instruction, the
 * DMA hardware and the build tool all have to agree. */
#include "layout.h"

#define SELF 2u                              /* this overlay's index */

static inline uint32_t crc_byte(uint32_t crc, uint32_t b)
{
    uint32_t r;
    __asm__ (".insn r 0x0B, 0, 0, %0, %1, %2" : "=r"(r) : "r"(crc), "r"(b));
    return r;
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    static const char check[] = "123456789";
    int bad = 0;

    uint32_t crc = 0xFFFFu;
    for (uint32_t i = 0; i < sizeof check - 1; i++)
        crc = crc_byte(crc, (uint8_t)check[i]);
    if (crc != 0x29B1u)
        bad = 1;

    const uint32_t *e = api->dir_ent(SELF);  /* {off, len, crc, id} */
    /* the empty asm keeps the compiler from seeing a load through a
       constant address near zero and warning about it */
    const volatile uint8_t *base;
    __asm__ ("" : "=r"(base) : "0"(OVL_BASE));
    crc = 0xFFFFu;
    if (e)
        for (uint32_t i = 0; i < e[1]; i++)
            crc = crc_byte(crc, base[i]);
    if (!e || crc != e[2])
        bad = 1;

    api->ovl_next(3);                        /* the SD card overlay */
    if (bad) {
        api->puts("ovl2: fail\r\n");
        return 1;
    }
    api->puts("ovl2: crc ok\r\n");
    return 0;
}
