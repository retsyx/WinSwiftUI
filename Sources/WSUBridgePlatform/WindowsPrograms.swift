import Foundation
import WinSDK
import WSUPlatform

// Running programs, and which is in front: Docs/applications.md, "Running
// applications". Windows' own API, called from Swift; nothing goes through
// the bridge.
//
// Windows activates windows, not programs, and lets a program activate one
// only while the user is working with it, or when that program lets it.

enum WindowsPrograms {
    /// The bridge's background mode, for tools that run an app on a desktop
    /// somebody is using: nothing is activated at the system's level.
    static let isInBackground = ProcessInfo.processInfo.environment["WSU_BACKGROUND"] == "1"

    /// The program that runs as a process of this Windows session, if this
    /// user may ask about it.
    static func program(_ identifier: Int32) -> PlatformProgram? {
        guard identifier > 0,
              let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | DWORD(SYNCHRONIZE), false, DWORD(identifier))
        else { return nil }
        defer { CloseHandle(process) }
        var session: DWORD = 0, own: DWORD = 0
        guard WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT),
              ProcessIdToSessionId(DWORD(identifier), &session), ProcessIdToSessionId(GetCurrentProcessId(), &own), session == own
        else { return nil }

        var size: DWORD = 32_768
        let path: String? = withUnsafeTemporaryAllocation(of: WCHAR.self, capacity: Int(size)) { buffer in
            QueryFullProcessImageNameW(process, 0, buffer.baseAddress, &size) ? String(decodingCString: buffer.baseAddress!, as: UTF16.self) : nil
        }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard let path, GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
        let ticks = UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
        // FILETIME counts from 1601.
        let date = Date(timeIntervalSince1970: Double(ticks) / 1e7 - 11_644_473_600)
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return PlatformProgram(processIdentifier: identifier, name: name, executablePath: path, launchDate: date)
    }

    static func isActive(_ identifier: Int32) -> Bool {
        guard let window = GetForegroundWindow() else { return false }
        return process(of: window) == DWORD(bitPattern: identifier)
    }

    private static func process(of window: HWND) -> DWORD {
        var process: DWORD = 0
        GetWindowThreadProcessId(window, &process)
        return process
    }

    /// The program's window nearest the front: on screen, not minimized, and
    /// one a user can be in.
    static func frontWindow(of identifier: Int32) -> HWND? {
        struct Search {
            var process: DWORD
            var window: HWND?
        }
        var search = Search(process: DWORD(bitPattern: identifier))
        // From front to back.
        _ = withUnsafeMutablePointer(to: &search) { search in
            EnumWindows({ window, parameter in
                let search = UnsafeMutablePointer<Search>(bitPattern: Int(parameter))!
                guard let window, WindowsPrograms.process(of: window) == search.pointee.process, IsWindowVisible(window),
                      !IsIconic(window), IsWindowEnabled(window),
                      GetWindowLongPtrW(window, GWL_EXSTYLE) & LONG_PTR(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE) == 0
                else { return true }
                search.pointee.window = window
                return false
            }, LPARAM(Int(bitPattern: search)))
        }
        return search.window
    }

    static func activate(_ identifier: Int32) -> Bool {
        guard !isInBackground, let window = frontWindow(of: identifier) else { return false }
        return SetForegroundWindow(window)
    }

    static func allowActivation(_ identifier: Int32) {
        guard !isInBackground, identifier > 0 else { return }
        // Fails when this program may not activate a window itself, and then
        // has nothing to pass on.
        AllowSetForegroundWindow(DWORD(identifier))
    }

    /// Starts a program with this process's environment and `additions`, and
    /// none of its handles.
    static func start(_ executable: String, arguments: [String], environment additions: [String: String]) -> PlatformLaunch? {
        var line = Array(([executable] + arguments).map(WindowsApplications.quoted).joined(separator: " ").utf16) + [0]
        // Names are told apart without regard to case, and listed in order.
        var variables: [String: (name: String, value: String)] = [:]
        for (name, value) in ProcessInfo.processInfo.environment { variables[name.uppercased()] = (name, value) }
        for (name, value) in additions { variables[name.uppercased()] = (name, value) }
        var block: [WCHAR] = []
        for (_, variable) in variables.sorted(by: { $0.key < $1.key }) { block += Array("\(variable.name)=\(variable.value)".utf16) + [0] }
        block.append(0)
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var process = PROCESS_INFORMATION()
        let started = executable.withCString(encodedAs: UTF16.self) {
            CreateProcessW($0, &line, nil, nil, false, DWORD(CREATE_UNICODE_ENVIRONMENT), &block, nil, &startup, &process)
        }
        guard started else { return nil }
        CloseHandle(process.hThread)
        CloseHandle(process.hProcess)
        return PlatformLaunch(processIdentifier: Int32(bitPattern: process.dwProcessId))
    }
}

