// What Windows Foundation and the native API report when Windows refuses to
// rename or remove an item for a moment, because a handle somebody else
// holds is in the way, and when it refuses for good, because the access
// control lists say no. Docs/mac-file-semantics.md, "Refused for a moment",
// reports what it printed.
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc Scripts\held-item-probe.swift -o $env:TEMP\held-item-probe.exe
//     & $env:TEMP\held-item-probe.exe
//
// It works in one folder of its own in the temporary directory and removes it
// at the end. The handles in the way are its own; the one process it starts,
// to hold a folder as its working directory, is its own (`PING.EXE` waiting),
// and so are the two `icacls` runs that give one file and its folder a list
// that refuses deletion, inside its folder, and take it away again.

import Foundation
import WinSDK

func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }

let manager = FileManager.default
let root = manager.temporaryDirectory.appendingPathComponent("wsu-held-\(UUID().uuidString.prefix(8))")

func describe(_ body: () throws -> Any?) -> String {
    do {
        switch try body() {
        case nil: return "nil"
        case let some?: return "\(some)"
        }
    } catch {
        let ns = error as NSError
        let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? Error).map { error -> String in
            let bridged = error as NSError
            return " (\(error); bridged \(bridged.domain) \(bridged.code))"
        } ?? ""
        // The path the error names, with the probe's folder written `…`.
        let path = (ns.userInfo[NSFilePathErrorKey] as? String).map { named -> String in
            let folder = root.path
            return " path " + (named.hasPrefix(folder) ? "…" + named.dropFirst(folder.count) : named)
        } ?? ""
        return "throws \(ns.domain) \(ns.code)\(underlying)\(path)"
    }
}

func timed(_ label: String, _ body: () throws -> Any?) {
    let start = Date()
    let result = describe(body)
    print("| \(label) | \(result) | \(Int(Date().timeIntervalSince(start) * 1000)) ms |")
}

/// A handle on `path` that shares reading and writing and not deletion, as
/// the search indexer and virus scanners hold the files they look at.
func hold(_ path: String) -> HANDLE? {
    let handle = CreateFileW(
        wide(path), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING),
        DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
    guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
    return handle
}

/// The native status of opening `path` for deletion, sharing everything.
typealias NtCreateFile = @convention(c) (
    UnsafeMutablePointer<HANDLE?>, DWORD, UnsafeMutablePointer<OBJECT_ATTRIBUTES>, UnsafeMutablePointer<IO_STATUS_BLOCK>,
    UnsafeMutablePointer<LARGE_INTEGER>?, ULONG, ULONG, ULONG, ULONG, UnsafeMutableRawPointer?, ULONG) -> NTSTATUS
let ntCreateFile = unsafeBitCast(
    GetProcAddress(GetModuleHandleW(wide("ntdll.dll")), "NtCreateFile")!, to: NtCreateFile.self)
func openForDeletion(_ path: String) -> String {
    var units = Array(("\\??\\" + path).utf16)
    return units.withUnsafeMutableBufferPointer { buffer in
        var name = UNICODE_STRING(Length: USHORT(buffer.count * 2), MaximumLength: USHORT(buffer.count * 2), Buffer: buffer.baseAddress)
        return withUnsafeMutablePointer(to: &name) { name in
            var object = OBJECT_ATTRIBUTES(
                Length: ULONG(MemoryLayout<OBJECT_ATTRIBUTES>.size), RootDirectory: nil, ObjectName: name,
                Attributes: ULONG(OBJ_CASE_INSENSITIVE), SecurityDescriptor: nil, SecurityQualityOfService: nil)
            var block = IO_STATUS_BLOCK()
            var handle: HANDLE?
            let status = ntCreateFile(
                &handle, DWORD(DELETE) | DWORD(SYNCHRONIZE), &object, &block, nil, 0,
                ULONG(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), ULONG(FILE_OPEN),
                ULONG(FILE_SYNCHRONOUS_IO_NONALERT | FILE_OPEN_REPARSE_POINT), nil, 0)
            if status >= 0, let handle { CloseHandle(handle) }
            return String(format: "0x%08X", UInt32(bitPattern: status))
        }
    }
}

func run(_ program: String, _ arguments: [String], in folder: URL? = nil) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    if let folder { process.currentDirectoryURL = folder }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

