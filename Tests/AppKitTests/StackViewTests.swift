@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A view with a fixed intrinsic size.
private final class SizedView: NSView {
    var size: NSSize
    init(_ width: CGFloat, _ height: CGFloat) {
        size = NSSize(width: width, height: height)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { size }
}

final class StackViewTests: XCTestCase {
    func testCheckBoxesInAColumn() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            // As LAD's STEP export options are built.
            let printing = NSButton(checkboxWithTitle: "For 3D printing", target: nil, action: nil)
            let individual = NSButton(checkboxWithTitle: "Export individual parts", target: nil, action: nil)
            let stack = NSStackView(views: [printing, individual])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            // Check boxes measure 20 + 8 + characters × 0.6 × 14, by 32.
            let printingWidth = 28 + 15 * 8.4, individualWidth = 28 + 23 * 8.4
            XCTAssertEqual(stack.intrinsicContentSize.width, individualWidth, accuracy: 1e-9)
            XCTAssertEqual(stack.intrinsicContentSize.height, 70)

            stack.frame = rect(0, 0, 280, 70)
            window.contentView?.addSubview(stack)
            platform.runPostedWork()
            // A column runs from the top of the unflipped stack.
            XCTAssertEqual(printing.frame.origin, NSPoint(x: 0, y: 38))
            XCTAssertEqual(printing.frame.size.width, printingWidth, accuracy: 1e-9)
            XCTAssertEqual(individual.frame.origin, NSPoint(x: 0, y: 0))

            // Hidden views are detached; centred alignment; edge insets.
            printing.isHidden = true
            stack.alignment = .centerX
            stack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)
            platform.runPostedWork()
            XCTAssertEqual(individual.frame.minY, 70 - 4 - 32)
            XCTAssertEqual(individual.frame.midX, 140, accuracy: 1e-9)
        }
    }

    func testDistributionsAlongARow() {
        onMainActor {
            installHeadlessPlatform()
            let a = SizedView(50, 20), b = SizedView(100, 40), c = SizedView(30, 10)
            let stack = NSStackView(views: [a, b, c])
            stack.frame = rect(0, 0, 300, 60)
            stack.spacing = 10
            XCTAssertEqual(stack.intrinsicContentSize, NSSize(width: 200, height: 40))

            // By gravity areas, the default: packed from the leading edge,
            // centred across.
            stack.layout()
            XCTAssertEqual(a.frame, rect(0, 20, 50, 20))
            XCTAssertEqual(b.frame, rect(60, 10, 100, 40))
            XCTAssertEqual(c.frame, rect(170, 25, 30, 10))

            // Fill: the view that hugs least takes the room.
            stack.distribution = .fill
            stack.alignment = .top
            b.setContentHuggingPriority(.init(rawValue: 200), for: .horizontal)
            stack.layout()
            XCTAssertEqual(b.frame, rect(60, 20, 200, 40))
            XCTAssertEqual(c.frame, rect(270, 50, 30, 10))

            stack.distribution = .fillEqually
            stack.layout()
            XCTAssertEqual(a.frame.width, (300 - 20) / 3, accuracy: 1e-9)
            XCTAssertEqual(c.frame.maxX, 300, accuracy: 1e-9)

            stack.distribution = .fillProportionally
            stack.layout()
            XCTAssertEqual(b.frame.width, 100 * 280 / 180, accuracy: 1e-9)

            stack.distribution = .equalSpacing
            stack.layout()
            XCTAssertEqual(b.frame.minX, 50 + 60)
            XCTAssertEqual(c.frame.maxX, 300)

            // Custom spacing after a view, and gravity areas.
            stack.distribution = .gravityAreas
            stack.setCustomSpacing(0, after: a)
            stack.layout()
            XCTAssertEqual(b.frame.minX, 50)
            stack.removeArrangedSubview(c)
            stack.addView(c, in: .trailing)
            stack.layout()
            XCTAssertEqual(c.frame.maxX, 300)
            XCTAssertTrue(c.superview === stack)
        }
    }

    func testAnImageViewPlacesItsImage() {
        onMainActor {
            installHeadlessPlatform()
            let view = NSImageView(frame: rect(0, 0, 100, 100))
            let size = NSSize(width: 40, height: 20)
            // Scaled down only: it fits, so it keeps its size, centred.
            XCTAssertEqual(view._imageRect(for: size), rect(30, 40, 40, 20))
            view.imageScaling = .scaleProportionallyUpOrDown
            XCTAssertEqual(view._imageRect(for: size), rect(0, 25, 100, 50))
            view.imageAlignment = .alignTopLeft
            XCTAssertEqual(view._imageRect(for: size), rect(0, 50, 100, 50), "the top of an unflipped view is its maximum y")
            view.imageScaling = .scaleAxesIndependently
            XCTAssertEqual(view._imageRect(for: size), rect(0, 0, 100, 100))
            view.imageScaling = .scaleNone
            view.imageAlignment = .alignBottomRight
            XCTAssertEqual(view._imageRect(for: size), rect(60, 0, 40, 20))
        }
    }
}
