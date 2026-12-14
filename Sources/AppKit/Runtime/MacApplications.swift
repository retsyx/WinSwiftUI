import FoundationCompat
import WSUPlatform

// A Mac's own applications by their paths: Docs/applications.md, "A Mac's
// applications".
//
// Mac code names a Mac's applications by the paths of their bundles
// (`/System/Applications/TextEdit.app`), which name nothing here. Such a path
// names the bundle of the Windows program that plays the application's part
// (Runtime/ApplicationBundles.swift), wherever a path reaches the file system
// (WSUDarwin's `_wsuMacApplicationPath(forMacPath:)`): the program the
// platform knows by the application's identifier, as the headless platform
// knows a Mac's, or else the program that opens the kind of document the
// application is for, the user's default first (whatever opens `.txt` for
// TextEdit). An application not listed here, or one no program plays, names
// nothing, as before.

@MainActor
enum _MacApplications {
    /// A Mac application: its bundle identifier, and the kinds of item it
    /// is for, filename extensions with their dots and URL schemes, the
    /// most telling first.
    struct Application {
        var identifier: String
        var kinds: [String]
    }

    /// A Mac's own applications, by name in lower case.
    static let known: [String: Application] = [
        "textedit": Application(identifier: "com.apple.TextEdit", kinds: [".txt", ".rtf"]),
        "preview": Application(identifier: "com.apple.Preview", kinds: [".pdf", ".png", ".jpg"]),
        "safari": Application(identifier: "com.apple.Safari", kinds: ["https", "http", ".html"]),
        "quicktime player": Application(identifier: "com.apple.QuickTimePlayerX", kinds: [".mp4", ".mov"]),
        "music": Application(identifier: "com.apple.Music", kinds: [".mp3", ".m4a"]),
        "photos": Application(identifier: "com.apple.Photos", kinds: [".jpg", ".heic", ".png"]),
        "mail": Application(identifier: "com.apple.mail", kinds: ["mailto"]),
        "calendar": Application(identifier: "com.apple.iCal", kinds: [".ics"]),
        "contacts": Application(identifier: "com.apple.AddressBook", kinds: [".vcf"]),
        "font book": Application(identifier: "com.apple.FontBook", kinds: [".ttf", ".otf"]),
        "archive utility": Application(identifier: "com.apple.archiveutility", kinds: [".zip"]),
        // Their documents run in them; no Windows program plays their part.
        "script editor": Application(identifier: "com.apple.ScriptEditor2", kinds: []),
        "terminal": Application(identifier: "com.apple.Terminal", kinds: []),
    ]

    /// The path of the bundle that stands for the application whose bundle
    /// is at `path`, in a folder a Mac keeps applications in. Nil for an
    /// application not listed, one no program plays, and with no platform.
    static func bundlePath(forApplicationAt path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        guard let application = known[name], Platform.isAvailable, let program = program(playing: application) else { return nil }
        return _ApplicationBundle.url(for: program)?.path
    }

    /// The program that plays an application's part: the one the platform
    /// knows by its identifier, or else the one that opens the first of its
    /// kinds any program opens, the default when there is one.
    private static func program(playing application: Application) -> PlatformApplication? {
        if let own = Platform.current.application(withIdentifier: application.identifier) { return own }
        for kind in application.kinds {
            let choice = Platform.current.applications(opening: kind)
            guard var program = choice.defaultApplication ?? choice.applications.first else { continue }
            // The system has just said the program opens this extension.
            if kind.hasPrefix("."), !program.extensions.contains(String(kind.dropFirst())) {
                program.extensions.append(String(kind.dropFirst()))
            }
            return program
        }
        return nil
    }
}

/// Called by CWSUAppKitSupport's initializer before `main`: from then on a
/// Mac application's path names the bundle that stands for it.
@_cdecl("wsu_appkit_install")
public func _wsuAppKitInstall() {
    _wsuMacApplicationResolver = { path in _onMain { _MacApplications.bundlePath(forApplicationAt: path) } }
}
