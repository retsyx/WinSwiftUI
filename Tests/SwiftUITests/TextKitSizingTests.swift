import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A read-only AppKit text view in SwiftUI takes the size SwiftUI's Text
// takes for the same text, as LAD's conversation needs. The headless
// platform measures Text here with Core Graphics's text engine, which makes
// the bridge's decisions (the bridge platform check compares the two); the
// text view's layout manager lays its lines out with the same engine.

/// A read-only text view as LAD's conversation sets one up, sized by its
/// layout manager.
private struct MessageText: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> NSTextView {
        let storage = NSTextStorage(string: "")
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let view = NSTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        if view.textStorage?.isEqual(to: text) != true { view.textStorage?.setAttributedString(text) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        container.size = NSSize(width: proposal.width ?? CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        // As the platform rounds its measurement: up to 1/256 point.
        func rounded(_ value: CGFloat) -> CGFloat { (value * 256 - 1e-9).rounded(.up) / 256 }
        return CGSize(width: rounded(used.maxX), height: rounded(used.maxY))
    }
}

final class TextKitSizingTests: XCTestCase {
    @MainActor
    private func install() {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.measuresTextWithDirectWrite = true
        Platform.install(platform)
    }

    /// LAD's samples: a message without markdown keeps the size it had as
    /// SwiftUI text.
    @MainActor
    func testPlainTextTakesTheSizeOfSwiftUIText() {
        install()
        let samples = [
            "Design a mounting bracket with two holes.",
            "I moved the hinge pin 1.5 mm outward so the lid clears the base through its full swing, and thickened the lid "
                + "walls to 2 mm.\nThe snap tabs keep their original 0.3 mm interference fit.\n\nPath check: "
                + "/Users/example/Designs/enclosure_v2_final.step was imported unchanged.",
            "Unicode — émoji 🙂 and 中文 mixed with numbers 12.5 mm × 3",
            "One\n\n\nTwo after two blank lines",
            "",
        ]
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.lineBreakStrategy = .standard
        for sample in samples {
            let swiftUI = NSHostingView(rootView: Text(sample).font(.system(size: 12)).lineSpacing(5)
                .frame(width: 440, alignment: .leading))
            let text = NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style])
            let message = NSHostingView(rootView: MessageText(text: text).frame(width: 440, alignment: .leading))
            XCTAssertEqual(message.fittingSize, swiftUI.fittingSize, sample.debugDescription)
        }
    }
}
