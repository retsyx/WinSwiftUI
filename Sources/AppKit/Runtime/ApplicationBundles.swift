import FoundationCompat
import WSUPlatform
import WSUUniformTypeIdentifiers

// A program as an application bundle: Docs/applications.md.
//
// Mac code knows another application by the URL of its bundle and reads the
// bundle to learn about it: its identifier, its name, the documents it
// declares. A Windows program has no bundle. So each program the platform
// names (WSUPlatform's Applications.swift) is given one, made when it is
// first asked for and kept in the platform's folder for them:
//
//     <folder>\<identifier>\<digest>\<Name>.app\Contents\Info.plist
//     <folder>\<identifier>\Application.plist
//
// `Bundle(url:)`, `FileManager` and `URL.resourceValues` then read it as they
// read any bundle. Its Info.plist holds what Apple's keys can say (the
// identifier, the name, the package type, the document types) and, under a
// key of this layer's, what starts the program again.
//
// A bundle is never written again. Windows Foundation reads a bundle's
// Info.plist once in a process's life and keeps it by the bundle's URL, so a
// bundle changed in place would be read as it first was. A program whose
// facts change (it is found to open another kind of document, it moves, the
// system shows it by another name) is given another bundle instead, in a
// folder named by a digest of its Info.plist: the same facts give the same
// URL in every process, and other facts another. What is known of the
// program, across processes, is kept beside the bundles in
// `Application.plist`, which is this layer's alone and is written again:
// the newest bundle is made from it, and it is what a bundle of any age
// starts.

@MainActor
enum _ApplicationBundle {
    /// The layer's own key in a bundle's Info.plist: a dictionary of the
    /// keys below. The record beside the bundles holds the same keys, and
    /// the program's identifier and name under Apple's.
    static let key = "WSUApplication"
    static let executablePathKey = "ExecutablePath"
    static let appUserModelIDKey = "AppUserModelID"
    /// The filename extensions the bundle's document types were made from.
    static let extensionsKey = "Extensions"
    /// The record's name in a program's folder.
    static let recordName = "Application.plist"

    /// What this process last wrote or read of each program's record, by
    /// the path of the program's folder.
    private static var known: [String: PlatformApplication] = [:]

    /// Forgets what this process knows, as a new process knows nothing.
    static func _forgetForTesting() { known = [:] }

