import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// help, onHover and the accessibility modifiers on the headless platform.
// Hosts are 400 by 300 and centre their content; a character is 10 points
// wide and a line 20 high (see ElementTestSupport).

private final class FlagBox {
    var binding: Binding<Bool>?
}

@MainActor
final class HelpAndHoverElementTests: XCTestCase {
    private struct Tipped: View {
        var tip: String
        var body: some View { Text("x").help(tip) }
    }

    func testHelpIsTheTooltipOfAContainerAroundTheContent() throws {
        let shown = elementsShow(Tipped(tip: "Save the file"))
        XCTAssertEqual(shown.summary, ["container[text(x)]"])
        let container = try XCTUnwrap(shown.root.children.first)
        XCTAssertEqual(container.frame, elementRect(195, 140, 10, 20))
        XCTAssertEqual(container.tooltip, "Save the file")
        // Help text is also the content's accessibility hint.
        XCTAssertEqual(container.accessibility.hint, "Save the file")

        shown.show(Tipped(tip: "Save it elsewhere"))
        XCTAssertTrue(shown.root.children.first === container)
        XCTAssertEqual(container.tooltip, "Save it elsewhere")
        shown.show(Tipped(tip: ""))
        XCTAssertNil(container.tooltip, "empty help shows no tooltip")
    }

    private struct Hovered: View {
        var label: String
        let log: ElementLog
        var body: some View {
            Text("hi").padding(10).onHover { log.add("\(label) \($0)") }
        }
    }

    func testHoverCallsTheActionAsThePointerEntersAndLeaves() throws {
        let log = ElementLog()
        let shown = elementsShow(Hovered(label: "a", log: log), inWindow: true)
        let window = try XCTUnwrap(shown.window)
        XCTAssertEqual(shown.summary, ["container[text(hi)]"])
        let container = try XCTUnwrap(shown.root.children.first)
        // The text and its padding: 40 by 40.
        XCTAssertEqual(container.frame, elementRect(180, 130, 40, 40))
        XCTAssertTrue(container.tracksPointer)

        window.userPointerMove(to: CGPoint(x: 10, y: 10))
        XCTAssertEqual(log.take(), [])
        window.userPointerMove(to: CGPoint(x: 185, y: 135))
        XCTAssertEqual(log.take(), ["a true"])
        window.userPointerMove(to: CGPoint(x: 200, y: 150))
        XCTAssertEqual(log.take(), [], "moving inside is not entering again")

        // The handlers call the current action.
        shown.show(Hovered(label: "b", log: log))
        window.userPointerMove(to: CGPoint(x: 10, y: 10))
        XCTAssertEqual(log.take(), ["b false"])
    }

    func testHoverHandlesOnlyEnteringAndLeaving() throws {
        let log = ElementLog()
        let shown = elementsShow(Hovered(label: "a", log: log), inWindow: true)
        let window = try XCTUnwrap(shown.window)
        let container = try XCTUnwrap(shown.root.children.first)
        XCTAssertNil(container.input.pointerDown)
        XCTAssertNil(container.input.pointerUp)
        XCTAssertNil(container.input.pointerMoved)
        XCTAssertNil(container.input.scrolled)

        // A press on what is inside reaches it, and hovering still works.
        let text = try XCTUnwrap(shown.text("hi"))
        text.input.pointerDown = { _ in
            log.add("pressed")
            return true
        }
        XCTAssertTrue(window.userPointerDown(at: CGPoint(x: 200, y: 150)))
        window.userPointerUp(at: CGPoint(x: 200, y: 150))
        XCTAssertEqual(log.take(), ["a true", "pressed"])
    }
}

@MainActor
final class AccessibilityElementTests: XCTestCase {
    private func only(_ shown: ElementsShown) throws -> HeadlessElement {
        XCTAssertEqual(shown.root.children.count, 1, shown.root.describe())
        return try XCTUnwrap(shown.root.children.first)
    }

    // MARK: Defaults

    func testTextIsStaticTextLabelledWithItsString() throws {
        let shown = elementsShow(Text("hello"))
        XCTAssertEqual(try only(shown).accessibility, PlatformAccessibility(role: .text, label: "hello"))
    }

