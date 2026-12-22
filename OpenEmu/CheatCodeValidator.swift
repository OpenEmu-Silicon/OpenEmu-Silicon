// Copyright (c) 2026, OpenEmu Team
// Author: Leonardo Kasperavičius
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//     * Redistributions of source code must retain the above copyright
//       notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above copyright
//       notice, this list of conditions and the following disclaimer in the
//       documentation and/or other materials provided with the distribution.
//     * Neither the name of the OpenEmu Team nor the
//       names of its contributors may be used to endorse or promote products
//       derived from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY OpenEmu Team ''AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL OpenEmu Team BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import Foundation
import OpenEmuBase

/// Validates cheat codes against the formats a given core can handle.
/// TODO: move to a protocol on each core once cores declare supported formats via Info.plist
enum CheatCodeValidator {

    /// Returns true if the code (possibly multi-part with '+') is valid for the given core and system.
    static func isValid(code: String, systemIdentifier: String, coreIdentifier: String) -> Bool {
        // PSP (PPSSPP CwCheat/TempAR): whitespace is structural (`_L 0xADDR 0xVAL` pairs) and a code
        // can span several `_L` lines, so validate the raw token stream before the space-stripping
        // and '+'-splitting the other systems rely on.
        if systemIdentifier == OESystemIdentifierPSP {
            return isCWCheatCode(code)
        }
        // Dreamcast (Flycast GameShark/Action Replay): whitespace/newline-separated 8-hex words.
        // Whitespace is structural between words and a code can span several lines, so validate the
        // raw token stream instead of space-stripping and '+'-splitting like the other systems.
        if systemIdentifier == OESystemIdentifierDreamcast {
            return isDreamcastGameSharkCode(code)
        }
        // GameCube / Wii (Dolphin Action Replay): "address value" 8-hex word pairs, or encrypted
        // XXXX-XXXX-XXXXX lines, which may span several lines or be '+'-joined. Validate the raw
        // token stream before space-stripping/'+'-splitting.
        if systemIdentifier == OESystemIdentifierGameCube || systemIdentifier == OESystemIdentifierWii {
            return isActionReplayCodeGC(code)
        }
        // PS2 (PCSX2): pnach `patch=` lines or raw 8-hex word pairs, one or more lines joined by
        // newlines or '+'. Whitespace is structural inside a pair, so validate the raw lines.
        if systemIdentifier == OESystemIdentifierPS2 {
            return isPS2Code(code)
        }
        let normalized = code.replacingOccurrences(of: " ", with: "")
        // NDS: each '+'-separated part must be a 16-hex AR line (already normalized by provider)
        if systemIdentifier == OESystemIdentifierNDS {
            return normalized.components(separatedBy: "+")
                .allSatisfy { isNDSActionReplayCode($0) }
        }
        return normalized.components(separatedBy: "+")
            .allSatisfy { isValidSingle($0, systemIdentifier: systemIdentifier, coreIdentifier: coreIdentifier) }
    }