    /// The bundle that stands for a program as it is known now: what the
    /// platform says of it, with every kind of document it was found to
    /// open before. Nil when it cannot be written.
    static func url(for application: PlatformApplication) -> URL? {
        let folder = self.folder(ofIdentifier: application.identifier)
        var merged = application
        func merge(_ earlier: PlatformApplication?) {
            var seen = Set<String>()
            merged.extensions = ((earlier?.extensions ?? []) + merged.extensions).map { $0.lowercased() }
                .filter { !$0.isEmpty && seen.insert($0).inserted }.sorted()
        }
        merge(known[folder.path])
        if known[folder.path] != merged {
            // Another process may have learned more meanwhile.
            merge(record(in: folder))
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var record = own(merged)
                record["CFBundleIdentifier"] = merged.identifier
                record["CFBundleName"] = merged.name
                try PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0)
                    .write(to: folder.appendingPathComponent(recordName, isDirectory: false), options: .atomic)
            } catch {
                return nil
            }
            known[folder.path] = merged
        }

        let info = self.info(for: merged)
        let url = folder.appendingPathComponent(digest(of: info), isDirectory: true)
            .appendingPathComponent(fileName(merged.name) + ".app", isDirectory: true)
        let plist = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        if !FileManager.default.fileExists(atPath: plist.path) {
            do {
                let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: plist, options: .atomic)
            } catch {
                return nil
            }
        }
        return url
    }

    /// The program a bundle of this layer's stands for, or the program in a
    /// file that is one itself. A Mac application's path names the bundle
    /// that stands for it (MacApplications.swift). Nil for anything else, a
    /// Mac's own application bundle included: nothing here can start it. A
    /// bundle counts only where the layer keeps its own, so that a folder
    /// from elsewhere cannot name a program to start. What starts the program
    /// is what is known of it now, which an older bundle may not say.
    static func application(at url: URL) -> PlatformApplication? {
        guard url.isFileURL else { return nil }
        let url = url.pathExtension.lowercased() == "app" ? _wsuFileSystemURL(url) : url
        guard url.pathExtension.lowercased() == "app" else { return Platform.current.application(atPath: url.path) }
        let home = Platform.current.applicationBundlesFolder.standardizedFileURL.path.lowercased()
        guard url.standardizedFileURL.path.lowercased().hasPrefix(home.hasSuffix("/") ? home : home + "/") else { return nil }
        guard let info = propertyList(at: url.appendingPathComponent("Contents/Info.plist", isDirectory: false)),
              let identifier = info["CFBundleIdentifier"] as? String else { return nil }
        let folder = self.folder(ofIdentifier: identifier)
        if let current = known[folder.path] ?? record(in: folder), current.identifier.lowercased() == identifier.lowercased() {
            return current
        }
        return application(from: info)
    }

    /// The bundle of the program with an identifier, among those made
    /// before: bundle identifiers compare without regard to case.
    static func url(withIdentifier identifier: String) -> URL? {
        guard let recorded = record(in: folder(ofIdentifier: identifier)),
              recorded.identifier.lowercased() == identifier.lowercased() else { return nil }
        return url(for: recorded)
    }

    private static func folder(ofIdentifier identifier: String) -> URL {
        // NTFS compares names without regard to case, as bundle identifiers compare.
        Platform.current.applicationBundlesFolder.appendingPathComponent(fileName(identifier), isDirectory: true)
    }

    /// What is recorded of the program in a folder.
    private static func record(in folder: URL) -> PlatformApplication? {
        propertyList(at: folder.appendingPathComponent(recordName, isDirectory: false)).flatMap { record in
            application(from: [key: record, "CFBundleIdentifier": record["CFBundleIdentifier"] as Any,
                               "CFBundleName": record["CFBundleName"] as Any])
        }
    }

    private static func propertyList(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// The program an Info.plist with the layer's key describes.
    private static func application(from info: [String: Any]) -> PlatformApplication? {
        guard let own = info[key] as? [String: Any], let identifier = info["CFBundleIdentifier"] as? String,
              let name = info["CFBundleName"] as? String else { return nil }
        let executable = own[executablePathKey] as? String, model = own[appUserModelIDKey] as? String
        guard executable != nil || model != nil else { return nil }
        return PlatformApplication(identifier: identifier, name: name, executablePath: executable, appUserModelID: model,
                                   extensions: own[extensionsKey] as? [String] ?? [])
    }

    /// What the layer's key holds for a program.
    private static func own(_ application: PlatformApplication) -> [String: Any] {
        var own: [String: Any] = [extensionsKey: application.extensions]
        own[executablePathKey] = application.executablePath
        own[appUserModelIDKey] = application.appUserModelID
        return own
    }

    /// A name for an Info.plist's contents: sixteen hexadecimal digits of a
    /// hash (FNV-1a, 64 bits) of its keys and values in a fixed order.
    private static func digest(of info: [String: Any]) -> String {
        func text(_ value: Any) -> String {
            if let dictionary = value as? [String: Any] {
                return "{" + dictionary.keys.sorted().map { "\($0)=\(text(dictionary[$0]!))" }.joined(separator: ";") + "}"
            }
            if let array = value as? [Any] { return "[" + array.map(text).joined(separator: ",") + "]" }
            return "\"\(value)\""
        }
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text(info).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    /// The Info.plist of a program's bundle.
    private static func info(for application: PlatformApplication) -> [String: Any] {
        // Windows registers a program for extensions, and does not say
        // whether it views or edits them: every one is declared as edited,
        // but those of files that run when opened, for which whatever opens
        // them is their shell.
        var documents: [[String: Any]] = []
        for (role, extensions) in [("Editor", application.extensions.filter { !runs($0) }), ("Shell", application.extensions.filter(runs))]
        where !extensions.isEmpty {
            var entry: [String: Any] = ["CFBundleTypeRole": role, "CFBundleTypeExtensions": extensions]
            var types: [String] = []
            for type in extensions.compactMap({ UTType(filenameExtension: $0) }) where !type.isDynamic && !types.contains(type.identifier) {
                types.append(type.identifier)
            }
            if !types.isEmpty { entry["LSItemContentTypes"] = types }
            documents.append(entry)
        }
        return [
            "CFBundleIdentifier": application.identifier,
            "CFBundleName": application.name,
            "CFBundleDisplayName": application.name,
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleDocumentTypes": documents,
            key: own(application),
        ]
    }

    /// Whether opening a file of an extension runs it: the platform says so,
    /// or its type is a program's or a script's.
    static func runs(_ fileExtension: String) -> Bool {
        if Platform.current.isProgramExtension("." + fileExtension) { return true }
        guard let type = UTType(filenameExtension: fileExtension) else { return false }
        return type.conforms(to: .executable) || type.conforms(to: .script)
    }

    /// A text as one component of a path: without the characters Windows
    /// refuses in a file's name, and without a dot or space at its end.
    static func fileName(_ text: String) -> String {
        let refused: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]
        var name = String(text.map { refused.contains($0) || $0.unicodeScalars.contains { $0.value < 0x20 } ? "_" : $0 })
        while let last = name.last, last == "." || last == " " { name.removeLast() }
        return name.isEmpty ? "Application" : name
    }
}
