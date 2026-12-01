// What Windows Foundation and Win32 do with the file and run-loop behaviours
// of work package 2.10: a file removed or renamed while the app holds it open,
// replacing one item with another, extended attributes kept as alternate data
// streams, and the run-loop modes AppKit adds. Docs/mac-file-semantics.md
// reports what it printed.
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc Scripts\file-semantics-probe.swift -o $env:TEMP\file-semantics-probe.exe
//     & $env:TEMP\file-semantics-probe.exe
//
// It works in one folder of its own in the temporary directory and removes it
// at the end. `FileManager.replaceItemAt` traps, so that row runs in a child
// process of the probe, and its exit status is the result.

import Foundation
import WinSDK

// MARK: Helpers

func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }

func describe(_ body: () throws -> Any?) -> String {
    do {
        switch try body() {
        case nil: return "nil"
        case let flag as Bool: return flag ? "true" : "false"
        case let data as Data: return "\(data.count) bytes"
        case let some?: return "\(some)"
        }
    } catch let failure as Win32Error {
        return "fails: \(failure)"
    } catch {
        let ns = error as NSError
        let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { " (\($0.domain) \($0.code))" } ?? ""
        return "throws \(ns.domain) \(ns.code)\(underlying)"
    }
}

var rows: [(String, String, String)] = []
func row(_ section: String, _ what: String, _ body: () throws -> Any?) { rows.append((section, what, describe(body))) }

struct Win32Error: Error, CustomStringConvertible {
    let code: DWORD
    var description: String { "Win32 error \(code)" }
}

func check(_ ok: Bool) throws { if !ok { throw Win32Error(code: GetLastError()) } }

func create(_ path: String, access: DWORD = DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
            share: DWORD = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
            disposition: DWORD = DWORD(OPEN_EXISTING), flags: DWORD = DWORD(FILE_FLAG_BACKUP_SEMANTICS)) throws -> HANDLE {
    let handle = CreateFileW(wide(path), access, share, nil, disposition, flags, nil)
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw Win32Error(code: GetLastError()) }
    return handle
}

func writeAll(_ handle: HANDLE, _ data: Data) throws {
    var written: DWORD = 0
    try data.withUnsafeBytes { try check(WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil)) }
}

func readAll(_ handle: HANDLE) throws -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        var read: DWORD = 0
        try check(ReadFile(handle, &buffer, DWORD(buffer.count), &read, nil))
        if read == 0 { return result }
        result.append(contentsOf: buffer[..<Int(read)])
    }
}

func basicInfo(_ path: String) throws -> FILE_BASIC_INFO {
    let handle = try create(path, access: DWORD(FILE_READ_ATTRIBUTES))
    defer { CloseHandle(handle) }
    var info = FILE_BASIC_INFO()
    try check(GetFileInformationByHandleEx(handle, FileBasicInfo, &info, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)))
    return info
}

func fileID(_ path: String) throws -> UInt64 {
    let handle = try create(path, access: DWORD(FILE_READ_ATTRIBUTES))
    defer { CloseHandle(handle) }
    var info = BY_HANDLE_FILE_INFORMATION()
    try check(GetFileInformationByHandle(handle, &info))
    return UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow)
}

func streams(_ path: String) -> [String] {
    var data = WIN32_FIND_STREAM_DATA()
    guard let find = FindFirstStreamW(wide(path), FindStreamInfoStandard, &data, 0), find != INVALID_HANDLE_VALUE else {
        return ["(none: Win32 error \(GetLastError()))"]
    }
    defer { FindClose(find) }
    var names: [String] = []
    repeat {
        let name = withUnsafeBytes(of: &data.cStreamName) { raw -> String in
            let units = raw.bindMemory(to: WCHAR.self)
            return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
        }
        names.append(name)
    } while FindNextStreamW(find, &data)
    return names
}

func writeFile(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }

func readFile(_ path: String) throws -> String { String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self) }

