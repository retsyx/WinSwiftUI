import Foundation

// Value types that cross the platform seam. They mirror the plain structs of
// Bridge/include/WSUBridge.h, in Swift form: strings and arrays instead of
// pointers and counts, option sets instead of bit masks.
//
// Geometry is in points, origin at the top left, y growing downward. AppKit's
// bottom-left convention is converted by the AppKit shim, not here.

// MARK: Colour, transform, paths

/// A straight (not premultiplied) sRGB colour with alpha, components 0 to 1.
public struct PlatformColor: Hashable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float
    public var alpha: Float

    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let clear = PlatformColor(red: 0, green: 0, blue: 0, alpha: 0)
    public static let black = PlatformColor(red: 0, green: 0, blue: 0)
    public static let white = PlatformColor(red: 1, green: 1, blue: 1)
}

/// A 2D affine transform: x' = a*x + c*y + tx, y' = b*x + d*y + ty.
public struct PlatformTransform: Hashable, Sendable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public var isIdentity: Bool { self == .identity }
}

/// Distances in from the four edges of a rectangle, in points.
public struct PlatformInsets: Hashable, Sendable {
    public var top: Double
    public var leading: Double
    public var bottom: Double
    public var trailing: Double

    public init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public static let zero = PlatformInsets()
}

/// A path, as the list of steps that build it.
public struct PlatformPath: Equatable, Sendable {
    public enum Element: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
        case rect(CGRect)
        /// `continuous` asks for the smooth corner shape of Apple's rounded rectangles.
        case roundedRect(CGRect, cornerSize: CGSize, continuous: Bool)
        case ellipse(in: CGRect)
        case arc(center: CGPoint, radius: Double, startAngle: Double, endAngle: Double, clockwise: Bool)
    }

    public var elements: [Element]

    public init(_ elements: [Element] = []) {
        self.elements = elements
    }

    public var isEmpty: Bool { elements.isEmpty }

    public static func rect(_ rect: CGRect) -> PlatformPath { PlatformPath([.rect(rect)]) }
}

// MARK: Painting

public struct GradientStop: Equatable, Sendable {
    public var color: PlatformColor
    /// 0 at the gradient's start, 1 at its end.
    public var location: Double

    public init(color: PlatformColor, location: Double) {
        self.color = color
        self.location = location
    }
}

/// What a shape is filled or stroked with. Gradient geometry is in unit
/// coordinates of the shape's bounds, except radii, which are in points.
public enum Paint: Equatable, Sendable {
    case color(PlatformColor)
    case linearGradient(stops: [GradientStop], start: CGPoint, end: CGPoint)
    case radialGradient(stops: [GradientStop], center: CGPoint, startRadius: Double, endRadius: Double)
    /// Angles in radians, clockwise from the positive x axis.
    case angularGradient(stops: [GradientStop], center: CGPoint, startAngle: Double, endAngle: Double)
    /// A translucent system material showing what is behind the window:
    /// 0 thinnest to 4 thickest.
    case material(thickness: Int)
}

public enum LineCap: Int32, Sendable { case butt, round, square }
public enum LineJoin: Int32, Sendable { case miter, round, bevel }

public struct StrokeStyle: Equatable, Sendable {
    public var lineWidth: Double
    public var cap: LineCap
    public var join: LineJoin
    public var miterLimit: Double
    /// Alternating dash and gap lengths; empty for a solid line.
    public var dashes: [Double]
    public var dashPhase: Double

    public init(lineWidth: Double = 1, cap: LineCap = .butt, join: LineJoin = .miter, miterLimit: Double = 10,
                dashes: [Double] = [], dashPhase: Double = 0) {
        self.lineWidth = lineWidth
        self.cap = cap
        self.join = join
        self.miterLimit = miterLimit
        self.dashes = dashes
        self.dashPhase = dashPhase
    }
}

public struct PlatformShadow: Equatable, Sendable {
    public var color: PlatformColor
    public var radius: Double
    public var offset: CGSize

