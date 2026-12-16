@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A view with an intrinsic content size, which counts how often it is
/// asked for it.
final class ALSizedView: NSView {
    var intrinsic = NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    var intrinsicReads = 0
    var flipped = false

    convenience init(intrinsic: NSSize) {
        self.init(frame: .zero)
        self.intrinsic = intrinsic
    }

    override var isFlipped: Bool { flipped }

    override var intrinsicContentSize: NSSize {
        intrinsicReads += 1
        return intrinsic
    }
}

/// Records what Auto Layout calls, in order, across views.
final class ALRecorder {
    var events: [String] = []
}

final class ALRecordingView: NSView {
    let name: String
    let recorder: ALRecorder
    var onUpdateConstraints: (() -> Void)?

    init(_ name: String, _ recorder: ALRecorder, frame: NSRect = .zero) {
        self.name = name
        self.recorder = recorder
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateConstraints() {
        recorder.events.append("updateConstraints \(name)")
        onUpdateConstraints?()
        super.updateConstraints()
    }

    override func layout() {
        recorder.events.append("layout \(name)")
        super.layout()
    }
}

/// Shaped like SwiftUI's hosting view: it sizes itself and overrides the
/// layout members, calling `super` where AppKit asks for it.
final class ALSelfSizingView: NSView {
    var layouts = 0
    override func layout() {
        layouts += 1
        super.layout()
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 60, height: 30) }
    override var fittingSize: NSSize { NSSize(width: 60, height: 30) }
}

/// Places its subviews itself and never asks Auto Layout, as SwiftUI's
/// hosting view does.
final class ALManualLayoutView: NSView {
    var layouts = 0
    override func layout() {
        layouts += 1
        needsLayout = false
    }
}

final class ALRecordingController: NSViewController {
    var events: [String] = []
    override func loadView() { view = NSView(frame: rect(0, 0, 100, 100)) }
    override func updateViewConstraints() { events.append("updateViewConstraints") }
    override func viewWillLayout() { events.append("viewWillLayout") }
    override func viewDidLayout() { events.append("viewDidLayout") }
}

/// A subview that takes part in Auto Layout.
@MainActor
private func placed<View: NSView>(_ view: View, in superview: NSView) -> View {
    view.translatesAutoresizingMaskIntoConstraints = false
    superview.addSubview(view)
    return view
}

final class AutoLayoutTests: XCTestCase {
    // MARK: Constraints to the superview

