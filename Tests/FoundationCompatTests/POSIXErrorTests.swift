import Foundation
import FoundationCompat
import WSUDarwin
import XCTest

/// What a Mac says of a failure the system numbered, and how Mac code asks.
final class POSIXErrorTests: XCTestCase {
    func testAnNSErrorOfThePOSIXDomainIsAPOSIXError() {
        let error: any Error = NSError(domain: NSPOSIXErrorDomain, code: Int(WSUDarwin.EEXIST), userInfo: [NSFilePathErrorKey: "/x"])
        XCTAssertEqual((error as? POSIXError)?.code, .EEXIST)
        XCTAssertTrue(error is POSIXError)
        do { throw error } catch let error as POSIXError where error.code == .EEXIST {} catch { XCTFail("\(error)") }

        for other in [NSError(domain: NSCocoaErrorDomain, code: 17), NSError(domain: NSPOSIXErrorDomain, code: 99_999)] {
            XCTAssertNil((other as any Error) as? POSIXError, "\(other)")
        }
        let own: any Error = POSIXError(.ENOSPC)
        XCTAssertEqual((own as? POSIXError)?.code, .ENOSPC)
        XCTAssertEqual((own as NSError).domain, NSPOSIXErrorDomain)
        XCTAssertEqual((own as NSError).code, Int(WSUDarwin.ENOSPC))
    }

    /// Windows calls a name that is too long invalid, like one with a
    /// character it does not allow; a Mac tells the two apart.
    func testANameThatIsTooLongIsSaidToBe() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("WSUNameTests-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let long = folder.appendingPathComponent(String(repeating: "n", count: 256)), longest = folder.appendingPathComponent(String(repeating: "n", count: 255))
        let ways: [(URL) throws -> Void] = [
            { try manager._wsuCreateDirectory(at: $0, withIntermediateDirectories: false, attributes: nil) },
            { try manager._wsuCreateDirectory(atPath: $0.path, withIntermediateDirectories: true, attributes: nil) },
            { try manager._wsuCreateDirectory(at: $0, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) },
            { try Data("x".utf8)._wsuWrite(to: $0) },
            { try "x"._wsuWrite(toFile: $0.path, atomically: false, encoding: .utf8) },
        ]
        for (index, way) in ways.enumerated() {
            XCTAssertThrowsError(try way(long), "\(index)") { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteInvalidFileName, "\(index)")
                let reason = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
                XCTAssertEqual(reason?.domain, NSPOSIXErrorDomain, "\(index)")
                XCTAssertEqual(reason?.code, Int(WSUDarwin.ENAMETOOLONG), "\(index)")
            }
            try way(longest)
            try manager.removeItem(at: longest)
        }
    }
}
