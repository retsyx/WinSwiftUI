import Foundation
import ShimSupport
import WSUAppKit
import WSUCoreGraphics

/// A colour: explicit components, a named or system colour, or a platform
/// colour object. System and named colours resolve when they are drawn.
public struct Color: Hashable, Sendable {
    /// The colour spaces explicit components can be given in.
    public enum RGBColorSpace: Hashable, Sendable {
        case sRGB, sRGBLinear, displayP3
    }

    internal enum System: String, Hashable, Sendable {
        case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown
        case gray, primary, secondary, accentColor
    }

    internal indirect enum Storage: Hashable, Sendable {
        case rgba(RGBColorSpace, red: Double, green: Double, blue: Double, opacity: Double)
        case hsba(hue: Double, saturation: Double, brightness: Double, opacity: Double)
        case system(System)
        case named(String, bundle: _IdentityBox<Bundle>?)
        case platform(_IdentityBox<NSColor>)
        case cgColor(_IdentityBox<CGColor>)
        case opacity(Storage, Double)
    }

    internal var _storage: Storage

    internal init(_storage: Storage) { self._storage = _storage }

    /// A colour from red, green and blue components, each from 0 to 1.
    public init(_ colorSpace: RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) {
        _storage = .rgba(colorSpace, red: red, green: green, blue: blue, opacity: opacity)
    }

    /// A grey from a white level from 0 to 1.
    public init(_ colorSpace: RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) {
        _storage = .rgba(colorSpace, red: white, green: white, blue: white, opacity: opacity)
    }

    /// A colour from hue, saturation and brightness, each from 0 to 1.
    public init(hue: Double, saturation: Double, brightness: Double, opacity: Double = 1) {
        _storage = .hsba(hue: hue, saturation: saturation, brightness: brightness, opacity: opacity)
    }

    /// A colour from an asset catalogue.
    public init(_ name: String, bundle: Bundle? = nil) {
        _storage = .named(name, bundle: bundle.map(_IdentityBox.init))
    }

    /// A colour from a Core Graphics colour.
    public init(cgColor: CGColor) {
        _storage = .cgColor(_IdentityBox(cgColor))
    }

    public static let red = Color(_storage: .system(.red))
    public static let orange = Color(_storage: .system(.orange))
    public static let yellow = Color(_storage: .system(.yellow))
    public static let green = Color(_storage: .system(.green))
    public static let mint = Color(_storage: .system(.mint))
    public static let teal = Color(_storage: .system(.teal))
    public static let cyan = Color(_storage: .system(.cyan))
    public static let blue = Color(_storage: .system(.blue))
    public static let indigo = Color(_storage: .system(.indigo))
    public static let purple = Color(_storage: .system(.purple))
    public static let pink = Color(_storage: .system(.pink))
    public static let brown = Color(_storage: .system(.brown))
    public static let gray = Color(_storage: .system(.gray))
    public static let white = Color(.sRGB, white: 1)
    public static let black = Color(.sRGB, white: 0)
    public static let clear = Color(.sRGB, white: 0, opacity: 0)

    /// The colour of primary content, such as body text.
    public static let primary = Color(_storage: .system(.primary))

    /// The colour of secondary content.
    public static let secondary = Color(_storage: .system(.secondary))

    /// The app's accent colour.
    public static var accentColor: Color { Color(_storage: .system(.accentColor)) }

    /// Returns the colour with its opacity multiplied by `opacity`.
    public func opacity(_ opacity: Double) -> Color {
        switch _storage {
        case .rgba(let space, let red, let green, let blue, let alpha):
            return Color(space, red: red, green: green, blue: blue, opacity: alpha * opacity)
        case .hsba(let hue, let saturation, let brightness, let alpha):
            return Color(hue: hue, saturation: saturation, brightness: brightness, opacity: alpha * opacity)
        case .opacity(let base, let existing):
            return Color(_storage: .opacity(base, existing * opacity))
        default:
            return Color(_storage: .opacity(_storage, opacity))
        }
    }

    /// The colour's sRGB components and opacity, when it was made from
    /// explicit components. Nil for system, named and platform colours, which
    /// need an environment or the platform to resolve.
    internal var _explicitSRGB: (red: Double, green: Double, blue: Double, opacity: Double)? {
        switch _storage {
        case .rgba(.sRGB, let red, let green, let blue, let opacity):
            return (red, green, blue, opacity)
        case .hsba(let hue, let saturation, let brightness, let opacity):
            let rgb = Color._rgb(hue: hue, saturation: saturation, brightness: brightness)
            return (rgb.red, rgb.green, rgb.blue, opacity)
        case .opacity(let base, let factor):
            guard let inner = Color(_storage: base)._explicitSRGB else { return nil }
            return (inner.red, inner.green, inner.blue, inner.opacity * factor)
        default:
            return nil
        }
    }

    /// The standard conversion from hue, saturation and brightness to RGB.
    internal static func _rgb(hue: Double, saturation: Double, brightness: Double) -> (red: Double, green: Double, blue: Double) {
        guard saturation > 0 else { return (brightness, brightness, brightness) }
        let scaled = (hue - hue.rounded(.down)) * 6
        let sector = Int(scaled) % 6
        let fraction = scaled - Double(Int(scaled))
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * fraction)
        let t = brightness * (1 - saturation * (1 - fraction))
        switch sector {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }

    /// The Core Graphics colour, or nil for a colour that depends on the
    /// environment: a system or named colour.
    public var cgColor: CGColor? {
        switch _storage {
        case .cgColor(let box): return box.object
        case .system, .named: return nil
        // Making a colour object from components needs Core Graphics's API.
        case .rgba, .hsba, .platform, .opacity: unimplemented()
        }
    }
}

extension Color: CustomStringConvertible {
    public var description: String {
        switch _storage {
        case .rgba(_, let red, let green, let blue, let opacity):
            func hex(_ value: Double) -> String {
                let byte = Int((min(max(value, 0), 1) * 255).rounded())
                return (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
            }
            return "#" + hex(red) + hex(green) + hex(blue) + hex(opacity)
        case .hsba(let hue, let saturation, let brightness, let opacity):
            return "hsba(\(hue), \(saturation), \(brightness), \(opacity))"
        case .system(let system):
            return system.rawValue
        case .named(let name, _):
            return "NamedColor(name: \"\(name)\")"
        case .platform(let box):
            return String(describing: box.object)
        case .cgColor(let box):
            return String(describing: box.object)
        case .opacity(let base, let opacity):
            return "\(Color(_storage: base).description) at \(opacity) opacity"
        }
    }
}

extension Color: ShapeStyle {}

extension Color: View, _PrimitiveView {
    public typealias Body = Never
}

/// Holds a reference so that a value type can compare and hash it by identity.
internal struct _IdentityBox<Object: AnyObject>: Hashable, @unchecked Sendable {
    let object: Object
    init(_ object: Object) { self.object = object }

    static func == (lhs: _IdentityBox, rhs: _IdentityBox) -> Bool { lhs.object === rhs.object }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(object)) }
}
