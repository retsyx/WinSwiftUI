import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// `GeometryProxy.bounds(of:)`, the coordinate spaces of scroll views, and a
// list that draws only what is near its scroll view's visible area.
//
// Text is 10 points per character and 20 high (LayoutViewsPlatform, and the
// headless platform with the factors set below).

/// What a reader's content was given, and what it read, for the test.
private final class Captured {
    var geometry: GeometryProxy?
    var proxy: ScrollViewProxy?
    var bounds: [CGRect?] = []
    var frames: [CGRect] = []

    func takeBounds() -> [CGRect?] {
        defer { bounds = [] }
        return bounds
    }

    func takeFrames() -> [CGRect] {
        defer { frames = [] }
        return frames
    }
}

@MainActor
private func scrollView(in host: _ViewHost, _ index: Int = 0) -> any _ScrollableNode {
    host.layoutNodes(of: (any _ScrollableNode).self)[index]
}

@MainActor
final class CoordinateSpaceTests: XCTestCase {
    /// The visible area is evaluated again as it scrolls and is resized, in
    /// the pass that scrolls or resizes it.
    func testAScrollViewsBoundsAreItsVisibleArea() {
        let captured = Captured()
        let host = layoutViewsHost(ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(width: 50, height: 60)
                GeometryReader { geometry in
                    let _ = captured.bounds.append(geometry.bounds(of: .scrollView))
                    Color.clear
                }
                .frame(width: 50, height: 400)
            }
        }, width: 50, height: 100)
        // The reader is 60 below the top of the content.
        XCTAssertEqual(captured.takeBounds(), [layoutRect(0, -60, 50, 100)])

        scrollView(in: host).scroll(to: CGPoint(x: 0, y: 90))
        host.update()
        XCTAssertEqual(captured.takeBounds(), [layoutRect(0, 30, 50, 100)])

        // Taller, with the reader where it was.
        host.size = CGSize(width: 50, height: 130)
        host.update()
        XCTAssertEqual(captured.takeBounds(), [layoutRect(0, 30, 50, 130)])

        host.update()
        XCTAssertEqual(captured.takeBounds(), [])
    }

    func testTheInnermostScrollViewThatScrollsAlongTheAxis() {
        let captured = Captured()
        let host = layoutViewsHost(ScrollView(.vertical) {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    GeometryReader { geometry in
                        let _ = (captured.geometry = geometry)
                        Color.clear
                    }
                    .frame(width: 300, height: 40)
                }
                Color.clear.frame(height: 400)
            }
        }, width: 100, height: 200)
        scrollView(in: host, 0).scroll(to: CGPoint(x: 0, y: 10))
        scrollView(in: host, 1).scroll(to: CGPoint(x: 70, y: 0))
        host.update()
        let geometry = captured.geometry!
        XCTAssertEqual(geometry.bounds(of: .scrollView), layoutRect(70, 0, 100, 40))
        XCTAssertEqual(geometry.bounds(of: .scrollView(axis: .horizontal)), layoutRect(70, 0, 100, 40))
        XCTAssertEqual(geometry.bounds(of: .scrollView(axis: .vertical)), layoutRect(70, 10, 100, 200))
        XCTAssertEqual(geometry.frame(in: .scrollView), layoutRect(-70, 0, 300, 40))
        XCTAssertEqual(geometry.frame(in: .scrollView(axis: .vertical)), layoutRect(-70, -10, 300, 40))
    }

    func testANamedSpaceAndOneThatIsNotThere() {
        let captured = Captured()
        let host = layoutViewsHost(VStack(spacing: 0) {
            Text("top")
            GeometryReader { geometry in
                let _ = (captured.geometry = geometry)
                Color.clear
            }
            .frame(width: 50, height: 40)
        }.coordinateSpace(.named("stack")))
        let geometry = captured.geometry!
        XCTAssertEqual(geometry.bounds(of: .named("stack")), layoutRect(0, -20, 50, 60))
        XCTAssertNil(geometry.bounds(of: .named("elsewhere")))
        XCTAssertNil(geometry.bounds(of: .scrollView))
        XCTAssertEqual(host.layoutTexts, ["top"])
    }

    /// A reader that moved with the space around it keeps its content; one
    /// whose place in the space changed makes it again.
    func testAFrameReadInANamedSpaceIsFollowed() {
        struct Page: View {
            let captured: Captured
            let top: CGFloat
            var body: some View {
                VStack(spacing: 0) {
                    Color.clear.frame(width: 50, height: top)
                    GeometryReader { geometry in
                        let _ = captured.frames.append(geometry.frame(in: .named("page")))
                        Color.clear
                    }
                    .frame(width: 50, height: 40)
                }
                .coordinateSpace(name: "page")
            }
        }
        let captured = Captured()
        let host = layoutViewsHost(Page(captured: captured, top: 10))
        XCTAssertEqual(captured.takeFrames(), [layoutRect(0, 10, 50, 40)])
        layoutViewsShow(Page(captured: captured, top: 30), in: host)
        XCTAssertEqual(captured.takeFrames().last, layoutRect(0, 30, 50, 40))
    }

    /// What is in a reader has no part in the reader's size, so nothing
    /// around it is measured again when that changes.
    func testAReadersContentLeavesTheLayoutAroundItAlone() {
        let host = layoutViewsHost(ScrollView {
            VStack(spacing: 0) {
                GeometryReader { geometry in
                    if (geometry.bounds(of: .scrollView)?.minY ?? 0) < 50 { Text("near") } else { Color.clear }
                }
                .frame(width: 50, height: 40)
                Color.clear.frame(width: 50, height: 400)
            }
        }, width: 50, height: 100)
        let stamp = host.layoutNodes(of: _LayoutContainerNode<VStackLayout>.self)[0].layoutStamp
        XCTAssertEqual(host.layoutTexts, ["near"])
        scrollView(in: host).scroll(to: CGPoint(x: 0, y: 90))
        host.update()
        XCTAssertEqual(host.layoutTexts, [])
        XCTAssertEqual(host.layoutNodes(of: _LayoutContainerNode<VStackLayout>.self)[0].layoutStamp, stamp)
    }
}