    public init(color: PlatformColor, radius: Double, offset: CGSize) {
        self.color = color
        self.radius = radius
        self.offset = offset
    }
}

// MARK: Text

public enum FontDesign: Int32, Sendable { case `default`, monospaced, rounded, serif }

public struct FontDescription: Hashable, Sendable {
    /// A family name, or nil for the system UI font.
    public var family: String?
    /// In points.
    public var size: Double
    /// 100 to 900; 400 is regular, 600 semibold, 700 bold.
    public var weight: Int
    public var isItalic: Bool
    public var design: FontDesign
    /// Digits of equal width.
    public var hasMonospacedDigits: Bool

    public init(family: String? = nil, size: Double, weight: Int = 400, isItalic: Bool = false,
                design: FontDesign = .default, hasMonospacedDigits: Bool = false) {
        self.family = family
        self.size = size
        self.weight = weight
        self.isItalic = isItalic
        self.design = design
        self.hasMonospacedDigits = hasMonospacedDigits
    }
}

public struct FontMetrics: Equatable, Sendable {
    public var ascent: Double
    public var descent: Double
    public var leading: Double
    public var capHeight: Double
    public var xHeight: Double
    public var lineHeight: Double

    public init(ascent: Double, descent: Double, leading: Double, capHeight: Double, xHeight: Double, lineHeight: Double) {
        self.ascent = ascent
        self.descent = descent
        self.leading = leading
        self.capHeight = capHeight
        self.xHeight = xHeight
        self.lineHeight = lineHeight
    }
}

/// A stretch of text with one set of attributes.
public struct TextRun: Equatable, Sendable {
    public var text: String
    public var font: FontDescription
    public var color: PlatformColor
    public var isUnderlined: Bool
    public var isStruckThrough: Bool
    /// Extra space between characters, in points.
    public var tracking: Double
    /// A colour behind the run, for an attributed string's `backgroundColor`;
    /// nil for none. It fills the run's width on each line the run is on, as
    /// high as the line without the line spacing, under the text of every
    /// run, and changes no measurement.
    public var backgroundColor: PlatformColor?

    public init(_ text: String, font: FontDescription, color: PlatformColor, isUnderlined: Bool = false,
                isStruckThrough: Bool = false, tracking: Double = 0, backgroundColor: PlatformColor? = nil) {
        self.text = text
        self.font = font
        self.color = color
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.tracking = tracking
        self.backgroundColor = backgroundColor
    }
}

public enum TextAlignment: Int32, Sendable { case leading, center, trailing }
public enum TextTruncation: Int32, Sendable {
    case tail, head, middle
    /// Text that does not fit is cut off at the frame's edge, with no
    /// ellipsis. It measures as tail truncation does.
    case clip
}

public struct TextLayoutOptions: Equatable, Sendable {
    public var alignment: TextAlignment
    /// Nil for no limit.
    public var lineLimit: Int?
    public var truncation: TextTruncation
    /// Extra space between lines, in points.
    public var lineSpacing: Double
    /// The smallest factor the text may be shrunk by to fit; 1 means never.
    public var minimumScaleFactor: Double

    public init(alignment: TextAlignment = .leading, lineLimit: Int? = nil, truncation: TextTruncation = .tail,
                lineSpacing: Double = 0, minimumScaleFactor: Double = 1) {
        self.alignment = alignment
        self.lineLimit = lineLimit
        self.truncation = truncation
        self.lineSpacing = lineSpacing
        self.minimumScaleFactor = minimumScaleFactor
    }
}

// MARK: Input

public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift = Modifiers(rawValue: 1 << 0)
    public static let control = Modifiers(rawValue: 1 << 1)
    /// Alt on Windows; Option in macOS terms.
    public static let alt = Modifiers(rawValue: 1 << 2)
    /// The Windows key. Not delivered to apps in most combinations.
    public static let windows = Modifiers(rawValue: 1 << 3)
    public static let capsLock = Modifiers(rawValue: 1 << 4)
}

