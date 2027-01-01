// Small value types shared across the module.

import ShimSupport
import WSUPlatform

/// A name that identifies a user interface element, such as a window or a view.
public struct NSUserInterfaceItemIdentifier: RawRepresentable, Hashable, Sendable {
    public var rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// An object that carries an identifier for interface restoration and lookup.
@preconcurrency @MainActor public protocol NSUserInterfaceItemIdentification {
    var identifier: NSUserInterfaceItemIdentifier? { get set }
}

/// The direction in which interface elements are laid out.
public enum NSUserInterfaceLayoutDirection: Int, Sendable {
    case leftToRight = 0
    case rightToLeft = 1
}

/// The axis along which interface elements are laid out.
public enum NSUserInterfaceLayoutOrientation: Int, Sendable {
    case horizontal = 0
    case vertical = 1
}

/// How a focus ring is drawn around a view.
public enum NSFocusRingType: UInt, Sendable {
    case `default` = 0
    case none = 1
    case exterior = 2
}

/// The border drawn around a scroll view or box.
public enum NSBorderType: UInt, Sendable {
    case noBorder = 0
    case lineBorder = 1
    case bezelBorder = 2
    case grooveBorder = 3
}

/// How text that does not fit its container is wrapped or truncated.
public enum NSLineBreakMode: UInt, Sendable {
    case byWordWrapping = 0
    case byCharWrapping = 1
    case byClipping = 2
    case byTruncatingHead = 3
    case byTruncatingTail = 4
    case byTruncatingMiddle = 5
}

/// Horizontal alignment of text. The raw values are those of Apple silicon
/// Macs, where `center` is 1 and `right` is 2.
public enum NSTextAlignment: Int, Sendable {
    case left = 0
    case center = 1
    case right = 2
    case justified = 3
    case natural = 4
}

/// The base writing direction of a paragraph.
public enum NSWritingDirection: Int, Sendable {
    case natural = -1
    case leftToRight = 0
    case rightToLeft = 1
}

/// How an image is scaled to fit its frame.
public enum NSImageScaling: UInt, Sendable {
    case scaleProportionallyDown = 0
    case scaleAxesIndependently = 1
    case scaleNone = 2
    case scaleProportionallyUpOrDown = 3
}

/// Where an image is placed in its frame.
public enum NSImageAlignment: UInt, Sendable {
    case alignCenter = 0
    case alignTop = 1
    case alignTopLeft = 2
    case alignTopRight = 3
    case alignLeft = 4
    case alignBottom = 5
    case alignBottomLeft = 6
    case alignBottomRight = 7
    case alignRight = 8
}

/// How a source image is combined with what is already drawn.
public enum NSCompositingOperation: UInt, Sendable {
    case clear = 0
    case copy = 1
    case sourceOver = 2
    case sourceIn = 3
    case sourceOut = 4
    case sourceAtop = 5
    case destinationOver = 6
    case destinationIn = 7
    case destinationOut = 8
    case destinationAtop = 9
    case xor = 10
    case plusDarker = 11
    case plusLighter = 13
    case multiply = 14
    case screen = 15
    case overlay = 16
}

extension NSBezierPath {
    /// The rule that decides which regions a path encloses.
    public enum WindingRule: UInt, Sendable {
        case nonZero = 0
        case evenOdd = 1
    }

    public enum LineCapStyle: UInt, Sendable {
        case butt = 0
        case round = 1
        case square = 2
    }

    public enum LineJoinStyle: UInt, Sendable {
        case miter = 0
        case round = 1
        case bevel = 2
    }

