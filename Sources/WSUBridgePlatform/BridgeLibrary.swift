import CWSUBridge
import Foundation
import WinSDK

// Loading WSUBridge.dll.
//
// The package does not link WSUBridge.lib. The DLL is loaded at first use,
// from the path in WSU_BRIDGE_PATH or from beside the executable, and every
// function is looked up by name into the generated table of typed pointers
// (Sources/CWSUBridge/include/WSUBridgeTable.h). So the package builds where
// the bridge has not been built, no linker search path is needed, and a
// missing DLL is one clear message.
//
// The DLL must implement exactly the version of the header this program was
// built with (`WSU_BRIDGE_VERSION`): the two are built from one header and
// shipped together, and a DLL of any other version, older or newer, is
// refused. A function the DLL does not export is filled with a stand-in that
// stops the process naming it, as an unimplemented function would.

/// Why the bridge could not be loaded.
public struct BridgeLoadError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// A loaded WSUBridge.dll and its function table.
public final class BridgeLibrary: @unchecked Sendable {
    /// The DLL's full path.
    public let path: String
    /// The table, with a stand-in for each function the DLL lacks.
    public let functions: WSUBridgeFunctions
    /// The header's functions the DLL does not export, in the header's order.
    public let missingFunctions: [String]
    /// The version of the header the DLL was built from (its
    /// `wsu_bridge_version()`), which is always `WSU_BRIDGE_VERSION`: a DLL
    /// of another version is not loaded.
    public let version: Int32

    /// The environment variable that names the DLL, or a folder holding it.
    public static let pathVariable = "WSU_BRIDGE_PATH"
    public static let fileName = "WSUBridge.dll"

    private let module: HMODULE

    private init(path: String, module: HMODULE, functions: WSUBridgeFunctions, missingFunctions: [String],
                 version: Int32) {
        self.path = path
        self.module = module
        self.functions = functions
        self.missingFunctions = missingFunctions
        self.version = version
    }

    /// A test-only export of the bridge, which the header leaves out and the
    /// table does not hold: one of the `wsu_testing_*` functions the rulings
    /// allow (note 59). The caller casts it to the function's type.
    public func testingFunction(named name: String) -> UnsafeRawPointer? {
        precondition(name.hasPrefix("wsu_testing_"), "BridgeLibrary.testingFunction: \(name) is not a testing export")
        return GetProcAddress(module, name).map { unsafeBitCast($0, to: UnsafeRawPointer.self) }
    }

