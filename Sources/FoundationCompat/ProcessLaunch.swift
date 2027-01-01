import WinSDK

// The launch pipeline: Docs/process-and-sandbox.md, "The launch pipeline".
//
// What a Mac app asks `Process` to run is turned, step by step, into what
// Windows can run: virtual executables, executable resolution (with scripts
// that begin `#!`), FIFO arguments, the environment. Each step is a function
// of its inputs here, so that each can be tested alone; `Process.run()`
// strings them together and launches.

/// Why a launch failed before or while the process was created.
internal struct LaunchFailure: Error, CustomStringConvertible {
    /// The POSIX error a Mac would report.
    var code: Int32
    var message: String
    var path: String?
    var description: String { message }

    /// The error `Process.run()` throws: Cocoa's "no such file" for a missing
    /// executable, as on a Mac, and a POSIX error with the message otherwise.
    var asNSError: NSError {
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: message]
        if let path { userInfo[NSFilePathErrorKey] = path }
        if code == WSUDarwin.ENOENT {
            return NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileNoSuchFile.rawValue, userInfo: userInfo)
        }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: userInfo)
    }
}

// MARK: Text, scalar by scalar

// Swift compares text by character. A delimiter followed by a combining
// scalar (a quote and then U+0301) is one character, equal to no delimiter;
// U+037E is equal to `;`; and two spellings of one text (é as one scalar or
// as two) are equal. Windows, a C program's parser and a file system do none
// of this: they read code units. So whatever the launcher scans for a
// delimiter, or compares as a path, it scans and compares through these, by
// Unicode scalar. (Measured: `"a;\u{301}b".split(separator: ";")` is one
// piece, `"/\u{301}x".hasPrefix("/")` is false, and
// `replacingOccurrences(of: "/", with: "\\")` leaves a slash before U+0301.)
extension StringProtocol {
    /// Whether the scalar occurs in the text.
    func holds(_ scalar: Unicode.Scalar) -> Bool {
        unicodeScalars.contains(scalar)
    }

    /// The parts of the text between the scalars `isSeparator` picks.
    func parts(omittingEmpty: Bool = true, separatedWhere isSeparator: (Unicode.Scalar) -> Bool) -> [String] {
        unicodeScalars.split(omittingEmptySubsequences: omittingEmpty, whereSeparator: isSeparator).map { String(scalars: $0) }
    }

    /// The parts of the text between occurrences of a scalar.
    func parts(separatedBy separator: Unicode.Scalar, omittingEmpty: Bool = true) -> [String] {
        parts(omittingEmpty: omittingEmpty) { $0 == separator }
    }

    /// What comes before and after the first of the scalars `isSeparator`
    /// picks, or nil if there is none.
    func cut(where isSeparator: (Unicode.Scalar) -> Bool) -> (before: String, after: String)? {
        let scalars = unicodeScalars
        guard let index = scalars.firstIndex(where: isSeparator) else { return nil }
        return (String(scalars: scalars[..<index]), String(scalars: scalars[scalars.index(after: index)...]))
    }

    /// What comes before and after the first occurrence of a scalar.
    func cut(at separator: Unicode.Scalar) -> (before: String, after: String)? {
        cut { $0 == separator }
    }

    /// Whether the text's scalars begin with another's.
    func begins(with prefix: String) -> Bool {
        unicodeScalars.starts(with: prefix.unicodeScalars)
    }

    /// Whether the text's scalars end with another's.
    func ends(with suffix: String) -> Bool {
        unicodeScalars.reversed().starts(with: suffix.unicodeScalars.reversed())
    }

    /// Whether two texts are the same scalars: what a file system compares,
    /// which takes two spellings of one text for two names.
    func isSame(as other: String) -> Bool {
        unicodeScalars.elementsEqual(other.unicodeScalars)
    }

    /// Whether two paths are the same but for the case of their letters.
    func isSamePath(as other: String) -> Bool {
        lowercased().isSame(as: other.lowercased())
    }

    /// The text with every forward slash a backslash: a Windows path.
    var backslashed: String {
        String(scalars: unicodeScalars.lazy.map { $0 == "/" ? "\\" : $0 })
    }