/// Renames by handle with POSIX semantics, replacing what is at `destination`.
func posixRename(_ source: String, to destination: String, replacing: Bool = true) throws {
    let handle = try create(source, access: DWORD(DELETE), flags: DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT))
    defer { CloseHandle(handle) }
    let name = Array(("\\??\\" + destination.replacingOccurrences(of: "/", with: "\\")).utf16)
    let rootOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.RootDirectory)!
    let lengthOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileNameLength)!
    let nameOffset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileName)!
    let size = max(nameOffset + name.count * 2 + 2, MemoryLayout<FILE_RENAME_INFO>.size)
    let information = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { information.deallocate() }
    information.initializeMemory(as: UInt8.self, repeating: 0, count: size)
    information.storeBytes(of: DWORD(replacing ? 0x1 | 0x2 : 0x2), as: DWORD.self)
    information.storeBytes(of: nil, toByteOffset: rootOffset, as: HANDLE?.self)
    information.storeBytes(of: DWORD(name.count * 2), toByteOffset: lengthOffset, as: DWORD.self)
    name.withUnsafeBytes { (information + nameOffset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    try check(SetFileInformationByHandle(handle, FILE_INFO_BY_HANDLE_CLASS(rawValue: 22), information, DWORD(size)))
}

// NtCreateFile, for opening a stream relative to an open file.
typealias NtCreateFileType = @convention(c) (
    UnsafeMutablePointer<HANDLE?>, DWORD, UnsafeMutablePointer<OBJECT_ATTRIBUTES>, UnsafeMutablePointer<IO_STATUS_BLOCK>,
    UnsafeMutablePointer<LARGE_INTEGER>?, ULONG, ULONG, ULONG, ULONG, UnsafeMutableRawPointer?, ULONG) -> NTSTATUS
let ntCreateFile: NtCreateFileType = {
    let library = GetModuleHandleW(wide("ntdll.dll"))
    return unsafeBitCast(GetProcAddress(library, "NtCreateFile")!, to: NtCreateFileType.self)
}()

func relativeOpen(_ root: HANDLE, _ name: String, access: DWORD, disposition: ULONG) -> (NTSTATUS, HANDLE?) {
    var units = Array(name.utf16)
    return units.withUnsafeMutableBufferPointer { buffer in
        var objectName = UNICODE_STRING(Length: USHORT(buffer.count * 2), MaximumLength: USHORT(buffer.count * 2), Buffer: buffer.baseAddress)
        return withUnsafeMutablePointer(to: &objectName) { objectName in
            var object = OBJECT_ATTRIBUTES(
                Length: ULONG(MemoryLayout<OBJECT_ATTRIBUTES>.size), RootDirectory: root, ObjectName: objectName,
                Attributes: ULONG(OBJ_CASE_INSENSITIVE), SecurityDescriptor: nil, SecurityQualityOfService: nil)
            var block = IO_STATUS_BLOCK()
            var handle: HANDLE?
            let status = ntCreateFile(&handle, access | DWORD(SYNCHRONIZE), &object, &block, nil, ULONG(FILE_ATTRIBUTE_NORMAL),
                                      ULONG(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), disposition,
                                      ULONG(FILE_SYNCHRONOUS_IO_NONALERT), nil, 0)
            return (status, handle)
        }
    }
}

func hex(_ status: NTSTATUS) -> String { "0x" + String(UInt32(bitPattern: status), radix: 16, uppercase: true) }

// MARK: The child's one call

let arguments = ProcessInfo.processInfo.arguments
if arguments.count == 3, arguments[1] == "--replace-item" {
    let folder = arguments[2]
    let original = URL(fileURLWithPath: folder + "/original.txt"), new = URL(fileURLWithPath: folder + "/new.txt")
    _ = try? FileManager.default.replaceItemAt(original, withItemAt: new)
    print("returned")
    exit(0)
}

// MARK: The probe's folder

let folder = NSTemporaryDirectory() + "wsu-file-semantics-probe-\(ProcessInfo.processInfo.processIdentifier)"
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(atPath: folder) }
var counter = 0
func fresh(_ text: String = "hello") throws -> String {
    counter += 1
    let path = folder + "\\item-\(counter).txt"
    try writeFile(path, text)
    return path
}