    /// Where the DLL is looked for, in order: the path in WSU_BRIDGE_PATH (a
    /// file, or a folder holding WSUBridge.dll), then beside the executable.
    public static func candidatePaths(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var paths: [String] = []
        if let configured = environment[pathVariable], !configured.isEmpty {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: configured, isDirectory: &isDirectory), isDirectory.boolValue {
                paths.append((configured as NSString).appendingPathComponent(fileName))
            } else {
                paths.append(configured)
            }
        }
        if let directory = executableDirectory() {
            paths.append((directory as NSString).appendingPathComponent(fileName))
        }
        return paths.map { $0.replacingOccurrences(of: "/", with: "\\") }
    }

    /// Loads the first candidate that exists. Throws, listing the places
    /// looked in, when none does or the one found cannot be loaded.
    public static func load(candidates: [String]) throws -> BridgeLibrary {
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            let places = candidates.isEmpty ? "nowhere (no executable path, and \(pathVariable) is not set)"
                : candidates.joined(separator: "; ")
            throw BridgeLoadError(message: "WinSwiftUI: the native bridge, \(fileName), was not found. Looked in: "
                + "\(places). Build it with Bridge\\build.ps1 and put it beside the executable, or set "
                + "\(pathVariable) to its path.")
        }
        return try load(path: path)
    }

    /// Loads the DLL at `path`. Its own dependencies (the Visual C++
    /// runtime) are looked for beside it first.
    public static func load(path: String) throws -> BridgeLibrary {
        // An absolute path, always: with LOAD_WITH_ALTERED_SEARCH_PATH a
        // relative one leaves it undefined where the DLL's own dependencies
        // are looked for, and they must come from beside it and nowhere else.
        let fullPath = URL(fileURLWithPath: path).standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\")
        let module = fullPath.withCString(encodedAs: UTF16.self) {
            LoadLibraryExW($0, nil, DWORD(LOAD_WITH_ALTERED_SEARCH_PATH))
        }
        guard let module else {
            let code = GetLastError()
            throw BridgeLoadError(message: "WinSwiftUI: the native bridge at \(fullPath) could not be loaded: "
                + "\(windowsErrorDescription(code)) (error \(code)). The Visual C++ runtime it uses (msvcp140.dll, "
                + "vcruntime140.dll, vcruntime140_1.dll) must be beside it or installed.")
        }

        let count = Int(WSUBridgeFunctionCount())
        let slot = MemoryLayout<UnsafeRawPointer>.size
        precondition(MemoryLayout<WSUBridgeFunctions>.size == count * slot,
                     "WSUBridgePlatform: the generated table has \(MemoryLayout<WSUBridgeFunctions>.size / slot) "
                     + "fields but \(count) names; run Scripts\\generate-bridge-table.ps1")
        var missing: [String] = []
        let storage = UnsafeMutableRawPointer.allocate(byteCount: count * slot,
                                                       alignment: MemoryLayout<WSUBridgeFunctions>.alignment)
        defer { storage.deallocate() }
        for index in 0..<count {
            let name = String(cString: WSUBridgeFunctionName(Int32(index))!)
            var address: UnsafeRawPointer?
            if let procedure = GetProcAddress(module, name) {
                address = unsafeBitCast(procedure, to: UnsafeRawPointer.self)
            }
            if address == nil {
                missing.append(name)
                address = UnsafeRawPointer(WSUBridgeMissingFunctionStub(Int32(index)))
            }
            storage.storeBytes(of: address, toByteOffset: index * slot, as: UnsafeRawPointer?.self)
        }
        if missing.count == count {
            FreeLibrary(module)
            throw BridgeLoadError(message: "WinSwiftUI: \(fullPath) is not the native bridge: it exports none of "
                + "the functions of WSUBridge.h (the first is \(WSUBridgeFunctionName(0).map { String(cString: $0) } ?? "?")).")
        }
        let functions = storage.load(as: WSUBridgeFunctions.self)
        // A DLL that does not export the function implements version 1.
        let version = missing.contains("wsu_bridge_version") ? 1 : functions.wsu_bridge_version()
        if let mismatch = versionMismatch(version, path: fullPath) {
            FreeLibrary(module)
            throw mismatch
        }
        return BridgeLibrary(path: fullPath, module: module, functions: functions, missingFunctions: missing,
                             version: version)
    }

    /// Why a DLL at `path` that implements `version` of the header is
    /// refused, or nil when it is this program's version.
    public static func versionMismatch(_ version: Int32, path: String) -> BridgeLoadError? {
        guard version != WSU_BRIDGE_VERSION else { return nil }
        return BridgeLoadError(message: "WinSwiftUI: the WSUBridge.dll at \(path) implements version \(version) of the "
            + "bridge's interface, and this program was built with version \(WSU_BRIDGE_VERSION); the two must be the "
            + "same. Rebuild the bridge with Bridge\\build.ps1 and put the new WSUBridge.dll beside the program.")
    }

    /// The folder of the running executable.
    static func executableDirectory() -> String? {
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let length = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
        guard length > 0, Int(length) < buffer.count else { return nil }
        let path = String(decoding: buffer[0..<Int(length)], as: UTF16.self)
        return (path as NSString).deletingLastPathComponent
    }
}

