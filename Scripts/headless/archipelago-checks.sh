#!/usr/bin/env bash
# archipelago-checks.sh — Headless proof that Gambatte and mGBA offer the live memory areas Archipelago's
# BizHawk Client worlds use, with the names, sizes and layouts BizHawk gives them.
#
# Usage: ./Scripts/headless/archipelago-checks.sh
#
# Uses test ROMs written by make-test-rom.py and make-test-gba-rom.py (made from scratch for this repo).
# This checks the cores. Scripts/archipelago-smoke.py checks the whole path, through the app and the
# BizHawk Client protocol, on a game you are playing.
# Exit code is 0 only when every check passed. Each failure says which behaviour broke.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/oe-ap-checks.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FAILS=0

check() { # check <name> <condition result 0/1>
  if [ "$2" -eq 0 ]; then echo "pass  $1"; else echo "FAIL  $1"; FAILS=$((FAILS + 1)); fi
}
# has <output> <exact line>
has() { grep -qxF "$2" <<<"$1"; }
# read_value <output> <area> <hex address>: the bytes of that live-read line
read_value() { grep -F "live-read $2 $3 " <<<"$1" | head -1 | awk '{print $NF}'; }

python3 "$HERE/make-test-rom.py" "$WORK/oetest.gb" || { echo "FAIL  could not build the GB test ROM"; exit 1; }
python3 "$HERE/make-test-gba-rom.py" "$WORK/oetest.gba" || { echo "FAIL  could not build the GBA test ROM"; exit 1; }

echo "----  Game Boy (Gambatte)"
GB=$("$HERE/run.sh" Gambatte --rom "$WORK/oetest.gb" --frames 31 \
  --live-areas-at 30 \
  --live-read-at "30:HRAM:0:127" --live-read-at "30:System Bus:FF80:127" \
  --live-read-at "30:VRAM:0:32" \
  --live-write-at "31:System Bus:FFFE:AB" --live-read-at "31:HRAM:7E:1" \
  --live-write-at "31:HRAM:10:CD" --live-read-at "31:System Bus:FF90:1" \
  --live-write-at "31:System Bus:C123:EF" --live-read-at "31:WRAM:123:1" \
  --live-write-at "31:OAM:0:5A" --live-write-at "31:OAM:9F:C3" \
  --live-read-at "31:System Bus:FE00:1" --live-read-at "31:System Bus:FE9F:1") \
  || { echo "FAIL  Gambatte run did not finish:"; echo "$GB"; exit 1; }
has "$GB" "live-platform GB"; check "platform is GB" $?
for want in "ROM size=8000" "WRAM size=2000" "VRAM size=4000" "OAM size=A0" "HRAM size=7F" "System Bus size=10000"; do
  has "$GB" "live-area $want"; check "area $want" $?
done
grep -q "^live-area CartRAM " <<<"$GB"; check "area CartRAM is listed" $?
H1=$(read_value "$GB" HRAM 0); H2=$(read_value "$GB" "System Bus" FF80)
[ -n "$H1" ] && [ "$H1" = "$H2" ]; check "HRAM is what the System Bus shows at 0xFF80" $?
# The test ROM fills tile 0 with 0x00 and tile 1 with 0xFF.
[ "$(read_value "$GB" VRAM 0)" = "$(printf '00%.0s' {1..16})$(printf 'FF%.0s' {1..16})" ]; check "VRAM holds the tiles the game wrote" $?
[ "$(read_value "$GB" HRAM 7E)" = "AB" ]; check "a System Bus write lands in HRAM" $?
[ "$(read_value "$GB" "System Bus" FF90)" = "CD" ]; check "an HRAM write shows on the System Bus" $?
[ "$(read_value "$GB" WRAM 123)" = "EF" ]; check "a System Bus write still lands in WRAM" $?
# The frame ends in vblank, when the System Bus can read OAM, so this proves OAM starts at 0xFE00.
[ "$(read_value "$GB" "System Bus" FE00)$(read_value "$GB" "System Bus" FE9F)" = "5AC3" ]; check "OAM is what the System Bus shows at 0xFE00-0xFE9F" $?

echo "----  Game Boy Advance (mGBA)"
GBA=$("$HERE/run.sh" mGBA --rom "$WORK/oetest.gba" --frames 31 \
  --live-areas-at 30 \
  --live-write-at "30:EWRAM:3FFFF:11" --live-write-at "30:IWRAM:0:22" --live-read-at "30:Combined WRAM:3FFFF:2" \
  --live-write-at "31:Combined WRAM:40010:33" --live-read-at "31:IWRAM:10:1" \
  --live-write-at "31:Combined WRAM:10:44" --live-read-at "31:EWRAM:10:1" \
  --live-read-at "31:SRAM:0:1" --live-write-at "31:SRAM:1:77" --live-read-at "31:System Bus:E000001:1" \
  --live-read-at "31:SRAM:1FFFF:1" \
  --live-write-at "31:PALRAM:0:1234" --live-read-at "31:System Bus:5000000:2" \
  --live-write-at "31:VRAM:17FFF:56" --live-read-at "31:System Bus:6017FFF:1" \
  --live-write-at "31:OAM:3FF:78" --live-read-at "31:System Bus:70003FF:1" \
  --live-read-at "31:BIOS:0:4" --live-write-at "31:BIOS:0:A5A5A5A5" --live-read-at "31:BIOS:0:4") \
  || { echo "FAIL  mGBA run did not finish:"; echo "$GBA"; exit 1; }
has "$GBA" "live-platform GBA"; check "platform is GBA" $?
for want in "ROM size=400" "EWRAM size=40000" "IWRAM size=8000" "Combined WRAM size=48000" "BIOS size=4000" \
            "PALRAM size=400" "VRAM size=18000" "OAM size=400" "SRAM size=20000" "System Bus size=10000000"; do
  has "$GBA" "live-area $want"; check "area $want" $?
done
[ "$(read_value "$GBA" "Combined WRAM" 3FFFF)" = "1122" ]; check "Combined WRAM is EWRAM, then IWRAM from 0x40000" $?
[ "$(read_value "$GBA" IWRAM 10)" = "33" ]; check "a Combined WRAM write lands in IWRAM" $?
[ "$(read_value "$GBA" EWRAM 10)" = "44" ]; check "a Combined WRAM write lands in EWRAM" $?
[ "$(read_value "$GBA" SRAM 0)" = "5A" ]; check "SRAM holds the byte the game saved" $?
[ "$(read_value "$GBA" "System Bus" E000001)" = "77" ]; check "an SRAM write shows on the System Bus" $?
[ "$(read_value "$GBA" SRAM 1FFFF)" = "00" ]; check "SRAM past the game's real save reads as zero" $?
[ "$(read_value "$GBA" "System Bus" 5000000)" = "1234" ]; check "a PALRAM write shows on the System Bus" $?
[ "$(read_value "$GBA" "System Bus" 6017FFF)" = "56" ]; check "a write to the last VRAM byte shows on the System Bus" $?
[ "$(read_value "$GBA" "System Bus" 70003FF)" = "78" ]; check "a write to the last OAM byte shows on the System Bus" $?
BIOS_READS=$(grep -F "live-read BIOS 0 " <<<"$GBA" | awk '{print $NF}' | sort -u | wc -l | tr -d ' ')
[ "$BIOS_READS" = "1" ]; check "a BIOS write is ignored" $?

echo ""
if [ "$FAILS" -eq 0 ]; then echo "ALL ARCHIPELAGO HEADLESS CHECKS PASSED"; else echo "$FAILS CHECK(S) FAILED"; fi
exit $((FAILS > 0))
