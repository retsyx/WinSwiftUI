import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 high. A symbol is 20 square at the
// medium scale, 25 at large, 15 at small, and twice that in the large title
// font. The image named "photo" is 40 by 30. (See LayoutViewsPlatform.)

private final class Flag {
    var value = false
}

@MainActor
final class ImageNodeTests: XCTestCase {
    func testAnImageTakesItsNaturalSize() {
        let host = layoutViewsHost(Image(nsImage: NSImage(size: NSSize(width: 40, height: 30))))
        XCTAssertEqual(host.layoutFrames(named: "Image"), [layoutRect(180, 135, 40, 30)])
        let named = layoutViewsHost(Image("photo"))
        XCTAssertEqual(named.layoutFrames(named: "Image(photo)"), [layoutRect(180, 135, 40, 30)])
        // A name the platform does not know has no size.
        let missing = layoutViewsHost(Image("missing"))
        XCTAssertEqual(missing.layoutFrames(named: "Image(missing)"), [layoutRect(200, 150, 0, 0)])
    }

    func testABitmapIsSizedInPointsAndTurnedByItsOrientation() throws {
        let width = 80, height = 40
        guard let provider = CGDataProvider(data: NSData(data: Data(count: width * height * 4))),
              let bitmap = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                                   shouldInterpolate: false, intent: .defaultIntent)
        else { throw XCTSkip("could not make a bitmap") }
        // 80 by 40 pixels at scale 2: 40 by 20 points.
        let up = layoutViewsHost(Image(decorative: bitmap, scale: 2))
        XCTAssertEqual(up.layoutFrames(named: "Image"), [layoutRect(180, 140, 40, 20)])
        // Turned a quarter: 20 by 40.
        let left = layoutViewsHost(Image(decorative: bitmap, scale: 2, orientation: .left))
        XCTAssertEqual(left.layoutFrames(named: "Image"), [layoutRect(190, 130, 20, 40)])
    }

    func testAResizableImageTakesTheOffer() {
        let host = layoutViewsHost(Image("photo").resizable().frame(width: 100, height: 50))
        XCTAssertEqual(host.layoutFrames(named: "Image(photo)"), [layoutRect(150, 125, 100, 50)])
        // With no offer, its natural size stands in: a scroll view offers no height.
        let unoffered = layoutViewsHost(ScrollView { Image("photo").resizable() }, width: 100, height: 300)
        XCTAssertEqual(unoffered.layoutFrames(named: "Image(photo)"), [layoutRect(0, 0, 100, 30)])
    }

    func testASymbolIsSizedFromTheFontAndScaleAroundIt() {
        let medium = layoutViewsHost(Image(systemName: "star"))
        XCTAssertEqual(medium.layoutFrames(named: "Image(systemName: star)"), [layoutRect(190, 140, 20, 20)])
        let large = layoutViewsHost(Image(systemName: "star").imageScale(.large))
        XCTAssertEqual(large.layoutFrames(named: "Image(systemName: star)"), [layoutRect(187.5, 137.5, 25, 25)])
        let title = layoutViewsHost(Image(systemName: "star").font(.largeTitle))
        XCTAssertEqual(title.layoutFrames(named: "Image(systemName: star)"), [layoutRect(180, 130, 40, 40)])
    }

    func testDrawingOptionsAreKeptOnTheNode() {
        let host = layoutViewsHost(Image("photo").resizable(capInsets: EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4),
                                                            resizingMode: .tile)
            .renderingMode(.template).interpolation(.none).antialiased(false).symbolRenderingMode(.hierarchical))
        let node = host.layoutNodes(of: _ImageNode.self).first!
        XCTAssertTrue(node.isResizable)
        XCTAssertEqual(node.resizingMode, .tile)
        XCTAssertEqual(node.capInsets, EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4))
        XCTAssertEqual(node.renderingMode, .template)
        XCTAssertEqual(node.interpolation, Image.Interpolation.none)
        XCTAssertEqual(node.isAntialiased, false)
        XCTAssertEqual(node.symbolRenderingMode, .hierarchical)
    }
}

@MainActor
final class ComposedViewTests: XCTestCase {
    func testLabelShowsItsIconBesideItsTitle() {
        let host = layoutViewsHost(Label("Title", systemImage: "star"))
        // 20 + 8 + 50 = 78 wide, 20 high, at (161, 140).
        XCTAssertEqual(host.layoutFrames(named: "Image(systemName: star)"), [layoutRect(161, 140, 20, 20)])
        XCTAssertEqual(host.layoutFrame(ofText: "Title"), layoutRect(189, 140, 50, 20))
    }

    func testSectionShowsHeaderContentAndFooterInTheEnclosingStack() {
        let host = layoutViewsHost(VStack(alignment: .leading, spacing: 0) {
            Section { Text("row") } header: { Text("Head") } footer: { Text("Foot") }
        })
        // Three items of the VStack: 40 by 60, at (180, 120).
        XCTAssertEqual(host.layoutFrame(ofText: "Head"), layoutRect(180, 120, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "row"), layoutRect(180, 140, 30, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "Foot"), layoutRect(180, 160, 40, 20))
    }

    func testFormWithASectionOfLabeledContent() {
        let host = layoutViewsHost(Form {
            Section("S") { LabeledContent("Key") { Text("v") } }
        })
        // A leading VStack of the header (10 wide) and the labelled row
        // ("Key", 8, "v": 48 wide), 8 apart: 48 by 48, at (176, 126).
        XCTAssertEqual(host.layoutFrame(ofText: "S"), layoutRect(176, 126, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "Key"), layoutRect(176, 154, 30, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "v"), layoutRect(214, 154, 10, 20))
    }