    private static func isValidSingle(_ code: String, systemIdentifier: String, coreIdentifier: String) -> Bool {
        switch systemIdentifier {
        case OESystemIdentifierAtari2600, OESystemIdentifierColecoVision:
            // Stella: scanHexInt is flexible on length, cast to uInt16/uInt8
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierMSX:
            // blueMSX: raw poke into the CPU's logical 64KB address space via slotWrite
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifier5200:
            // Atari800: raw poke into MEMORY_mem, same 16-bit address space as Stella
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifier7800:
            // ProSystem: raw poke into memory_ram via memory_Write, same 16-bit address space
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierPokeMini:
            // PokeMini: raw poke into PM_RAM (CPU 0x1000-0x1FFF), 16-bit address space
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierVectrex:
            // VecXGL: raw poke into ram[] (CPU 0xC800-0xCBFF), 16-bit address space
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierSupervision:
            // Potator: raw poke into lowerRam (CPU 0x0000-0x1FFF) / upperRam (0x4000-0x5FFF), 16-bit space
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierOdyssey2:
            // O2EM: raw poke into intRAM (0x000-0x03F) or extRAM (0x100-0x1FF, cart-dependent).
            // Max 4 (not 3) hex digits so zero-padded addresses like 0032:19 still validate.
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 2)

        case OESystemIdentifierIntellivision:
            // Bliss: raw poke into the CP1610 16-bit word address space (scratchpad RAM 0100-01EF,
            // system RAM 0200-035F). Address and value are each a 16-bit word (up to 4 hex digits).
            return isRawAddressValue(code, maxAddressHexChars: 4, maxValueHexChars: 4)

        case OESystemIdentifierNES, OESystemIdentifierFDS:
            // FCEU: raw XXXX:XX, XXXX?XX:XX, NES Game Genie — no Pro Action Rocky
            if coreIdentifier == "org.openemu.FCEU" {
                return isRawAddressValue(code, addressHexChars: 4, valueHexChars: 2)
                    || isRawAddressValueWithCompare(code)
                    || isNESGameGenieCode(code)
            }
            // Nestopia (default): also supports Pro Action Rocky
            return isRawAddressValue(code, addressHexChars: 4, valueHexChars: 2)
                || isRawAddressValueWithCompare(code)
                || isNESGameGenieCode(code)
                || isNESProActionRockyCode(code)

        case OESystemIdentifierN64:
            // Mupen64Plus: 12 hex char GameShark only (8 address + 4 value)
            return isN64GameSharkCode(code)

        case OESystemIdentifierPSX:
            // Mednafen: 12 hex (PSX GameShark) or raw address:value
            return isPSXGameSharkCode(code) || isRawAddressValue(code)

        case OESystemIdentifierSaturn:
            // Mednafen (ss module): 12 hex, type nibble 1 (word) or 3 (byte) only
            return isSaturnActionReplayCode(code)

        case OESystemIdentifierGBA:
            // mGBA: 12 hex (CodeBreaker), 16 hex (GameShark/PAR v3), or VBA (address:value)
            return isGBACode(code)

        case OESystemIdentifierGB:
            // Gambatte: GB GameShark (8 hex, e.g. 01FF4AD8) or GB Game Genie (XXX-XXX-XXX)
            return isGBGameSharkCode(code) || isSMSGameGenieCode(code)

        case OESystemIdentifierSNES:
            // SNES9x/BSNES: Game Genie (XXXX-XXXX), PAR (8 hex), or raw (6hex:2hex)
            return isSNESGameGenieCode(code) || isSNESPARCode(code) || isRawAddressValue(code, addressHexChars: 6, valueHexChars: 2)

        case OESystemIdentifierGenesis, OESystemIdentifierSegaCD:
            // GenesisPlus MD mode: Game Genie (XXXX-XXXX) or Patch/PAR (XXXXXX:XXXX)
            return isGenesisGameGenieCode(code) || isGenesisPARCode(code)

        case OESystemIdentifierSega32X:
            // Picodrive: Game Genie (XXXX-XXXX) or raw memory patch (XXXXXX:XXXX)
            return isGenesisGameGenieCode(code) || isGenesisPARCode(code)

        case OESystemIdentifierSMS:
            if coreIdentifier == "org.openemu.CrabEmu" {
                return isSMSActionReplayCode(code) || isRawAddressValue(code)
            }
            // Genesis Plus (default): also supports SMS Game Genie (XX-XXX or XXX-XXX-XXX)
            return isSMSGameGenieCode(code) || isSMSActionReplayCode(code) || isRawAddressValue(code)

        case OESystemIdentifierGameGear, OESystemIdentifierSG1000:
            return isSMSGameGenieCode(code) || isSMSActionReplayCode(code) || isRawAddressValue(code)

        case OESystemIdentifierPCE:
            // Mednafen (pce module): paged (F8-FB) or linear (1F0000-1F7FFF) physical address, 1-byte value
            return isPCECode(code)

        case OESystemIdentifierVB:
            // Mednafen (vb module): no named format, only raw WRAM address:value (8 hex address + 2 hex value)
            return isRawAddressValue(code, addressHexChars: 8, valueHexChars: 2)

        case OESystemIdentifierJaguar:
            // VirtualJaguar: raw poke into the 2 MB main RAM (68000 address 0x000000-0x1FFFFF).
            // Up to 6 hex address digits (24-bit) and up to 4 bytes of value.
            return isRawAddressValue(code, maxAddressHexChars: 6, maxValueHexChars: 8)

        case OESystemIdentifierArcade:
            // MAME (Pugsy cheats): raw ADDRESS:VALUE hex pokes, joined with '+'. Address up to
            // 32-bit and value up to 4 bytes; the value's hex width encodes the poke size.
            return isRawAddressValue(code, maxAddressHexChars: 8, maxValueHexChars: 8)

        default:
            return true
        }
    }

    // MARK: - Format Checks

    /// PSP CwCheat (`_L`) / TempAR (`_M`) code: one or more tags, each followed by two hex words.
    /// Whitespace and newlines separate tokens; interpretation is left to the core, so this only
    /// checks token structure — not per-line address/value semantics, since many command types are
    /// multi-line (trailing `_L` lines are parameters, not standalone writes).
    static func isCWCheatCode(_ code: String) -> Bool {
        let tokens = code.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
        var index = 0
        var groups = 0
        while index < tokens.count {
            let tag = tokens[index].uppercased()
            guard tag == "_L" || tag == "_M" else { return false }
            guard index + 2 < tokens.count,
                  isCWCheatWord(tokens[index + 1]),
                  isCWCheatWord(tokens[index + 2])
            else { return false }
            index += 3
            groups += 1
        }
        return groups > 0
    }

    private static func isCWCheatWord(_ token: Substring) -> Bool {
        var hex = token
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex = hex.dropFirst(2) }
        return !hex.isEmpty && hex.count <= 8 && hex.allSatisfy(\.isHexDigit)
    }

    /// Dreamcast GameShark/Action Replay code: a whitespace/newline-separated stream of hex words.
    /// Flycast's parser consumes hex digits and splits every 8, throwing if a run ends on a non-8
    /// boundary, so each token must be all-hex with a length that's a positive multiple of 8 (a 0x
    /// prefix is rejected, matching the core). At least one token is required.
    static func isDreamcastGameSharkCode(_ code: String) -> Bool {
        let tokens = code.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
        guard !tokens.isEmpty else { return false }
        return tokens.allSatisfy { token in
            !token.isEmpty && token.count % 8 == 0 && token.allSatisfy(\.isHexDigit)
        }
    }

    /// GameCube / Wii Action Replay code: either decrypted "address value" word pairs (an even,
    /// non-empty sequence of 8-hex-digit words) or encrypted `XXXX-XXXX-XXXXX` lines. Words/lines are
    /// separated by whitespace, newlines or '+'. A 0x prefix is rejected.
    ///
    /// Gecko is intentionally NOT accepted: the Dolphin core applies Action Replay only (see
    /// DolHost::SetCheat), so a contiguous 16-hex Gecko line is correctly rejected rather than
    /// silently stored as an inert code.
    static func isActionReplayCodeGC(_ code: String) -> Bool {
        let tokens = code.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "+" })
        guard !tokens.isEmpty else { return false }

        // Encrypted AR lines: XXXX-XXXX-XXXXX (4-4-5 hex, dash-separated).
        if tokens.contains(where: { $0.contains("-") }) {
            return tokens.allSatisfy { token in
                let parts = token.split(separator: "-", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0].count == 4, parts[1].count == 4, parts[2].count == 5
                else { return false }
                return parts.allSatisfy { $0.allSatisfy(\.isHexDigit) }
            }
        }

        // Decrypted AR: even number of 8-hex-digit words (address/value pairs).
        guard tokens.count % 2 == 0 else { return false }
        return tokens.allSatisfy { $0.count == 8 && $0.allSatisfy(\.isHexDigit) }
    }

    /// PS2 code as the PCSX2 core reads it (see PCSX2/OEPS2CheatCode.m, which this must match).
    /// Lines are separated by newlines or '+', and anything after `//` is a comment. Each line is
    /// either a pnach `patch=place,cpu,address,type,value` line or pairs of 8-hex-digit words (raw,
    /// decrypted CodeBreaker / Action Replay codes). Encrypted codes are not accepted: the core
    /// has no decryptor. At least one line is required.
    static func isPS2Code(_ code: String) -> Bool {
        var lineCount = 0
        for rawLine in code.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "+" }) {
            var line = Substring(rawLine)
            if let comment = line.range(of: "//") {
                line = line[..<comment.lowerBound]
            }
            line = Substring(line.trimmingCharacters(in: .whitespaces))
            if line.isEmpty { continue }

            if line.contains("=") {
                guard isPnachPatchLine(String(line)) else { return false }
            } else {
                let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard !words.isEmpty, words.count % 2 == 0,
                      words.allSatisfy({ $0.count == 8 && $0.allSatisfy(\.isHexDigit) })
                else { return false }
            }
            lineCount += 1
        }
        return lineCount > 0
    }

    /// A pnach `patch=` line with the fields the engine's parser accepts.
    private static func isPnachPatchLine(_ line: String) -> Bool {
        let compact = line.filter { !$0.isWhitespace }
        guard let equals = compact.firstIndex(of: "="),
              compact[..<equals].lowercased() == "patch"
        else { return false }
        let fields = compact[compact.index(after: equals)...].split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 5,
              ["0", "1", "2", "3"].contains(fields[0]),
              ["EE", "IOP"].contains(fields[1].uppercased()),
              (1...8).contains(fields[2].count), fields[2].allSatisfy(\.isHexDigit)
        else { return false }

        let type = fields[3].lowercased()
        let value = fields[4]
        guard !value.isEmpty, value.allSatisfy(\.isHexDigit) else { return false }
        if type == "bytes" {
            return value.count % 2 == 0
        }
        return ["byte", "short", "word", "double", "extended", "beshort", "beword", "bedouble"].contains(type)
            && value.count <= 16
    }

    /// Raw address:value hex format. Accepts optional exact or max size constraints.
    static func isRawAddressValue(
        _ code: String,
        addressHexChars: Int? = nil,
        valueHexChars: Int? = nil,
        maxAddressHexChars: Int? = nil,
        maxValueHexChars: Int? = nil
    ) -> Bool {
        guard code.contains(":"), !code.contains("?") else { return false }
        let parts = code.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }) else { return false }
        if let exact = addressHexChars, parts[0].count != exact { return false }
        if let exact = valueHexChars, parts[1].count != exact { return false }
        if let max = maxAddressHexChars, parts[0].count > max { return false }
        if let max = maxValueHexChars, parts[1].count > max { return false }
        return true
    }

    /// Raw address with compare: XXXX?XX:XX (exactly 10 chars)
    static func isRawAddressValueWithCompare(_ code: String) -> Bool {
        guard code.count == 10,
              code[code.index(code.startIndex, offsetBy: 4)] == "?",
              code[code.index(code.startIndex, offsetBy: 7)] == ":"
        else { return false }
        let addr = code.prefix(4)
        let comp = code[code.index(code.startIndex, offsetBy: 5)..<code.index(code.startIndex, offsetBy: 7)]
        let val = code.suffix(2)
        return addr.allSatisfy(\.isHexDigit) && comp.allSatisfy(\.isHexDigit) && val.allSatisfy(\.isHexDigit)
    }

    /// NES Pro Action Rocky: exactly 8 hex characters, scrambled encoding (Nestopia only)
    static func isNESProActionRockyCode(_ code: String) -> Bool {
        return code.count == 8 && code.allSatisfy(\.isHexDigit)
    }

    /// SMS/GG Game Genie: XX-XXX (short) or XXX-XXX-XXX (long), hex chars with dashes
    static func isSMSGameGenieCode(_ code: String) -> Bool {
        guard code.contains("-") else { return false }
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }
    }

    /// GB GameShark: exactly 8 hex characters (e.g., 01FF4AD8)
    static func isGBGameSharkCode(_ code: String) -> Bool {
        return code.count == 8 && code.allSatisfy(\.isHexDigit)
    }

    private static let nesGameGenieChars = Set("AEPOZXLUGKISTVYN")

    /// NES Game Genie: 6 or 8 letters from AEPOZXLUGKISTVYN
    static func isNESGameGenieCode(_ code: String) -> Bool {
        let upper = code.uppercased()
        return (upper.count == 6 || upper.count == 8)
            && upper.allSatisfy { nesGameGenieChars.contains($0) }
    }

    /// N64 GameShark: exactly 12 hex characters (8 address + 4 value, e.g. "8033B21D0064")
    static func isN64GameSharkCode(_ code: String) -> Bool {
        return code.count == 12 && code.allSatisfy(\.isHexDigit)
    }

    /// PSX GameShark: exactly 12 hex characters (type byte + 24-bit address + 16-bit value)
    static func isPSXGameSharkCode(_ code: String) -> Bool {
        return code.count == 12 && code.allSatisfy(\.isHexDigit)
    }

    /// Saturn GameShark/Action Replay: 12 hex characters, type nibble 1 (word write) or 3 (byte
    /// write) only — the only two operations Mednafen's `ss` cheat branch actually applies.
    static func isSaturnActionReplayCode(_ code: String) -> Bool {
        guard code.count == 12, code.allSatisfy(\.isHexDigit), let typeNibble = code.first else { return false }
        return typeNibble == "1" || typeNibble == "3"
    }

    /// GBA code: 12 hex (CodeBreaker), 16 hex (GameShark/PAR v3), or VBA (8hex:value)
    static func isGBACode(_ code: String) -> Bool {
        if code.contains(":") {
            // VBA format: 8-hex address : hex value
            let parts = code.split(separator: ":")
            return parts.count == 2 && parts[0].count == 8 && parts[0].allSatisfy(\.isHexDigit)
                && parts[1].allSatisfy(\.isHexDigit)
        }
        // CodeBreaker (12 hex) or GameShark/PAR v3 (16 hex)
        return (code.count == 12 || code.count == 16) && code.allSatisfy(\.isHexDigit)
    }

    /// SNES Game Genie: XXXX-XXXX (9 chars, dash at pos 4, hex digits)
    static func isSNESGameGenieCode(_ code: String) -> Bool {
        guard code.count == 9, code[code.index(code.startIndex, offsetBy: 4)] == "-" else { return false }
        let stripped = code.replacingOccurrences(of: "-", with: "")
        return stripped.count == 8 && stripped.allSatisfy(\.isHexDigit)
    }

    /// SNES Pro Action Replay: exactly 8 hex characters
    static func isSNESPARCode(_ code: String) -> Bool {
        return code.count == 8 && code.allSatisfy(\.isHexDigit)
    }

    /// NDS Action Replay: 16 hex chars per line (8 address + 8 value). DeSmuME strips non-hex internally.
    static func isNDSActionReplayCode(_ code: String) -> Bool {
        let hex = code.filter(\.isHexDigit)
        return !hex.isEmpty && hex.count.isMultiple(of: 16)
    }

    private static let genesisGameGenieChars = Set("ABCDEFGHJKLMNPRSTVWXYZ0123456789")

    /// Genesis Game Genie: XXXX-XXXX (9 chars with dash at pos 4, from alphabet without I/O/Q/U)
    static func isGenesisGameGenieCode(_ code: String) -> Bool {
        guard code.count == 9, code[code.index(code.startIndex, offsetBy: 4)] == "-" else { return false }
        let stripped = code.replacingOccurrences(of: "-", with: "").uppercased()
        return stripped.count == 8 && stripped.allSatisfy { genesisGameGenieChars.contains($0) }
    }

    /// Genesis Patch/PAR: XXXXXX:XXXX (6 hex address + colon + up to 4 hex value)
    static func isGenesisPARCode(_ code: String) -> Bool {
        guard code.contains(":") else { return false }
        let parts = code.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts[0].count == 6 && parts[0].allSatisfy(\.isHexDigit)
            && parts[1].count >= 1 && parts[1].count <= 4 && parts[1].allSatisfy(\.isHexDigit)
    }

    /// SMS/GG Action Replay: XXXX-XXXX (2 groups of 4 hex chars)
    static func isSMSActionReplayCode(_ code: String) -> Bool {
        guard code.contains("-") else { return false }
        let parts = code.split(separator: "-")
        return parts.count == 2 && parts.allSatisfy { $0.count == 4 && $0.allSatisfy(\.isHexDigit) }
    }

    /// PCE (Mednafen): 6-hex address + 2-hex value, address must land in a real RAM window —
    /// either the paged form (page F8-FB, slot offset 0x2000-0x3FFF, e.g. F82DBA:02) or the
    /// linear physical form `setCheat` converts paged addresses into (0x1F0000-0x1F7FFF, e.g. 1F0083:02).
    static func isPCECode(_ code: String) -> Bool {
        guard isRawAddressValue(code, addressHexChars: 6, valueHexChars: 2),
              let addr = UInt32(code.prefix(6), radix: 16)
        else { return false }
        let page = (addr >> 16) & 0xFF
        let offset = addr & 0xFFFF
        if (0xF8...0xFB).contains(page) && (0x2000...0x3FFF).contains(offset) {
            return true
        }
        return (0x1F0000...0x1F7FFF).contains(addr)
    }
}
