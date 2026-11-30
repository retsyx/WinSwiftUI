import Foundation
import WSUShaderTranslator

// msl2hlsl: translates Metal Shading Language to HLSL for Direct3D 11.
//
//   msl2hlsl <file.metal> [--out <directory>] [--entry <name>]
//   msl2hlsl --scenekit [--geometry <file>] [--surface <file>] [--fragment <file>] [--out <directory>]
//
// Without --out the HLSL goes to standard output. With it, each entry point is
// written to <directory>\<entry>.hlsl. The binding map is always printed.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

func read(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
    return text
}

func describe(_ entry: TranslatedEntryPoint) -> String {
    var lines = ["\(entry.stage.rawValue) \(entry.name) -> \(entry.hlslEntryPoint) (\(entry.profile))"]
    for binding in entry.bindings {
        switch binding.kind {
        case .constantBuffer(let layout):
            lines.append("  \(binding.register)  constant buffer '\(binding.name)' = Metal buffer(\(binding.metalIndex)), \(layout.typeName), \(layout.size) bytes")
            for member in layout.members {
                lines.append("        +\(member.offset)  \(member.type) \(member.name)  (\(member.size) bytes)")
            }
        case .structuredBuffer(let elementType, let stride):
            lines.append("  \(binding.register)  structured buffer '\(binding.name)' = Metal buffer(\(binding.metalIndex)), \(elementType) elements, stride \(stride)")
        case .texture2D(let elementType):
            lines.append("  \(binding.register)  texture '\(binding.name)' = Metal texture(\(binding.metalIndex)), \(elementType)")
        case .sampler:
            lines.append("  \(binding.register)  sampler '\(binding.name)' = Metal sampler(\(binding.metalIndex))")
        }
    }
    for field in entry.inputs { lines.append("  in   \(field.semantic)  \(field.type) \(field.name)") }
    for field in entry.outputs { lines.append("  out  \(field.semantic)  \(field.type) \(field.name)") }
    if let member = entry.pointSizeMember {
        lines.append("  needs point-to-quad expansion: [[point_size]] member '\(member)' is not in the HLSL output")
    }
    return lines.joined(separator: "\n")
}

var input: String?
var outputDirectory: String?
var onlyEntry: String?
var sceneKit = false
var modifiers: [ShaderModifierEntryPoint: String] = [:]

var arguments = Array(CommandLine.arguments.dropFirst())
func value(after flag: String) -> String {
    guard !arguments.isEmpty else { fail("\(flag) needs a value") }
    return arguments.removeFirst()
}
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--out": outputDirectory = value(after: argument)
    case "--entry": onlyEntry = value(after: argument)
    case "--scenekit": sceneKit = true
    case "--geometry": modifiers[.geometry] = read(value(after: argument))
    case "--surface": modifiers[.surface] = read(value(after: argument))
    case "--fragment": modifiers[.fragment] = read(value(after: argument))
    case "--help", "-h":
        print("usage: msl2hlsl <file.metal> [--out <dir>] [--entry <name>]")
        print("       msl2hlsl --scenekit [--geometry <file>] [--surface <file>] [--fragment <file>] [--out <dir>]")
        exit(0)
    default:
        if argument.hasPrefix("--") { fail("unknown option \(argument)") }
        input = argument
    }
}

do {
    let entryPoints: [TranslatedEntryPoint]
    if sceneKit {
        let program = try SceneKitShaderHost.translate(modifiers: modifiers)
        entryPoints = [program.vertex, program.fragment]
    } else {
        guard let input else { fail("no input file; see --help") }
        entryPoints = try ShaderTranslator.translate(read(input)).entryPoints
    }
    for entry in entryPoints where onlyEntry == nil || onlyEntry == entry.name {
        if let outputDirectory {
            try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
            let path = (outputDirectory as NSString).appendingPathComponent(entry.hlslEntryPoint + ".hlsl")
            try entry.hlsl.write(toFile: path, atomically: true, encoding: .utf8)
            print(describe(entry))
        } else {
            print(entry.hlsl)
            print(describe(entry).split(separator: "\n").map { "// " + $0 }.joined(separator: "\n"))
        }
    }
} catch let error as TranslationError {
    fail("error: \(error)")
} catch {
    fail("error: \(error)")
}
