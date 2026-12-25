import Foundation
@testable import WSUNetwork
import XCTest

/// Darwin's names for socket errors that Windows' `POSIXErrorCode` lacks.
final class POSIXErrorCodeTests: XCTestCase {
    func testANameIsTheCodeTheModuleReports() {
        XCTAssertEqual(NWError.posix(.ECANCELED), NWError.cancelled)
        XCTAssertEqual(NWError.posix(.ECONNREFUSED), NWError(posixName: .ECONNREFUSED))
        XCTAssertEqual(NWError.posix(.EADDRINUSE), NWError(posixName: .EADDRINUSE))
        XCTAssertEqual(NWError.posix(.ETIMEDOUT), NWError(posixName: .ETIMEDOUT))
        XCTAssertNotEqual(NWError.posix(.ECANCELED), NWError.posix(.ECONNRESET))
    }
}
