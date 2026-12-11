import Foundation
import WSUPlatform

// The automation channel's protocol (Docs/automation.md): one JSON object per
// line in, one JSON object per line out. This file reads requests and writes
// replies; it calls nothing of the bridge's, so it is tested on its own.

/// Which of a window's pointer phases a `pointer` command plays.
public enum AutomationPointerPhase: String, Equatable, Sendable {
    case down, move, up, leave
}

/// Which of a key's phases a `key` command plays.
public enum AutomationKeyPhase: String, Equatable, Sendable {
    /// Down, the characters it types, up.
    case press, down, up
}

/// A key as a command names it.
public enum AutomationKey: Equatable, Sendable {
    /// A Windows virtual-key code.
    case virtualKey(UInt32)
    /// A character, found on the keyboard layout when the command runs: the
    /// key that types it, with the Shift, Control or Alt it needs.
    case character(Character)
}

/// What one request asks for. `window` is the identifier `windows` reports;
/// nil is the app's active window, or its first visible one. Points are in
/// the window's content coordinates, in points.
public enum AutomationCommand: Equatable, Sendable {
    case windows
    case pointer(AutomationPointerPhase, window: Int?, point: CGPoint, button: PointerButtons, modifiers: Modifiers)
    case click(window: Int?, point: CGPoint, button: PointerButtons, modifiers: Modifiers, count: Int)
    /// A press at `from`, `steps` moves to `to`, `interval` seconds apart, and the release there.
    case drag(window: Int?, from: CGPoint, to: CGPoint, steps: Int, interval: Double, button: PointerButtons,
              modifiers: Modifiers)
    /// Another app's drag of `text` and of the files at `files` (paths): it
    /// comes into the window at `from`, makes `steps` moves to `to` and is
    /// dropped there.
    case drop(window: Int?, from: CGPoint, to: CGPoint, steps: Int, text: String?, files: [String])
    case scroll(window: Int?, point: CGPoint, delta: CGSize, isPrecise: Bool, modifiers: Modifiers)
    /// A pinch to `scale` in `steps` equal factors, then its end.
    case magnify(window: Int?, point: CGPoint, scale: Double, steps: Int, modifiers: Modifiers)
    case key(window: Int?, key: AutomationKey, phase: AutomationKeyPhase, modifiers: Modifiers)
    case type(window: Int?, text: String)
    case elementAt(window: Int?, point: CGPoint)
    /// Until the app's loop has drained and stayed quiet for `quiet`
    /// seconds, or `timeout` seconds pass.
    case idle(timeout: Double, quiet: Double)
    case wait(seconds: Double)
}

/// A request that could not be read, or a command that could not be done.
public struct AutomationProtocolError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// A JSON value as the protocol reads it: Booleans apart from numbers.
public enum AutomationJSON: Equatable, Sendable, Decodable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AutomationJSON])
    case object([String: AutomationJSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([AutomationJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: AutomationJSON].self))
        }
    }

    /// The value as JSONSerialization writes it.
    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return value
        case .string(let value): return value
        case .array(let values): return values.map(\.foundationValue)
        case .object(let fields): return fields.mapValues(\.foundationValue)
        }
    }
}

public enum AutomationProtocol {
    /// The longest line read, in bytes. A longer one ends the connection.
    public static let maximumLineLength = 1 << 20

    /// Most moves a drag or steps a pinch may ask for.
    public static let maximumSteps = 1000

    // MARK: Reading

    /// Reads one line: its "id", given back in the reply (nil when the line
    /// had none or was no object), and its command or what is wrong with it.
    public static func parse(_ line: String) -> (id: AutomationJSON?, result: Result<AutomationCommand, AutomationProtocolError>) {
        guard let data = line.data(using: .utf8),
              let value = try? JSONDecoder().decode(AutomationJSON.self, from: data),
              case .object(let fields) = value else {
            return (nil, .failure(AutomationProtocolError("a request is one JSON object on one line")))
        }
        let id = fields["id"]
        do {
            return (id, .success(try command(fields)))
        } catch let error as AutomationProtocolError {
            return (id, .failure(error))
        } catch {
            return (id, .failure(AutomationProtocolError(String(describing: error))))
        }
    }

    typealias Fields = [String: AutomationJSON]