    /// A path without the extended-length prefix, as a message shows it and
    /// another program takes it: `\\?\C:\x` is `C:\x`, and
    /// `\\?\UNC\server\share\x` is `\\server\share\x`.
    var withoutExtendedPrefix: String {
        if begins(with: "\\\\?\\UNC\\") { return "\\\\" + String(scalars: unicodeScalars.dropFirst(8)) }
        if begins(with: "\\\\?\\") { return String(scalars: unicodeScalars.dropFirst(4)) }
        return String(scalars: unicodeScalars)
    }

    /// The text without the scalars `isDropped` picks.
    func dropping(_ isDropped: (Unicode.Scalar) -> Bool) -> String {
        String(scalars: unicodeScalars.filter { !isDropped($0) })
    }
}

extension String {
    /// A text of the scalars given.
    init<Scalars: Sequence>(scalars: Scalars) where Scalars.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }

    /// The path without the backslashes at its end, down to a drive's root (`C:\`).
    var withoutTrailingBackslashes: String {
        var scalars = Array(unicodeScalars)
        while scalars.count > 3, scalars.last == "\\" { scalars.removeLast() }
        return String(scalars: scalars)
    }
}

internal enum ProcessLaunch {
    // MARK: Step 1, virtual executables

    /// What stands in for a Mac system path.
    enum VirtualExecutable: Equatable {
        /// A Windows program.
        case program(String)
        /// `/usr/bin/sandbox-exec`: not a program, but the switch into
        /// sandbox mode. The real command is among its arguments.
        case sandbox
    }

    /// The variable that adds entries to the table for one process tree:
    /// `/bin/sh=C:\path\to\sh.exe;/usr/bin/env=...`.
    static let configurationVariable = "WSU_VIRTUAL_EXECUTABLES"

    /// The table the general layer has for every app. It stays small: only
    /// what Windows has an equivalent of with the same command line.
    static func builtInVirtualExecutables(systemDirectory: String) -> [String: VirtualExecutable] {
        [
            "/usr/bin/tar": .program(systemDirectory + "\\tar.exe"),
            "/usr/bin/sandbox-exec": .sandbox,
        ]
    }

    /// The entries `WSU_VIRTUAL_EXECUTABLES` adds. A malformed entry is left out.
    static func configuredVirtualExecutables(_ value: String?) -> [String: String] {
        var table: [String: String] = [:]
        for entry in (value ?? "").parts(separatedBy: ";") {
            guard let pair = entry.cut(at: "=") else { continue }
            let name = pair.before.trimmingCharacters(in: .whitespaces)
            let target = pair.after.trimmingCharacters(in: .whitespaces)
            guard name.begins(with: "/"), !target.isEmpty else { continue }
            table[name] = target.backslashed
        }
        return table
    }

    /// Whether a path starts at a Mac's root: `/usr/bin/env`, but not
    /// `/c/Users/me/tool`, which names drive C, nor `/tmp/tool`, which is in
    /// the user's temporary folder (Docs/path-form.md, "A Mac's /tmp").
    static func isMacPath(_ path: String) -> Bool {
        path.begins(with: "/") && _wsuWindowsPath(path).isSame(as: path) && SandboxProfile.windowsLocation(path) == nil
    }

    // MARK: Step 2, executable resolution

    /// What the file system and the environment look like to the resolver.
    /// The members are closures so that the steps can be tested without files.
    struct Context {
        var systemDirectory: String
        /// The entries of `WSU_VIRTUAL_EXECUTABLES`, empty in a sandboxed launch.
        var configured: [String: String]
        /// The Windows directories of the `PATH` the child will have.
        var searchDirectories: [String]
        var isFile: (String) -> Bool = ProcessLaunch.isFile
        /// The first bytes of a file.
        var head: (String) -> [UInt8] = ProcessLaunch.head
        /// Whether a file has an execute permission bit, by the descriptor layer's rules.
        var hasExecuteBit: (String) -> Bool = ProcessLaunch.hasExecuteBit
    }