/// A window nobody sees, on the UI thread: Windows tells top-level windows of
/// disks that come and go, and can only make a program active through a
/// window.
@MainActor
final class SystemWindow {
    let handle: HWND
    /// Hears of disks, by the paths they are or were mounted at.
    private let volumesDidChange: @MainActor (_ mounted: [URL], _ unmounted: [URL]) -> Void

    init?(volumesDidChange: @escaping @MainActor (_ mounted: [URL], _ unmounted: [URL]) -> Void) {
        guard let handle = Self.makeWindow() else { return nil }
        self.handle = handle
        self.volumesDidChange = volumesDidChange
        SetWindowLongPtrW(handle, GWLP_USERDATA, LONG_PTR(Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())))
    }

    /// The window goes with the platform: `close()` it before letting go.
    func close() {
        SetWindowLongPtrW(handle, GWLP_USERDATA, 0)
        DestroyWindow(handle)
    }

    private static func makeWindow() -> HWND? {
        "WSUPlatformSystemWindow".withCString(encodedAs: UTF16.self) { name in
            var windowClass = WNDCLASSW()
            windowClass.lpszClassName = name
            windowClass.hInstance = GetModuleHandleW(nil)
            windowClass.lpfnWndProc = { window, message, wParam, lParam in
                if message == UINT(WM_DEVICECHANGE), let window { MainActor.assumeIsolated { SystemWindow.deviceChange(window, wParam, lParam) } }
                return DefWindowProcW(window, message, wParam, lParam)
            }
            // Fails when it is registered already, which is as good.
            RegisterClassW(&windowClass)
            return CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), name, nil, DWORD(WS_POPUP), 0, 0, 0, 0, nil, nil, windowClass.hInstance, nil)
        }
    }

    // dbt.h, which the WinSDK module leaves out.
    private static let arrival: WPARAM = 0x8000, removal: WPARAM = 0x8004, volume: DWORD = 2

    /// Windows tells every top-level window of a volume with a drive letter.
    private static func deviceChange(_ window: HWND, _ event: WPARAM, _ parameter: LPARAM) {
        guard event == arrival || event == removal, let header = UnsafeRawPointer(bitPattern: Int(parameter)),
              let context = UnsafeRawPointer(bitPattern: Int(GetWindowLongPtrW(window, GWLP_USERDATA))) else { return }
        // DEV_BROADCAST_VOLUME: its size, its kind, a reserved word, and the
        // drive letters as bits.
        guard header.load(as: DWORD.self) >= 16, header.load(fromByteOffset: 4, as: DWORD.self) == volume else { return }
        let letters = header.load(fromByteOffset: 12, as: DWORD.self)
        let drives = (0..<26).filter { letters & (1 << DWORD($0)) != 0 }
            .map { URL(fileURLWithPath: "\(Character(Unicode.Scalar(UInt8(ascii: "A") + UInt8($0)))):\\", isDirectory: true) }
        guard !drives.isEmpty else { return }
        let system = Unmanaged<SystemWindow>.fromOpaque(context).takeUnretainedValue()
        // The sender waits for an answer; the app has its turn later.
        DispatchQueue.main.async {
            if event == arrival { system.volumesDidChange(drives, []) } else { system.volumesDidChange([], drives) }
        }
    }

    /// Makes the app active through the window, if Windows lets it.
    func activate() -> Bool { SetForegroundWindow(handle) }
}
