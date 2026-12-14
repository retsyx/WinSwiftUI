@testable import WSUAppKit
import WSUPlatform
import WSUUniformTypeIdentifiers
import XCTest

/// NSWorkspace and other applications, over the headless platform's fixed
/// programs. Nothing is started: the platform records what it is asked to
/// open. The bundles are made in a folder of the test's own, which it removes.
final class WorkspaceApplicationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-workspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor
    private func install() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        platform.applicationBundlesFolder = root.appendingPathComponent("Applications", isDirectory: true)
        return platform
    }

    private func document(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("contents".utf8).write(to: url)
        return url
    }

    /// The roles under which a bundle lists a document, as Mac code reads
    /// them from `CFBundleDocumentTypes` (LAD's check of an app, in short),
    /// through `Bundle(url:)` as an app module has it.
    private func roles(of application: URL, opening type: UTType, extension ext: String) -> [String] {
        let documentTypes = Bundle(_wsuURL: application)?.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        return documentTypes.compactMap { entry in
            let types = entry["LSItemContentTypes"] as? [String] ?? []
            let extensions = (entry["CFBundleTypeExtensions"] as? [String] ?? []).map { $0.lowercased() }
            let lists = extensions.contains(ext) || types.contains { declared in
                declared.lowercased() == type.identifier.lowercased() || UTType(declared).map { type.conforms(to: $0) } == true
            }
            return lists ? entry["CFBundleTypeRole"] as? String ?? "Editor" : nil
        }
    }

    func testTheApplicationThatOpensADocumentIsABundle() throws {
        try onMainActor {
            _ = install()
            let notes = try document("Notes.txt")
            let application = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: notes))
            XCTAssertEqual(application.lastPathComponent, "TextEdit.app")
            // In the folder of its identifier, in one named by a digest of its Info.plist.
            let digest = application.deletingLastPathComponent()
            XCTAssertEqual(digest.lastPathComponent.count, 16)
            XCTAssertEqual(digest.deletingLastPathComponent().lastPathComponent, "com.apple.TextEdit")
            XCTAssertTrue(application.path.hasPrefix(root.path))
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: notes), application, "asking again gives the same bundle")

            // Mac code reads the application through its bundle.
            let bundle = try XCTUnwrap(Bundle(url: application))
            XCTAssertEqual(bundle.bundleIdentifier, "com.apple.TextEdit")
            XCTAssertEqual(bundle.infoDictionary?["CFBundleName"] as? String, "TextEdit")
            XCTAssertEqual(bundle.infoDictionary?["CFBundleDisplayName"] as? String, "TextEdit")
            XCTAssertEqual(bundle.infoDictionary?["CFBundlePackageType"] as? String, "APPL")
            XCTAssertEqual(roles(of: application, opening: .plainText, extension: "txt"), ["Editor"])
            XCTAssertEqual(roles(of: application, opening: .pdf, extension: "pdf"), [], "it lists only what it opens")
            XCTAssertEqual(roles(of: application, opening: .json, extension: "json"), ["Editor"])
            XCTAssertEqual(FileManager.default._wsuDisplayName(atPath: application.path), "TextEdit")

            let values = try application._wsuResourceValues(forKeys: [.isApplicationKey, .isPackageKey, .contentTypeKey])
            XCTAssertEqual(values._wsuIsApplication, true)
            XCTAssertEqual(values.isPackage, true)
            XCTAssertEqual(values.contentType, .applicationBundle)
        }
    }

    func testEveryApplicationThatOpensADocumentTheDefaultFirst() throws {
        try onMainActor {
            _ = install()
            let pdf = try document("Datasheet.pdf")
            let all = NSWorkspace.shared.urlsForApplications(toOpen: pdf)
            XCTAssertEqual(all.map(\.lastPathComponent), ["Preview.app", "Safari.app"])
            XCTAssertEqual(all.first, NSWorkspace.shared.urlForApplication(toOpen: pdf))
            XCTAssertEqual(all.compactMap { Bundle(url: $0)?.bundleIdentifier }, ["com.apple.Preview", "com.apple.Safari"])

            // By type: every extension of the type, each program once.
            XCTAssertEqual(NSWorkspace.shared.urlsForApplications(toOpen: UTType.pdf), all)
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: UTType.pdf), all.first)
            let jpeg = NSWorkspace.shared.urlsForApplications(toOpen: UTType.jpeg)
            XCTAssertEqual(jpeg.map(\.lastPathComponent), ["Preview.app"])
            let text = NSWorkspace.shared.urlsForApplications(toOpen: UTType.plainText)
            XCTAssertEqual(text.map(\.lastPathComponent), ["TextEdit.app", "Script Editor.app"])
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText)?.lastPathComponent, "TextEdit.app")

            // A URL that is no file is opened by its scheme's program.
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com/a.pdf")!)?.lastPathComponent, "Safari.app")
        }
    }

    func testNothingOpensWhatNoProgramIsRegisteredFor() throws {
        try onMainActor {
            _ = install()
            XCTAssertNil(NSWorkspace.shared.urlForApplication(toOpen: try document("Part.zzqx")))
            XCTAssertTrue(NSWorkspace.shared.urlsForApplications(toOpen: try document("Part.zzqx")).isEmpty)
            XCTAssertNil(NSWorkspace.shared.urlForApplication(toOpen: try document("README")))
            XCTAssertNil(NSWorkspace.shared.urlForApplication(toOpen: try XCTUnwrap(UTType(filenameExtension: "zzqx"))))
            XCTAssertTrue(NSWorkspace.shared.urlsForApplications(toOpen: UTType.data).isEmpty)
            XCTAssertNil(NSWorkspace.shared.urlForApplication(toOpen: URL(string: "gopher://example.com")!))
            // A program that opens shell scripts without being their default.
            let script = try document("Build.sh")
            XCTAssertNil(NSWorkspace.shared.urlForApplication(toOpen: script))
            XCTAssertEqual(NSWorkspace.shared.urlsForApplications(toOpen: script).map(\.lastPathComponent), ["Terminal.app"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Applications/com.apple.TextEdit").path),
                           "a bundle is made only for a program that was asked for")
        }
    }

    func testAProgramIsTheShellOfFilesThatRunWhenOpened() throws {
        try onMainActor {
            let platform = install()
            let terminal = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("Deploy.command")))
            XCTAssertEqual(roles(of: terminal, opening: .shellScript, extension: "command"), ["Shell"])
            XCTAssertEqual(roles(of: terminal, opening: .shellScript, extension: "sh"), ["Shell"])

            // Windows registers a program for extensions and says nothing of
            // roles: a program is an editor of documents, and the shell of
            // what the system or the type says is a program.
            let editor = PlatformApplication(identifier: "Code.exe", name: "Code", executablePath: #"C:\Programs\Code.exe"#,
                                             extensions: ["txt", "py", "ps1", "json"])
            platform.applications = [HeadlessApplication(editor, defaults: [".txt"])]
            platform.programExtensions = [".ps1"]
            let code = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("Notes.txt")))
            let documentTypes = try XCTUnwrap(Bundle(url: code)?.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
            XCTAssertEqual(documentTypes.count, 2)
            XCTAssertEqual(documentTypes[0]["CFBundleTypeRole"] as? String, "Editor")
            XCTAssertEqual(documentTypes[0]["CFBundleTypeExtensions"] as? [String], ["json", "txt"])
            XCTAssertEqual(documentTypes[0]["LSItemContentTypes"] as? [String], ["public.json", "public.plain-text"])
            XCTAssertEqual(documentTypes[1]["CFBundleTypeRole"] as? String, "Shell")
            XCTAssertEqual(documentTypes[1]["CFBundleTypeExtensions"] as? [String], ["ps1", "py"])
            XCTAssertEqual(documentTypes[1]["LSItemContentTypes"] as? [String], ["public.python-script"])
            XCTAssertEqual(roles(of: code, opening: .plainText, extension: "txt"), ["Editor"])
            // A script is text too, which the program edits; that it is the
            // script's shell is what Mac code refuses it for.
            XCTAssertEqual(roles(of: code, opening: .pythonScript, extension: "py"), ["Editor", "Shell"])
        }
    }

    /// Windows Foundation reads a bundle's Info.plist once and keeps it, so
    /// a bundle is never changed: what is learned of a program makes another.
    func testAProgramFoundToOpenMoreGetsAnotherBundle() throws {
        try onMainActor {
            let platform = install()
            // The system is asked about one extension at a time.
            var viewer = PlatformApplication(identifier: "viewer.exe", name: "Viewer", executablePath: #"C:\Programs\viewer.exe"#,
                                             extensions: ["png"])
            platform.applications = [HeadlessApplication(viewer, defaults: [".png"])]
            let first = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("a.png")))
            XCTAssertEqual(roles(of: first, opening: .png, extension: "png"), ["Editor"])
            XCTAssertEqual(roles(of: first, opening: .jpeg, extension: "jpg"), [])
            let written = try Data(contentsOf: first.appendingPathComponent("Contents/Info.plist"))

            viewer.extensions = ["jpg"]
            platform.applications = [HeadlessApplication(viewer, defaults: [".jpg", ".png"])]
            let second = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("b.jpg")))
            XCTAssertNotEqual(second, first)
            XCTAssertEqual(second.deletingLastPathComponent().deletingLastPathComponent(), first.deletingLastPathComponent().deletingLastPathComponent())
            XCTAssertEqual(roles(of: second, opening: .jpeg, extension: "jpg"), ["Editor"])
            XCTAssertEqual(roles(of: second, opening: .png, extension: "png"), ["Editor"], "what it was found to open before stays")
            XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("Contents/Info.plist")), written, "the first bundle is as it was")
            XCTAssertEqual(roles(of: first, opening: .jpeg, extension: "jpg"), [])

            // From then on every question about the program gives the one bundle.
            viewer.extensions = ["png"]
            platform.applications = [HeadlessApplication(viewer, defaults: [".jpg", ".png"])]
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: try document("c.png")), second)
            viewer.extensions = ["jpg"]
            platform.applications = [HeadlessApplication(viewer, defaults: [".jpg", ".png"])]
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: try document("d.jpg")), second)
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "VIEWER.EXE"), second)

            // A program moved and renamed: another bundle, which knows what the others did,
            // and every bundle starts the program where it is now.
            viewer.name = "Viewer Pro"
            viewer.executablePath = #"D:\Programs\viewer.exe"#
            platform.applications = [HeadlessApplication(viewer, defaults: [".jpg"])]
            let renamed = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("e.jpg")))
            XCTAssertEqual(renamed.lastPathComponent, "Viewer Pro.app")
            XCTAssertEqual(roles(of: renamed, opening: .png, extension: "png"), ["Editor"])
            for bundle in [first, second, renamed] {
                XCTAssertEqual(_ApplicationBundle.application(at: bundle)?.executablePath, #"D:\Programs\viewer.exe"#)
            }
            NSWorkspace.shared.open([try document("f.png")], withApplicationAt: first, configuration: NSWorkspace.OpenConfiguration())
            XCTAssertEqual(platform.openings.last?.application.executablePath, #"D:\Programs\viewer.exe"#)
        }
    }

    /// What one process learned, the next knows: the same bundle from the start.
    func testWhatIsKnownOfAProgramOutlastsTheProcess() throws {
        try onMainActor {
            let platform = install()
            var viewer = PlatformApplication(identifier: "viewer.exe", name: "Viewer", executablePath: #"C:\Programs\viewer.exe"#,
                                             extensions: ["png"])
            platform.applications = [HeadlessApplication(viewer, defaults: [".png", ".jpg"])]
            _ = NSWorkspace.shared.urlForApplication(toOpen: try document("a.png"))
            viewer.extensions = ["jpg"]
            platform.applications = [HeadlessApplication(viewer, defaults: [".png", ".jpg"])]
            let learned = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("b.jpg")))

            // Another platform over the same folder knows nothing in memory.
            let later = installHeadlessPlatform()
            later.applicationBundlesFolder = platform.applicationBundlesFolder
            _ApplicationBundle._forgetForTesting()
            viewer.extensions = ["png"]
            later.applications = [HeadlessApplication(viewer, defaults: [".png"])]
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(toOpen: try document("c.png")), learned)
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "viewer.exe"), learned)
        }
    }

    func testAnApplicationIsFoundByItsIdentifier() throws {
        try onMainActor {
            let platform = install()
            let preview = try XCTUnwrap(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.preview"))
            XCTAssertEqual(preview.lastPathComponent, "Preview.app")
            XCTAssertEqual(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.apple.Preview"), [preview])
            XCTAssertNil(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.example.nothing"))
            XCTAssertTrue(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.example.nothing").isEmpty)

            // One the system no longer finds by its identifier is still
            // known by the bundle made for it.
            platform.applications = []
            XCTAssertEqual(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview"), preview)
        }
    }

    func testOpeningWithAnApplicationAsksThePlatform() throws {
        try onMainActor {
            let platform = install()
            let notes = try document("Notes.txt"), more = try document("More.txt")
            let textEdit = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: notes))

            let done = expectation(description: "the handler is called")
            var result: (NSRunningApplication?, (any Error)?)
            NSWorkspace.shared.open([notes, more], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration()) { application, error in
                XCTAssertFalse(Thread.isMainThread, "Apple calls the handler on a concurrent queue")
                result = (application, error)
                done.fulfill()
            }
            XCTAssertEqual(platform.openings.count, 1)
            XCTAssertEqual(platform.openings[0].paths, [notes.path, more.path])
            XCTAssertEqual(platform.openings[0].application.identifier, "com.apple.TextEdit")
            XCTAssertEqual(platform.openings[0].arguments, [])
            wait(for: [done], timeout: 5)
            XCTAssertNil(result.1)
            let running = try XCTUnwrap(result.0)
            XCTAssertEqual(running.bundleIdentifier, "com.apple.TextEdit")
            XCTAssertEqual(running.bundleURL, textEdit)
            XCTAssertEqual(running.localizedName, "TextEdit")
            XCTAssertEqual(running.processIdentifier, -1, "the system did not say which process took the documents")

            // Arguments reach a program started by its path.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = ["--read-only"]
            configuration.activates = false
            NSWorkspace.shared.open([notes], withApplicationAt: textEdit, configuration: configuration)
            XCTAssertEqual(platform.openings.last?.arguments, ["--read-only"])
            NSWorkspace.shared.openApplication(at: textEdit, configuration: NSWorkspace.OpenConfiguration())
            XCTAssertEqual(platform.openings.last?.paths, [])
            XCTAssertTrue(platform.openedURLs.isEmpty)
        }
    }

    func testTheAsyncFormsReturnTheApplicationOrThrow() async throws {
        let (platform, notes, textEdit) = try await MainActor.run {
            let platform = install()
            let notes = try document("Notes.txt")
            return (platform, notes, try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: notes)))
        }
        let running = try await NSWorkspace.shared.open([notes], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        XCTAssertEqual(running.bundleIdentifier, "com.apple.TextEdit")
        let openings = await MainActor.run { platform.openings }
        XCTAssertEqual(openings.map(\.paths), [[notes.path]])

        // The system's own way of opening a URL, and the program it is known to use.
        let opened = try await NSWorkspace.shared.open(notes, configuration: NSWorkspace.OpenConfiguration())
        XCTAssertEqual(opened.bundleIdentifier, "com.apple.TextEdit")
        let urls = await MainActor.run { platform.openedURLs }
        XCTAssertEqual(urls, [notes])
        let started = try await NSWorkspace.shared.openApplication(at: textEdit, configuration: NSWorkspace.OpenConfiguration())
        XCTAssertEqual(started.localizedName, "TextEdit")

        // What cannot be opened is an error, not a silence.
        await MainActor.run { platform.opensSucceed = false }
        do {
            try await NSWorkspace.shared.open([notes], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
            XCTFail("a refused open throws")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .executableLoad) }
        await MainActor.run { platform.opensSucceed = true }
        let missing = root.appendingPathComponent("Missing.txt")
        do {
            try await NSWorkspace.shared.open([missing], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
            XCTFail("a missing document throws")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile) }
        do {
            try await NSWorkspace.shared.open([notes], withApplicationAt: URL(fileURLWithPath: "/Applications/Nothing Here.app"),
                                              configuration: NSWorkspace.OpenConfiguration())
            XCTFail("an application that is not there throws")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile) }
        let count = await MainActor.run { platform.openings.count }
        XCTAssertEqual(count, 3, "nothing more reached the platform")
    }

    func testOnlyTheLayersOwnBundlesStartAProgram() throws {
        try onMainActor {
            let platform = install()
            let notes = try document("Notes.txt")
            let textEdit = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: notes))
            // A copy of a bundle elsewhere, and an application a test or a Mac made.
            let copy = root.appendingPathComponent("Elsewhere/TextEdit.app", isDirectory: true)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: textEdit, to: copy)
            XCTAssertEqual(Bundle(url: copy)?.bundleIdentifier, "com.apple.TextEdit")
            for application in [copy, root.appendingPathComponent("Applications/Made.app", isDirectory: true)] {
                try FileManager.default.createDirectory(at: application.appendingPathComponent("Contents"), withIntermediateDirectories: true)
                let done = expectation(description: "refused")
                NSWorkspace.shared.open([notes], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { running, error in
                    XCTAssertNil(running)
                    XCTAssertEqual((error as? CocoaError)?.code, .executableNotLoadable)
                    done.fulfill()
                }
                wait(for: [done], timeout: 5)
            }
            XCTAssertTrue(platform.openings.isEmpty)

            // A program's own file opens documents too.
            let program = PlatformApplication(identifier: "viewer.exe", name: "Viewer", executablePath: root.appendingPathComponent("viewer.exe").path)
            platform.applications = [HeadlessApplication(program)]
            NSWorkspace.shared.open([notes], withApplicationAt: URL(fileURLWithPath: program.executablePath!),
                                    configuration: NSWorkspace.OpenConfiguration())
            XCTAssertEqual(platform.openings.map(\.application), [program])
        }
    }

    /// LAD's "Other…": an open panel for applications, whose choice is
    /// opened with like any application.
    func testAnOpenPanelForApplicationsChoosesAProgramAsItsBundle() throws {
        try onMainActor {
            let platform = install()
            let path = root.appendingPathComponent("Programs/viewer.exe").path
            let viewer = PlatformApplication(identifier: "viewer.exe", name: "Drawing Viewer", executablePath: path, extensions: ["dxf"])
            platform.applications = [HeadlessApplication(viewer)]

            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.application]
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            platform.queueFileDialogResponse(FileDialogResult(paths: [path]))
            XCTAssertEqual(panel.runModal(), .OK)
            let options = try XCTUnwrap(platform.fileDialogs.last?.options)
            XCTAssertEqual(options.types.map(\.extensions), [["exe"]], "an application here is a program's file")
            XCTAssertEqual(options.types.map(\.isPackage), [false])
            XCTAssertFalse(options.allowsOtherTypes)

            let application = try XCTUnwrap(panel.url)
            XCTAssertEqual(application.lastPathComponent, "Drawing Viewer.app")
            XCTAssertEqual(Bundle(url: application)?.bundleIdentifier, "viewer.exe")
            XCTAssertEqual(FileManager.default._wsuDisplayName(atPath: application.path), "Drawing Viewer")
            XCTAssertEqual(roles(of: application, opening: try XCTUnwrap(UTType(filenameExtension: "dxf")), extension: "dxf"), ["Editor"])
            XCTAssertEqual(roles(of: application, opening: .pdf, extension: "pdf"), [], "it lists what it is registered for, and no more")
            NSWorkspace.shared.open([try document("Plate.dxf")], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
            XCTAssertEqual(platform.openings.map(\.application.executablePath), [path])

            // A file that is no program is chosen as itself, and another panel is as before.
            platform.queueFileDialogResponse(FileDialogResult(paths: [root.appendingPathComponent("Programs/readme.txt").path]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(panel.url?.lastPathComponent, "readme.txt")
            let other = NSOpenPanel()
            other.allowedContentTypes = [.exe]
            platform.queueFileDialogResponse(FileDialogResult(paths: [path]))
            XCTAssertEqual(other.runModal(), .OK)
            XCTAssertEqual(other.url?.lastPathComponent, "viewer.exe")
        }
    }

    func testIconsOfTypesAndApplications() throws {
        try onMainActor {
            _ = install()
            @MainActor func source(_ image: NSImage) -> HeadlessImage.Source? { (image._platformImage() as? HeadlessImage)?.source }
            let pdf = NSWorkspace.shared.icon(for: .pdf)
            XCTAssertEqual(source(pdf), .typeIcon(fileExtension: ".pdf", isDirectory: false))
            XCTAssertEqual(pdf.size, NSSize(width: 32, height: 32))
            XCTAssertEqual(source(NSWorkspace.shared.icon(for: .folder)), .typeIcon(fileExtension: "", isDirectory: true))
            XCTAssertEqual(source(NSWorkspace.shared.icon(for: .package)), .typeIcon(fileExtension: "", isDirectory: true),
                           "a package is shown as the folder it is")
            XCTAssertEqual(source(NSWorkspace.shared.icon(for: .data)), .typeIcon(fileExtension: "", isDirectory: false))
            let unknown = try XCTUnwrap(UTType(filenameExtension: "zzqx"))
            XCTAssertEqual(source(NSWorkspace.shared.icon(for: unknown)), .typeIcon(fileExtension: ".zzqx", isDirectory: false))

            // The system may share its icon images; a copy is sized, as LAD does.
            let copy = try XCTUnwrap(pdf.copy() as? NSImage)
            copy.size = NSSize(width: 16, height: 16)
            XCTAssertEqual(pdf.size, NSSize(width: 32, height: 32))

            let textEdit = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: try document("Notes.txt")))
            XCTAssertEqual(source(NSWorkspace.shared.icon(forFile: textEdit.path)), .applicationIcon(identifier: "com.apple.TextEdit"))
            // In a Mac app's form too, as app code names files.
            XCTAssertEqual(source(NSWorkspace.shared.icon(forFile: "/" + textEdit.path)), .applicationIcon(identifier: "com.apple.TextEdit"))
            let folder = root.appendingPathComponent("Plain.app", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertEqual(source(NSWorkspace.shared.icon(forFile: folder.path)), .fileIcon(path: folder.path))
        }
    }

    /// A Mac's own applications by the paths Mac code names them by, as
    /// LAD's tests open a document with TextEdit's.
    func testAMacsApplicationIsTheProgramThatPlaysItsPart() throws {
        try onMainActor {
            let platform = install()
            @MainActor func source(_ image: NSImage) -> HeadlessImage.Source? { (image._platformImage() as? HeadlessImage)?.source }
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app", isDirectory: true)
            let markdown = try XCTUnwrap(UTType(filenameExtension: "md"))

            // The headless platform's own TextEdit, known by Apple's identifier.
            let bundle = try XCTUnwrap(Bundle(_wsuURL: textEdit))
            XCTAssertEqual(bundle.bundleIdentifier, "com.apple.TextEdit")
            XCTAssertTrue(_wsuWin32Path(textEdit.path).hasPrefix(platform.applicationBundlesFolder.path), "the bundle that stands for it")
            XCTAssertTrue(FileManager.default.fileExists(atPath: _wsuWin32Path(textEdit.path + "/Contents/Info.plist")))
            XCTAssertEqual(roles(of: textEdit, opening: markdown, extension: "md"), ["Editor"])
            XCTAssertEqual(FileManager.default._wsuDisplayName(atPath: textEdit.path), "TextEdit")
            XCTAssertEqual(FileManager.default._wsuDisplayName(atPath: "/Applications/Utilities/Terminal.app"), "Terminal")
            let values = try textEdit._wsuResourceValues(forKeys: [.isApplicationKey])
            XCTAssertEqual(values._wsuIsApplication, true)

            // Opening with it opens with the program, and its icon is the program's.
            NSWorkspace.shared.open([try document("Notes.md")], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
            XCTAssertEqual(platform.openings.map(\.application.identifier), ["com.apple.TextEdit"])
            XCTAssertEqual(source(NSWorkspace.shared.icon(forFile: textEdit.path)), .applicationIcon(identifier: "com.apple.TextEdit"))

            // An application no program plays names nothing.
            XCTAssertNil(Bundle(_wsuURL: URL(fileURLWithPath: "/Applications/Nothing Here.app")))
            XCTAssertEqual(_wsuWin32Path("/Applications/Nothing Here.app"), "/Applications/Nothing Here.app")

            // On Windows no program has Apple's identifier: the program that
            // opens the application's documents plays its part, the default
            // first, and is known by its own name.
            let notepad = PlatformApplication(identifier: "Microsoft.WindowsNotepad-8wekyb3d8bbwe-App", name: "Notepad",
                                              appUserModelID: "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App", extensions: ["txt"])
            let editor = PlatformApplication(identifier: "Code.exe", name: "Visual Studio Code",
                                             executablePath: root.appendingPathComponent("Code.exe").path, extensions: ["txt", "md"])
            let browser = PlatformApplication(identifier: "msedge.exe", name: "Microsoft Edge",
                                              executablePath: root.appendingPathComponent("msedge.exe").path)
            platform.applications = [HeadlessApplication(editor), HeadlessApplication(notepad, defaults: [".txt"]),
                                     HeadlessApplication(browser, schemes: ["https", "http"], defaults: ["https"])]
            XCTAssertEqual(Bundle(_wsuURL: textEdit)?.bundleIdentifier, notepad.identifier)
            XCTAssertEqual(FileManager.default._wsuDisplayName(atPath: textEdit.path), "Notepad")
            XCTAssertEqual(roles(of: textEdit, opening: .plainText, extension: "txt"), ["Editor"])
            XCTAssertEqual(roles(of: textEdit, opening: markdown, extension: "md"), [], "it lists what Windows says it opens")
            XCTAssertEqual(Bundle(_wsuPath: "/Applications/Safari.app")?.bundleIdentifier, "msedge.exe")
            XCTAssertNil(Bundle(_wsuURL: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")),
                         "no program plays Terminal's part")
            XCTAssertNil(Bundle(_wsuURL: URL(fileURLWithPath: "/System/Applications/Preview.app")),
                         "nor Preview's, when nothing opens its documents")
            platform.applications = [HeadlessApplication(editor)]
            XCTAssertEqual(Bundle(_wsuURL: textEdit)?.bundleIdentifier, "Code.exe", "with no default, the first that opens them")
        }
    }

    func testAnOpenConfigurationIsCopiedWhole() {
        let configuration = NSWorkspace.OpenConfiguration()
        XCTAssertTrue(configuration.promptsUserIfNeeded)
        XCTAssertTrue(configuration.addsToRecentItems)
        XCTAssertTrue(configuration.activates)
        XCTAssertTrue(configuration.allowsRunningApplicationSubstitution)
        XCTAssertFalse(configuration.hides || configuration.hidesOthers || configuration.isForPrinting
            || configuration.createsNewApplicationInstance || configuration.requiresUniversalLinks)
        XCTAssertTrue(configuration.arguments.isEmpty && configuration.environment.isEmpty)
        configuration.arguments = ["a"]
        configuration.environment = ["K": "V"]
        configuration.activates = false
        configuration.hides = true
        let copy = configuration.copy() as? NSWorkspace.OpenConfiguration
        XCTAssertEqual(copy?.arguments, ["a"])
        XCTAssertEqual(copy?.environment, ["K": "V"])
        XCTAssertEqual(copy?.activates, false)
        XCTAssertEqual(copy?.hides, true)
        XCTAssertEqual(copy?.promptsUserIfNeeded, true)
    }

    func testNamesBecomeFileNames() {
        onMainActor {
            XCTAssertEqual(_ApplicationBundle.fileName("Microsoft.WindowsNotepad-8wekyb3d8bbwe-App"), "Microsoft.WindowsNotepad-8wekyb3d8bbwe-App")
            XCTAssertEqual(_ApplicationBundle.fileName(#"A/B\C:D*E?"F<G>H|I"#), "A_B_C_D_E__F_G_H_I")
            XCTAssertEqual(_ApplicationBundle.fileName("Trailing. . "), "Trailing")
            XCTAssertEqual(_ApplicationBundle.fileName("..."), "Application")
        }
    }
}
