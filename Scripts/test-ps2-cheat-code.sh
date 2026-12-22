#!/usr/bin/env bash
# test-ps2-cheat-code.sh — build and run the PS2 cheat code conversion test. Needs no engine.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -Wall -framework Foundation PCSX2/OEPS2CheatCode.m PCSX2/Tests/OEPS2CheatCodeTests.m -o "$out/test"
"$out/test"
# The core is Objective-C++ (.mm) and calls the helper from this Objective-C file, so check they link.
cat > "$out/link.mm" <<MM
#import "$PWD/PCSX2/OEPS2CheatCode.h"
int main() { return OEPS2PnachLinesForCheatCode(@"") == nil ? 0 : 1; }
MM
clang -c -fobjc-arc PCSX2/OEPS2CheatCode.m -o "$out/cheat.o"
clang++ -fobjc-arc -framework Foundation "$out/link.mm" "$out/cheat.o" -o "$out/link"
"$out/link" && echo "ok:   links from Objective-C++"
