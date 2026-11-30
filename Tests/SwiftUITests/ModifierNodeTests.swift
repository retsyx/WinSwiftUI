import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 high (see LayoutViewsPlatform).
// Hosts are 400 by 300 unless a test says otherwise, and centre the root.

@MainActor
final class LayoutModifierTests: XCTestCase {
    // MARK: Aspect ratio

    func testAspectRatioFitsOrFillsTheProposal() {
        // 2:1 in 400 by 300: the largest such box inside is 400 by 200...
        let fit = layoutViewsHost(Color.red.aspectRatio(2, contentMode: .fit))
        XCTAssertEqual(fit.layoutFrames(named: "Color"), [layoutRect(0, 50, 400, 200)])
        // ...and the smallest that covers it 600 by 300.
        let fill = layoutViewsHost(Color.red.aspectRatio(2, contentMode: .fill))
        XCTAssertEqual(fill.layoutFrames(named: "Color"), [layoutRect(-100, 0, 600, 300)])
        // A ratio given as a size: 1:1 fits as 300 by 300.
        let square = layoutViewsHost(Color.red.aspectRatio(CGSize(width: 1, height: 1), contentMode: .fit))
        XCTAssertEqual(square.layoutFrames(named: "Color"), [layoutRect(50, 0, 300, 300)])
    }

    func testScaledToFitKeepsTheContentsOwnRatio() {
        let image = Image(nsImage: NSImage(size: NSSize(width: 40, height: 30))).resizable()
        // 4:3 in 200 by 300: 200 by 150, centred.
        let fit = layoutViewsHost(image.scaledToFit(), width: 200, height: 300)
        XCTAssertEqual(fit.layoutFrames(named: "Image"), [layoutRect(0, 75, 200, 150)])
        let fill = layoutViewsHost(image.scaledToFill(), width: 200, height: 300)
        XCTAssertEqual(fill.layoutFrames(named: "Image"), [layoutRect(-100, 0, 400, 300)])
    }

