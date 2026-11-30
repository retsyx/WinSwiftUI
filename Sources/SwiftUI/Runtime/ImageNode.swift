import Foundation
import WSUAppKit
import WSUCoreGraphics

// The Image leaf, and the platform services it needs.

extension _Platform {
    /// A symbol as high as a line of text in the font, and as wide: a
    /// stand-in until the platform maps symbol names to glyphs. Small and
    /// large are three quarters and five quarters of medium; SF Symbols'
    /// own ratios are not documented.
    func symbolSize(_ name: String, font: Font?, scale: Image.Scale) -> CGSize {
        let line = measureText("M", font: font, lineLimit: 1, width: nil).height
        let factor: CGFloat
        switch scale {
        case .small: factor = 0.75
        case .medium: factor = 1
        case .large: factor = 1.25
        }
        return CGSize(width: line * factor, height: line * factor)
    }

    /// No asset catalogue until the platform provides one.
    func imageSize(named name: String, bundle: Bundle?) -> CGSize? { nil }
}

/// The node of an `Image`.
///
/// An image has a natural size: a bitmap's size in points, a named image's
/// size from the platform, a symbol's from its font. A plain image takes
/// its natural size whatever it is offered. A resizable image takes what it
/// is offered, with its natural size standing in for a missing dimension.
/// `scaledToFit()` and `scaledToFill()` are aspect-ratio modifiers around
/// the image: with no ratio given they keep the image's natural ratio.
///
/// The rendering mode, interpolation, antialiasing, symbol rendering mode,
/// cap insets and resizing mode do not change layout; they are kept on the
/// node for the drawing layer. A named image the platform does not know has
/// no size, as SwiftUI shows nothing for it.
@MainActor
internal final class _ImageNode: _ViewNode {
    private(set) var image: Image?
    /// The size the image takes when it is not resizable.
    private(set) var naturalSize: CGSize = .zero

    var isResizable: Bool { image?._resizing != nil }
    var capInsets: EdgeInsets? { image?._resizing?.capInsets }
    var resizingMode: Image.ResizingMode? { image?._resizing?.mode }
    /// Each of these is nil when the image does not set it, for the platform's default.
    var renderingMode: Image.TemplateRenderingMode? { image?._renderingMode }
    var interpolation: Image.Interpolation? { image?._interpolation }
    var isAntialiased: Bool? { image?._isAntialiased }
    /// The symbol rendering mode: the image's own, or else the environment's.
    var symbolRenderingMode: SymbolRenderingMode? { image?._symbolRenderingMode ?? environment.symbolRenderingMode }

    override func update(_ view: any View) {
        guard let image = view as? Image else { return }
        self.image = image
        naturalSize = Self.naturalSize(of: image, platform: host?.platform, environment: environment)
    }

    private static func naturalSize(of image: Image, platform: (any _Platform)?, environment: EnvironmentValues) -> CGSize {
        switch image._source {
        case .named(let name, let bundle):
            return platform?.imageSize(named: name, bundle: bundle?.object) ?? .zero
        case .system(let name, _):
            return platform?.symbolSize(name, font: environment.font, scale: environment.imageScale) ?? .zero
        case .platform(let box):
            return box.object.size
        case .cgImage(let box, let scale, let orientation):
            let scale = scale > 0 ? scale : 1
            let width = CGFloat(box.object.width) / scale, height = CGFloat(box.object.height) / scale
            switch orientation {
            case .left, .leftMirrored, .right, .rightMirrored: return CGSize(width: height, height: width)
            default: return CGSize(width: width, height: height)
            }
        }
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        isResizable ? proposal.replacingUnspecifiedDimensions(by: naturalSize) : naturalSize
    }

    override var debugName: String {
        switch image?._source {
        case .named(let name, _)?: return "Image(\(name))"
        case .system(let name, _)?: return "Image(systemName: \(name))"
        default: return "Image"
        }
    }
}

extension Image {
    @MainActor func _makeNode() -> _ViewNode { _ImageNode() }
}
