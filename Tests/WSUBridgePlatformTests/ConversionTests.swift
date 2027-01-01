import CWSUBridge
import Foundation
@testable import WSUBridgePlatform
import WSUPlatform
import XCTest

/// The protocols' values as the header takes them. Nothing here calls the bridge.
final class ConversionTests: XCTestCase {
    func testEveryElementKindRoundTrips() {
        let controls: [ControlKind] = [.button, .toggle, .checkBox, .slider, .textField, .textEditor, .secureField,
                                       .picker, .segmented, .progress, .colorWell, .stepper]
        let kinds: [ElementKind] = [.container, .text, .shape, .image, .canvas, .swapChain, .scroll]
            + controls.map { .control($0) }
        for kind in kinds {
            XCTAssertEqual(Convert.elementKind(Convert.elementKind(kind)), kind)
        }
        XCTAssertEqual(Convert.elementKind(.control(.button)).rawValue, 100)
        XCTAssertEqual(Convert.elementKind(.control(.stepper)).rawValue, 111)
    }

    func testTextRunLengthsAreUTF8BytesOfTheJoinedText() {
        let runs = [TextRun("caf\u{E9}", font: FontDescription(size: 13), color: .black),
                    TextRun("\u{1F600}!", font: FontDescription(size: 13), color: .black),
                    TextRun("", font: FontDescription(size: 13), color: .black)]
        let lengths = BridgeText.lengths(runs)
        XCTAssertEqual(lengths, [5, 5, 0])
        XCTAssertEqual(lengths.reduce(0, +), runs.map(\.text).joined().utf8.count)
    }

    func testATextRunsBackgroundIsItsColourOrNoneAtAll() {
        let plain = TextRun("a", font: FontDescription(size: 13), color: .black)
        XCTAssertEqual(BridgeText.background(plain).alpha, 0, "No background is an alpha of 0.")
        let marked = TextRun("a", font: FontDescription(size: 13), color: .black,
                             backgroundColor: PlatformColor(red: 1, green: 0.5, blue: 0, alpha: 0.75))
        let background = BridgeText.background(marked)
        XCTAssertEqual([background.red, background.green, background.blue, background.alpha], [1, 0.5, 0, 0.75])
    }

    func testPaints() {
        let arena = CallArena()
        let stops = [GradientStop(color: .black, location: 0), GradientStop(color: .white, location: 1)]

        let none = arena.paint(nil).pointee
        XCTAssertEqual(none.kind, WSUPaintNone)

        let color = arena.paint(.color(PlatformColor(red: 1, green: 0.5, blue: 0, alpha: 0.25))).pointee
        XCTAssertEqual(color.kind, WSUPaintColor)
        XCTAssertEqual(color.color.green, 0.5)
        XCTAssertEqual(color.color.alpha, 0.25)

        let linear = arena.paint(.linearGradient(stops: stops, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 1, y: 1))).pointee
        XCTAssertEqual(linear.kind, WSUPaintLinearGradient)
        XCTAssertEqual(linear.stop_count, 2)
        XCTAssertEqual(linear.stops?[1].location, 1)
        XCTAssertEqual(linear.end.x, 1)

        // SwiftUI's one centre is Core Graphics's two circles about one point.
        let radial = arena.paint(.radialGradient(stops: stops, center: CGPoint(x: 0.5, y: 0.25), startRadius: 2,
                                                 endRadius: 10)).pointee
        XCTAssertEqual(radial.kind, WSUPaintRadialGradient)
        XCTAssertEqual(radial.start.x, 0.5)
        XCTAssertEqual(radial.end.y, 0.25)
        XCTAssertEqual(radial.start_radius, 2)
        XCTAssertEqual(radial.end_radius, 10)

        let angular = arena.paint(.angularGradient(stops: stops, center: CGPoint(x: 0.5, y: 0.5), startAngle: 1,
                                                   endAngle: 2)).pointee
        XCTAssertEqual(angular.kind, WSUPaintAngularGradient)
        XCTAssertEqual(angular.start.x, 0.5)
        XCTAssertEqual(angular.start_angle, 1)
        XCTAssertEqual(angular.end_angle, 2)

