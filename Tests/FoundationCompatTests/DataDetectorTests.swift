import Foundation
import FoundationCompat
import XCTest

/// `NSDataDetector` finds links as a Mac's does.
final class DataDetectorTests: XCTestCase {
    private static let link: NSTextCheckingTypes = 1 << 5

    /// What a detector finds, each as written and as a URL.
    private func links(_ text: String) throws -> [[String]] {
        let detector = try NSDataDetector(types: Self.link)
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            XCTAssertEqual(match.resultType.rawValue, Self.link)
            return [(text as NSString).substring(with: match.range), match.url?.absoluteString ?? "none"]
        }
    }

    /// Checks what is found as written; the URL is the same.
    private func check(_ text: String, _ expected: String..., line: UInt = #line) throws {
        XCTAssertEqual(try links(text), expected.map { [$0, $0] }, text, line: line)
    }

    /// Checks what is found that has no scheme, whose URL is given one.
    private func check(_ text: String, _ expected: String..., given scheme: String, line: UInt = #line) throws {
        XCTAssertEqual(try links(text), expected.map { [$0, scheme + $0] }, text, line: line)
    }

    func testAddressesWithAScheme() throws {
        try check("Go to https://example.com now", "https://example.com")
        try check("http://localhost:8080/a?b=c&d=e#f", "http://localhost:8080/a?b=c&d=e#f")
        try check("http://192.168.1.20/ and http://[::1]:80/x", "http://192.168.1.20/", "http://[::1]:80/x")
        try check("ftp://files.example.com/pub file:///C:/a/b.txt", "ftp://files.example.com/pub", "file:///C:/a/b.txt")
        try check("myapp://open?id=1, x-thing+2://y", "myapp://open?id=1", "x-thing+2://y")
        try check("https://user:word@example.com/", "https://user:word@example.com/")
        try check("mailto:me@example.com?subject=Hi", "mailto:me@example.com?subject=Hi")
        try check("HTTPS://EXAMPLE.COM/A", "HTTPS://EXAMPLE.COM/A")
        try check("page:https://example.com", "https://example.com")
        try check("http:// https://. ://x https:///a")
    }

    func testNamesInATopLevelDomain() throws {
        try check("Use www.example.com/x or example.com.", "www.example.com/x", "example.com", given: "http://")
        try check("example.co.uk:8080/a?b, sub-domain.example.museum", "example.co.uk:8080/a?b", "sub-domain.example.museum",
                  given: "http://")
        try check("a.example.com...b.example.com", "a.example.com", "b.example.com", given: "http://")
        try check("163.com", "163.com", given: "http://")
        // Paraguay's domain, as on a Mac.
        try check("main.py", "main.py", given: "http://")
        for none in ["file.txt", "v1.2.3", "1.5.in", "3.14", "e.g. this", "i.e. that", "index.html", "node.js", "part.step", "archive.zip",
                     "src/main.py", "C:\\work\\main.py", "~me.com", "window.open(x)", "It is done.In a moment", "...", "a..b", "com", ".com",
                     "@example.com", "192.168.1.1", "example.c", "-.com", "example-.com", "a_b.com"] {
            XCTAssertEqual(try links(none), [], none)
        }
    }

    func testMailAddresses() throws {
        try check("Mail me@example.com.", "me@example.com", given: "mailto:")
        try check("<first.last+tag@mail.example.org>; a_b@example.net", "first.last+tag@mail.example.org", "a_b@example.net",
                  given: "mailto:")
        for none in ["me@localhost", "me@example.txt", "me@", "@me", "me.@example.com", "a@b@c"] {
            XCTAssertEqual(try links(none), [], none)
        }
    }

    func testWhatEndsAnAddress() throws {
        for end in [".", ",", ";", ":", "!", "?", "...", "\"", "'", ">", "”", "’", "»", "…", " ", "\n", "\t", "\u{A0}", "。", "、", "`", "\\x", "**", "|"] {
            try check("https://example.com/a\(end)", "https://example.com/a")
            try check("https://example.com\(end)", "https://example.com")
        }
        try check("https://example.com/a-_~$&+=%20@/", "https://example.com/a-_~$&+=%20@/")
        try check("https://a.example,https://b.example/x,https://c.example/y;http://d.example", "https://a.example", "https://b.example/x",
                  "https://c.example/y", "http://d.example")
        try check("href='https://example.com/x','b'", "https://example.com/x")
        try check("https://example.com/Murphy's_law's", "https://example.com/Murphy's_law's")
    }

    func testBrackets() throws {
        try check("See https://en.wikipedia.org/wiki/Bracket_(architecture), then (http://example.com/a?b=1&c=2).",
                  "https://en.wikipedia.org/wiki/Bracket_(architecture)", "http://example.com/a?b=1&c=2")
        try check("(see https://example.com/a(b)c_(d)) [https://example.com] [this](https://example.net/x#y); (example)",
                  "https://example.com/a(b)c_(d)", "https://example.com", "https://example.net/x#y")
        XCTAssertEqual(try links("https://example.com/a[1] https://example.com/b("),
                       [["https://example.com/a[1]", "https://example.com/a%5B1%5D"], ["https://example.com/b", "https://example.com/b"]])
    }

    func testRangesCountUTF16() throws {
        let text = "👍 ü https://example.com/maß 👍 example.com"
        let detector = try NSDataDetector(types: Self.link)
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        XCTAssertEqual(matches.map(\.range), [NSRange(location: 5, length: 23), NSRange(location: 32, length: 11)])
        XCTAssertEqual(matches.first?.url?.absoluteString, "https://example.com/ma%C3%9F")
        XCTAssertEqual(matches.first?.numberOfRanges, 1)
        XCTAssertEqual(matches.first?.range(at: 0), matches.first?.range)
    }

    func testMatchingMethods() throws {
        let detector = try NSDataDetector(types: Self.link)
        let text = "a.com b.com c.com", all = NSRange(location: 0, length: 17)
        XCTAssertEqual(detector.numberOfMatches(in: text, range: all), 3)
        XCTAssertEqual(detector.numberOfMatches(in: text, options: .anchored, range: all), 1)
        XCTAssertEqual(detector.numberOfMatches(in: text, options: .anchored, range: NSRange(location: 1, length: 16)), 0)
        XCTAssertEqual(detector.numberOfMatches(in: text, range: NSRange(location: 3, length: 7)), 1, "Only what is in the range.")
        XCTAssertEqual(detector.firstMatch(in: text, range: NSRange(location: 5, length: 12))?.url?.absoluteString, "http://b.com")
        XCTAssertEqual(detector.rangeOfFirstMatch(in: text, range: all), NSRange(location: 0, length: 5))
        XCTAssertNil(detector.firstMatch(in: "none", range: NSRange(location: 0, length: 4)))
        XCTAssertEqual(detector.rangeOfFirstMatch(in: "none", range: NSRange(location: 0, length: 4)).location, NSNotFound)
        var seen: [Int] = [], completed = false
        detector.enumerateMatches(in: text, options: .reportCompletion, range: all) { result, flags, stop in
            if let result { seen.append(result.range.location) } else { completed = flags.contains(.completed) }
        }
        XCTAssertEqual(seen, [0, 6, 12])
        XCTAssertTrue(completed)
        seen = []
        detector.enumerateMatches(in: text, range: all) { result, _, stop in
            seen.append(result?.range.location ?? -1)
            if seen.count == 2 { stop.pointee = true }
        }
        XCTAssertEqual(seen, [0, 6])
    }

    func testADetectorOfNothingItCanFindIsRefused() {
        XCTAssertThrowsError(try NSDataDetector(types: 0))
        XCTAssertThrowsError(try NSDataDetector(types: NSTextCheckingResult.CheckingType.regularExpression.rawValue))
        XCTAssertEqual(try NSDataDetector(types: Self.link), try NSDataDetector(types: Self.link))
    }

    /// Texts on which reading anything twice for each character shows: a
    /// time in proportion to the square would be minutes.
    func testTheTimeIsInProportionToTheText() throws {
        let detector = try NSDataDetector(types: Self.link)
        let length = 1 << 17
        for piece in ["a", ".", "a.", "a@", "a.a@", "http://", "://", "https://a/(", "(", "https://a.com/x?y=1 ", "a.com,", "ü.", "'"] {
            let text = String(repeating: piece, count: length / piece.utf16.count)
            let began = ContinuousClock.now
            _ = detector.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
            XCTAssertLessThan(ContinuousClock.now - began, .seconds(10), piece)
        }
        let one = "https://example.com/" + String(repeating: "(a),", count: length / 4)
        XCTAssertEqual(detector.firstMatch(in: one, range: NSRange(location: 0, length: one.utf16.count))?.range.length, one.utf16.count - 1)
    }
}
