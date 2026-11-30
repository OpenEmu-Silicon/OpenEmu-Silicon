// Copyright (c) 2026, OpenEmu Team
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
@testable import OpenEmu

/// The name shown on the "Getting <game> ready" card has the region, language and revision tags removed.
@MainActor
final class GameLoadingHUDTests: XCTestCase {

    func testTagsAreRemoved() {
        XCTAssertEqual(GameLoadingHUD.shortName("Legend of Zelda, The - Ocarina of Time 3D (USA) (En,Fr,Es) (Rev 1)"),
                       "Legend of Zelda, The - Ocarina of Time 3D")
        XCTAssertEqual(GameLoadingHUD.shortName("Super Mario 64 (USA).z64"), "Super Mario 64.z64")
        XCTAssertEqual(GameLoadingHUD.shortName("Sonic [!]"), "Sonic")
    }

    func testPlainNamesStayAsTheyAre() {
        XCTAssertEqual(GameLoadingHUD.shortName("Frogger"), "Frogger")
        XCTAssertEqual(GameLoadingHUD.shortName("  Contra  "), "Contra")
    }

    func testANameThatIsOnlyTagsIsNotLeftEmpty() {
        XCTAssertEqual(GameLoadingHUD.shortName("(USA)"), "(USA)")
        XCTAssertEqual(GameLoadingHUD.shortName(""), "")
    }
}