    func testImagesAreLabelledByTheirNameAndDecorativeOnesHidden() throws {
        let symbol = elementsShow(Image(systemName: "xmark.circle.fill"))
        XCTAssertEqual(try only(symbol).accessibility, PlatformAccessibility(role: .image, label: "xmark circle fill"))
        let bitmap = try XCTUnwrap(makeBitmap(width: 1, height: 1, bytes: [0, 0, 0, 255],
                                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)))
        let decorative = elementsShow(Image(decorative: bitmap, scale: 1))
        XCTAssertEqual(try only(decorative).accessibility, PlatformAccessibility(role: .image, isHidden: true))
        let labelled = elementsShow(Image(bitmap, scale: 1, label: Text("A dot")))
        XCTAssertEqual(try only(labelled).accessibility, PlatformAccessibility(role: .image, label: "A dot"))
    }

    func testShapesAndCanvasesAreHiddenUntilDescribed() throws {
        let circle = elementsShow(Circle().frame(width: 10, height: 10))
        XCTAssertTrue(try only(circle).accessibility.isHidden)
        let status = elementsShow(Circle().frame(width: 10, height: 10).accessibilityLabel("Online"))
        XCTAssertEqual(try only(status).accessibility, PlatformAccessibility(label: "Online"))
        let chart = elementsShow(Canvas { _, _ in }.frame(width: 10, height: 10).accessibilityLabel("Chart"))
        XCTAssertEqual(try only(chart).accessibility, PlatformAccessibility(role: .image, label: "Chart"))
        // As LAD's icons do.
        let icon = elementsShow(Canvas { _, _ in }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true))
        XCTAssertTrue(try only(icon).accessibility.isHidden)
    }

    // MARK: On a single leaf

    func testModifiersOnASingleLeafGoOnItsOwnElement() throws {
        let shown = elementsShow(Text("hello").padding(4)
            .accessibilityLabel("Greeting")
            .accessibilityValue("loud")
            .accessibilityHint("Says hello")
            .accessibilityIdentifier("greeting"), inWindow: true)
        XCTAssertEqual(shown.summary, ["text(hello)"], "no container")
        let text = try only(shown)
        XCTAssertEqual(text.accessibility, PlatformAccessibility(role: .text, label: "Greeting", value: "loud",
                                                                 hint: "Says hello", identifier: "greeting"))
        XCTAssertTrue(shown.window?.element(withIdentifier: "greeting") === text)
    }

    func testTheOuterModifierWins() throws {
        let shown = elementsShow(Text("a").accessibilityLabel("inner").padding().accessibilityLabel("outer"))
        XCTAssertEqual(try only(shown).accessibility.label, "outer")
    }

    func testTraitsBecomeRolesWhereThereAreRoles() throws {
        let header = elementsShow(Text("Title").accessibilityAddTraits(.isHeader))
        XCTAssertEqual(try only(header).accessibility.role, .header)
        let button = elementsShow(Image(systemName: "xmark").accessibilityAddTraits(.isButton))
        XCTAssertEqual(try only(button).accessibility.role, .button)
        let plain = elementsShow(Text("x").accessibilityRemoveTraits(.isStaticText))
        XCTAssertEqual(try only(plain).accessibility.role, AccessibilityRole.none)
        // Selected is a state, not a role: the role stays.
        let selected = elementsShow(Text("x").accessibilityAddTraits(.isSelected))
        XCTAssertEqual(try only(selected).accessibility.role, .text)
        XCTAssertTrue(try only(selected).accessibility.isSelected)
        // Removed further out than added: the inner addition is undone.
        let undone = elementsShow(Text("x").accessibilityAddTraits(.isButton).accessibilityRemoveTraits(.isButton))
        XCTAssertEqual(try only(undone).accessibility.role, .text)
        XCTAssertFalse(try only(undone).accessibility.isSelected)
        let unselected = elementsShow(Text("x").accessibilityAddTraits(.isSelected).accessibilityRemoveTraits(.isSelected))
        XCTAssertFalse(try only(unselected).accessibility.isSelected)
    }

    func testASelectedRowFollowsItsState() throws {
        // As LAD's part rows do: the trait is added only while selected.
        struct Row: View {
            @State var isCurrent = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isCurrent
                return HStack { Text("Steel"); Text("Brushed") }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        let capture = ControlCapture<Bool>()
        let shown = elementsShow(Row(capture: capture))
        let row = try only(shown)
        XCTAssertFalse(row.accessibility.isSelected)
        capture.binding?.wrappedValue = true
        shown.host.update()
        XCTAssertTrue(row.accessibility.isSelected)
        XCTAssertEqual(row.accessibility.label, "Steel, Brushed")
    }

    func testTheDefaultActionIsOfferedAndInvoked() throws {
        let log = ElementLog()
        let shown = elementsShow(Text("Open").accessibilityAction { log.add("open") })
        let text = try only(shown)
        XCTAssertTrue(text.accessibility.hasAction)
        XCTAssertTrue(text.userActivatesAccessibility())
        XCTAssertEqual(log.take(), ["open"])
        // A named action is a custom action, not the default one.
        let named = elementsShow(Text("Row").accessibilityAction(named: "Move earlier") { log.add("earlier") })
        XCTAssertFalse(try only(named).accessibility.hasAction)
        XCTAssertEqual(try only(named).accessibility.customActions, ["Move earlier"])
    }

    func testNamedActionsAreCustomActionsInTheOrderWritten() throws {
        // As LAD's request queue's drag handle has them.
        let log = ElementLog()
        let shown = elementsShow(Image(systemName: "line.3.horizontal")
            .accessibilityLabel("Reorder queued request")
            .accessibilityAction(named: Text("Move earlier")) { log.add("earlier") }
            .accessibilityAction(named: Text("Move later")) { log.add("later") }
            .accessibilityAction { log.add("default") })
        let handle = try only(shown)
        XCTAssertEqual(handle.accessibility.customActions, ["Move earlier", "Move later"])
        XCTAssertTrue(handle.accessibility.hasAction)
        XCTAssertTrue(handle.userPerformsAccessibilityAction(named: "Move later"))
        XCTAssertTrue(handle.userPerformsAccessibilityAction(named: "Move earlier"))
        XCTAssertTrue(handle.userActivatesAccessibility())
        XCTAssertEqual(log.take(), ["later", "earlier", "default"])
        XCTAssertFalse(handle.takesPresses, "the actions take no presses")

        // On a container, and the outer of two with one name wins in place.
        let container = elementsShow(HStack { Text("a"); Text("b") }
            .accessibilityAction(named: "Open") { log.add("inner open") }
            .accessibilityAction(named: "Close") { log.add("close") }
            .accessibilityAction(named: "Open") { log.add("outer open") })
        let group = try only(container)
        XCTAssertEqual(group.accessibility.customActions, ["Open", "Close"])
        XCTAssertTrue(group.userPerformsAccessibilityAction(named: "Open"))
        XCTAssertEqual(log.take(), ["outer open"])
    }

    func testANamedActionRunsTheCurrentHandler() throws {
        struct Counter: View {
            @State var count = 0
            let log: ElementLog
            var body: some View {
                Text("n\(count)").accessibilityAction(named: "Add") {
                    log.add("add at \(count)")
                    count += 1
                }
            }
        }
        let log = ElementLog()
        let shown = elementsShow(Counter(log: log))
        XCTAssertTrue(try only(shown).userPerformsAccessibilityAction(named: "Add"))
        shown.host.update()
        XCTAssertTrue(try only(shown).userPerformsAccessibilityAction(named: "Add"))
        XCTAssertEqual(log.take(), ["add at 0", "add at 1"])
    }

    // MARK: On several views

    func testSeveralViewsGetAContainerThatKeepsThem() throws {
        let shown = elementsShow(HStack(spacing: 0) { Text("a"); Text("b") }.accessibilityLabel("Pair"))
        XCTAssertEqual(shown.summary, ["container[text(a), text(b)]"])
        let container = try only(shown)
        XCTAssertEqual(container.frame, elementRect(190, 140, 20, 20))
        XCTAssertEqual(container.accessibility, PlatformAccessibility(role: .group, label: "Pair"))
        XCTAssertEqual(container.children.map(\.accessibility.label), ["a", "b"])
        XCTAssertEqual(container.children.map(\.accessibility.isHidden), [false, false])
    }

    func testContainKeepsTheChildrenInALabelledGroup() throws {
        // As LAD's request queue does.
        let shown = elementsShow(VStack { Text("one"); Text("two") }
            .accessibilityElement(children: .contain).accessibilityLabel("Queued requests"))
        let container = try only(shown)
        XCTAssertEqual(container.accessibility, PlatformAccessibility(role: .group, label: "Queued requests"))
        XCTAssertEqual(container.children.map(\.accessibility.isHidden), [false, false])
    }

    func testCombineJoinsTheChildrensLabelsAndStandsForThem() throws {
        let shown = elementsShow(HStack(spacing: 0) {
            Text("Width")
            Text("10 mm").accessibilityValue("ten")
            Circle().frame(width: 5, height: 5)
        }
        .accessibilityElement(children: .combine))
        let container = try only(shown)
        XCTAssertEqual(container.accessibility,
                       PlatformAccessibility(label: "Width, 10 mm", value: "ten", standsForChildren: true))
        // The platform keeps them from assistive technology; their own
        // accessibility is left as it is.
        XCTAssertEqual(container.children.map(\.accessibility.isHidden), [false, false, true])

        // A label of its own wins over the combined one.
        let labelled = elementsShow(HStack { Text("Width"); Text("10 mm") }
            .accessibilityElement(children: .combine).accessibilityLabel("Size"))
        XCTAssertEqual(try only(labelled).accessibility.label, "Size")
    }

    func testIgnoreStandsForTheChildrenAndKeepsTheModifiersLabel() throws {
        let shown = elementsShow(HStack { Text("-"); Text("+") }
            .accessibilityElement(children: .ignore).accessibilityLabel("Speed"))
        let container = try only(shown)
        XCTAssertEqual(container.accessibility, PlatformAccessibility(label: "Speed", standsForChildren: true))
        // On a single leaf, ignoring its children leaves it no label of its own.
        let leaf = elementsShow(Text("x").accessibilityElement())
        XCTAssertEqual(try only(leaf).accessibility, PlatformAccessibility(standsForChildren: true))
        // Containing keeps the children visible.
        let contained = elementsShow(HStack { Text("-"); Text("+") }.accessibilityElement(children: .contain))
        XCTAssertFalse(try only(contained).accessibility.standsForChildren)
    }

    func testHiddenAndActionsOnAContainer() throws {
        let hidden = elementsShow(HStack { Text("a"); Text("b") }.accessibilityHidden(true))
        XCTAssertTrue(try only(hidden).accessibility.isHidden)

        let log = ElementLog()
        let acting = elementsShow(HStack { Text("a"); Text("b") }.accessibilityAction { log.add("acted") })
        let container = try only(acting)
        XCTAssertTrue(container.accessibility.hasAction)
        XCTAssertTrue(container.userActivatesAccessibility())
        XCTAssertEqual(log.take(), ["acted"])
    }

    func testAModifierAroundAnElementOfAnotherKindGetsAContainer() throws {
        let shown = elementsShow(ScrollView { Text("a") }.accessibilityIdentifier("list"), width: 100, height: 100)
        let container = try only(shown)
        XCTAssertEqual(container.kind, .container)
        XCTAssertEqual(container.accessibility.identifier, "list")
        XCTAssertTrue(container.children.first is HeadlessScrollElement)
    }

    // MARK: Changes

    private struct Switching: View {
        @State private var two = false
        let box: FlagBox
        var body: some View {
            box.binding = $two
            return Group {
                if two {
                    Text("a")
                    Text("b")
                } else {
                    Text("a")
                }
            }
            .accessibilityLabel("L")
        }
    }

    func testTheElementFollowsTheContentBetweenOneLeafAndSeveral() throws {
        let box = FlagBox()
        let shown = elementsShow(Switching(box: box))
        XCTAssertEqual(shown.summary, ["text(a)"])
        XCTAssertEqual(try only(shown).accessibility.label, "L")

        box.binding?.wrappedValue = true
        shown.host.update()
        XCTAssertEqual(shown.summary, ["container[text(a), text(b)]"])
        let container = try only(shown)
        XCTAssertEqual(container.accessibility.label, "L")
        XCTAssertEqual(container.children.map(\.accessibility.label), ["a", "b"])

        box.binding?.wrappedValue = false
        shown.host.update()
        XCTAssertEqual(shown.summary, ["text(a)"])
        XCTAssertEqual(try only(shown).accessibility.label, "L")
        XCTAssertNil(container.parent, "the container left the tree")

        box.binding?.wrappedValue = true
        shown.host.update()
        XCTAssertEqual(shown.summary, ["container[text(a), text(b)]"])
    }
}
