import Observation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// SwiftUI in an AppKit window, and AppKit views inside SwiftUI, on the
// headless platform. With the factors set below and a 10-point font, a
// character is 10 points wide and a line 20 high. Windows have 400 by 300
// points of content.

/// A view that counts what its representable does to it.
private final class ProbeView: NSView {
    var updates = 0
    var label = ""
    var intrinsic = NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    override var intrinsicContentSize: NSSize { intrinsic }
}

private final class ProbeLog {
    var made = 0
    var dismantled = 0
    var view: ProbeView?
}

private struct Probe: NSViewRepresentable {
    var label = ""
    var intrinsic: NSSize?
    var fits: CGSize?
    let log: ProbeLog

    func makeNSView(context: Context) -> ProbeView {
        log.made += 1
        let view = ProbeView(frame: .zero)
        if let intrinsic { view.intrinsic = intrinsic }
        log.view = view
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.updates += 1
        nsView.label = label
    }

    static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) {
        nsView.label = "dismantled"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProbeView, context: Context) -> CGSize? { fits }
}

private final class Capture<Value> {
    var binding: Binding<Value>?
}

/// A representable whose view holds a hosting view of its own, as a split
/// view made in AppKit does.
private struct Nesting<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero), pane = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let hosting = NSHostingView(rootView: content)
        hosting.frame = pane.bounds
        pane.addSubview(hosting)
        view.addSubview(pane)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor private final class Counter {
    var bodies = 0
}

private struct LocaleText: View {
    @Environment(\.locale) private var locale
    @Environment(\.isEnabled) private var isEnabled
    let counter: Counter

    var body: some View {
        let _ = counter.bodies += 1
        Text("\(locale.identifier) \(isEnabled ? "on" : "off")")
    }
}

@Observable
private final class SplitModel {
    var fraction = 0.75
    var unread = 0
}

/// A representable whose update reads a model its parent does not.
private struct ObservingProbe: NSViewRepresentable {
    let model: SplitModel
    let log: ProbeLog

    func makeNSView(context: Context) -> ProbeView {
        log.made += 1
        let view = ProbeView(frame: .zero)
        log.view = view
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.updates += 1
        nsView.label = "\(model.fraction)"
    }
}

