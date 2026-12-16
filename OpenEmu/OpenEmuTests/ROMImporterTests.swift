// Copyright (c) 2021, OpenEmu Team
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
import OpenEmuSystem
import OpenEmuKit

extension XCTestCase {
    /// Returns the app's library, creating a throwaway one first if the test host did not load any.
    /// A host started by `xcodebuild test` on a fresh machine (CI) has no library, and force-unwrapping
    /// `OELibraryDatabase.default` there crashes the whole test run.
    /// The saved library path is restored so the debug app does not keep pointing at the temporary folder.
    @discardableResult
    func ensureTestLibrary() throws -> OELibraryDatabase {
        // Another test (CoverArtSyncTests) loads a library from a temporary folder and deletes the folder afterwards, but the
        // app keeps that library as its default. Reusing it gives a library with no database, so only reuse one whose
        // database file is still there.
        if let existing = OELibraryDatabase.default,
           let storeURL = existing.mainThreadContext.persistentStoreCoordinator?.persistentStores.first?.url,
           FileManager.default.fileExists(atPath: storeURL.path) {
            return existing
        }
        let defaults = UserDefaults.standard
        let savedPath = defaults.object(forKey: OELibraryDatabase.databasePathKey)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenEmu-TestLibrary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            if let savedPath { defaults.set(savedPath, forKey: OELibraryDatabase.databasePathKey) }
            else { defaults.removeObject(forKey: OELibraryDatabase.databasePathKey) }
        }
        try OELibraryDatabase.load(from: folder)
        return try XCTUnwrap(OELibraryDatabase.default, "Could not create a test library")
    }
}

class ROMImporterTests: XCTestCase {

    func testDreamcastGDIContentHashUsesReferencedTracks() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenEmu-GDIHashTests-")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let firstGDI = try makeDreamcastGDITestFolder(at: rootURL.appendingPathComponent("Crazy Taxi", isDirectory: true), trackPayload: "crazy taxi")
        let secondGDI = try makeDreamcastGDITestFolder(at: rootURL.appendingPathComponent("18 Wheeler", isDirectory: true), trackPayload: "18 wheeler")

        XCTAssertEqual(try FileManager.default.hashFile(at: firstGDI), try FileManager.default.hashFile(at: secondGDI))
        XCTAssertNotEqual(ImportOperation.dreamcastGDIContentHash(at: firstGDI), ImportOperation.dreamcastGDIContentHash(at: secondGDI))
    }

    func testDreamcastGDIContentHashMatchesIdenticalTrackContent() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenEmu-GDIHashTests-")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let firstGDI = try makeDreamcastGDITestFolder(at: rootURL.appendingPathComponent("First", isDirectory: true), trackPayload: "same game")
        let secondGDI = try makeDreamcastGDITestFolder(at: rootURL.appendingPathComponent("Second", isDirectory: true), trackPayload: "same game")

        XCTAssertEqual(ImportOperation.dreamcastGDIContentHash(at: firstGDI), ImportOperation.dreamcastGDIContentHash(at: secondGDI))
    }

    private func makeDreamcastGDITestFolder(at folderURL: URL, trackPayload: String) throws -> URL {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let gdiURL = folderURL.appendingPathComponent("disc.gdi")
        let descriptor = """
        3
        1 0 4 2048 track01.bin 0
        2 450 0 2352 track02.raw 0
        3 45150 4 2048 track03.bin 0
        """
        try descriptor.write(to: gdiURL, atomically: true, encoding: .utf8)
        try "common metadata".data(using: .utf8)!.write(to: folderURL.appendingPathComponent("track01.bin"))
        try trackPayload.data(using: .utf8)!.write(to: folderURL.appendingPathComponent("track02.raw"))
        try "more common metadata".data(using: .utf8)!.write(to: folderURL.appendingPathComponent("track03.bin"))

        return gdiURL
    }

    func testArchiveUnarchiveOperationQueue() throws {
        let ri = ROMImporter(database: try ensureTestLibrary())

        let data: Data!
        let url1 = URL(string: "file://url/op1")!
        let url2 = URL(string: "file://url/op2")!

        do {
            var ops: [ImportOperation] = []
            var op: ImportOperation

            op = ImportOperation(url: url1, sourceURL: url1)
            ops.append(op)

            op = ImportOperation(url: url2, sourceURL: url2)
            ops.append(op)

            data = ri._data(forOperationQueue: ops)
            XCTAssertNotNil(data)
        }

        do {
            let ops: [ImportOperation]! = ri._operationQueue(from: data)
            XCTAssertNotNil(ops)
            XCTAssertEqual(ops.count, 2)
            var op: ImportOperation

            op = ops[0]
            XCTAssertEqual(op.url.absoluteString, url1.absoluteString)
            XCTAssertEqual(op.sourceURL.absoluteString, url1.absoluteString)

            op = ops[1]
            XCTAssertEqual(op.url.absoluteString, url2.absoluteString)
            XCTAssertEqual(op.sourceURL.absoluteString, url2.absoluteString)
        }
    }
}