// MARK: - A list that draws what is near the visible area

/// Bodies evaluated, by name.
private let log = DataFlowLog()

/// A message: 40 high, in runs of 4, in sections of 16.
private struct Message: View, Equatable {
    let number: Int

    var body: some View {
        let _ = log.add("message \(number)")
        Text("message \(number)").frame(height: 40, alignment: .top)
    }
}

/// The messages of a run, or the runs of a section.
private struct Messages: View, Equatable {
    var numbers: Range<Int>
    var isSection: Bool
    var target: Int?
    var onFocus: ((Bool) -> Void)?

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.numbers == other.numbers && one.target == other.target
    }

    static let spacing: CGFloat = 10

    static func height(of count: Int) -> CGFloat { CGFloat(count) * 40 + CGFloat(count - 1) * spacing }

    struct Part: Identifiable {
        let numbers: Range<Int>
        var id: Int { numbers.lowerBound }
    }

    static func parts(of numbers: Range<Int>, count: Int) -> [Part] {
        stride(from: numbers.lowerBound, to: numbers.upperBound, by: count).map {
            Part(numbers: $0..<min($0 + count, numbers.upperBound))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if isSection {
                ForEach(Self.parts(of: numbers, count: 4)) { MeasuredMessages(messages: part($0.numbers)).equatable() }
            } else {
                ForEach(numbers, id: \.self) { Message(number: $0).equatable().id($0) }
            }
        }
    }

    private func part(_ numbers: Range<Int>) -> Self {
        Messages(numbers: numbers, isSection: false, target: target.flatMap { numbers.contains($0) ? $0 : nil })
    }
}

/// Messages whose height is known, drawn while near the visible area.
private struct MeasuredMessages: View, Equatable {
    let messages: Messages
    @State private var hasFocus = false

    nonisolated static func == (one: Self, other: Self) -> Bool { one.messages == other.messages }

    var body: some View {
        KnownHeight(count: messages.numbers.count) {
            GeometryReader { geometry in
                Group {
                    if messages.target != nil || hasFocus || Self.isNearVisible(geometry) {
                        drawn.equatable()
                    } else {
                        Omitted(numbers: messages.numbers).equatable()
                    }
                }
                .transition(.identity)
            }
        }
    }

