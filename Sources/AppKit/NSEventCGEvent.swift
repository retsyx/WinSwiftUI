import ShimSupport

// Conversion between AppKit events and Quartz events.

extension NSEvent {
    /// An event with the contents of a Quartz event, or nil when AppKit has
    /// no event of that kind. The event belongs to no window, so its
    /// `locationInWindow` is in screen coordinates.
    public convenience init?(cgEvent: CGEvent) {
        guard let type = EventType(rawValue: UInt(cgEvent.type.rawValue)) else { return nil }
        var record = _Record()
        record.type = type
        record.modifierFlags = ModifierFlags(rawValue: UInt(truncatingIfNeeded: cgEvent.flags.rawValue))
            .intersection(.deviceIndependentFlagsMask)
        record.timestamp = TimeInterval(cgEvent.timestamp) / 1_000_000_000

        // Quartz measures down from the top-left corner of the main display,
        // AppKit up from its bottom-left corner.
        let location = cgEvent.location
        guard let mainDisplay = NSScreen.screens.first else { return nil }
        record.locationInWindow = NSPoint(x: location.x, y: mainDisplay.frame.height - location.y)

        switch type {
        case .scrollWheel:
            let isContinuous = cgEvent.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            record.deltaY = CGFloat(cgEvent.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            record.deltaX = CGFloat(cgEvent.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
            record.deltaZ = CGFloat(cgEvent.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis3))
            record.hasPreciseScrollingDeltas = isContinuous
            if isContinuous {
                record.scrollingDeltaY = CGFloat(cgEvent.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                record.scrollingDeltaX = CGFloat(cgEvent.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
            } else {
                record.scrollingDeltaY = record.deltaY
                record.scrollingDeltaX = record.deltaX
            }
            record.phase = Phase(rawValue: UInt(truncatingIfNeeded: cgEvent.getIntegerValueField(.scrollWheelEventScrollPhase)))
            record.momentumPhase = Phase(
                rawValue: UInt(truncatingIfNeeded: cgEvent.getIntegerValueField(.scrollWheelEventMomentumPhase)))
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            record.eventNumber = Int(cgEvent.getIntegerValueField(.mouseEventNumber))
            record.clickCount = Int(cgEvent.getIntegerValueField(.mouseEventClickState))
            record.buttonNumber = Int(cgEvent.getIntegerValueField(.mouseEventButtonNumber))
            record.pressure = Float(cgEvent.getDoubleValueField(.mouseEventPressure))
            record.deltaX = CGFloat(cgEvent.getIntegerValueField(.mouseEventDeltaX))
            record.deltaY = CGFloat(cgEvent.getIntegerValueField(.mouseEventDeltaY))
        case .keyDown, .keyUp, .flagsChanged:
            // The characters of a key event come from the keyboard layout.
            unimplemented("NSEvent.init(cgEvent:) for a keyboard event")
        default:
            break
        }
        self.init(_record: record, window: nil)
    }

    /// A Quartz event with this event's contents.
    public var cgEvent: CGEvent? { unimplemented() }
}
