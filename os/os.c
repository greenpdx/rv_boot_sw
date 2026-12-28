/* os.c  the os: a cooperative scheduler in one loop. Two jobs share the
 * chip: a heartbeat that flips GPIO 0 every HB_US, and the overlay
 * runner, which runs whatever overlay was asked for last (at boot,
 * overlay 0) and lets overlays chain with api->ovl_next. Overlays run to
 * completion between ticks: cooperative, like everything this small. */
#include "resident.h"

#define HB_US 20u

#define REG(a) (*(volatile uint32_t *)(a))

void main(void);

void main(void)
{
    REG(GPIO_BASE + 0x00) = 0;               /* OUT resets to all ones */
    REG(GPIO_BASE + 0x10) = 0x3;             /* pins 0 and 1 drive */

    uart_puts("monitor+os\r\n");

    int rc = boot_check();
    if (!rc)
        rc = dir_load();
    if (rc) {
        uart_puts("boot err ");
        uart_putx((uint32_t)rc);
        uart_puts("\r\n");
        for (;;) ;
    }

    g_next = 1;                               /* overlay 0 first */
    uint32_t hb_due = time_us() + HB_US;
    uint32_t idle_said = 0;

    for (;;) {
        if ((int32_t)(time_us() - hb_due) >= 0) {
            hb_due += HB_US;
            REG(GPIO_BASE + 0x0C) = 1u;       /* TOGGLE pin 0 */
        }
        if (g_next) {
            uint32_t idx = g_next - 1u;
            g_next = 0;
            rc = ovl_run(idx);
            if (rc) {
                uart_puts("ovl err ");
                uart_putx((uint32_t)rc);
                uart_puts("\r\n");
            }
        } else if (!idle_said) {
            idle_said = 1;
            uart_puts("os: idle\r\n");
        }
    }
}