    /// The program to start and the arguments that go before the app's own.
    struct Resolution: Equatable {
        /// A Windows path with backslashes.
        var program: String
        /// For a script: what its `#!` line gives the interpreter, and then
        /// the script's own path.
        var leadingArguments: [String] = []
        var isSandbox = false
        /// The program is a Python interpreter that `WSU_VIRTUAL_EXECUTABLES`
        /// gave for a Mac path, directly or as a script's interpreter: the
        /// child is to be a Mac's python3 (MacPython.swift).
        var isMacPython = false
        /// The same of a shell: the child is to be a Mac's sh (MacShell.swift).
        var isMacShell = false
    }

    /// Resolves what the app asked to run.
    ///
    /// - A path in the virtual table is replaced.
    /// - Any other path that starts at a Mac's root names nothing: `ENOENT`,
    ///   as on a Mac without that tool.
    /// - A path with no extension that does not exist, where the same path
    ///   with `.exe` does, means the latter.
    /// - A file that begins `#!` is run by the interpreter it names, if it
    ///   has an execute permission bit.
    static func resolve(_ written: String, context: Context, depth: Int = 0) throws -> Resolution {
        if let virtual = builtInVirtualExecutables(systemDirectory: context.systemDirectory)[written] {
            switch virtual {
            case .sandbox:
                return Resolution(program: "", isSandbox: true)
            case .program(let program):
                guard context.isFile(program) else {
                    throw LaunchFailure(code: WSUDarwin.ENOENT, message: "\(written) stands for \(program), which does not exist", path: written)
                }
                return Resolution(program: program)
            }
        }
        if let program = context.configured.first(where: { $0.key.isSame(as: written) })?.value {
            guard context.isFile(program) else {
                throw LaunchFailure(
                    code: WSUDarwin.ENOENT,
                    message: "\(written) is set by \(configurationVariable) to \(program), which does not exist", path: written)
            }
            // A program, as any other the launcher starts: Windows would run
            // a `.cmd` or `.bat` file given as the program through `cmd.exe`,
            // which reads the arguments by rules of its own, under which a
            // quote and an ampersand in one start a second command.
            guard context.head(program).starts(with: [0x4D, 0x5A]) else {
                throw LaunchFailure(
                    code: WSUDarwin.ENOEXEC,
                    message: "\(written) is set by \(configurationVariable) to \(program), which is not a program", path: written)
            }
            return Resolution(program: program, isMacPython: MacPython.isInterpreter(program), isMacShell: MacShell.isShell(program))
        }
        guard !isMacPath(written) else {
            throw LaunchFailure(code: WSUDarwin.ENOENT, message: "The file \(written) doesn't exist: Windows has no such program", path: written)
        }

        var path = _wsuWindowsPath(written).backslashed
        if path.begins(with: "\\"), let location = SandboxProfile.windowsLocation(path) { path = location }
        if !context.isFile(path) {
            let name = path.parts(separatedBy: "\\").last ?? path
            guard !name.holds("."), context.isFile(path + ".exe") else {
                throw LaunchFailure(code: WSUDarwin.ENOENT, message: "The file \(written) doesn't exist", path: written)
            }
            path += ".exe"
        }

        let head = context.head(path)
        if head.starts(with: [0x4D, 0x5A]) {
            guard context.hasExecuteBit(path) else {
                throw LaunchFailure(code: WSUDarwin.EACCES, message: "\(written) has no execute permission", path: written)
            }
            return Resolution(program: path)
        }
        guard head.starts(with: [0x23, 0x21]) else {
            throw LaunchFailure(code: WSUDarwin.ENOEXEC, message: "\(written) is neither a program nor a script that begins with #!", path: written)
        }
        guard context.hasExecuteBit(path) else {
            throw LaunchFailure(code: WSUDarwin.EACCES, message: "The script \(written) has no execute permission", path: written)
        }
        guard depth < 4 else {
            throw LaunchFailure(code: WSUDarwin.ELOOP, message: "\(written): too many levels of #! interpreters", path: written)
        }
        guard let line = interpreterLine(head) else {
            throw LaunchFailure(code: WSUDarwin.ENOEXEC, message: "\(written): the #! line names no interpreter", path: written)
        }

        // `#!/usr/bin/env name`: unless something stands for `env` itself,
        // the name is looked for in `PATH`, which is all `env` does with it.
        if line.interpreter.isSame(as: "/usr/bin/env"), !context.configured.keys.contains(where: { $0.isSame(as: line.interpreter) }) {
            let words = (line.argument ?? "").parts(separatedBy: " ")
            guard let name = words.first, !name.begins(with: "-"), !name.holds("=") else {
                throw LaunchFailure(code: WSUDarwin.ENOEXEC, message: "\(written): #!/usr/bin/env is understood with a program's name only", path: written)
            }
            guard let program = search(name, in: context.searchDirectories, isFile: context.isFile) else {
                throw LaunchFailure(code: WSUDarwin.ENOENT, message: "\(written): its interpreter, \(name), is not in PATH", path: written)
            }
            let found = try resolve(program, context: context, depth: depth + 1)
            return Resolution(program: found.program, leadingArguments: found.leadingArguments + Array(words.dropFirst()) + [path])
        }

        let interpreter: Resolution
        do {
            interpreter = try resolve(line.interpreter, context: context, depth: depth + 1)
        } catch let failure as LaunchFailure {
            throw LaunchFailure(
                code: failure.code, message: "\(written): its interpreter cannot be run: \(failure.message)", path: written)
        }
        guard !interpreter.isSandbox else {
            throw LaunchFailure(code: WSUDarwin.ENOEXEC, message: "\(written): sandbox-exec cannot be a script's interpreter", path: written)
        }
        return Resolution(
            program: interpreter.program,
            leadingArguments: interpreter.leadingArguments + (line.argument.map { [$0] } ?? []) + [path],
            isMacPython: interpreter.isMacPython, isMacShell: interpreter.isMacShell)
    }