        let material = arena.paint(.material(thickness: 3)).pointee
        XCTAssertEqual(material.kind, WSUPaintMaterial)
        XCTAssertEqual(material.material_thickness, 3)
    }

    func testStrokeStyleAndLayoutOptions() {
        let arena = CallArena()
        let stroke = arena.strokeStyle(StrokeStyle(lineWidth: 2, cap: .round, join: .bevel, miterLimit: 4,
                                                   dashes: [3, 1], dashPhase: 0.5)).pointee
        XCTAssertEqual(stroke.line_width, 2)
        XCTAssertEqual(stroke.cap, WSULineCapRound)
        XCTAssertEqual(stroke.join, WSULineJoinBevel)
        XCTAssertEqual(stroke.dash_count, 2)
        XCTAssertEqual(stroke.dashes?[0], 3)
        XCTAssertEqual(stroke.dash_phase, 0.5)
        let solid = arena.strokeStyle(StrokeStyle()).pointee
        XCTAssertNil(solid.dashes, "a solid line passes no dashes")

        let unlimited = arena.layoutOptions(TextLayoutOptions()).pointee
        XCTAssertEqual(unlimited.line_limit, 0, "no line limit is 0")
        let limited = arena.layoutOptions(TextLayoutOptions(alignment: .trailing, lineLimit: 2, truncation: .middle,
                                                            lineSpacing: 3, minimumScaleFactor: 0.5)).pointee
        XCTAssertEqual(limited.alignment, WSUTextAlignmentTrailing)
        XCTAssertEqual(limited.line_limit, 2)
        XCTAssertEqual(limited.truncation, WSUTruncationMiddle)
        XCTAssertEqual(limited.line_spacing, 3)
        XCTAssertEqual(limited.minimum_scale_factor, 0.5)
    }

    func testAccessibilityAndDataItems() {
        let arena = CallArena()
        let info = arena.accessibility(PlatformAccessibility(role: .slider, label: "Volume", identifier: "volume",
                                                             range: AccessibilityRange(value: 3, minimum: 0, maximum: 10)))
            .pointee
        XCTAssertEqual(info.role, WSUAccessibilityRoleSlider)
        XCTAssertEqual(info.label.map { String(cString: $0) }, "Volume")
        XCTAssertNil(info.value)
        XCTAssertTrue(info.has_range)
        XCTAssertEqual(info.range_maximum, 10)

        let items = [DataItem(type: "public.utf8-plain-text", data: Data("hi".utf8)), DataItem(type: "x", data: Data())]
        let converted = arena.dataItems(items)
        XCTAssertEqual(converted?[0].type.map { String(cString: $0) }, "public.utf8-plain-text")
        XCTAssertEqual(converted?[0].length, 2)
        XCTAssertEqual(converted?[0].bytes?[1], UInt8(ascii: "i"))
        XCTAssertEqual(converted?[1].length, 0)
        XCTAssertNil(arena.dataItems([]))
    }

    func testPathKeysHashEqualPathsAlike() {
        let a = PlatformPath([.move(to: CGPoint(x: 1, y: 2)), .line(to: CGPoint(x: 3, y: 4)), .closeSubpath,
                              .roundedRect(CGRect(x: 0, y: 0, width: 10, height: 5), cornerSize: CGSize(width: 2, height: 2),
                                           continuous: true)])
        let b = PlatformPath(a.elements)
        var c = a
        c.elements[1] = .line(to: CGPoint(x: 3, y: 5))
        XCTAssertEqual(PathKey(path: a), PathKey(path: b))
        XCTAssertEqual(PathKey(path: a).hashValue, PathKey(path: b).hashValue)
        XCTAssertNotEqual(PathKey(path: a), PathKey(path: c))
    }
}
