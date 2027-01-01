import Foundation
import WinSDK

/// A web view's browser process and the processes it started, held open: a
/// process's number is given to another once it has ended, so only an open
/// process can be asked later whether it still runs.
final class ProcessFamily {
    private var handles: [UInt32: HANDLE] = [:]
    let browser: UInt32

    init(browser: UInt32) {
        self.browser = browser
        let rights = DWORD(SYNCHRONIZE) | DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | DWORD(PROCESS_TERMINATE)
        guard let root = OpenProcess(rights, false, browser) else { return }
        handles[browser] = root
        let began = Self.creation(root)
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return }
        defer { CloseHandle(snapshot) }
        var parents: [UInt32: UInt32] = [:]
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        if Process32FirstW(snapshot, &entry) {
            repeat { parents[entry.th32ProcessID] = entry.th32ParentProcessID } while Process32NextW(snapshot, &entry)
        }
        var grew = true
        while grew {
            grew = false
            for (process, parent) in parents where handles[parent] != nil && handles[process] == nil {
                guard let handle = OpenProcess(rights, false, process) else { continue }
                // A child is younger than its parent; an older process only has the number a parent once had.
                if Self.creation(handle) >= began {
                    handles[process] = handle
                    grew = true
                } else {
                    CloseHandle(handle)
                }
            }
        }
    }

    deinit {
        for handle in handles.values { CloseHandle(handle) }
    }

    private static func creation(_ process: HANDLE) -> UInt64 {
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &created, &exited, &kernel, &user) else { return 0 }
        return UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
    }

    var identifiers: Set<UInt32> { Set(handles.keys) }

    /// Those of the family that have not ended.
    var running: Set<UInt32> {
        Set(handles.filter { WaitForSingleObject($0.value, 0) == WAIT_TIMEOUT }.keys)
    }

    /// Those of the family that nobody has ended yet, asked without
    /// touching them: a process has its exit code from the moment it is
    /// ended, before it is gone.
    var unended: Set<UInt32> {
        Set(handles.filter { _, handle in
            var code: DWORD = 0
            return GetExitCodeProcess(handle, &code) && code == DWORD(STILL_ACTIVE)
        }.keys)
    }

    /// Those of the family that nobody has ended yet. Windows refuses to
    /// end a process that is being ended already or is gone, so the answer
    /// is had by ending each: one that lets itself be ended was running
    /// freely, and is ended by this. They are the test's own processes.
    func stillFree() -> Set<UInt32> {
        Set(handles.filter { TerminateProcess($0.value, 1) }.keys)
    }

    /// Ends one process of the family.
    func end(_ process: UInt32) {
        if let handle = handles[process] { TerminateProcess(handle, 1) }
    }

    /// The browser processes this program has started: its children that
    /// run the engine's program.
    static func browsersStartedByThisProgram() -> [UInt32] {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return [] }
        defer { CloseHandle(snapshot) }
        var found: [UInt32] = []
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(snapshot, &entry) else { return [] }
        repeat {
            let name = withUnsafeBytes(of: entry.szExeFile) { bytes in
                String(decoding: bytes.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
            }
            if entry.th32ParentProcessID == GetCurrentProcessId(), name.lowercased() == "msedgewebview2.exe" {
                found.append(entry.th32ProcessID)
            }
        } while Process32NextW(snapshot, &entry)
        return found
    }

    /// The browser processes that use a data folder of this program's web
    /// views, whichever view they were started for: each names the folder
    /// in the command line it was started with.
    static func browsersOfThisProgram() throws -> [UInt32] {
        let shell = Foundation.Process()
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        shell.executableURL = URL(fileURLWithPath: system + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
        let folders = "WSUWebView-" + String(GetCurrentProcessId(), radix: 16) + "-"
        shell.arguments = ["-NoProfile", "-NonInteractive", "-Command",
                           "Get-CimInstance Win32_Process -Filter \"Name='msedgewebview2.exe'\" | Where-Object { $_.CommandLine -like '*\(folders)*' } | ForEach-Object { $_.ProcessId }"]
        let output = Pipe()
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        return text.split(whereSeparator: \.isNewline).compactMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The processes of the family that draw pages and run their scripts,
    /// told by the command line each was started with.
    func contentProcesses() throws -> Set<UInt32> {
        let shell = Foundation.Process()
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        shell.executableURL = URL(fileURLWithPath: system + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
        shell.arguments = ["-NoProfile", "-NonInteractive", "-Command",
                           "Get-CimInstance Win32_Process -Filter 'ParentProcessId=\(browser)' | ForEach-Object { '{0}|{1}' -f $_.ProcessId, $_.CommandLine }"]
        let output = Pipe()
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        var found: Set<UInt32> = []
        for line in text.split(whereSeparator: \.isNewline) where line.contains("--type=renderer") {
            if let process = UInt32(line.prefix { $0 != "|" }), handles[process] != nil { found.insert(process) }
        }
        return found
    }
}

/// The classes of the visible top-level windows of some processes. It
/// looks; it sends nothing to any window.
enum VisibleWindows {
    private final class Search {
        var processes: Set<UInt32> = []
        var found: [String] = []
    }

    static func ofProcesses(_ processes: Set<UInt32>) -> [String] {
        let search = Search()
        search.processes = processes
        EnumWindows({ window, context in
            let search = Unmanaged<Search>.fromOpaque(UnsafeRawPointer(bitPattern: Int(context))!).takeUnretainedValue()
            var process: DWORD = 0
            GetWindowThreadProcessId(window, &process)
            if search.processes.contains(process), IsWindowVisible(window) {
                var name = [WCHAR](repeating: 0, count: 256)
                let length = GetClassNameW(window, &name, 256)
                search.found.append(String(decoding: name[0..<Int(length)], as: UTF16.self))
            }
            return true
        }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(search).toOpaque())))
        return search.found
    }
}