    func testAspectRatioWithOneDimensionProposed() {
        // A VStack offers its children no height when it has none itself.
        let host = layoutViewsHost(ScrollView { Color.red.aspectRatio(2, contentMode: .fit) }, width: 100, height: 300)
        // Offered 100 wide and no height: 100 by 50, at the top.
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 0, 100, 50)])
    }

    // MARK: Position

    func testPositionCentresTheContentOnAPointAndTakesTheOffer() {
        let host = layoutViewsHost(VStack(spacing: 0) {
            Text("top")
            Text("ab").position(x: 50, y: 30)
        })
        // The positioned view takes all that is left, 400 by 280, below the
        // text; the text's centre is 50, 30 into it.
        XCTAssertEqual(host.layoutFrame(ofText: "top"), layoutRect(185, 0, 30, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "ab"), layoutRect(40, 40, 20, 20))
    }

    // MARK: Alignment guides

    func testAlignmentGuidesInAZStack() {
        let host = layoutViewsHost(ZStack(alignment: .topLeading) {
            Text("aaaa")
            Text("b")
                .alignmentGuide(HorizontalAlignment.leading) { _ in -20 }
                .alignmentGuide(VerticalAlignment.top) { _ in -10 }
        })
        // "b" is 20 right of and 10 below the other's top-leading corner.
        // The stack reaches from 0 to 40 across and 0 to 30 down: 40 by 30, at (180, 135).
        XCTAssertEqual(host.layoutFrame(ofText: "aaaa"), layoutRect(180, 135, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(200, 145, 10, 20))
    }

    func testAlignmentGuideComputedFromTheDimensions() {
        let host = layoutViewsHost(VStack(spacing: 0) {
            Text("aaaa")
            Text("bb").alignmentGuide(HorizontalAlignment.center) { $0[HorizontalAlignment.trailing] }
        }, width: 40, height: 40)
        // The trailing edge of "bb" meets the centre of "aaaa", 20 in.
        XCTAssertEqual(host.layoutFrame(ofText: "aaaa"), layoutRect(0, 0, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bb"), layoutRect(0, 20, 20, 20))
    }

    func testStackSizeIncludesWhatAlignmentGuidesMove() {
        // A stack's size covers its children once their guides meet: here
        // "b" reaches 10 below "a", so the HStack is 30 high and centred at
        // y 135.
        let host = layoutViewsHost(HStack(alignment: .top, spacing: 0) {
            Text("a")
            Text("b").alignmentGuide(VerticalAlignment.top) { _ in -10 }
        })
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(190, 135, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(200, 145, 10, 20))
    }

    func testPaddingMovesAHorizontalGuideByTheLeadingInset() {
        // The padded "a" sets its leading guide 10 before its edge; padding
        // only at the top must not move that guide. So the guides meet with
        // "a" 10 right of "bb": the stack is 20 by 50, at (10, 0), and "a" is
        // at (20, 10).
        let host = layoutViewsHost(VStack(alignment: .leading, spacing: 0) {
            Text("a").alignmentGuide(HorizontalAlignment.leading) { _ in -10 }.padding(.top, 10)
            Text("bb")
        }, width: 40, height: 50)
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(20, 10, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bb"), layoutRect(10, 30, 20, 20))
    }

    // MARK: Safe area, hidden

    func testIgnoringTheSafeAreaChangesNothingYet() {
        let host = layoutViewsHost(Text("a").ignoresSafeArea(.container, edges: .top))
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(195, 140, 10, 20))
        let node = host.layoutNodes(of: _SafeAreaIgnoringNode.self).first
        XCTAssertEqual(node?.edges, .top)
    }

    func testHiddenKeepsItsPlace() {
        let host = layoutViewsHost(HStack(spacing: 0) { Text("a").hidden(); Text("b") })
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(190, 140, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(200, 140, 10, 20))
        XCTAssertEqual(host.layoutNodes(of: _HiddenNode.self).map(\.hidesContent), [true])
    }

    // MARK: Background and overlay of a style

    func testStyleBackgroundFillsTheContentsBounds() {
        let host = layoutViewsHost(Text("abcd").background(Color.red))
        XCTAssertEqual(host.layoutFrame(ofText: "abcd"), layoutRect(180, 140, 40, 20))
        XCTAssertEqual(host.layoutFrames(named: "Rectangle"), [layoutRect(180, 140, 40, 20)])
        // The background is drawn first, though it comes second in the tree.
        let layer = host.layoutNodes(of: _StyleLayerNode<Color, Rectangle>.self).first!
        XCTAssertFalse(layer.isOverlay)
        XCTAssertEqual(layer.layer?.debugName, "Rectangle")
        XCTAssertEqual(layer.children.map(\.debugName), ["Text(abcd)", "Rectangle"])
    }

    func testShapeLayersAreLaidOutInTheBounds() {
        let host = layoutViewsHost(Text("abcd").overlay(Color.blue, in: Circle()).background(in: Capsule()))
        // A circle takes the largest square of the 40 by 20 bounds, centred.
        XCTAssertEqual(host.layoutFrames(named: "Circle"), [layoutRect(190, 140, 20, 20)])
        XCTAssertEqual(host.layoutFrames(named: "Capsule"), [layoutRect(180, 140, 40, 20)])
        // The overlay is drawn last.
        let overlay = host.layoutNodes(of: _StyleLayerNode<Color, Circle>.self).first!
        XCTAssertTrue(overlay.isOverlay)
        XCTAssertEqual(overlay.children.map(\.debugName), ["Text(abcd)", "Circle"])
    }

    func testStyleLayerOnAGroupFollowsEachItem() {
        let host = layoutViewsHost(HStack(spacing: 0) { Group { Text("a"); Text("bb") }.background(Color.red) },
                                   width: 30, height: 20)
        // Both texts keep their places; the one layer follows the last placed.
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(0, 0, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bb"), layoutRect(10, 0, 20, 20))
        XCTAssertEqual(host.layoutFrames(named: "Rectangle"), [layoutRect(10, 0, 20, 20)])
    }
}

@MainActor
final class EffectModifierTests: XCTestCase {
    func testEffectsRecordTheirValuesAndLeaveLayoutAlone() {
        let host = layoutViewsHost(HStack(spacing: 0) {
            Text("a").opacity(0.5)
            Text("b").scaleEffect(2, anchor: .topLeading)
            Text("c").rotationEffect(.degrees(90))
            Text("d").clipShape(Circle())
            Text("e").clipped()
            Text("f").contentShape(Rectangle())
            Text("g").allowsHitTesting(false)
        }, width: 70, height: 20)
        for (index, string) in ["a", "b", "c", "d", "e", "f", "g"].enumerated() {
            XCTAssertEqual(host.layoutFrame(ofText: string), layoutRect(CGFloat(index) * 10, 0, 10, 20))
        }
        XCTAssertEqual(host.layoutNodes(of: _OpacityNode.self).map(\.opacity), [0.5])
        let scale = host.layoutNodes(of: _ScaleEffectNode.self).first
        XCTAssertEqual(scale?.scale, CGSize(width: 2, height: 2))
        XCTAssertEqual(scale?.anchor, .topLeading)
        let rotation = host.layoutNodes(of: _RotationEffectNode.self).first
        XCTAssertEqual(rotation?.angle, .degrees(90))
        XCTAssertEqual(rotation?.anchor, .center)
        XCTAssertEqual(host.layoutNodes(of: _ClipNode<Circle>.self).count, 1)
        XCTAssertEqual(host.layoutNodes(of: _ClipNode<Rectangle>.self).map(\.fillStyle), [FillStyle(antialiased: false)])
        XCTAssertEqual(host.layoutNodes(of: _ContentShapeNode<Rectangle>.self).map(\.kinds), [.interaction])
        XCTAssertEqual(host.layoutNodes(of: _AllowsHitTestingNode.self).map(\.allowsHitTesting), [false])
        XCTAssertEqual(host.layoutNodes(of: (any _DrawingEffectNode).self).count, 5)
    }

    func testEffectValuesAreReplacedOnUpdate() {
        struct Faded: View {
            var amount: Double
            var body: some View { Text("a").opacity(amount) }
        }
        let host = layoutViewsHost(Faded(amount: 0.2))
        host.setRoot(Faded(amount: 0.8))
        host.update()
        XCTAssertEqual(host.layoutNodes(of: _OpacityNode.self).map(\.opacity), [0.8])
    }

    func testZIndexChangesTheDrawingOrder() {
        let plain = layoutViewsHost(ZStack { Text("a"); Text("b") })
        XCTAssertEqual(plain.layoutDrawingOrder, ["a", "b"])
        let raised = layoutViewsHost(ZStack { Text("a").zIndex(1); Text("b"); Text("c").zIndex(-1) })
        XCTAssertEqual(raised.layoutDrawingOrder, ["c", "b", "a"])
        // The tree keeps the order the views were written in, which is the
        // order preferences are folded in.
        XCTAssertEqual(raised.layoutTexts, ["a", "b", "c"])
        // A z-index inside a modifier belongs to the item it modifies.
        let wrapped = layoutViewsHost(ZStack { Text("a").zIndex(1).padding(); Text("b") })
        XCTAssertEqual(wrapped.layoutDrawingOrder, ["b", "a"])
        // Among the elements of a ForEach.
        let elements = layoutViewsHost(ZStack { ForEach(0..<3) { index in Text("\(index)").zIndex(Double(-index)) } })
        XCTAssertEqual(elements.layoutDrawingOrder, ["2", "1", "0"])
        // Across the views a container gathers from different places.
        let mixed = layoutViewsHost(ZStack {
            Text("a").zIndex(2)
            Group { Text("b"); Text("c").zIndex(3) }
            ForEach(0..<1) { _ in Text("d").zIndex(1) }
        })
        XCTAssertEqual(mixed.layoutDrawingOrder, ["b", "d", "a", "c"])
        // Layout is unchanged: both are centred.
        XCTAssertEqual(raised.layoutFrame(ofText: "a"), layoutRect(195, 140, 10, 20))
    }
}
