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
    private static let ignoredOperations: Set<String> = [
        "mach-lookup", "sysctl-read", "signal", "file-map-executable", "file-read-metadata",
    ]

    /// The one rule that narrows which is understood: no symbolic link may
    /// be created. It is in force wherever it stands in the profile; on a
    /// Mac a later rule that allowed the same would undo it.
    private static let symbolicLinkDenial = Form.list([
        .symbol("deny"), .symbol("file-write-create"), .list([.symbol("vnode-type"), .symbol("SYMLINK")]),
    ])

    /// The policy a profile states, or the reason it is refused.
    static func policy(profile: String, parameters: [String: String]) throws -> SandboxPolicy {
        var reader = Reader(profile)
        let forms = try reader.forms()
        var policy = SandboxPolicy()
        var hasVersion = false
        var deniesByDefault = false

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
                } else if form == symbolicLinkDenial {
                    policy.deniesSymbolicLinks = true
                } else {
                    // A rule that narrows what is allowed cannot be skipped.
                    throw SandboxProfileError(message: "sandbox profile: \(form) is not supported; the deny rules understood are (deny default) and \(symbolicLinkDenial)")
                }
            case "allow":
                try allow(Array(items.dropFirst()), form: form, parameters: parameters, into: &policy)
            default:
                throw SandboxProfileError(message: "sandbox profile: the form (\(head) ...) is not supported")
            }
        }
        guard hasVersion else { throw SandboxProfileError(message: "sandbox profile: (version 1) is missing") }
        guard deniesByDefault else {
            throw SandboxProfileError(message: "sandbox profile: (deny default) is missing; a profile that allows by default is refused")
        }
        return policy
    }

    private static func allow(
        _ items: [Form], form: Form, parameters: [String: String], into policy: inout SandboxPolicy
    ) throws {
        // The operations come first, then the filters that narrow them.
        var operations: [String] = []
        var filters: [Form] = []
        for item in items {
            if case .symbol(let name) = item, filters.isEmpty {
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
                    let (kind, text) = try pathFilter(filter, operation: operation, allowed: ["subpath", "literal"], parameters: parameters)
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
        case .symbol:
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
        case list([Form])

        var description: String {
            switch self {
            case .symbol(let name): return name
            case .string(let text): return "\"\(text)\""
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
