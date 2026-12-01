import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A SwiftUI `ScrollView` in a hosting view is an `NSScrollView` (the design
// "SwiftUI content seen from AppKit", section 3), on the headless platform.
//
// With the factors set below and a 10-point font, a character is 10 points
// wide and a line 20 high. Windows have 400 by 300 points of content. The
// usual scroll view here is 200 by 100, centred at (100, 100), over ten rows
// that fill its width and are 60 high each: its content, and so its document
// view, is 200 by 600, and it scrolls 500 points. Each row's text, "rowN",
// is 40 wide and sits centred in its row: at (80, 60N + 20) in the document.

private final class Captured {
    var proxy: ScrollViewProxy?
    var geometry: GeometryProxy?
}

/// Ten rows, 60 high, as wide as offered, identified 0 to 9. Row 3 reports
/// its geometry when asked to.
@MainActor
private func rows(_ count: Int = 10, capturing captured: Captured? = nil) -> some View {
    VStack(spacing: 0) {
        ForEach(0..<count, id: \.self) { index in
            Text("row\(index)")
                .frame(maxWidth: .infinity)
                .frame(height: 60)
                .background {
                    if index == 3, let captured {
                        GeometryReader { proxy in
                            let _ = (captured.geometry = proxy)
                            Color.clear
                        }
                    }
                }
                .id(index)
        }
    }
}

/// A view that a representable makes, and what it saw.
private final class ProbeView: NSView {
    var name = ""
}

private final class ProbeLog {
    var views: [String: ProbeView] = [:]
}

private struct Probe: NSViewRepresentable {
    let name: String
    let log: ProbeLog

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.name = name
        log.views[name] = view
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {}
}

/// LAD's `PartsScrollAnchorView`, in outline: it keeps the top the user or
/// the app asked for across changes of the viewport, observing the clip
/// view's notifications and scrolling it from inside them, which is from
/// inside SwiftUI's layout.
private final class AnchorView: NSView {
    private(set) weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private(set) var requestedOrigin = NSPoint.zero
    private var displayedOrigin = NSPoint.zero
    private var viewportSize = NSSize.zero
    private var applyingOrigin = false
    private(set) var scrolls = 0

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        connect()
    }

    func connect() {
        guard let scroll = enclosingScrollView else {
            disconnect()
            return
        }
        guard scroll !== scrollView else { return }
        disconnect()
        scrollView = scroll
        let clip = scroll.contentView
        requestedOrigin = clip.bounds.origin
        displayedOrigin = requestedOrigin
        viewportSize = clip.bounds.size
        clip.postsFrameChangedNotifications = true
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewportChanged() }
        })
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.boundsChanged() }
        })
    }

    func disconnect() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        scrollView = nil
    }

    private func viewportChanged() {
        guard let scroll = scrollView, !applyingOrigin else { return }
        let clip = scroll.contentView
        viewportSize = clip.bounds.size
        var requested = clip.bounds
        requested.origin = requestedOrigin
        displayedOrigin = clip.constrainBoundsRect(requested).origin
        guard clip.bounds.origin != displayedOrigin else { return }
        applyingOrigin = true
        defer { applyingOrigin = false }
        scrolls += 1
        clip.scroll(to: displayedOrigin)
        scroll.reflectScrolledClipView(clip)
        displayedOrigin = clip.bounds.origin
    }

    private func boundsChanged() {
        guard let clip = scrollView?.contentView, !applyingOrigin else { return }
        if clip.bounds.size != viewportSize {
            viewportChanged()
        } else if clip.bounds.origin != displayedOrigin {
            requestedOrigin = clip.bounds.origin
            displayedOrigin = requestedOrigin
        }
    }
}

private final class AnchorLog {
    var view: AnchorView?
}

private struct Anchor: NSViewRepresentable {
    let log: AnchorLog

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        log.view = view
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.connect()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.disconnect()
    }
}

/// Counts the bounds notifications a view posts, while it lives.
private final class BoundsCounter {
    private(set) var count = 0
    private var token: NSObjectProtocol?

