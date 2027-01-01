@testable import WSUAppKit
import WSUPlatform
import XCTest

// AppKit's `buttonWithTitle:target:action:`, `labelWithString:` and the like
// make an object and send it setters, so a subclass that overrides a property
// has its override called. In Swift a convenience initialiser that assigns a
// stored property of its own class does not call it.

private final class WatchedButton: NSButton {
    var log: [String] = []
    override var title: String { didSet { log.append("title \(title)") } }
    override var image: NSImage? { didSet { log.append("image") } }
    override var imagePosition: NSControl.ImagePosition { didSet { log.append("position \(imagePosition)") } }
}

private final class WatchedField: NSTextField {
    var log: [String] = []
    override var isEditable: Bool { didSet { log.append("editable \(isEditable)") } }
    override var isSelectable: Bool { didSet { log.append("selectable \(isSelectable)") } }
    override var isBezeled: Bool { didSet { log.append("bezeled \(isBezeled)") } }
    override var isBordered: Bool { didSet { log.append("bordered \(isBordered)") } }
    override var drawsBackground: Bool { didSet { log.append("background \(drawsBackground)") } }
}

private final class WatchedImageView: NSImageView {
    var log: [String] = []
    override var image: NSImage? { didSet { log.append("image") } }
}

private final class WatchedColorWell: NSColorWell {
    var log: [String] = []
    override var colorWellStyle: Style { didSet { log.append("style \(colorWellStyle)") } }
}

private final class WatchedSegments: NSSegmentedControl {
    var log: [String] = []
    override var segmentCount: Int {
        get { super.segmentCount }
        set { log.append("count \(newValue)"); super.segmentCount = newValue }
    }
    override var trackingMode: SwitchTracking { didSet { log.append("mode \(trackingMode)") } }
    override func setLabel(_ label: String, forSegment segment: Int) {
        log.append("\(segment) \(label)")
        super.setLabel(label, forSegment: segment)
    }
}

private final class WatchedPopUpButton: NSPopUpButton {
    var log: [String] = []
    override var usesItemFromMenu: Bool { didSet { log.append("item \(usesItemFromMenu)") } }
    override var title: String {
        get { super.title }
        set { log.append("title \(newValue)"); super.title = newValue }
    }
    override var menu: NSMenu? {
        get { super.menu }
        set { log.append("menu"); super.menu = newValue }
    }
}

final class ControlInitialiserTests: XCTestCase {
    func testAControlsInitialisersCallASubclassesOverrides() {
        onMainActor {
            installHeadlessPlatform()
            let image = NSImage(size: NSSize(width: 16, height: 16))

            XCTAssertEqual(WatchedButton(title: "A", target: nil, action: nil).log, ["title A"])
            XCTAssertEqual(WatchedButton(image: image, target: nil, action: nil).log, ["image", "position imageOnly"])
            XCTAssertEqual(WatchedButton(title: "A", image: image, target: nil, action: nil).log,
                           ["title A", "image", "position imageLeading"])
            XCTAssertEqual(WatchedButton(checkboxWithTitle: "A", target: nil, action: nil).log, ["title A"])

            XCTAssertEqual(WatchedImageView(image: image).log, ["image"])
            XCTAssertEqual(WatchedColorWell(style: .minimal).log, ["style minimal"])
            XCTAssertEqual(WatchedSegments(labels: ["A", "B"], trackingMode: .selectAny, target: nil, action: nil).log,
                           ["count 2", "0 A", "1 B", "mode selectAny"])
            XCTAssertEqual(WatchedPopUpButton(title: "A", pullDownMenu: NSMenu(title: "")).log, ["item false", "title A", "menu"])
        }
    }

    func testALabelsInitialisersCallASubclassesOverrides() {
        onMainActor {
            installHeadlessPlatform()
            let label = ["editable false", "selectable false", "bezeled false", "bordered false", "background false"]
            XCTAssertEqual(WatchedField(labelWithString: "A").log, label)
            XCTAssertEqual(WatchedField(labelWithAttributedString: NSAttributedString(string: "A")).log, label)
            XCTAssertEqual(WatchedField(wrappingLabelWithString: "A").log, label + ["selectable true"])
            XCTAssertEqual(WatchedField(string: "A").log, [])

            let wrapping = NSTextField(wrappingLabelWithString: "A")
            XCTAssertEqual(wrapping.stringValue, "A")
            XCTAssertEqual(wrapping.lineBreakMode, .byWordWrapping)
            XCTAssertTrue(wrapping.isSelectable)
            XCTAssertFalse(wrapping.isEditable)
        }
    }
}
