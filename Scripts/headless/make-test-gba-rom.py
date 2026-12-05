#!/usr/bin/env python3
"""Builds a tiny Game Boy Advance test ROM for the headless harness.

The ROM is written from scratch for this repo, so it can live in the tree without any ROM licensing questions.
It writes one byte to cartridge SRAM (so mGBA sees an SRAM save, the way it would for a real game that saves
to SRAM), then loops forever. That is enough to check the live memory areas Archipelago clients use.

Usage: make-test-gba-rom.py <output.gba>
"""

import struct
import sys

TITLE = b"OETESTGBA\0\0\0"  # 12 bytes at 0xA0
GAME_CODE = b"OETG"


def build():
    rom = bytearray(0x400)
    # 0x00: branch over the header to the code at 0xC0 (b 0xC0). Byte 3 is 0xEA, which mGBA looks for.
    struct.pack_into("<I", rom, 0x00, 0xEA00002E)
    rom[0xA0:0xAC] = TITLE
    rom[0xAC:0xB0] = GAME_CODE
    rom[0xB0:0xB2] = b"01"  # maker code
    rom[0xB2] = 0x96  # fixed value mGBA checks
    rom[0xBD] = (-(sum(rom[0xA0:0xBD]) + 0x19)) & 0xFF  # header checksum
    code = [
        0xE3A0040E,  # mov r0, #0x0E000000   (cartridge SRAM)
        0xE3A0105A,  # mov r1, #0x5A
        0xE5C01000,  # strb r1, [r0]
        0xEAFFFFFE,  # b .                   (loop forever)
    ]
    for i, word in enumerate(code):
        struct.pack_into("<I", rom, 0xC0 + 4 * i, word)
    return bytes(rom)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: make-test-gba-rom.py <output.gba>")
    with open(sys.argv[1], "wb") as f:
        f.write(build())
