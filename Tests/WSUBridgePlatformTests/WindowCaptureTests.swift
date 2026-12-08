import Foundation
import WinSDK
@testable import WSUBridgePlatform
import WSUPlatform
import XCTest

/// The bridge platform's captures of the process's own windows
/// (Sources/WSUBridgePlatform/ScreenCapture.swift), with Win32.
///
/// The test shows windows of its own, plain Win32 ones filled with a colour,
/// on a thread of its own that runs their message loop. They are never
/// activated, and the test takes the machine-wide lock the bridge's tests
/// take, because it shows windows. Nothing outside the test's own windows is
/// read: the capture draws only this process's. The test process is not
/// aware of monitors' scales, so its coordinates are a point a pixel.
final class WindowCaptureTests: XCTestCase {
    private var lock: HANDLE?
    private var host: WindowHost!

    override func setUpWithError() throws {
        lock = "Global\\WSUBridgeTests".withCString(encodedAs: UTF16.self) { CreateMutexW(nil, false, $0) }
        if let lock {
            let waited = WaitForSingleObject(lock, 900_000)
            XCTAssertTrue(waited == WAIT_OBJECT_0 || waited == 0x80, "the lock was not taken")  // 0x80: WAIT_ABANDONED
        }
        host = WindowHost()
    }

    override func tearDownWithError() throws {
        host.close()
        if let lock {
            ReleaseMutex(lock)
            CloseHandle(lock)
        }
    }

    /// Windows of the test's own, on a thread that runs their messages.
    final class WindowHost: @unchecked Sendable {
        private var thread: Thread?
        private var threadID: DWORD = 0
        private let ready = DispatchSemaphore(value: 0)
        private var requests: [(CGRect, COLORREF)] = []
        private(set) var windows: [HWND] = []
        private let className = "WSUWindowCaptureTests-\(UUID().uuidString)"

        /// Shows windows at the given rectangles, in pixels, each filled with
        /// its colour; the last is in front.
        func show(_ windows: [(CGRect, COLORREF)]) {
            requests = windows
            let thread = Thread { [self] in run() }
            self.thread = thread
            thread.start()
            ready.wait()
        }

        private func run() {
            threadID = GetCurrentThreadId()
            let instance = GetModuleHandleW(nil)
            for (frame, color) in requests {
                let name = className + "-\(color)"
                var wanted = WNDCLASSEXW()
                wanted.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
                wanted.lpfnWndProc = { window, message, w, l in DefWindowProcW(window, message, w, l) }
                wanted.hInstance = instance
                wanted.hbrBackground = CreateSolidBrush(color)
                _ = name.withCString(encodedAs: UTF16.self) { text in
                    wanted.lpszClassName = text
                    return RegisterClassExW(&wanted)
                }
                let window = name.withCString(encodedAs: UTF16.self) { text in
                    CreateWindowExW(DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE), text, text, DWORD(WS_POPUP),
                                    Int32(frame.minX), Int32(frame.minY), Int32(frame.width), Int32(frame.height),
                                    nil, nil, instance, nil)
                }
                if let window {
                    windows.append(window)
                    ShowWindow(window, SW_SHOWNOACTIVATE)
                    UpdateWindow(window)
                }
            }
            // The compositor has shown them before anyone captures them.
            DwmFlush()
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            for window in windows { DestroyWindow(window) }
            ready.signal()
        }

        func close() {
            guard thread != nil else { return }
            PostThreadMessageW(threadID, UINT(WM_QUIT), 0, 0)
            ready.wait()
            thread = nil
        }
    }

    private static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> COLORREF {
        COLORREF(r) | COLORREF(g) << 8 | COLORREF(b) << 16
    }

    private static func id(_ window: HWND) -> UInt { UInt(bitPattern: Int(bitPattern: window)) }

    /// A pixel of a bitmap, as (red, green, blue, alpha), from its top-left corner.
    private func pixel(_ bitmap: PlatformBitmap, _ x: Int, _ y: Int) -> [Int] {
        let at = y * bitmap.bytesPerRow + x * 4
        return [Int(bitmap.data[at + 2]), Int(bitmap.data[at + 1]), Int(bitmap.data[at]), Int(bitmap.data[at + 3])]
    }

    func testTheWindowsListedAreThisProcesssShownOnesFrontToBack() {
        host.show([(CGRect(x: 120, y: 140, width: 200, height: 100), Self.rgb(200, 30, 40)),
                   (CGRect(x: 160, y: 160, width: 80, height: 60), Self.rgb(20, 160, 60))])
        let listed = WindowCapture.capturableWindows()
        let ours = listed.filter { listedWindow in host.windows.contains { Self.id($0) == listedWindow.id } }
        XCTAssertEqual(ours.map(\.id), host.windows.reversed().map(Self.id), "front to back")
        XCTAssertEqual(ours.last?.frame, CGRect(x: 120, y: 140, width: 200, height: 100))
        // Every window listed is this process's own.
        for window in listed {
            var owner: DWORD = 0
            GetWindowThreadProcessId(HWND(bitPattern: Int(bitPattern: window.id)), &owner)
            XCTAssertEqual(owner, GetCurrentProcessId())
        }
    }

    /// The region shows the windows asked for, the front one over the
    /// other, and is transparent where none of them is.
    func testACaptureShowsTheWindowsBackToFrontAndNothingElse() throws {
        host.show([(CGRect(x: 100, y: 100, width: 200, height: 160), Self.rgb(200, 30, 40)),
                   (CGRect(x: 200, y: 180, width: 160, height: 120), Self.rgb(20, 160, 60))])
        let region = CGRect(x: 80, y: 80, width: 320, height: 260)
        let both = try XCTUnwrap(WindowCapture.capture(region, scale: 1, windows: host.windows.map(Self.id), cursor: false))
        XCTAssertEqual(both.width, 320)
        XCTAssertEqual(both.height, 260)
        XCTAssertEqual(pixel(both, 150 - 80, 130 - 80), [200, 30, 40, 255])
        XCTAssertEqual(pixel(both, 250 - 80, 220 - 80), [20, 160, 60, 255], "the front window over the other")
        XCTAssertEqual(pixel(both, 90 - 80, 320 - 80)[3], 0, "where no window of the process is, the image is transparent")

        // The back window alone shows where the front one was.
        let back = try XCTUnwrap(WindowCapture.capture(region, scale: 1, windows: [Self.id(host.windows[0])], cursor: false))
        XCTAssertEqual(pixel(back, 250 - 80, 220 - 80), [200, 30, 40, 255])
        XCTAssertEqual(pixel(back, 330 - 80, 280 - 80)[3], 0)
    }

    /// An empty region makes no image.
    func testAnEmptyRegionMakesNothing() {
        XCTAssertNil(WindowCapture.capture(CGRect(x: 0, y: 0, width: 0, height: 10), scale: 1, windows: [], cursor: false))
    }
}