    /// The interpreter a `#!` line names, and the one argument it may carry:
    /// everything after the interpreter, as the kernel passes it on a Mac.
    static func interpreterLine(_ head: [UInt8]) -> (interpreter: String, argument: String?)? {
        guard head.starts(with: [0x23, 0x21]) else { return nil }
        let end = head.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) ?? head.count
        let line = String(decoding: head[2..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        guard let pair = line.cut(where: { $0 == " " || $0 == "\t" }) else { return (line, nil) }
        let argument = pair.after.trimmingCharacters(in: .whitespaces)
        return (pair.before, argument.isEmpty ? nil : argument)
    }

    /// The first file called `name`, or `name.exe`, in the directories.
    static func search(_ name: String, in directories: [String], isFile: (String) -> Bool) -> String? {
        guard !name.holds("/"), !name.holds("\\") else { return nil }
        for directory in directories {
            let base = directory.ends(with: "\\") ? directory + name : directory + "\\" + name
            if !name.holds("."), isFile(base + ".exe") { return base + ".exe" }
            if isFile(base) { return base }
        }
        return nil
    }

    static func isFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    static func head(_ path: String) -> [UInt8] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        return Array((try? handle.read(upToCount: 512)) ?? Data())
    }

    static func hasExecuteBit(_ path: String) -> Bool {
        guard let mode = (try? FileManager.default._wsuAttributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber
        else { return false }
        return mode.intValue & 0o111 != 0
    }

    // MARK: Step 3, FIFO arguments

    /// Replaces each argument that is the path of a FIFO made with `mkfifo`
    /// by the pipe's Windows name: the child cannot open a FIFO by its path.
    /// Also returns the FIFOs' paths, whose pipes a sandboxed child must be
    /// let into.
    static func replacingFIFOs(
        in arguments: [String], pipeName: (String) -> String? = { _wsuPipeName(forFIFO: _wsuWindowsPath($0)) }
    ) -> (arguments: [String], fifos: [String]) {
        var fifos: [String] = []
        let replaced = arguments.map { argument -> String in
            guard !argument.isEmpty, !argument.begins(with: "-"), let name = pipeName(argument) else { return argument }
            fifos.append(_wsuWindowsPath(argument))
            return name
        }
        return (replaced, fifos)
    }

    // MARK: Paths in a Mac app's form

    /// The arguments a Windows child is given for the app's: every path in a
    /// Mac app's form in an argument, the whole of it (`/C:/x`) or embedded in
    /// it (`--output=/C:/x`, a JSON configuration, a prompt), loses its first
    /// slash (`_wsuWin32Text`, Sources/Darwin/PathForm.swift), and every path
    /// in a Mac's `/tmp` is the same path in the user's temporary folder. The
    /// child is a Windows program, and cannot open either form. Nothing else
    /// is changed.
    static func windowsArguments(_ arguments: [String]) -> [String] {
        arguments.map { _wsuWin32Text($0, includingTemporaryFolder: true) }
    }

    /// An environment with every value but `PATH`'s in the same form.
    /// `PATH` has a translation of its own (`SearchPath`).
    static func windowsValues(_ environment: [String: String]) -> [String: String] {
        var result = environment
        for (name, value) in environment where name.caseInsensitiveCompare("PATH") != .orderedSame {
            let converted = _wsuWin32Text(value, includingTemporaryFolder: true)
            if converted != value { result[name] = converted }
        }
        return result
    }

    // MARK: Step 4, the environment

    /// The environment the child gets, or nil for "the same as this process".
    ///
    /// An explicit environment is passed on, with `PATH` turned from the
    /// POSIX form the app was shown into Windows directories, every other
    /// value that is a path in a Mac app's form without its first slash
    /// (`windowsValues`), and with what a Windows process cannot run
    /// without: `SystemRoot`, `TEMP` and `TMP` (from `TMPDIR`, when that is
    /// set), and `USERPROFILE` (from `HOME`). `WSU_VIRTUAL_EXECUTABLES` is
    /// for one process tree, so it is passed down too, except into a
    /// sandbox, where it never applies. A sandboxed child also gets
    /// `LOCALAPPDATA`, without which it cannot be created.
    ///
    /// Either environment, explicit or inherited, gets `PYTHONUTF8=1` where a
    /// Python on a Mac would run in UTF-8 (`pythonShouldUseUTF8(in:)`). An
    /// inherited one is then passed as the parent's with that variable
    /// added, and with a value in a Mac app's form, which the app may have
    /// set in its own environment, without its first slash.
    static func childEnvironment(
        explicit: [String: String]?, parent: [String: String], systemDirectory: String, sandboxed: Bool
    ) -> [String: String]? {
        guard var environment = explicit.map(windowsValues) else {
            var inherited = windowsValues(parent)
            var changed = inherited != parent
            if sandboxed {
                for key in parent.keys where key.caseInsensitiveCompare(configurationVariable) == .orderedSame {
                    inherited.removeValue(forKey: key)
                    changed = true
                }
                let confined = MacPython.withoutSiteFolder(inherited)
                if confined != inherited {
                    inherited = confined
                    changed = true
                }
            }
            if pythonShouldUseUTF8(in: inherited) {
                inherited["PYTHONUTF8"] = "1"
                changed = true
            }
            return changed ? inherited : nil
        }
        func key(_ name: String) -> String? {
            environment.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        func parentValue(_ name: String) -> String? {
            parent.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        if let name = key("PATH"), let value = environment[name] {
            let directories = SearchPath.windowsDirectories(ofPOSIX: value, systemDirectory: systemDirectory)
            environment.removeValue(forKey: name)
            environment["PATH"] = directories.isEmpty ? systemDirectory : directories.joined(separator: ";")
        }
        if key("SystemRoot") == nil, let root = parentValue("SystemRoot") { environment["SystemRoot"] = root }
        if let name = key("TMPDIR"), let directory = environment[name], !directory.isEmpty {
            let windows = _wsuWindowsPath(directory).backslashed
            if key("TEMP") == nil { environment["TEMP"] = windows }
            if key("TMP") == nil { environment["TMP"] = windows }
        }
        if let name = key("HOME"), let home = environment[name], !home.isEmpty, key("USERPROFILE") == nil {
            environment["USERPROFILE"] = _wsuWindowsPath(home).backslashed
        }
        if pythonShouldUseUTF8(in: environment) { environment["PYTHONUTF8"] = "1" }
        if sandboxed {
            // Every spelling of the name: Windows reads names without regard to case.
            while let name = key(configurationVariable) { environment.removeValue(forKey: name) }
            environment = MacPython.withoutSiteFolder(environment)
            // Windows refuses to create a process in an AppContainer whose
            // environment has no LOCALAPPDATA. It then gives the child its
            // own: the AppContainer's folder, with TEMP and TMP inside it.
            if key("LOCALAPPDATA") == nil, let local = parentValue("LOCALAPPDATA") { environment["LOCALAPPDATA"] = local }
        } else if key(configurationVariable) == nil, let configured = parentValue(configurationVariable) {
            environment[configurationVariable] = configured
        }
        return environment
    }

    /// Whether a child with this environment is to be told `PYTHONUTF8=1`.
    ///
    /// On a Mac, a Python started in the C or POSIX locale switches itself
    /// to UTF-8 (PEP 538 and 540), and in a UTF-8 locale uses UTF-8 anyway.
    /// No locale variable at all is the C locale, which is how a Mac app
    /// started from the Finder starts its children. Windows has no locale
    /// variables and no such coercion: Python there reads and writes text in
    /// the system's code page unless told otherwise. So an environment whose
    /// locale, as POSIX resolves it (`LC_ALL` if set and not empty, else
    /// `LC_CTYPE`, else `LANG`), is unset, C, POSIX, or names the UTF-8
    /// codeset, and which says nothing about `PYTHONUTF8` itself, gets it.
    /// A locale that names another codeset is left as it is. The variable
    /// means nothing to a child that is not Python.
    static func pythonShouldUseUTF8(in environment: [String: String]) -> Bool {
        func value(_ name: String) -> String? {
            environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard value("PYTHONUTF8") == nil else { return false }
        guard let locale = ["LC_ALL", "LC_CTYPE", "LANG"].lazy.compactMap(value).first(where: { !$0.isEmpty }) else { return true }
        return asksForUTF8(locale: locale)
    }

    /// Whether a locale name makes Python on a Mac use UTF-8: the C and
    /// POSIX locales, which it coerces, and any locale whose codeset is UTF-8.
    static func asksForUTF8(locale: String) -> Bool {
        let name = locale.parts(separatedBy: "@").first ?? locale
        if name.isSame(as: "C") || name.isSame(as: "POSIX") { return true }
        guard let codeset = name.cut(at: ".")?.after.lowercased() else { return false }
        return codeset.isSame(as: "utf-8") || codeset.isSame(as: "utf8")
    }

    // MARK: A virtual environment's interpreter, in a sandbox

    /// What a Python virtual environment's `python.exe` stands for.
    struct VirtualEnvironment: Equatable {
        /// The real interpreter: `python.exe` in the `home` of `pyvenv.cfg`.
        var interpreter: String
        /// The folder the configuration names as `home`.
        var home: String
    }

    /// The virtual environment a program is the `python.exe` of, if it is one.
    ///
    /// On Windows a virtual environment's `python.exe` is not Python. It is
    /// CPython's redirector, which starts the real interpreter as a second
    /// process and waits for it. A sandbox that allows one process cannot
    /// run it, so a sandboxed launch starts the real interpreter itself and
    /// tells it, as the redirector would, which environment it is for
    /// (`__PYVENV_LAUNCHER__`).
    ///
    /// A program is taken for a redirector when all of this holds:
    /// - it is called `python.exe` or `pythonw.exe`;
    /// - the folder above the one it is in has a `pyvenv.cfg`, which is what
    ///   makes a folder a virtual environment;
    /// - that file has a `home = <folder>` line naming an absolute folder;
    /// - `<home>` has a file of the program's own name, which is not the
    ///   program itself.
    ///
    /// Nothing is run on the strength of this alone: the caller checks the
    /// interpreter against the sandbox profile before starting it.
    static func virtualEnvironment(
        ofProgram program: String, isFile: (String) -> Bool = ProcessLaunch.isFile,
        contents: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
    ) -> VirtualEnvironment? {
        var components = program.parts(separatedBy: "\\", omittingEmpty: false)
        guard components.count >= 3, let name = components.popLast(),
              ["python.exe", "pythonw.exe"].contains(where: { $0.isSame(as: name.lowercased()) })
        else { return nil }
        components.removeLast()
        let configuration = (components + ["pyvenv.cfg"]).joined(separator: "\\")
        guard isFile(configuration), let text = contents(configuration) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            guard let pair = line.cut(at: "="), pair.before.trimmingCharacters(in: .whitespaces).lowercased().isSame(as: "home")
            else { continue }
            let value = pair.after.trimmingCharacters(in: .whitespaces)
            guard let home = SandboxProfile.windowsLocation(cString(value)) else { return nil }
            let interpreter = home + "\\" + name
            guard isFile(interpreter), !interpreter.isSamePath(as: program) else { return nil }
            return VirtualEnvironment(interpreter: interpreter, home: home)
        }
        return nil
    }

    /// Whether a sandbox policy lets the child read a file: a `literal`
    /// rule for it, or a `subpath` rule for a folder above it.
    ///
    /// `resolving` gives a location's path as the system resolves it; a
    /// location it gives nothing for is compared as written.
    static func policy(_ policy: SandboxPolicy, letsRead path: String, resolving: (String) -> String? = { _ in nil }) -> Bool {
        // By scalar, as the file system compares names: a folder whose name
        // is another spelling of a readable one's is another folder.
        let path = path.lowercased()
        return policy.readable.contains { location in
            let allowed = (resolving(location.path) ?? location.path).lowercased()
            return path.isSame(as: allowed) || (location.coversSubtree && path.begins(with: allowed.ends(with: "\\") ? allowed : allowed + "\\"))
        }
    }

    /// The path of an existing file or folder as the system resolves it when
    /// it opens it: `.` and `..` gone, every link and junction on the way
    /// followed, in the drive-letter form (`C:\...`, or `\\server\share\...`).
    /// Nil if it cannot be opened.
    static func finalPath(_ path: String) -> String? {
        let handle = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) {
            // FILE_READ_ATTRIBUTES, and the folder flag so that a folder opens too.
            CreateFileW(
                $0, 0x0080, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(handle) }
        var buffer = [UInt16](repeating: 0, count: 32_768)
        // FILE_NAME_NORMALIZED | VOLUME_NAME_DOS.
        let length = GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), 0)
        guard length > 0, Int(length) < buffer.count else { return nil }
        return String(decoding: buffer[..<Int(length)], as: UTF16.self).withoutExtendedPrefix
    }

    /// The directories of the `PATH` a child will have, for `#!/usr/bin/env`.
    static func searchDirectories(childEnvironment: [String: String]?, parent: [String: String]) -> [String] {
        let source = childEnvironment ?? parent
        let value = source.first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame }?.value ?? ""
        return value.parts(separatedBy: ";").map { $0.dropping { $0 == "\"" } }
    }

