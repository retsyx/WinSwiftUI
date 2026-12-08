@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records the actions it is sent, with the sender's state.
private final class StateTarget: NSObject {
    var log: [String] = []
    func clicked(_ sender: Any?) {
        guard let button = sender as? NSButton else { return }
        log.append("\(button.title)=\(button.state.rawValue)")
    }

    static let register: Void = {
        _objcRegisterMethod(StateTarget.self, "clicked:") { o, a in o.clicked(a[0]) }
    }()
}

/// Seam revision 2, B7 to B9: AppKit's controls as the platform's radio
/// buttons, toggle buttons and mixed check boxes; scroll bars per axis; a text
/// view's insets, wrapping, scroll bars, range scrolling and line rectangles;
/// and clipped text.
final class Revision2ControlTests: XCTestCase {
    @MainActor
    private func shown<Element: HeadlessElement>(_ view: NSView, as type: Element.Type = Element.self) -> Element {
        guard let element = view.headless.children.first(where: { $0 is Element }) as? Element else {
            XCTFail("no \(Element.self) in \(view.headless.describe())")
            return view.headless as! Element
        }
        return element
    }

    // MARK: B7, buttons

    func testButtonsThatStayOnAreThePlatformsToggleButtons() {
        onMainActor {
            installHeadlessPlatform()
            _ = StateTarget.register
            let target = StateTarget()
            let window = makeShownWindow()
            let button = NSButton(title: "Grid", target: target, action: "clicked:")
            button.setButtonType(.pushOnPushOff)
            button.frame = rect(0, 0, 100, 32)
            window.contentView?.addSubview(button)
            let control: HeadlessControl = shown(button)
            XCTAssertEqual(control.controlKind, .toggleButton)
            XCTAssertEqual(control.value, 0)
            control.userPresses()
            XCTAssertEqual(button.state, .on)
            XCTAssertEqual(control.value, 1)
            control.userPresses()
            XCTAssertEqual(button.state, .off)
            XCTAssertEqual(target.log, ["Grid=1", "Grid=0"])
            button.state = .on
            XCTAssertEqual(control.value, 1, "a state the application sets is shown")

            for type in [NSButton.ButtonType.onOff, .toggle] {
                let other = NSButton(title: "B", target: nil, action: nil)
                other.setButtonType(type)
                window.contentView?.addSubview(other)
                XCTAssertEqual((shown(other) as HeadlessControl).controlKind, .toggleButton, "\(type)")
            }
            let push = NSButton(title: "Push", target: nil, action: nil)
            window.contentView?.addSubview(push)
            XCTAssertEqual((shown(push) as HeadlessControl).controlKind, .button)
        }
    }

