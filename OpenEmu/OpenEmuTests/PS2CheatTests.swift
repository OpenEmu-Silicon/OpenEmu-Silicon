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

import XCTest
import OpenEmuBase
@testable import OpenEmu

/// PS2 cheat codes on the app side: what the Add Cheat dialog and imported cheats accept, and the
/// raw codes Cheat Search writes. The PCSX2 core's own parser (PCSX2/OEPS2CheatCode.m, tested by
/// Scripts/test-ps2-cheat-code.sh) must accept everything accepted here.
final class PS2CheatTests: XCTestCase {

    private func isValid(_ code: String) -> Bool {
        CheatCodeValidator.isValid(code: code, systemIdentifier: OESystemIdentifierPS2, coreIdentifier: "org.openemu.PCSX2")
    }

    private func searchCode(_ raw: String) -> OEGameDocument.ConvertedCheat {
        OEGameDocument.convertCheatSearchCode(raw, for: OESystemIdentifierPS2, addressBytes: 4, minDataBytes: 1)
    }

    func testAcceptsRawPairsAndPnachLines() {
        XCTAssertTrue(isValid("2032A4E4 00000063"))
        XCTAssertTrue(isValid("1032A4E4 0000270F\n2032A4E8 00000063"))
        XCTAssertTrue(isValid("1032A4E4 0000270F+2032A4E8 00000063"))
        XCTAssertTrue(isValid("D0123456 0000FFFE 2032A4E8 00000063"))
        XCTAssertTrue(isValid("patch=1,EE,2032A4E4,extended,00000063"))
        XCTAssertTrue(isValid("  Patch = 0 , ee , 0010BC88 , Word , 48468800  // infinite health"))
        XCTAssertTrue(isValid("patch=1,IOP,00012345,bytes,DEADBEEF"))
        XCTAssertTrue(isValid("// header\n2032A4E4 00000063\n"))
    }

    func testRejectsCodesTheCoreCannotRead() {
        XCTAssertFalse(isValid(""))
        XCTAssertFalse(isValid("// only a comment"))
        XCTAssertFalse(isValid("2032A4E4"))
        XCTAssertFalse(isValid("2032A4E4 0063"))
        XCTAssertFalse(isValid("0x2032A4E4 00000063"))
        XCTAssertFalse(isValid("ABCD-EF01-23456"))
        XCTAssertFalse(isValid("2032A4E4 00000063\nZZZZZZZZ 00000000"))
        XCTAssertFalse(isValid("patch=4,EE,2032A4E4,word,00000063"))
        XCTAssertFalse(isValid("patch=1,VU,2032A4E4,word,00000063"))
        XCTAssertFalse(isValid("patch=1,EE,2032A4E4,long,00000063"))
        XCTAssertFalse(isValid("patch=1,EE,2032A4E4,word"))
        XCTAssertFalse(isValid("gsaspectratio=16:9"))
        XCTAssertFalse(isValid("[Group]\npatch=1,EE,2032A4E4,word,00000063"))
    }

    func testCheatSearchWritesRawCodesBySize() {
        XCTAssertEqual(searchCode("0032A4E4:63").code, "0032A4E4 00000063")
        XCTAssertEqual(searchCode("0032A4E4:270F").code, "1032A4E4 0000270F")
        XCTAssertEqual(searchCode("0032A4E4:0001E240").code, "2032A4E4 0001E240")
        XCTAssertEqual(searchCode("0032A4E4:01E240").code, "1032A4E4 0000E240+0032A4E6 00000001",
                       "3 bytes: a 16-bit write of the low bytes, then the high byte, leaving the 4th byte alone")
        XCTAssertEqual(searchCode("0032A4E4:63").type, OECheatTypeRaw)
    }

    func testCheatSearchCodesAreValidPS2Codes() {
        for raw in ["01FFFFFF:FF", "00000000:FFFF", "00100000:01E240", "0032A4E4:DEADBEEF"] {
            XCTAssertTrue(isValid(searchCode(raw).code), "Cheat Search output \(searchCode(raw).code) must be accepted")
        }
    }
}