    func testLabeledContentWithAValue() {
        let host = layoutViewsHost(LabeledContent("Name", value: "Value"))
        // 40 + 8 + 50 = 98 wide, at (151, 140).
        XCTAssertEqual(host.layoutFrame(ofText: "Name"), layoutRect(151, 140, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "Value"), layoutRect(199, 140, 50, 20))
    }

    /// The switch or check box of a label of several lines is beside the
    /// first of them, as it is beside a label of one.
    func testAToggleIsBesideTheFirstLineOfItsLabel() throws {
        let long = String(repeating: "a", count: 50)
        for isSwitch in [true, false] {
            func rows(_ label: String) throws -> (text: CGRect, control: CGRect) {
                let toggle = Toggle(label, isOn: .constant(true))
                let host = layoutViewsHost(isSwitch ? AnyView(toggle.toggleStyle(.switch)) : AnyView(toggle.toggleStyle(.checkbox)),
                                           width: 300)
                return (try XCTUnwrap(host.layoutFrame(ofText: label)),
                        try XCTUnwrap(host.layoutNodes(of: _ControlLeafNode.self).first).frame)
            }
            let one = try rows("a"), several = try rows(long)
            XCTAssertEqual(one.text.height, 20)
            XCTAssertEqual(one.control.midY, one.text.midY, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(several.text.height, 40)
            XCTAssertEqual(several.control.midY, several.text.minY + 10, accuracy: 0.01)
        }
    }

    func testDisclosureGroupKeepsItsOwnExpansion() {
        struct Sample: View {
            var title: String
            var body: some View {
                DisclosureGroup(title) { Text("hidden") }
            }
        }
        let host = layoutViewsHost(Sample(title: "More"))
        // Collapsed: the indicator (11.5), the label (40) and 4 after it:
        // 55.5 by 20, at (172.25, 140). The chevron (20, as every image
        // here) is centred 3 from the leading edge.
        XCTAssertEqual(host.layoutTexts, ["More"], "a collapsed group does not make its content")
        XCTAssertEqual(host.layoutFrames(named: "Image(systemName: chevron.right)"), [layoutRect(165.25, 140, 20, 20)])
        XCTAssertEqual(host.layoutFrame(ofText: "More"), layoutRect(183.75, 140, 40, 20))

        let group = host.layoutNodes(of: _DisclosureGroupNode<Text, Text>.self).first!
        XCTAssertFalse(group.isExpanded)
        group.setExpanded(true)
        host.update()
        // Expanded: the content right below the indicator and the label, at
        // the group's leading edge: 60 by 40, at (170, 130).
        XCTAssertEqual(host.layoutTexts, ["More", "hidden"])
        XCTAssertEqual(host.layoutFrames(named: "Image(systemName: chevron.down)"), [layoutRect(163, 130, 20, 20)])
        XCTAssertEqual(host.layoutFrame(ofText: "More"), layoutRect(181.5, 130, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "hidden"), layoutRect(170, 150, 60, 20))

        // The parent rebuilding the view keeps the state.
        host.setRoot(Sample(title: "Less"))
        host.update()
        XCTAssertTrue(group.isExpanded)
        XCTAssertEqual(host.layoutTexts, ["Less", "hidden"])
    }

    func testDisclosureGroupFollowsItsBinding() {
        let flag = Flag()
        let view = DisclosureGroup("More", isExpanded: Binding(get: { flag.value }, set: { flag.value = $0 })) {
            Text("hidden")
        }
        let host = layoutViewsHost(view)
        XCTAssertEqual(host.layoutTexts, ["More"])
        flag.value = true
        host.setRoot(view)
        host.update()
        XCTAssertEqual(host.layoutTexts, ["More", "hidden"])
        // Collapsing from the platform goes through the binding.
        host.layoutNodes(of: _DisclosureGroupNode<Text, Text>.self).first!.setExpanded(false)
        XCTAssertFalse(flag.value)
        host.update()
        XCTAssertEqual(host.layoutTexts, ["More"])
    }

    func testASearchThatFoundNothing() {
        let named = layoutViewsHost(ContentUnavailableView.search(text: "bolt"), width: 600)
        XCTAssertEqual(named.layoutTexts, ["No Results for \u{201C}bolt\u{201D}", "Check the spelling or try a new search."])
        XCTAssertEqual(layoutViewsHost(ContentUnavailableView.search).layoutTexts.first, "No Results")
        XCTAssertEqual(layoutViewsHost(ContentUnavailableView.search(text: "")).layoutTexts.first, "No Results")
        // The symbol is above the title, and both are centred.
        let title = named.layoutFrame(ofText: named.layoutTexts[0])!
        let symbol = named.layoutNodes(of: _ImageNode.self)[0].frame
        XCTAssertLessThanOrEqual(symbol.maxY, title.minY)
        XCTAssertEqual(symbol.midX, title.midX)
    }

    func testContentUnavailableViewCentresItsParts() {
        let host = layoutViewsHost(ContentUnavailableView("Nothing", systemImage: "tray", description: Text("Try again")))
        // The label stands its large symbol (25) above its title (70 by 20),
        // 8 apart: 70 by 53. The description is 90 by 20, 8 below: the column
        // is 90 by 81, centred in the whole 400 by 300 at (155, 109.5).
        XCTAssertEqual(host.layoutFrames(named: "Image(systemName: tray)"), [layoutRect(187.5, 109.5, 25, 25)])
        XCTAssertEqual(host.layoutFrame(ofText: "Nothing"), layoutRect(165, 142.5, 70, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "Try again"), layoutRect(155, 170.5, 90, 20))
    }
}
