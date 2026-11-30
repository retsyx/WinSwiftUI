import XCTest
@testable import WSUSwiftUI

/// The value types of the module that have real implementations.
final class PureDataTests: XCTestCase {
    // MARK: Geometry

    func testAngleConvertsAndCombines() {
        XCTAssertEqual(Angle.degrees(180).radians, .pi, accuracy: 1e-12)
        XCTAssertEqual(Angle(radians: .pi / 2).degrees, 90, accuracy: 1e-12)
        XCTAssertEqual((Angle.degrees(30) + .degrees(60)).degrees, 90, accuracy: 1e-12)
        XCTAssertEqual((Angle.degrees(90) * 2).degrees, 180, accuracy: 1e-12)
        XCTAssertEqual((-Angle.degrees(45)).degrees, -45, accuracy: 1e-12)
        XCTAssertLessThan(Angle.degrees(10), Angle.degrees(11))
        XCTAssertEqual(Angle.zero, Angle())

        var angle = Angle.degrees(10)
        angle.degrees = 20
        XCTAssertEqual(angle.animatableData, 20 * .pi / 180, accuracy: 1e-12)
    }

    func testEdgesAndAxes() {
        XCTAssertTrue(Edge.Set.horizontal.contains(.leading))
        XCTAssertFalse(Edge.Set.horizontal.contains(.top))
        XCTAssertEqual(Edge.Set.all, [.top, .leading, .bottom, .trailing])
        XCTAssertEqual(Edge.Set(.bottom), .bottom)
        XCTAssertEqual(Edge.Set.vertical.union(.horizontal), .all)
        XCTAssertEqual(Axis.Set([.horizontal, .vertical]).rawValue, 3)
        XCTAssertEqual(Edge.allCases, [.top, .leading, .bottom, .trailing])
    }