    /// The shape of LAD's `STEPExportOptionsView`: a view pinned inside an
    /// unflipped container with four anchors, one an inequality.
    func testAViewPinnedInsideItsSuperview() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 280, 58))
            let stack = ALSizedView(intrinsic: NSSize(width: 120, height: 42))
            stack.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            let constraints = [
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -8),
                stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
                stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            ]
            NSLayoutConstraint.activate(constraints)
            XCTAssertTrue(constraints.allSatisfy(\.isActive))
            XCTAssertEqual(container.constraints.map(ObjectIdentifier.init), constraints.map(ObjectIdentifier.init),
                           "held by the nearest common ancestor")
            XCTAssertEqual(stack.frame, .zero, "activating sets no frame")
            XCTAssertTrue(container.needsLayout)

            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(stack.frame, rect(8, 8, 120, 42))
            XCTAssertFalse(container.needsLayout)

            // Wider than the room: the required inequality wins over
            // compression resistance.
            stack.intrinsic = NSSize(width: 300, height: 42)
            stack.invalidateIntrinsicContentSize()
            XCTAssertTrue(stack.needsUpdateConstraints)
            XCTAssertTrue(container.needsLayout)
            XCTAssertEqual(stack.frame, rect(8, 8, 120, 42), "nothing moves before layout")
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(stack.frame, rect(8, 8, 264, 42))
            XCTAssertFalse(stack.needsUpdateConstraints)

            // The smallest container that holds it.
            XCTAssertEqual(container.fittingSize, NSSize(width: 316, height: 58))
        }
    }

    /// Auto Layout measures `top` downwards in flipped and unflipped views alike.
    func testVerticalAttributesAreMeasuredFromTheTop() {
        onMainActor {
            for flipped in [false, true] {
                let container = TestView(frame: rect(0, 0, 200, 100))
                container.flipped = flipped
                let top = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 30)), in: container)
                let bottom = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 30)), in: container)
                let center = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 30)), in: container)
                NSLayoutConstraint.activate([
                    top.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                    top.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
                    bottom.leadingAnchor.constraint(equalTo: top.trailingAnchor, constant: 5),
                    bottom.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
                    center.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                    center.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                ])
                container.layoutSubtreeIfNeeded()
                XCTAssertEqual(top.frame, flipped ? rect(10, 8, 50, 30) : rect(10, 62, 50, 30))
                XCTAssertEqual(bottom.frame, flipped ? rect(65, 66, 50, 30) : rect(65, 4, 50, 30))
                XCTAssertEqual(center.frame, rect(75, 35, 50, 30))
            }
        }
    }

    func testRightToLeftLeadingAndTrailing() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 200, 50))
            container.userInterfaceLayoutDirection = .rightToLeft
            let first = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 20)), in: container)
            let second = placed(ALSizedView(intrinsic: NSSize(width: 30, height: 20)), in: container)
            first.userInterfaceLayoutDirection = .rightToLeft
            second.userInterfaceLayoutDirection = .rightToLeft
            NSLayoutConstraint.activate([
                first.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                second.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: 8),
                first.topAnchor.constraint(equalTo: container.topAnchor),
                second.topAnchor.constraint(equalTo: container.topAnchor),
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(first.frame, rect(140, 30, 50, 20))
            XCTAssertEqual(second.frame, rect(102, 30, 30, 20))
        }
    }

    // MARK: Changes after activation

    func testConstantsAndPrioritiesChangedAfterActivation() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let child = placed(ALSizedView(), in: container)
            let leading = child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10)
            let strong = child.widthAnchor.constraint(equalToConstant: 100)
            strong.priority = .defaultHigh
            let weak = child.widthAnchor.constraint(equalToConstant: 200)
            weak.priority = .windowSizeStayPut
            let height = child.heightAnchor.constraint(equalToConstant: 20)
            NSLayoutConstraint.activate([leading, child.topAnchor.constraint(equalTo: container.topAnchor), strong, weak, height])
            XCTAssertTrue(strong.firstItem === child)
            XCTAssertTrue(child.constraints.contains { $0 === strong }, "a constraint on one view is held by that view")
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(10, 80, 100, 20))

            leading.constant = 30
            XCTAssertEqual(child.frame.minX, 10, "a new constant waits for layout")
            XCTAssertTrue(container.needsLayout)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(30, 80, 100, 20))

            strong.priority = .defaultLow
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(30, 80, 200, 20))

            height.constant = 50
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(30, 50, 200, 50))
        }
    }

    func testActivatingAndDeactivating() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let child = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: container)
            let leading = child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10)
            let top = child.topAnchor.constraint(equalTo: container.topAnchor, constant: 10)
            XCTAssertFalse(leading.isActive)
            leading.isActive = true
            top.isActive = true
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(10, 70, 40, 20))

            NSLayoutConstraint.deactivate([leading, top])
            XCTAssertFalse(leading.isActive)
            XCTAssertTrue(container.constraints.isEmpty)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(10, 70, 40, 20), "a view no constraint names keeps its frame")

            // The older way: a view adds the constraint itself.
            container.addConstraint(leading)
            XCTAssertTrue(leading.isActive)
            container.addConstraint(top)
            top.constant = 30
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(10, 50, 40, 20))
            container.removeConstraints([leading, top])
            XCTAssertFalse(top.isActive)

            // A multiplier.
            let half = NSLayoutConstraint(item: child, attribute: .width, relatedBy: .equal, toItem: container,
                                          attribute: .width, multiplier: 0.5, constant: 0)
            NSLayoutConstraint.activate([half, leading, top])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(10, 50, 150, 20))
        }
    }

    // MARK: Intrinsic content size

    func testHuggingAndCompressionResistance() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 200, 40))
            let first = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 20)), in: container)
            let second = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 20)), in: container)
            NSLayoutConstraint.activate([
                first.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                second.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: 10),
                second.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                first.topAnchor.constraint(equalTo: container.topAnchor),
                second.topAnchor.constraint(equalTo: container.topAnchor),
            ])
            first.setContentHuggingPriority(NSLayoutConstraint.Priority(251), for: .horizontal)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(first.frame, rect(0, 20, 50, 20), "the view that hugs harder keeps its size")
            XCTAssertEqual(second.frame, rect(60, 20, 140, 20))

            second.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(749), for: .horizontal)
            container.setFrameSize(NSSize(width: 80, height: 40))
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(first.frame, rect(0, 20, 50, 20), "the view that resists harder keeps its size")
            XCTAssertEqual(second.frame, rect(60, 20, 20, 20))
        }
    }

    func testFittingSize() {
        onMainActor {
            XCTAssertEqual(NSView().fittingSize, .zero)
            XCTAssertEqual(ALSizedView(intrinsic: NSSize(width: 70, height: 18)).fittingSize, NSSize(width: 70, height: 18))
            XCTAssertEqual(ALSizedView(intrinsic: NSSize(width: NSView.noIntrinsicMetric, height: 18)).fittingSize,
                           NSSize(width: 0, height: 18))

            // A column of two views with margins, one of them wider than it
            // needs to be by a constraint.
            let column = NSView(frame: rect(0, 0, 500, 500))
            let label = placed(ALSizedView(intrinsic: NSSize(width: 80, height: 16)), in: column)
            let field = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 22)), in: column)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: 12),
                label.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor, constant: -12),
                label.topAnchor.constraint(equalTo: column.topAnchor, constant: 10),
                field.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                field.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
                field.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor, constant: -12),
                field.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
                field.bottomAnchor.constraint(equalTo: column.bottomAnchor, constant: -10),
            ])
            XCTAssertEqual(column.fittingSize, NSSize(width: 144, height: 64))
            XCTAssertEqual(column.frame, rect(0, 0, 500, 500), "fitting changes nothing")
            XCTAssertEqual(label.frame, .zero)
        }
    }

    /// Views that size themselves are asked through `intrinsicContentSize`
    /// only when they take part in Auto Layout.
    func testOnlyViewsThatTakePartAreAskedForTheirSize() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let translating = ALSizedView(intrinsic: NSSize(width: 10, height: 10))
            translating.frame = rect(0, 0, 100, 100)
            container.addSubview(translating)
            let selfSizing = placed(ALSelfSizingView(), in: container)
            NSLayoutConstraint.activate([
                selfSizing.leadingAnchor.constraint(equalTo: translating.trailingAnchor, constant: 4),
                selfSizing.topAnchor.constraint(equalTo: container.topAnchor),
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(selfSizing.frame, rect(104, 70, 60, 30))
            XCTAssertEqual(translating.frame, rect(0, 0, 100, 100))
            XCTAssertEqual(translating.intrinsicReads, 0)
            XCTAssertEqual(selfSizing.layouts, 1)
        }
    }

    // MARK: Views that translate their autoresizing masks

    func testAViewThatTranslatesItsMaskIsAGivenFrame() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 200, 100))
            let fixed = NSView(frame: rect(10, 10, 50, 20))
            container.addSubview(fixed)
            let follower = placed(ALSizedView(intrinsic: NSSize(width: 30, height: 20)), in: container)
            NSLayoutConstraint.activate([
                follower.leadingAnchor.constraint(equalTo: fixed.trailingAnchor, constant: 5),
                follower.topAnchor.constraint(equalTo: fixed.topAnchor),
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(follower.frame, rect(65, 10, 30, 20))
            XCTAssertEqual(fixed.frame, rect(10, 10, 50, 20), "the engine never sets its frame")

            // Moving it moves what is constrained to it at the next layout.
            fixed.setFrameOrigin(NSPoint(x: 40, y: 50))
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(follower.frame, rect(95, 50, 30, 20))

            // A constraint that would move it is left out, as one that names
            // no view Auto Layout places.
            let other = NSView(frame: rect(0, 0, 10, 10))
            container.addSubview(other)
            other.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 70).isActive = true
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(other.frame, rect(0, 0, 10, 10))
        }
    }

    /// A view with an autoresizing mask inside a view Auto Layout places
    /// follows it, and constraints to it hold after autoresizing.
    func testAutoresizingInsideAPlacedView() {
        onMainActor {
            let root = NSView(frame: rect(0, 0, 200, 100))
            let box = NSView(frame: rect(10, 10, 180, 80))
            box.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(box)
            let strip = NSView(frame: rect(0, 60, 180, 20))
            strip.autoresizingMask = [.width, .minYMargin]
            box.addSubview(strip)
            let badge = placed(ALSizedView(intrinsic: NSSize(width: 30, height: 10)), in: strip)
            NSLayoutConstraint.activate([
                box.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                box.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
                box.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
                box.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
                badge.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -5),
                badge.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            ])
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(box.frame, rect(10, 10, 180, 80))
            XCTAssertEqual(badge.frame, rect(145, 5, 30, 10))

            root.setFrameSize(NSSize(width: 300, height: 140))
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(box.frame, rect(10, 10, 280, 120))
            XCTAssertEqual(strip.frame, rect(0, 100, 280, 20), "autoresizing keeps the strip at the top")
            XCTAssertEqual(badge.frame, rect(245, 5, 30, 10))
        }
    }

    /// A constraint between views in different superviews holds in their
    /// common ancestor's coordinates, through flipped and unflipped views.
    func testConstraintsAcrossTheTree() {
        onMainActor {
            let root = NSView(frame: rect(0, 0, 300, 200))
            let left = NSView(frame: rect(20, 30, 100, 100))
            let right = TestView(frame: rect(150, 10, 100, 150))
            right.flipped = true
            root.addSubview(left)
            root.addSubview(right)
            let a = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: left)
            let b = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: right)
            let crossing = [
                b.leadingAnchor.constraint(equalTo: a.leadingAnchor),
                b.topAnchor.constraint(equalTo: a.bottomAnchor, constant: 5),
            ]
            NSLayoutConstraint.activate([
                a.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 10),
                a.topAnchor.constraint(equalTo: left.topAnchor, constant: 10),
            ] + crossing)
            XCTAssertTrue(crossing.allSatisfy { constraint in root.constraints.contains { $0 === constraint } })
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(a.frame, rect(10, 70, 40, 20))
            XCTAssertEqual(b.frame, rect(-120, 65, 40, 20))
            // In the root's coordinates: the same left edge, and b's top
            // 5 points below a's bottom.
            XCTAssertEqual(a.convert(NSPoint(x: 0, y: 0), to: root), NSPoint(x: 30, y: 100))
            XCTAssertEqual(b.convert(NSPoint(x: 0, y: 20), to: root), NSPoint(x: 30, y: 95))
        }
    }

    // MARK: Layout guides

    func testLayoutGuides() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let guide = NSLayoutGuide()
            container.addLayoutGuide(guide)
            XCTAssertTrue(guide.owningView === container)
            XCTAssertTrue(container.layoutGuides.first === guide)
            let child = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: container)
            let constraints = [
                guide.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                guide.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
                guide.topAnchor.constraint(equalTo: container.topAnchor),
                guide.heightAnchor.constraint(equalToConstant: 30),
                child.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
                child.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            ]
            NSLayoutConstraint.activate(constraints)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(guide.frame, rect(20, 70, 260, 30))
            XCTAssertEqual(child.frame, rect(130, 75, 40, 20))

            container.removeLayoutGuide(guide)
            XCTAssertNil(guide.owningView)
            XCTAssertTrue(container.layoutGuides.isEmpty)
            container.layoutSubtreeIfNeeded()
            XCTAssertFalse(constraints[0].isActive, "constraints to a removed guide go with it")
        }
    }

    // MARK: Removing views

    func testRemovingAViewRemovesItsConstraints() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let child = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: container)
            let sibling = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: container)
            let leading = child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10)
            let after = sibling.leadingAnchor.constraint(equalTo: child.trailingAnchor, constant: 10)
            let width = child.widthAnchor.constraint(equalToConstant: 50)
            NSLayoutConstraint.activate([leading, after, width])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(sibling.frame.minX, 70)

            child.removeFromSuperview()
            container.layoutSubtreeIfNeeded()
            XCTAssertFalse(leading.isActive)
            XCTAssertFalse(after.isActive)
            XCTAssertTrue(container.constraints.isEmpty)
            XCTAssertTrue(width.isActive, "a constraint held inside the removed view stays with it")
        }
    }

    /// What `removeFromSuperview()` would call to deactivate at once.
    func testDeactivatingTheConstraintsOfAViewThatLeaves() {
        onMainActor {
            let root = NSView(frame: rect(0, 0, 300, 100))
            let box = placed(NSView(), in: root)
            let inner = placed(ALSizedView(intrinsic: NSSize(width: 10, height: 10)), in: box)
            let other = placed(ALSizedView(intrinsic: NSSize(width: 10, height: 10)), in: root)
            let toInner = other.leadingAnchor.constraint(equalTo: inner.trailingAnchor)
            let toBox = box.leadingAnchor.constraint(equalTo: root.leadingAnchor)
            let unrelated = other.topAnchor.constraint(equalTo: root.topAnchor)
            let insideBox = inner.leadingAnchor.constraint(equalTo: box.leadingAnchor)
            NSLayoutConstraint.activate([toInner, toBox, unrelated, insideBox])
            box._deactivateConstraintsLeaving(root)
            XCTAssertFalse(toInner.isActive)
            XCTAssertFalse(toBox.isActive)
            XCTAssertTrue(unrelated.isActive)
            XCTAssertTrue(insideBox.isActive)
        }
    }

    // MARK: Conflicts and ambiguity

    func testARequiredConflictBreaksOneConstraintWithADiagnostic() {
        onMainActor {
            var lines: [String] = []
            let saved = _NSLayoutEngine.diagnose
            _NSLayoutEngine.diagnose = { lines.append($0) }
            defer { _NSLayoutEngine.diagnose = saved }

            let container = NSView(frame: rect(0, 0, 300, 100))
            let child = placed(ALSizedView(), in: container)
            let first = child.widthAnchor.constraint(equalToConstant: 100)
            let second = child.widthAnchor.constraint(equalToConstant: 150)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                child.topAnchor.constraint(equalTo: container.topAnchor),
                child.heightAnchor.constraint(equalToConstant: 10),
                first, second,
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(0, 90, 100, 10))
            XCTAssertEqual(lines.count, 1)
            XCTAssertTrue(lines.first?.hasPrefix("WinSwiftUI: Unable to simultaneously satisfy constraints. Breaking ALSizedView.width == 150") ?? false,
                          lines.first ?? "")
            XCTAssertTrue(lines.first?.contains("It conflicts with: ALSizedView.width == 100") ?? false, lines.first ?? "")
            XCTAssertTrue(second.isActive, "a broken constraint stays active")

            // It is reported once.
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(lines.count, 1)

            // When what was in its way goes, it holds.
            first.isActive = false
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(0, 90, 150, 10))
            XCTAssertEqual(lines.count, 1)
        }
    }

    /// An inequality conflict, as LAD's inset would meet in a container too
    /// small for its content's required size.
    func testAnInequalityConflictIsBrokenToo() {
        onMainActor {
            var lines: [String] = []
            let saved = _NSLayoutEngine.diagnose
            _NSLayoutEngine.diagnose = { lines.append($0) }
            defer { _NSLayoutEngine.diagnose = saved }

            let container = NSView(frame: rect(0, 0, 100, 50))
            let child = placed(ALSizedView(), in: container)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                child.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
                child.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -10),
                child.topAnchor.constraint(equalTo: container.topAnchor),
                child.heightAnchor.constraint(equalToConstant: 10),
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(lines.count, 1)
            XCTAssertTrue(lines.first?.contains("Breaking ALSizedView.trailing <= NSView.trailing - 10.0") ?? false,
                          lines.first ?? "")
            XCTAssertEqual(child.frame, rect(10, 40, 120, 10), "the broken constraint gives way as little as it can")
        }
    }

    func testAnAmbiguousPositionIsTheOrigin() {
        onMainActor {
            let container = NSView(frame: rect(0, 0, 300, 100))
            let child = placed(ALSizedView(), in: container)
            NSLayoutConstraint.activate([
                child.widthAnchor.constraint(equalToConstant: 30),
                child.heightAnchor.constraint(equalToConstant: 10),
            ])
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(child.frame, rect(0, 0, 30, 10))
        }
    }

    // MARK: The passes

    /// Constraints are updated subviews first, layout runs superviews first,
    /// and neither runs when a constraint changes.
    func testOrderOfUpdateConstraintsAndLayout() {
        onMainActor {
            let recorder = ALRecorder()
            let parent = ALRecordingView("parent", recorder, frame: rect(0, 0, 100, 100))
            let child = ALRecordingView("child", recorder)
            child.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(child)
            var installed = false
            child.onUpdateConstraints = {
                guard !installed else { return }
                installed = true
                NSLayoutConstraint.activate([
                    child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: 5),
                    child.topAnchor.constraint(equalTo: parent.topAnchor),
                    child.widthAnchor.constraint(equalToConstant: 10),
                    child.heightAnchor.constraint(equalToConstant: 10),
                ])
            }
            XCTAssertTrue(parent.needsUpdateConstraints)
            XCTAssertTrue(child.needsUpdateConstraints)
            XCTAssertEqual(recorder.events, [], "nothing runs until the pass")

            parent.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.events, ["updateConstraints child", "updateConstraints parent", "layout parent", "layout child"])
            XCTAssertEqual(child.frame, rect(5, 90, 10, 10))
            XCTAssertFalse(child.needsUpdateConstraints)

            recorder.events = []
            parent.needsUpdateConstraints = true
            XCTAssertEqual(recorder.events, [])
            parent.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.events, ["updateConstraints parent"])
        }
    }

    func testTheViewControllerIsToldAroundLayout() {
        onMainActor {
            let controller = ALRecordingController()
            let view = controller.view
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.events, ["updateViewConstraints", "viewWillLayout", "viewDidLayout"])
        }
    }

    /// A SwiftUI representable's view is placed by SwiftUI; constraints
    /// inside it still place its subviews.
    func testAViewPlacedByItsHostIsAGivenFrame() {
        onMainActor {
            let host = NSView(frame: rect(0, 0, 300, 200))
            let representable = NSView(frame: rect(50, 50, 100, 80))
            representable.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(representable)
            representable._elementIsPlacedByHost = true
            let inner = placed(ALSizedView(), in: representable)
            NSLayoutConstraint.activate([
                inner.leadingAnchor.constraint(equalTo: representable.leadingAnchor, constant: 5),
                inner.trailingAnchor.constraint(equalTo: representable.trailingAnchor, constant: -5),
                inner.topAnchor.constraint(equalTo: representable.topAnchor, constant: 5),
                inner.bottomAnchor.constraint(equalTo: representable.bottomAnchor, constant: -5),
            ])
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(representable.frame, rect(50, 50, 100, 80))
            XCTAssertEqual(inner.frame, rect(5, 5, 90, 70))
        }
    }

    // MARK: In a window

    /// A superview that never takes the solution is asked once, not at every
    /// pass: the window's passes come to an end.
    func testASuperviewThatIgnoresTheSolutionIsAskedOnce() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let manual = ALManualLayoutView(frame: rect(0, 0, 200, 100))
            window.contentView!.addSubview(manual)
            let child = placed(ALSizedView(intrinsic: NSSize(width: 40, height: 20)), in: manual)
            child.frame = rect(1, 2, 3, 4)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: manual.leadingAnchor, constant: 10),
                child.topAnchor.constraint(equalTo: manual.topAnchor),
            ])
            XCTAssertLessThanOrEqual(platform.runPostedWork(), 3)
            XCTAssertEqual(manual.layouts, 1)
            XCTAssertEqual(child.frame, rect(1, 2, 3, 4))

            window.contentView!.needsLayout = true
            platform.runPostedWork()
            XCTAssertEqual(manual.layouts, 1)
            window.close()
        }
    }

    func testTheWindowsDisplayPassLaysOut() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let content = window.contentView!
            let child = placed(ALSizedView(intrinsic: NSSize(width: 120, height: 42)), in: content)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
                child.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            ])
            XCTAssertEqual(child.frame, .zero)
            platform.runPostedWork()
            XCTAssertEqual(child.frame, rect(8, 250, 120, 42))
            XCTAssertEqual(child.headless.frame, CGRect(x: 8, y: 8, width: 120, height: 42))

            // The user makes the window taller: the view stays at the top.
            window.headless.userResizes(to: CGSize(width: 400, height: 400))
            platform.runPostedWork()
            XCTAssertEqual(child.frame, rect(8, 350, 120, 42))
            XCTAssertEqual(child.headless.frame, CGRect(x: 8, y: 8, width: 120, height: 42))
            XCTAssertFalse(content.needsLayout)
            window.close()
        }
    }

    /// AppKit displays a window it orders in before it shows, so its views
    /// are laid out by the time the call returns, with no pass to wait for.
    func testAWindowOrderedInIsLaidOutBeforeTheCallReturns() {
        onMainActor {
            _ = installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            let content = window.contentView!
            let child = placed(ALSizedView(intrinsic: NSSize(width: 120, height: 42)), in: content)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
                child.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            ])
            XCTAssertEqual(child.frame, .zero)
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(child.frame, rect(8, 250, 120, 42))
            XCTAssertEqual(child.headless.frame, CGRect(x: 8, y: 8, width: 120, height: 42))
            XCTAssertFalse(content.needsLayout)

            // Ordered out and in again, it is laid out again before it shows.
            window.orderOut(nil)
            child.removeFromSuperview()
            let other = placed(ALSizedView(intrinsic: NSSize(width: 50, height: 20)), in: content)
            NSLayoutConstraint.activate([
                other.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
                other.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            ])
            window.orderFront(nil)
            XCTAssertEqual(other.frame, rect(340, 10, 50, 20))
            window.close()
        }
    }
}
