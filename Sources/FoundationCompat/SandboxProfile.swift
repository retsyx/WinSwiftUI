// From a `sandbox-exec` profile to a policy: Docs/process-and-sandbox.md,
// "From a profile to a policy".
//
// This is not an interpreter for the profile language. It reads the subset
// the design lists and refuses everything else by name, because a rule that
// was skipped without being understood could be the one that narrowed the
// sandbox. A profile that is refused fails the launch.

/// What a sandboxed child may do, as its profile states it.
internal struct SandboxPolicy: Equatable {
    /// One place in the file system a rule allows.
    struct Location: Equatable {
        /// An absolute Windows path, with backslashes and no trailing one.
        var path: String
        /// Whether the rule covers everything below the path (`subpath`) or
        /// the item alone (`literal`).
        var coversSubtree: Bool
    }

    /// What `file-read*` allows.
    var readable: [Location] = []
    /// What `file-write*` allows.
    var writable: [Location] = []
    /// The programs `process-exec` allows, as Windows paths.
    var executables: [String] = []
    /// Whether any `network` operation is allowed.
    var allowsNetwork = false
    /// Whether the profile denies creating symbolic links,
    /// `(deny file-write-create (vnode-type SYMLINK))`: nothing the child
    /// makes may be a path that leads somewhere else. Here that is a
    /// symbolic link or a junction, and Windows refuses both to every
    /// sandboxed child, so the launcher does nothing for it
    /// (Docs/process-and-sandbox.md, "Measured: links").
    var deniesSymbolicLinks = false
    /// The names no sandboxed process may write a file under,
    /// `(deny file-write* (regex #"/NAME$"))`: a file of such a name, at
    /// any depth, is not to be written, replaced, renamed or removed. The
    /// launcher denies the child all of that on every such file below what
    /// it may write (`Sandbox.Session`, "Kept from the child").
    var unwritableNames: [String] = []
    /// The places whose mode the child may not change,
    /// `(deny file-write-mode (literal ...))`, as Windows paths. Here a
    /// folder's mode is its access control list, which no sandboxed child
    /// may change, and its attributes, which the launcher's grant on such a
    /// place leaves out.
    var fixedModes: [String] = []
    /// Whether the profile denies removing a FIFO,
    /// `(deny file-write-unlink (vnode-type FIFO))`: the launcher denies the
    /// child the removal and renaming of every FIFO below what it may write,
    /// those the child has the launcher make for it included.
    var deniesRemovingFIFOs = false
    /// Whether the profile denies changing access control lists,
    /// `(deny file-write-acl)`. Windows refuses that to every sandboxed
    /// child (Docs/process-and-sandbox.md, "Measured: what a child may do to
    /// what it may write").
    var deniesAccessLists = false
    /// Whether the profile denies cloning, `(deny file-clone)`. Windows has
    /// no call that clones a folder, and a file's blocks are cloned only
    /// between two files the caller has opened, one to read and one to write.
    var deniesCloning = false
    /// Whether the profile denies reserving space for a file without writing
    /// it, `(deny system-fcntl (fcntl-command F_PREALLOCATE))`. See
    /// Docs/process-and-sandbox.md, "What it does not match": Windows lets
    /// whoever may write a file set its size.
    var deniesPreallocation = false
    /// The Mac system calls the profile denies by number,
    /// `(deny syscall-unix (syscall-number ...))`: only those whose purpose
    /// is known to be refused here (`SandboxProfile.refusedSystemCalls`).
    var deniedSystemCalls: [Int] = []
    /// Whether the profile hides other processes, `(deny process-info*)`.
    /// Windows lets a sandboxed child open no process but its own.
    var deniesProcessInformation = false
    /// The prefixes of the system values the profile denies reading,
    /// `(deny sysctl-read (sysctl-name-prefix ...))`: only those whose
    /// information is known to be refused here.
    var deniedSystemValues: [String] = []
    /// Mac locations named by file rules, which grant nothing here.
    var dropped: [String] = []
}

