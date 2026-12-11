import Foundation

/// One program of the machine the headless platform stands for.
public struct HeadlessApplication: Sendable {
    public var application: PlatformApplication
    /// The URL schemes it opens.
    public var schemes: [String]
    /// The kinds it is the default for: filename extensions with their dots,
    /// and URL schemes.
    public var defaults: Set<String>

    public init(_ application: PlatformApplication, schemes: [String] = [], defaults: Set<String> = []) {
        self.application = application
        self.schemes = schemes
        self.defaults = defaults
    }

    /// A program by name and bundle identifier, started by a path as a Mac's is.
    public init(name: String, identifier: String, folder: String = "/System/Applications", extensions: [String],
                schemes: [String] = [], defaults: Set<String> = []) {
        self.init(PlatformApplication(identifier: identifier, name: name,
                                      executablePath: "\(folder)/\(name).app/Contents/MacOS/\(name)", extensions: extensions),
                  schemes: schemes, defaults: defaults)
    }

    /// A few of the programs every Mac has, with the documents each opens:
    /// what the tests of a Mac app expect to find. A test replaces
    /// `HeadlessPlatform.applications` to stand for another machine.
    public static let stock: [HeadlessApplication] = [
        HeadlessApplication(name: "TextEdit", identifier: "com.apple.TextEdit",
                            extensions: ["txt", "text", "rtf", "md", "markdown", "csv", "tsv", "json", "yaml", "yml", "toml",
                                         "xml", "html", "htm", "docx"],
                            defaults: [".txt", ".text", ".rtf", ".md", ".markdown", ".csv", ".tsv", ".json", ".yaml", ".yml",
                                       ".toml", ".xml", ".docx"]),
        HeadlessApplication(name: "Preview", identifier: "com.apple.Preview",
                            extensions: ["pdf", "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "heic", "heif", "webp", "svg"],
                            defaults: [".pdf", ".png", ".jpg", ".jpeg", ".gif", ".tif", ".tiff", ".bmp", ".heic", ".heif", ".webp"]),
        HeadlessApplication(name: "Safari", identifier: "com.apple.Safari", folder: "/Applications",
                            extensions: ["html", "htm", "svg", "pdf", "webp"], schemes: ["http", "https"],
                            defaults: [".html", ".htm", ".svg", "http", "https"]),
        HeadlessApplication(name: "QuickTime Player", identifier: "com.apple.QuickTimePlayerX",
                            extensions: ["mov", "mp4", "m4v", "mp3", "m4a", "wav"],
                            defaults: [".mov", ".mp4", ".m4v", ".mp3", ".m4a", ".wav"]),
        HeadlessApplication(name: "Script Editor", identifier: "com.apple.ScriptEditor2", folder: "/System/Applications/Utilities",
                            extensions: ["scpt", "applescript", "txt"], defaults: [".scpt", ".applescript"]),
        HeadlessApplication(name: "Terminal", identifier: "com.apple.Terminal", folder: "/System/Applications/Utilities",
                            extensions: ["command", "sh", "tool"], defaults: [".command", ".tool"]),
    ]
}

/// A request to open files with a program, as the headless platform recorded it.
public struct HeadlessOpening: Equatable, Sendable {
    public var paths: [String]
    public var application: PlatformApplication
    public var arguments: [String]
}

extension HeadlessPlatform {
    public func applications(opening kind: String) -> PlatformApplicationChoice {
        let kind = kind.lowercased()
        let matching = applications.filter { entry in
            kind.hasPrefix(".") ? entry.application.extensions.contains(String(kind.dropFirst())) : entry.schemes.contains(kind)
        }
        let preferred = matching.first { $0.defaults.contains(kind) }?.application
        let others = matching.map(\.application).filter { $0 != preferred }
        return PlatformApplicationChoice(applications: (preferred.map { [$0] } ?? []) + others, defaultApplication: preferred)
    }

    /// One of `applications`, by the path it is started by.
    public func application(atPath path: String) -> PlatformApplication? {
        applications.first { $0.application.executablePath == path }?.application
    }

    public func application(withIdentifier identifier: String) -> PlatformApplication? {
        applications.first { $0.application.identifier.lowercased() == identifier.lowercased() }?.application
    }

    public func isProgramExtension(_ fileExtension: String) -> Bool {
        programExtensions.contains(fileExtension.lowercased())
    }

    /// Records the request; nothing is started.
    public func open(_ paths: [String], with application: PlatformApplication, arguments: [String]) -> PlatformLaunch? {
        openings.append(HeadlessOpening(paths: paths, application: application, arguments: arguments))
        return opensSucceed ? PlatformLaunch(processIdentifier: nil) : nil
    }

    /// A placeholder `pointSize` square.
    public func makeApplicationIcon(_ application: PlatformApplication, pointSize: Double) -> (any PlatformImage)? {
        HeadlessImage(source: .applicationIcon(identifier: application.identifier),
                      size: CGSize(width: pointSize, height: pointSize))
    }

    /// A placeholder `pointSize` square.
    public func makeFileIcon(forExtension fileExtension: String, isDirectory: Bool, pointSize: Double) -> (any PlatformImage)? {
        HeadlessImage(source: .typeIcon(fileExtension: fileExtension, isDirectory: isDirectory),
                      size: CGSize(width: pointSize, height: pointSize))
    }
}
