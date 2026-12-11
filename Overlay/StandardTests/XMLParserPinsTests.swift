// `XMLParser.parse()` as Mac code calls it, through the standard overlay's pin
// (FoundationCompat/XMLParsing.swift): a fatal error ends what the delegate
// hears and makes the parse fail, as on a Mac.

import FoundationCompat
import Foundation
import XCTest

private final class Recorder: NSObject, XMLParserDelegate {
    var events: [String] = []
    var stopAt: String?

    func parserDidStartDocument(_ parser: XMLParser) { events.append("start") }
    func parserDidEndDocument(_ parser: XMLParser) { events.append("end") }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        events.append("<\(elementName)" + attributeDict.keys.sorted().map { " \($0)" }.joined())
        if elementName == stopAt { parser.abortParsing() }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        events.append("</\(elementName)")
    }
    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        events.append("prefix \(prefix)")
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { events.append("text \(string)") }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        events.append("pi \(target)")
    }
    func parser(_ parser: XMLParser, foundComment comment: String) { events.append("comment \(comment)") }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { events.append("cdata \(String(decoding: CDATABlock, as: UTF8.self))") }
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) { events.append("error") }
}

final class XMLParserPinsTests: XCTestCase {
    private func parse(_ text: String, namespaces: Bool = false, stopAt: String? = nil) -> (Bool, [String], XMLParser) {
        let parser = XMLParser(data: Data(text.utf8))
        let recorder = Recorder()
        recorder.stopAt = stopAt
        parser.delegate = recorder
        parser.shouldProcessNamespaces = namespaces
        parser.shouldReportNamespacePrefixes = namespaces
        let parsed = parser.parse()
        XCTAssertTrue(parser.delegate === recorder, "the app's delegate is the parser's again")
        return (parsed, recorder.events, parser)
    }

    func testAWellFormedDocumentParsesWithEveryEventPassedOn() {
        let (parsed, events, parser) = parse(
            #"<?pi x?><svg xmlns:x="urn:x" w="1"><!--c--><x:g>t</x:g><![CDATA[d]]></svg>"#, namespaces: true)
        XCTAssertTrue(parsed)
        XCTAssertNil(parser.parserError)
        XCTAssertEqual(events, ["start", "pi pi", "prefix x", "<svg w", "comment c", "<g", "text t", "</g", "cdata d", "</svg", "end"])
    }

    func testADocumentEndingInsideAnElementFailsAndEndsAtTheError() {
        let (parsed, events, parser) = parse("<svg><rect>")
        XCTAssertFalse(parsed)
        XCTAssertNotNil(parser.parserError)
        XCTAssertEqual(events, ["start", "<svg", "<rect", "error"])
    }

    func testNothingAfterAMismatchedEndTagReachesTheDelegate() {
        let (parsed, events, _) = parse("<svg><rect></svg><after/>")
        XCTAssertFalse(parsed)
        XCTAssertEqual(events, ["start", "<svg", "<rect", "error"])
    }

    func testAParserWithoutADelegateStillFails() {
        XCTAssertFalse(XMLParser(data: Data("<svg>".utf8)).parse())
        XCTAssertTrue(XMLParser(data: Data("<svg/>".utf8)).parse())
    }

    func testADelegateThatStopsTheParseMakesItFail() {
        let (parsed, events, _) = parse("<svg><stop/><after/></svg>", stopAt: "stop")
        XCTAssertFalse(parsed)
        XCTAssertFalse(events.contains("<after"), "\(events)")
    }

    func testTheResultMayBeIgnoredAsOnAMac() {
        // Each call below is a warning without the pins' @discardableResult,
        // which fails this target's build.
        XMLParser(data: Data("<a/>".utf8)).parse()
        RunLoop.current.run(mode: .default, before: Date())
    }
}
