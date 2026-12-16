/*
 Copyright (c) 2020, OpenEmu Team

 Redistribution and use in source and binary forms, with or without
 modification, are permitted provided that the following conditions are met:
     * Redistributions of source code must retain the above copyright
       notice, this list of conditions and the following disclaimer.
     * Redistributions in binary form must reproduce the above copyright
       notice, this list of conditions and the following disclaimer in the
       documentation and/or other materials provided with the distribution.
     * Neither the name of the OpenEmu Team nor the
       names of its contributors may be used to endorse or promote products
       derived from this software without specific prior written permission.

 THIS SOFTWARE IS PROVIDED BY OpenEmu Team ''AS IS'' AND ANY
 EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 DISCLAIMED. IN NO EVENT SHALL OpenEmu Team BE LIABLE FOR ANY
 DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
  LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
  SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

import Foundation
import OpenEmuKit

extension Notification.Name {
    /// Posted whenever a new BIOS file was successfully imported.
    ///
    /// The userInfo dictionary contains the following keys: `Description`, `Name`, `MD5` and `Size`
    static let didImportBIOSFile = Notification.Name("OEDidImportBIOSFile")
}

/// Detects and imports BIOS files.
enum BIOSFile {
    
    static let biosFolderURL = URL.oeApplicationSupportDirectory
                                .appendingPathComponent("BIOS", isDirectory: true)
    
    // MARK: - File Handling
    
    /// Determine if BIOS file exists and has correct MD5 hash.
    /// - Parameter fileInfo: Dictionary containing "Name" and "MD5" keys.
    /// - Returns: Returns `true` if file exists with correct MD5.
    static func isBIOSFileAvailable(withFileInfo fileInfo: [String: Any]) -> Bool {

        let biosSystemFilename = fileInfo["Name"] as! String
        let biosSystemMD5 = fileInfo["MD5"] as! String

        let destinationURL = biosFolderURL.appendingPathComponent(biosSystemFilename, isDirectory: false)

        let isReachable = (try? destinationURL.checkResourceIsReachable()) ?? false
        guard isReachable else { return false }

        do {
            let md5 = try FileManager.default.hashFile(at: destinationURL)
            return md5.caseInsensitiveCompare(biosSystemMD5) == .orderedSame
        } catch {
            return false
        }
    }
    
    /// Moves a BIOS file with the specified file name to the trash.
    /// - Parameter fileName: File name of the BIOS file to be deleted.
    /// - Returns: Returns `true` if a BIOS file with the given name was found and successfully moved to the trash.
    @discardableResult
    static func deleteBIOSFile(withFileName fileName: String) -> Bool {
        
        let destinationURL = biosFolderURL.appendingPathComponent(fileName, isDirectory: false)
        
        let isReachable = (try? destinationURL.checkResourceIsReachable()) ?? false
        if isReachable {
            DLog("Deleting \(destinationURL)")
            do {
                try FileManager.default.trashItem(at: destinationURL, resultingItemURL: nil)
                return true
            } catch {
                DLog("\(error)")
                return false
            }
        } else {
            return false
        }
    }
    
    /// Check if all files required by the current core plug-in are available.
    /// - Parameter systemIdentifier: Array of dictionaries describing the files. The following dictionary keys are used:
    ///     * "Name"
    ///     * "Description"
    ///     * "Optional"
    /// - Returns: Returns `true` if all required files exist. Otherwise, returns `false` and displays a user alert.
    static func requiredFilesAvailable(forSystemIdentifier systemIdentifier: [[String: Any]]) -> Bool {

        // Group entries by filename. Multiple entries with the same name represent alternate valid
        // hashes — the user only needs one matching variant, not one per entry.
        var fileGroups: [String: [[String: Any]]] = [:]
        for entry in systemIdentifier {
            let name = entry["Name"] as! String
            fileGroups[name, default: []].append(entry)
        }

        var missingFileStatus = false
        var missingFilesList = ""

        let sortedFilenames = fileGroups.keys.sorted { $0.compare($1, options: .caseInsensitive) == .orderedAscending }

        for filename in sortedFilenames {
            let entries = fileGroups[filename]!
            let biosDescription = entries.first!["Description"] as! String
            let biosOptional = entries.contains { ($0["Optional"] as? Bool) == true }

            let destinationURL = biosFolderURL.appendingPathComponent(filename, isDirectory: false)
            let isReachable = (try? destinationURL.checkResourceIsReachable()) ?? false

            guard isReachable, let md5 = try? FileManager.default.hashFile(at: destinationURL) else {
                if !biosOptional {
                    missingFileStatus = true
                    missingFilesList += "\(biosDescription)\n\t\"\(filename)\"\n\n"
                }
                continue
            }

            let matchesAny = entries.contains { entry in
                let hash = entry["MD5"] as! String
                return md5.caseInsensitiveCompare(hash) == .orderedSame
            }

            if !matchesAny {
                DLog("Incorrect MD5 for \(filename), deleting \(destinationURL)")
                try? FileManager.default.removeItem(at: destinationURL)
                if !biosOptional {
                    missingFileStatus = true
                    missingFilesList += "\(biosDescription)\n\t\"\(filename)\"\n\n"
                }
            }
        }

        guard !missingFileStatus else {
            if OEAlert.missingBIOSFiles(missingFilesList).runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.open(.userGuideBIOSFiles)
            }
            return false
        }

        return true
    }
    
    /// Determine if the file at the given URL is a BIOS file and, if so, copy it to the BIOS folder.
    /// - Parameter url: URL of the file.
    /// - Returns: Returns `true` if the file is a BIOS file and was copied successfully.
    static func checkIfBIOSFileAndImport(at url: URL) -> Bool {
        do {
            let md5 = try FileManager.default.hashFile(at: url)
            return checkIfBIOSFileAndImport(at: url, withMD5: md5)
        } catch {
            return false
        }
    }
    
    /// Determine if the file at the given URL with the given MD5 is a BIOS file and, if so, copy it to the BIOS folder.
    /// - Parameter url: The URL of the file.
    /// - Parameter md5: The MD5 hash of the file.
    /// - Returns: Returns `true` if the file is a BIOS file, the MD5 hash matched, and the file was copied successfully.
    static func checkIfBIOSFileAndImport(at url: URL, withMD5 md5: String) -> Bool {
        
        let fileManager = FileManager.default
        
        // Copy known BIOS/system files to BIOS folder.
        for validFile in OECorePlugin.requiredFiles {
            
            let biosSystemFilename = validFile["Name"] as! String
            let biosSystemFileMD5 = validFile["MD5"] as! String
            
            let destinationURL = biosFolderURL.appendingPathComponent(biosSystemFilename, isDirectory: false)
            
            if md5.caseInsensitiveCompare(biosSystemFileMD5) == .orderedSame {
                
                do {
                    try fileManager.createDirectory(at: biosFolderURL, withIntermediateDirectories: true)
                } catch {
                    DLog("Could not create directory before copying bios at \(url)")
                    DLog("\(error)")
                }
                
                do {
                    try fileManager.copyItem(at: url, to: destinationURL)
                } catch {
                    DLog("Could not copy BIOS file \(url) to \(destinationURL)")
                    DLog("\(error)")
                }
                
                NotificationCenter.default.post(Notification(name: .didImportBIOSFile, userInfo: validFile))
                return true
            }
        }
        
        if isPS2BIOSImage(at: url) {
            return importPS2BIOS(at: url, withMD5: md5)
        }
        
        return false
    }
    
    // MARK: - PlayStation 2
    
    /// There are dozens of regional PS2 BIOS versions and the PS2 core lists none of them by MD5, so a
    /// dropped PS2 BIOS was not recognised, fell through to system detection and was imported as an
    /// Arcade game (#866). Recognise it by content instead, with the same rule the PS2 core uses when it
    /// picks a BIOS from the BIOS folder (PCSX2/OEPS2BIOSSelection.m): a file of 1 to 8 MB with a ROMDIR
    /// table that starts at a "RESET" entry and lists a "ROMVER" entry.
    static func isPS2BIOSImage(at url: URL) -> Bool {
        guard
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size >= 1024 * 1024, size <= 8 * 1024 * 1024,
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return false }
        return hasPS2RomdirWithROMVER(data)
    }
    
    /// The ROMDIR table is made of 16-byte entries (a 10-byte name, then a u16 and a u32) and ends at an
    /// entry whose name is empty. Same check as `HasPS2RomdirWithROMVER` in PCSX2/OEPS2BIOSSelection.m.
    static func hasPS2RomdirWithROMVER(_ data: Data) -> Bool {
        let reset: [UInt8] = Array("RESET".utf8) + [UInt8](repeating: 0, count: 5)
        let romver: [UInt8] = Array("ROMVER".utf8) + [UInt8](repeating: 0, count: 4)
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let length = raw.count
            func name(_ expected: [UInt8], isAt offset: Int) -> Bool {
                for i in 0..<10 where raw[offset + i] != expected[i] {
                    return false
                }
                return true
            }
            var offset = 0
            while offset + 16 <= length {
                if name(reset, isAt: offset) {
                    var entry = offset
                    while entry + 16 <= length && raw[entry] != 0 {
                        if name(romver, isAt: entry) {
                            return true
                        }
                        entry += 16
                    }
                    return false
                }
                offset += 16
            }
            return false
        }
    }
    
    /// Copies a PS2 BIOS into the BIOS folder under its own name. The PS2 core only looks at `.bin`
    /// files there, so a dump with another extension gets `.bin` added.
    private static func importPS2BIOS(at url: URL, withMD5 md5: String) -> Bool {
        let fileManager = FileManager.default
        var fileName = url.lastPathComponent
        if url.pathExtension.caseInsensitiveCompare("bin") != .orderedSame {
            fileName += ".bin"
        }
        let destinationURL = biosFolderURL.appendingPathComponent(fileName, isDirectory: false)
        
        do {
            try fileManager.createDirectory(at: biosFolderURL, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.copyItem(at: url, to: destinationURL)
            }
        } catch {
            DLog("Could not copy PS2 BIOS file \(url) to \(destinationURL)")
            DLog("\(error)")
            return false
        }
        
        NotificationCenter.default.post(Notification(name: .didImportBIOSFile, userInfo: ["Name": fileName, "MD5": md5]))
        return true
    }
}
