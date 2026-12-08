import Foundation
import WinSDK
import WSUPlatform

// Images of the process's own windows, with Win32 (WSUScreenCaptureKit
// through `PlatformScreenCapture`).
//
// The windows are the process's top-level windows that are shown: visible,
// not minimized, not cloaked (on another virtual desktop), in the system's
// order, front to back. A window's frame in points is its rectangle divided by
// its monitor's scale, as the bridge measures screens (`wsu_screen_info`).
//
// An image is made in pixels of the virtual screen. Each window, back to
// front, draws itself into a bitmap of its own (PrintWindow, with the flag
// that takes what the compositor shows, which is how WinUI draws, or else
// without it, as a classic window draws itself), and the part of it inside
// the window's visible bounds and the region is copied into the image,
// opaque. Where no window is, the image is transparent. What another app
// shows never appears. A window that draws nothing but black either way, as
// a WinUI popup does for PrintWindow, is left out rather than shown as a
// black box. The pointer, when asked for, is drawn over the windows with its
// own transparency.

extension BridgePlatform: PlatformScreenCapture {
    public func capturableWindows() -> [CapturableWindow] { WindowCapture.capturableWindows() }

    public func capture(_ region: CGRect, scale: Double, windows: [UInt], cursor: Bool) -> PlatformBitmap? {
        WindowCapture.capture(region, scale: scale, windows: windows, cursor: cursor)
    }
}