    static func command(_ f: Fields) throws -> AutomationCommand {
        guard case .string(let name)? = f["cmd"] else { throw AutomationProtocolError("\"cmd\" is missing or not a string") }
        let window = try integer(f, "window")
        switch name {
        case "windows":
            return .windows
        case "pointer":
            guard case .string(let raw)? = f["phase"], let phase = AutomationPointerPhase(rawValue: raw) else {
                throw AutomationProtocolError("\"phase\" must be one of down, move, up, leave")
            }
            let point = phase == .leave ? CGPoint.zero : try self.point(f)
            return .pointer(phase, window: window, point: point, button: try button(f), modifiers: try modifiers(f))
        case "click":
            let count = try integer(f, "count") ?? 1
            guard (1...4).contains(count) else { throw AutomationProtocolError("\"count\" must be 1 to 4") }
            return .click(window: window, point: try point(f), button: try button(f), modifiers: try modifiers(f),
                          count: count)
        case "drag":
            let steps = try integer(f, "steps") ?? 10
            guard (1...maximumSteps).contains(steps) else {
                throw AutomationProtocolError("\"steps\" must be 1 to \(maximumSteps)")
            }
            let interval = try number(f, "interval") ?? 16
            guard (0...1000).contains(interval) else {
                throw AutomationProtocolError("\"interval\" must be 0 to 1000 milliseconds")
            }
            return .drag(window: window, from: try pair(f, "from"), to: try pair(f, "to"), steps: steps,
                         interval: interval / 1000, button: try button(f), modifiers: try modifiers(f))
        case "drop":
            let steps = try integer(f, "steps") ?? 4
            guard (1...maximumSteps).contains(steps) else {
                throw AutomationProtocolError("\"steps\" must be 1 to \(maximumSteps)")
            }
            var text: String?
            switch f["text"] {
            case nil, .null?: break
            case .string(let value)?: text = value
            default: throw AutomationProtocolError("\"text\" must be a string")
            }
            var files: [String] = []
            switch f["files"] {
            case nil, .null?: break
            case .array(let list)?:
                files = try list.map {
                    guard case .string(let path) = $0, !path.isEmpty else {
                        throw AutomationProtocolError("\"files\" must be a list of paths")
                    }
                    return path
                }
            default: throw AutomationProtocolError("\"files\" must be a list of paths")
            }
            guard text != nil || !files.isEmpty else {
                throw AutomationProtocolError("a drop needs \"text\" or \"files\"")
            }
            let to = try point(f)
            let from = f["from"] == nil ? to : try pair(f, "from")
            return .drop(window: window, from: from, to: to, steps: steps, text: text, files: files)
        case "scroll":
            let dx = try number(f, "dx") ?? 0
            let dy = try number(f, "dy") ?? 0
            let precise = try boolean(f, "precise") ?? false
            return .scroll(window: window, point: try point(f), delta: CGSize(width: dx, height: dy), isPrecise: precise,
                           modifiers: try modifiers(f))
        case "magnify":
            guard let scale = try number(f, "scale"), scale > 0 else {
                throw AutomationProtocolError("\"scale\" must be a number above 0")
            }
            let steps = try integer(f, "steps") ?? 1
            guard (1...maximumSteps).contains(steps) else {
                throw AutomationProtocolError("\"steps\" must be 1 to \(maximumSteps)")
            }
            return .magnify(window: window, point: try point(f), scale: scale, steps: steps, modifiers: try modifiers(f))
        case "key":
            var phase = AutomationKeyPhase.press
            if let raw = f["phase"], raw != .null {
                guard case .string(let text) = raw, let value = AutomationKeyPhase(rawValue: text) else {
                    throw AutomationProtocolError("\"phase\" must be one of press, down, up")
                }
                phase = value
            }
            return .key(window: window, key: try key(f["key"]), phase: phase, modifiers: try modifiers(f))
        case "type":
            guard case .string(let text)? = f["text"], !text.isEmpty else {
                throw AutomationProtocolError("\"text\" must be a string that is not empty")
            }
            return .type(window: window, text: text)
        case "at":
            return .elementAt(window: window, point: try point(f))
        case "idle":
            let timeout = try number(f, "timeout") ?? 10_000
            let quiet = try number(f, "quiet") ?? 100
            guard (0...600_000).contains(timeout), (0...60_000).contains(quiet) else {
                throw AutomationProtocolError("\"timeout\" must be 0 to 600000 and \"quiet\" 0 to 60000 milliseconds")
            }
            return .idle(timeout: timeout / 1000, quiet: quiet / 1000)
        case "wait":
            guard let ms = try number(f, "ms"), (0...600_000).contains(ms) else {
                throw AutomationProtocolError("\"ms\" must be 0 to 600000")
            }
            return .wait(seconds: ms / 1000)
        default:
            throw AutomationProtocolError("unknown command \"\(name)\"; the commands are windows, pointer, click, drag, drop, "
                + "scroll, magnify, key, type, at, idle and wait")
        }
    }

    // MARK: Fields

    static func number(_ f: Fields, _ name: String) throws -> Double? {
        switch f[name] {
        case nil, .null?: return nil
        case .number(let value)? where value.isFinite: return value
        default: throw AutomationProtocolError("\"\(name)\" must be a number")
        }
    }

    static func integer(_ f: Fields, _ name: String) throws -> Int? {
        guard let value = try number(f, name) else { return nil }
        guard value == value.rounded(), abs(value) < 1e9 else {
            throw AutomationProtocolError("\"\(name)\" must be a whole number")
        }
        return Int(value)
    }

    static func boolean(_ f: Fields, _ name: String) throws -> Bool? {
        switch f[name] {
        case nil, .null?: return nil
        case .bool(let value)?: return value
        default: throw AutomationProtocolError("\"\(name)\" must be true or false")
        }
    }

    static func point(_ f: Fields) throws -> CGPoint {
        guard let x = try number(f, "x"), let y = try number(f, "y") else {
            throw AutomationProtocolError("\"x\" and \"y\" are needed: a point in the window's content, in points")
        }
        return CGPoint(x: x, y: y)
    }

