import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

/// Checks, and what a scenario needs to wait for the UI loop.
@MainActor
final class Harness {
    let platform: any PlatformServices
    let isHeadless: Bool
    let driver: PointerDriver
    private(set) var checks = 0
    private(set) var failures = 0
    private(set) var skips = 0
    var scenario = ""

    init(platform: any PlatformServices, isHeadless: Bool) {
        self.platform = platform
        self.isHeadless = isHeadless
        driver = isHeadless ? HeadlessPointerDriver() : BridgePointerDriver()
    }

    static func log(_ text: String) {
        print(text)
        fflush(stdout)
    }

    @discardableResult
    func check(_ condition: Bool, _ message: @autoclosure () -> String) -> Bool {
        checks += 1
        if condition {
            Self.log("  ok   \(message())")
        } else {
            failures += 1
            Self.log("  FAIL [\(scenario)] \(message())")
        }
        return condition
    }

    /// A check this platform cannot make, said out loud.
    func skip(_ message: String) {
        skips += 1
        Self.log("  skip \(message)")
    }

    // MARK: Waiting

    /// Resumes after the UI loop has had a turn.
    func nextTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            platform.post { continuation.resume() }
        }
    }

    func turns(_ count: Int) async {
        for _ in 0..<count { await nextTurn() }
    }

    func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    /// Waits, a turn at a time, until `condition` holds or `seconds` pass.
    @discardableResult
    func waitUntil(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            await nextTurn()
            await sleep(0.01)
        }
        return true
    }

    /// Renders an element; nil on the headless platform, which draws nothing.
    func render(_ element: any PlatformElement) async -> PlatformBitmap? {
        var calls = 0
        let bitmap = await withCheckedContinuation { (continuation: CheckedContinuation<PlatformBitmap?, Never>) in
            element.render { bitmap in
                calls += 1
                if calls == 1 { continuation.resume(returning: bitmap) }
            }
        }
        // A second call would be a broken promise of the bridge's: look for one.
        await turns(2)
        check(calls == 1, "render completes exactly once (\(calls))")
        return bitmap
    }

    // MARK: Windows on the user's desktop

    /// A small spot in the bottom right of the primary screen's work area.
    func cornerFrame(width: Double, height: Double) -> CGRect {
        let screen = platform.screens.first(where: \.isPrimary) ?? platform.screens.first
        let area = screen?.workArea ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        return CGRect(x: Double(area.maxX) - width - 24, y: Double(area.maxY) - height - 24, width: width, height: height)
    }

    // MARK: Measuring the process

    struct Usage {
        var handles: UInt32
        var privateBytes: Int
    }

    func usage() -> Usage {
        var handles: DWORD = 0
        GetProcessHandleCount(GetCurrentProcess(), &handles)
        var counters = PROCESS_MEMORY_COUNTERS_EX()
        let size = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
        counters.cb = size
        _ = withUnsafeMutablePointer(to: &counters) { pointer in
            pointer.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
                K32GetProcessMemoryInfo(GetCurrentProcess(), $0, size)
            }
        }
        return Usage(handles: handles, privateBytes: Int(counters.PrivateUsage))
    }
}

// MARK: Pixels

extension PlatformBitmap {
    struct Color: CustomStringConvertible {
        var red: Int, green: Int, blue: Int, alpha: Int
        var description: String { "rgba(\(red),\(green),\(blue),\(alpha))" }

        func isClose(to red: Int, _ green: Int, _ blue: Int, _ alpha: Int = 255, tolerance: Int = 8) -> Bool {
            abs(self.red - red) <= tolerance && abs(self.green - green) <= tolerance
                && abs(self.blue - blue) <= tolerance && abs(self.alpha - alpha) <= tolerance
        }

        /// Darker than mid-grey and opaque: ink of dark text.
        var isInk: Bool { alpha > 128 && red + green + blue < 3 * 128 }
    }

    /// The pixel under a point in the rendered element's coordinates.
    func color(at point: CGPoint) -> Color {
        let x = Int((Double(point.x) * scale).rounded(.down))
        let y = Int((Double(point.y) * scale).rounded(.down))
        guard x >= 0, y >= 0, x < width, y < height else { return Color(red: -1, green: -1, blue: -1, alpha: -1) }
        let p = pixel(x: x, y: y)
        return Color(red: Int(p.red), green: Int(p.green), blue: Int(p.blue), alpha: Int(p.alpha))
    }

    /// Whether any pixel inside the rectangle (in points) is ink.
    func hasInk(in rect: CGRect) -> Bool {
        var y = Double(rect.minY)
        while y < Double(rect.maxY) {
            var x = Double(rect.minX)
            while x < Double(rect.maxX) {
                if color(at: CGPoint(x: x, y: y)).isInk { return true }
                x += 0.5
            }
            y += 0.5
        }
        return false
    }
}