    // MARK: Step 5, the command line

    /// A string as the C string a Mac would pass it as: what comes before
    /// its first zero.
    ///
    /// A Swift string can hold a zero. On a Mac, arguments and environment
    /// entries reach the child as C strings and end there. Here the command
    /// line and the environment block are each one buffer in which a zero
    /// has a meaning of its own: in the command line it would cut off every
    /// later argument, and in the block it would end one entry and begin
    /// another, so that a value could add a variable. Every argument,
    /// environment name and value, and path goes through this one function
    /// before it is used for anything.
    static func cString(_ text: String) -> String {
        guard let zero = text.utf8.firstIndex(of: 0) else { return text }
        return String(text[..<zero])
    }

    /// An environment with every name and value cut at its first zero. Of
    /// two names that are then the same, the one that sorts first stays.
    static func cStrings(_ environment: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in environment.sorted(by: { $0.key < $1.key }) {
            let name = cString(name)
            if result[name] == nil { result[name] = cString(value) }
        }
        return result
    }

    /// One argument, quoted so that the C runtime's parser gives it back unchanged.
    ///
    /// The argument is read scalar by scalar, as that parser reads it. Read
    /// by character, a quote or a space followed by a combining scalar is
    /// neither, and went into the command line as it was: text in one
    /// argument could then end it and begin others.
    static func quoted(_ argument: String) -> String {
        let scalars = argument.unicodeScalars
        guard scalars.isEmpty || scalars.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" || $0 == "\n" }) else {
            return argument
        }
        var result = String.UnicodeScalarView()
        result.append("\"")
        var backslashes = 0
        for scalar in scalars {
            if scalar == "\\" {
                backslashes += 1
            } else if scalar == "\"" {
                result.append(contentsOf: repeatElement("\\", count: backslashes * 2 + 1))
                result.append("\"")
                backslashes = 0
            } else {
                result.append(contentsOf: repeatElement("\\", count: backslashes))
                result.append(scalar)
                backslashes = 0
            }
        }
        result.append(contentsOf: repeatElement("\\", count: backslashes * 2))
        result.append("\"")
        return String(result)
    }

    /// What `CreateProcessW` takes for a command line, in UTF-16 units, the
    /// ending zero included.
    static let commandLineLimit = 32_767

    static func commandLine(program: String, arguments: [String]) -> String {
        ([program] + arguments).map { quoted(cString($0)) }.joined(separator: " ")
    }

    /// An environment block for `CreateProcessW`: `NAME=value` entries, each
    /// ended by a zero, sorted without regard to case, and a final zero.
    static func environmentBlock(_ environment: [String: String]) -> [UInt16] {
        var seen = Set<String>()
        var block: [UInt16] = []
        for (name, value) in cStrings(environment).sorted(by: { $0.key.uppercased() < $1.key.uppercased() }) {
            guard !name.isEmpty, !name.holds("="), seen.insert(name.uppercased()).inserted else { continue }
            block += Array("\(name)=\(value)".utf16) + [0]
        }
        if block.isEmpty { block.append(0) }
        block.append(0)
        return block
    }

    // MARK: What `isExecutableFile(atPath:)` answers

    /// Whether launching `path` would find something to run: the same table
    /// and the same rules as `resolve`, so that an app's check before a
    /// launch agrees with the launch.
    static func isExecutable(_ path: String, environment: [String: String]) -> Bool {
        let system = systemDirectory(environment)
        let configured = configuredVirtualExecutables(
            environment.first { $0.key.caseInsensitiveCompare(configurationVariable) == .orderedSame }?.value)
        let context = Context(
            systemDirectory: system, configured: configured,
            searchDirectories: searchDirectories(childEnvironment: nil, parent: environment))
        guard let resolution = try? resolve(path, context: context) else { return false }
        // `sandbox-exec` is "there" if the sandbox can be made at all.
        return resolution.isSandbox ? Sandbox.isAvailable : true
    }

    static func systemDirectory(_ environment: [String: String]) -> String {
        let root = environment.first { $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame }?.value ?? "C:\\Windows"
        return root + "\\System32"
    }
}