/// Why a profile, or a `sandbox-exec` command line, was refused.
internal struct SandboxProfileError: Error, Equatable, CustomStringConvertible, LocalizedError {
    var message: String
    var description: String { message }
    var errorDescription: String? { message }
}

internal enum SandboxProfile {
    // MARK: The `sandbox-exec` command line

    /// What `sandbox-exec`'s arguments say.
    struct Invocation: Equatable {
        var profile: String
        var parameters: [String: String]
        /// The command to run in the sandbox, as the app wrote it.
        var command: String
        var arguments: [String]
    }

    /// Reads `sandbox-exec [-f file] [-p text] [-D key=value]... command [arguments...]`.
    static func invocation(arguments: [String], readFile: (String) throws -> String) throws -> Invocation {
        var parameters: [String: String] = [:]
        var profile: String?
        var index = 0
        func value(for option: String) throws -> String {
            index += 1
            guard index < arguments.count else {
                throw SandboxProfileError(message: "sandbox-exec: the option \(option) has no value")
            }
            return arguments[index]
        }
        while index < arguments.count, arguments[index].begins(with: "-") {
            let option = arguments[index]
            switch option {
            case "-D":
                let definition = try value(for: option)
                guard let pair = definition.cut(at: "=") else {
                    throw SandboxProfileError(message: "sandbox-exec: -D \(definition) is not of the form KEY=VALUE")
                }
                parameters[pair.before] = pair.after
            case "-f":
                let path = try value(for: option)
                do {
                    profile = try readFile(path)
                } catch {
                    throw SandboxProfileError(message: "sandbox-exec: the profile \(path) cannot be read: \(error.localizedDescription)")
                }
            case "-p":
                profile = try value(for: option)
            case "-n":
                // The named profiles are Apple's own, and ship with macOS.
                throw SandboxProfileError(message: "sandbox-exec: named profiles (-n \(try value(for: option))) are not available")
            default:
                throw SandboxProfileError(message: "sandbox-exec: unknown option \(option)")
            }
            index += 1
        }
        guard let profile else { throw SandboxProfileError(message: "sandbox-exec: no profile was given (-f or -p)") }
        guard index < arguments.count else { throw SandboxProfileError(message: "sandbox-exec: no command was given") }
        return Invocation(
            profile: profile, parameters: parameters, command: arguments[index], arguments: Array(arguments[(index + 1)...]))
    }

    // MARK: The profile

    /// Operations with no Windows counterpart. Allowing something that does
    /// not exist grants nothing, so their rules are accepted and ignored.
    /// `process-info*` is what one process may learn of another: a rule that
    /// allows it gives a sandboxed child here nothing, since Windows lets it
    /// open no process but its own.
    private static let ignoredOperations: Set<String> = [
        "mach-lookup", "sysctl-read", "signal", "file-map-executable", "file-read-metadata", "process-info*",
    ]

    // The rules that narrow which are understood, each in exactly the form
    // written here (Docs/process-and-sandbox.md, "From a profile to a
    // policy"). One is in force wherever it stands in the profile; on a Mac
    // a later rule that allowed the same would undo it.

    /// No symbolic link may be created.
    private static let symbolicLinkDenial = Form.list([
        .symbol("deny"), .symbol("file-write-create"), .list([.symbol("vnode-type"), .symbol("SYMLINK")]),
    ])
    /// No FIFO may be removed.
    private static let fifoRemovalDenial = Form.list([
        .symbol("deny"), .symbol("file-write-unlink"), .list([.symbol("vnode-type"), .symbol("FIFO")]),
    ])
    /// Nothing may be cloned.
    private static let cloneDenial = Form.list([.symbol("deny"), .symbol("file-clone")])
    /// No space may be reserved for a file without writing it.
    private static let preallocationDenial = Form.list([
        .symbol("deny"), .symbol("system-fcntl"), .list([.symbol("fcntl-command"), .symbol("F_PREALLOCATE")]),
    ])
    /// No access control list may be changed.
    private static let accessListDenial = Form.list([.symbol("deny"), .symbol("file-write-acl")])
    /// No other process may be asked about.
    private static let processInformationDenial = Form.list([.symbol("deny"), .symbol("process-info*")])

