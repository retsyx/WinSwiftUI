import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// The commit step, against the headless platform: after a pass, the
// platform's elements are the ones the nodes show, where layout put them.
//
// The headless platform measures text by arithmetic. With the factors set
// below and a 10-point font, a character is 10 points wide and a line 20
// high, and a line's baseline is three quarters of the way down it (15).
// Hosts are 400 by 300 and centre their content.

@MainActor
private struct Shown {
    let host: _ViewHost
    let root: HeadlessElement
    let platform: HeadlessPlatform

    /// The root's children, as a short description each.
    var summary: [String] { root.children.map(describe) }

    func describe(_ element: HeadlessElement) -> String {
        switch element {
        case let text as HeadlessTextElement: return "text(\(text.string))"
        case is HeadlessShapeElement: return "shape"
        default: return "\(element.kindName)[\(element.children.map(describe).joined(separator: ", "))]"
        }
    }
}

@MainActor
private func show<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300) -> Shown {
    let platform = HeadlessPlatform()
    platform.characterWidthFactor = 1
    platform.lineHeightFactor = 2
    let host = _ViewHost(services: platform)
    var environment = EnvironmentValues()
    environment.font = .system(size: 10)
    host.environment = environment
    let root = platform.makeContainer() as! HeadlessElement
    host.rootElement = root
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return Shown(host: host, root: root, platform: platform)
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

private final class Capture<Value> {
    var binding: Binding<Value>?
}

@MainActor
final class CommitTests: XCTestCase {
    // MARK: Leaves

    func testTextBecomesATextElementWhereLayoutPutIt() throws {
        let shown = show(Text("hello"))
        XCTAssertEqual(shown.summary, ["text(hello)"])
        let text = try XCTUnwrap(shown.root.children.first as? HeadlessTextElement)
        XCTAssertEqual(text.frame, rect(175, 140, 50, 20))
        XCTAssertEqual(text.runs.count, 1)
        XCTAssertEqual(text.runs[0].font, FontDescription(size: 10))
        // The label colour of the light appearance.
        XCTAssertEqual(text.runs[0].color, PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.85))
    }

    func testTextCarriesItsFontAndColour() throws {
        let shown = show(Text("a").font(.system(size: 20, weight: .bold)).italic().foregroundColor(.red)
            + Text("b").underline())
        let text = try XCTUnwrap(shown.root.children.first as? HeadlessTextElement)
        XCTAssertEqual(text.runs.map(\.text), ["a", "b"])
        XCTAssertEqual(text.runs[0].font, FontDescription(size: 20, weight: 700, isItalic: true))
        XCTAssertEqual(text.runs[0].color, PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255))
        XCTAssertEqual(text.runs[1].font, FontDescription(size: 10))
        XCTAssertTrue(text.runs[1].isUnderlined)
    }

    func testAnAttributedStringKeepsItsAttributes() throws {
        typealias SwiftUI = AttributeScopes.SwiftUIAttributes
        typealias Foundation = AttributeScopes.FoundationAttributes
        func part(_ string: String, _ change: (inout AttributedString) -> Void = { _ in }) -> AttributedString {
            var part = AttributedString(string)
            change(&part)
            return part
        }
        let string = part("plain ")
            + part("red ") { $0[SwiftUI.ForegroundColorAttribute.self] = .red }
            + part("large ") { $0[SwiftUI.FontAttribute.self] = .system(size: 20, weight: .bold) }
            + part("marked ") { $0[SwiftUI.BackgroundColorAttribute.self] = Color(red: 0, green: 0, blue: 1) }
            + part("lined ") { $0[SwiftUI.UnderlineStyleAttribute.self] = .single }
            + part("struck ") { $0[SwiftUI.StrikethroughStyleAttribute.self] = .single }
            + part("spaced ") { $0[SwiftUI.KerningAttribute.self] = 2 }
            + part("strong ") { $0[Foundation.InlinePresentationIntentAttribute.self] = [.stronglyEmphasized, .emphasized] }
            + part("code ") { $0[Foundation.InlinePresentationIntentAttribute.self] = .code }
            + part("link") { $0[Foundation.LinkAttribute.self] = URL(string: "https://example.com") }
        let green = Color(red: 0, green: 1, blue: 0), plain = PlatformColor(red: 0, green: 1, blue: 0)
        let shown = show(Text(string).foregroundColor(green).tint(Color(red: 0, green: 0, blue: 1)))
        let runs = try XCTUnwrap(shown.root.children.first as? HeadlessTextElement).runs
        XCTAssertEqual(runs.map(\.text), ["plain ", "red ", "large ", "marked ", "lined ", "struck ", "spaced ", "strong ", "code ", "link"])
        XCTAssertEqual(runs[0], TextRun("plain ", font: FontDescription(size: 10), color: plain))
        // Its own attributes come before the text's modifiers.
        XCTAssertEqual(runs[1].color, PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255))
        XCTAssertEqual(runs[2].font, FontDescription(size: 20, weight: 700))
        XCTAssertEqual(runs[2].color, plain)
        XCTAssertEqual(runs[3], TextRun("marked ", font: FontDescription(size: 10), color: plain,
                                        backgroundColor: PlatformColor(red: 0, green: 0, blue: 1)))
        XCTAssertTrue(runs[4].isUnderlined && !runs[4].isStruckThrough)
        XCTAssertTrue(runs[5].isStruckThrough && !runs[5].isUnderlined)
        XCTAssertEqual(runs[6].tracking, 2)
        XCTAssertEqual(runs[7].font, FontDescription(size: 10, weight: 700, isItalic: true))
        XCTAssertEqual(runs[8].font, FontDescription(size: 10, design: .monospaced))
        XCTAssertEqual(runs[9].color, PlatformColor(red: 0, green: 0, blue: 1), "a link is in the tint")

        // Text and attributed strings inside text keep theirs.
        var bold = AttributedString("bold")
        bold[SwiftUI.FontAttribute.self] = .system(size: 20)
        let mixed = show(Text("a \(Text("b").underline()) c \(bold)\(3)"))
        let pieces = try XCTUnwrap(mixed.root.children.first as? HeadlessTextElement).runs
        XCTAssertEqual(pieces.map(\.text), ["a ", "b", " c ", "bold", "3"])
        XCTAssertEqual(pieces.map(\.isUnderlined), [false, true, false, false, false])
        XCTAssertEqual(pieces.map(\.font.size), [10, 10, 10, 20, 10])

        // A text with no characters is still one run, for its line.
        XCTAssertEqual(Text(AttributedString())._resolve(in: EnvironmentValues()).runs.map(\.text), [""])
    }

    func testEnvironmentStylesReachTheText() throws {
        let shown = show(VStack(spacing: 0) {
            Text("a")
            Text("b").foregroundStyle(.secondary)
        }
        .foregroundStyle(Color(red: 0, green: 0, blue: 1))
        .bold()
        .lineLimit(2)
        .multilineTextAlignment(.center))
        let texts = shown.root.children.compactMap { $0 as? HeadlessTextElement }
        XCTAssertEqual(texts.map(\.string), ["a", "b"])
        XCTAssertEqual(texts[0].runs[0].color, PlatformColor(red: 0, green: 0, blue: 1))
        XCTAssertEqual(texts[0].runs[0].font.weight, 700)
        XCTAssertEqual(texts[0].options.lineLimit, 2)
        XCTAssertEqual(texts[0].options.alignment, .center)
        // The inner style is the secondary level of the foreground around
        // it: the same blue, fainter by the ratio of the two label opacities.
        XCTAssertEqual(texts[1].runs[0].color, PlatformColor(red: 0, green: 0, blue: 1, alpha: 0.5 / 0.85))
    }

    func testAHierarchicalForegroundIsALevelOfTheOneAroundIt() {
        let green = Color(red: 0, green: 1, blue: 0)
        let shown = show(HStack(spacing: 0) {
            Rectangle().frame(width: 10, height: 10)
            Rectangle().frame(width: 10, height: 10).foregroundStyle(.secondary)
            Rectangle().fill(.tertiary).frame(width: 10, height: 10)
        }
        .foregroundStyle(green))
        let fills = shown.root.children.compactMap { ($0 as? HeadlessShapeElement)?.fill }
        XCTAssertEqual(fills, [
            .color(PlatformColor(red: 0, green: 1, blue: 0)),
            .color(PlatformColor(red: 0, green: 1, blue: 0, alpha: 0.5 / 0.85)),
            .color(PlatformColor(red: 0, green: 1, blue: 0, alpha: 0.26 / 0.85)),
        ])
        // With no foreground style set, the levels are the label colours.
        let plain = show(Rectangle().fill(.secondary).frame(width: 10, height: 10))
        XCTAssertEqual((plain.root.children.first as? HeadlessShapeElement)?.fill,
                       .color(PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.5)))
    }

    func testAColourIsAFilledRectangle() throws {
        let shown = show(Color(red: 0.5, green: 0.25, blue: 0).frame(width: 40, height: 20))
        let shape = try XCTUnwrap(shown.root.children.first as? HeadlessShapeElement)
        XCTAssertEqual(shape.frame, rect(180, 140, 40, 20))
        XCTAssertEqual(shape.fill, .color(PlatformColor(red: 0.5, green: 0.25, blue: 0)))
        XCTAssertNil(shape.stroke)
        XCTAssertEqual(shape.path, PlatformPath([
            .move(to: CGPoint(x: 0, y: 0)), .line(to: CGPoint(x: 40, y: 0)), .line(to: CGPoint(x: 40, y: 20)),
            .line(to: CGPoint(x: 0, y: 20)), .closeSubpath,
        ]))
    }

    func testSystemColoursFollowTheColourScheme() throws {
        let light = show(Color.blue.frame(width: 10, height: 10))
        XCTAssertEqual((light.root.children.first as? HeadlessShapeElement)?.fill,
                       .color(PlatformColor(red: 0, green: 122 / 255, blue: 1)))
        let dark = show(Color.blue.frame(width: 10, height: 10).environment(\.colorScheme, .dark))
        XCTAssertEqual((dark.root.children.first as? HeadlessShapeElement)?.fill,
                       .color(PlatformColor(red: 10 / 255, green: 132 / 255, blue: 1)))
    }

    func testAStrokedBorderIsDrawnInsideTheOutline() throws {
        let shown = show(Rectangle().strokeBorder(Color.black, lineWidth: 2).frame(width: 20, height: 10))
        let shape = try XCTUnwrap(shown.root.children.first as? HeadlessShapeElement)
        XCTAssertEqual(shape.frame, rect(190, 145, 20, 10))
        XCTAssertNil(shape.fill)
        XCTAssertEqual(shape.stroke, .color(.black))
        XCTAssertEqual(shape.strokeStyle.lineWidth, 2)
        // The outline is inset by half the line's width.
        XCTAssertEqual(shape.path.elements.first, .move(to: CGPoint(x: 1, y: 1)))
    }

    func testABorderDrawsOverTheView() {
        let shown = show(Text("ab").border(Color.red))
        XCTAssertEqual(shown.summary, ["text(ab)", "shape"])
    }

    func testADividerIsALineInTheSeparatorColour() throws {
        let shown = show(VStack(spacing: 0) { Text("a"); Divider(); Text("b") }, width: 30, height: 41)
        XCTAssertEqual(shown.summary, ["text(a)", "shape", "text(b)"])
        let line = try XCTUnwrap(shown.root.children[1] as? HeadlessShapeElement)
        XCTAssertEqual(line.frame, rect(0, 20, 30, 1))
        XCTAssertEqual(line.fill, .color(PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.1)))
    }

    // MARK: Order

    func testABackgroundIsDrawnBeforeItsContentAndAnOverlayAfter() {
        let behind = show(Text("ab").background(Color.red))
        XCTAssertEqual(behind.summary, ["shape", "text(ab)"])
        XCTAssertEqual(behind.root.children.map(\.frame), [rect(190, 140, 20, 20), rect(190, 140, 20, 20)])
        let inFront = show(Text("ab").overlay(Color.red))
        XCTAssertEqual(inFront.summary, ["text(ab)", "shape"])
        let viewLayers = show(Text("ab").background { Text("x") }.overlay { Text("y") })
        XCTAssertEqual(viewLayers.summary, ["text(x)", "text(ab)", "text(y)"])
    }

    func testZIndexOrdersAContainersItems() {
        let shown = show(ZStack {
            Text("a").zIndex(1)
            Group { Text("b"); Text("c").zIndex(2) }
            ForEach(0..<1) { _ in Text("d").zIndex(-1) }
        })
        XCTAssertEqual(shown.summary, ["text(d)", "text(b)", "text(a)", "text(c)"])
    }

    // MARK: Effects

    func testAnEffectHoldsItsContentInAContainer() throws {
        let shown = show(HStack(spacing: 0) { Text("a"); Text("b") }.opacity(0.5))
        XCTAssertEqual(shown.summary, ["container[text(a), text(b)]"])
        let container = try XCTUnwrap(shown.root.children.first)
        XCTAssertEqual(container.frame, rect(190, 140, 20, 20))
        XCTAssertEqual(container.opacity, 0.5)
        // Children are placed in the container's coordinates.
        XCTAssertEqual(container.children.map(\.frame), [rect(0, 0, 10, 20), rect(10, 0, 10, 20)])
    }

    func testNestedEffectsNestTheirContainers() throws {
        let shown = show(Text("a").padding(10).opacity(0.5).padding(5).opacity(0.9))
        XCTAssertEqual(shown.summary, ["container[container[text(a)]]"])
        let outer = try XCTUnwrap(shown.root.children.first)
        let inner = try XCTUnwrap(outer.children.first)
        XCTAssertEqual(outer.frame, rect(180, 125, 40, 50))
        XCTAssertEqual(outer.opacity, 0.9)
        XCTAssertEqual(inner.frame, rect(5, 5, 30, 40))
        XCTAssertEqual(inner.opacity, 0.5)
        XCTAssertEqual(inner.children.first?.frame, rect(10, 10, 10, 20))
    }

    /// A shadow is cast by each thing drawn under it, each by its own
    /// element, as on a Mac without `compositingGroup()`. It holds nothing
    /// itself, and an effect's container under it passes it on.
    func testAShadowIsCastByEveryLeafUnderIt() throws {
        let shadow = PlatformShadow(color: PlatformColor(red: 0, green: 0, blue: 0, alpha: 1), radius: 4,
                                    offset: CGSize(width: 1, height: 2))
        let shown = show(HStack(spacing: 0) {
            VStack(spacing: 0) { Text("a"); Color.red.frame(width: 10, height: 10) }
                .background(Color.blue)
                .opacity(0.5)
                .shadow(color: .black, radius: 4, x: 1, y: 2)
            Text("b")
        })
        XCTAssertEqual(shown.summary, ["container[shape, text(a), shape]", "text(b)"])
        let container = try XCTUnwrap(shown.root.children.first)
        XCTAssertNil(container.shadow, "the effect's container is no leaf")
        XCTAssertEqual(container.children.map(\.shadow), [shadow, shadow, shadow])
        XCTAssertNil(shown.root.children.last?.shadow, "outside the modifier, none")

        // Apple's default: black at a third of opacity, in linear sRGB.
        let plain = show(Text("a").shadow(radius: 3))
        let cast = try XCTUnwrap(plain.root.children.first?.shadow)
        XCTAssertEqual(cast.radius, 3)
        XCTAssertEqual(cast.offset, .zero)
        XCTAssertEqual(cast.color.alpha, 0.33, accuracy: 0.001)
        XCTAssertEqual(cast.color.red, 0)
    }

    private struct Shadowing: View {
        @State private var isOn = true
        let capture: Capture<Bool>

        var body: some View {
            capture.binding = $isOn
            return Text("a").shadow(color: .black, radius: isOn ? 2 : 0)
        }
    }

    func testAShadowFollowsItsModifier() throws {
        let capture = Capture<Bool>()
        let shown = show(Shadowing(capture: capture))
        let text = try XCTUnwrap(shown.root.children.first)
        XCTAssertEqual(text.shadow?.radius, 2)
        capture.binding?.wrappedValue = false
        shown.host.update()
        XCTAssertTrue(shown.root.children.first === text, "the element is kept")
        XCTAssertEqual(text.shadow?.radius, 0)
    }

    /// With no animation yet a transition changes nothing shown: the view is
    /// there or not at once, and no element stands for the transition.
    func testATransitionIsKeptAndShowsNothing() {
        let shown = show(VStack(spacing: 0) {
            Text("a").transition(.opacity)
            Text("b").transition(.asymmetric(insertion: .move(edge: .leading), removal: .scale.combined(with: .opacity)))
            Text("c").transition(.slide.animation(.default))
        })
        XCTAssertEqual(shown.summary, ["text(a)", "text(b)", "text(c)"])
    }

    func testClipScaleRotationHiddenAndHitTesting() throws {
        let clipped = show(Color.red.frame(width: 20, height: 10).clipShape(Rectangle()))
        let clip = try XCTUnwrap(clipped.root.children.first)
        XCTAssertEqual(clipped.summary, ["container[shape]"])
        XCTAssertEqual(clip.clip?.elements.count, 5)

        // Scaling by 2 about the centre of a 20 by 10 box moves its corner by (-10, -5).
        let scaled = show(Color.red.frame(width: 20, height: 10).scaleEffect(2))
        XCTAssertEqual(scaled.root.children.first?.transform, PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: -10, ty: -5))

        // A quarter turn clockwise about the top-leading corner.
        let turned = show(Color.red.frame(width: 20, height: 10).rotationEffect(.degrees(90), anchor: .topLeading))
        let transform = try XCTUnwrap(turned.root.children.first?.transform)
        XCTAssertEqual(transform.a, 0, accuracy: 1e-12)
        XCTAssertEqual(transform.b, 1, accuracy: 1e-12)
        XCTAssertEqual(transform.c, -1, accuracy: 1e-12)
        XCTAssertEqual(transform.d, 0, accuracy: 1e-12)
        XCTAssertEqual(transform.tx, 0, accuracy: 1e-12)
        XCTAssertEqual(transform.ty, 0, accuracy: 1e-12)

        let hidden = show(Text("a").hidden())
        XCTAssertEqual(hidden.root.children.first?.isHidden, true)
        let passive = show(Text("a").allowsHitTesting(false))
        XCTAssertEqual(passive.root.children.first?.isHitTestable, false)
    }

    // MARK: Changes

    private struct Toggling: View {
        @State private var isOn = false
        let capture: Capture<Bool>

        var body: some View {
            capture.binding = $isOn
            return VStack(spacing: 0) {
                Text(isOn ? "on" : "off")
                if isOn { Text("extra") }
                Text("last")
            }
        }
    }

    func testAnUpdateKeepsElementsAndChangesWhatTheyShow() throws {
        let capture = Capture<Bool>()
        let shown = show(Toggling(capture: capture))
        XCTAssertEqual(shown.summary, ["text(off)", "text(last)"])
        let first = try XCTUnwrap(shown.root.children.first), last = try XCTUnwrap(shown.root.children.last)

        capture.binding?.wrappedValue = true
        shown.host.update()
        XCTAssertEqual(shown.summary, ["text(on)", "text(extra)", "text(last)"])
        XCTAssertTrue(shown.root.children.first === first, "the text keeps its element")
        XCTAssertTrue(shown.root.children.last === last)
        // Three lines, 60 high, centred; the stack is as wide as "extra",
        // 50, and "last" is centred in it.
        XCTAssertEqual(last.frame, rect(180, 160, 40, 20))

        capture.binding?.wrappedValue = false
        shown.host.update()
        XCTAssertEqual(shown.summary, ["text(off)", "text(last)"])
        XCTAssertTrue(shown.root.children.last === last)
    }

    private struct Ordered: View {
        var order: [Int]
        var body: some View {
            VStack(spacing: 0) { ForEach(order, id: \.self) { Text("\($0)") } }
        }
    }

    func testReorderingMovesElementsWithoutRemakingThem() {
        let shown = show(Ordered(order: [1, 2, 3]))
        let before = shown.root.children
        shown.host.setRoot(Ordered(order: [3, 1, 2]))
        shown.host.update()
        XCTAssertEqual(shown.summary, ["text(3)", "text(1)", "text(2)"])
        XCTAssertTrue(shown.root.children[0] === before[2])
        XCTAssertTrue(shown.root.children[1] === before[0])
        XCTAssertTrue(shown.root.children[2] === before[1])
        XCTAssertEqual(shown.root.children.map(\.frame.minY), [120, 140, 160])
    }

    func testResizingTheHostMovesTheElements() {
        let shown = show(Text("ab"))
        shown.host.size = CGSize(width: 100, height: 100)
        shown.host.update()
        XCTAssertEqual(shown.root.children.first?.frame, rect(40, 40, 20, 20))
    }

    // MARK: Whole pixels

    /// Layout is not rounded; what is drawn is, each edge to the nearest
    /// pixel, so that a shape 30 high covers 30 rows wherever it is.
    func testAShapeBetweenPixelsIsDrawnOnWholePixels() {
        let shown = show(Rectangle().frame(width: 30, height: 30), width: 101, height: 101)
        XCTAssertEqual(shown.root.children.first?.frame, rect(36, 36, 30, 30), "a half goes to the next pixel")
        shown.host.size = CGSize(width: 100.5, height: 100.5)
        shown.host.update()
        XCTAssertEqual(shown.root.children.first?.frame, rect(35, 35, 30, 30))
        // Shapes that meet between pixels still meet.
        let stack = show(VStack(spacing: 0) {
            Rectangle().frame(width: 10, height: 10.4)
            Rectangle().frame(width: 10, height: 10.2)
        }, width: 10, height: 20.6)
        XCTAssertEqual(stack.root.children.map(\.frame), [rect(0, 0, 10, 10), rect(0, 10, 10, 11)])
    }

    /// At two pixels to a point, halves are whole pixels.
    func testTheGridIsTheDisplays() {
        let shown = show(Rectangle().frame(width: 30, height: 30), width: 100, height: 100)
        shown.host.environment.displayScale = 2
        shown.host.size = CGSize(width: 101, height: 100.5)
        shown.host.update()
        XCTAssertEqual(shown.root.children.first?.frame, rect(35.5, 35.5, 30, 30))
    }

    /// What is in a container is rounded where it is in the host, not in the
    /// container, and keeps its place in it.
    func testContentOfAContainerBetweenPixelsIsOnThePixels() throws {
        let shown = show(Rectangle().frame(width: 30, height: 30).padding(0.25).opacity(0.5), width: 101, height: 101)
        let container = try XCTUnwrap(shown.root.children.first)
        XCTAssertEqual(container.frame, rect(35, 35, 31, 31))
        XCTAssertEqual(container.children.first?.frame, rect(1, 1, 30, 30))
    }

    /// Text has a size in whole pixels, so that it is not wrapped or cut off
    /// by where it is.
    func testTextIsMeasuredInWholePixels() {
        let shown = show(Text("abc").font(.system(size: 9.1)), width: 101, height: 101)
        // 27.3 by 18.2, measured.
        XCTAssertEqual(shown.root.children.first?.frame, rect(37, 41, 28, 19))
    }

    func testAnotherRootElementTakesTheContent() {
        let shown = show(Text("ab"))
        let element = shown.root.children.first
        let other = shown.platform.makeContainer() as! HeadlessElement
        shown.host.rootElement = other
        shown.host.update()
        XCTAssertTrue(shown.root.children.isEmpty)
        XCTAssertTrue(other.children.first === element)
    }

    // MARK: Measuring with the platform

    func testTextOfDifferentSizesMeetsOnItsBaselines() {
        // "a" is 10 by 20 with its baseline at 15; "b", in a 20-point font,
        // is 20 by 40 with its baseline at 30. The stack is 40 high.
        let shown = show(HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("a")
            Text("b").font(.system(size: 20))
        })
        XCTAssertEqual(shown.root.children.map(\.frame), [rect(185, 145, 10, 20), rect(195, 130, 20, 40)])
    }

    func testWrappedTextIsMeasuredAsItIsDrawn() {
        // Ten characters in 50 points: two lines.
        let shown = show(Text("aaaaabbbbb").frame(width: 50))
        XCTAssertEqual(shown.root.children.first?.frame, rect(175, 130, 50, 40))
    }
}
