// Libraries and functions: Metal Shading Language through the translator.
//
// `makeLibrary(source:options:)` translates the source once (cached by its
// text) and keeps the result. Each function is compiled with `D3DCompile`
// when a pipeline first needs it, and cached by its HLSL.

import Foundation
import WSUShaderTranslator
import WinSDK
import WinSDK.DirectX.Direct3D11

/// The error domain of Metal's library and pipeline compilation errors.
let libraryErrorDomain = "MTLLibraryErrorDomain"

/// `MTLLibraryError.Code.compileFailure`.
let libraryCompileFailure = 3

/// An error as Metal throws one when compiling a library or a pipeline.
func compileError(_ message: String) -> NSError {
    NSError(domain: libraryErrorDomain, code: libraryCompileFailure,
            userInfo: [NSLocalizedDescriptionKey: "Compilation failed: \n\n\(message)"])
}

final class Library: NSObject, MTLLibrary, @unchecked Sendable {
    let owner: Direct3DDevice
    let translation: ShaderLibrary
    private let lock = NSLock()
    private var storedLabel: String?

    init(device: Direct3DDevice, source: String, options: MTLCompileOptions?) throws {
        owner = device
        if let macros = options?.preprocessorMacros, !macros.isEmpty {
            throw compileError("program_source: error: preprocessor macros are not supported by this Metal implementation")
        }
        do {
            translation = try device.shaders.translation(of: source)
        } catch let error as TranslationError {
            if let origin = error.origin {
                throw compileError("\(origin):\(error.location.line):\(error.location.column): error: \(error.message)")
            }
            throw compileError("program_source:\(error.location.line):\(error.location.column): error: \(error.message)")
        }
        super.init()
    }

    var device: any MTLDevice { owner }

    var label: String? {
        get { lock.lock(); defer { lock.unlock() }; return storedLabel }
        set { lock.lock(); storedLabel = newValue; lock.unlock() }
    }

    var functionNames: [String] { translation.entryPoints.map(\.name) }

    func makeFunction(name functionName: String) -> (any MTLFunction)? {
        translation.entryPoint(named: functionName).map { Function(library: self, entry: $0) }
    }
}

final class Function: NSObject, MTLFunction, @unchecked Sendable {
    let library: Library
    let entry: TranslatedEntryPoint
    private let lock = NSLock()
    private var storedLabel: String?

    init(library: Library, entry: TranslatedEntryPoint) {
        self.library = library
        self.entry = entry
        super.init()
    }

    var device: any MTLDevice { library.owner }
    var name: String { entry.name }
    var functionType: MTLFunctionType { entry.stage == .vertex ? .vertex : .fragment }

    var label: String? {
        get { lock.lock(); defer { lock.unlock() }; return storedLabel }
        set { lock.lock(); storedLabel = newValue; lock.unlock() }
    }

    /// The function compiled by `D3DCompile`, from the device's cache.
    func compiled() throws -> CompiledShader {
        do {
            return try library.owner.shaders.shader(hlsl: entry.hlsl, entry: entry.hlslEntryPoint, profile: entry.profile,
                                                    name: entry.name, device: library.owner.d3d)
        } catch let error as ShaderCompileError {
            throw compileError("program_source: error: the translation of '\(error.function)' did not compile: \(error.messages)")
        }
    }
}