    /// The Mac system calls a profile may deny by number: those that name a
    /// file from its number without checking any path (`fsgetpath`, 427, and
    /// `fsgetpath_ext`, 217). What stands for them here, opening a file by
    /// its number, is refused a sandboxed child for every file its profile
    /// does not let it read (tested). A number whose purpose is not known
    /// here is refused: denying it might be what closes something.
    static let refusedSystemCalls: Set<Int> = [217, 427]

    /// The system values a profile may deny reading, by the prefix of their
    /// names: `kern.proc`, the other processes, which a sandboxed child
    /// cannot ask about here (tested).
    static let refusedSystemValues: Set<String> = ["kern.proc"]

    /// The policy a profile states, or the reason it is refused.
    static func policy(profile: String, parameters: [String: String]) throws -> SandboxPolicy {
        var reader = Reader(profile)
        let forms = try reader.forms()
        var policy = SandboxPolicy()
        var hasVersion = false
        var deniesByDefault = false
        var definitions: [String: Form] = [:]

        for form in forms {
            guard case .list(let items) = form, case .symbol(let head)? = items.first else {
                throw SandboxProfileError(message: "sandbox profile: \(form) is not a rule")
            }
            switch head {
            case "version":
                guard items.count == 2, items[1] == .symbol("1") else {
                    throw SandboxProfileError(message: "sandbox profile: only (version 1) is understood, not \(form)")
                }
                hasVersion = true
            case "deny":
                if items.count == 2, items[1] == .symbol("default") {
                    deniesByDefault = true
                } else {
                    try deny(form, parameters: parameters, definitions: definitions, into: &policy)
                }
            case "allow":
                try allow(Array(items.dropFirst()), form: form, parameters: parameters, definitions: definitions, into: &policy)
            case "define":
                // A name for a filter of file rules, and nothing else: the
                // filter is read now, so that one not understood is refused
                // whether or not a rule uses the name.
                guard items.count == 3, case .symbol(let name) = items[1] else {
                    throw SandboxProfileError(message: "sandbox profile: the form \(form) is not supported; (define ...) names a filter: (define NAME FILTER)")
                }
                _ = try places(items[2], operation: "(define \(name) ...)", allowed: ["subpath", "literal"], parameters: parameters, definitions: definitions)
                definitions[name] = items[2]
            default:
                throw SandboxProfileError(message: "sandbox profile: the form (\(head) ...) is not supported")
            }
        }
        guard hasVersion else { throw SandboxProfileError(message: "sandbox profile: (version 1) is missing") }
        guard deniesByDefault else {
            throw SandboxProfileError(message: "sandbox profile: (deny default) is missing; a profile that allows by default is refused")
        }
        // A place whose mode is kept from the child is kept so by what the
        // child is granted on that place itself. One that is only inside a
        // folder the child may write has no grant of its own to withhold
        // anything from.
        for place in policy.fixedModes where !policy.writable.contains(where: { $0.path.isSamePath(as: place) }) {
            let lower = place.lowercased()
            if let folder = policy.writable.first(where: { $0.coversSubtree && lower.begins(with: $0.path.lowercased() + "\\") }) {
                throw SandboxProfileError(
                    message: "sandbox profile: (deny file-write-mode (literal \"\(place)\")) is not supported: the place is inside \(folder.path), which the profile lets the child write, and is not itself a place the profile names for writing")
            }
        }
        return policy
    }

