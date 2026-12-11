import Foundation
import WinSDK
import WSUPlatform

// The programs Windows opens documents with: Docs/applications.md.
//
// Windows knows a program that opens documents in one of two ways. A classic
// program is an executable file, registered for filename extensions in the
// registry. A packaged app (Notepad and Photos on current Windows) is known
// by its application user model identifier, a package family and an
// application in it ("Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"); its files
// are the system's, and it is started through the shell by that identifier.
//
// What "Open with" lists for an extension is the shell's enumeration of
// handlers (`SHAssocEnumHandlers`, the recommended ones), and the user's
// default is what the association query gives (`AssocQueryStringW`).
//
// A program's identifier, which becomes its bundle identifier:
// - a packaged app's is its application user model identifier, with each
//   character a bundle identifier cannot hold written as a hyphen
//   ("Microsoft.WindowsNotepad-8wekyb3d8bbwe-App"): it stays the same across
//   the app's versions;
// - a classic program's is the name of its executable file ("Code.exe"),
//   which is what Windows itself registers such a program under
//   (`HKCR\Applications\Code.exe`), wherever it is installed.
//
// Everything here is the shell's own API, called from Swift, on the calling
// thread. Nothing goes through the bridge.

enum WindowsApplications {
    // MARK: Which programs

    /// The programs "Open with" lists for an extension (with its dot) or a
    /// URL scheme, and the user's default, which comes first.
    static func choice(opening kind: String) -> PlatformApplicationChoice {
        withCOM {
            var applications: [PlatformApplication] = []
            forEachHandler(of: kind, recommendedOnly: true) { handler in
                if let application = application(of: handler, kind: kind),
                   !applications.contains(where: { same($0.identifier, application.identifier) }) {
                    applications.append(application)
                }
                return true
            }
            guard var preferred = defaultApplication(opening: kind) else {
                return PlatformApplicationChoice(applications: applications)
            }
            // The handler's own entry names the program as the list does.
            if let listed = applications.first(where: { same($0.identifier, preferred.identifier) }) { preferred = listed }
            applications = [preferred] + applications.filter { !same($0.identifier, preferred.identifier) }
            return PlatformApplicationChoice(applications: applications, defaultApplication: preferred)
        }
    }

    /// The program in an executable file, named as its version information
    /// describes it.
    static func application(atPath path: String) -> PlatformApplication? {
        let path = windowsPath(path)
        guard (path as NSString).pathExtension.lowercased() == "exe", isFile(path) else { return nil }
        let file = (path as NSString).lastPathComponent
        let name = fileDescription(path) ?? (file as NSString).deletingPathExtension
        return PlatformApplication(identifier: identifier(file), name: name, executablePath: path,
                                   extensions: supportedTypes(ofProgram: file))
    }