public struct PointerButtons: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let primary = PointerButtons(rawValue: 1 << 0)
    public static let secondary = PointerButtons(rawValue: 1 << 1)
    public static let middle = PointerButtons(rawValue: 1 << 2)
}

public enum PointerDevice: Int32, Sendable { case mouse, touchpad, touch, pen }

public struct PointerEvent: Equatable, Sendable {
    /// In the receiving element's coordinates.
    public var location: CGPoint
    /// In the window's content coordinates.
    public var windowLocation: CGPoint
    /// The button that went down or up; empty for moves.
    public var button: PointerButtons
    /// Every button held.
    public var buttons: PointerButtons
    public var modifiers: Modifiers
    /// 1 for a single press, 2 for a double press, and so on.
    public var clickCount: Int
    public var device: PointerDevice
    /// Seconds on a monotonic clock.
    public var timestamp: Double
    /// On a press: the press activated its window (the window was not active
    /// when the button went down), for AppKit's `acceptsFirstMouse`. The
    /// window's activation is reported before the press. False on every
    /// other event.
    public var activatedWindow: Bool

    public init(location: CGPoint, windowLocation: CGPoint, button: PointerButtons = [], buttons: PointerButtons = [],
                modifiers: Modifiers = [], clickCount: Int = 1, device: PointerDevice = .mouse, timestamp: Double = 0,
                activatedWindow: Bool = false) {
        self.location = location
        self.windowLocation = windowLocation
        self.button = button
        self.buttons = buttons
        self.modifiers = modifiers
        self.clickCount = clickCount
        self.device = device
        self.timestamp = timestamp
        self.activatedWindow = activatedWindow
    }
}

/// Where an event stands in a gesture, as AppKit's `NSEvent.Phase` says it.
public enum GesturePhase: Int32, Sendable {
    /// Not part of a gesture: a mouse wheel's notch, for one.
    case none
    case began
    case changed
    case ended
    /// The system took the gesture over, or it was interrupted.
    case cancelled
}

public struct ScrollEvent: Equatable, Sendable {
    public var location: CGPoint
    public var windowLocation: CGPoint
    /// In points. Positive y scrolls content down, towards its start.
    public var delta: CGSize
    /// True for a touchpad's fine-grained deltas, false for wheel notches.
    public var isPrecise: Bool
    public var modifiers: Modifiers
    public var timestamp: Double
    /// A mouse wheel's notches have no phase: both phases are `.none`.
    /// Scrolling with fingers is a gesture: `.began` with its first event,
    /// `.changed` while the fingers move, `.ended` when they lift
    /// (`.cancelled` if the system takes it over). Scrolling that goes on by
    /// inertia follows with `phase` `.none` and `momentumPhase` `.began`,
    /// `.changed` and `.ended`.
    public var phase: GesturePhase
    public var momentumPhase: GesturePhase

    public init(location: CGPoint, windowLocation: CGPoint, delta: CGSize, isPrecise: Bool = false,
                modifiers: Modifiers = [], timestamp: Double = 0, phase: GesturePhase = .none,
                momentumPhase: GesturePhase = .none) {
        self.location = location
        self.windowLocation = windowLocation
        self.delta = delta
        self.isPrecise = isPrecise
        self.modifiers = modifiers
        self.timestamp = timestamp
        self.phase = phase
        self.momentumPhase = momentumPhase
    }
}

public struct MagnifyEvent: Equatable, Sendable {
    public var location: CGPoint
    public var windowLocation: CGPoint
    /// The change in scale since the last event; 0.05 means 5% larger.
    public var magnification: Double
    public var modifiers: Modifiers
    public var timestamp: Double
    /// `.began` with the pinch's first event, `.changed` while it goes on,
    /// `.ended` when the fingers lift, `.cancelled` if the system takes it
    /// over; `.none` for a magnification that is no gesture.
    public var phase: GesturePhase

