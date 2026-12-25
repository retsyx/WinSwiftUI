import FoundationCompat
import WSUPlatform
import WinSDK

/// Whether a screen reader runs, for what a Mac's apps ask about VoiceOver.
///
/// Windows has two places that say so, and either is a yes. A screen reader
/// sets the system parameter `SPI_SETSCREENREADER` while it runs; Microsoft
/// documents that Narrator does not. Narrator notes that it runs in the
/// registry, which is not documented, and where the browsers look for it.
///
/// Narrator's note is watched. The system parameter is looked at again when
/// the app becomes active, since a reader may set it telling nobody.
///
/// SPI for the SwiftUI runtime.
@MainActor
public enum _ScreenReader {
    /// Posted, by no object, after `isRunning` changed.
    public nonisolated static let didChange = Notification.Name("WSUScreenReaderDidChange")

    /// Whether a screen reader runs, as last looked. Always false on the
    /// headless platform, unless a test's `look` says otherwise.
    public static var isRunning: Bool {
        if let known { return known }
        let found = look()
        known = found
        startWatching()
        return found
    }

    /// Looks again, and tells whoever listens when the answer is new.
    static func refresh() {
        let found = look()
        guard let known, known != found else { return }
        self.known = found
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// What answers; a test puts its own here.
    static var look: () -> Bool = { !(Platform.current is HeadlessPlatform) && lookInWindows() }

    private static var known: Bool?

    static func lookInWindows() -> Bool {
        var isSet: WindowsBool = false
        if SystemParametersInfoW(UINT(SPI_GETSCREENREADER), 0, &isSet, 0), isSet.boolValue { return true }
        var state: DWORD = 0, size = DWORD(MemoryLayout<DWORD>.size)
        let status = narratorKey.withCString(encodedAs: UTF16.self) { key in
            "RunningState".withCString(encodedAs: UTF16.self) { name in
                RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_DWORD), nil, &state, &size)
            }
        }
        return status == ERROR_SUCCESS && state != 0
    }

    private static let narratorKey = #"Software\Microsoft\Narrator\NoRoam"#

    // MARK: Watching

    private static func startWatching() {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                   queue: nil) { _ in
            MainActor.assumeIsolated { refresh() }
        }
        guard !(Platform.current is HeadlessPlatform) else { return }
        // The key is there once Narrator has run for the user.
        var key: HKEY?
        let opened = narratorKey.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(HKEY_CURRENT_USER, $0, 0, REGSAM(KEY_NOTIFY), &key)
        }
        guard opened == ERROR_SUCCESS, let key, let event = CreateEventW(nil, false, false, nil) else { return }
        watchedKey = key
        keyChanged = event
        var wait: HANDLE?
        // The key, the event and the wait last as long as the process.
        guard RegisterWaitForSingleObject(&wait, event, { _, _ in
            DispatchQueue.main.async {
                _ScreenReader.watchKey()
                _ScreenReader.refresh()
            }
        }, nil, INFINITE, ULONG(WT_EXECUTEDEFAULT)) else { return }
        watchKey()
    }

    private static var watchedKey: HKEY?
    private static var keyChanged: HANDLE?

    /// Asks for the event at the key's next change; each asking is for one.
    private static func watchKey() {
        guard let watchedKey, let keyChanged else { return }
        _ = RegNotifyChangeKeyValue(watchedKey, false, DWORD(REG_NOTIFY_CHANGE_LAST_SET), keyChanged, true)
    }
}