    static func pair(_ f: Fields, _ name: String) throws -> CGPoint {
        guard case .array(let list)? = f[name], list.count == 2,
              case .number(let x) = list[0], case .number(let y) = list[1], x.isFinite, y.isFinite else {
            throw AutomationProtocolError("\"\(name)\" must be [x, y]")
        }
        return CGPoint(x: x, y: y)
    }

    static func button(_ f: Fields) throws -> PointerButtons {
        switch f["button"] {
        case nil, .null?: return .primary
        case .string(let name)?:
            if let button = buttonNames[name.lowercased()] { return button }
        default: break
        }
        throw AutomationProtocolError("\"button\" must be one of primary, secondary, middle (or left, right)")
    }

    static let buttonNames: [String: PointerButtons] = [
        "primary": .primary, "left": .primary, "secondary": .secondary, "right": .secondary, "middle": .middle,
    ]

    static let modifierNames: [String: Modifiers] = [
        "shift": .shift, "control": .control, "ctrl": .control, "alt": .alt, "option": .alt,
        "windows": .windows, "win": .windows, "capslock": .capsLock,
    ]

    /// A list of names, or one name.
    static func modifiers(_ f: Fields) throws -> Modifiers {
        let names: [AutomationJSON]
        switch f["modifiers"] {
        case nil, .null?: return []
        case .array(let list)?: names = list
        case let value?: names = [value]
        }
        var result: Modifiers = []
        for entry in names {
            guard case .string(let name) = entry, let modifier = modifierNames[name.lowercased()] else {
                throw AutomationProtocolError("\"modifiers\" lists shift, control, alt, windows or capslock")
            }
            result.insert(modifier)
        }
        return result
    }

    // MARK: Keys

    /// Names of keys, as Windows' virtual keys.
    static let keyNames: [String: UInt32] = {
        var names: [String: UInt32] = [
            "return": 0x0D, "enter": 0x0D, "escape": 0x1B, "esc": 0x1B, "tab": 0x09, "space": 0x20,
            "backspace": 0x08, "delete": 0x2E, "forwarddelete": 0x2E, "insert": 0x2D,
            "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22,
            "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28,
            "shift": 0x10, "control": 0x11, "ctrl": 0x11, "alt": 0x12, "option": 0x12,
            "windows": 0x5B, "capslock": 0x14, "menu": 0x5D, "apps": 0x5D,
        ]
        for n in 1...24 { names["f\(n)"] = 0x6F + UInt32(n) }
        return names
    }()

    /// A name from `keyNames`, a letter or digit (the key that types it,
    /// whatever its case), another single character, or a virtual-key code
    /// as a number.
    static func key(_ value: AutomationJSON?) throws -> AutomationKey {
        switch value {
        case .number(let code)?:
            guard code == code.rounded(), (1...254).contains(code) else {
                throw AutomationProtocolError("a virtual-key code is 1 to 254")
            }
            return .virtualKey(UInt32(code))
        case .string(let name)? where !name.isEmpty:
            if let code = keyNames[name.lowercased()] { return .virtualKey(code) }
            guard name.count == 1, let character = name.first else {
                throw AutomationProtocolError("unknown key \"\(name)\"")
            }
            if let ascii = character.asciiValue {
                if (0x61...0x7A).contains(ascii) { return .virtualKey(UInt32(ascii) - 0x20) }
                if (0x41...0x5A).contains(ascii) || (0x30...0x39).contains(ascii) { return .virtualKey(UInt32(ascii)) }
            }
            return .character(character)
        default:
            throw AutomationProtocolError("\"key\" must be a key's name, one character, or a virtual-key code")
        }
    }

    // MARK: Writing

    /// The reply to a request: `fields`, with "ok" true and the request's "id".
    public static func reply(id: AutomationJSON?, _ fields: [String: Any]) -> String {
        var object = fields
        object["ok"] = true
        if let id { object["id"] = id.foundationValue }
        return encode(object)
    }

    /// A failure's reply: "ok" false and the reason in "error".
    public static func failure(id: AutomationJSON?, _ message: String) -> String {
        var object: [String: Any] = ["ok": false, "error": message]
        if let id { object["id"] = id.foundationValue }
        return encode(object)
    }

    /// One line of JSON, keys sorted. Numbers that are not finite become null.
    static func encode(_ object: [String: Any]) -> String {
        let clean = sanitized(object)
        guard JSONSerialization.isValidJSONObject(clean),
              let data = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"the reply could not be written as JSON\",\"ok\":false}"
        }
        return text
    }

    private static func sanitized(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            return dictionary.mapValues(sanitized)
        case let list as [Any]:
            return list.map(sanitized)
        case let number as Double:
            return number.isFinite ? number : NSNull()
        default:
            return value
        }
    }

    /// A rectangle as [x, y, width, height].
    static func rect(_ r: CGRect) -> [Double] {
        [Double(r.origin.x), Double(r.origin.y), Double(r.size.width), Double(r.size.height)]
    }
}
