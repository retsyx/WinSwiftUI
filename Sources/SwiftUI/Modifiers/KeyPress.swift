import Foundation

/// A press of a key on a hardware keyboard, as an `onKeyPress` action
/// receives it.
public struct KeyPress: Sendable {
    /// The stages of a key press.
    public struct Phases: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// The user pressed the key down.
        public static let down = Phases(rawValue: 1 << 0)
        /// The user holds the key down, and it repeats.
        public static let `repeat` = Phases(rawValue: 1 << 1)
        /// The user let the key go.
        public static let up = Phases(rawValue: 1 << 2)
        public static let all: Phases = [.down, .repeat, .up]
    }

    /// What an action did with the press.
    public enum Result: Sendable {
        /// The action took the press, which goes no further.
        case handled
        /// The action let the press pass, and it goes on.
        case ignored
    }

    /// The stage of the press: one of `down`, `repeat` and `up`.
    public let phase: Phases
    /// The key pressed.
    public let key: KeyEquivalent
    /// The characters the key types, as if no modifier key applied.
    ///
    /// They are AppKit's `charactersIgnoringModifiers`, which Shift still
    /// changes. Apple does not say whether SwiftUI's differ.
    public let characters: String
    /// The modifier keys held with the key.
    public let modifiers: EventModifiers
}

extension KeyPress: CustomDebugStringConvertible {
    public var debugDescription: String {
        let phase = switch phase {
        case .down: "down"
        case .repeat: "repeat"
        case .up: "up"
        default: "\(phase.rawValue)"
        }
        return "KeyPress(phase: \(phase), key: \(key.character.debugDescription), "
            + "characters: \(characters.debugDescription), modifiers: \(modifiers.rawValue))"
    }
}

extension KeyPress.Phases: CustomDebugStringConvertible {
    public var debugDescription: String {
        let names: [(KeyPress.Phases, String)] = [(.down, "down"), (.repeat, "repeat"), (.up, "up")]
        return "[" + names.filter { contains($0.0) }.map(\.1).joined(separator: ", ") + "]"
    }
}

nonisolated extension View {
    /// Runs an action when the user presses a key while the view has focus,
    /// and again as the key repeats.
    public func onKeyPress(_ key: KeyEquivalent, action: @escaping () -> KeyPress.Result) -> some View {
        modifier(_KeyPressModifier(keys: .keys([key]), phases: [.down, .repeat], action: { _ in action() }))
    }

    /// Runs an action when the user presses a key while the view has focus,
    /// for the phases given.
    public func onKeyPress(
        _ key: KeyEquivalent, phases: KeyPress.Phases, action: @escaping (KeyPress) -> KeyPress.Result
    ) -> some View {
        modifier(_KeyPressModifier(keys: .keys([key]), phases: phases, action: action))
    }

    /// Runs an action when the user presses any of a set of keys while the
    /// view has focus.
    public func onKeyPress(
        keys: Set<KeyEquivalent>, phases: KeyPress.Phases = [.down, .repeat],
        action: @escaping (KeyPress) -> KeyPress.Result
    ) -> some View {
        modifier(_KeyPressModifier(keys: .keys(keys), phases: phases, action: action))
    }

    /// Runs an action when the user presses a key that types characters of a
    /// set while the view has focus.
    public func onKeyPress(
        characters: CharacterSet, phases: KeyPress.Phases = [.down, .repeat],
        action: @escaping (KeyPress) -> KeyPress.Result
    ) -> some View {
        modifier(_KeyPressModifier(keys: .characters(characters), phases: phases, action: action))
    }

    /// Runs an action when the user presses any key while the view has focus.
    public func onKeyPress(
        phases: KeyPress.Phases = [.down, .repeat], action: @escaping (KeyPress) -> KeyPress.Result
    ) -> some View {
        modifier(_KeyPressModifier(keys: .any, phases: phases, action: action))
    }
}

internal struct _KeyPressModifier: _PrimitiveModifier {
    enum Keys {
        case any
        case keys(Set<KeyEquivalent>)
        case characters(CharacterSet)

        /// Whether a press is one of these keys, whatever modifiers are held.
        func contain(_ press: KeyPress) -> Bool {
            switch self {
            case .any: return true
            case .keys(let keys): return keys.contains(press.key)
            case .characters(let characters): return press.characters.unicodeScalars.allSatisfy(characters.contains)
            }
        }
    }

    var keys: Keys
    var phases: KeyPress.Phases
    var action: (KeyPress) -> KeyPress.Result
}
