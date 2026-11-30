import FoundationCompat
import XCTest

/// A value set from a load handler's completion.
private final class Answer: @unchecked Sendable {
    var data: Data?
    var error: (any Error)?
    var calls = 0
}

final class ItemProviderInPlaceTests: XCTestCase {
    func testALoadHandlerThatAnswersAtOnceAnswersBeforeTheCallReturns() {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { completion in
            completion(Data("now".utf8), nil)
            return nil
        }
        let answer = Answer()
        provider._wsuLoadDataInPlace(forTypeIdentifier: "public.utf8-plain-text") { data, error in
            answer.data = data
            answer.error = error
            answer.calls += 1
        }
        XCTAssertEqual(answer.calls, 1)
        XCTAssertEqual(answer.data, Data("now".utf8))
        XCTAssertNil(answer.error)
    }

    func testARepresentationIsFoundByConformance() {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { completion in
            completion(Data("text".utf8), nil)
            return nil
        }
        let answer = Answer()
        provider._wsuLoadDataInPlace(forTypeIdentifier: "public.plain-text") { data, _ in answer.data = data }
        XCTAssertEqual(answer.data, Data("text".utf8))
    }

    func testAMissingTypeAnswersAtOnceWithAnError() {
        let provider = NSItemProvider()
        let answer = Answer()
        provider._wsuLoadDataInPlace(forTypeIdentifier: "public.png") { data, error in
            answer.data = data
            answer.error = error
            answer.calls += 1
        }
        XCTAssertEqual(answer.calls, 1)
        XCTAssertNil(answer.data)
        XCTAssertEqual((answer.error as NSError?)?.domain, NSItemProvider.errorDomain)
        XCTAssertEqual((answer.error as NSError?)?.code, NSItemProvider.ErrorCode.itemUnavailableError.rawValue)
    }

    func testALoadHandlerThatAnswersLaterAnswersLater() {
        let provider = NSItemProvider()
        let later = expectation(description: "the answer")
        provider.registerDataRepresentation(forTypeIdentifier: "public.data", visibility: .all) { completion in
            DispatchQueue.global().async { completion(Data([7]), nil) }
            return nil
        }
        let answer = Answer()
        provider._wsuLoadDataInPlace(forTypeIdentifier: "public.data") { data, _ in
            answer.data = data
            later.fulfill()
        }
        wait(for: [later], timeout: 5)
        XCTAssertEqual(answer.data, Data([7]))
    }
}