@MainActor
final class HostingTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        return platform
    }

    /// A shown window whose content view hosts `view`, after one pass.
    private func host<V: View>(_ view: V) -> (window: NSWindow, hosting: NSHostingView<some View>, content: HeadlessElement) {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let element = hosting._platformElement as! HeadlessElement
        // The hosted element is the view's first child: it holds SwiftUI's elements.
        return (window, hosting, element.children[0])
    }

    private func describe(_ element: HeadlessElement) -> String {
        switch element {
        case let text as HeadlessTextElement: return "text(\(text.string))"
        case is HeadlessShapeElement: return "shape"
        default: return "\(element.kindName)[\(element.children.map(describe).joined(separator: ", "))]"
        }
    }

    // MARK: SwiftUI in a window

    /// A hosting view inside a representable's view continues the view tree
    /// around the representable: its content has that environment, and hears
    /// of its changes, but not of an update that leaves it as it was.
    func testAHostingViewInsideARepresentablesViewHasItsEnvironment() throws {
        struct Root: View {
            @State var identifier = "de_DE"
            @State var isOff = false
            @State var unread = 0
            let counter: Counter
            let capture: (Binding<String>, Binding<Bool>, Binding<Int>) -> Void
            var body: some View {
                let _ = capture($identifier, $isOff, $unread)
                VStack {
                    Text("\(unread)")
                    Nesting(content: LocaleText(counter: counter)).disabled(isOff).tint(Color(red: 0.5, green: 0.2, blue: 0.9))
                }.environment(\.locale, Locale(identifier: identifier))
            }
        }
        _ = install()
        let counter = Counter()
        var bindings: (Binding<String>, Binding<Bool>, Binding<Int>)?
        let (window, hosting, _) = host(Root(counter: counter) { bindings = ($0, $1, $2) })
        func shown(_ string: String) -> Bool {
            hosting.layoutSubtreeIfNeeded()
            return (window._platformWindow as! HeadlessWindow).firstElement { ($0 as? HeadlessTextElement)?.string == string } != nil
        }
        XCTAssertTrue(shown("de_DE on"))
        bindings?.0.wrappedValue = "fr_FR"
        XCTAssertTrue(shown("fr_FR on"))
        bindings?.1.wrappedValue = true
        XCTAssertTrue(shown("fr_FR off"))
        let bodies = counter.bodies
        bindings?.2.wrappedValue = 7
        XCTAssertTrue(shown("7"))
        XCTAssertEqual(counter.bodies, bodies, "nothing new for the nested content")
    }

    func testAHostingViewShowsItsContentInTheWindow() throws {
        _ = install()
        let shown = host(Text("hello"))
        // The hosted element fills the hosting view, which fills the window.
        XCTAssertEqual(shown.content.frame, CGRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertEqual(shown.content.children.map(describe), ["text(hello)"])
        XCTAssertEqual(shown.content.children.first?.frame, CGRect(x: 175, y: 140, width: 50, height: 20))
        XCTAssertTrue((shown.window._platformWindow as! HeadlessWindow).rootElement.subtree.contains { $0 === shown.content })
    }

    func testResizingTheWindowLaysTheContentOutAgain() {
        _ = install()
        let shown = host(Text("ab"))
        shown.window.setContentSize(NSSize(width: 200, height: 100))
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(shown.content.frame.size, CGSize(width: 200, height: 100))
        XCTAssertEqual(shown.content.children.first?.frame, CGRect(x: 90, y: 40, width: 20, height: 20))
    }

    private struct Counting: View {
        @State private var count = 0
        let capture: Capture<Int>
        var body: some View {
            capture.binding = $count
            return Text("n\(count)")
        }
    }

    func testAStateChangeAsksTheViewForLayoutAndThePassShowsIt() {
        _ = install()
        let capture = Capture<Int>()
        let shown = host(Counting(capture: capture))
        XCTAssertEqual(shown.content.children.map(describe), ["text(n0)"])
        XCTAssertFalse(shown.hosting.needsLayout)
        capture.binding?.wrappedValue = 7
        XCTAssertTrue(shown.hosting.needsLayout, "the change is picked up by AppKit's next display pass")
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(shown.content.children.map(describe), ["text(n7)"])
    }

    func testTheColourSchemeFollowsTheWindowsAppearance() throws {
        _ = install()
        let shown = host(Text("a"))
        let light = try XCTUnwrap(shown.content.children.first as? HeadlessTextElement)
        XCTAssertEqual(light.runs[0].color, PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.85))
        shown.window.appearance = NSAppearance(named: .darkAqua)
        shown.hosting.layoutSubtreeIfNeeded()
        let dark = try XCTUnwrap(shown.content.children.first as? HeadlessTextElement)
        XCTAssertEqual(dark.runs[0].color, PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    }

    private struct Schemed: View {
        @State private var scheme: ColorScheme? = .dark
        let capture: Capture<ColorScheme?>
        var body: some View {
            capture.binding = $scheme
            return Text("a").preferredColorScheme(scheme)
        }
    }

    func testAPreferredColourSchemeSetsTheWindowsAppearanceAndTheme() throws {
        // As LAD's help window has it: the hosting view inside a plain
        // content view, in a window with no appearance of its own.
        _ = install()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let capture = Capture<ColorScheme?>()
        let hosting = NSHostingView(rootView: Schemed(capture: capture).font(.system(size: 10)))
        hosting.frame = container.bounds
        container.addSubview(hosting)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let platformWindow = try XCTUnwrap(window._platformWindow as? HeadlessWindow)
        let content = (hosting._platformElement as! HeadlessElement).children[0]

        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(platformWindow.theme, .dark)
        // The content sees the scheme it asked for.
        let text = try XCTUnwrap(content.children.first as? HeadlessTextElement)
        XCTAssertEqual(text.runs[0].color, PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85))

        capture.binding?.wrappedValue = .light
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.appearance?.name, .aqua)
        XCTAssertEqual(platformWindow.theme, .light)

        // With no preference the window gets back the appearance it had.
        capture.binding?.wrappedValue = nil
        hosting.layoutSubtreeIfNeeded()
        XCTAssertNil(window.appearance)
        XCTAssertEqual(platformWindow.theme, .system)
    }

    func testAHostingViewWithNoPreferenceLeavesTheWindowAlone() throws {
        _ = install()
        let shown = host(Text("a"))
        shown.window.appearance = NSAppearance(named: .darkAqua)
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(shown.window.appearance?.name, .darkAqua, "the app's own appearance stays")
        shown.window.appearance = nil
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertNil(shown.window.appearance)
    }

    func testAHostingViewsSizesComeFromItsContent() {
        _ = install()
        let hosting = NSHostingView(rootView: Text("hello").font(.system(size: 10)).padding(5))
        XCTAssertEqual(hosting.fittingSize, NSSize(width: 60, height: 30))
        XCTAssertEqual(hosting.intrinsicContentSize, NSSize(width: 60, height: 30))
        hosting.sizingOptions = []
        XCTAssertEqual(hosting.intrinsicContentSize.width, NSView.noIntrinsicMetric)
    }

    // MARK: Keyboard shortcuts

    private final class Presses {
        var greet = 0, cancel = 0, save = 0, off = 0
    }

    func testAKeyPerformsTheButtonWithThatShortcut() {
        _ = install()
        let presses = Presses()
        let shown = host(VStack {
            Button("Greet") { presses.greet += 1 }.keyboardShortcut(.defaultAction)
            Button("Cancel") { presses.cancel += 1 }.keyboardShortcut(.cancelAction)
            Button("Save") { presses.save += 1 }.keyboardShortcut("s", modifiers: .command)
            Button("Off") { presses.off += 1 }.keyboardShortcut("d", modifiers: .command).disabled(true)
        })
        let window = shown.window._platformWindow as! HeadlessWindow
        // Return and Escape are the default and the cancel action's keys.
        XCTAssertTrue(window.userPressesKey(0x0D))
        XCTAssertEqual(presses.greet, 1)
        XCTAssertTrue(window.userPressesKey(0x1B))
        XCTAssertEqual(presses.cancel, 1)
        // Command is Control here.
        XCTAssertTrue(window.userPressesKey(0x53, characters: "s", modifiers: .control))
        XCTAssertEqual(presses.save, 1)
        // The same key without the modifier is nobody's, and so is a
        // disabled button's shortcut.
        XCTAssertFalse(window.userPressesKey(0x53, characters: "s", modifiers: []))
        XCTAssertFalse(window.userPressesKey(0x44, characters: "d", modifiers: .control))
        XCTAssertEqual([presses.greet, presses.cancel, presses.save, presses.off], [1, 1, 1, 0])
    }

    private struct SheetPresenter: View {
        let presses: Presses
        let capture: Capture<Bool>
        @State private var isShown = false
        var body: some View {
            capture.binding = $isShown
            return Button("Greet") { presses.greet += 1 }
                .keyboardShortcut(.defaultAction)
                .sheet(isPresented: $isShown) {
                    Button("Cancel") { presses.cancel += 1 }.keyboardShortcut(.cancelAction)
                }
        }
    }

    func testAShownSheetAnswersShortcutsAndKeepsThemFromWhatIsUnderIt() throws {
        let platform = install()
        let presses = Presses()
        let capture = Capture<Bool>()
        let shown = host(SheetPresenter(presses: presses, capture: capture))
        let window = shown.window._platformWindow as! HeadlessWindow

        try XCTUnwrap(capture.binding).wrappedValue = true
        shown.hosting.layoutSubtreeIfNeeded()
        // A presentation is shown from the platform's queue, just after the pass.
        platform.simulateLoopTurn()
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertNotNil(window.currentSheet, "the sheet is up")

        // The sheet's own shortcut is performed.
        XCTAssertTrue(window.userPressesKey(0x1B))
        XCTAssertEqual(presses.cancel, 1)
        // The default button under the sheet is out of reach while it is up.
        window.userPressesKey(0x0D)
        XCTAssertEqual(presses.greet, 0)
    }

    private struct SheetWithProbe: View {
        let log: ProbeLog
        let capture: Capture<Bool>
        @State private var isShown = false
        var body: some View {
            capture.binding = $isShown
            return Text("under").sheet(isPresented: $isShown) {
                Probe(label: "in the sheet", log: log).frame(width: 80, height: 40)
            }
        }
    }

    func testAnAppKitViewInsideASheetIsShownInTheSheet() throws {
        let platform = install()
        let log = ProbeLog(), capture = Capture<Bool>()
        let shown = host(SheetWithProbe(log: log, capture: capture))
        let window = shown.window._platformWindow as! HeadlessWindow

        try XCTUnwrap(capture.binding).wrappedValue = true
        shown.hosting.layoutSubtreeIfNeeded()
        platform.simulateLoopTurn()
        // The view has its element now, and the next pass places it.
        shown.hosting.layoutSubtreeIfNeeded()
        let sheet = try XCTUnwrap(window.currentSheet)
        XCTAssertEqual(sheet.size, CGSize(width: 80, height: 40))
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.label, "in the sheet")
        let element = try XCTUnwrap(view._platformElement as? HeadlessElement)
        XCTAssertTrue(sheet.content.subtree.contains { $0 === element }, "the view's element is in the sheet")
        XCTAssertEqual(element.frame.size, CGSize(width: 80, height: 40))

        capture.binding?.wrappedValue = false
        shown.hosting.layoutSubtreeIfNeeded()
        platform.simulateLoopTurn()
        XCTAssertNil(window.currentSheet)
        XCTAssertEqual(view.label, "dismantled")
    }

    private struct SheetWithScrollView: View {
        let log: ProbeLog
        let capture: Capture<Bool>
        @State private var isShown = false
        var body: some View {
            capture.binding = $isShown
            return Text("under").sheet(isPresented: $isShown) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<10, id: \.self) { Text("row\($0)").frame(maxWidth: .infinity).frame(height: 30) }
                    }
                        .background(Probe(label: "in the scroll view", log: log))
                }
                .frame(width: 80, height: 100)
            }
        }
    }

    /// A sheet's content is built before its view exists; when the view
    /// comes, its scroll views become `NSScrollView`s in it.
    func testAScrollViewInsideASheetIsAnNSScrollViewInTheSheet() throws {
        let platform = install()
        let log = ProbeLog(), capture = Capture<Bool>()
        let shown = host(SheetWithScrollView(log: log, capture: capture))
        let window = shown.window._platformWindow as! HeadlessWindow

        try XCTUnwrap(capture.binding).wrappedValue = true
        shown.hosting.layoutSubtreeIfNeeded()
        platform.simulateLoopTurn()
        shown.hosting.layoutSubtreeIfNeeded()
        let sheet = try XCTUnwrap(window.currentSheet)
        let view = try XCTUnwrap(log.view)
        let scroll = try XCTUnwrap(view.enclosingScrollView, "the representable is inside an NSScrollView")
        XCTAssertTrue(scroll.superview is _PresentedContentView, "which is in the sheet's view")
        XCTAssertTrue(view.superview === scroll.documentView)
        XCTAssertEqual(scroll.frame, NSRect(x: 0, y: 0, width: 80, height: 100))
        XCTAssertEqual(scroll.documentView?.frame, NSRect(x: 0, y: 0, width: 80, height: 300))
        // On the platform: the scroll view's element and the view's are in
        // the sheet, and the only scroll element is AppKit's.
        let scrollElement = try XCTUnwrap(scroll._platformElement as? HeadlessElement)
        let element = try XCTUnwrap(view._platformElement as? HeadlessElement)
        XCTAssertTrue(sheet.content.subtree.contains { $0 === scrollElement })
        XCTAssertTrue(scrollElement.subtree.contains { $0 === element })
        XCTAssertEqual(sheet.content.subtree.filter { $0 is HeadlessScrollElement }.count, 1)
    }

    // MARK: AppKit views inside SwiftUI

    func testARepresentablesViewIsASubviewPlacedAmongSwiftUIsElements() throws {
        _ = install()
        let log = ProbeLog()
        let shown = host(ZStack {
            Color.red
            Probe(log: log).frame(width: 100, height: 50)
            Text("top")
        })
        let view = try XCTUnwrap(log.view)
        // AppKit's side: a subview of the hosting view, with the frame layout gave it.
        XCTAssertTrue(view.superview === shown.hosting)
        XCTAssertEqual(view.frame, NSRect(x: 150, y: 125, width: 100, height: 50))
        XCTAssertTrue(shown.hosting.hitTest(NSPoint(x: 200, y: 150)) === view)
        // The platform's side: its element between the colour and the text.
        XCTAssertEqual(shown.content.children.count, 3)
        XCTAssertTrue(shown.content.children[0] is HeadlessShapeElement)
        XCTAssertTrue(shown.content.children[1] === view._platformElement)
        XCTAssertEqual(shown.content.children[1].frame, CGRect(x: 150, y: 125, width: 100, height: 50))
        XCTAssertEqual(describe(shown.content.children[2]), "text(top)")
        XCTAssertEqual(log.made, 1)
        XCTAssertEqual(view.updates, 1)
    }

    func testAnEffectAroundARepresentableAppliesToItsView() throws {
        _ = install()
        let log = ProbeLog()
        let shown = host(Probe(log: log).frame(width: 100, height: 50).opacity(0.5))
        let view = try XCTUnwrap(log.view)
        let container = try XCTUnwrap(shown.content.children.first)
        XCTAssertEqual(container.opacity, 0.5)
        XCTAssertEqual(container.frame, CGRect(x: 150, y: 125, width: 100, height: 50))
        // The view's element is inside the effect's container, in its coordinates...
        XCTAssertTrue(container.children.first === view._platformElement)
        XCTAssertEqual(container.children.first?.frame, CGRect(x: 0, y: 0, width: 100, height: 50))
        // ...while the view's frame is still in the hosting view's.
        XCTAssertEqual(view.frame, NSRect(x: 150, y: 125, width: 100, height: 50))
    }

    func testARepresentableIsSizedByItselfOrByItsView() throws {
        _ = install()
        let log = ProbeLog()
        // No intrinsic size: the view takes what it is offered.
        _ = host(Probe(log: log))
        XCTAssertEqual(log.view?.frame, NSRect(x: 0, y: 0, width: 400, height: 300))
        // An intrinsic height: that height, the offered width.
        _ = install()
        _ = host(Probe(intrinsic: NSSize(width: NSView.noIntrinsicMetric, height: 40), log: log))
        XCTAssertEqual(log.view?.frame, NSRect(x: 0, y: 130, width: 400, height: 40))
        // The representable's own answer wins.
        _ = install()
        _ = host(Probe(intrinsic: NSSize(width: 10, height: 10), fits: CGSize(width: 80, height: 60), log: log))
        XCTAssertEqual(log.view?.frame, NSRect(x: 160, y: 120, width: 80, height: 60))
    }

    private struct Switching: View {
        @State private var label = "one"
        @State private var isShown = true
        let log: ProbeLog
        let labelCapture: Capture<String>
        let shownCapture: Capture<Bool>

        var body: some View {
            labelCapture.binding = $label
            shownCapture.binding = $isShown
            return VStack(spacing: 0) {
                Text("fixed")
                if isShown { Probe(label: label, log: log).frame(width: 50, height: 20) }
            }
        }
    }

    func testARepresentableIsUpdatedAndDismantled() throws {
        _ = install()
        let log = ProbeLog()
        let labelCapture = Capture<String>(), shownCapture = Capture<Bool>()
        let shown = host(Switching(log: log, labelCapture: labelCapture, shownCapture: shownCapture))
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.label, "one")
        XCTAssertEqual(shown.content.children.count, 2)

        labelCapture.binding?.wrappedValue = "two"
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.label, "two")
        XCTAssertEqual(log.made, 1, "the view is made once")

        shownCapture.binding?.wrappedValue = false
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.label, "dismantled")
        XCTAssertNil(view.superview)
        XCTAssertEqual(shown.content.children.map(describe), ["text(fixed)"])
    }

    /// LAD's sidebar split view: `updateNSView` reads an `@Observable`
    /// model that no `body` reads, and a change to it updates the view.
    func testARepresentableIsUpdatedWhenAModelItsUpdateReadChanges() throws {
        _ = install()
        let model = SplitModel()
        let log = ProbeLog()
        let shown = host(ObservingProbe(model: model, log: log))
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.label, "0.75")
        let updates = view.updates

        model.fraction = 0.4
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.label, "0.4")
        XCTAssertEqual(view.updates, updates + 1)
        XCTAssertEqual(log.made, 1)

        model.unread = 1
        shown.hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.updates, updates + 1, "a change to what it did not read leaves it alone")
    }

    func testARepresentableFollowsItsHostingViewIntoAWindow() throws {
        _ = install()
        let log = ProbeLog()
        // Hosted in a view that is in no window: the AppKit view has no element yet.
        let hosting = NSHostingView(rootView: Probe(log: log).frame(width: 100, height: 50))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        hosting.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(log.view)
        XCTAssertTrue(view.superview === hosting)
        XCTAssertNil(view._platformElement)

        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let content = (hosting._platformElement as! HeadlessElement).children[0]
        XCTAssertTrue(content.children.first === view._platformElement)
        XCTAssertEqual(content.children.first?.frame, CGRect(x: 150, y: 125, width: 100, height: 50))
    }

    /// A window ordered in is displayed before the call returns, as AppKit
    /// displays it: its hosting view's content, a representable's view among
    /// it, is made by then, and what the app does next finds it.
    func testARepresentableIsMadeByTheTimeItsWindowIsOrderedIn() throws {
        _ = install()
        let log = ProbeLog()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let hosting = NSHostingView(rootView: Probe(label: "a", log: log).frame(width: 100, height: 50))
        hosting.frame = container.bounds
        container.addSubview(hosting)
        window.contentView = container
        XCTAssertEqual(log.made, 0, "nothing is made before the window is shown")
        window.makeKeyAndOrderFront(nil)
        XCTAssertEqual(log.made, 1)
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.label, "a")
        XCTAssertTrue(view.window === window)
        XCTAssertEqual(view.frame, NSRect(x: 150, y: 125, width: 100, height: 50))
    }
}