enum WindowCapture {
    static func capturableWindows() -> [CapturableWindow] {
        shownWindows().map { window in
            let scale = self.scale(of: MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)))
            let pixels = visibleBounds(window)
            return CapturableWindow(id: UInt(bitPattern: Int(bitPattern: window)),
                                    frame: CGRect(x: pixels.minX / scale, y: pixels.minY / scale,
                                                  width: pixels.width / scale, height: pixels.height / scale),
                                    title: title(of: window))
        }
    }

    static func capture(_ region: CGRect, scale: Double, windows: [UInt], cursor: Bool) -> PlatformBitmap? {
        // The region in pixels: a monitor's points are its pixels divided by
        // its scale, so the region's pixels are its points times the scale of
        // the display it is on.
        let left = Int((Double(region.minX) * scale).rounded()), top = Int((Double(region.minY) * scale).rounded())
        let width = Int((Double(region.width) * scale).rounded()), height = Int((Double(region.height) * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let pixelRegion = CGRect(x: left, y: top, width: width, height: height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let wanted = Set(windows)
        for window in shownWindows().reversed() where wanted.contains(UInt(bitPattern: Int(bitPattern: window))) {
            draw(window, into: &pixels, region: pixelRegion)
        }
        if cursor { drawPointer(into: &pixels, region: pixelRegion) }
        return PlatformBitmap(width: width, height: height, bytesPerRow: width * 4, data: Data(pixels), scale: scale)
    }

    // MARK: Windows

    /// The process's top-level windows that are shown, front to back.
    static func shownWindows() -> [HWND] {
        final class Found { var windows: [HWND] = [] }
        let found = Found()
        let callback: WNDENUMPROC = { window, context in
            if let window, let box = UnsafeRawPointer(bitPattern: Int(context)) {
                Unmanaged<Found>.fromOpaque(box).takeUnretainedValue().windows.append(window)
            }
            return true
        }
        withExtendedLifetime(found) {
            _ = EnumWindows(callback, LPARAM(Int(bitPattern: Unmanaged.passUnretained(found).toOpaque())))
        }
        let process = GetCurrentProcessId()
        return found.windows.filter { window in
            var owner: DWORD = 0
            GetWindowThreadProcessId(window, &owner)
            guard owner == process, IsWindowVisible(window), !IsIconic(window) else { return false }
            var cloaked: DWORD = 0
            let read = DwmGetWindowAttribute(window, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
            guard read != S_OK || cloaked == 0 else { return false }
            let bounds = visibleBounds(window)
            return bounds.width > 0 && bounds.height > 0
        }
    }

    /// Draws a window over what is in `pixels` (premultiplied BGRA, top row
    /// first), where its visible bounds meet the region.
    private static func draw(_ window: HWND, into pixels: inout [UInt8], region: CGRect) {
        var outer = RECT()
        guard GetWindowRect(window, &outer) else { return }
        let whole = rect(outer)
        let shown = visibleBounds(window).intersection(region)
        guard !shown.isNull, shown.width > 0, shown.height > 0, whole.width > 0, whole.height > 0 else { return }
        // A window that drew nothing but black drew nothing that way: what the
        // compositor shows first, then what the window draws itself.
        func isBlack(_ pixels: [UInt8]) -> Bool { !pixels.enumerated().contains { $0.offset % 4 != 3 && $0.element != 0 } }
        var drawn: [UInt8]?
        for flags in [UINT(PW_RENDERFULLCONTENT), 0] {
            if let candidate = withBitmap(width: Int(whole.width), height: Int(whole.height), { PrintWindow(window, $0, flags) }),
               !isBlack(candidate) {
                drawn = candidate
                break
            }
        }
        guard let drawn else { return }
        let regionWidth = Int(region.width)
        let rowLength = Int(shown.width)
        for row in Int(shown.minY)..<Int(shown.maxY) {
            let from = ((row - Int(whole.minY)) * Int(whole.width) + Int(shown.minX) - Int(whole.minX)) * 4
            let to = ((row - Int(region.minY)) * regionWidth + Int(shown.minX) - Int(region.minX)) * 4
            for column in 0..<rowLength {
                pixels[to + column * 4] = drawn[from + column * 4]
                pixels[to + column * 4 + 1] = drawn[from + column * 4 + 1]
                pixels[to + column * 4 + 2] = drawn[from + column * 4 + 2]
                pixels[to + column * 4 + 3] = 255
            }
        }
    }

    /// Draws the pointer over `pixels`, where it is in the region, with its
    /// own transparency: it is drawn once over black and once over white,
    /// and the difference is its coverage.
    private static func drawPointer(into pixels: inout [UInt8], region: CGRect) {
        var pointer = CURSORINFO()
        pointer.cbSize = DWORD(MemoryLayout<CURSORINFO>.size)
        guard GetCursorInfo(&pointer), pointer.flags & DWORD(CURSOR_SHOWING) != 0, let cursor = pointer.hCursor else { return }
        var icon = ICONINFO()
        guard GetIconInfo(cursor, &icon) else { return }
        defer {
            if let mask = icon.hbmMask { DeleteObject(mask) }
            if let color = icon.hbmColor { DeleteObject(color) }
        }
        let size = Int(GetSystemMetrics(SM_CXCURSOR)) * 2
        let left = Int(pointer.ptScreenPos.x) - Int(icon.xHotspot), top = Int(pointer.ptScreenPos.y) - Int(icon.yHotspot)
        let over = { (background: UInt8) in
            withBitmap(width: size, height: size, fill: background) { context in
                DrawIconEx(context, 0, 0, cursor, 0, 0, 0, nil, UINT(DI_NORMAL))
            }
        }
        guard let onBlack = over(0), let onWhite = over(255) else { return }
        let regionWidth = Int(region.width), regionHeight = Int(region.height)
        for y in 0..<size {
            let row = top + y - Int(region.minY)
            guard row >= 0, row < regionHeight else { continue }
            for x in 0..<size {
                let column = left + x - Int(region.minX)
                guard column >= 0, column < regionWidth else { continue }
                let at = (y * size + x) * 4, to = (row * regionWidth + column) * 4
                // Coverage from the difference over white and over black.
                let alpha = 255 - min(255, max(0, Int(onWhite[at + 1]) - Int(onBlack[at + 1])))
                guard alpha > 0 else { continue }
                for channel in 0..<3 {
                    pixels[to + channel] = UInt8(min(255, Int(onBlack[at + channel]) + Int(pixels[to + channel]) * (255 - alpha) / 255))
                }
                pixels[to + 3] = UInt8(min(255, alpha + Int(pixels[to + 3]) * (255 - alpha) / 255))
            }
        }
    }

    /// Runs `body` with a device context over a top-down 32-bit bitmap,
    /// filled with `fill` in every channel, and returns the bitmap's bytes
    /// (BGRA, top row first), or nil if it could not be made or `body` failed.
    private static func withBitmap(width: Int, height: Int, fill: UInt8 = 0, _ body: (HDC) -> Bool) -> [UInt8]? {
        guard let screen = GetDC(nil) else { return nil }
        defer { ReleaseDC(nil, screen) }
        guard let context = CreateCompatibleDC(screen) else { return nil }
        defer { DeleteDC(context) }
        var header = BITMAPINFO()
        header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        header.bmiHeader.biWidth = LONG(width)
        header.bmiHeader.biHeight = -LONG(height)
        header.bmiHeader.biPlanes = 1
        header.bmiHeader.biBitCount = 32
        header.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let bitmap = CreateDIBSection(context, &header, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
        defer { DeleteObject(bitmap) }
        let previous = SelectObject(context, bitmap)
        defer { SelectObject(context, previous) }
        let count = width * height * 4
        bits.initializeMemory(as: UInt8.self, repeating: fill, count: count)
        guard body(context) else { return nil }
        GdiFlush()
        return Array(UnsafeBufferPointer(start: bits.assumingMemoryBound(to: UInt8.self), count: count))
    }

    // MARK: Geometry

    /// Pixels to a point on a monitor, as the process sees its coordinates:
    /// the monitor's own scale when the thread is aware of each monitor's,
    /// the system's when it is aware of only that, and 1 when it is aware of
    /// neither (the system then scales the coordinates themselves).
    static func scale(of monitor: HMONITOR?) -> Double {
        switch GetAwarenessFromDpiAwarenessContext(GetThreadDpiAwarenessContext()) {
        case DPI_AWARENESS_PER_MONITOR_AWARE:
            var x: UINT = 0, y: UINT = 0
            guard let monitor, GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &x, &y) == S_OK, x > 0 else { return 1 }
            return Double(x) / 96
        case DPI_AWARENESS_SYSTEM_AWARE:
            return Double(GetDpiForSystem()) / 96
        default:
            return 1
        }
    }

    /// A window's bounds as shown, without the invisible resizing border, in
    /// pixels. The desktop window manager gives those in physical pixels
    /// whatever the thread's awareness, so they are taken only where the
    /// thread's coordinates are physical too; elsewhere the window's own
    /// rectangle, border and all.
    static func visibleBounds(_ window: HWND) -> CGRect {
        var bounds = RECT()
        if GetAwarenessFromDpiAwarenessContext(GetThreadDpiAwarenessContext()) == DPI_AWARENESS_PER_MONITOR_AWARE,
           DwmGetWindowAttribute(window, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &bounds, DWORD(MemoryLayout<RECT>.size)) == S_OK {
            return rect(bounds)
        }
        guard GetWindowRect(window, &bounds) else { return .null }
        return rect(bounds)
    }

    static func rect(_ r: RECT) -> CGRect {
        CGRect(x: Int(r.left), y: Int(r.top), width: Int(r.right - r.left), height: Int(r.bottom - r.top))
    }

    static func title(of window: HWND) -> String? {
        let length = GetWindowTextLengthW(window)
        guard length > 0 else { return nil }
        var text = [WCHAR](repeating: 0, count: Int(length) + 1)
        let read = GetWindowTextW(window, &text, Int32(text.count))
        return String(decoding: text.prefix(Int(read)), as: UTF16.self)
    }
}
