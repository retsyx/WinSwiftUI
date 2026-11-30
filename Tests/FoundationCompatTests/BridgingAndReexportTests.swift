import FoundationCompat
import XCTest

/// Source that compiles on macOS with `import Foundation` alone.
final class BridgingAndReexportTests: XCTestCase {
    func testMutableDictionaryIsMadeFromAnNSDictionaryWithoutACast() {
        let native: NSDictionary = ["brepAsset": "source.brep", "validatedNative": true, "count": 3]
        let merged = NSMutableDictionary(dictionary: native)
        merged.addEntries(from: ["extra": 1.5])
        XCTAssertEqual(merged.count, 4)
        XCTAssertEqual(merged["brepAsset"] as? String, "source.brep")
        XCTAssertEqual(merged["validatedNative"] as? Bool, true)
        XCTAssertEqual(merged["count"] as? Int, 3)
        XCTAssertEqual(merged["extra"] as? Double, 1.5)
        // The original is untouched, and an immutable copy is equal to it.
        XCTAssertEqual(native.count, 3)
        XCTAssertEqual(NSDictionary(dictionary: native), native)
    }

    func testObservationIsVisibleThroughFoundation() {
        final class Model: @unchecked Sendable { var changed = false }
        let model = Model()
        let counter = Counter()
        withObservationTracking {
            _ = counter.value
        } onChange: {
            model.changed = true
        }
        XCTAssertFalse(model.changed)
        counter.value += 1
        XCTAssertTrue(model.changed)
    }

    func testURLLoadingTypesAreVisibleThroughFoundation() {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:1/health")!)
        request.httpMethod = "POST"
        request.setValue("Bearer token", forHTTPHeaderField: "Authorization")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
        let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: ["X-A": "b"])
        XCTAssertEqual(response?.statusCode, 204)
        XCTAssertEqual(response?.value(forHTTPHeaderField: "X-A"), "b")
        XCTAssertNotNil(URLSession(configuration: .ephemeral))
    }
}

@Observable
private final class Counter {
    var value = 0
}