/// The system's description of a Windows error code.
func windowsErrorDescription(_ code: DWORD) -> String {
    var buffer: UnsafeMutablePointer<WCHAR>?
    let flags = DWORD(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS)
    let length = withUnsafeMutablePointer(to: &buffer) { pointer in
        pointer.withMemoryRebound(to: WCHAR.self, capacity: 1) {
            FormatMessageW(flags, nil, code, 0, $0, 0, nil)
        }
    }
    guard length > 0, let buffer else { return "unknown error" }
    defer { LocalFree(buffer) }
    return String(decoding: UnsafeBufferPointer(start: buffer, count: Int(length)), as: UTF16.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: The loaded bridge

/// Loads the bridge once per process and keeps it.
public enum BridgeLoader {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var library: BridgeLibrary?
    nonisolated(unsafe) static var loadedPath = ""

    /// The bridge, loaded from the default places the first time. Throws
    /// `BridgeLoadError` when it cannot be loaded; a later call tries again.
    public static func shared() throws -> BridgeLibrary {
        lock.lock()
        defer { lock.unlock() }
        if let library { return library }
        let loaded = try BridgeLibrary.load(candidates: BridgeLibrary.candidatePaths())
        install(loaded)
        return loaded
    }

    private static func install(_ loaded: BridgeLibrary) {
        library = loaded
        loadedPath = loaded.path
        WSUBridgeSetMissingFunctionHandler { name in
            fatalError("WinSwiftUI: \(String(cString: name)) is not implemented: the WSUBridge.dll at "
                + "\(BridgeLoader.loadedPath) does not export it")
        }
        if let first = loaded.missingFunctions.first {
            let count = loaded.missingFunctions.count
            let message = "WinSwiftUI: the WSUBridge.dll at \(loaded.path) lacks \(count) function"
                + (count == 1 ? "" : "s") + " of its header (\(loaded.missingFunctions.joined(separator: ", "))); "
                + "\(count == 1 ? "it is" : "they are") treated as not implemented, and calling \(count == 1 ? "it" : "one") "
                + "stops the program. The first is \(first).\n"
            FileHandle.standardError.write(message.data(using: .utf8)!)
        }
    }
}

/// The bridge's functions. The first use loads the DLL, and stops the process
/// with `BridgeLoadError`'s message when it cannot be loaded.
let bridge: WSUBridgeFunctions = {
    do {
        return try BridgeLoader.shared().functions
    } catch {
        startupFailure(String(describing: error))
    }
}()

/// Stops the process because the platform cannot start, as `fatalError`
/// does. A windowed program (linked for the Windows subsystem, as
/// Scripts\package-app.ps1 links an app) has no console to print the message
/// to, so it is also shown in a dialog: a missing bridge or Windows App
/// Runtime is never a silent exit. A console program, such as a test or a
/// development build, only prints it, whether or not a console is attached.
/// So does any program in the bridge's background mode (`WSU_BACKGROUND=1`):
/// a tool is running it, and nothing may come up on the desktop of whoever
/// is using the machine.
func startupFailure(_ message: String) -> Never {
    if isWindowedProgram(), ProcessInfo.processInfo.environment["WSU_BACKGROUND"] != "1" {
        let title = ProcessInfo.processInfo.processName
        message.withCString(encodedAs: UTF16.self) { text in
            title.withCString(encodedAs: UTF16.self) { caption in
                _ = MessageBoxW(nil, text, caption, UINT(MB_OK | MB_ICONERROR))
            }
        }
    }
    fatalError(message)
}

/// Whether the executable is linked for the Windows (GUI) subsystem, read
/// from its own PE header.
func isWindowedProgram() -> Bool {
    guard let base = GetModuleHandleW(nil) else { return false }
    let image = UnsafeRawPointer(base)
    let dos = image.loadUnaligned(as: IMAGE_DOS_HEADER.self)
    let headers = image.loadUnaligned(fromByteOffset: Int(dos.e_lfanew), as: IMAGE_NT_HEADERS64.self)
    return headers.OptionalHeader.Subsystem == WORD(IMAGE_SUBSYSTEM_WINDOWS_GUI)
}

// MARK: Not implemented yet

/// The bridge's message for its last failure on this thread.
func bridgeLastError() -> String {
    bridge.wsu_last_error_message().map { String(cString: $0) } ?? ""
}

/// Stops the process, naming `function`, when the bridge reports that it is
/// not implemented. Called right after each call into a part of the bridge
/// that may not be implemented yet. The bridge's message for such a call
/// starts with the function's name and says "is not implemented"; it is never
/// left over from an earlier call, since an earlier call of the same function
/// would have stopped the process.
func checkImplemented(_ function: StaticString, _ detail: @autoclosure () -> String = "") {
    guard let message = bridge.wsu_last_error_message() else { return }
    let name = function.utf8Start
    let length = function.utf8CodeUnitCount
    guard strncmp(message, UnsafeRawPointer(name).assumingMemoryBound(to: CChar.self), length) == 0 else { return }
    let text = String(cString: message)
    guard text.contains("is not implemented") else { return }
    let extra = detail()
    fatalError("WinSwiftUI: \(function)\(extra.isEmpty ? "" : " (\(extra))") is not implemented by WSUBridge.dll yet: "
        + text)
}
