import CWSUBridge
import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

/// Plays the user's pointer, without touching the real one.
@MainActor
protocol PointerDriver {
    func press(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons)
    func move(_ window: any PlatformWindow, to point: CGPoint)
    func release(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons)
    func leave(_ window: any PlatformWindow)
}

/// Through the bridge's test-only export `wsu_testing_pointer`, which enters
/// the bridge's pointer handling where WinUI's pointer events do. It is not
/// in the header, so not in the table: it is looked up by name in the loaded
/// DLL (`BridgeLibrary.testingFunction(named:)`) and called through a
/// function type declared here, from its definition in Bridge/src/Input.cpp.
@MainActor
final class BridgePointerDriver: PointerDriver {
    typealias TestingPointer = @convention(c) (OpaquePointer?, Int32, WSUPoint, UInt32) -> Int32

    private lazy var function: TestingPointer = {
        guard let library = try? BridgeLoader.shared(),
              let address = library.testingFunction(named: "wsu_testing_pointer") else {
            fatalError("the loaded WSUBridge.dll has no wsu_testing_pointer export")
        }
        return unsafeBitCast(address, to: TestingPointer.self)
    }()

    private func send(_ window: any PlatformWindow, _ action: Int32, _ point: CGPoint, _ button: PointerButtons) {
        guard let window = window as? BridgeWindow else { fatalError("not a bridge window") }
        let status = function(window.handle, action, WSUPoint(x: Double(point.x), y: Double(point.y)), button.rawValue)
        if status != 0 { Harness.log("  note wsu_testing_pointer(\(action)) returned 0x\(String(UInt32(bitPattern: status), radix: 16))") }
    }

    func press(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons) { send(window, 0, point, button) }
    func move(_ window: any PlatformWindow, to point: CGPoint) { send(window, 1, point, []) }
    func release(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons) { send(window, 2, point, button) }
    func leave(_ window: any PlatformWindow) { send(window, 3, .zero, []) }
}

/// The generated table's order, from CWSUBridge.
enum BridgeTable {
    static func index(of name: String) -> Int? {
        (0..<Int(WSUBridgeFunctionCount())).first { String(cString: WSUBridgeFunctionName(Int32($0))!) == name }
    }
}

/// Through the headless platform's `user…` methods.
@MainActor
final class HeadlessPointerDriver: PointerDriver {
    private func headless(_ window: any PlatformWindow) -> HeadlessWindow {
        guard let window = window as? HeadlessWindow else { fatalError("not a headless window") }
        return window
    }

    func press(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons) {
        headless(window).userPointerDown(at: point, button: button)
    }

    func move(_ window: any PlatformWindow, to point: CGPoint) {
        headless(window).userPointerMove(to: point)
    }

    func release(_ window: any PlatformWindow, at point: CGPoint, button: PointerButtons) {
        headless(window).userPointerUp(at: point, button: button)
    }

    func leave(_ window: any PlatformWindow) {
        headless(window).userPointerLeaves()
    }
}

/// The user's clipboard, saved before a scenario changes it and put back
/// after, format by format, as the bridge's own clipboard test does. Putting
/// it back is marked as no new copy, to keep it out of the clipboard history.
struct SavedClipboard {
    private var formats: [(format: UINT, bytes: [UInt8])] = []

    private static func open(_ owner: HWND?) -> Bool {
        for _ in 0..<50 {
            if OpenClipboard(owner) { return true }
            Sleep(20)
        }
        return false
    }

    /// Formats that hold a GDI handle rather than memory, which are not saved.
    private static let handleFormats: Set<UINT> = [2, 3, 9, 14, 0x80, 0x82, 0x83, 0x8E]

    static func save() -> SavedClipboard {
        var saved = SavedClipboard()
        guard open(nil) else { return saved }
        var format = EnumClipboardFormats(0)
        while format != 0 {
            if !handleFormats.contains(format), let handle = GetClipboardData(format), let data = GlobalLock(handle) {
                let size = Int(GlobalSize(handle))
                saved.formats.append((format, Array(UnsafeRawBufferPointer(start: data, count: size))))
                GlobalUnlock(handle)
            }
            format = EnumClipboardFormats(format)
        }
        CloseClipboard()
        return saved
    }

    var count: Int { formats.count }

    private static func put(_ format: UINT, _ bytes: [UInt8]) {
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(max(bytes.count, 1))) else { return }
        if !bytes.isEmpty, let target = GlobalLock(memory) {
            bytes.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
            GlobalUnlock(memory)
        }
        if SetClipboardData(format, memory) == nil { GlobalFree(memory) }
    }

    func restore() {
        let owner = "STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, nil, nil)
        }
        defer { if let owner { DestroyWindow(owner) } }
        guard Self.open(owner) else { return }
        EmptyClipboard()
        for (format, bytes) in formats { Self.put(format, bytes) }
        let no: [UInt8] = [0, 0, 0, 0]
        for name in ["ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory",
                     "CanUploadToCloudClipboard"] {
            Self.put(name.withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }, no)
        }
        CloseClipboard()
    }
}