    /// A classic program by its executable's name, where Windows registers
    /// programs by one (its application paths) or finds one as a command; a
    /// packaged app by its identifier, among the applications the shell lists.
    static func application(withIdentifier identifier: String) -> PlatformApplication? {
        if identifier.lowercased().hasSuffix(".exe") {
            let registered = [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE].lazy.compactMap {
                registryString($0, #"Software\Microsoft\Windows\CurrentVersion\App Paths\"# + identifier, nil)
            }.first
            if let registered, let application = application(atPath: registered.trimmingCharacters(in: ["\""])) {
                return application
            }
            var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH) * 4)
            let length = SearchPathW(nil, wide(identifier), nil, DWORD(buffer.count), &buffer, nil)
            guard length > 0, Int(length) < buffer.count else { return nil }
            return application(atPath: String(decodingCString: buffer, as: UTF16.self))
        }
        return withCOM {
            var found: PlatformApplication?
            forEachInstalledApplication { model, name in
                guard model.contains("!"), same(self.identifier(model), identifier) else { return true }
                found = PlatformApplication(identifier: self.identifier(model), name: name, appUserModelID: model,
                                            extensions: fileAssociations(ofPackagedApp: model))
                return false
            }
            return found
        }
    }

    /// Whether Windows counts files of an extension as dangerous to open:
    /// programs, scripts and the like (`AssocIsDangerous`).
    static func isProgramExtension(_ fileExtension: String) -> Bool {
        AssocIsDangerous(wide(fileExtension))
    }

    /// The user's own folder for the bundles: `%LOCALAPPDATA%\WinSwiftUI\Applications`.
    static var bundlesFolder: URL {
        let environment = ProcessInfo.processInfo.environment
        let local = environment.first { $0.key.uppercased() == "LOCALAPPDATA" && !$0.value.isEmpty }?.value
        let base = local.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("WinSwiftUI", isDirectory: true).appendingPathComponent("Applications", isDirectory: true)
    }

    // MARK: Opening

    /// A request to open files, ready to be made: the shell's handler for
    /// the program and the files as the shell passes them.
    final class PreparedOpen {
        fileprivate let handler: UnsafeMutablePointer<IAssocHandler>
        fileprivate let files: UnsafeMutablePointer<IDataObject>

        fileprivate init(handler: UnsafeMutablePointer<IAssocHandler>, files: UnsafeMutablePointer<IDataObject>) {
            self.handler = handler
            self.files = files
        }

        deinit {
            _ = handler.pointee.lpVtbl.pointee.Release(handler)
            _ = files.pointee.lpVtbl.pointee.Release(files)
        }

        /// Opens the files with the program, as choosing it under "Open with" does.
        fileprivate func invoke() -> Bool {
            handler.pointee.lpVtbl.pointee.Invoke(handler, files) >= 0
        }
    }

    /// Opens files with a program: through the shell's handler for it, as
    /// "Open with" does, when the shell lists the program for the first
    /// file's extension and there are no arguments; otherwise by starting the
    /// program itself with the arguments and the files.
    static func open(_ paths: [String], with application: PlatformApplication, arguments: [String]) -> PlatformLaunch? {
        let paths = paths.map(windowsPath)
        return withCOM {
            if arguments.isEmpty, let prepared = prepare(paths, with: application) {
                return prepared.invoke() ? PlatformLaunch() : nil
            }
            if let executable = application.executablePath {
                return start(windowsPath(executable), arguments: arguments + paths)
            }
            if let model = application.appUserModelID {
                return activate(model, files: paths)
            }
            return nil
        }
    }

    /// Everything `open` does before it asks the handler: finds the shell's
    /// handler for the program among those of the first file's extension,
    /// and binds the files. Nil when the shell has no handler for it there,
    /// or a path is not an item of the file system. Starts nothing.
    static func prepare(_ paths: [String], with application: PlatformApplication) -> PreparedOpen? {
        // An address is the program's own to open, not an item of the shell's.
        guard let first = paths.first, paths.allSatisfy(isFileSystemPath) else { return nil }
        let ext = (first as NSString).pathExtension
        guard !ext.isEmpty else { return nil }
        var found: UnsafeMutablePointer<IAssocHandler>?
        forEachHandler(of: "." + ext, recommendedOnly: false) { handler in
            guard let candidate = self.application(of: handler, kind: nil), same(candidate.identifier, application.identifier) else {
                return true
            }
            _ = handler.pointee.lpVtbl.pointee.AddRef(handler)
            found = handler
            return false
        }
        guard let found else { return nil }
        guard let files = dataObject(for: paths) else {
            _ = found.pointee.lpVtbl.pointee.Release(found)
            return nil
        }
        return PreparedOpen(handler: found, files: files)
    }

    /// Starts a program by its path, with arguments.
    private static func start(_ executable: String, arguments: [String]) -> PlatformLaunch? {
        let file = wide(executable), verb = wide("open"), parameters = wide(arguments.map(quoted).joined(separator: " "))
        return file.withUnsafeBufferPointer { file in
            verb.withUnsafeBufferPointer { verb in
                parameters.withUnsafeBufferPointer { parameters in
                    var info = SHELLEXECUTEINFOW()
                    info.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                    info.fMask = ULONG(SEE_MASK_NOCLOSEPROCESS)
                    info.lpVerb = verb.baseAddress
                    info.lpFile = file.baseAddress
                    info.lpParameters = arguments.isEmpty ? nil : parameters.baseAddress
                    info.nShow = SW_SHOWNORMAL
                    guard ShellExecuteExW(&info) else { return nil }
                    guard let process = info.hProcess else { return PlatformLaunch() }
                    defer { CloseHandle(process) }
                    let identifier = GetProcessId(process)
                    return PlatformLaunch(processIdentifier: identifier == 0 ? nil : Int32(truncatingIfNeeded: identifier))
                }
            }
        }
    }

    /// Starts a packaged app, with files when there are any.
    private static func activate(_ model: String, files: [String]) -> PlatformLaunch? {
        var classID = GUID(Data1: 0x45BA_127D, Data2: 0x10A8, Data3: 0x46EA, Data4: (0x8A, 0xB7, 0x56, 0xEA, 0x90, 0x78, 0x94, 0x3C))
        var interfaceID = GUID(Data1: 0x2E94_1141, Data2: 0x7F97, Data3: 0x4756, Data4: (0xBA, 0x1D, 0x9D, 0xEC, 0xDE, 0x89, 0x4A, 0x3D))
        var raw: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_LOCAL_SERVER.rawValue), &interfaceID, &raw) >= 0, let raw else { return nil }
        let manager = raw.assumingMemoryBound(to: IApplicationActivationManager.self)
        defer { _ = manager.pointee.lpVtbl.pointee.Release(manager) }
        var process: DWORD = 0
        if files.isEmpty {
            guard manager.pointee.lpVtbl.pointee.ActivateApplication(manager, wide(model), nil, AO_NONE, &process) >= 0 else { return nil }
        } else {
            guard let items = itemArray(for: files) else { return nil }
            defer { _ = items.pointee.lpVtbl.pointee.Release(items) }
            guard manager.pointee.lpVtbl.pointee.ActivateForFile(manager, wide(model), items, wide("open"), &process) >= 0 else {
                return nil
            }
        }
        return PlatformLaunch(processIdentifier: process == 0 ? nil : Int32(truncatingIfNeeded: process))
    }

    /// One argument of a command line, quoted as the C runtime reads it.
    static func quoted(_ argument: String) -> String {
        guard argument.isEmpty || argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) else { return argument }
        var result = "\"", backslashes = 0
        for character in argument {
            if character == "\\" {
                backslashes += 1
            } else if character == "\"" {
                result += String(repeating: "\\", count: backslashes * 2 + 1) + "\""
                backslashes = 0
            } else {
                result += String(repeating: "\\", count: backslashes) + String(character)
                backslashes = 0
            }
        }
        return result + String(repeating: "\\", count: backslashes * 2) + "\""
    }

    // MARK: Icons

    /// Pixels of an icon: BGRA, premultiplied, rows from the top.
    struct IconPixels {
        var data: Data
        var width: Int
        var height: Int
    }

    /// A program's icon, `side` pixels square: the shell's picture of the
    /// executable, or of a packaged app's entry among the applications.
    static func icon(of application: PlatformApplication, side: Int) -> IconPixels? {
        let name: String
        if let executable = application.executablePath {
            name = windowsPath(executable)
        } else if let model = application.appUserModelID {
            name = #"shell:AppsFolder\"# + model
        } else {
            return nil
        }
        return withCOM {
            guard let item = shellItem(name) else { return nil }
            defer { _ = item.pointee.lpVtbl.pointee.Release(item) }
            var factoryID = GUID(Data1: 0xBCC1_8B79, Data2: 0xBA16, Data3: 0x442F, Data4: (0x80, 0xC4, 0x8A, 0x59, 0xC3, 0x0C, 0x46, 0x3B))
            var raw: UnsafeMutableRawPointer?
            guard item.pointee.lpVtbl.pointee.QueryInterface(item, &factoryID, &raw) >= 0, let raw else { return nil }
            let factory = raw.assumingMemoryBound(to: IShellItemImageFactory.self)
            defer { _ = factory.pointee.lpVtbl.pointee.Release(factory) }
            var bitmap: HBITMAP?
            let size = SIZE(cx: LONG(side), cy: LONG(side))
            guard factory.pointee.lpVtbl.pointee.GetImage(factory, size, SIIGBF(SIIGBF_ICONONLY.rawValue), &bitmap) >= 0,
                  let bitmap else { return nil }
            defer { DeleteObject(bitmap) }
            return pixels(of: bitmap, mask: nil)
        }
    }

    /// The icon Windows shows for files of an extension (with its dot; empty
    /// for a file of no known kind) or for a folder, at the system's size
    /// for a large icon. Nothing of the name needs to exist.
    static func icon(forExtension fileExtension: String, isDirectory: Bool) -> IconPixels? {
        var info = SHFILEINFOW()
        let attributes = DWORD(isDirectory ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL)
        // A name is asked for by its extension alone; one with no extension
        // gets the icon of a file nothing is registered for.
        let name = isDirectory ? "folder" : fileExtension.isEmpty ? "file" : fileExtension
        let flags = UINT(SHGFI_ICON | SHGFI_LARGEICON | SHGFI_USEFILEATTRIBUTES)
        guard SHGetFileInfoW(wide(name), attributes, &info, UINT(MemoryLayout<SHFILEINFOW>.size), flags) != 0,
              let icon = info.hIcon else { return nil }
        defer { DestroyIcon(icon) }
        var parts = ICONINFO()
        guard GetIconInfo(icon, &parts) else { return nil }
        defer {
            if let color = parts.hbmColor { DeleteObject(color) }
            if let mask = parts.hbmMask { DeleteObject(mask) }
        }
        guard let color = parts.hbmColor else { return nil }
        return pixels(of: color, mask: parts.hbmMask)
    }

    /// A bitmap's pixels as premultiplied BGRA. The shell's bitmaps have an
    /// alpha channel, premultiplied or not, or none at all; an icon without
    /// one is cut out by its mask.
    private static func pixels(of bitmap: HBITMAP, mask: HBITMAP?) -> IconPixels? {
        var description = BITMAP()
        guard GetObjectW(bitmap, Int32(MemoryLayout<BITMAP>.size), &description) != 0 else { return nil }
        let width = Int(description.bmWidth), height = abs(Int(description.bmHeight))
        guard width > 0, height > 0, let context = GetDC(nil) else { return nil }
        defer { ReleaseDC(nil, context) }

        func rows(of bitmap: HBITMAP) -> [UInt8]? {
            var request = BITMAPINFO()
            request.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
            request.bmiHeader.biWidth = LONG(width)
            request.bmiHeader.biHeight = -LONG(height)
            request.bmiHeader.biPlanes = 1
            request.bmiHeader.biBitCount = 32
            request.bmiHeader.biCompression = DWORD(BI_RGB)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let read = GetDIBits(context, bitmap, 0, UINT(height), &bytes, &request, UINT(DIB_RGB_COLORS))
            return Int(read) == height ? bytes : nil
        }
        guard var bytes = rows(of: bitmap) else { return nil }

        var anyAlpha = false, straight = false
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = bytes[index + 3]
            anyAlpha = anyAlpha || alpha != 0
            straight = straight || bytes[index] > alpha || bytes[index + 1] > alpha || bytes[index + 2] > alpha
        }
        // A set bit of the mask is a pixel the icon leaves alone.
        let transparent = anyAlpha ? nil : mask.flatMap(rows(of:))
        for index in stride(from: 0, to: bytes.count, by: 4) {
            if !anyAlpha {
                let hidden = transparent.map { $0[index] != 0 } ?? false
                bytes[index + 3] = hidden ? 0 : 255
                if hidden { (bytes[index], bytes[index + 1], bytes[index + 2]) = (0, 0, 0) }
            } else if straight {
                let alpha = UInt32(bytes[index + 3])
                for channel in 0..<3 { bytes[index + channel] = UInt8(UInt32(bytes[index + channel]) * alpha / 255) }
            }
        }
        return IconPixels(data: Data(bytes), width: width, height: height)
    }

    // MARK: The shell

    /// Runs `body` with COM ready on this thread, leaving the thread's own
    /// choice of apartment as it was: a thread that has made none is in a
    /// single-threaded apartment for the call alone.
    static func withCOM<T>(_ body: () -> T) -> T {
        let entered = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue | COINIT_DISABLE_OLE1DDE.rawValue))
        defer { if entered >= 0 { CoUninitialize() } }
        return body()
    }

    /// Calls `body` with each handler the shell has for an extension (with
    /// its dot) or a URL scheme, until it returns false. A handler is
    /// released after its call unless `body` took a reference.
    private static func forEachHandler(of kind: String, recommendedOnly: Bool,
                                       _ body: (UnsafeMutablePointer<IAssocHandler>) -> Bool) {
        var enumerator: UnsafeMutablePointer<IEnumAssocHandlers>?
        if kind.hasPrefix(".") {
            guard SHAssocEnumHandlers(wide(kind), recommendedOnly ? ASSOC_FILTER_RECOMMENDED : ASSOC_FILTER_NONE, &enumerator) >= 0 else {
                return
            }
        } else {
            var interfaceID = GUID(Data1: 0x973810AE, Data2: 0x9599, Data3: 0x4B88, Data4: (0x9E, 0x4D, 0x6E, 0xE9, 0x8C, 0x95, 0x52, 0xDA))
            var raw: UnsafeMutableRawPointer?
            guard SHAssocEnumHandlersForProtocolByApplication(wide(kind), &interfaceID, &raw) >= 0, let raw else { return }
            enumerator = raw.assumingMemoryBound(to: IEnumAssocHandlers.self)
        }
        guard let enumerator else { return }
        defer { _ = enumerator.pointee.lpVtbl.pointee.Release(enumerator) }
        while true {
            var handler: UnsafeMutablePointer<IAssocHandler>?
            var fetched: ULONG = 0
            guard enumerator.pointee.lpVtbl.pointee.Next(enumerator, 1, &handler, &fetched) == 0, fetched == 1, let handler else { return }
            let more = body(handler)
            _ = handler.pointee.lpVtbl.pointee.Release(handler)
            if !more { return }
        }
    }

    /// The program a handler stands for; nil for one the shell cannot name,
    /// as it lists a program that has been removed. `kind`, an extension
    /// with its dot, is one the program is known to open.
    private static func application(of handler: UnsafeMutablePointer<IAssocHandler>, kind: String?) -> PlatformApplication? {
        var text: UnsafeMutablePointer<WCHAR>?
        guard handler.pointee.lpVtbl.pointee.GetUIName(handler, &text) >= 0, let shown = taken(text), !shown.isEmpty else { return nil }
        var extensions = kind.flatMap { $0.hasPrefix(".") ? [String($0.dropFirst()).lowercased()] : nil } ?? []

        // A packaged app is known by its application user model identifier,
        // which names a package family and an application in it.
        var model: String?
        var modelID = GUID(Data1: 0x36DB_0196, Data2: 0x9665, Data3: 0x46D1, Data4: (0x9B, 0xA7, 0xD3, 0x70, 0x9E, 0xEC, 0xF9, 0xED))
        var raw: UnsafeMutableRawPointer?
        if handler.pointee.lpVtbl.pointee.QueryInterface(handler, &modelID, &raw) >= 0, let raw {
            let object = raw.assumingMemoryBound(to: IObjectWithAppUserModelID.self)
            var value: UnsafeMutablePointer<WCHAR>?
            if object.pointee.lpVtbl.pointee.GetAppID(object, &value) >= 0 { model = taken(value) }
            _ = object.pointee.lpVtbl.pointee.Release(object)
        }
        if let model, model.contains("!") {
            for known in fileAssociations(ofPackagedApp: model) where !extensions.contains(known) { extensions.append(known) }
            return PlatformApplication(identifier: identifier(model), name: shown, appUserModelID: model, extensions: extensions)
        }

        // A classic program is named by the path of its executable.
        text = nil
        guard handler.pointee.lpVtbl.pointee.GetName(handler, &text) >= 0, let path = taken(text), isFile(path) else { return nil }
        let file = (path as NSString).lastPathComponent
        for known in supportedTypes(ofProgram: file) where !extensions.contains(known) { extensions.append(known) }
        return PlatformApplication(identifier: identifier(file), name: shown, executablePath: path,
                                   appUserModelID: model?.isEmpty == false ? model : nil, extensions: extensions)
    }

    /// What opens a kind when the user does not choose, from the
    /// association the system would use. Nil when that is no program: a
    /// file that is run itself, or the prompt to pick one.
    private static func defaultApplication(opening kind: String) -> PlatformApplication? {
        let extensions = kind.hasPrefix(".") ? [String(kind.dropFirst()).lowercased()] : []
        let shown = association(ASSOCSTR_FRIENDLYAPPNAME, of: kind)
        if let model = association(ASSOCSTR_APPID, of: kind), model.contains("!") {
            guard let shown, !shown.isEmpty else { return nil }
            return PlatformApplication(identifier: identifier(model), name: shown, appUserModelID: model, extensions: extensions)
        }
        guard let path = association(ASSOCSTR_EXECUTABLE, of: kind), isFile(path) else { return nil }
        let file = (path as NSString).lastPathComponent
        // What Windows runs for a kind nothing is registered for.
        guard file.lowercased() != "openwith.exe" else { return nil }
        return PlatformApplication(identifier: identifier(file),
                                   name: shown?.isEmpty == false ? shown! : fileDescription(path) ?? (file as NSString).deletingPathExtension,
                                   executablePath: path, extensions: extensions)
    }

    private static func association(_ what: ASSOCSTR, of kind: String) -> String? {
        let kind = wide(kind)
        // An extension nothing is registered for has no association.
        let flags = ASSOCF(ASSOCF_INIT_IGNOREUNKNOWN)
        var size: DWORD = 0
        _ = AssocQueryStringW(flags, what, kind, nil, nil, &size)
        guard size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size) + 1)
        guard AssocQueryStringW(flags, what, kind, nil, &buffer, &size) == 0 else { return nil }
        return String(decodingCString: buffer, as: UTF16.self)
    }

    /// Calls `body` with the application user model identifier and the name
    /// of each application the shell lists (its Applications folder), until
    /// it returns false.
    private static func forEachInstalledApplication(_ body: (_ model: String, _ name: String) -> Bool) {
        guard let folder = shellItem("shell:AppsFolder") else { return }
        defer { _ = folder.pointee.lpVtbl.pointee.Release(folder) }
        var handlerID = GUID(Data1: 0x94F6_0519, Data2: 0x2850, Data3: 0x4924, Data4: (0xAA, 0x5A, 0xD1, 0x5E, 0x84, 0x86, 0x80, 0x39))
        var interfaceID = GUID(Data1: 0x7062_9033, Data2: 0xE363, Data3: 0x4A28, Data4: (0xA5, 0x67, 0x0D, 0xB7, 0x80, 0x06, 0xE6, 0xD7))
        var raw: UnsafeMutableRawPointer?
        guard folder.pointee.lpVtbl.pointee.BindToHandler(folder, nil, &handlerID, &interfaceID, &raw) >= 0, let raw else { return }
        let items = raw.assumingMemoryBound(to: IEnumShellItems.self)
        defer { _ = items.pointee.lpVtbl.pointee.Release(items) }
        while true {
            var item: UnsafeMutablePointer<IShellItem>?
            var fetched: ULONG = 0
            guard items.pointee.lpVtbl.pointee.Next(items, 1, &item, &fetched) == 0, fetched == 1, let item else { return }
            defer { _ = item.pointee.lpVtbl.pointee.Release(item) }
            var text: UnsafeMutablePointer<WCHAR>?
            guard item.pointee.lpVtbl.pointee.GetDisplayName(item, SIGDN_PARENTRELATIVEPARSING, &text) >= 0,
                  let model = taken(text) else { continue }
            text = nil
            guard item.pointee.lpVtbl.pointee.GetDisplayName(item, SIGDN_NORMALDISPLAY, &text) >= 0,
                  let name = taken(text) else { continue }
            if !body(model, name) { return }
        }
    }

    private static func shellItem(_ parsingName: String) -> UnsafeMutablePointer<IShellItem>? {
        var interfaceID = GUID(Data1: 0x4382_6D1E, Data2: 0xE718, Data3: 0x42EE, Data4: (0xBC, 0x55, 0xA1, 0xE2, 0x61, 0xC3, 0x7B, 0xFE))
        var raw: UnsafeMutableRawPointer?
        guard SHCreateItemFromParsingName(wide(parsingName), nil, &interfaceID, &raw) >= 0, let raw else { return nil }
        return raw.assumingMemoryBound(to: IShellItem.self)
    }

    /// The items of the file system at some paths, as the shell holds several.
    private static func itemArray(for paths: [String]) -> UnsafeMutablePointer<IShellItemArray>? {
        var lists: [UnsafeMutablePointer<ITEMIDLIST>?] = []
        defer { for list in lists { ILFree(list) } }
        for path in paths {
            var list: UnsafeMutablePointer<ITEMIDLIST>?
            guard SHParseDisplayName(wide(path), nil, &list, 0, nil) >= 0, list != nil else { return nil }
            lists.append(list)
        }
        var array: UnsafeMutablePointer<IShellItemArray>?
        var constant = lists.map { UnsafePointer<ITEMIDLIST>($0) }
        guard SHCreateShellItemArrayFromIDLists(UINT(constant.count), &constant, &array) >= 0 else { return nil }
        return array
    }

    /// The files as the shell passes them to a handler.
    private static func dataObject(for paths: [String]) -> UnsafeMutablePointer<IDataObject>? {
        guard let items = itemArray(for: paths) else { return nil }
        defer { _ = items.pointee.lpVtbl.pointee.Release(items) }
        var handlerID = GUID(Data1: 0xB8C0_BD9F, Data2: 0xED24, Data3: 0x455C, Data4: (0x83, 0xE6, 0xD5, 0x39, 0x0C, 0x4F, 0xE8, 0xC4))
        var interfaceID = GUID(Data1: 0x0000_010E, Data2: 0, Data3: 0, Data4: (0xC0, 0, 0, 0, 0, 0, 0, 0x46))
        var raw: UnsafeMutableRawPointer?
        guard items.pointee.lpVtbl.pointee.BindToHandler(items, nil, &handlerID, &interfaceID, &raw) >= 0, let raw else { return nil }
        return raw.assumingMemoryBound(to: IDataObject.self)
    }

    // MARK: The registry

    /// The extensions a classic program registers itself for, by the name
    /// of its executable: `HKCR\Applications\<name>\SupportedTypes`.
    private static func supportedTypes(ofProgram file: String) -> [String] {
        valueNames(HKEY_CLASSES_ROOT, #"Applications\"# + file + #"\SupportedTypes"#).compactMap(extensionName)
    }

    /// The extensions a packaged app declares, from the registration of the
    /// user's installed package of its family.
    private static func fileAssociations(ofPackagedApp model: String) -> [String] {
        let parts = model.split(separator: "!", maxSplits: 1).map(String.init)
        guard parts.count == 2, let underscore = parts[0].lastIndex(of: "_") else { return [] }
        // A family is a name and a publisher; a package's full name has its
        // version, architecture and resources between the two.
        let name = parts[0][..<underscore].lowercased() + "_", publisher = "_" + parts[0][parts[0].index(after: underscore)...].lowercased()
        let packages = #"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages"#
        var extensions: [String] = []
        for package in subkeyNames(HKEY_CURRENT_USER, packages) {
            let lowered = package.lowercased()
            guard lowered.hasPrefix(name), lowered.hasSuffix(publisher) else { continue }
            let key = packages + "\\" + package + "\\" + parts[1] + #"\Capabilities\FileAssociations"#
            for known in valueNames(HKEY_CURRENT_USER, key).compactMap(extensionName) where !extensions.contains(known) {
                extensions.append(known)
            }
        }
        return extensions
    }

    /// ".TXT" as "txt"; nil for a name that is no extension.
    private static func extensionName(_ value: String) -> String? {
        guard value.hasPrefix("."), value.count > 1 else { return nil }
        return String(value.dropFirst()).lowercased()
    }

    private static func withKey<T>(_ root: HKEY, _ path: String, _ body: (HKEY) -> T) -> T? {
        var key: HKEY?
        // KEY_READ, which the header composes from other rights.
        let read = REGSAM(0x0002_0019)
        guard RegOpenKeyExW(root, wide(path), 0, read, &key) == ERROR_SUCCESS, let key else { return nil }
        defer { RegCloseKey(key) }
        return body(key)
    }

    private static func valueNames(_ root: HKEY, _ path: String) -> [String] {
        withKey(root, path) { key in
            var names: [String] = []
            var index: DWORD = 0
            while true {
                var buffer = [WCHAR](repeating: 0, count: 512)
                var length = DWORD(buffer.count)
                guard RegEnumValueW(key, index, &buffer, &length, nil, nil, nil, nil) == ERROR_SUCCESS else { break }
                names.append(String(decodingCString: buffer, as: UTF16.self))
                index += 1
            }
            return names
        } ?? []
    }

    private static func subkeyNames(_ root: HKEY, _ path: String) -> [String] {
        withKey(root, path) { key in
            var names: [String] = []
            var index: DWORD = 0
            while true {
                var buffer = [WCHAR](repeating: 0, count: 512)
                var length = DWORD(buffer.count)
                guard RegEnumKeyExW(key, index, &buffer, &length, nil, nil, nil, nil) == ERROR_SUCCESS else { break }
                names.append(String(decodingCString: buffer, as: UTF16.self))
                index += 1
            }
            return names
        } ?? []
    }

    /// A text value of the registry, its environment variables expanded.
    private static func registryString(_ root: HKEY, _ path: String, _ name: String?) -> String? {
        var size: DWORD = 0
        let key = wide(path), value = name.map(wide)
        // A text, or one with variables, which the call expands.
        let kinds = DWORD(RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ)
        guard RegGetValueW(root, key, value, kinds, nil, nil, &size) == ERROR_SUCCESS, size > 0 else { return nil }
        // Expanding may need more room than the first answer said.
        size += DWORD(MAX_PATH) * 2 * DWORD(MemoryLayout<WCHAR>.size)
        var buffer = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.size + 1)
        guard RegGetValueW(root, key, value, kinds, nil, &buffer, &size) == ERROR_SUCCESS else { return nil }
        let text = String(decodingCString: buffer, as: UTF16.self)
        return text.isEmpty ? nil : text
    }

    // MARK: Small things

    /// An identifier in the characters of a bundle identifier.
    static func identifier(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            let kept = scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "." || scalar == "-")
            return kept ? Character(scalar) : "-"
        })
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        one.lowercased() == other.lowercased()
    }

    /// The description in a program's version information, which is the
    /// name Windows shows for it.
    private static func fileDescription(_ path: String) -> String? {
        let file = wide(path)
        var ignored: DWORD = 0
        let size = GetFileVersionInfoSizeW(file, &ignored)
        guard size > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: Int(size))
        guard GetFileVersionInfoW(file, 0, size, &data) else { return nil }
        var value: UnsafeMutableRawPointer?
        var length: UINT = 0
        guard VerQueryValueW(&data, wide(#"\VarFileInfo\Translation"#), &value, &length), let translation = value, length >= 4 else {
            return nil
        }
        let language = translation.loadUnaligned(as: UInt16.self)
        let codePage = translation.loadUnaligned(fromByteOffset: 2, as: UInt16.self)
        func hex(_ number: UInt16) -> String {
            let digits = String(number, radix: 16)
            return String(repeating: "0", count: 4 - digits.count) + digits
        }
        let block = #"\StringFileInfo\"# + hex(language) + hex(codePage) + #"\FileDescription"#
        value = nil
        guard VerQueryValueW(&data, wide(block), &value, &length), let text = value, length > 0 else { return nil }
        let description = String(decodingCString: text.assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
            .trimmingCharacters(in: .whitespaces)
        return description.isEmpty ? nil : description
    }

    private static func isFile(_ path: String) -> Bool {
        let attributes = GetFileAttributesW(wide(path))
        return attributes != INVALID_FILE_ATTRIBUTES && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0
    }

    /// Whether a text is a path on a drive or a share, in either spelling.
    private static func isFileSystemPath(_ path: String) -> Bool {
        let scalars = Array(path.unicodeScalars)
        let drive = scalars.count >= 3 && scalars[1] == ":" && (scalars[2] == "/" || scalars[2] == "\\")
        return drive || path.hasPrefix("//") || path.hasPrefix(#"\\"#)
    }

    /// A path with Windows' separators; an address is left as it is.
    static func windowsPath(_ path: String) -> String {
        isFileSystemPath(path) ? path.replacingOccurrences(of: "/", with: "\\") : path
    }

    private static func wide(_ text: String) -> [WCHAR] {
        Array(text.utf16) + [0]
    }

    /// A text the shell allocated, which is freed.
    private static func taken(_ text: UnsafeMutablePointer<WCHAR>?) -> String? {
        guard let text else { return nil }
        defer { CoTaskMemFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }
}

extension BridgePlatform {
    public func applications(opening kind: String) -> PlatformApplicationChoice {
        WindowsApplications.choice(opening: kind)
    }

    public func application(atPath path: String) -> PlatformApplication? {
        WindowsApplications.application(atPath: path)
    }

    public func application(withIdentifier identifier: String) -> PlatformApplication? {
        WindowsApplications.application(withIdentifier: identifier)
    }

    public func isProgramExtension(_ fileExtension: String) -> Bool {
        WindowsApplications.isProgramExtension(fileExtension)
    }

    public func open(_ paths: [String], with application: PlatformApplication, arguments: [String]) -> PlatformLaunch? {
        WindowsApplications.open(paths, with: application, arguments: arguments)
    }

    public func makeApplicationIcon(_ application: PlatformApplication, pointSize: Double) -> (any PlatformImage)? {
        let scale = Double(GetDpiForSystem()) / 96
        guard pointSize > 0, let icon = WindowsApplications.icon(of: application, side: max(1, Int((pointSize * scale).rounded()))) else {
            return nil
        }
        return makeImage(pixels: icon.data, width: icon.width, height: icon.height, bytesPerRow: icon.width * 4,
                         format: .bgra8Premultiplied, scale: Double(icon.width) / pointSize)
    }

    public func makeFileIcon(forExtension fileExtension: String, isDirectory: Bool, pointSize: Double) -> (any PlatformImage)? {
        guard pointSize > 0, let icon = WindowsApplications.icon(forExtension: fileExtension, isDirectory: isDirectory) else { return nil }
        return makeImage(pixels: icon.data, width: icon.width, height: icon.height, bytesPerRow: icon.width * 4,
                         format: .bgra8Premultiplied, scale: Double(icon.width) / pointSize)
    }

    public var applicationBundlesFolder: URL { WindowsApplications.bundlesFolder }
}