    private var drawn: Messages {
        var messages = messages
        messages.onFocus = { hasFocus = $0 }
        return messages
    }

    private static func isNearVisible(_ geometry: GeometryProxy) -> Bool {
        guard let visible = geometry.bounds(of: .scrollView) else { return true }
        return visible.minY - visible.height < geometry.size.height && visible.maxY + visible.height > 0
    }
}

private struct KnownHeight: Layout {
    let count: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: Messages.height(of: count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(width: proposal.width, height: bounds.height))
        }
    }
}

private struct Omitted: View, Equatable {
    let numbers: Range<Int>

    var body: some View {
        let _ = log.add("omitted \(numbers.lowerBound)+\(numbers.count)")
        Color.clear.accessibilityIdentifier("omitted \(numbers.lowerBound)")
    }
}

/// Rows that have content only while they are in the visible area.
private struct RowsInView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<40) { number in
                    GeometryReader { geometry in
                        if let visible = geometry.bounds(of: .scrollView), visible.maxY > 0, visible.minY < geometry.size.height {
                            Text("row \(number)")
                        } else {
                            Color.clear
                        }
                    }
                    .frame(height: 50)
                }
            }
        }
    }
}

private struct Conversation: View {
    let count: Int
    var target: Int?
    let captured: Captured

    var body: some View {
        ScrollViewReader { proxy in
            let _ = (captured.proxy = proxy)
            ScrollView {
                VStack(alignment: .leading, spacing: Messages.spacing) {
                    ForEach(Messages.parts(of: 0..<count, count: 16)) { part in
                        MeasuredMessages(messages: Messages(numbers: part.numbers, isSection: true,
                                                            target: target.flatMap { part.numbers.contains($0) ? $0 : nil }))
                            .equatable()
                    }
                }
            }
        }
    }
}

@MainActor
final class ListOfWhatIsNearTests: XCTestCase {
    override func setUp() async throws { _ = log.take() }

    /// The numbers of the messages drawn.
    private func drawn(_ host: _ViewHost) -> [Int] {
        host.layoutTexts.compactMap { Int($0.dropFirst("message ".count)) }
    }

    private func range(_ numbers: [Int]) -> Range<Int>? {
        guard let first = numbers.first, let last = numbers.last, numbers == Array(first...last) else { return nil }
        return first..<last + 1
    }

    // The visible area is 300 high and a message, with the room after it, 50:
    // a run, 200. Drawn are the runs within 300 of the visible area.
    func testMessagesNearTheVisibleAreaAreDrawn() {
        let captured = Captured()
        let host = layoutViewsHost(Conversation(count: 400, captured: captured), width: 200, height: 300)
        // Runs that start above 600: at 0, 200 and 400.
        XCTAssertEqual(range(drawn(host)), 0..<12)
        XCTAssertEqual(log.take().filter { $0.hasPrefix("message") }.count, 12)
        XCTAssertEqual(host.layoutFrames(named: "ScrollContent").first?.height, 400 * 50 - 10)

        // 100 further, the run at 600 is near as well. Nothing else is made.
        scrollView(in: host).scroll(to: CGPoint(x: 0, y: 100))
        host.update()
        XCTAssertEqual(range(drawn(host)), 0..<16)
        XCTAssertEqual(log.take(), (12..<16).map { "message \($0)" })
        XCTAssertEqual(host.layoutFrame(ofText: "message 12")?.minY, 500)

        // Within a run's reach nothing is made at all.
        scrollView(in: host).scroll(to: CGPoint(x: 0, y: 150))
        host.update()
        XCTAssertEqual(log.take().filter { $0.hasPrefix("message") }, [])

        // Far away: 10000 is message 200. The runs from 9700 to 10600.
        scrollView(in: host).scroll(to: CGPoint(x: 0, y: 10000))
        host.update()
        XCTAssertEqual(range(drawn(host)), 192..<212)
        XCTAssertEqual(host.layoutFrame(ofText: "message 200")?.minY, 0)
        XCTAssertEqual(log.take().filter { $0.hasPrefix("message") }.count, 20)
    }

