// Markdown and list formatting written as a Mac app writes them (LAD's
// ConversationMarkdown and ProjectRequestStopConfirmation): Apple's names,
// the attributes read by dynamic member lookup, nothing qualified.
import FoundationCompat

import Foundation
import XCTest

final class MarkdownAppShapedTests: XCTestCase {
    func testMarkdownReadsAsOnAMac() throws {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible,
            languageCode: nil, appliesSourcePositionAttributes: true)
        let parsed = try AttributedString(markdown: "- Use **two** [holes](https://example.com).", options: options)
        var kinds: [PresentationIntent.Kind] = []
        var styles: [InlinePresentationIntent] = []
        var links: [URL] = []
        var lines: [Int] = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            kinds = components.reversed().map(\.kind)
            styles.append(run.inlinePresentationIntent ?? [])
            if let link = run.link { links.append(link) }
            if let position = run.markdownSourcePosition { lines.append(position.startLine) }
        }
        XCTAssertEqual(kinds, [.unorderedList, .listItem(ordinal: 1), .paragraph])
        XCTAssertEqual(styles, [[], .stronglyEmphasized, [], [], []])
        XCTAssertEqual(links.map(\.absoluteString), ["https://example.com"])
        XCTAssertEqual(lines, [1, 1, 1, 1, 1])
        let columns: [PresentationIntent.TableColumn] = [.init(alignment: .right)]
        XCTAssertEqual(columns.first?.alignment, .right)
    }

    func testListsJoinAsOnAMac() {
        let quoted = ["“Bracket”", "“Lid”"]
        let text = "Agents are still working on \(ListFormatter.localizedString(byJoining: quoted))."
        XCTAssertTrue(text.contains("“Bracket”") && text.contains("“Lid”"), text)
    }
}