// MARK: A. Removing and renaming a file that is held open

final class Holder { var value: Any?; init(_ value: Any?) { self.value = value } }
let holders: [(String, (String) throws -> Holder)] = [
    ("`FileHandle(forReadingAtPath:)`", { Holder(FileHandle(forReadingAtPath: $0)) }),
    ("`FileHandle(forWritingAtPath:)`", { Holder(FileHandle(forWritingAtPath: $0)) }),
    ("`FileHandle(forUpdatingAtPath:)`", { Holder(FileHandle(forUpdatingAtPath: $0)) }),
    ("`FileHandle(forReadingFrom:)`", { Holder(try FileHandle(forReadingFrom: URL(fileURLWithPath: $0))) }),
    ("`FileHandle(forWritingTo:)`", { Holder(try FileHandle(forWritingTo: URL(fileURLWithPath: $0))) }),
    ("`FileHandle(forUpdating:)`", { Holder(try FileHandle(forUpdating: URL(fileURLWithPath: $0))) }),
    ("`InputStream(fileAtPath:)`, opened", { path in
        let stream = InputStream(fileAtPath: path)!; stream.open(); return Holder(stream) }),
    ("`OutputStream(toFileAtPath:append: true)`, opened", { path in
        let stream = OutputStream(toFileAtPath: path, append: true)!; stream.open(); return Holder(stream) }),
    ("`Data(contentsOf:options: .alwaysMapped)`", { Holder(try Data(contentsOf: URL(fileURLWithPath: $0), options: .alwaysMapped)) }),
    ("`Data(contentsOf:options: .mappedIfSafe)`", { Holder(try Data(contentsOf: URL(fileURLWithPath: $0), options: .mappedIfSafe)) }),
    ("`NSData(contentsOfFile:options: .alwaysMapped)`", { Holder(try NSData(contentsOfFile: $0, options: .alwaysMapped)) }),
    ("`Data.write(to:)`, after it returns", { path in try Data("x".utf8).write(to: URL(fileURLWithPath: path)); return Holder(nil) }),
    ("`Data.write(to:options: .atomic)`, after it returns", { path in
        try Data("x".utf8).write(to: URL(fileURLWithPath: path), options: .atomic); return Holder(nil) }),
    ("`String.write(toFile:atomically: false)`, after it returns", { path in
        try "x".write(toFile: path, atomically: false, encoding: .utf8); return Holder(nil) }),
    ("`FileManager.contents(atPath:)`, after it returns", { Holder(FileManager.default.contents(atPath: $0)) }),
    ("`CreateFileW`, sharing read, write and delete", { Holder(try create($0)) }),
]
for (name, hold) in holders {
    row("A", "\(name): rename while held") {
        let path = try fresh()
        let holder = try hold(path)
        defer { withExtendedLifetime(holder) {} }
        try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
        return "renamed"
    }
    row("A", "\(name): remove while held") {
        let path = try fresh()
        let holder = try hold(path)
        defer { withExtendedLifetime(holder) {} }
        try FileManager.default.removeItem(atPath: path)
        return FileManager.default.fileExists(atPath: path) ? "removed, name still there" : "removed, name gone"
    }
}
row("A", "`FileHandle(forReadingFrom:)`: reading after its file is removed by another handle sharing delete") {
    let path = try fresh("contents")
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
}
row("A", "`CreateFileW` sharing delete, file removed by `DeleteFileW`, then read through the handle") {
    let path = try fresh("contents")
    let handle = try create(path)
    defer { CloseHandle(handle) }
    try check(DeleteFileW(wide(path)))
    let gone = !FileManager.default.fileExists(atPath: path)
    return "name gone: \(gone), read: \(String(decoding: try readAll(handle), as: UTF8.self))"
}
row("A", "a folder holding a file open sharing delete: `removeItem` of the folder") {
    let directory = folder + "\\held-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\stderr.log", "log")
    let handle = try create(directory + "\\stderr.log")
    defer { CloseHandle(handle) }
    try FileManager.default.removeItem(atPath: directory)
    return FileManager.default.fileExists(atPath: directory) ? "removed, folder still there" : "removed, folder gone"
}
row("A", "a folder holding a file open sharing delete: renaming the folder") {
    let directory = folder + "\\held-folder-2"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\stderr.log", "log")
    let handle = try create(directory + "\\stderr.log")
    defer { CloseHandle(handle) }
    try FileManager.default.moveItem(atPath: directory, toPath: directory + "-moved")
    return "renamed"
}
row("A", "a folder holding a file open by `FileHandle(forWritingTo:)`: `removeItem` of the folder") {
    let directory = folder + "\\held-folder-3"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\stderr.log", "log")
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: directory + "\\stderr.log"))
    defer { try? handle.close() }
    try FileManager.default.removeItem(atPath: directory)
    return "removed"
}