try manager.createDirectory(at: root, withIntermediateDirectories: false)
func path(_ name: String) -> String { root.appendingPathComponent(name).withUnsafeFileSystemRepresentation { String(cString: $0!) } }
func url(_ name: String) -> URL { root.appendingPathComponent(name) }
let system = URL(fileURLWithPath: NSString(string: ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows").appendingPathComponent("System32"))

print("| What | Gives | Time |")
print("| --- | --- | --- |")

// A file held without sharing deletion.
try Data("a".utf8).write(to: url("held.txt"))
var handle = hold(path("held.txt"))
print("| A file held without sharing deletion: opened for deletion | \(openForDeletion(path("held.txt"))) | |")
timed("… `moveItem(at:to:)`") { try manager.moveItem(at: url("held.txt"), to: url("moved.txt")); return "ok" }
timed("… `removeItem(at:)`") { try manager.removeItem(at: url("held.txt")); return "ok" }
CloseHandle(handle)

// A folder with a file inside held, even sharing deletion.
try manager.createDirectory(at: url("folder"), withIntermediateDirectories: false)
try Data("b".utf8).write(to: url("folder/inner.txt"))
handle = CreateFileW(
    wide(path("folder/inner.txt")), DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
    DWORD(OPEN_EXISTING), 0, nil)
print("| A folder with a file inside held sharing deletion: the folder opened for deletion | \(openForDeletion(path("folder"))) | |")
timed("… `moveItem(at:to:)` of the folder") { try manager.moveItem(at: url("folder"), to: url("folder2")); return "ok" }
CloseHandle(handle)
handle = hold(path("folder/inner.txt"))
print("| A folder with a file inside held without sharing deletion: the folder opened for deletion | \(openForDeletion(path("folder"))) | |")
timed("… `moveItem(at:to:)` of the folder") { try manager.moveItem(at: url("folder"), to: url("folder2")); return "ok" }
timed("… `removeItem(at:)` of the folder") { try manager.removeItem(at: url("folder")); return "ok" }
CloseHandle(handle)

// A folder that is another process's working directory.
try manager.createDirectory(at: url("cwd"), withIntermediateDirectories: false)
let child = try run(system.appendingPathComponent("PING.EXE").path, ["-n", "4", "127.0.0.1"], in: url("cwd"))
Thread.sleep(forTimeInterval: 0.3)
print("| A folder that is a running child's working directory: opened for deletion | \(openForDeletion(path("cwd"))) | |")
timed("… `moveItem(at:to:)`") { try manager.moveItem(at: url("cwd"), to: url("cwd2")); return "ok" }
timed("… `removeItem(at:)`") { try manager.removeItem(at: url("cwd")); return "ok" }
child.waitUntilExit()

// A read-only file.
try Data("c".utf8).write(to: url("readonly.txt"))
_ = SetFileAttributesW(wide(path("readonly.txt")), DWORD(FILE_ATTRIBUTE_READONLY))
print("| A read-only file: opened for deletion | \(openForDeletion(path("readonly.txt"))) | |")
timed("… `moveItem(at:to:)`") { try manager.moveItem(at: url("readonly.txt"), to: url("readonly2.txt")); return "ok" }
let readonly = manager.fileExists(atPath: path("readonly.txt")) ? "readonly.txt" : "readonly2.txt"
timed("… `removeItem(at:)`") { try manager.removeItem(at: url(readonly)); return "ok" }
_ = SetFileAttributesW(wide(path(readonly)), DWORD(FILE_ATTRIBUTE_NORMAL))

// A refusal by the access lists: deletion denied on the file and on its folder.
try manager.createDirectory(at: url("denied"), withIntermediateDirectories: false)
try Data("d".utf8).write(to: url("denied/file.txt"))
let icacls = system.appendingPathComponent("icacls.exe").path
var step = try run(icacls, [path("denied/file.txt"), "/deny", "*S-1-1-0:(DE)"])
step.waitUntilExit()
step = try run(icacls, [path("denied"), "/deny", "*S-1-1-0:(DC)"])
step.waitUntilExit()
print("| A file whose list and whose folder's list refuse deleting it: opened for deletion | \(openForDeletion(path("denied/file.txt"))) | |")
timed("… `moveItem(at:to:)`") { try manager.moveItem(at: url("denied/file.txt"), to: url("denied/renamed.txt")); return "ok" }
timed("… `removeItem(at:)`") { try manager.removeItem(at: url("denied/file.txt")); return "ok" }
timed("… `removeItem(at:)` of its folder") { try manager.removeItem(at: url("denied")); return "ok" }
step = try run(icacls, [path("denied"), "/remove:d", "*S-1-1-0"])
step.waitUntilExit()
step = try run(icacls, [path("denied/file.txt"), "/remove:d", "*S-1-1-0"])
step.waitUntilExit()

// A file moved over an empty folder: refused whatever is open.
try Data("e".utf8).write(to: url("over.txt"))
try manager.createDirectory(at: url("empty"), withIntermediateDirectories: false)
print("| A file renamed over an empty folder (`MoveFileExW`, replacing) | \(MoveFileExW(wide(path("over.txt")), wide(path("empty")), DWORD(MOVEFILE_REPLACE_EXISTING)) ? "ok" : "error \(GetLastError())") | |")

try? manager.removeItem(at: root)
print("")
print("probe folder removed: \(!manager.fileExists(atPath: root.path))")