    public init(location: CGPoint, windowLocation: CGPoint, magnification: Double, modifiers: Modifiers = [],
                timestamp: Double = 0, phase: GesturePhase = .none) {
        self.location = location
        self.windowLocation = windowLocation
        self.magnification = magnification
        self.modifiers = modifiers
        self.timestamp = timestamp
        self.phase = phase
    }
}

public struct KeyEvent: Equatable, Sendable {
    /// A Windows virtual-key code.
    public var virtualKey: UInt32
    /// The hardware scan code, which identifies a physical key.
    public var scanCode: UInt32
    /// The text the key produces with the current modifiers, or "".
    public var characters: String
    /// The text it produces with no modifiers but Shift.
    public var charactersIgnoringModifiers: String
    public var modifiers: Modifiers
    public var isRepeat: Bool
    public var timestamp: Double

    public init(virtualKey: UInt32, scanCode: UInt32 = 0, characters: String = "", charactersIgnoringModifiers: String = "",
                modifiers: Modifiers = [], isRepeat: Bool = false, timestamp: Double = 0) {
        self.virtualKey = virtualKey
        self.scanCode = scanCode
        self.characters = characters
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.modifiers = modifiers
        self.isRepeat = isRepeat
        self.timestamp = timestamp
    }
}

public enum PlatformCursor: Int32, Sendable {
    case arrow, iBeam, pointingHand, openHand, closedHand, crosshair, resizeLeftRight, resizeUpDown, notAllowed
}

// MARK: Accessibility

public enum AccessibilityRole: Int32, Sendable {
    case none, button, text, image, group, list, listItem, header, toggle, slider, link
}

public enum AccessibilityToggleState: Int32, Sendable { case none, off, on, mixed }

/// A number and its limits, for a slider.
public struct AccessibilityRange: Equatable, Sendable {
    public var value: Double
    public var minimum: Double
    public var maximum: Double

    public init(value: Double, minimum: Double, maximum: Double) {
        self.value = value
        self.minimum = minimum
        self.maximum = maximum
    }
}

public struct PlatformAccessibility: Equatable, Sendable {
    public var role: AccessibilityRole
    public var label: String?
    public var value: String?
    public var hint: String?
    /// A stable identifier for UI tests.
    public var identifier: String?
    /// Hidden from assistive technology, with everything inside.
    public var isHidden: Bool
    /// The default action is available; invoking it calls `InputHandlers.accessibilityActivated`.
    public var hasAction: Bool
    /// For role `toggle`: its state.
    public var toggleState: AccessibilityToggleState
    /// For role `slider`: the number and its limits, read-only to assistive technology.
    public var range: AccessibilityRange?
    /// Selected, as a list row, a tab or a segment is.
    public var isSelected: Bool
    /// Named actions beyond the default one, in order, as
    /// `accessibilityCustomActions` lists them. Invoking one calls
    /// `InputHandlers.accessibilityAction` with its index.
    public var customActions: [String]
    /// The element stands for everything inside it: assistive technology
    /// sees it as one element, with its own label and value, and does not
    /// see the elements inside it.
    public var standsForChildren: Bool

    public init(role: AccessibilityRole = .none, label: String? = nil, value: String? = nil, hint: String? = nil,
                identifier: String? = nil, isHidden: Bool = false, hasAction: Bool = false,
                toggleState: AccessibilityToggleState = .none, range: AccessibilityRange? = nil,
                isSelected: Bool = false, customActions: [String] = [], standsForChildren: Bool = false) {
        self.role = role
        self.label = label
        self.value = value
        self.hint = hint
        self.identifier = identifier
        self.isHidden = isHidden
        self.hasAction = hasAction
        self.toggleState = toggleState
        self.range = range
        self.isSelected = isSelected
        self.customActions = customActions
        self.standsForChildren = standsForChildren
    }
}

// MARK: Data transfer