    func testAResizedScrollViewDrawsMore() {
        let host = layoutViewsHost(Conversation(count: 400, captured: Captured()), width: 200, height: 300)
        host.size = CGSize(width: 200, height: 500)
        host.update()
        XCTAssertEqual(range(drawn(host)), 0..<20)
    }

    /// One more message is one more body, and that of what it is in.
    func testAnotherMessageLeavesTheOthersAlone() {
        let captured = Captured()
        let host = layoutViewsHost(Conversation(count: 5, captured: captured), width: 200, height: 300)
        _ = log.take()
        layoutViewsShow(Conversation(count: 6, captured: captured), in: host)
        XCTAssertEqual(log.take(), ["message 5"])
        XCTAssertEqual(range(drawn(host)), 0..<6)
    }

    /// The view scrolled to is made because it is the target, in the pass
    /// that scrolls to it: in a section that was left out until then.
    func testScrollingToATargetThatWasLeftOut() {
        let captured = Captured()
        let host = layoutViewsHost(Conversation(count: 400, captured: captured), width: 200, height: 300)
        host.setRoot(Conversation(count: 400, target: 250, captured: captured))
        captured.proxy?.scrollTo(250, anchor: .top)
        host.update()
        XCTAssertEqual(scrollView(in: host).contentOffset.y, 12500)
        XCTAssertEqual(host.layoutFrame(ofText: "message 250")?.minY, 0)
        // A request for what is not there is dropped when the pass ends.
        captured.proxy?.scrollTo(1000, anchor: .top)
        host.update()
        layoutViewsShow(Conversation(count: 1016, target: 1000, captured: captured), in: host)
        XCTAssertEqual(scrollView(in: host).contentOffset.y, 12500)
    }

    /// What is read while a root view or an environment is taken, outside a
    /// pass, is followed like what is read in one.
    func testWhatIsReadOutsideAPassIsFollowed() {
        NSApplication.shared._resetRuntimeState()
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 200, height: 300),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: RowsInView())
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let host = hosting._core.host
        XCTAssertEqual(host.layoutTexts, (0..<6).map { "row \($0)" })
        hosting.rootView = RowsInView()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.layoutTexts.count, 6)
        window.setContentSize(NSSize(width: 200, height: 500))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.layoutTexts, (0..<10).map { "row \($0)" })

        host.environment.lineLimit = 3
        host.update()
        window.setContentSize(NSSize(width: 200, height: 600))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.layoutTexts.count, 12)
        window.close()
    }

    func testWhatAnActionReadsMakesNothing() {
        let captured = Captured()
        var made = 0
        let host = layoutViewsHost(ScrollView {
            GeometryReader { geometry in
                let _ = (captured.geometry = geometry, made += 1)
                Color.clear
            }
            .frame(height: 1000)
        }, width: 200, height: 300)
        let before = made
        XCTAssertEqual(captured.geometry?.bounds(of: .scrollView)?.height, 300)
        host.size = CGSize(width: 200, height: 400)
        host.update()
        XCTAssertEqual(captured.geometry?.bounds(of: .scrollView)?.height, 400)
        XCTAssertEqual(made, before)
    }

    func testInAnNSScrollView() throws {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 200, height: 300),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let captured = Captured()
        let hosting = NSHostingView(rootView: Conversation(count: 400, captured: captured).font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let host = hosting._core.host
        XCTAssertEqual(range(drawn(host)), 0..<12)

        func scroll(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scroll(in: $0) }.first
        }
        let clip = try XCTUnwrap(scroll(in: hosting)).contentView
        clip.scroll(to: NSPoint(x: 0, y: 10000))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(range(drawn(host)), 192..<212)
        // What is drawn is in the document at the same pass.
        let document = try XCTUnwrap(scroll(in: hosting)?.documentView?._hostedElement as? HeadlessElement)
        let element = document.subtree.compactMap { $0 as? HeadlessTextElement }.first { $0.string == "message 200" }
        XCTAssertEqual(element?.isEffectivelyVisible, true)
        window.close()
    }
}
