// What Windows Foundation does with a Mac's shared temporary folder, `/tmp`
// and `/private/tmp`, given as a path or a file URL. Docs/path-form.md,
// "A Mac's /tmp".
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc Scripts\tmp-path-probe.swift -o $env:TEMP\tmp-path-probe.exe
//     & $env:TEMP\tmp-path-probe.exe
//
// Windows Foundation reads `/tmp/x` as `\tmp\x`, a folder at the root of the
// current drive. The probe must not make that folder, so it refuses to start
// if `\tmp`, `\private` or `\var` exists at the root of the current drive,
// calls no member that makes intermediate folders, and checks at the end that
// none of the three was made. Nothing else is written.

import Foundation

let roots = ["\\tmp", "\\private", "\\var"]
func existingRoots() -> [String] { roots.filter { FileManager.default.fileExists(atPath: $0) } }
guard existingRoots().isEmpty else {
    print("refused: \(existingRoots()) exists at the root of the current drive")
    exit(2)
}

func describe(_ body: () throws -> Any?) -> String {
    do {
        switch try body() {
        case nil: return "nil"
        case let flag as Bool: return flag ? "true" : "false"
        case let data as Data: return "\(data.count) bytes"
        case let some?: return "`\(some)`"
        }
    } catch {
        let ns = error as NSError
        let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { " (\($0.domain) \($0.code))" } ?? ""
        return "throws \(ns.domain) \(ns.code)\(underlying)"
    }
}

let name = "wsu-tmp-probe-\(ProcessInfo.processInfo.processIdentifier)"
var rows: [(String, String)] = []
func row(_ member: String, _ body: () throws -> Any?) { rows.append((member, describe(body))) }

for base in ["/tmp", "/private/tmp"] {
    let path = base + "/" + name + ".txt"
    let url = URL(fileURLWithPath: path)
    row("`URL(fileURLWithPath: \"\(path)\")`, `path`") { url.path.replacingOccurrences(of: name, with: "x") }
    row("… `absoluteString`") { url.absoluteString.replacingOccurrences(of: name, with: "x") }
    row("… `standardized.path`") { url.standardized.path.replacingOccurrences(of: name, with: "x") }
    row("… `resolvingSymlinksInPath().path`") { url.resolvingSymlinksInPath().path.replacingOccurrences(of: name, with: "x") }
    row("… `withUnsafeFileSystemRepresentation`") {
        url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: name, with: "x")
    }
    row("`Data.write(to:)`") { try Data("hello".utf8).write(to: url) }
    row("`Data.write(to:options: .atomic)`") { try Data("hello".utf8).write(to: url, options: .atomic) }
    row("`String.write(toFile:atomically:encoding:)`") { try "hello".write(toFile: path, atomically: true, encoding: .utf8) }
    row("`FileManager.createFile(atPath:contents:)`") { FileManager.default.createFile(atPath: path, contents: Data()) }
    row("`FileHandle(forWritingAtPath:)`") { FileHandle(forWritingAtPath: path) == nil ? "nil" : "a handle" }
    row("`Data(contentsOf:)`") { try Data(contentsOf: url) }
    row("`String(contentsOfFile:encoding:)`") { try String(contentsOfFile: path, encoding: .utf8) }
    row("`FileManager.fileExists(atPath: \"\(base)\")`") { FileManager.default.fileExists(atPath: base) }
    row("`FileManager.contentsOfDirectory(atPath: \"\(base)\")`") { try FileManager.default.contentsOfDirectory(atPath: base).count }
    row("`NSString.standardizingPath`") { (path as NSString).standardizingPath.replacingOccurrences(of: name, with: "x") }
}
row("`URL(fileURLWithPath: \"/tmp\").resolvingSymlinksInPath().path`") { URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path }

print("| Member | Gives |")
print("| --- | --- |")
for (member, result) in rows { print("| \(member) | \(result) |") }

let made = existingRoots()
print(made.isEmpty ? "\nnothing was made at the root of the current drive" : "\nMADE: \(made)")
exit(made.isEmpty ? 0 : 1)
