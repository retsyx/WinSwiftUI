import CWSUBridge
import Foundation
import WSUPlatform

// Fonts and paths, cached by value: the layers above set the same ones over
// and over. The caches own one reference to each handle; whatever the bridge
// shows a font or path in takes a reference of its own, so a cache that
// grows past its limit is emptied on a later turn of the main queue, never
// in the middle of building a call that uses its handles.

@MainActor
enum FontCache {
    private static var fonts: [FontDescription: OpaquePointer] = [:]
    private static var flushScheduled = false
    static let limit = 512

    /// The bridge's font for a description. A family the system does not
    /// have gives the system font in its place, as SwiftUI's custom fonts do.
    static func font(_ description: FontDescription) -> OpaquePointer? {
        if let font = fonts[description] { return font }
        var font = create(description, family: description.family)
        if font == nil && description.family != nil { font = create(description, family: nil) }
        guard let font else {
            fatalError("WinSwiftUI: the bridge could not make the system font at \(description.size) points: "
                + bridgeLastError())
        }
        fonts[description] = font
        if fonts.count > limit { scheduleFlush() }
        return font
    }

    private static func create(_ description: FontDescription, family: String?) -> OpaquePointer? {
        let arena = CallArena()
        var c = WSUFontDescription()
        c.family = arena.string(family)
        c.size = description.size
        c.weight = Int32(clamping: description.weight)
        c.italic = description.isItalic
        c.design = Convert.design(description.design)
        c.monospaced_digits = description.hasMonospacedDigits
        return withExtendedLifetime(arena) { bridge.wsu_font_create(&c) }
    }

    private static func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for font in fonts.values { releaseAnyThreadHandle(font) }
                fonts.removeAll()
                flushScheduled = false
            }
        }
    }

    static var count: Int { fonts.count }
}

/// A path as a dictionary key: equal paths hash alike.
struct PathKey: Hashable {
    let path: PlatformPath

    static func == (a: PathKey, b: PathKey) -> Bool { a.path == b.path }

    func hash(into hasher: inout Hasher) {
        func point(_ p: CGPoint) {
            hasher.combine(Double(p.x))
            hasher.combine(Double(p.y))
        }
        func rect(_ r: CGRect) {
            point(r.origin)
            hasher.combine(Double(r.size.width))
            hasher.combine(Double(r.size.height))
        }
        hasher.combine(path.elements.count)
        for element in path.elements {
            switch element {
            case .move(let to): hasher.combine(0); point(to)
            case .line(let to): hasher.combine(1); point(to)
            case .quadCurve(let to, let control): hasher.combine(2); point(to); point(control)
            case .curve(let to, let control1, let control2): hasher.combine(3); point(to); point(control1); point(control2)
            case .closeSubpath: hasher.combine(4)
            case .rect(let r): hasher.combine(5); rect(r)
            case .roundedRect(let r, let corner, let continuous):
                hasher.combine(6); rect(r)
                hasher.combine(Double(corner.width)); hasher.combine(Double(corner.height)); hasher.combine(continuous)
            case .ellipse(let r): hasher.combine(7); rect(r)
            case .arc(let center, let radius, let start, let end, let clockwise):
                hasher.combine(8); point(center)
                hasher.combine(radius); hasher.combine(start); hasher.combine(end); hasher.combine(clockwise)
            }
        }
    }
}

@MainActor
enum PathCache {
    private static var paths: [PathKey: OpaquePointer] = [:]
    private static var flushScheduled = false
    static let limit = 256

    /// The bridge's path for a value, owned by the cache: retain it to keep it.
    static func path(_ path: PlatformPath) -> OpaquePointer {
        let key = PathKey(path: path)
        if let handle = paths[key] { return handle }
        let handle = make(path)
        paths[key] = handle
        if paths.count > limit { scheduleFlush() }
        return handle
    }

    /// Builds a new path. Any thread, as the bridge allows.
    static nonisolated func make(_ path: PlatformPath) -> OpaquePointer {
        guard let handle = bridge.wsu_path_create() else {
            fatalError("WinSwiftUI: the bridge could not make a path: \(bridgeLastError())")
        }
        for element in path.elements {
            switch element {
            case .move(let to): bridge.wsu_path_move_to(handle, WSUPoint(to))
            case .line(let to): bridge.wsu_path_line_to(handle, WSUPoint(to))
            case .quadCurve(let to, let control): bridge.wsu_path_quad_to(handle, WSUPoint(control), WSUPoint(to))
            case .curve(let to, let control1, let control2):
                bridge.wsu_path_cubic_to(handle, WSUPoint(control1), WSUPoint(control2), WSUPoint(to))
            case .closeSubpath: bridge.wsu_path_close(handle)
            case .rect(let rect): bridge.wsu_path_add_rect(handle, WSURect(rect))
            case .roundedRect(let rect, let corner, let continuous):
                bridge.wsu_path_add_rounded_rect(handle, WSURect(rect), WSUSize(corner), continuous)
            case .ellipse(let rect): bridge.wsu_path_add_ellipse(handle, WSURect(rect))
            case .arc(let center, let radius, let start, let end, let clockwise):
                bridge.wsu_path_add_arc(handle, WSUPoint(center), radius, start, end, clockwise)
            }
        }
        return handle
    }

    private static func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for path in paths.values { releaseAnyThreadHandle(path) }
                paths.removeAll()
                flushScheduled = false
            }
        }
    }

    static var count: Int { paths.count }
}

/// A path set on an element, kept while the element's value is unchanged:
/// the element holds a reference of its own to the bridge's path.
struct CachedPath {
    let value: PlatformPath
    let handle: OpaquePointer

    /// The cached path when `value` is unchanged; otherwise the cache's path
    /// for the new value, retained, with the old one released.
    @MainActor
    static func update(_ cached: inout CachedPath?, to value: PlatformPath) -> OpaquePointer {
        if let current = cached, current.value == value { return current.handle }
        let handle = PathCache.path(value)
        bridge.wsu_retain(UnsafeMutableRawPointer(handle))
        if let old = cached { releaseAnyThreadHandle(old.handle) }
        cached = CachedPath(value: value, handle: handle)
        return handle
    }
}
