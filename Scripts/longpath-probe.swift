// What Windows Foundation and Win32 do with a path longer than MAX_PATH (260
// characters) on a machine whose `LongPathsEnabled` is off, as most are. A
// Mac takes 1024. Docs/mac-file-semantics.md, "Long paths", reports what it
// printed.
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc Scripts\longpath-probe.swift -o $env:TEMP\longpath-probe.exe
//     & $env:TEMP\longpath-probe.exe
//
// It works in one folder of its own in the temporary directory and removes it
// at the end. Every row is a path-taking member LAD calls (its sources and its
// tests), given a path or URL of about 300 and of about 1000 characters, as
// Foundation writes it (`C:/...`). `replaceItemAt` traps in Windows
// Foundation at any length and is left out.

import Foundation
import WinSDK

func describe(_ body: () throws -> Any?) -> String {
    do {
        switch try body() {
        case nil: return "nil"
        case let flag as Bool: return flag ? "true" : "false"
        case let data as Data: return "\(data.count) bytes"
        case let some?: return "\(some)"
        }
    } catch {
        let ns = error as NSError
        let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? Error).map { " (\($0))" } ?? ""
        return "throws \(ns.domain) \(ns.code)\(underlying)"
    }
}

var rows: [(String, [String])] = []
func row(_ label: String, _ result: String) {
    if let index = rows.firstIndex(where: { $0.0 == label }) { rows[index].1.append(result) } else { rows.append((label, [result])) }
}

func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }

