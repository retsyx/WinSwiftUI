// WSUCoreGraphics: stands in for Apple's CoreGraphics.
//
// CGFloat, CGPoint, CGSize and CGRect already live in Windows Foundation and
// are re-exported from there. This module adds what Foundation lacks.
// Owner: work package 1.5B.
//
// Files:
//   CoreGraphics.swift  this file: the re-export and the small enumerations
//   Geometry.swift      CGVector, CGAffineTransform, additions to CGPoint, CGSize and CGRect
//   Color.swift         CGColorSpace, CGColor
//   ColorMath.swift     colour conversion by the spaces' mathematics
//   Image.swift         CGDataProvider, CGImage, CGBitmapInfo, CGImageAlphaInfo, reading pixels
//   PixelLayout.swift   pixel layouts and the conversions between them
//   Path.swift          CGPath, CGMutablePath
//   Context.swift       CGContext, drawing with Direct2D
//   Text.swift          laying out, measuring and drawing text in a context (package API, for AppKit)
//   Event.swift         CGEvent, CGEventSource and the event enumerations
//   Windows/COM.swift          the COM wrapper
//   Windows/ImageCodec.swift   decoding and encoding with Windows Imaging Component
//   Windows/Direct2D.swift     Direct2D, called through its vtables
//   Windows/DirectWrite.swift  DirectWrite, called through its vtables
//
// Apple's CoreGraphics re-exports CoreFoundation. This module cannot import
// WSUCoreFoundation (the manifest gives it no such dependency), so where
// Apple's signatures say CFString, CFData, CFURL or CFDictionary, these say
// NSString, NSData, NSURL or NSDictionary. WSUCoreFoundation aliases the CF
// names to exactly those types, so calls written with either name compile.

@_exported import Foundation

/// A display's identifier.
public typealias CGDirectDisplayID = UInt32
/// A window's identifier.
public typealias CGWindowID = UInt32

/// The index of a glyph in a font.
public typealias CGFontIndex = UInt16
/// A glyph of a font, by its index.
public typealias CGGlyph = CGFontIndex

/// How colours are mapped when they fall outside the destination's gamut.
public enum CGColorRenderingIntent: Int32, Sendable {
    case defaultIntent = 0
    case absoluteColorimetric = 1
    case relativeColorimetric = 2
    case perceptual = 3
    case saturation = 4
}

/// The shape drawn at the ends of an open stroked path.
public enum CGLineCap: Int32, Hashable, Sendable {
    case butt = 0
    case round = 1
    case square = 2
}

/// The shape drawn where two segments of a stroked path meet.
public enum CGLineJoin: Int32, Hashable, Sendable {
    case miter = 0
    case round = 1
    case bevel = 2
}

/// The rule that decides which regions a path encloses.
public enum CGPathFillRule: Int, Sendable {
    case winding = 0
    case evenOdd = 1
}

/// How a context paints its current path.
public enum CGPathDrawingMode: Int32, Sendable {
    case fill = 0
    case eoFill = 1
    case stroke = 2
    case fillStroke = 3
    case eoFillStroke = 4
}

/// How source colours combine with what is already drawn.
public enum CGBlendMode: Int32, Sendable {
    case normal = 0
    case multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight
    case difference, exclusion, hue, saturation, color, luminosity
    case clear, copy, sourceIn, sourceOut, sourceAtop
    case destinationOver, destinationIn, destinationOut, destinationAtop
    case xor, plusDarker, plusLighter
}

/// The quality of image resampling in a context.
public enum CGInterpolationQuality: Int32, Sendable {
    case `default` = 0
    case none = 1
    case low = 2
    case medium = 4
    case high = 3
}
