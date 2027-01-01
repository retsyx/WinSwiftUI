import XCTest
@testable import WSUCoreGraphics

final class CGEventTests: XCTestCase {
    func testPixelScrollEventCarriesPixelsAndLines() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: 60, wheel2: -25, wheel3: 7))
        XCTAssertEqual(event.type, .scrollWheel)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 60)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -25)
        // Ten pixels to the line.
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), 6)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis2), -2)
        XCTAssertEqual(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2), -2.5)
        // Only the first two wheels were asked for.
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis3), 0)
    }

    func testLineScrollEventIsNotContinuous() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: -3, wheel2: 0, wheel3: 0))
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventIsContinuous), 0)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -3)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -30)
    }

    func testAnEventIsMadeEmptyAndGivenATypeAndFields() throws {
        let saved = CGEvent._platformPointerLocation
        defer { CGEvent._platformPointerLocation = saved }
        CGEvent._platformPointerLocation = { CGPoint(x: 12, y: 34) }
        let event = try XCTUnwrap(CGEvent(source: nil))
        XCTAssertEqual(event.type, .null)
        XCTAssertEqual(event.location, CGPoint(x: 12, y: 34))
        event.type = .leftMouseDown
        event.setIntegerValueField(.mouseEventClickState, value: 2)
        XCTAssertEqual(event.type, .leftMouseDown)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 2)
    }

    func testWheelCountOutsideOneToThreeGivesNoEvent() {
        XCTAssertNil(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 0, wheel1: 1, wheel2: 0, wheel3: 0))
        XCTAssertNil(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 4, wheel1: 1, wheel2: 0, wheel3: 0))
    }

    /// A new event takes the pointer's position at its creation: the
    /// platform's, where one is installed.
    func testANewEventTakesThePointersPosition() throws {
        let saved = CGEvent._platformPointerLocation
        defer { CGEvent._platformPointerLocation = saved }
        CGEvent._platformPointerLocation = { CGPoint(x: 120, y: 45) }
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        CGEvent._platformPointerLocation = { CGPoint(x: 999, y: 999) }
        XCTAssertEqual(event.location, CGPoint(x: 120, y: 45), "where the pointer was when the event was made")
        event.location = CGPoint(x: 3, y: 4)
        XCTAssertEqual(event.location, CGPoint(x: 3, y: 4))
        // Without the platform's answer the system's cursor is read; nothing
        // is asserted of where the user's pointer is.
        CGEvent._platformPointerLocation = { nil }
        XCTAssertNotNil(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)?.location)
    }

    func testLocationFieldsAndFlagsAreKeptAndCopied() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState),
                                          units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        event.location = CGPoint(x: 350, y: 290)
        event.flags = [.maskCommand, .maskShift]
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.25)

        let copy = try XCTUnwrap(event.copy())
        event.location = .zero
        XCTAssertEqual(copy.location, CGPoint(x: 350, y: 290))
        XCTAssertEqual(copy.flags, [.maskCommand, .maskShift])
        XCTAssertEqual(copy.getIntegerValueField(.scrollWheelEventScrollPhase), 4)
        XCTAssertEqual(copy.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), 0.25)
        // Raw values that AppKit's event types and modifier flags share.
        XCTAssertEqual(CGEventType.scrollWheel.rawValue, 22)
        XCTAssertEqual(CGEventFlags.maskCommand.rawValue, 1 << 20)
    }

    /// As of a C enumeration: a number without a name makes a type and a field.
    func testTypesAndFieldsWithoutANameAreKept() throws {
        XCTAssertEqual(CGEventType(rawValue: 22), .scrollWheel)
        XCTAssertEqual(CGEventField(rawValue: 99), .scrollWheelEventScrollPhase)
        let event = try XCTUnwrap(CGEvent(source: nil))
        event.type = try XCTUnwrap(CGEventType(rawValue: 29))
        event.setIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 110)), value: 8)
        event.setDoubleValueField(try XCTUnwrap(CGEventField(rawValue: 113)), value: 0.25)
        let copy = try XCTUnwrap(event.copy())
        XCTAssertEqual(copy.type.rawValue, 29)
        XCTAssertEqual(copy.getIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 110))), 8)
        XCTAssertEqual(copy.getDoubleValueField(try XCTUnwrap(CGEventField(rawValue: 113))), 0.25)
        XCTAssertEqual(copy.getIntegerValueField(.mouseEventNumber), 0)
    }
}