/// The path Win32 is given: backslashes.
func windows(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

let manager = FileManager.default
let base = manager.temporaryDirectory.appendingPathComponent("wsu-longpath-\(UUID().uuidString.prefix(8))")
try manager.createDirectory(at: base, withIntermediateDirectories: false)

for target in [150, 300, 1000] {
    let root = base.appendingPathComponent("\(target)")
    var folder = root
    while folder.path.count < target - 70 { folder.appendPathComponent(String(repeating: "d", count: 40)) }
    let file = folder.appendingPathComponent(String(repeating: "f", count: 60) + ".json")
    row("length of the folder / the file", "\(folder.path.count) / \(file.path.count)")

    // Win32 itself.
    row("`GetFullPathNameW` of the file, no prefix, length", describe { () -> Int in
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        return Int(GetFullPathNameW(wide(windows(file)), DWORD(buffer.count), &buffer, nil))
    })

    // Making.
    row("`createDirectory(at:withIntermediateDirectories: true)`", describe { try manager.createDirectory(at: folder, withIntermediateDirectories: true); return "ok" })
    let sub = folder.appendingPathComponent("sub")
    row("`createDirectory(atPath:withIntermediateDirectories: false)`", describe { try manager.createDirectory(atPath: sub.path, withIntermediateDirectories: false); return "ok" })
    row("`CreateDirectoryW`, no prefix", describe { CreateDirectoryW(wide(windows(folder) + "\\w32"), nil) ? "ok" : "error \(GetLastError())" })
    row("`CreateDirectoryW`, `\\\\?\\` prefix", describe { CreateDirectoryW(wide("\\\\?\\" + windows(folder) + "\\w32p"), nil) ? "ok" : "error \(GetLastError())" })
    row("`Data.write(to:)`", describe { try Data("x".utf8).write(to: file); return "ok" })
    row("`Data.write(to:options: .atomic)`", describe { try Data("y".utf8).write(to: file, options: .atomic); return "ok" })
    row("`String.write(to:atomically: true)`", describe { try "z".write(to: file, atomically: true, encoding: .utf8); return "ok" })
    let other = folder.appendingPathComponent("other.txt")
    row("`String.write(toFile:atomically: false)`", describe { try "o".write(toFile: other.path, atomically: false, encoding: .utf8); return "ok" })
    row("`createFile(atPath:contents:)`", describe { manager.createFile(atPath: folder.appendingPathComponent("made.bin").path, contents: Data([1])) })

    // Asking.
    row("`fileExists(atPath:)`", describe { manager.fileExists(atPath: file.path) })
    row("`fileExists(atPath:isDirectory:)`", describe { () -> String in
        var isDirectory: ObjCBool = false
        return "\(manager.fileExists(atPath: folder.path, isDirectory: &isDirectory)), \(isDirectory.boolValue)"
    })
    row("`isReadableFile` / `isWritableFile` / `isDeletableFile` / `isExecutableFile`", describe {
        "\(manager.isReadableFile(atPath: file.path)) / \(manager.isWritableFile(atPath: file.path)) / " +
            "\(manager.isDeletableFile(atPath: file.path)) / \(manager.isExecutableFile(atPath: file.path))"
    })
    row("`attributesOfItem(atPath:)[.size]`", describe { try manager.attributesOfItem(atPath: file.path)[.size] })
    row("`setAttributes([.modificationDate:], ofItemAtPath:)`", describe { try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path); return "ok" })
    for (name, key) in [("isDirectoryKey", URLResourceKey.isDirectoryKey), ("isRegularFileKey", .isRegularFileKey),
                        ("isSymbolicLinkKey", .isSymbolicLinkKey), ("contentModificationDateKey", .contentModificationDateKey),
                        ("fileSizeKey", .fileSizeKey), ("totalFileAllocatedSizeKey", .totalFileAllocatedSizeKey), ("isHiddenKey", .isHiddenKey)] {
        row("`resourceValues(forKeys: [.\(name)])`", describe { try file.resourceValues(forKeys: [key]).allValues.count })
    }
    let extended = URL(fileURLWithPath: "\\\\?\\" + windows(file))
    row("A `\\\\?\\` URL: `path`, its first 8 characters", describe { String(extended.path.prefix(8)) })
    row("A `\\\\?\\` URL: `resourceValues` of the seven keys", describe { () -> String in
        let values = try extended.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
            .totalFileAllocatedSizeKey, .isHiddenKey])
        return "\(values.allValues.count) values; isRegularFile \(values.isRegularFile.map(String.init) ?? "nil"), " +
            "fileSize \(values.fileSize.map(String.init) ?? "nil")"
    })
    row("A `\\\\?\\` URL: `FileHandle(forReadingFrom:)`", describe { let h = try FileHandle(forReadingFrom: extended); defer { try? h.close() }; return try h.readToEnd() })
    row("`enumerator(atPath:)` of the `\\\\?\\` path, items", describe { manager.enumerator(atPath: "\\\\?\\" + windows(root))?.allObjects.count })
    row("`checkResourceIsReachable()`", describe { try file.checkResourceIsReachable() })
    row("`resolvingSymlinksInPath()`, the same path", describe { file.resolvingSymlinksInPath().path == file.path })
    row("`standardizedFileURL`, the same path", describe { file.standardizedFileURL.path == file.path })

    // Reading.
    row("`Data(contentsOf:)`", describe { try Data(contentsOf: file) })
    row("`Data(contentsOf:options: .alwaysMapped)`", describe { try Data(contentsOf: file, options: .alwaysMapped) })
    row("`String(contentsOf:encoding:)`", describe { try String(contentsOf: file, encoding: .utf8) })
    row("`String(contentsOfFile:encoding:)`", describe { try String(contentsOfFile: file.path, encoding: .utf8) })
    row("`contents(atPath:)`", describe { manager.contents(atPath: file.path) })
    row("`contentsOfDirectory(atPath:)`", describe { try manager.contentsOfDirectory(atPath: folder.path).count })
    row("`contentsOfDirectory(at:includingPropertiesForKeys:)`", describe { try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]).count })
    row("`enumerator(atPath:)`, items", describe { manager.enumerator(atPath: root.path)?.allObjects.count })
    row("`enumerator(at:includingPropertiesForKeys:)`, items", describe { manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects.count })
    row("`subpathsOfDirectory(atPath:)`, items", describe { try manager.subpathsOfDirectory(atPath: root.path).count })

    // Handles.
    row("`FileHandle(forReadingFrom:)`", describe { let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }; return try h.readToEnd() })
    row("`FileHandle(forWritingTo:)`", describe { let h = try FileHandle(forWritingTo: file); try h.close(); return "ok" })
    row("`FileHandle(forUpdating:)`", describe { let h = try FileHandle(forUpdating: file); try h.close(); return "ok" })
    row("`FileHandle(forReadingAtPath:)`", describe { FileHandle(forReadingAtPath: file.path).map { try? $0.close(); return "ok" } })
    row("`FileHandle(forWritingAtPath:)`", describe { FileHandle(forWritingAtPath: file.path).map { try? $0.close(); return "ok" } })
    row("`FileHandle(forUpdatingAtPath:)`", describe { FileHandle(forUpdatingAtPath: file.path).map { try? $0.close(); return "ok" } })
    row("`CreateFileW`, no prefix", describe { () -> String in
        let handle = CreateFileW(wide(windows(file)), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        guard let handle, handle != INVALID_HANDLE_VALUE else { return "error \(GetLastError())" }
        CloseHandle(handle)
        return "ok"
    })
    row("`CreateFileW`, `\\\\?\\` prefix", describe { () -> String in
        let handle = CreateFileW(wide("\\\\?\\" + windows(file)), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        guard let handle, handle != INVALID_HANDLE_VALUE else { return "error \(GetLastError())" }
        CloseHandle(handle)
        return "ok"
    })

    // Copying, moving, linking, removing.
    let copy = folder.appendingPathComponent("copy.json")
    row("`copyItem(at:to:)`, a file", describe { try manager.copyItem(at: file, to: copy); return "ok" })
    row("`copyItem(at:to:)`, a folder", describe { try manager.copyItem(at: sub, to: folder.appendingPathComponent("subcopy")); return "ok" })
    let moved = folder.appendingPathComponent("moved.json")
    row("`moveItem(at:to:)`, a file", describe { try manager.moveItem(at: copy, to: moved); return "ok" })
    row("`moveItem(at:to:)`, a folder", describe { try manager.moveItem(at: folder.appendingPathComponent("subcopy"), to: folder.appendingPathComponent("submoved")); return "ok" })
    row("`linkItem(at:to:)`", describe { try manager.linkItem(at: moved, to: folder.appendingPathComponent("hard.json")); return "ok" })
    row("`createSymbolicLink(at:withDestinationURL:)`", describe { try manager.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: file); return "ok" })
    row("`url(for: .itemReplacementDirectory, appropriateFor:create: true)`", describe { () -> String in
        let made = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        try? manager.removeItem(at: made)
        return "ok"
    })
    row("`removeItem(at:)`, a file", describe { try manager.removeItem(at: moved); return "ok" })
    row("`removeItem(at:)`, a folder of files and folders", describe { try manager.removeItem(at: root); return "ok" })
    row("gone", describe { !manager.fileExists(atPath: root.path) })
}

try? manager.removeItem(at: base)
if manager.fileExists(atPath: base.path) {
    // Past MAX_PATH only the extended form reaches what is left.
    print("could not remove \(base.path)")
}

print("| Member | About 150 characters | About 300 characters | About 1000 characters |")
print("| --- | --- | --- | --- |")
for (label, results) in rows { print("| \(label) | " + results.joined(separator: " | ") + " |") }
