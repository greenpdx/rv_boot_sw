/* ovl_hello.c  overlay 0: say hello through the monitor's console and
   chain to overlay 1. The smallest overlay there is. */
#include "layout.h"

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    api->puts("ovl0: hello\r\n");
    api->ovl_next(1);
    return 0;
}