    init(_ view: NSView) {
        token = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: view, queue: nil) { [weak self] _ in self?.count += 1 }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

@MainActor
final class ScrollViewAppKitTests: XCTestCase {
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

    @MainActor
    private struct Shown<Root: View> {
        let window: NSWindow
        let hosting: NSHostingView<Root>
        /// The hosted element: SwiftUI's root container.
        let content: HeadlessElement

        var host: _ViewHost { hosting._core.host }

        func layOut() { hosting.layoutSubtreeIfNeeded() }

        /// Every scroll view among the hosting view's descendants, in tree order.
        var scrollViews: [NSScrollView] { descendants(of: hosting).compactMap { $0 as? NSScrollView } }

        var node: (any _ScrollableNode)? { host.layoutNodes(of: (any _ScrollableNode).self).first }
    }

    /// A shown window whose content view hosts `view`, after one pass.
    private func show<V: View>(_ view: V) -> Shown<some View> {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let element = hosting._platformElement as! HeadlessElement
        return Shown(window: window, hosting: hosting, content: element.children[0])
    }

    /// The platform's scroll element that a clip view shows its document in.
    private func scrollElement(of scrollView: NSScrollView) throws -> HeadlessScrollElement {
        let clip = try XCTUnwrap(scrollView.contentView._platformElement as? HeadlessElement)
        return try XCTUnwrap(clip.children.compactMap { $0 as? HeadlessScrollElement }.first, clip.describe())
    }

    /// The container that a document view's SwiftUI content is shown in.
    private func contentContainer(of scrollView: NSScrollView) throws -> HeadlessElement {
        try XCTUnwrap(scrollView.documentView?._hostedElement as? HeadlessElement)
    }

    // MARK: Shape

