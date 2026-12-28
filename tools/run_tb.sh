#!/bin/sh
# Run the board test against the RV_Boot RTL with Icarus Verilog, from
# the repo root. RTL_TREE points at the hardware repo.
#   make test            builds the images first, then comes here
set -e
RTL_TREE=${RTL_TREE:-../RV_Boot}
[ -f "$RTL_TREE/filelist.f" ] || { echo "no RTL at $RTL_TREE (set RTL_TREE)"; exit 1; }
mkdir -p build
SRC=""
for f in $(grep -v '^//' "$RTL_TREE/filelist.f"); do
    SRC="$SRC $RTL_TREE/$f"
done
iverilog -g2012 -o build/tb.vvp tb/RV_BOOT_SW_tb.v $SRC
vvp -n build/tb.vvp > build/tb.log 2>&1 || true
cat build/tb.log
grep -q "^PASS" build/tb.log
