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

    /// What an app shows its user for an error: the form and the words a Mac has.
    func testAnErrorDescribesItselfAsAMacsDoes() {
        XCTAssertEqual(NWError.posix(.EPIPE).localizedDescription, "The operation couldn’t be completed. (Network.NWError error 32 - Broken pipe)")
        XCTAssertEqual((NWError.posix(.EACCES) as Error).localizedDescription,
                       "The operation couldn’t be completed. (Network.NWError error 13 - Permission denied)")
        XCTAssertEqual(NWError.dns(-65554).localizedDescription, "The operation couldn’t be completed. (Network.NWError error -65554)")
        // A socket error has the words of the code that stands for it here.
        XCTAssertEqual(NWError.posix(.ENETDOWN).localizedDescription, "The operation couldn’t be completed. (Network.NWError error 5 - Input/output error)")
    }
}
