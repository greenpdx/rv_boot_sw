#!/usr/bin/env python3
"""Make the boot flash image: the resident image, the overlay directory,
then the overlays.

    mk_boot_flash.py -o boot_flash.hex resident.bin ovl0.bin ovl1.bin ...

Flash plan (include/layout.h): the resident image padded to 2,048 bytes
at 0 - its last word gets the CRC-16 of its first 2,044 bytes, which the
monitor's boot_check compares after re-reading the image by DMA onto
itself - the directory at 0x800 (magic "RVOV", count, then four words
for each overlay: flash offset, length, CRC-16, id), the overlay images
from 0x900, each padded to a word (the DMA FLASH_RD length must be).
The CRC is CRC-16/CCITT-FALSE over the padded image, the same sum
RV_DMA keeps in hardware as it loads.

The output is one byte per line in hex for $readmemh in RV_SPI_FLASH,
only as long as it needs to be: unwritten flash reads 0xFF. Write the
same bytes to a real SPI flash from address 0.
"""
import argparse, sys

RESIDENT_BYTES = 2048
FLASH_DIR = 0x800
FLASH_OVL = 0x900
DIR_MAGIC = 0x564F5652          # "RVOV"
N_OVL_MAX = 6
FLASH_BYTES = 65536


def crc16(data: bytes) -> int:
    """CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, no reflection."""
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021 if crc & 0x8000 else crc << 1) & 0xFFFF
    return crc


def word(v: int) -> bytes:
    return v.to_bytes(4, "little")


p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
p.add_argument("-o", required=True, metavar="hex", help="output hex file")
p.add_argument("resident", help="the resident image (monitor + os)")
p.add_argument("overlay", nargs="*", help="overlay images, in index order")
a = p.parse_args()

resident = open(a.resident, "rb").read()
if len(resident) > RESIDENT_BYTES - 4:
    sys.exit(f"{a.resident}: {len(resident)} bytes, more than the "
             f"{RESIDENT_BYTES} byte code SRAM minus its CRC word")
if len(a.overlay) > N_OVL_MAX:
    sys.exit(f"{len(a.overlay)} overlays, the directory holds {N_OVL_MAX}")

image = bytearray(resident) + bytes(RESIDENT_BYTES - len(resident))
boot_crc = crc16(bytes(image[:RESIDENT_BYTES - 4]))
image[RESIDENT_BYTES - 4:RESIDENT_BYTES] = word(boot_crc)
image += bytes(FLASH_DIR - len(image))      # nothing between, today

entries, blobs, off = [], [], FLASH_OVL
for i, name in enumerate(a.overlay):
    data = open(name, "rb").read()
    data += bytes(-len(data) % 4)
    entries.append((off, len(data), crc16(data), i))
    blobs.append(data)
    off += len(data)

d = word(DIR_MAGIC) + word(len(entries))
for e in entries:
    d += b"".join(word(v) for v in e)
image += d + bytes(FLASH_OVL - FLASH_DIR - len(d))
for b in blobs:
    image += b

if len(image) > FLASH_BYTES:
    sys.exit(f"{len(image)} bytes, more than the {FLASH_BYTES} byte flash")

with open(a.o, "w") as f:
    f.writelines(f"{b:02x}\n" for b in image)

print(f"{a.o}: resident {len(resident)} boot crc {boot_crc:04x}, " +
      ", ".join(f"overlay {e[3]} at 0x{e[0]:04x} {e[1]} bytes crc {e[2]:04x}"
                for e in entries))
