import Foundation
import FoundationCompat
import WSUAppKit

// Windows that come back at the next launch, as SwiftUI's state restoration
// brings them back on macOS.
//
// An app's scene windows are kept in a property list beside its defaults
// (`<defaults store>.savedState.plist`): for each window its scene, the value
// it presents, its `@SceneStorage` values and its frame. The list is written
// a moment after any of these changes and once more as the app terminates, so
// that an app that ended abnormally also comes back as it was. At launch the
// windows in the list open in place of the first scene's window.
//
// A window the user closes does not come back. But where an app quits with
// its last window (Windows), closing the last window is how the user quits
// it: the windows closed then are kept, unless the app goes on running.

/// A window as it is kept for the next launch.
internal struct _RestorableWindow: Codable, Equatable {
    /// The scene's identifier, if it has one.
    var sceneID: String?
    /// The scene's place among the app's scenes.
    var sceneIndex: Int
    /// The value the window presents, as JSON; nil for none.
    var value: Data?
    var sceneStorage: [String: _RestorableSceneValue]
    /// The window's frame in AppKit's screen coordinates (x, y, width,
    /// height): for a zoomed window, the frame it unzooms to.
    var frame: [Double]?
    var isZoomed: Bool

    var frameRect: NSRect? {
        guard let frame, frame.count == 4, frame[2] > 0, frame[3] > 0 else { return nil }
        return NSRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
    }
}

/// A `@SceneStorage` value, of one of the types scene storage holds.
internal enum _RestorableSceneValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case url(URL)
    case data(Data)

    init?(_ value: Any) {
        switch value {
        case let value as Bool: self = .bool(value)
        case let value as Int: self = .int(value)
        case let value as Double: self = .double(value)
        case let value as String: self = .string(value)
        case let value as URL: self = .url(value)
        case let value as Data: self = .data(value)
        default: return nil
        }
    }

    var value: Any {
        switch self {
        case let .bool(value): return value
        case let .int(value): return value
        case let .double(value): return value
        case let .string(value): return value
        case let .url(value): return value
        case let .data(value): return value
        }
    }
}

/// The file the windows are kept in.
internal enum _SceneRestorationFile {
    private struct Contents: Codable {
        var windows: [_RestorableWindow]
    }

    /// Beside the app's standard defaults store, under its name.
    static var standardURL: URL {
        URL(fileURLWithPath: _wsuDefaultsPath(forSuite: nil) + ".savedState.plist")
    }

    /// The windows kept at `url`, or none when there is no file or it cannot
    /// be read.
    static func read(_ url: URL) -> [_RestorableWindow] {
        guard let data = try? Data(contentsOf: url),
              let contents = try? PropertyListDecoder().decode(Contents.self, from: data) else { return [] }
        return contents.windows
    }

    static func write(_ windows: [_RestorableWindow], to url: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        do {
            let data = try encoder.encode(Contents(windows: windows))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            print("WinSwiftUI: the open windows could not be kept for the next launch: \(error)")
        }
    }
}