    func testEdgeInsetsAndUnitPoint() {
        var insets = EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4)
        XCTAssertEqual(EdgeInsets(), EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        insets.animatableData.scale(by: 2)
        XCTAssertEqual(insets, EdgeInsets(top: 2, leading: 4, bottom: 6, trailing: 8))

        XCTAssertEqual(UnitPoint.center, UnitPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(UnitPoint.topLeading, .zero)
        XCTAssertEqual(UnitPoint.bottomTrailing, UnitPoint(x: 1, y: 1))
    }

    @MainActor func testAlignmentGuides() {
        XCTAssertEqual(Alignment.topLeading, Alignment(horizontal: .leading, vertical: .top))
        XCTAssertNotEqual(Alignment.top, Alignment.bottom)
        XCTAssertNotEqual(VerticalAlignment.firstTextBaseline, VerticalAlignment.bottom)

        let plain = ViewDimensions(size: CGSize(width: 100, height: 40))
        XCTAssertEqual(plain[.leading], 0)
        XCTAssertEqual(plain[HorizontalAlignment.center], 50)
        XCTAssertEqual(plain[.trailing], 100)
        XCTAssertEqual(plain[VerticalAlignment.center], 20)
        XCTAssertEqual(plain[.firstTextBaseline], 40)
        XCTAssertNil(plain[explicit: VerticalAlignment.firstTextBaseline])

        let text = ViewDimensions(
            size: CGSize(width: 100, height: 40),
            source: FixedGuides([_GuideKey(VerticalAlignment.firstTextBaseline): 31]))
        XCTAssertEqual(text[.firstTextBaseline], 31)
        XCTAssertEqual(text[explicit: VerticalAlignment.firstTextBaseline], 31)
        XCTAssertNil(text[explicit: VerticalAlignment.lastTextBaseline])
        XCTAssertEqual(text[.lastTextBaseline], 40)
    }

    func testProposedViewSize() {
        XCTAssertEqual(ProposedViewSize.unspecified.replacingUnspecifiedDimensions(), CGSize(width: 10, height: 10))
        XCTAssertEqual(ProposedViewSize(width: 7, height: nil).replacingUnspecifiedDimensions(by: CGSize(width: 1, height: 2)),
                       CGSize(width: 7, height: 2))
        XCTAssertEqual(ProposedViewSize(CGSize(width: 3, height: 4)), ProposedViewSize(width: 3, height: 4))
        XCTAssertEqual(ProposedViewSize.infinity.width, .infinity)
        XCTAssertEqual(ProposedViewSize.zero, ProposedViewSize(.zero))
    }

    func testViewSpacingUnionKeepsLargerDistance() {
        var spacing = ViewSpacing(_edges: [.top: 4])
        spacing.formUnion(ViewSpacing(_edges: [.top: 9, .bottom: 2]), edges: .vertical)
        XCTAssertEqual(spacing._edges, [.top: 9, .bottom: 2])
        spacing.formUnion(.zero, edges: .horizontal)
        XCTAssertEqual(spacing._edges, [.top: 9, .bottom: 2, .leading: 0, .trailing: 0])
    }

    // MARK: Colour and font

    func testColorComponentsAndOpacity() {
        let accent = Color(red: 0.96, green: 0.70, blue: 0.36)
        XCTAssertEqual(accent, Color(.sRGB, red: 0.96, green: 0.70, blue: 0.36, opacity: 1))
        XCTAssertNotEqual(accent, accent.opacity(0.5))
        XCTAssertEqual(accent.opacity(0.5).opacity(0.5), accent.opacity(0.25))
        XCTAssertEqual(accent.opacity(0.5)._explicitSRGB?.opacity, 0.5)

        XCTAssertEqual(Color.white.description, "#FFFFFFFF")
        XCTAssertEqual(Color.black.opacity(0).description, "#00000000")
        XCTAssertEqual(Color.clear._explicitSRGB?.opacity, 0)

        // System colours resolve at draw time; opacity wraps them.
        XCTAssertNil(Color.red._explicitSRGB)
        XCTAssertEqual(Color.red.opacity(0.5).opacity(0.5), Color(_storage: .opacity(.system(.red), 0.25)))
        XCTAssertEqual(Set([Color.red, .red, .blue]).count, 2)
    }

    func testHueSaturationBrightness() {
        let red = Color(hue: 0, saturation: 1, brightness: 1)._explicitSRGB
        XCTAssertEqual(red?.red, 1)
        XCTAssertEqual(red?.green, 0)
        XCTAssertEqual(red?.blue, 0)

        let green = Color._rgb(hue: 1.0 / 3, saturation: 1, brightness: 1)
        XCTAssertEqual(green.red, 0, accuracy: 1e-9)
        XCTAssertEqual(green.green, 1, accuracy: 1e-9)
        XCTAssertEqual(green.blue, 0, accuracy: 1e-9)

        let grey = Color._rgb(hue: 0.7, saturation: 0, brightness: 0.4)
        XCTAssertEqual(grey.red, 0.4)
        XCTAssertEqual(grey.blue, 0.4)
    }

    func testFontDescriptions() {
        XCTAssertEqual(Font.caption, Font.system(.caption))
        XCTAssertNotEqual(Font.system(size: 11), Font.system(size: 12))
        XCTAssertNotEqual(Font.system(size: 11).monospacedDigit(), Font.system(size: 11))
        XCTAssertEqual(Font.system(size: 11, weight: .semibold, design: .monospaced),
                       Font.system(size: 11, weight: .semibold, design: .monospaced))
        XCTAssertNotEqual(Font.system(.caption, design: .monospaced), Font.caption)
        XCTAssertEqual(Font.body.bold().italic()._adjustments, [.bold, .italic])
        XCTAssertEqual(Font.TextStyle.allCases.count, 11)
        XCTAssertNotEqual(Font.Weight.regular, .medium)
    }

    // MARK: Keyboard

    func testKeyboardShortcuts() {
        let save: KeyEquivalent = "s"
        XCTAssertEqual(save.character, "s")
        XCTAssertEqual(KeyboardShortcut("s").modifiers, .command)
        XCTAssertEqual(KeyboardShortcut("s", modifiers: [.command, .shift]),
                       KeyboardShortcut(KeyEquivalent("s"), modifiers: [.shift, .command]))
        XCTAssertEqual(KeyboardShortcut.cancelAction.key, .escape)
        XCTAssertEqual(KeyboardShortcut.defaultAction, KeyboardShortcut(.return, modifiers: []))
        XCTAssertTrue(EventModifiers.all.contains([.option, .control]))
        XCTAssertTrue(EventModifiers([.command, .shift]).subtracting(.shift) == .command)
    }

    // MARK: Path

    func testPathRecordsLinesAndCloses() {
        var path = Path()
        XCTAssertTrue(path.isEmpty)
        XCTAssertNil(path.currentPoint)
        path.move(to: CGPoint(x: 1, y: 2))
        path.addLine(to: CGPoint(x: 5, y: 2))
        path.addLine(to: CGPoint(x: 5, y: 6))
        XCTAssertEqual(path.currentPoint, CGPoint(x: 5, y: 6))
        path.closeSubpath()
        XCTAssertEqual(path.currentPoint, CGPoint(x: 1, y: 2))

        var elements: [Path.Element] = []
        path.forEach { elements.append($0) }
        XCTAssertEqual(elements, [
            .move(to: CGPoint(x: 1, y: 2)), .line(to: CGPoint(x: 5, y: 2)), .line(to: CGPoint(x: 5, y: 6)), .closeSubpath,
        ])
    }

    func testPathLineWithoutCurrentPointOnlyMoves() {
        var path = Path()
        path.addLine(to: CGPoint(x: 3, y: 4))
        XCTAssertEqual(path._elements, [.move(to: CGPoint(x: 3, y: 4))])
    }

    func testPathRectangleAndTransform() {
        let rect = Path(CGRect(x: 0, y: 0, width: 4, height: 2))
        XCTAssertEqual(rect._elements, [
            .move(to: CGPoint(x: 0, y: 0)), .line(to: CGPoint(x: 4, y: 0)),
            .line(to: CGPoint(x: 4, y: 2)), .line(to: CGPoint(x: 0, y: 2)), .closeSubpath,
        ])
        XCTAssertEqual(rect.offsetBy(dx: 10, dy: 20)._elements.first, .move(to: CGPoint(x: 10, y: 20)))

        // Scale by 2, then move by (1, 1).
        let scaleThenMove = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: 1)
        XCTAssertEqual(rect.applying(scaleThenMove)._elements[2], .line(to: CGPoint(x: 9, y: 5)))
        XCTAssertEqual(Path { $0.addRect(CGRect(x: 0, y: 0, width: 4, height: 2)) }, rect)
    }