/// A child of the probe's own, Windows' `ping` waiting a second and a half,
/// started with `directory` as its working directory and `log` as its standard error.
func waitingChild(in directory: String, log: FileHandle?) throws -> Process {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot", default: #"C:\Windows"#] + #"\System32\PING.EXE"#)
    child.arguments = ["-n", "3", "127.0.0.1"]
    child.currentDirectoryURL = URL(fileURLWithPath: directory)
    child.standardOutput = FileHandle.nullDevice
    child.standardError = log ?? FileHandle.nullDevice
    try child.run()
    return child
}
row("A", "a folder that is a running child's working directory: `removeItem` of the folder") {
    let directory = folder + "\\child-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    let child = try waitingChild(in: directory, log: nil)
    defer { child.waitUntilExit() }
    Thread.sleep(forTimeInterval: 0.3)
    try FileManager.default.removeItem(atPath: directory)
    return "removed"
}
row("A", "a folder whose log a running child holds as its standard error (`FileHandle(forWritingTo:)`): `removeItem`") {
    let directory = folder + "\\child-log-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\stderr.log", "")
    let log = try FileHandle(forWritingTo: URL(fileURLWithPath: directory + "\\stderr.log"))
    let child = try waitingChild(in: folder, log: log)
    try log.close()
    defer { child.waitUntilExit() }
    Thread.sleep(forTimeInterval: 0.3)
    try FileManager.default.removeItem(atPath: directory)
    return "removed"
}

// MARK: B. Replacing an item

