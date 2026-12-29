#!/bin/sh
# Run the board test against the RV_Boot RTL, from the repo root.
#   make test            builds the image first, then comes here
#   make c-test          the same board, the C image
#   make jtag-test       the image arrives over JTAG instead of in the flash
# FLASH_HEX picks the flash image (default build/boot_flash.hex).
# TB picks the bench (default tb/RV_BOOT_SW_tb.v).
# With Icarus Verilog on the PATH it runs here. Without one it ships the
# testbench, the flash image and the RTL into a docker container that has
# it (CONTAINER, the LibreLane server by default) and runs there.
# RTL_TREE points at the hardware repo.
set -e
RTL_TREE=${RTL_TREE:-../RV_Boot}
FLASH_HEX=${FLASH_HEX:-build/boot_flash.hex}
TB=${TB:-tb/RV_BOOT_SW_tb.v}
[ -f "$RTL_TREE/filelist.f" ] || { echo "no RTL at $RTL_TREE (set RTL_TREE)"; exit 1; }

if ! command -v iverilog >/dev/null 2>&1; then
    CONTAINER=${CONTAINER:-librelane_server}
    echo "no iverilog here: running in the $CONTAINER container"
    tar cf - -C "$RTL_TREE" filelist.f rtl models |
        docker exec -i "$CONTAINER" sh -c \
            'rm -rf /tmp/rvbsw && mkdir -p /tmp/rvbsw && tar xf - -C /tmp/rvbsw'
    tar cf - tb tools/run_tb.sh "$FLASH_HEX" |
        docker exec -i "$CONTAINER" sh -c 'tar xf - -C /tmp/rvbsw'
    docker exec "$CONTAINER" sh -c \
        "cd /tmp/rvbsw && RTL_TREE=. FLASH_HEX=$FLASH_HEX TB=$TB sh tools/run_tb.sh; rc=\$?; rm -rf /tmp/rvbsw; exit \$rc"
    exit $?
fi

mkdir -p build
SRC=""
for f in $(grep -v '^//' "$RTL_TREE/filelist.f"); do
    SRC="$SRC $RTL_TREE/$f"
done
iverilog -g2012 -DFLASH_HEX="\"$FLASH_HEX\"" -o build/tb.vvp $TB tb/*_MODEL.v $SRC
vvp -n build/tb.vvp > build/tb.log 2>&1 || true
cat build/tb.log
grep -q "^PASS" build/tb.log