    func testAScrollViewInAHostingViewIsAnNSScrollViewWithAFlippedDocument() throws {
        _ = install()
        let shown = show(ScrollView { rows() }.frame(width: 200, height: 100))
        XCTAssertEqual(shown.scrollViews.count, 1)
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        // AppKit's side: a subview of the hosting view at the scroll view's frame.
        XCTAssertTrue(scroll.superview === shown.hosting)
        XCTAssertEqual(scroll.frame, NSRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertEqual(scroll.contentSize, NSSize(width: 200, height: 100))
        XCTAssertFalse(scroll.drawsBackground)
        XCTAssertEqual(scroll.borderType, .noBorder)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertFalse(scroll.hasHorizontalScroller)
        // The document is the content's length along the axis and the
        // viewport's across it, and it and the clip view are flipped.
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(document.isFlipped)
        XCTAssertTrue(scroll.contentView.isFlipped)
        XCTAssertEqual(document.frame, NSRect(x: 0, y: 0, width: 200, height: 600))
        XCTAssertEqual(scroll.documentVisibleRect, NSRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertTrue(scroll.contentView.enclosingScrollView === scroll)

        // The platform's side: the scroll view's element is where SwiftUI
        // placed it; AppKit's clip view, scroll element and document view
        // are inside it, and the content's elements inside the document.
        XCTAssertEqual(shown.content.children.count, 1)
        let scrollViewElement = try XCTUnwrap(scroll._platformElement as? HeadlessElement)
        XCTAssertTrue(shown.content.children[0] === scrollViewElement)
        XCTAssertEqual(scrollViewElement.frame, CGRect(x: 100, y: 100, width: 200, height: 100))
        let element = try scrollElement(of: scroll)
        XCTAssertEqual(element.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertTrue(element.children.first === (document._platformElement as? HeadlessElement))
        XCTAssertEqual(element.maximumOffset, CGPoint(x: 0, y: 500))
        let container = try contentContainer(of: scroll)
        XCTAssertTrue(container.parent === (document._platformElement as? HeadlessElement))
        XCTAssertEqual(container.frame, CGRect(x: 0, y: 0, width: 200, height: 600))
        XCTAssertEqual(container.children.map(describeElement), (0..<10).map { "text(row\($0))" })
        XCTAssertEqual(container.children.map(\.frame),
                       (0..<10).map { CGRect(x: 80, y: CGFloat($0) * 60 + 20, width: 40, height: 20) })
        // No scroll element of SwiftUI's own.
        XCTAssertEqual(shown.content.subtree.filter { $0 is HeadlessScrollElement }.count, 1)
    }

    private struct Growing: View {
        @State private var count = 10
        let capture: ControlCapture<Int>
        var body: some View {
            capture.binding = $count
            return ScrollView { rows(count) }.frame(width: 200, height: 100)
        }
    }

    func testTheSameScrollViewFollowsItsContent() throws {
        _ = install()
        let capture = ControlCapture<Int>()
        let shown = show(Growing(capture: capture))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let document = try XCTUnwrap(scroll.documentView)
        capture.binding?.wrappedValue = 20
        shown.layOut()
        XCTAssertTrue(shown.scrollViews.first === scroll, "the NSScrollView lives as long as the ScrollView")
        XCTAssertTrue(scroll.documentView === document)
        XCTAssertEqual(document.frame, NSRect(x: 0, y: 0, width: 200, height: 1200))
        XCTAssertEqual(try contentContainer(of: scroll).children.count, 20)
        XCTAssertEqual(try scrollElement(of: scroll).maximumOffset, CGPoint(x: 0, y: 1100))
    }

    func testAHorizontalScrollViewsDocumentIsTheViewportsHeight() throws {
        _ = install()
        let shown = show(ScrollView(.horizontal) {
            HStack(spacing: 0) { ForEach(0..<10, id: \.self) { Text("c\($0)").frame(width: 60) } }
        }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        // As wide as offered, as high as its content, centred in the frame.
        XCTAssertEqual(scroll.frame, NSRect(x: 100, y: 140, width: 200, height: 20))
        XCTAssertEqual(scroll.documentView?.frame, NSRect(x: 0, y: 0, width: 600, height: 20))
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertFalse(scroll.hasVerticalScroller)
        XCTAssertEqual(try scrollElement(of: scroll).maximumOffset, CGPoint(x: 400, y: 0))
    }

    func testIndicatorsAreTheScrollViewsScrollers() throws {
        _ = install()
        let hidden = show(ScrollView(showsIndicators: false) { rows() }.frame(width: 200, height: 100))
        var scroll = try XCTUnwrap(hidden.scrollViews.first)
        XCTAssertFalse(scroll.hasVerticalScroller || scroll.hasHorizontalScroller)
        XCTAssertFalse(try scrollElement(of: scroll).showsIndicators)

        _ = install()
        let both = show(ScrollView([.horizontal, .vertical]) { rows() }
            .scrollIndicators(.hidden, axes: .vertical).frame(width: 200, height: 100))
        scroll = try XCTUnwrap(both.scrollViews.first)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertFalse(scroll.hasVerticalScroller)
        let element = try scrollElement(of: scroll)
        XCTAssertTrue(element.showsHorizontalIndicator)
        XCTAssertFalse(element.showsVerticalIndicator)
    }

    func testAScrollViewInsideAnEffectIsPlacedInItsContainer() throws {
        _ = install()
        let shown = show(ScrollView { rows() }.frame(width: 200, height: 100).opacity(0.5))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let effect = try XCTUnwrap(shown.content.children.first)
        XCTAssertEqual(effect.opacity, 0.5)
        XCTAssertEqual(effect.frame, CGRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertTrue(effect.children.first === (scroll._platformElement as? HeadlessElement))
        XCTAssertEqual(effect.children.first?.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        // AppKit's frame is still in the hosting view's coordinates.
        XCTAssertEqual(scroll.frame, NSRect(x: 100, y: 100, width: 200, height: 100))
    }

    // MARK: The offset, both ways

    func testTheAppScrollingTheClipViewMovesSwiftUIsGeometryAndReplacesNothing() throws {
        _ = install()
        let captured = Captured()
        let shown = show(ScrollView { rows(capturing: captured) }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let geometry = try XCTUnwrap(captured.geometry)
        XCTAssertEqual(geometry.frame(in: .global), CGRect(x: 100, y: 280, width: 200, height: 60))
        let container = try contentContainer(of: scroll)
        let row = try XCTUnwrap(container.children.first { describeElement($0) == "text(row3)" })
        let elements = container.children
        let bounds = BoundsCounter(scroll.contentView)

        // As LAD's tests and its scroll anchor do.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 350))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(try scrollElement(of: scroll).offset, CGPoint(x: 0, y: 350))
        XCTAssertTrue(shown.hosting.needsLayout, "SwiftUI asks for a pass")
        shown.layOut()
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 350))
        XCTAssertEqual(geometry.frame(in: .global), CGRect(x: 100, y: -70, width: 200, height: 60))
        XCTAssertEqual(scroll.documentVisibleRect, NSRect(x: 0, y: 350, width: 200, height: 100))
        // The bounds moved once, by the app; SwiftUI's pass moved nothing.
        XCTAssertEqual(bounds.count, 1)
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 350))
        // The content's elements stay where they are in the document.
        XCTAssertTrue(container.children.elementsEqual(elements, by: { $0 === $1 }))
        XCTAssertEqual(row.frame, CGRect(x: 80, y: 200, width: 40, height: 20))
        // Where AppKit says row 3's text is, the platform shows it.
        XCTAssertEqual(row.convertToWindow(.zero), CGPoint(x: 180, y: -50))
    }

    func testTheUserScrollingMovesTheClipViewAndSwiftUIFollows() throws {
        _ = install()
        let captured = Captured()
        let shown = show(ScrollView { rows(capturing: captured) }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let element = try scrollElement(of: scroll)
        let bounds = BoundsCounter(scroll.contentView)
        XCTAssertTrue(element.userScrolls(by: CGSize(width: 0, height: -50)))
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 50))
        XCTAssertEqual(bounds.count, 1)
        shown.layOut()
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 50))
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: 230, width: 200, height: 60))
        XCTAssertEqual(element.offset, CGPoint(x: 0, y: 50))
        XCTAssertEqual(bounds.count, 1)
    }

    func testScrollViewReaderMovesTheClipViewOnceWithoutAnEcho() throws {
        _ = install()
        let captured = Captured()
        let shown = show(ScrollViewReader { proxy in
            let _ = (captured.proxy = proxy)
            ScrollView { rows(capturing: captured) }.frame(width: 200, height: 100)
        })
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let element = try scrollElement(of: scroll)
        var reports: [CGPoint] = []
        let installed = element.offsetChanged
        element.offsetChanged = { offset in
            reports.append(offset)
            installed?(offset)
        }
        let bounds = BoundsCounter(scroll.contentView)

        // Row 5 is 300 into the content: with the top anchor it goes to the top.
        captured.proxy?.scrollTo(5, anchor: .top)
        shown.layOut()
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 300))
        XCTAssertEqual(element.offset, CGPoint(x: 0, y: 300))
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 300))
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: -20, width: 200, height: 60))
        XCTAssertEqual(bounds.count, 1, "the clip view moves once")
        XCTAssertEqual(reports, [CGPoint(x: 0, y: 300)], "the platform reports the move once")

        // Another pass moves nothing.
        shown.hosting.needsLayout = true
        shown.layOut()
        XCTAssertEqual(bounds.count, 1)
        XCTAssertEqual(reports.count, 1)

        // The user scrolls back 20: the clip view and the node follow, and
        // nothing pushes it back.
        element.userScrolls(by: CGSize(width: 0, height: 20))
        shown.layOut()
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 280))
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 280))
        XCTAssertEqual(element.offset, CGPoint(x: 0, y: 280))

        // Past the end, the clip view keeps the offset within the document.
        captured.proxy?.scrollTo(9, anchor: .top)
        shown.layOut()
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 500))
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 500))
    }

    private struct ScrolledOnAppear: View {
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView { rows() }
                    .frame(width: 200, height: 100)
                    .onAppear { proxy.scrollTo(5, anchor: .top) }
            }
        }
    }

    func testAnOffsetAskedForBeforeTheWindowShowsItReachesThePlatform() throws {
        _ = install()
        let shown = show(ScrolledOnAppear())
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 300))
        XCTAssertEqual(try scrollElement(of: scroll).offset, CGPoint(x: 0, y: 300))
    }

    // MARK: AppKit views inside the content

    func testARepresentableInsideAScrollViewIsInItsDocumentView() throws {
        _ = install()
        let log = ProbeLog()
        let shown = show(ScrollView {
            rows().background(Probe(name: "behind", log: log))
        }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        let document = try XCTUnwrap(scroll.documentView)
        let view = try XCTUnwrap(log.views["behind"])
        // AppKit's side: in the document view, at the content's frame there,
        // and its enclosing scroll view is the ScrollView's.
        XCTAssertTrue(view.superview === document)
        XCTAssertTrue(view.enclosingScrollView === scroll)
        XCTAssertEqual(view.frame, NSRect(x: 0, y: 0, width: 200, height: 600))
        // The platform's side: its element in the content's container,
        // behind the rows, as a background is drawn.
        let container = try contentContainer(of: scroll)
        let element = try XCTUnwrap(view._platformElement as? HeadlessElement)
        XCTAssertTrue(container.children.first === element)
        XCTAssertEqual(element.frame, CGRect(x: 0, y: 0, width: 200, height: 600))
        XCTAssertEqual(container.children.count, 11)

        // AppKit's conversion and the platform agree, scrolled or not. (The
        // view is not flipped: its bounds' origin is its bottom-left corner.)
        XCTAssertEqual(shown.hosting.convert(view.bounds, from: view), NSRect(x: 100, y: 100, width: 200, height: 600))
        XCTAssertEqual(element.convertToWindow(.zero), CGPoint(x: 100, y: 100))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 350))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        XCTAssertEqual(view.frame, NSRect(x: 0, y: 0, width: 200, height: 600), "scrolling moves no view")
        XCTAssertEqual(element.frame, CGRect(x: 0, y: 0, width: 200, height: 600), "nor any element")
        XCTAssertEqual(shown.hosting.convert(view.bounds, from: view), NSRect(x: 100, y: -250, width: 200, height: 600))
        XCTAssertEqual(element.convertToWindow(.zero), CGPoint(x: 100, y: -250))
        // The view is visible only where the viewport shows it: 350 to 450
        // from the document's top, which is 150 to 250 from its own bottom.
        XCTAssertEqual(view.visibleRect, NSRect(x: 0, y: 150, width: 200, height: 100))

        // AppKit's hit testing finds the view inside the viewport and not outside it.
        let inside = shown.hosting.convert(NSPoint(x: 150, y: 150), to: nil)
        XCTAssertTrue(shown.window._hitView(at: inside) === view)
        let outside = shown.hosting.convert(NSPoint(x: 150, y: 250), to: nil)
        XCTAssertTrue(shown.window._hitView(at: outside) === shown.hosting)
    }

    func testNestedScrollViewsNestAsAppKitViews() throws {
        _ = install()
        let shown = show(ScrollView {
            VStack(spacing: 0) {
                Text("top").frame(maxWidth: .infinity).frame(height: 60)
                ScrollView(.horizontal) {
                    HStack(spacing: 0) { ForEach(0..<10, id: \.self) { Text("c\($0)").frame(width: 60, height: 40) } }
                }
                rows()
            }
        }.frame(width: 200, height: 100))
        XCTAssertEqual(shown.scrollViews.count, 2)
        let outer = try XCTUnwrap(shown.scrollViews.first { $0.superview === shown.hosting })
        let inner = try XCTUnwrap(shown.scrollViews.first { $0 !== outer })
        XCTAssertTrue(inner.superview === outer.documentView)
        XCTAssertTrue(inner.enclosingScrollView === outer)
        XCTAssertEqual(outer.documentView?.frame, NSRect(x: 0, y: 0, width: 200, height: 700))
        XCTAssertEqual(inner.frame, NSRect(x: 0, y: 60, width: 200, height: 40))
        XCTAssertEqual(inner.documentView?.frame, NSRect(x: 0, y: 0, width: 600, height: 40))
        // The inner scroll view's element is in the outer content's container,
        // between the text above it and the rows below.
        let container = try contentContainer(of: outer)
        let innerElement = try XCTUnwrap(inner._platformElement as? HeadlessElement)
        XCTAssertTrue(container.children[1] === innerElement)
        XCTAssertEqual(innerElement.frame, CGRect(x: 0, y: 60, width: 200, height: 40))
        XCTAssertEqual(try contentContainer(of: inner).children.count, 10)

        // Scrolling the outer one moves neither the inner view nor its element.
        outer.contentView.scroll(to: NSPoint(x: 0, y: 30))
        outer.reflectScrolledClipView(outer.contentView)
        shown.layOut()
        XCTAssertEqual(inner.frame, NSRect(x: 0, y: 60, width: 200, height: 40))
        XCTAssertEqual(innerElement.frame, CGRect(x: 0, y: 60, width: 200, height: 40))
        XCTAssertEqual(shown.hosting.convert(inner.bounds, from: inner), NSRect(x: 100, y: 130, width: 200, height: 40))
        XCTAssertEqual(innerElement.convertToWindow(.zero), CGPoint(x: 100, y: 130))
        // Scrolling the inner one moves its own clip view only.
        inner.contentView.scroll(to: NSPoint(x: 100, y: 0))
        inner.reflectScrolledClipView(inner.contentView)
        shown.layOut()
        XCTAssertEqual(outer.contentView.bounds.origin, NSPoint(x: 0, y: 30))
        XCTAssertEqual(try scrollElement(of: inner).offset, CGPoint(x: 100, y: 0))
        let nodes = shown.host.layoutNodes(of: (any _ScrollableNode).self)
        XCTAssertEqual(nodes.map(\.contentOffset), [CGPoint(x: 0, y: 30), CGPoint(x: 100, y: 0)])
    }

    private struct Ordered: View {
        @State private var firstInFront = false
        let capture: ControlCapture<Bool>
        let log: ProbeLog
        var body: some View {
            capture.binding = $firstInFront
            return ZStack {
                Probe(name: "first", log: log).frame(width: 100, height: 50).zIndex(firstInFront ? 1 : 0)
                ScrollView { rows() }.frame(width: 200, height: 100)
                Probe(name: "last", log: log).frame(width: 100, height: 50)
            }
        }
    }

    func testAppKitViewsAreSubviewsInDrawingOrder() throws {
        _ = install()
        let log = ProbeLog(), capture = ControlCapture<Bool>()
        let shown = show(Ordered(capture: capture, log: log))
        let first = try XCTUnwrap(log.views["first"]), last = try XCTUnwrap(log.views["last"])
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        XCTAssertTrue(shown.hosting.subviews.elementsEqual([first, scroll, last], by: { $0 === $1 }))
        let middle = shown.hosting.convert(NSPoint(x: 200, y: 150), to: nil)
        XCTAssertTrue(shown.window._hitView(at: middle) === last)

        capture.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertTrue(shown.hosting.subviews.elementsEqual([scroll, last, first], by: { $0 === $1 }))
        XCTAssertTrue(shown.window._hitView(at: middle) === first)
        // The elements follow the same order.
        XCTAssertTrue(shown.content.children.elementsEqual(
            [scroll._platformElement, last._platformElement, first._platformElement].map { $0 as? HeadlessElement },
            by: { $0 === $1 }))
    }

    private final class Presses {
        var names: [String] = []
    }

    /// Sends a click at a point of the hosting view through the application,
    /// as an app (LAD's tests) makes one.
    private func click<Root: View>(at point: NSPoint, in shown: Shown<Root>) {
        let location = shown.hosting.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                           windowNumber: shown.window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            NSApplication.shared.sendEvent(event)
        }
    }

    /// AppKit's hit view in a scroll view is the button's stand-in in the
    /// document view, which sends the click up the responder chain (document,
    /// clip and scroll views) to the hosting view, and that delivers it to the
    /// button the platform finds there, wherever the content is scrolled to.
    func testAClickSentThroughAppKitReachesAButtonInTheScrolledContent() throws {
        _ = install()
        let presses = Presses()
        let shown = show(ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<10, id: \.self) { index in
                    Button("b\(index)") { presses.names.append("b\(index)") }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .frame(height: 60)
                }
            }
        }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        // Row 0's label is centred at (200, 130) in the hosting view.
        let point = NSPoint(x: 200, y: 130)
        let hit = shown.window._hitView(at: shown.hosting.convert(point, to: nil))
        XCTAssertTrue(hit is any _StandInView && hit?.superview === scroll.documentView)
        click(at: point, in: shown)
        XCTAssertEqual(presses.names, ["b0"])

        // Scrolled by 300, row 5's label is there.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        click(at: point, in: shown)
        XCTAssertEqual(presses.names, ["b0", "b5"])
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 300), "the click does not scroll")
    }

    // MARK: Layout that scrolls

    private struct Anchored: View {
        @State private var height: CGFloat = 100
        let capture: ControlCapture<CGFloat>
        let log: AnchorLog
        let captured: Captured
        var body: some View {
            capture.binding = $height
            return ScrollView {
                rows(capturing: captured).background(Anchor(log: log))
            }.frame(width: 200, height: height)
        }
    }

    /// LAD's `PartsScrollAnchor`: a representable inside the content that
    /// observes the clip view and scrolls it from inside SwiftUI's layout,
    /// when the viewport grows and shrinks. The pass takes in what it did,
    /// and settles.
    func testAnObserverScrollingFromInsideLayoutConverges() throws {
        _ = install()
        let log = AnchorLog(), capture = ControlCapture<CGFloat>(), captured = Captured()
        let shown = show(Anchored(capture: capture, log: log, captured: captured))
        let anchor = try XCTUnwrap(log.view)
        let scroll = try XCTUnwrap(shown.scrollViews.first)
        XCTAssertTrue(anchor.scrollView === scroll, "the anchor found its scroll view")

        // Near the end: 450 of at most 500.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 450))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        XCTAssertEqual(anchor.requestedOrigin, NSPoint(x: 0, y: 450))
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 450))

        // The viewport grows to 250: at most 350 now. The anchor clamps the
        // clip view from inside the pass, and the pass shows it.
        let passes = shown.host.layoutPass
        capture.binding?.wrappedValue = 250
        shown.layOut()
        XCTAssertLessThanOrEqual(shown.host.layoutPass - passes, 3)
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 350))
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 350))
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: 25 + 180 - 350, width: 200, height: 60))
        XCTAssertEqual(try scrollElement(of: scroll).offset, CGPoint(x: 0, y: 350))
        XCTAssertEqual(anchor.requestedOrigin, NSPoint(x: 0, y: 450), "the clamp did not become the request")

        // Back to 100: the request is shown again.
        capture.binding?.wrappedValue = 100
        shown.layOut()
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 450))
        XCTAssertEqual(shown.node?.contentOffset, CGPoint(x: 0, y: 450))
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: 100 + 180 - 450, width: 200, height: 60))
        XCTAssertEqual(try scrollElement(of: scroll).offset, CGPoint(x: 0, y: 450))
        // Nothing is left to do.
        let settled = shown.host.layoutPass
        shown.hosting.needsLayout = true
        shown.layOut()
        XCTAssertEqual(shown.host.layoutPass - settled, 0)
    }

    // MARK: Both modes

    private struct Scrolled: View {
        let captured: Captured
        var body: some View {
            ScrollViewReader { proxy in
                let _ = (captured.proxy = proxy)
                ScrollView { rows(capturing: captured) }.frame(width: 200, height: 100)
            }
        }
    }

    /// The same content laid out and scrolled with and without an owner
    /// view: one `measure` and `place`, whichever shows it.
    func testBothModesLayOutAndScrollAlike() throws {
        let elementsCaptured = Captured()
        let elements = elementsShow(Scrolled(captured: elementsCaptured), width: 400, height: 300)
        XCTAssertTrue(elements.root.children.first is HeadlessScrollElement, "element mode")
        _ = install()
        let appKitCaptured = Captured()
        let appKit = show(Scrolled(captured: appKitCaptured))
        XCTAssertEqual(appKit.scrollViews.count, 1, "AppKit mode")

        func frames(_ host: _ViewHost) -> [CGRect] { host.layoutFrames(named: "ScrollView") + host.layoutFrames(named: "ScrollContent") }
        XCTAssertEqual(frames(elements.host), frames(appKit.host))
        for anchor: UnitPoint in [.top, .center, .bottom] {
            elementsCaptured.proxy?.scrollTo(6, anchor: anchor)
            elements.host.update()
            appKitCaptured.proxy?.scrollTo(6, anchor: anchor)
            appKit.layOut()
            let offset = try XCTUnwrap(elements.host.layoutNodes(of: (any _ScrollableNode).self).first?.contentOffset)
            XCTAssertEqual(appKit.node?.contentOffset, offset, "\(anchor)")
            XCTAssertEqual(frames(elements.host), frames(appKit.host), "\(anchor)")
            XCTAssertEqual(elementsCaptured.geometry?.frame(in: .global), appKitCaptured.geometry?.frame(in: .global))
        }
        let element = try XCTUnwrap(elements.root.children.first as? HeadlessScrollElement)
        XCTAssertEqual(element.offset, try scrollElement(of: XCTUnwrap(appKit.scrollViews.first)).offset)
    }

    /// A host whose owner view comes after its content was built, as a
    /// sheet's does, switches to an `NSScrollView` and back, keeping the offset.
    func testAChangeOfOwnerSwitchesModeAndCarriesTheOffset() throws {
        let platform = install()
        let host = _ViewHost(services: platform)
        var environment = EnvironmentValues()
        environment.font = .system(size: 10)
        host.environment = environment
        let root = platform.makeContainer() as! HeadlessElement
        host.rootElement = root
        host.size = CGSize(width: 400, height: 300)
        let captured = Captured()
        host.setRoot(Scrolled(captured: captured))
        host.update()
        captured.proxy?.scrollTo(5, anchor: .top)
        host.update()
        let first = try XCTUnwrap(root.children.first as? HeadlessScrollElement)
        XCTAssertEqual(first.offset, CGPoint(x: 0, y: 300))

        // The owner arrives.
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let owner = _PresentedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = owner
        window.makeKeyAndOrderFront(nil)
        owner._hostedElement = root
        host.ownerView = owner
        host.update()
        let scroll = try XCTUnwrap(owner.subviews.first as? NSScrollView)
        XCTAssertEqual(scroll.frame, NSRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 300))
        XCTAssertEqual(try scrollElement(of: scroll).offset, CGPoint(x: 0, y: 300))
        XCTAssertEqual(root.children.count, 1)
        XCTAssertTrue(root.children.first === (scroll._platformElement as? HeadlessElement))
        XCTAssertEqual(try contentContainer(of: scroll).children.count, 11, "ten rows and row 3's background")
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: -20, width: 200, height: 60))

        // The user scrolls in AppKit mode; then the owner goes.
        try scrollElement(of: scroll).userScrolls(by: CGSize(width: 0, height: 100))
        host.update()
        host.ownerView = nil
        host.update()
        XCTAssertNil(scroll.superview)
        let second = try XCTUnwrap(root.children.first as? HeadlessScrollElement)
        XCTAssertFalse(second === first)
        XCTAssertEqual(root.children.count, 1)
        XCTAssertEqual(second.offset, CGPoint(x: 0, y: 200))
        XCTAssertEqual(second.children.first?.children.count, 11)
        XCTAssertEqual(captured.geometry?.frame(in: .global), CGRect(x: 100, y: 80, width: 200, height: 60))
    }
}

@MainActor
private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}