    func testAToggleButtonShowsItsAlternateTitleWhileOn() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let button = NSButton(title: "Show", target: nil, action: nil)
            button.setButtonType(.toggle)
            button.alternateTitle = "Hide"
            window.contentView?.addSubview(button)
            let control: HeadlessControl = shown(button)
            XCTAssertEqual(control.title, "Show")
            control.userPresses()
            XCTAssertEqual(control.title, "Hide")
            control.userPresses()
            XCTAssertEqual(control.title, "Show")
            button.setButtonType(.pushOnPushOff)
            button.state = .on
            XCTAssertEqual((shown(button) as HeadlessControl).title, "Show", "only the toggle type shows its alternate")
        }
    }

    func testACheckBoxShowsAMixedStateOnlyWhenItAllowsOne() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let box = NSButton(checkboxWithTitle: "All", target: nil, action: nil)
            window.contentView?.addSubview(box)
            let control: HeadlessControl = shown(box)
            box.state = .mixed
            XCTAssertEqual(box.state, .on, "without a mixed state, mixed is on")
            XCTAssertEqual(control.value, 1)
            box.allowsMixedState = true
            box.state = .mixed
            XCTAssertEqual(control.value, -1)
            control.userPresses()
            XCTAssertEqual(box.state, .on, "a click on a mixed box turns it on, here and in AppKit")
            XCTAssertEqual(control.value, 1)

            let radio = NSButton(radioButtonWithTitle: "R", target: nil, action: nil)
            radio.allowsMixedState = true
            window.contentView?.addSubview(radio)
            radio.state = .mixed
            XCTAssertEqual((shown(radio) as HeadlessControl).value, 1, "a radio button has no third state to show")
        }
    }

    func testRadioButtonsWithOneSuperviewAndActionAreAGroup() {
        onMainActor {
            installHeadlessPlatform()
            _ = StateTarget.register
            let target = StateTarget()
            let window = makeShownWindow()
            let buttons = ["A", "B", "C"].map { NSButton(radioButtonWithTitle: $0, target: target, action: "clicked:") }
            let other = NSButton(radioButtonWithTitle: "Other", target: target, action: nil)
            for button in buttons + [other] { window.contentView?.addSubview(button) }
            let controls = buttons.map { shown($0) as HeadlessControl }
            let otherControl: HeadlessControl = shown(other)
            XCTAssertTrue(controls.allSatisfy { $0.controlKind == .radioButton })
            otherControl.userPresses()
            controls[0].userPresses()
            controls[2].userPresses()
            XCTAssertEqual(buttons.map(\.state), [.off, .off, .on])
            XCTAssertEqual(controls.map(\.value), [0, 0, 1])
            XCTAssertEqual(other.state, .on, "another action is another group")
            XCTAssertEqual(otherControl.value, 1)
            XCTAssertEqual(target.log, ["A=1", "C=1"])
        }
    }

    // MARK: B7, scroll bars

    func testAScrollViewShowsEachAxissScrollerAsAsked() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let scroll = NSScrollView(frame: rect(0, 0, 200, 100))
            scroll.documentView = NSView(frame: rect(0, 0, 400, 400))
            window.contentView?.addSubview(scroll)
            let element: HeadlessScrollElement = shown(scroll.contentView)
            XCTAssertFalse(element.showsHorizontalIndicator || element.showsVerticalIndicator)
            scroll.hasVerticalScroller = true
            XCTAssertTrue(element.showsVerticalIndicator)
            XCTAssertFalse(element.showsHorizontalIndicator, "the axes are no longer one setting")
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = false
            XCTAssertTrue(element.showsHorizontalIndicator)
            XCTAssertFalse(element.showsVerticalIndicator)
        }
    }

    // MARK: B8, text views

    func testATextViewsInsetsWrappingAndScrollersReachItsEditor() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()

            // LAD's log view: no wrapping, both scroll bars, an inset of 8.
            let scroll = NSScrollView(frame: rect(0, 0, 300, 160))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            let log = NSTextView(frame: rect(0, 0, 300, 160))
            log.textContainerInset = NSSize(width: 8, height: 8)
            log.isHorizontallyResizable = true
            log.textContainer?.widthTracksTextView = false
            log.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                      height: CGFloat.greatestFiniteMagnitude)
            scroll.documentView = log
            window.contentView?.addSubview(scroll)
            let logEditor: HeadlessField = shown(log)
            XCTAssertEqual(logEditor.textInsets, PlatformInsets(top: 8, leading: 13, bottom: 8, trailing: 13),
                           "the inset, and the line fragment padding at each end of a line")
            XCTAssertFalse(logEditor.wrapsLines)
            XCTAssertTrue(logEditor.showsHorizontalScroller && logEditor.showsVerticalScroller)
            scroll.hasHorizontalScroller = false
            XCTAssertFalse(logEditor.showsHorizontalScroller)

            // LAD's prompt: wraps, a vertical scroll bar, no padding.
            let promptScroll = NSScrollView(frame: rect(0, 200, 300, 60))
            promptScroll.hasVerticalScroller = true
            let prompt = NSTextView(frame: .zero)
            prompt.textContainerInset = NSSize(width: 5, height: 0)
            prompt.textContainer?.lineFragmentPadding = 0
            prompt.textContainer?.widthTracksTextView = true
            promptScroll.documentView = prompt
            window.contentView?.addSubview(promptScroll)
            let promptEditor: HeadlessField = shown(prompt)
            XCTAssertEqual(promptEditor.textInsets, PlatformInsets(top: 0, leading: 5, bottom: 0, trailing: 5))
            XCTAssertTrue(promptEditor.wrapsLines)
            XCTAssertFalse(promptEditor.showsHorizontalScroller)
            XCTAssertTrue(promptEditor.showsVerticalScroller)
            prompt.textContainer?.lineFragmentPadding = 2
            XCTAssertEqual(promptEditor.textInsets?.leading, 7, "a change to the container reaches the editor")

            // A text view in no scroll view has no scroll bars.
            let plain = NSTextView(frame: rect(0, 0, 100, 50))
            window.contentView?.addSubview(plain)
            let plainEditor: HeadlessField = shown(plain)
            XCTAssertFalse(plainEditor.showsHorizontalScroller || plainEditor.showsVerticalScroller)
            XCTAssertEqual(plainEditor.textInsets, PlatformInsets(top: 0, leading: 5, bottom: 0, trailing: 5),
                           "AppKit's default: no inset, 5 points of padding")
        }
    }

    func testARangeIsScrolledToVisibleByTheEditor() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let text = NSTextView(frame: rect(0, 0, 100, 50))
            text.string = "one\ntwo\nthree"
            text.scrollRangeToVisible(NSRange(location: 8, length: 5))
            window.contentView?.addSubview(text)
            let editor: HeadlessField = shown(text)
            XCTAssertEqual(editor.rangesScrolledToVisible, [], "out of a window there is nothing to scroll")
            text.scrollRangeToVisible(NSRange(location: 8, length: 5))
            XCTAssertEqual(editor.rangesScrolledToVisible, [NSRange(location: 8, length: 5)])
            XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 0), "the selection is left alone")
        }
    }

    func testAShownTextViewsLinesAreItsEditors() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            // 70 wide less 5 points of padding at each end: 10 characters of
            // 6 points to a line, each line 12 high.
            let text = NSTextView(frame: rect(0, 0, 70, 50))
            text.font = .systemFont(ofSize: 10)
            text.string = "abcdefghijklmno"
            window.contentView?.addSubview(text)
            let layout = text.layoutManager!
            XCTAssertEqual(layout.lineFragmentUsedRect(forGlyphAt: 3, effectiveRange: nil), rect(5, 0, 60, 12))
            XCTAssertEqual(layout.lineFragmentUsedRect(forGlyphAt: 12, effectiveRange: nil), rect(5, 12, 30, 12))
            var range = NSRange(location: 0, length: 0)
            _ = layout.lineFragmentUsedRect(forGlyphAt: 12, effectiveRange: &range)
            XCTAssertEqual(range, NSRange(location: 12, length: 1))
        }
    }

    func testAStandaloneLayoutManagersLinesAreCoreGraphicsLaidOutText() {
        onMainActor {
            installHeadlessPlatform()
            // LAD's conversation search: no padding, line spacing 4.
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            let font = NSFont.systemFont(ofSize: 10)
            let storage = NSTextStorage(string: "abcdefghij\nxyz", attributes: [.font: font, .paragraphStyle: paragraph])
            let container = NSTextContainer(size: CGSize(width: 36, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let layout = NSLayoutManager()
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            // Each paragraph's lines as Core Graphics's text engine breaks
            // them at 36 points, the line spacing after every line but the last.
            let black = CGColor(gray: 0, alpha: 1)
            let first = CGContext.layoutParagraph([CGTextRun("abcdefghij\n", font: font.cgTextFont, color: black)],
                                                  options: CGTextParagraphOptions(lineEnd: 36)).lines
            let second = CGContext.layoutParagraph([CGTextRun("xyz", font: font.cgTextFont, color: black)],
                                                   options: CGTextParagraphOptions(lineEnd: 36)).lines
            XCTAssertGreaterThan(first.count, 1, "the first paragraph wraps")
            let height = first[0].height
            for (index, line) in first.enumerated() {
                XCTAssertEqual(layout.lineFragmentUsedRect(forGlyphAt: line.range.lowerBound, effectiveRange: nil),
                               rect(0, CGFloat(index) * (height + 4), line.width, height + 4))
            }
            let last = CGFloat(first.count) * (height + 4)
            XCTAssertEqual(layout.lineFragmentUsedRect(forGlyphAt: 12, effectiveRange: nil), rect(0, last, second[0].width, height))
            XCTAssertEqual(layout.usedRect(for: container).height, last + height)
        }
    }

    // MARK: B9

    func testClippedTextIsClippedWithoutAnEllipsis() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let label = NSTextField(labelWithString: "A label too long for its frame")
            label.frame = rect(0, 0, 40, 20)
            window.contentView?.addSubview(label)
            let element: HeadlessTextElement = shown(label)
            XCTAssertEqual(element.options.truncation, .clip, "a label clips by default")
            label.lineBreakMode = .byTruncatingTail
            XCTAssertEqual(element.options.truncation, .tail)

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byClipping
            let layout = _NSTextLayout(NSAttributedString(string: "drawn", attributes: [.paragraphStyle: paragraph]))
            XCTAssertEqual(layout.options.truncation, .clip)
            XCTAssertEqual(layout.options.lineLimit, 1)
        }
    }
}