/// One representation of a clipboard or drag item. `type` is a uniform type
/// identifier such as "public.utf8-plain-text", "public.file-url" or
/// "public.png". A list of files is "public.file-url" with newline-separated URLs.
public struct DataItem: Equatable, Sendable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct DragOperations: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let copy = DragOperations(rawValue: 1 << 0)
    public static let link = DragOperations(rawValue: 1 << 1)
    public static let move = DragOperations(rawValue: 1 << 2)
}

/// A file or folder a drag offers other applications that is made only when
/// one of them takes the drop, as AppKit's file promises are.
///
/// When the drag is released over another application's target that takes
/// it, the platform calls `write` once, on the main thread, with `url`: a
/// path where nothing is yet, named `name`, in a folder of the drag's own in
/// the application's temporary folder. The writer makes the file or folder
/// there, on whatever queue it likes, and calls `completion` once, from any
/// thread: nil when it is written, or the error that stopped it. The drop is
/// made when every promise has completed, and the target is given what was
/// written; when nothing was, the drag ends with no operation. The platform
/// removes the folder once the target has had the files. A drop inside the
/// application writes nothing: its targets read the drag's items.
public struct FilePromise {
    /// The file's or folder's name, without a folder. The platform replaces
    /// characters its file system does not allow in a name.
    public var name: String
    public var write: @MainActor (_ url: URL, _ completion: @escaping @Sendable (Error?) -> Void) -> Void

    public init(name: String, write: @escaping @MainActor (_ url: URL, _ completion: @escaping @Sendable (Error?) -> Void) -> Void) {
        self.name = name
        self.write = write
    }
}

// MARK: Images

/// Pixels read back from the platform: 8 bits per channel, BGRA order,
/// premultiplied alpha, sRGB.
public struct PlatformBitmap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int
    public var data: Data
    /// Pixels per point.
    public var scale: Double

    public init(width: Int, height: Int, bytesPerRow: Int, data: Data, scale: Double = 1) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.data = data
        self.scale = scale
    }

    /// The colour of one pixel, as stored (premultiplied).
    public func pixel(x: Int, y: Int) -> (blue: UInt8, green: UInt8, red: UInt8, alpha: UInt8) {
        let offset = y * bytesPerRow + x * 4
        return data.withUnsafeBytes { ($0[offset], $0[offset + 1], $0[offset + 2], $0[offset + 3]) }
    }
}

public enum PixelFormat: Int32, Sendable {
    /// 8 bits per channel, premultiplied alpha, sRGB.
    case bgra8Premultiplied
    case rgba8Premultiplied
}

public enum ImageInterpolation: Int32, Sendable { case `default`, none, high }

// MARK: System

public enum PlatformTheme: Int32, Sendable { case system, light, dark }

/// How a window asks for the attention of a user who works in another
/// program (`PlatformWindow.requestAttention(_:)`).
public enum PlatformAttention: Int32, Sendable {
    /// Its taskbar button flashes a few times, and then stays lit.
    case informational = 1
    /// Its taskbar button flashes until the window is in front.
    case critical = 2
}

public struct SystemAppearance: Equatable, Sendable {
    public var isDark: Bool
    public var isHighContrast: Bool
    public var reducesMotion: Bool
    public var accent: PlatformColor

    public init(isDark: Bool, isHighContrast: Bool = false, reducesMotion: Bool = false, accent: PlatformColor) {
        self.isDark = isDark
        self.isHighContrast = isHighContrast
        self.reducesMotion = reducesMotion
        self.accent = accent
    }
}

public struct ScreenInfo: Equatable, Sendable {
    /// In points, in the virtual desktop's coordinate space.
    public var frame: CGRect
    /// `frame` minus the taskbar and docked bars.
    public var workArea: CGRect
    /// Pixels per point.
    public var scale: Double
    public var isPrimary: Bool

    public init(frame: CGRect, workArea: CGRect, scale: Double, isPrimary: Bool) {
        self.frame = frame
        self.workArea = workArea
        self.scale = scale
        self.isPrimary = isPrimary
    }
}