    func testPathEllipseIsFourCurvesThroughTheExtremes() {
        let ellipse = Path(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 6))
        XCTAssertEqual(ellipse._elements.count, 6)
        XCTAssertEqual(ellipse._elements.first, .move(to: CGPoint(x: 10, y: 3)))
        guard case .curve(let to, _, _) = ellipse._elements[1] else { return XCTFail("expected a curve") }
        XCTAssertEqual(to, CGPoint(x: 5, y: 6))
        XCTAssertEqual(ellipse._elements.last, .closeSubpath)
    }

    func testPathRoundedRectangle() {
        let rounded = Path(roundedRect: CGRect(x: 0, y: 0, width: 10, height: 10), cornerRadius: 2)
        // Four edges, four corners, a move and a close.
        XCTAssertEqual(rounded._elements.count, 10)
        XCTAssertEqual(rounded._elements.first, .move(to: CGPoint(x: 2, y: 0)))
        // A radius larger than half the side is clamped to it.
        let pill = Path(roundedRect: CGRect(x: 0, y: 0, width: 10, height: 4), cornerRadius: 50)
        XCTAssertEqual(pill._elements.first, .move(to: CGPoint(x: 5, y: 0)))
        // No radius is a plain rectangle.
        XCTAssertEqual(Path(roundedRect: CGRect(x: 0, y: 0, width: 4, height: 2), cornerRadius: 0),
                       Path(CGRect(x: 0, y: 0, width: 4, height: 2)))
    }

    func testPathArcEndsWhereItShould() {
        var arc = Path()
        arc.addArc(center: CGPoint(x: 12, y: 13), radius: 8, startAngle: .degrees(200), endAngle: .degrees(338), clockwise: false)
        let start = CGPoint(x: 12 + 8 * cos(200 * Double.pi / 180), y: 13 + 8 * sin(200 * Double.pi / 180))
        let end = CGPoint(x: 12 + 8 * cos(338 * Double.pi / 180), y: 13 + 8 * sin(338 * Double.pi / 180))
        guard case .move(let first) = arc._elements.first else { return XCTFail("expected a move") }
        XCTAssertEqual(first.x, start.x, accuracy: 1e-9)
        XCTAssertEqual(first.y, start.y, accuracy: 1e-9)
        XCTAssertEqual(arc.currentPoint?.x ?? 0, end.x, accuracy: 1e-9)
        XCTAssertEqual(arc.currentPoint?.y ?? 0, end.y, accuracy: 1e-9)
        // 138 degrees takes two cubic segments.
        XCTAssertEqual(arc._elements.count, 3)

        // The midpoint of a quarter-circle segment lies on the circle.
        var quarter = Path()
        quarter.addRelativeArc(center: .zero, radius: 1, startAngle: .zero, delta: .degrees(90))
        guard case .curve(let to, let c1, let c2) = quarter._elements[1] else { return XCTFail("expected a curve") }
        let mid = CGPoint(x: (1 + 3 * c1.x + 3 * c2.x + to.x) / 8, y: (0 + 3 * c1.y + 3 * c2.y + to.y) / 8)
        XCTAssertEqual(Double((mid.x * mid.x + mid.y * mid.y).squareRoot()), 1, accuracy: 1e-3)
    }

    func testArcDirectionAndFullTurns() {
        func sweep(_ start: Double, _ end: Double, clockwise: Bool) -> Int {
            var path = Path()
            path.addArc(center: .zero, radius: 1, startAngle: .degrees(start), endAngle: .degrees(end), clockwise: clockwise)
            return path._elements.count - 1
        }
        XCTAssertEqual(sweep(0, 90, clockwise: false), 1)
        // The other way round from 0 to 90 is three quarters of a turn.
        XCTAssertEqual(sweep(0, 90, clockwise: true), 3)
        XCTAssertEqual(sweep(0, 360, clockwise: false), 4)
        XCTAssertEqual(sweep(90, 0, clockwise: false), 3)
    }

    func testShapesProducePaths() {
        let frame = CGRect(x: 0, y: 0, width: 20, height: 10)
        XCTAssertEqual(Rectangle().path(in: frame), Path(frame))
        XCTAssertEqual(Circle().path(in: frame), Path(ellipseIn: CGRect(x: 5, y: 0, width: 10, height: 10)))
        XCTAssertEqual(Capsule().path(in: frame), Path(roundedRect: frame, cornerRadius: 5, style: .continuous))
        XCTAssertEqual(RoundedRectangle(cornerRadius: 4).inset(by: 1).path(in: frame),
                       Path(roundedRect: CGRect(x: 1, y: 1, width: 18, height: 8), cornerRadius: 3, style: .continuous))
        XCTAssertEqual(Rectangle().inset(by: 2).inset(by: 1).path(in: frame), Path(CGRect(x: 3, y: 3, width: 14, height: 4)))
        XCTAssertEqual(Circle().sizeThatFits(ProposedViewSize(width: 30, height: 12)), CGSize(width: 12, height: 12))
        XCTAssertEqual(Rectangle().sizeThatFits(ProposedViewSize(width: 30, height: nil)), CGSize(width: 30, height: 10))
        XCTAssertEqual(AnyShape(Ellipse()).path(in: frame), Path(ellipseIn: frame))
    }

    func testGraphicsContextRecordsDrawingWithItsTransform() {
        var context = GraphicsContext()
        context.translateBy(x: 10, y: 20)
        context.scaleBy(x: 2, y: 3)
        var line = Path()
        line.move(to: .zero)
        line.addLine(to: CGPoint(x: 1, y: 1))
        context.stroke(line, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        context.opacity = 0.5
        context.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 1, height: 1)), with: .color(.red))

        XCTAssertEqual(context._list.operations.count, 2)
        guard case .stroke(_, _, let style, let state) = context._list.operations[0] else { return XCTFail("expected a stroke") }
        XCTAssertEqual(style.lineCap, .round)
        XCTAssertEqual(style.miterLimit, 10)
        // The scale applies first, then the translation: (1, 1) lands on (12, 23).
        XCTAssertEqual(state.transform._apply(CGPoint(x: 1, y: 1)), CGPoint(x: 12, y: 23))
        XCTAssertEqual(state.opacity, 1)
        guard case .fill(_, _, _, let later) = context._list.operations[1] else { return XCTFail("expected a fill") }
        XCTAssertEqual(later.opacity, 0.5)
    }

    // MARK: State

    func testBindingReadsAndWrites() {
        var stored = 3
        let binding = Binding(get: { stored }, set: { stored = $0 })
        XCTAssertEqual(binding.wrappedValue, 3)
        binding.wrappedValue = 5
        XCTAssertEqual(stored, 5)
        XCTAssertEqual(binding.projectedValue.wrappedValue, 5)

        let constant = Binding.constant("fixed")
        constant.wrappedValue = "changed"
        XCTAssertEqual(constant.wrappedValue, "fixed")
    }

    func testBindingToMemberAndOptional() {
        struct Model { var name = "a"; var count = 1 }
        var model = Model()
        let binding = Binding(get: { model }, set: { model = $0 })
        binding.name.wrappedValue = "b"
        XCTAssertEqual(model.name, "b")
        XCTAssertEqual(binding.count.wrappedValue, 1)

        var number = 1
        let plain = Binding(get: { number }, set: { number = $0 })
        let optional = Binding<Int?>(plain)
        optional.wrappedValue = 9
        XCTAssertEqual(number, 9)
        optional.wrappedValue = nil
        XCTAssertEqual(number, 9)

        var maybe: Int? = nil
        let source = Binding(get: { maybe }, set: { maybe = $0 })
        XCTAssertNil(Binding<Int>(source))
        maybe = 4
        let unwrapped = Binding<Int>(source)
        XCTAssertEqual(unwrapped?.wrappedValue, 4)
        unwrapped?.wrappedValue = 6
        XCTAssertEqual(maybe, 6)
    }

    func testBindingCarriesItsTransaction() {
        var seen: Animation?
        let binding = Binding<Int>(get: { 0 }, set: { _, transaction in seen = transaction.animation })
        binding.animation(.easeOut(duration: 0.6)).wrappedValue = 1
        XCTAssertEqual(seen, .easeOut(duration: 0.6))
        binding.wrappedValue = 2
        XCTAssertNil(seen)
    }

    func testStateKeepsItsValueInABox() {
        let state = State(initialValue: 1)
        state.wrappedValue = 2
        XCTAssertEqual(state.wrappedValue, 2)
        state.projectedValue.wrappedValue = 3
        XCTAssertEqual(state.wrappedValue, 3)

        // The runtime repoints a fresh view's box at the storage its node owns.
        let persisted = _StateStorage(40)
        var changes = 0
        persisted.didChange = { changes += 1 }
        state._box.storage = persisted
        XCTAssertEqual(state.wrappedValue, 40)
        state.wrappedValue = 41
        XCTAssertEqual(persisted.value, 41)
        XCTAssertEqual(changes, 1)

        let empty = State<String?>()
        XCTAssertNil(empty.wrappedValue)
    }

    func testFocusStateAndSceneStorage() {
        let flag = FocusState<Bool>()
        XCTAssertFalse(flag.wrappedValue)
        flag.projectedValue.wrappedValue = true
        XCTAssertTrue(flag.wrappedValue)

        enum Field: Hashable { case name, density }
        let field = FocusState<Field?>()
        XCTAssertNil(field.wrappedValue)
        field.wrappedValue = .density
        XCTAssertEqual(field.projectedValue.wrappedValue, .density)

        let stored = SceneStorage(wrappedValue: "", "projectFilePath")
        stored.wrappedValue = "C:/designs/a.lad"
        XCTAssertEqual(stored.projectedValue.wrappedValue, "C:/designs/a.lad")
        XCTAssertEqual(stored._key, "projectFilePath")
    }

    func testAppStorageReadsDefaultsThenStoredValues() throws {
        let suite = "WSUSwiftUITests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let threads = AppStorage(wrappedValue: 0, "workerThreads", store: defaults)
        XCTAssertEqual(threads.wrappedValue, 0)
        threads.wrappedValue = 6
        XCTAssertEqual(defaults.integer(forKey: "workerThreads"), 6)
        XCTAssertEqual(AppStorage(wrappedValue: 0, "workerThreads", store: defaults).wrappedValue, 6)

        let path = AppStorage(wrappedValue: "", "projectSaveDirectory", store: defaults)
        XCTAssertEqual(path.wrappedValue, "")
        path.projectedValue.wrappedValue = "D:/LAD"
        XCTAssertEqual(defaults.string(forKey: "projectSaveDirectory"), "D:/LAD")

        enum Mode: String { case ask, allow }
        let mode = AppStorage(wrappedValue: Mode.ask, "mode", store: defaults)
        mode.wrappedValue = .allow
        XCTAssertEqual(defaults.string(forKey: "mode"), "allow")
        XCTAssertEqual(mode.wrappedValue, .allow)

        let optional = AppStorage<String?>("missing", store: defaults)
        XCTAssertNil(optional.wrappedValue)
        optional.wrappedValue = "x"
        XCTAssertEqual(optional.wrappedValue, "x")
        optional.wrappedValue = nil
        XCTAssertNil(defaults.object(forKey: "missing"))
    }

    // MARK: Controls

    func testSliderMapsItsValueOntoTheRange() {
        var zoom = 2.0
        var edits: [Bool] = []
        let slider = Slider(value: Binding(get: { zoom }, set: { zoom = $0 }), in: 0...4, onEditingChanged: { edits.append($0) })
        XCTAssertEqual(slider._fraction.wrappedValue, 0.5)
        slider._fraction.wrappedValue = 0.25
        XCTAssertEqual(zoom, 1)
        slider._fraction.wrappedValue = 7
        XCTAssertEqual(zoom, 4)
        XCTAssertNil(slider._step)
        slider._onEditingChanged(true)
        XCTAssertEqual(edits, [true])

        var level: Float = 10
        let stepped = Slider(value: Binding(get: { level }, set: { level = $0 }), in: 0...20, step: 5)
        XCTAssertEqual(stepped._step, 0.25)
        XCTAssertEqual(stepped._fraction.wrappedValue, 0.5)
    }

    func testTextFieldEditsAValueThroughItsFormat() {
        var position = 1.5
        let field = TextField("Position", value: Binding(get: { position }, set: { position = $0 }),
                              format: .number.precision(.fractionLength(0...2)))
        XCTAssertEqual(field._text.wrappedValue, 1.5.formatted(.number.precision(.fractionLength(0...2))))

        // While editing, the field keeps what was typed and the value follows what parses.
        field._text.wrappedValue = "2"
        XCTAssertEqual(position, 2)
        field._text.wrappedValue = "2x"
        XCTAssertEqual(field._text.wrappedValue, "2x")
        // When editing ends, the text is the value's canonical form again.
        field._commitFormat?()
        XCTAssertEqual(field._text.wrappedValue, position.formatted(.number.precision(.fractionLength(0...2))))

        var name = "a"
        let plain = TextField("Name", text: Binding(get: { name }, set: { name = $0 }))
        plain._text.wrappedValue = "b"
        XCTAssertEqual(name, "b")
        XCTAssertNil(plain._commitFormat)
    }

    func testProgressAndPresentationState() {
        XCTAssertNil(ProgressView()._fractionCompleted)
        XCTAssertEqual(ProgressView(value: 3.0, total: 4.0)._fractionCompleted, 0.75)
        XCTAssertEqual(ProgressView(value: 9.0, total: 4.0)._fractionCompleted, 1)
        XCTAssertNil(ProgressView(value: Optional<Double>.none)._fractionCompleted)

        var shown = false
        let item = Binding(get: { shown }, set: { shown = $0 })._presentedItem
        XCTAssertNil(item.wrappedValue)
        item.wrappedValue = ()
        XCTAssertTrue(shown)
        item.wrappedValue = nil
        XCTAssertFalse(shown)
    }

    // MARK: Environment and transactions

    func testEnvironmentValues() {
        var environment = EnvironmentValues()
        XCTAssertNil(environment.font)
        XCTAssertTrue(environment.isEnabled)
        XCTAssertEqual(environment.colorScheme, .light)
        XCTAssertFalse(environment.accessibilityReduceMotion)
        XCTAssertEqual(environment.truncationMode, .tail)

        environment.font = .caption
        environment.colorScheme = .dark
        environment.lineLimit = 2
        XCTAssertEqual(environment.font, .caption)
        XCTAssertEqual(environment.colorScheme, .dark)
        XCTAssertEqual(environment.lineLimit, 2)

        enum DepthKey: EnvironmentKey { static let defaultValue = 0 }
        XCTAssertEqual(environment[DepthKey.self], 0)
        environment[DepthKey.self] = 3
        XCTAssertEqual(environment[DepthKey.self], 3)

        // A property outside a view tree reads the default.
        XCTAssertEqual(Environment(\.controlSize).wrappedValue, .regular)
    }

    func testFocusedValues() {
        enum TitleKey: FocusedValueKey { typealias Value = String }
        var values = FocusedValues()
        XCTAssertNil(values[TitleKey.self])
        values[TitleKey.self] = "Design"
        XCTAssertEqual(values[TitleKey.self], "Design")
        values[TitleKey.self] = nil
        XCTAssertNil(values[TitleKey.self])
    }

    func testAnimationScopesAreNestedAndRestored() {
        XCTAssertNil(_currentTransaction.animation)
        let result = withAnimation {
            XCTAssertEqual(_currentTransaction.animation, .default)
            withAnimation(nil) { XCTAssertNil(_currentTransaction.animation) }
            withAnimation(.easeOut(duration: 0.6)) {
                XCTAssertEqual(_currentTransaction.animation, .easeOut(duration: 0.6))
            }
            XCTAssertEqual(_currentTransaction.animation, .default)
            return 7
        }
        XCTAssertEqual(result, 7)
        XCTAssertNil(_currentTransaction.animation)

        var transaction = Transaction(animation: .linear(duration: 1))
        transaction.disablesAnimations = true
        withTransaction(transaction) { XCTAssertTrue(_currentTransaction.disablesAnimations) }
        XCTAssertFalse(_currentTransaction.disablesAnimations)

        XCTAssertNotEqual(Animation.easeOut(duration: 0.6), .easeOut(duration: 0.5))
        XCTAssertEqual(Animation.default.delay(1).delay(2)._delay, 3)
        XCTAssertEqual(Animation.linear.speed(2).speed(3)._speed, 6)
    }

    func testAnimatableData() {
        var pair = AnimatablePair<CGFloat, CGFloat>(1, 2) + AnimatablePair(3, 4)
        pair.scale(by: 0.5)
        XCTAssertEqual(pair, AnimatablePair(2, 3))
        XCTAssertEqual(pair.magnitudeSquared, 13)
        XCTAssertEqual(CGSize(width: 3, height: 4).animatableData, AnimatablePair(3, 4))
        XCTAssertEqual(Double(2).interpolated(towards: 4, amount: 0.25), 2.5)

        var rounded = RoundedRectangle(cornerRadius: 4)
        rounded.animatableData = AnimatablePair(6, 8)
        XCTAssertEqual(rounded.cornerSize, CGSize(width: 6, height: 8))
    }

    // MARK: Text

    func testLocalizedStringKeyKeepsValuesAsArguments() {
        let parts = 3, name = "bracket"
        let key: LocalizedStringKey = "\(parts) parts in \(name)"
        XCTAssertEqual(key._key, "%lld parts in %@")
        XCTAssertEqual(key._arguments.count, 2)
        XCTAssertEqual(key._unlocalizedString, "3 parts in bracket")
        XCTAssertEqual(key, "\(3) parts in \("bracket")")
        XCTAssertNotEqual(key, "\(4) parts in \("bracket")")

        let plain: LocalizedStringKey = "100% done"
        XCTAssertEqual(plain._key, "100% done")
        XCTAssertEqual(plain._unlocalizedString, "100% done")
        let escaped: LocalizedStringKey = "\(50)% done"
        XCTAssertEqual(escaped._key, "%lld%% done")
        XCTAssertEqual(escaped._unlocalizedString, "50% done")
        let formatted: LocalizedStringKey = "\(1.5, specifier: "%.2f") mm"
        XCTAssertEqual(formatted._unlocalizedString, "1.50 mm")
    }

    func testTextStorageAndModifiers() {
        XCTAssertEqual(Text("Parts")._storage, .localized("Parts", tableName: nil, bundle: nil))
        let name = "bracket"
        XCTAssertEqual(Text(name)._storage, .verbatim("bracket"))
        XCTAssertEqual(Text(verbatim: "x"), Text("x" as String))
        XCTAssertEqual(Text("\(2) of \(5)")._plainString, "2 of 5")
        XCTAssertEqual((Text("a") + Text(verbatim: "b"))._plainString, "ab")
        XCTAssertEqual(Text(1.25, format: .number.precision(.fractionLength(1)))._storage,
                       .verbatim(1.25.formatted(.number.precision(.fractionLength(1)))))

        let styled = Text("x").font(.caption).fontWeight(.semibold).underline()
        XCTAssertEqual(styled._modifiers, [.font(.caption), .fontWeight(.semibold), .underline(.single)])
        XCTAssertNotEqual(styled, Text("x"))

        var attributed = AttributedString("hello world")
        let range = attributed.range(of: "world")!
        attributed[range].backgroundColor = Color.red
        attributed[range].foregroundColor = Color.black
        XCTAssertEqual(attributed[range].backgroundColor, Color.red)
        XCTAssertEqual(Text(attributed)._plainString, "hello world")
    }

    func testAccessibilityTraitsAreASet() {
        var traits: AccessibilityTraits = [.isButton, .isSelected]
        XCTAssertTrue(traits.contains(.isSelected))
        XCTAssertFalse(traits.contains(.isHeader))
        XCTAssertTrue(AccessibilityTraits().isEmpty)
        XCTAssertEqual(traits.remove(.isSelected), .isSelected)
        XCTAssertEqual(traits, .isButton)
        XCTAssertTrue(traits.insert(.isLink).inserted)
        XCTAssertFalse(traits.insert(.isLink).inserted)
        XCTAssertEqual(traits.intersection([.isLink, .isHeader]), .isLink)
        let none: AccessibilityTraits = []
        XCTAssertEqual(none, AccessibilityTraits())
    }
}

/// A source of fixed explicit guide values.
@MainActor
private final class FixedGuides: _GuideSource {
    let values: [_GuideKey: CGFloat]

    init(_ values: [_GuideKey: CGFloat]) {
        self.values = values
    }

    func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? { values[key] }
}