extension FileManager {
    /// `isExecutableFile(atPath:)`, answered by the rules `Process` launches by.
    ///
    /// Not Apple API. The standard overlay pins `isExecutableFile(atPath:)` to this.
    public func _wsuIsExecutableFile(atPath path: String) -> Bool {
        ProcessLaunch.isExecutable(path, environment: ProcessInfo.processInfo.environment)
    }

    /// `fileExists(atPath:)`, taking paths in POSIX drive form, and taking
    /// a path with no extension for the `.exe` beside it when only that exists.
    ///
    /// Not Apple API. The standard overlay pins `fileExists(atPath:)` to this.
    public func _wsuFileExists(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return _wsuFileExists(atPath: path, isDirectory: &isDirectory)
    }

    /// `fileExists(atPath:isDirectory:)`, as above.
    public func _wsuFileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        let windows = _wsuWindowsPath(path)
        if _wsuIsThere(atPath: windows, isDirectory: isDirectory) { return true }
        // A program a Mac app names without the extension Windows gives it.
        let name = windows.parts(separatedWhere: { $0 == "/" || $0 == "\\" }).last ?? windows
        guard !name.isEmpty, !name.holds("."), ProcessLaunch.isFile(windows + ".exe") else { return false }
        isDirectory?.pointee = false
        return true
    }

    /// Foundation's `fileExists(atPath:isDirectory:)`, and true for an item
    /// that is there and may not be read: Foundation opens it for reading,
    /// where a Mac only looks it up.
    internal func _wsuIsThere(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>? = nil) -> Bool {
        if fileExists(atPath: path, isDirectory: isDirectory) { return true }
        var info = WSUDarwin.stat()
        guard !path.isEmpty, _wsuStat(path, &info) == 0 else { return false }
        isDirectory?.pointee = ObjCBool(info.st_mode & S_IFMT == S_IFDIR)
        return true
    }
}