row("B", "`FileManager.replaceItemAt(_:withItemAt:)`, in a child process") {
    let directory = folder + "\\replace-child"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\original.txt", "original")
    try writeFile(directory + "\\new.txt", "new")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: arguments[0])
    child.arguments = ["--replace-item", directory]
    let output = Pipe()
    child.standardOutput = output
    child.standardError = output
    try child.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    child.waitUntilExit()
    let fatal = text.split(separator: "\n").first { $0.contains("Fatal error") }.map(String.init) ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
    return "exit status \(String(child.terminationStatus, radix: 16)): \(fatal)"
}
row("B", "POSIX rename, a file over a file") {
    let a = try fresh("new"), b = try fresh("old")
    try posixRename(a, to: b)
    return try readFile(b)
}
row("B", "POSIX rename, a file over a file held open sharing delete") {
    let a = try fresh("new"), b = try fresh("old")
    let handle = try create(b)
    defer { CloseHandle(handle) }
    try posixRename(a, to: b)
    return "\(try readFile(b)); the holder reads \(String(decoding: try readAll(handle), as: UTF8.self))"
}
row("B", "POSIX rename, a file over a file held open by `FileHandle(forReadingFrom:)`") {
    let a = try fresh("new"), b = try fresh("old")
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: b))
    defer { try? handle.close() }
    try posixRename(a, to: b)
    return try readFile(b)
}
row("B", "POSIX rename, a folder over a file") {
    let directory = folder + "\\dir-over-file"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + "\\inside.txt", "inside")
    let b = try fresh("old")
    try posixRename(directory, to: b)
    return "renamed; inside: \(try readFile(b + "\\inside.txt"))"
}
row("B", "POSIX rename, a file over an empty folder") {
    let directory = folder + "\\empty-target"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    let a = try fresh("new")
    try posixRename(a, to: directory)
    return "renamed"
}
row("B", "POSIX rename, a folder over an empty folder") {
    let source = folder + "\\dir-source", target = folder + "\\dir-empty-target"
    try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
    try posixRename(source, to: target)
    return "renamed"
}
row("B", "POSIX rename, a folder over a folder with a file in it") {
    let source = folder + "\\dir-source-2", target = folder + "\\dir-full-target"
    try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
    try writeFile(target + "\\inside.txt", "inside")
    try posixRename(source, to: target)
    return "renamed"
}
func replace(_ original: String, _ replacement: String, backup: String? = nil, flags: DWORD = 0) throws {
    let backupName = backup.map(wide)
    try check(ReplaceFileW(wide(original), wide(replacement), backupName, flags, nil, nil))
}
row("B", "`ReplaceFileW`, a file by a file, no backup") {
    let original = try fresh("old"), replacement = try fresh("new")
    let originalID = try fileID(original), replacementID = try fileID(replacement)
    try replace(original, replacement)
    let id = try fileID(original)
    return "\(try readFile(original)); replacement gone: \(!FileManager.default.fileExists(atPath: replacement)); "
        + "file ID is the \(id == originalID ? "original's" : id == replacementID ? "replacement's" : "neither's")"
}
row("B", "`ReplaceFileW`, keeps the original's creation time") {
    let original = try fresh("old")
    Thread.sleep(forTimeInterval: 0.05)
    let replacement = try fresh("new")
    let before = try basicInfo(original).CreationTime.QuadPart
    try replace(original, replacement)
    return try basicInfo(original).CreationTime.QuadPart == before
}
row("B", "`ReplaceFileW`, merges the original's named streams") {
    let original = try fresh("old"), replacement = try fresh("new")
    try writeFile(original + ":attribute", "value")
    try replace(original, replacement)
    return streams(original)
}
row("B", "`ReplaceFileW`, with a backup name") {
    let original = try fresh("old"), replacement = try fresh("new")
    let backup = folder + "\\backup.txt"
    try replace(original, replacement, backup: backup)
    return "\(try readFile(original)); backup: \(try readFile(backup))"
}
row("B", "`ReplaceFileW`, an original that does not exist") {
    let replacement = try fresh("new")
    try replace(folder + "\\missing.txt", replacement)
    return "replaced"
}
row("B", "`ReplaceFileW`, an original that is a folder") {
    let directory = folder + "\\replace-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try replace(directory, try fresh("new"))
    return "replaced"
}
row("B", "`ReplaceFileW`, a replacement that is a folder") {
    let directory = folder + "\\replacement-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try replace(try fresh("old"), directory)
    return "replaced"
}
row("B", "`ReplaceFileW`, an original held open by `FileHandle(forReadingFrom:)`") {
    let original = try fresh("old"), replacement = try fresh("new")
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: original))
    defer { try? handle.close() }
    try replace(original, replacement)
    return "replaced"
}
row("B", "`ReplaceFileW`, an original held open by `FileHandle(forReadingAtPath:)`") {
    let original = try fresh("old"), replacement = try fresh("new")
    let handle = FileHandle(forReadingAtPath: original)
    defer { try? handle?.close() }
    try replace(original, replacement)
    return "replaced"
}
row("B", "POSIX rename, a file over a file held open by `FileHandle(forReadingAtPath:)`") {
    let a = try fresh("new"), b = try fresh("old")
    let handle = FileHandle(forReadingAtPath: b)
    defer { try? handle?.close() }
    try posixRename(a, to: b)
    return try readFile(b)
}
row("B", "`ReplaceFileW`, an original held open sharing delete") {
    let original = try fresh("old"), replacement = try fresh("new")
    let handle = try create(original)
    defer { CloseHandle(handle) }
    try replace(original, replacement)
    return "replaced: \(try readFile(original))"
}
row("B", "`CreateHardLinkW` of a file") {
    let original = try fresh("old")
    try check(CreateHardLinkW(wide(folder + "\\hard-link.txt"), wide(original), nil))
    return try readFile(folder + "\\hard-link.txt")
}

