import CWSUBridge
import Foundation
import WSUBridgePlatform
import XCTest

/// The generated table against the header, and loading the DLL.
final class BridgeTableTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let header = root.appendingPathComponent("Bridge/include/WSUBridge.h")

    /// The header's functions, in order, read here independently of the
    /// generator: every declaration that begins with WSU_API.
    static func headerFunctions() throws -> [String] {
        var text = try String(contentsOf: header, encoding: .utf8)
        // Block comments, line comments and preprocessor lines say WSU_API
        // too, without declaring anything.
        while let start = text.range(of: "/*"), let end = text.range(of: "*/", range: start.upperBound..<text.endIndex) {
            text.replaceSubrange(start.lowerBound..<end.upperBound, with: " ")
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("#") { return "" }
            if let comment = line.range(of: "//") { return line[..<comment.lowerBound] }
            return line
        }
        let code = lines.joined(separator: " ")
        var names: [String] = []
        var search = code.startIndex
        while let declaration = code.range(of: "WSU_API", range: search..<code.endIndex) {
            guard let open = code.range(of: "(", range: declaration.upperBound..<code.endIndex) else { break }
            let before = code[declaration.upperBound..<open.lowerBound]
            let identifier = before.reversed().drop { $0 == " " }.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            names.append(String(identifier.reversed()))
            search = open.upperBound
        }
        return names
    }

    static var tableFunctions: [String] {
        (0..<WSUBridgeFunctionCount()).map { String(cString: WSUBridgeFunctionName($0)!) }
    }

    func testTableHasTheHeadersFunctionsInOrder() throws {
        let header = try Self.headerFunctions()
        XCTAssertGreaterThan(header.count, 150, "the header parser found too few functions")
        XCTAssertTrue(header.allSatisfy { $0.hasPrefix("wsu_") }, "not every declaration is a wsu_ function: \(header)")
        let table = Self.tableFunctions
        XCTAssertEqual(table.count, header.count,
                       "the table and the header have different numbers of functions; run Scripts\\generate-bridge-table.ps1")
        XCTAssertEqual(Set(header).subtracting(table).sorted(), [], "in the header, not the table")
        XCTAssertEqual(Set(table).subtracting(header).sorted(), [], "in the table, not the header")
        XCTAssertEqual(table, header, "the table's order differs from the header's")
        XCTAssertNil(WSUBridgeFunctionName(Int32(table.count)))
    }

    func testTableStructHasOnePointerPerFunction() {
        XCTAssertEqual(MemoryLayout<WSUBridgeFunctions>.size,
                       Int(WSUBridgeFunctionCount()) * MemoryLayout<UnsafeRawPointer>.size)
        for index in 0..<WSUBridgeFunctionCount() {
            XCTAssertNotNil(WSUBridgeMissingFunctionStub(index), "no stand-in for \(Self.tableFunctions[Int(index)])")
        }
    }

    // MARK: Loading

    func testMissingDLLIsOneClearMessage() throws {
        let nowhere = FileManager.default.temporaryDirectory
            .appendingPathComponent("WSUBridgePlatformTests-\(UUID().uuidString)").path
            .replacingOccurrences(of: "/", with: "\\")
        let candidates = BridgeLibrary.candidatePaths(environment: [BridgeLibrary.pathVariable: nowhere])
        XCTAssertEqual(candidates.first, nowhere, "WSU_BRIDGE_PATH comes first")
        let besideExecutable = candidates.last ?? ""
        XCTAssertTrue(besideExecutable.hasSuffix("WSUBridge.dll"), "the second place is beside the executable: \(candidates)")

        XCTAssertThrowsError(try BridgeLibrary.load(candidates: [nowhere, nowhere + "\\WSUBridge.dll"])) { error in
            let message = String(describing: error)
            XCTAssertTrue(message.contains("WSUBridge.dll, was not found"), message)
            XCTAssertTrue(message.contains(nowhere), "names the places looked in: \(message)")
            XCTAssertTrue(message.contains("WSU_BRIDGE_PATH"), "says how to point at it: \(message)")
            XCTAssertTrue(message.contains("Bridge\\build.ps1"), "says how to build it: \(message)")
        }
    }

    func testAFolderInTheVariableMeansTheDLLInIt() {
        let folder = FileManager.default.temporaryDirectory.path
        let candidates = BridgeLibrary.candidatePaths(environment: [BridgeLibrary.pathVariable: folder])
        XCTAssertEqual(candidates.first, (folder as NSString).appendingPathComponent("WSUBridge.dll")
            .replacingOccurrences(of: "/", with: "\\"))
    }

    func testAFileThatIsNotTheBridgeIsRefused() throws {
        // A DLL every process has, which exports none of the bridge's functions.
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        let kernel = system + "\\System32\\kernel32.dll"
        XCTAssertThrowsError(try BridgeLibrary.load(path: kernel)) { error in
            XCTAssertTrue(String(describing: error).contains("is not the native bridge"), String(describing: error))
        }
    }

    /// A DLL of any version but the header's is refused, older or newer,
    /// with both versions named and the way to rebuild it.
    func testOnlyTheHeadersVersionIsTaken() {
        XCTAssertNil(BridgeLibrary.versionMismatch(WSU_BRIDGE_VERSION, path: "C:\\app\\WSUBridge.dll"))
        for version in [1, WSU_BRIDGE_VERSION - 1, WSU_BRIDGE_VERSION + 1] {
            guard let error = BridgeLibrary.versionMismatch(version, path: "C:\\app\\WSUBridge.dll") else {
                XCTFail("a DLL of version \(version) is taken by a program of version \(WSU_BRIDGE_VERSION)")
                continue
            }
            let message = String(describing: error)
            XCTAssertTrue(message.contains("version \(version) "), "names the DLL's version: \(message)")
            XCTAssertTrue(message.contains("version \(WSU_BRIDGE_VERSION)"), "names the program's version: \(message)")
            XCTAssertTrue(message.contains("C:\\app\\WSUBridge.dll"), "names the DLL: \(message)")
            XCTAssertTrue(message.contains("Rebuild the bridge with Bridge\\build.ps1"), "says to rebuild it: \(message)")
        }
    }

    /// With the bridge built in this checkout, every function resolves.
    func testBuiltBridgeLoads() throws {
        let dll = Self.root.appendingPathComponent("Bridge/build/Release/WSUBridge.dll").path
        guard FileManager.default.fileExists(atPath: dll) else {
            throw XCTSkip("the bridge is not built here; run Bridge\\build.ps1")
        }
        let library = try BridgeLibrary.load(path: dll)
        XCTAssertEqual(library.version, WSU_BRIDGE_VERSION, "the bridge built here is the header's version")
        // The bridge built here exports every function of the header, with
        // none excused.
        XCTAssertEqual(library.missingFunctions, [], "the header's functions the DLL does not export")
        XCTAssertNotNil(library.testingFunction(named: "wsu_testing_pointer"))
    }
}
