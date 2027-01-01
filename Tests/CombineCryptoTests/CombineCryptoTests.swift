import Foundation
import WSUCombine
import WSUCryptoKit
import XCTest

// What LAD uses from Combine and CryptoKit, against the packages that stand in
// for them: OpenCombine and swift-crypto.

private final class Model: ObservableObject {
    @Published var count = 0
    @Published private(set) var label: String?
    var untracked = 0

    func rename(_ value: String) { label = value }
}

private final class Derived: ObservableObject {
    @Published var flag = false
}

/// An object that says itself that it changes, and publishes nothing.
private class Announcing: ObservableObject {
    var count = 0

    func add() {
        objectWillChange.send()
        count += 1
    }
}

private final class AnnouncingMore: Announcing {}

final class CombineTests: XCTestCase {
    /// A subscriber that goes with the publisher of an object that is gone
    /// may ask for a publisher itself.
    func testASubscribersEndMayAskForAPublisher() {
        final class Asking: Subscriber, @unchecked Sendable {
            let other: Announcing
            let ended: XCTestExpectation
            init(other: Announcing, ended: XCTestExpectation) { (self.other, self.ended) = (other, ended) }
            deinit {
                _ = other.objectWillChange
                ended.fulfill()
            }
            func receive(subscription: Subscription) { subscription.request(.unlimited) }
            func receive(_ input: Void) -> Subscribers.Demand { .none }
            func receive(completion: Subscribers.Completion<Never>) {}
        }
        let ended = expectation(description: "the subscribers of the objects that are gone have ended")
        ended.expectedFulfillmentCount = 50
        let thread = Thread {
            let other = Announcing()
            for _ in 0..<50 { Announcing().objectWillChange.subscribe(Asking(other: other, ended: ended)) }
            // What is kept for objects that are gone is let go of by and by.
            let others = (0..<200).map { _ in Announcing() }
            for object in others { _ = object.objectWillChange }
        }
        thread.start()
        wait(for: [ended], timeout: 20)
    }

    /// An object without `@Published` properties has one publisher of its
    /// changes as well, its own.
    func testAnObjectThatPublishesNothingAnnouncesItsChangesItself() {
        func publisher<T: ObservableObject>(of object: T) -> T.ObjectWillChangePublisher { object.objectWillChange }
        for object in [Announcing(), AnnouncingMore()] {
            var seenBefore: [Int] = []
            let subscription = publisher(of: object).sink { seenBefore.append(object.count) }
            object.add()
            object.add()
            XCTAssertEqual(seenBefore, [0, 1])
            XCTAssertTrue(publisher(of: object) === object.objectWillChange)
            XCTAssertFalse(object.objectWillChange === Announcing().objectWillChange)
            subscription.cancel()
            object.add()
            XCTAssertEqual(seenBefore.count, 2)
        }
        // Objects that come where others were start anew.
        for _ in 0..<500 {
            let object = Announcing()
            var seen = 0
            let subscription = object.objectWillChange.sink { seen += 1 }
            object.add()
            XCTAssertEqual(seen, 1)
            subscription.cancel()
        }
    }

    /// SwiftUI depends on this: assigning a `@Published` property announces
    /// the change through the synthesized `objectWillChange`, before the
    /// value changes.
    func testPublishedPropertyAnnouncesThroughObjectWillChange() {
        let model = Model()
        var seenBefore: [Int] = []
        let subscription = model.objectWillChange.sink { seenBefore.append(model.count) }
        model.count = 1
        model.count = 2
        model.untracked = 9
        model.rename("x")
        XCTAssertEqual(seenBefore, [0, 1, 2])
        subscription.cancel()
        model.count = 3
        XCTAssertEqual(seenBefore.count, 3)
    }

    func testProjectedPublisherAndStorage() {
        let model = Model()
        var values: [Int] = []
        var subscriptions: Set<AnyCancellable> = []
        model.$count.sink { values.append($0) }.store(in: &subscriptions)
        model.count = 5
        XCTAssertEqual(values, [0, 5])
        subscriptions.removeAll()
        model.count = 6
        XCTAssertEqual(values, [0, 5])
    }

    func testEachObjectHasItsOwnPublisher() {
        let first = Derived(), second = Derived()
        var fired = 0
        let subscription = first.objectWillChange.sink { fired += 1 }
        second.flag = true
        XCTAssertEqual(fired, 0)
        first.flag = true
        XCTAssertEqual(fired, 1)
        subscription.cancel()
    }

    /// `NotificationCenter.default.publisher(for:).sink`, as LAD's AppState uses it.
    func testNotificationCenterPublisher() {
        let name = Notification.Name("WSUCombineTests.changed")
        var received = 0
        let subscription: AnyCancellable? = NotificationCenter.default.publisher(for: name).sink { _ in received += 1 }
        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertEqual(received, 1)
        subscription?.cancel()
        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertEqual(received, 1)
    }

    func testSubjectsAndOperators() {
        let subject = PassthroughSubject<Int, Never>()
        var doubled: [Int] = []
        let subscription = subject.map { $0 * 2 }.filter { $0 > 2 }.sink { doubled.append($0) }
        [1, 2, 3].forEach(subject.send)
        XCTAssertEqual(doubled, [4, 6])
        subscription.cancel()
    }
}

final class CryptoKitTests: XCTestCase {
    private func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The two forms LAD uses: one-shot hashing of any `DataProtocol`, and
    /// incremental hashing with `update(data:)` and `finalize()`.
    func testSHA256() {
        let expected = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertEqual(hex(SHA256.hash(data: Data("abc".utf8))), expected)
        XCTAssertEqual(hex(SHA256.hash(data: Array("abc".utf8))), expected)

        var hasher = SHA256()
        hasher.update(data: Data("a".utf8))
        hasher.update(data: Data("bc".utf8))
        let digest: SHA256.Digest = hasher.finalize()
        XCTAssertEqual(hex(digest), expected)
        XCTAssertEqual(SHA256.Digest.byteCount, 32)
    }
}