    /// Reads a rule that narrows. A rule that narrows cannot be skipped, so
    /// one that is not understood in full refuses the profile.
    private static func deny(
        _ form: Form, parameters: [String: String], definitions: [String: Form], into policy: inout SandboxPolicy
    ) throws {
        guard case .list(let items) = form else { return }
        if form == symbolicLinkDenial {
            policy.deniesSymbolicLinks = true
        } else if form == fifoRemovalDenial {
            policy.deniesRemovingFIFOs = true
        } else if form == cloneDenial {
            policy.deniesCloning = true
        } else if form == preallocationDenial {
            policy.deniesPreallocation = true
        } else if form == accessListDenial {
            policy.deniesAccessLists = true
        } else if form == processInformationDenial {
            policy.deniesProcessInformation = true
        } else if items.count == 3, items[1] == .symbol("file-write*"), case .list(let filter) = items[2], filter.count == 2,
                  filter[0] == .symbol("regex"), case .pattern(let pattern) = filter[1], let name = fileName(matchedBy: pattern)
        {
            // `(deny file-write* (regex #"/NAME$"))`: a file's name, at any depth.
            if !policy.unwritableNames.contains(name) { policy.unwritableNames.append(name) }
        } else if items.count >= 3, items[1] == .symbol("file-write-mode") {
            // `(deny file-write-mode (literal ...) ...)`: the mode of the places named.
            for filter in items.dropFirst(2) {
                guard case .list(let parts) = filter, parts.first == .symbol("literal") else { throw unsupported(form) }
                for place in try places(filter, operation: "file-write-mode", allowed: ["literal"], parameters: parameters, definitions: definitions) {
                    guard let path = windowsLocation(place.path) else {
                        policy.dropped.append(place.path)
                        continue
                    }
                    if !policy.fixedModes.contains(path) { policy.fixedModes.append(path) }
                }
            }
        } else if items.count == 3, items[1] == .symbol("syscall-unix"), case .list(let filter) = items[2], filter.count >= 2,
                  filter[0] == .symbol("syscall-number")
        {
            // `(deny syscall-unix (syscall-number N ...))`.
            for item in filter.dropFirst() {
                guard case .symbol(let text) = item, let number = Int(text), refusedSystemCalls.contains(number) else {
                    throw SandboxProfileError(
                        message: "sandbox profile: \(form) is not supported: the system call \(item) is not one known to be refused here (\(refusedSystemCalls.sorted().map(String.init).joined(separator: ", ")))")
                }
                if !policy.deniedSystemCalls.contains(number) { policy.deniedSystemCalls.append(number) }
            }
        } else if items.count == 3, items[1] == .symbol("sysctl-read"), case .list(let filter) = items[2], filter.count == 2,
                  filter[0] == .symbol("sysctl-name-prefix"), case .string(let prefix) = filter[1], refusedSystemValues.contains(prefix)
        {
            // `(deny sysctl-read (sysctl-name-prefix "kern.proc"))`.
            if !policy.deniedSystemValues.contains(prefix) { policy.deniedSystemValues.append(prefix) }
        } else {
            throw unsupported(form)
        }
    }

    private static func unsupported(_ form: Form) -> SandboxProfileError {
        SandboxProfileError(
            message: "sandbox profile: \(form) is not supported; the deny rules understood are (deny default) and those of Docs/process-and-sandbox.md, each in its exact form, \(symbolicLinkDenial) among them")
    }

