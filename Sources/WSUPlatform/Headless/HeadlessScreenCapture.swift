import Foundation

/// The headless platform's captures: its windows' content, drawn as
/// `HeadlessRendering` draws an element (so not text, stock controls or
/// shadows), at the window's content area. The title area, which the
/// headless platform does not draw, stays transparent; so does everywhere
/// no window is. Windows are ordered by when they were last shown, the
/// latest in front, with an owned window just in front of its owner. There
/// is no pointer to draw.
extension HeadlessPlatform: PlatformScreenCapture {
    public func capturableWindows() -> [CapturableWindow] {
        backToFront().reversed().map { CapturableWindow(id: Self.captureID($0), frame: $0.frame, title: $0.title) }
    }

    public func capture(_ region: CGRect, scale: Double, windows ids: [UInt], cursor: Bool) -> PlatformBitmap? {
        let width = Int((Double(region.width) * scale).rounded()), height = Int((Double(region.height) * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let wanted = Set(ids)
        for window in backToFront() where wanted.contains(Self.captureID(window)) {
            guard let drawn = HeadlessRendering.bitmap(of: window.rootElement, scale: scale) else { continue }
            let insets = window.contentInsets
            let left = Int(((Double(window.frame.minX) + insets.leading - Double(region.minX)) * scale).rounded())
            let top = Int(((Double(window.frame.minY) + insets.top - Double(region.minY)) * scale).rounded())
            drawn.data.withUnsafeBytes { source in
                for row in 0..<drawn.height {
                    let y = top + row
                    guard y >= 0, y < height else { continue }
                    for column in 0..<drawn.width {
                        let x = left + column
                        guard x >= 0, x < width else { continue }
                        let from = row * drawn.bytesPerRow + column * 4, to = (y * width + x) * 4
                        // Premultiplied source over what is there.
                        let alpha = Int(source[from + 3])
                        for channel in 0..<4 {
                            pixels[to + channel] = UInt8(min(255, Int(source[from + channel]) + Int(pixels[to + channel]) * (255 - alpha) / 255))
                        }
                    }
                }
            }
        }
        return PlatformBitmap(width: width, height: height, bytesPerRow: width * 4, data: Data(pixels), scale: scale)
    }

    /// The windows that are shown, back to front: each owned window just in
    /// front of its owner, and otherwise by when they were last shown.
    private func backToFront() -> [HeadlessWindow] {
        func chain(_ window: HeadlessWindow) -> [Int] {
            var orders: [Int] = []
            var current: HeadlessWindow? = window
            while let each = current {
                orders.insert(each.shownOrder, at: 0)
                current = each.owner as? HeadlessWindow
            }
            return orders
        }
        let shown = windows.filter { $0.isVisible && !$0.isMinimized && !$0.isClosed }
        return shown.sorted { chain($0).lexicographicallyPrecedes(chain($1)) }
    }

    private static func captureID(_ window: HeadlessWindow) -> UInt {
        UInt(bitPattern: Int(bitPattern: Unmanaged.passUnretained(window).toOpaque()))
    }
}