// MARK: C. Alternate data streams

var volumeFlags: DWORD = 0
_ = GetVolumeInformationW(wide(String(folder.prefix(3))), nil, 0, nil, nil, &volumeFlags, nil, 0)
row("C", "the temporary folder's volume has named streams (`FILE_NAMED_STREAMS`)") { volumeFlags & DWORD(FILE_NAMED_STREAMS) != 0 }
row("C", "a stream on a file, by `<file>:<name>:$DATA`") {
    let path = try fresh()
    try writeFile(path + ":com.apple.FinderInfo:$DATA", "finder")
    return "\(try readFile(path + ":com.apple.FinderInfo")); file still \(try readFile(path)); streams \(streams(path))"
}
row("C", "a stream on a folder") {
    let directory = folder + "\\stream-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + ":com.apple.FinderInfo:$DATA", "finder")
    return "\(try readFile(directory + ":com.apple.FinderInfo")); streams \(streams(directory))"
}
row("C", "stream names differing only in case") {
    let path = try fresh()
    try writeFile(path + ":Attribute", "upper")
    return "lower case reads \(try readFile(path + ":attribute")); streams \(streams(path))"
}
for (label, character) in [("`%`", "%"), ("space", " "), ("`*`", "*"), ("`?`", "?"), ("`\"`", "\""), ("`<`", "<"), ("`>`", ">"),
                           ("`|`", "|"), ("tab", "\t"), ("U+0001", "\u{1}"), ("`/`", "/"), ("`\\`", "\\"), ("`:`", ":"), ("é", "é")] {
    row("C", "a stream name with \(label)") {
        let path = try fresh()
        let handle = try create(path + ":a" + character + "b:$DATA", disposition: DWORD(CREATE_NEW), flags: 0)
        CloseHandle(handle)
        return "created; streams \(streams(path).map { $0.debugDescription })"
    }
}
for length in [255, 256] {
    row("C", "a stream name of \(length) characters (`\\\\?\\` path)") {
        let path = try fresh()
        let handle = try create(#"\\?\"# + path + ":" + String(repeating: "n", count: length) + ":$DATA", disposition: DWORD(CREATE_NEW), flags: 0)
        CloseHandle(handle)
        return "created"
    }
}
row("C", "writing a stream changes the file's last write time") {
    let path = try fresh()
    let before = try basicInfo(path)
    Thread.sleep(forTimeInterval: 0.05)
    try writeFile(path + ":attribute", "value")
    let after = try basicInfo(path)
    return "last write \(after.LastWriteTime.QuadPart != before.LastWriteTime.QuadPart), change \(after.ChangeTime.QuadPart != before.ChangeTime.QuadPart)"
}
row("C", "writing a stream through a handle told not to update times (`SetFileTime` with -1)") {
    let path = try fresh()
    let before = try basicInfo(path)
    Thread.sleep(forTimeInterval: 0.05)
    let handle = try create(path + ":attribute:$DATA", disposition: DWORD(CREATE_ALWAYS), flags: 0)
    var never = FILETIME(dwLowDateTime: 0xFFFF_FFFF, dwHighDateTime: 0xFFFF_FFFF)
    try check(SetFileTime(handle, nil, &never, &never))
    try writeAll(handle, Data("value".utf8))
    CloseHandle(handle)
    let after = try basicInfo(path)
    return "last write \(after.LastWriteTime.QuadPart != before.LastWriteTime.QuadPart), change \(after.ChangeTime.QuadPart != before.ChangeTime.QuadPart)"
}
row("C", "removing a stream (`DeleteFileW` of `<file>:<name>`) changes the last write time") {
    let path = try fresh()
    try writeFile(path + ":attribute", "value")
    let before = try basicInfo(path)
    Thread.sleep(forTimeInterval: 0.05)
    try check(DeleteFileW(wide(path + ":attribute")))
    let after = try basicInfo(path)
    return "last write \(after.LastWriteTime.QuadPart != before.LastWriteTime.QuadPart); streams \(streams(path))"
}
row("C", "a stream opened relative to an open file (`NtCreateFile`, root the file, name `:attribute:$DATA`)") {
    let path = try fresh()
    let file = try create(path, access: DWORD(FILE_READ_ATTRIBUTES))
    defer { CloseHandle(file) }
    let (status, handle) = relativeOpen(file, ":attribute:$DATA", access: DWORD(GENERIC_WRITE), disposition: ULONG(FILE_OVERWRITE_IF))
    guard status >= 0, let handle else { return "status \(hex(status))" }
    try writeAll(handle, Data("value".utf8))
    CloseHandle(handle)
    return "status \(hex(status)); reads \(try readFile(path + ":attribute"))"
}
row("C", "the same, root a folder opened for attributes") {
    let directory = folder + "\\relative-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    let file = try create(directory, access: DWORD(FILE_READ_ATTRIBUTES))
    defer { CloseHandle(file) }
    let (status, handle) = relativeOpen(file, ":attribute:$DATA", access: DWORD(GENERIC_WRITE), disposition: ULONG(FILE_OVERWRITE_IF))
    guard status >= 0, let handle else { return "status \(hex(status))" }
    CloseHandle(handle)
    return "status \(hex(status)); streams \(streams(directory))"
}
row("C", "the same, root a file opened with no access at all") {
    let path = try fresh()
    let file = try create(path, access: 0)
    defer { CloseHandle(file) }
    let (status, handle) = relativeOpen(file, ":attribute:$DATA", access: DWORD(GENERIC_READ), disposition: ULONG(FILE_OPEN_IF))
    if let handle { CloseHandle(handle) }
    return "status \(hex(status))"
}
row("C", "a stream on a read-only file") {
    let path = try fresh()
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
    try writeFile(path + ":attribute", "value")
    return "written"
}
row("C", "`FileManager.copyItem(atPath:toPath:)` keeps streams") {
    let path = try fresh()
    try writeFile(path + ":attribute", "value")
    try FileManager.default.copyItem(atPath: path, toPath: path + ".copy")
    return streams(path + ".copy")
}
row("C", "`FileManager.copyItem(atPath:toPath:)` of a folder keeps the folder's streams") {
    let directory = folder + "\\copied-folder"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    try writeFile(directory + ":attribute", "value")
    try FileManager.default.copyItem(atPath: directory, toPath: directory + "-copy")
    return streams(directory + "-copy")
}
row("C", "`Data.write(to:options: .atomic)` over a file with a stream keeps it") {
    let path = try fresh()
    try writeFile(path + ":attribute", "value")
    try Data("new".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    return streams(path)
}

// MARK: D. Run-loop modes

let tracking = RunLoop.Mode("NSEventTrackingRunLoopMode")
row("D", "`currentMode` outside a run") { RunLoop.main.currentMode?.rawValue }
row("D", "`currentMode` in a timer that fires during `run(mode: .default, before:)`") {
    var seen: String?
    let timer = Timer(timeInterval: 0.01, repeats: false) { _ in seen = RunLoop.current.currentMode?.rawValue ?? "nil" }
    RunLoop.main.add(timer, forMode: .default)
    let deadline = Date(timeIntervalSinceNow: 1)
    while seen == nil, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
    return seen
}
row("D", "`run(mode: NSEventTrackingRunLoopMode, before:)` with only a `.common` timer") {
    var fired = 0
    let timer = Timer(timeInterval: 0.01, repeats: true) { _ in fired += 1 }
    RunLoop.main.add(timer, forMode: .common)
    defer { timer.invalidate() }
    let ran = RunLoop.main.run(mode: tracking, before: Date(timeIntervalSinceNow: 0.1))
    return "returns \(ran), fired \(fired)"
}
row("D", "`run(mode: NSEventTrackingRunLoopMode, before:)` with a timer added for that mode") {
    var fired = 0
    var mode: String?
    let timer = Timer(timeInterval: 0.01, repeats: true) { _ in fired += 1; mode = RunLoop.current.currentMode?.rawValue }
    RunLoop.main.add(timer, forMode: tracking)
    defer { timer.invalidate() }
    let ran = RunLoop.main.run(mode: tracking, before: Date(timeIntervalSinceNow: 0.1))
    return "returns \(ran), fired \(fired), currentMode in it \(mode ?? "nil")"
}
row("D", "`limitDate(forMode: .default)` with a default timer due in 10 s") {
    let timer = Timer(timeInterval: 10, repeats: false) { _ in }
    RunLoop.main.add(timer, forMode: .default)
    defer { timer.invalidate() }
    return RunLoop.main.limitDate(forMode: .default).map { String(format: "%.1f s ahead", $0.timeIntervalSinceNow) }
}
row("D", "`limitDate(forMode: NSEventTrackingRunLoopMode)` with only a default timer") {
    let timer = Timer(timeInterval: 10, repeats: false) { _ in }
    RunLoop.main.add(timer, forMode: .default)
    defer { timer.invalidate() }
    return RunLoop.main.limitDate(forMode: tracking).map { String(format: "%.1f s ahead", $0.timeIntervalSinceNow) }
}
row("D", "`acceptInput(forMode: \"kCFRunLoopDefaultMode\", before:)` with a default timer due now") {
    var fired = 0
    let timer = Timer(timeInterval: 0.01, repeats: false) { _ in fired += 1 }
    RunLoop.main.add(timer, forMode: .default)
    defer { timer.invalidate() }
    let start = Date()
    while fired == 0, Date().timeIntervalSince(start) < 1 {
        RunLoop.main.acceptInput(forMode: RunLoop.Mode.default.rawValue, before: Date(timeIntervalSinceNow: 0.05))
    }
    return "fired \(fired)"
}
row("D", "`currentMode` in a nested `run(mode: .default)` inside a timer of a `.default` run") {
    var outer: String?, inner: String?, after: String?
    let innerTimer = Timer(timeInterval: 0.01, repeats: false) { _ in inner = RunLoop.current.currentMode?.rawValue ?? "nil" }
    let outerTimer = Timer(timeInterval: 0.01, repeats: false) { _ in
        outer = RunLoop.current.currentMode?.rawValue ?? "nil"
        RunLoop.main.add(innerTimer, forMode: tracking)
        _ = RunLoop.main.run(mode: tracking, before: Date(timeIntervalSinceNow: 0.2))
        after = RunLoop.current.currentMode?.rawValue ?? "nil"
    }
    RunLoop.main.add(outerTimer, forMode: .default)
    let deadline = Date(timeIntervalSinceNow: 1)
    while after == nil, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
    return "outer \(outer ?? "?"), nested in tracking \(inner ?? "?"), back in outer \(after ?? "?")"
}

// MARK: Report

var section = ""
let titles = ["A": "A file held open", "B": "Replacing an item", "C": "Alternate data streams", "D": "Run-loop modes"]
for (part, what, result) in rows {
    if part != section {
        section = part
        print("\n### \(titles[part]!)\n")
        print("| What | Gives |")
        print("| --- | --- |")
    }
    print("| \(what) | \(result.replacingOccurrences(of: "|", with: "\\|")) |")
}