    public enum ElementType: UInt, Sendable {
        case moveTo = 0
        case lineTo = 1
        case curveTo = 2
        case closePath = 3
    }
}

/// A named look for the interface, such as light or dark.
open class NSAppearance: NSObject, @unchecked Sendable {
    public struct Name: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let aqua = Name("NSAppearanceNameAqua")
        public static let darkAqua = Name("NSAppearanceNameDarkAqua")
        public static let vibrantLight = Name("NSAppearanceNameVibrantLight")
        public static let vibrantDark = Name("NSAppearanceNameVibrantDark")
        public static let accessibilityHighContrastAqua = Name("NSAppearanceNameAccessibilityAqua")
        public static let accessibilityHighContrastDarkAqua = Name("NSAppearanceNameAccessibilityDarkAqua")
        public static let accessibilityHighContrastVibrantLight = Name("NSAppearanceNameAccessibilityVibrantLight")
        public static let accessibilityHighContrastVibrantDark = Name("NSAppearanceNameAccessibilityVibrantDark")
    }

    public let name: Name

    /// Creates one of the built-in appearances. Returns nil for an unknown name.
    public init?(named name: Name) {
        let known: Set<Name> = [
            .aqua, .darkAqua, .vibrantLight, .vibrantDark,
            .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark,
        ]
        guard known.contains(name) else { return nil }
        self.name = name
        super.init()
    }

    /// The appearance that drawing resolves against now: the one set by
    /// `performAsCurrentDrawingAppearance(_:)`, or the system's.
    open class func currentDrawing() -> NSAppearance {
        if let current = Thread.current.threadDictionary[_currentDrawingKey] as? NSAppearance { return current }
        return _system()
    }

    private static let _currentDrawingKey = "WSUAppKit.NSAppearance.currentDrawing"

    /// The appearance that matches the system's theme and contrast setting.
    static func _system() -> NSAppearance {
        let system = _SystemLook.current
        let name: Name
        switch (system.isDark, system.isHighContrast) {
        case (false, false): name = .aqua
        case (true, false): name = .darkAqua
        case (false, true): name = .accessibilityHighContrastAqua
        case (true, true): name = .accessibilityHighContrastDarkAqua
        }
        return NSAppearance(named: name)!
    }

    /// Whether this is one of the dark appearances.
    var _isDark: Bool {
        [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark].contains(name)
    }

    /// The first of `appearances` that this appearance most closely matches.
    open func bestMatch(from appearances: [Name]) -> Name? {
        if appearances.contains(name) { return name }
        let dark: Set<Name> = [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]
        let wantsDark = dark.contains(name)
        return appearances.first { dark.contains($0) == wantsDark }
    }

    /// Runs `block` with this appearance as the one that drawing resolves against.
    open func performAsCurrentDrawingAppearance(_ block: () -> Void) {
        let storage = Thread.current.threadDictionary
        let outer = storage[NSAppearance._currentDrawingKey]
        storage[NSAppearance._currentDrawingKey] = self
        defer { storage[NSAppearance._currentDrawingKey] = outer }
        block()
    }

    open override func isEqual(_ object: Any?) -> Bool {
        (object as? NSAppearance)?.name == name
    }

    open override var hash: Int { name.hashValue }
}

/// What the system looks like: its theme, contrast and accent colour.
///
/// Colours resolve on any thread, also while the main one waits for that
/// thread, so another thread is given what the main one saw last. The
/// application looks as its object is made, as it launches and whenever the
/// system's settings change; before that, in the `init()` of a SwiftUI app
/// say, another thread waits for the main one.
enum _SystemLook {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: SystemAppearance?

    static var current: SystemAppearance {
        if !Thread.isMainThread, let last = lock.withLock({ last }) { return last }
        return _onMain { refresh() }
    }

    @MainActor @discardableResult
    static func refresh() -> SystemAppearance {
        let now = Platform.current.appearance
        lock.withLock { last = now }
        return now
    }
}

/// An object whose appearance can be set and that reports the one in effect.
@preconcurrency @MainActor public protocol NSAppearanceCustomization: NSObjectProtocol {
    var appearance: NSAppearance? { get set }
    var effectiveAppearance: NSAppearance { get }
}

/// A sound that the application can play.
open class NSSound: NSObject {
    /// Plays the system alert sound.
    public class func beep() {
        _onMain { Platform.current.beep() }
    }
}
