import Foundation
import WSUAppKit
import WSUCoreGraphics

/// How the layers of a symbol image are coloured.
public struct SymbolRenderingMode: Hashable, Sendable {
    internal let _raw: Int

    /// One colour for the whole symbol.
    public static let monochrome = SymbolRenderingMode(_raw: 0)
    /// The symbol's own colours.
    public static let multicolor = SymbolRenderingMode(_raw: 1)
    /// Shades of the foreground style, one per layer.
    public static let hierarchical = SymbolRenderingMode(_raw: 2)
    /// One foreground style per layer.
    public static let palette = SymbolRenderingMode(_raw: 3)
}

/// A view that shows an image: a named asset, a system symbol, or a platform image.
public struct Image: Equatable, Sendable {
    public typealias Body = Never

    /// The orientation of an image's pixels.
    public enum Orientation: UInt8, CaseIterable, Hashable, Sendable {
        case up = 1, upMirrored = 2, down = 3, downMirrored = 4
        case leftMirrored = 5, right = 6, rightMirrored = 7, left = 8
    }

    /// Whether an image is drawn with its own colours or as a mask for the foreground style.
    public enum TemplateRenderingMode: Hashable, Sendable {
        case template, original
    }

    /// The quality of the scaling of an image.
    public enum Interpolation: Hashable, Sendable {
        case none, low, medium, high
    }

    /// How a resizable image fills a space larger than itself.
    public enum ResizingMode: Hashable, Sendable {
        case tile, stretch
    }

    /// The size of a symbol image relative to the text around it.
    public enum Scale: Hashable, Sendable {
        case small, medium, large
    }

    internal enum Source: Equatable, Sendable {
        case named(String, bundle: _IdentityBox<Bundle>?)
        /// A system symbol, by its SF Symbols name. The name is mapped to a
        /// glyph available on this platform when the image is drawn.
        case system(String, variableValue: Double?)
        case platform(_IdentityBox<NSImage>)
        case cgImage(_IdentityBox<CGImage>, scale: CGFloat, orientation: Orientation)
    }

    internal struct Resizing: Equatable, Sendable {
        var capInsets: EdgeInsets
        var mode: ResizingMode
    }

    internal var _source: Source
    /// The accessibility label, or nil for a decorative image.
    internal var _label: Text?
    internal var _isDecorative = false
    internal var _resizing: Resizing?
    internal var _renderingMode: TemplateRenderingMode?
    internal var _interpolation: Interpolation?
    internal var _isAntialiased: Bool?
    internal var _symbolRenderingMode: SymbolRenderingMode?

    /// An image from an asset catalogue, labelled with its name.
    public init(_ name: String, bundle: Bundle? = nil) {
        _source = .named(name, bundle: bundle.map(_IdentityBox.init))
    }

    /// An image from an asset catalogue, with an accessibility label.
    public init(_ name: String, bundle: Bundle? = nil, label: Text) {
        _source = .named(name, bundle: bundle.map(_IdentityBox.init))
        _label = label
    }

    /// An image from an asset catalogue that accessibility ignores.
    public init(decorative name: String, bundle: Bundle? = nil) {
        _source = .named(name, bundle: bundle.map(_IdentityBox.init))
        _isDecorative = true
    }

    /// A system symbol image.
    public init(systemName: String) {
        _source = .system(systemName, variableValue: nil)
    }

    /// A system symbol image drawn at a variable value from 0 to 1.
    public init(systemName: String, variableValue: Double?) {
        _source = .system(systemName, variableValue: variableValue)
    }

    /// An image from an AppKit image.
    public init(nsImage: NSImage) {
        _source = .platform(_IdentityBox(nsImage))
    }

    /// An image from a Core Graphics image, with an accessibility label.
    public init(_ cgImage: CGImage, scale: CGFloat, orientation: Orientation = .up, label: Text) {
        _source = .cgImage(_IdentityBox(cgImage), scale: scale, orientation: orientation)
        _label = label
    }

    /// An image from a Core Graphics image that accessibility ignores.
    public init(decorative cgImage: CGImage, scale: CGFloat, orientation: Orientation = .up) {
        _source = .cgImage(_IdentityBox(cgImage), scale: scale, orientation: orientation)
        _isDecorative = true
    }

    /// Lets the image stretch or tile to fill the space it is given.
    public func resizable(capInsets: EdgeInsets = EdgeInsets(), resizingMode: ResizingMode = .stretch) -> Image {
        var copy = self
        copy._resizing = Resizing(capInsets: capInsets, mode: resizingMode)
        return copy
    }

    public func renderingMode(_ renderingMode: TemplateRenderingMode?) -> Image {
        var copy = self
        copy._renderingMode = renderingMode
        return copy
    }

    public func interpolation(_ interpolation: Interpolation) -> Image {
        var copy = self
        copy._interpolation = interpolation
        return copy
    }

    public func antialiased(_ isAntialiased: Bool) -> Image {
        var copy = self
        copy._isAntialiased = isAntialiased
        return copy
    }

    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> Image {
        var copy = self
        copy._symbolRenderingMode = mode
        return copy
    }
}

extension Image: View, _PrimitiveView {}
