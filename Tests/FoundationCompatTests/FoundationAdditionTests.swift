import FoundationCompat
import XCTest

/// Foundation API that Windows Foundation lacks: data compression, sequences
/// of notifications, and an `NSRange`'s place in an attributed string.
final class FoundationAdditionTests: XCTestCase {
    // MARK: Compression

    private func samples() -> [Data] {
        var generator = SystemRandomNumberGenerator()
        return [
            Data(),
            Data([7]),
            Data("hello".utf8),
            Data(repeating: 0, count: 3_000_000),
            Data(String(repeating: #"{"triangle_id":12,"distance":0.25},"#, count: 40_000).utf8),
            Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &generator) }),
        ]
    }

    func testCompressedDataComesBackWhole() throws {
        for algorithm in [NSData.CompressionAlgorithm.lzfse, .zlib] {
            for sample in samples() {
                let packed = try (sample as NSData).compressed(using: algorithm)
                XCTAssertEqual(try packed.decompressed(using: algorithm) as Data, sample, "\(algorithm), \(sample.count) bytes")
                if sample.count > 1_000_000 { XCTAssertLessThan(packed.length, sample.count / 20) }
            }
        }
    }

    func testDamagedStreamsAreRefused() throws {
        let sample = Data(String(repeating: "Some text to pack. ", count: 5_000).utf8)
        for algorithm in [NSData.CompressionAlgorithm.lzfse, .zlib] {
            let packed = try (sample as NSData).compressed(using: algorithm) as Data
            for damaged in [Data("nothing of the kind, but long enough to look at".utf8), Data(packed.prefix(packed.count / 2)), Data()] {
                XCTAssertThrowsError(try (damaged as NSData).decompressed(using: algorithm), "\(algorithm), \(damaged.count) bytes") {
                    XCTAssertEqual(($0 as? CocoaError)?.code, .decompressionFailed)
                }
            }
        }
    }

    /// The streams are the ones a Mac makes and reads: LZFSE blocks that end
    /// with its end marker, and DEFLATE with no zlib header.
    func testStreamsAreTheFormatsThemselves() throws {
        let text = Data("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".utf8)
        let lzfse = try (text as NSData).compressed(using: .lzfse) as Data
        XCTAssertEqual(lzfse.prefix(3), Data("bvx".utf8))
        XCTAssertEqual(lzfse.suffix(4), Data("bvx$".utf8))
        XCTAssertEqual(try (Data("bvx$".utf8) as NSData).decompressed(using: .lzfse) as Data, Data())
        // "hello" as one final block of fixed codes.
        let deflated = Data([0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00])
        XCTAssertEqual(try (deflated as NSData).decompressed(using: .zlib) as Data, Data("hello".utf8))
        XCTAssertEqual(try (Data("hello".utf8) as NSData).compressed(using: .zlib) as Data, deflated)
    }

    func testMutableDataIsCompressedInPlace() throws {
        let sample = Data(String(repeating: "in place ", count: 1_000).utf8)
        let data = NSMutableData(data: sample)
        try data.compress(using: .lzfse)
        XCTAssertLessThan(data.length, sample.count)
        try data.decompress(using: .lzfse)
        XCTAssertEqual(data as Data, sample)
    }

    // MARK: Notifications

    private static let name = Notification.Name("FoundationAdditionTests")

    func testAnIteratorKeepsWhatIsPostedFromItsMakingOn() async {
        let center = NotificationCenter(), sender = NSObject()
        center.post(name: Self.name, object: nil, userInfo: ["number": 0])
        var iterator = center.notifications(named: Self.name).makeAsyncIterator()
        for number in 1...3 { center.post(name: Self.name, object: sender, userInfo: ["number": number]) }
        center.post(name: .init("another"), object: nil)
        for number in 1...3 {
            let notification = await iterator.next()
            XCTAssertEqual(notification?.userInfo?["number"] as? Int, number)
            XCTAssertTrue(notification?.object as AnyObject === sender)
        }
    }

    func testOnlyTheGivenSendersNotificationsArrive() async {
        let center = NotificationCenter(), sender = NSObject(), other = NSObject()
        var iterator = center.notifications(named: Self.name, object: sender).map { $0.userInfo?["number"] as? Int }.makeAsyncIterator()
        center.post(name: Self.name, object: other, userInfo: ["number": 1])
        center.post(name: Self.name, object: sender, userInfo: ["number": 2])
        let number = await iterator.next()
        XCTAssertEqual(number, 2)
    }

    func testACancelledTaskStopsWaiting() async {
        let center = NotificationCenter()
        let waiting = Task {
            var count = 0
            for await _ in center.notifications(named: Self.name) { count += 1 }
            return count
        }
        waiting.cancel()
        let count = await waiting.value
        XCTAssertEqual(count, 0)
    }

    func testAnIteratorLetGoOfNoLongerObserves() {
        final class Sender: NSObject {}
        let center = NotificationCenter()
        weak var sent: Sender?
        do {
            let iterator = center.notifications(named: Self.name).makeAsyncIterator()
            withExtendedLifetime(iterator) {
                let sender = Sender()
                sent = sender
                center.post(name: Self.name, object: sender)
                XCTAssertNotNil(sent)
            }
        }
        XCTAssertNil(sent, "The kept notification must go with its iterator.")
    }

    // MARK: Ranges of attributed strings

    func testAnNSRangeFindsItsPlaceInAnAttributedString() throws {
        let text = "a😀é שלום z"
        var string = AttributedString(text)
        let whole = text as NSString
        for part in ["😀", "שלום", "z", text] {
            let found = try XCTUnwrap(Range(whole.range(of: part), in: string))
            XCTAssertEqual(String(string[found].characters), part)
        }
        let first = try XCTUnwrap(Range(whole.range(of: "é"), in: string))
        string[first].link = URL(string: "x:y")
        XCTAssertEqual(string.runs.count, 3)
        let empty = try XCTUnwrap(Range(NSRange(location: whole.length, length: 0), in: string))
        XCTAssertEqual(empty.lowerBound, string.endIndex)
        XCTAssertNil(Range(NSRange(location: whole.length, length: 1), in: string))
        XCTAssertNil(Range(NSRange(location: NSNotFound, length: 0), in: string))
    }
}