    /// The file name a pattern of the form `/NAME$` matches at any depth, or
    /// nil for any other pattern: a slash, the name with each character that
    /// means something to a regular expression escaped, and the end of the
    /// path. Nothing else of the language of patterns is read.
    static func fileName(matchedBy pattern: String) -> String? {
        var scalars = Array(pattern.unicodeScalars)
        guard scalars.count >= 3, scalars.first == "/", scalars.last == "$" else { return nil }
        scalars.removeFirst()
        scalars.removeLast()
        let special = Set(".^$*+?()[]{}|\\/".unicodeScalars)
        var name = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            var scalar = scalars[index]
            if scalar == "\\" {
                // An escaped character stands for itself; a letter or a digit
                // after a backslash is a class or a reference, not a name's.
                guard index + 1 < scalars.count, special.contains(scalars[index + 1]), scalars[index + 1] != "/" else { return nil }
                index += 1
                scalar = scalars[index]
            } else if special.contains(scalar) {
                return nil
            }
            name.append(scalar)
            index += 1
        }
        let text = String(name)
        return text.isEmpty || text == "." || text == ".." ? nil : text
    }

    private static func allow(
        _ items: [Form], form: Form, parameters: [String: String], definitions: [String: Form], into policy: inout SandboxPolicy
    ) throws {
        // The operations come first, then the filters that narrow them. A
        // name the profile defined is a filter wherever it stands.
        var operations: [String] = []
        var filters: [Form] = []
        for item in items {
            if case .symbol(let name) = item, filters.isEmpty, definitions[name] == nil {
                operations.append(name)
            } else {
                filters.append(item)
            }
        }
        guard !operations.isEmpty else { throw SandboxProfileError(message: "sandbox profile: \(form) names no operation") }

        for operation in operations {
            if operation == "default" {
                throw SandboxProfileError(message: "sandbox profile: (allow default) is refused; the profile must deny by default")
            } else if ignoredOperations.contains(operation) {
                continue
            } else if operation.begins(with: "network") {
                // A rule with a filter allows part of the network: one host,
                // the loopback address, a socket's path. There is no such
                // part to give here, only the whole of it, so the rule is
                // refused as any filter not implemented is; giving the whole
                // would widen what the profile allows.
                if let filter = filters.first {
                    throw SandboxProfileError(
                        message: "sandbox profile: the filter \(filter) is not supported for \(operation); only a rule that allows the whole network is understood")
                }
                policy.allowsNetwork = true
            } else if operation == "file-read*" || operation == "file-write*" {
                guard !filters.isEmpty else {
                    throw SandboxProfileError(message: "sandbox profile: (allow \(operation)) with no path would allow every file")
                }
                for filter in filters {
                    for (kind, text) in try places(filter, operation: operation, allowed: ["subpath", "literal"], parameters: parameters, definitions: definitions) {
                        guard let path = windowsLocation(text) else {
                            policy.dropped.append(text)
                            continue
                        }
                        let location = SandboxPolicy.Location(path: path, coversSubtree: kind == "subpath")
                        if operation == "file-read*" {
                            if !policy.readable.contains(location) { policy.readable.append(location) }
                        } else if !policy.writable.contains(location) {
                            policy.writable.append(location)
                        }
                    }
                }
            } else if operation == "process-exec" {
                guard !filters.isEmpty else {
                    throw SandboxProfileError(message: "sandbox profile: (allow process-exec) with no path would allow every program")
                }
                for filter in filters {
                    let (_, text) = try pathFilter(filter, operation: operation, allowed: ["literal"], parameters: parameters)
                    guard let path = windowsLocation(text) else {
                        policy.dropped.append(text)
                        continue
                    }
                    if !policy.executables.contains(path) { policy.executables.append(path) }
                }
            } else {
                throw SandboxProfileError(message: "sandbox profile: the operation \(operation) is not supported")
            }
        }
    }

    /// The places a filter of a file rule covers, each a subtree or one item.
    ///
    /// - `(subpath X)` and `(literal X)` are one place each.
    /// - A name the profile defined stands for the filter it was defined as.
    /// - `(require-any F ...)` covers what any of its filters covers.
    /// - `(require-all F ... (require-not G) ...)` covers no more than each
    ///   of its filters does. Where one of them covers only a Mac location,
    ///   the whole covers nothing on this machine, whatever it leaves out,
    ///   and that location is what is returned, to be dropped. A place on
    ///   this machine with part of it left out cannot be granted as it
    ///   stands (a grant on a folder reaches all of it), so that is refused.
    private static func places(
        _ filter: Form, operation: String, allowed: Set<String>, parameters: [String: String], definitions: [String: Form],
        depth: Int = 0
    ) throws -> [(kind: String, path: String)] {
        guard depth < 32 else { throw SandboxProfileError(message: "sandbox profile: \(filter) is nested too deeply") }
        func inner(_ form: Form) throws -> [(kind: String, path: String)] {
            try places(form, operation: operation, allowed: allowed, parameters: parameters, definitions: definitions, depth: depth + 1)
        }
        if case .symbol(let name) = filter {
            guard let definition = definitions[name] else {
                throw SandboxProfileError(message: "sandbox profile: \(filter) is not a filter understood for \(operation)")
            }
            return try inner(definition)
        }
        guard case .list(let items) = filter, case .symbol(let kind)? = items.first else {
            throw SandboxProfileError(message: "sandbox profile: \(filter) is not a filter understood for \(operation)")
        }
        switch kind {
        case "require-any":
            guard items.count >= 2 else { throw SandboxProfileError(message: "sandbox profile: \(filter) names no filter") }
            return try items.dropFirst().flatMap(inner)
        case "require-all":
            var covered: [(kind: String, path: String)] = []
            var leavesOut = false
            for item in items.dropFirst() {
                if case .list(let parts) = item, parts.first == .symbol("require-not") {
                    // What is left out is read, so that it is a filter
                    // understood, and narrows only what the others cover.
                    guard parts.count == 2 else { throw SandboxProfileError(message: "sandbox profile: \(item) is not (require-not FILTER)") }
                    _ = try inner(parts[1])
                    leavesOut = true
                } else {
                    covered += try inner(item)
                }
            }
            guard !covered.isEmpty else {
                throw SandboxProfileError(message: "sandbox profile: \(filter) names no place; (require-not ...) alone would cover every file but one")
            }
            let macLocations = covered.filter { windowsLocation($0.path) == nil }
            if !macLocations.isEmpty { return macLocations }
            guard !leavesOut, covered.count == 1 else {
                throw SandboxProfileError(
                    message: "sandbox profile: \(filter) is not supported for \(operation): a place on this machine with part of it left out, or the part two places share, cannot be granted as it stands")
            }
            return covered
        case "require-not":
            throw SandboxProfileError(
                message: "sandbox profile: \(filter) is not supported for \(operation) outside (require-all ...): it would cover every file but those it names")
        default:
            return [try pathFilter(filter, operation: operation, allowed: allowed, parameters: parameters)]
        }
    }

    /// Reads `(subpath X)` or `(literal X)`, where X is a string or `(param "NAME")`.
    private static func pathFilter(
        _ filter: Form, operation: String, allowed: Set<String>, parameters: [String: String]
    ) throws -> (kind: String, path: String) {
        guard case .list(let items) = filter, items.count == 2, case .symbol(let kind) = items[0] else {
            throw SandboxProfileError(message: "sandbox profile: \(filter) is not a filter understood for \(operation)")
        }
        guard allowed.contains(kind) else {
            throw SandboxProfileError(message: "sandbox profile: the filter \(kind) is not supported for \(operation)")
        }
        switch items[1] {
        case .string(let text):
            return (kind, text)
        case .list(let reference):
            guard reference.count == 2, reference[0] == .symbol("param"), case .string(let name) = reference[1] else {
                throw SandboxProfileError(message: "sandbox profile: \(items[1]) is not a path or (param \"NAME\")")
            }
            guard let value = parameters[name] else {
                throw SandboxProfileError(message: "sandbox profile: the parameter \(name) was not given a value (-D \(name)=...)")
            }
            return (kind, value)
        case .symbol, .pattern:
            throw SandboxProfileError(message: "sandbox profile: \(items[1]) is not a path or (param \"NAME\")")
        }
    }

    /// The Windows path a rule names, or nil if it names a Mac location.
    ///
    /// A path with a drive, in any of the forms an app may write it, is a
    /// place on this machine. One that starts at the Mac's root (`/System`,
    /// `/usr/lib`, `/dev/null`, `/` itself) is not, and a rule about it
    /// grants nothing: what the child needs of Windows itself it can read
    /// already.
    ///
    /// A Mac's shared temporary folder (`/tmp`, `/private/tmp`, `/var/tmp`)
    /// is a Mac location here too, although a path in it reaches the user's
    /// temporary folder everywhere else (Docs/path-form.md, "A Mac's /tmp").
    /// A rule about it would grant the child the whole of that folder, the
    /// files of every program of the user's in it, where on a Mac it grants
    /// a folder kept for sharing. A child denied it is denied, not widened.
    static func windowsLocation(_ text: String) -> String? {
        guard _wsuTemporaryFolderPath(forMacPath: text) == nil else { return nil }
        // Scalar by scalar, as the file system reads a path; a drive's
        // letter is one of the alphabet's twenty-six.
        var scalars = Array(_wsuWindowsPath(text).backslashed.unicodeScalars)
        func isDriveLetter(_ scalar: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
        }
        if scalars.first == "\\", !(scalars.count >= 2 && scalars[1] == "\\") {
            // `\C:\...`, from a file URL's path.
            guard scalars.count >= 3, isDriveLetter(scalars[1]), scalars[2] == ":" else { return nil }
            scalars.removeFirst()
        }
        let hasDrive = scalars.count >= 3 && isDriveLetter(scalars[0]) && scalars[1] == ":" && scalars[2] == "\\"
        let isShare = scalars.count >= 2 && scalars[0] == "\\" && scalars[1] == "\\"
        guard hasDrive || isShare else { return nil }
        return String(scalars: scalars).withoutTrailingBackslashes
    }

    // MARK: Reading the text

    indirect enum Form: Equatable, CustomStringConvertible {
        case symbol(String)
        case string(String)
        /// A regular expression, written `#"..."`: its text as it stands.
        case pattern(String)
        case list([Form])

        var description: String {
            switch self {
            case .symbol(let name): return name
            case .string(let text): return "\"\(text)\""
            case .pattern(let text): return "#\"\(text)\""
            case .list(let items): return "(" + items.map(\.description).joined(separator: " ") + ")"
            }
        }
    }

    private struct Reader {
        private let scalars: [Unicode.Scalar]
        private var position = 0

        init(_ text: String) { scalars = Array(text.unicodeScalars) }

        mutating func forms() throws -> [Form] {
            var forms: [Form] = []
            while true {
                skipBlank()
                guard position < scalars.count else { return forms }
                forms.append(try form())
            }
        }

        private mutating func skipBlank() {
            while position < scalars.count {
                let scalar = scalars[position]
                if scalar == ";" {
                    while position < scalars.count, scalars[position] != "\n" { position += 1 }
                } else if scalar.properties.isWhitespace {
                    position += 1
                } else {
                    return
                }
            }
        }

        private mutating func form() throws -> Form {
            let scalar = scalars[position]
            if scalar == "(" {
                position += 1
                var items: [Form] = []
                while true {
                    skipBlank()
                    guard position < scalars.count else {
                        throw SandboxProfileError(message: "sandbox profile: a form is not closed: (\(items.map(\.description).joined(separator: " "))")
                    }
                    if scalars[position] == ")" {
                        position += 1
                        return .list(items)
                    }
                    items.append(try form())
                }
            }
            if scalar == ")" {
                throw SandboxProfileError(message: "sandbox profile: a \")\" closes nothing")
            }
            if scalar == "#", position + 1 < scalars.count, scalars[position + 1] == "\"" {
                // A regular expression: a backslash is the expression's own,
                // and keeps the character after it from ending the text.
                position += 2
                var text = String.UnicodeScalarView()
                while position < scalars.count, scalars[position] != "\"" {
                    if scalars[position] == "\\", position + 1 < scalars.count {
                        text.append(scalars[position])
                        position += 1
                    }
                    text.append(scalars[position])
                    position += 1
                }
                guard position < scalars.count else {
                    throw SandboxProfileError(message: "sandbox profile: a regular expression is not closed: #\"\(String(text))")
                }
                position += 1
                return .pattern(String(text))
            }
            if scalar == "\"" {
                position += 1
                var text = String.UnicodeScalarView()
                while position < scalars.count, scalars[position] != "\"" {
                    if scalars[position] == "\\", position + 1 < scalars.count { position += 1 }
                    text.append(scalars[position])
                    position += 1
                }
                guard position < scalars.count else {
                    throw SandboxProfileError(message: "sandbox profile: a string is not closed: \"\(String(text))")
                }
                position += 1
                return .string(String(text))
            }
            var name = String.UnicodeScalarView()
            while position < scalars.count {
                let next = scalars[position]
                if next == "(" || next == ")" || next == "\"" || next == ";" || next.properties.isWhitespace { break }
                name.append(next)
                position += 1
            }
            return .symbol(String(name))
        }
    }
}