class MultiDiscM3UTests: XCTestCase {

    private func makeDiscSet(in folder: URL, sega: Bool) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var first: URL?
        for n in 1...2 {
            let name = "Game (Disc \(n))"
            var bytes = Data(count: 2352 * 2)
            if sega { bytes.replaceSubrange(0..<16, with: Data("SEGADISCSYSTEM  ".utf8)) }
            try bytes.write(to: folder.appendingPathComponent("\(name).bin"))
            let cue = "FILE \"\(name).bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n"
            let cueURL = folder.appendingPathComponent("\(name).cue")
            try cue.write(to: cueURL, atomically: true, encoding: .utf8)
            if first == nil { first = cueURL }
        }
        return try XCTUnwrap(first)
    }

    // #805: Sega CD can't open an .m3u, so multi-disc Sega CD sets must import each .cue.
    func testSegaCDMultiDiscDoesNotCreateM3U() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OE-805-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cue = try makeDiscSet(in: folder, sega: true)

        // Control: the Sega CD system must recognise this fake disc, otherwise the checks below would pass
        // without testing anything (no plugin loaded, or the disc not parsed).
        let plugin = try XCTUnwrap(OESystemPlugin.allPlugins.first { $0.systemIdentifier == "openemu.system.scd" },
                                   "Sega CD system plugin is not loaded in the test host")
        let controller = try XCTUnwrap(plugin.controller)
        XCTAssertEqual(controller.canHandle(try OEFile(url: cue)), .yes)

        XCTAssertNil(ImportOperation.tryMultiDiscM3UAutoCreate(at: cue))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Game.m3u").path))
    }
}

/// A dropped PS2 BIOS must be recognised by content (#866), with the same rule the PS2 core uses.
final class PS2BIOSRecognitionTests: XCTestCase {
    /// 4 MB of zeros with a ROMDIR table at 0x2700: RESET, ROMDIR, then ROMVER if asked.
    private func fakeBIOS(size: Int = 4 * 1024 * 1024, withROMVER: Bool = true) -> Data {
        var data = Data(count: size)
        func put(_ name: String, at offset: Int) {
            let bytes = Array(name.utf8)
            data.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        let table = 0x2700
        put("RESET", at: table)
        put("ROMDIR", at: table + 16)
        if withROMVER {
            put("ROMVER", at: table + 32)
        }
        return data
    }

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLongNamedPS2BIOSIsRecognised() throws {
        let url = try write(fakeBIOS(), named: "SCPH-39001_BIOS_V7_USA_160.bin")
        XCTAssertTrue(BIOSFile.isPS2BIOSImage(at: url))
    }

    func testTableWithoutROMVERIsNotAPS2BIOS() throws {
        let url = try write(fakeBIOS(withROMVER: false), named: "other.bin")
        XCTAssertFalse(BIOSFile.isPS2BIOSImage(at: url))
    }

    func testSmallFileIsNotAPS2BIOS() throws {
        let url = try write(fakeBIOS(size: 512 * 1024), named: "scph1001.bin")
        XCTAssertFalse(BIOSFile.isPS2BIOSImage(at: url))
    }

    func testEmptyFileOfPS2SizeIsNotAPS2BIOS() throws {
        let url = try write(Data(count: 4 * 1024 * 1024), named: "game.bin")
        XCTAssertFalse(BIOSFile.isPS2BIOSImage(at: url))
    }
}
