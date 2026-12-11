import CWSUBridge
import Foundation
import WinSDK
import WSUPlatform

// The automation channel (Docs/automation.md): a tool drives the app's own
// windows from inside the app's process, through a named pipe that is open
// only when the environment variable WSU_AUTOMATION names it.
//
// Every command acts through the bridge's own handling of windows of this
// process, found in the platform's list of them (`openWindows`): its pointer,
// wheel, pinch and key paths, entered through its test-only exports, which
// feed them as WinUI's events would, and its drag-and-drop path, which a
// drop enters as another app's drag. Nothing moves the real pointer, sends
// real keys, takes the foreground or touches another process. Commands run
// on the main actor, between the app's own events; waiting (`idle`, `wait`,
// the pauses of a drag) happens on the pipe's thread, so the app runs on
// meanwhile.

/// Counts the times the app's loop was about to wait (the bridge's
/// `will_wait`), for `idle`.
public final class AutomationLoopWatch: @unchecked Sendable {
    private let condition = NSCondition()
    private var turns: UInt64 = 0

    /// The loop is about to wait. Called on the UI thread.
    public func loopWillWait() {
        condition.lock()
        turns &+= 1
        condition.broadcast()
        condition.unlock()
    }

    var count: UInt64 {
        condition.lock()
        defer { condition.unlock() }
        return turns
    }

    /// True once the loop has been about to wait after `mark` and has then
    /// stayed so, with nothing reaching the app, for `quiet` seconds; false
    /// when `deadline` comes first.
    func waitUntilQuiet(after mark: UInt64, quiet: Double, deadline: Date) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while turns <= mark {
            if !condition.wait(until: deadline) { return false }
        }
        while true {
            let seen = turns
            let end = Date().addingTimeInterval(quiet)
            if end > deadline { return false }
            while turns == seen, condition.wait(until: end) {}
            if turns == seen { return true }
        }
    }
}

/// A reply's fields, carried from the main actor to the pipe's thread.
private final class ReplyBox: @unchecked Sendable {
    var fields: [String: Any] = [:]
    var error: String?
}

@MainActor
public final class AutomationChannel {
    /// Names the pipe: `\\.\pipe\<name>`.
    public nonisolated static let environmentVariable = "WSU_AUTOMATION"
    /// Watched by `idle`. Fed by the platform while a channel opened at launch.
    public nonisolated static let loop = AutomationLoopWatch()
    /// The channel open in this process.
    public private(set) static var current: AutomationChannel?

    public let platform: BridgePlatform
    public private(set) var pipe: AutomationPipe?
    private var windowIDs: [ObjectIdentifier: Int] = [:]
    private var nextWindowID = 1

    /// A stock control the channel's press is on: WinUI operates a stock
    /// control only from real input, so the channel operates it through the
    /// bridge's own handling of the control.
    private struct StockPress {
        weak var window: BridgeWindow?
        let control: BridgeControl
        let isSlider: Bool
    }
    private var stockPress: StockPress?

    private init(platform: BridgePlatform) {
        self.platform = platform
    }

    // MARK: Opening

    /// Opens the channel when WSU_AUTOMATION names a pipe, and takes the
    /// variable out of this process's environment, so that no child
    /// inherits it. Called once by `BridgePlatform.run`, before the loop
    /// starts. A name that is not plain, or a pipe that cannot be made (a
    /// pipe of that name exists already), is reported on standard error,
    /// and the app goes on without automation. Without the variable,
    /// nothing is made and nil is returned.
    static func openIfAsked(platform: BridgePlatform) -> AutomationChannel? {
        let name = environmentVariable.withCString(encodedAs: UTF16.self) { variable -> String? in
            let length = GetEnvironmentVariableW(variable, nil, 0)
            guard length > 0 else { return nil }
            var buffer = [WCHAR](repeating: 0, count: Int(length))
            let written = GetEnvironmentVariableW(variable, &buffer, length)
            guard written > 0, written < length else { return nil }
            SetEnvironmentVariableW(variable, nil)
            return String(decoding: buffer[0..<Int(written)], as: UTF16.self)
        }
        guard let name else { return nil }
        do {
            return try open(name: name, platform: platform)
        } catch {
            FileHandle.standardError.write(Data(("WinSwiftUI: \(environmentVariable)=\(name): the automation channel "
                + "is not open: \(error). The app goes on without it.\n").utf8))
            return nil
        }
    }

    /// Opens the channel on `\\.\pipe\<name>` (AutomationPipe states how it
    /// is protected). Throws when the name is not plain or the pipe cannot
    /// be made, or a channel is open already.
    public static func open(name: String, platform: BridgePlatform) throws -> AutomationChannel {
        guard current == nil else {
            throw AutomationPipeError(message: "an automation channel is open already", code: 0)
        }
        let channel = AutomationChannel(platform: platform)
        let pipe = try AutomationPipe(name: name) { [channel] line in channel.handle(line) }
        channel.pipe = pipe
        current = channel
        pipe.start()
        return channel
    }

    /// Closes the pipe; a client being served is disconnected.
    public func close() {
        pipe?.stop()
        pipe = nil
        if Self.current === self { Self.current = nil }
    }

    // MARK: On the pipe's thread

    /// One line in, one line out.
    nonisolated func handle(_ line: String) -> String {
        let (id, result) = AutomationProtocol.parse(line)
        switch result {
        case .failure(let error):
            return AutomationProtocol.failure(id: id, error.message)
        case .success(let command):
            do {
                return AutomationProtocol.reply(id: id, try perform(command))
            } catch let error as AutomationProtocolError {
                return AutomationProtocol.failure(id: id, error.message)
            } catch {
                return AutomationProtocol.failure(id: id, String(describing: error))
            }
        }
    }

    /// Runs `body` on the main actor, between the app's events, and waits
    /// for it.
    private nonisolated func onMain(_ body: @escaping @MainActor @Sendable (AutomationChannel) throws -> [String: Any])
        throws -> [String: Any] {
        let box = ReplyBox()
        let finished = DispatchSemaphore(value: 0)
        platform.post { [self] in
            do {
                box.fields = try body(self)
            } catch let error as AutomationProtocolError {
                box.error = error.message
            } catch {
                box.error = String(describing: error)
            }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 30) == .success else {
            throw AutomationProtocolError("the app's main thread did not take the command within 30 s")
        }
        if let error = box.error { throw AutomationProtocolError(error) }
        return box.fields
    }

    private nonisolated func perform(_ command: AutomationCommand) throws -> [String: Any] {
        switch command {
        case .wait(let seconds):
            Thread.sleep(forTimeInterval: seconds)
            return ["waited": seconds * 1000]
        case .idle(let timeout, let quiet):
            let started = Date()
            // Counted on the main actor, between the app's events: a
            // `will_wait` after this is the loop having drained what came
            // before it.
            let mark = try onMain { _ in ["mark": Self.loop.count] }["mark"] as? UInt64 ?? 0
            let idle = Self.loop.waitUntilQuiet(after: mark, quiet: quiet, deadline: started.addingTimeInterval(timeout))
            return ["idle": idle, "waited": (Date().timeIntervalSince(started) * 1000).rounded()]
        case let .drag(window, from, to, steps, interval, button, modifiers):
            var fields = try onMain {
                try $0.pointer(.down, window: window, point: from, button: button, modifiers: modifiers)
            }
            for step in 1...steps {
                Thread.sleep(forTimeInterval: interval)
                let t = Double(step) / Double(steps)
                let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                _ = try onMain {
                    try $0.pointer(.move, window: window, point: point, button: button, modifiers: modifiers)
                }
            }
            Thread.sleep(forTimeInterval: interval)
            let end = try onMain {
                try $0.pointer(.up, window: window, point: to, button: button, modifiers: modifiers)
            }
            fields["end"] = end["target"]
            return fields
        case let .drop(window, from, to, steps, text, files):
            _ = try onMain { try $0.dragIn(window: window, at: from, text: text, files: files) }
            var fields: [String: Any] = [:]
            for step in 1...steps {
                Thread.sleep(forTimeInterval: 0.016)
                let t = Double(step) / Double(steps)
                let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                fields = try onMain { try $0.dragOver(window: window, at: point) }
            }
            Thread.sleep(forTimeInterval: 0.016)
            _ = try onMain { try $0.dragOver(window: window, at: to, drops: true) }
            return fields
        case let .magnify(window, point, scale, steps, modifiers):
            let factor = pow(scale, 1 / Double(steps))
            var fields: [String: Any] = [:]
            for step in 1...steps {
                if step > 1 { Thread.sleep(forTimeInterval: 0.016) }
                fields = try onMain {
                    try $0.magnify(window: window, point: point, factor: factor, ends: step == steps, modifiers: modifiers)
                }
            }
            return fields
        default:
            return try onMain { try $0.execute(command) }
        }
    }

    // MARK: On the main actor

    private func execute(_ command: AutomationCommand) throws -> [String: Any] {
        switch command {
        case .windows:
            return ["windows": platform.openWindows.filter { !$0.isClosed }.map { describe($0) }]
        case let .pointer(phase, window, point, button, modifiers):
            return try pointer(phase, window: window, point: point, button: button, modifiers: modifiers)
        case let .click(window, point, button, modifiers, count):
            var fields: [String: Any] = [:]
            // One turn of the loop: the presses come within the double-click
            // time, at one point, and the bridge counts them as one click,
            // then a double click, and so on.
            for _ in 0..<count {
                fields = try pointer(.down, window: window, point: point, button: button, modifiers: modifiers)
                _ = try pointer(.up, window: window, point: point, button: button, modifiers: modifiers)
            }
            return fields
        case let .scroll(window, point, delta, isPrecise, modifiers):
            let w = try self.window(window)
            let target = w.element(at: point)
            try holding(modifiers) {
                if isPrecise {
                    try Testing.check("wsu_testing_scroll", Testing.scroll()(w.handle, WSUPoint(point), Double(delta.width),
                                                                             Double(delta.height), true))
                } else {
                    try Testing.check("wsu_testing_wheel", Testing.wheel()(w.handle, WSUPoint(point), Double(delta.width),
                                                                           Double(delta.height)))
                }
            }
            return ["target": describe(target, in: w)]
        case let .key(window, key, phase, modifiers):
            let w = try self.window(window)
            let (code, needed) = try virtualKey(key)
            try press(code, phase: phase, in: w, modifiers: modifiers.union(needed))
            return ["focused": describe(w.focusedElement, in: w)]
        case let .type(window, text):
            let w = try self.window(window)
            for character in text {
                if let (code, needed) = typingKey(character) {
                    try press(code, phase: .press, in: w, modifiers: needed)
                } else {
                    try holding([]) {
                        try String(character).withCString {
                            try Testing.check("wsu_testing_type", Testing.type()(w.handle, $0))
                        }
                    }
                }
            }
            return ["focused": describe(w.focusedElement, in: w)]
        case let .elementAt(window, point):
            let w = try self.window(window)
            return ["element": describe(w.element(at: point), in: w)]
        case .drag, .drop, .magnify, .idle, .wait:
            throw AutomationProtocolError("internal: \(command) runs on the pipe's thread")
        }
    }

    // MARK: Windows

    private func identifier(of window: BridgeWindow) -> Int {
        let key = ObjectIdentifier(window)
        if let id = windowIDs[key] { return id }
        let id = nextWindowID
        nextWindowID += 1
        windowIDs[key] = id
        return id
    }

    /// The window `id` names, or the active window, or the first visible one.
    private func window(_ id: Int?) throws -> BridgeWindow {
        let open = platform.openWindows.filter { !$0.isClosed }
        // Identifiers of windows that closed are not given again.
        let live = Set(open.map(ObjectIdentifier.init))
        windowIDs = windowIDs.filter { live.contains($0.key) }
        if let id {
            guard let window = open.first(where: { identifier(of: $0) == id }) else {
                throw AutomationProtocolError("the app has no open window \(id); `windows` lists them")
            }
            return window
        }
        if let window = open.first(where: { $0.isVisible && $0.isActive }) ?? open.first(where: { $0.isVisible }) {
            return window
        }
        throw AutomationProtocolError("the app shows no window")
    }

    private func describe(_ window: BridgeWindow) -> [String: Any] {
        let frame = window.frame
        let insets = window.contentInsets
        let scale = window.scale
        let content = window.contentSize
        return [
            "window": identifier(of: window),
            "title": window.title,
            "frame": AutomationProtocol.rect(frame),
            "content": [Double(content.width), Double(content.height)],
            "insets": ["top": insets.top, "leading": insets.leading, "bottom": insets.bottom, "trailing": insets.trailing],
            "scale": scale,
            // The content area's top-left on screen, in pixels: where a point
            // in content coordinates is, times `scale`, from there.
            "contentOrigin": [(Double(frame.origin.x) + insets.leading) * scale, (Double(frame.origin.y) + insets.top) * scale],
            "visible": window.isVisible,
            "active": window.isActive,
            "minimized": window.isMinimized,
            "focused": describe(window.focusedElement, in: window),
        ]
    }

    // MARK: Elements

    private static func kindName(_ kind: ElementKind) -> String {
        switch kind {
        case .container: return "container"
        case .text: return "text"
        case .shape: return "shape"
        case .image: return "image"
        case .canvas: return "canvas"
        case .swapChain: return "swapChain"
        case .scroll: return "scroll"
        case .control: return "control"
        }
    }

    /// An element as the tool aims by it: its kind, accessibility, and its
    /// frame in the window's content coordinates.
    private func describe(_ element: (any PlatformElement)?, in window: BridgeWindow) -> Any {
        guard let element else { return NSNull() }
        var fields: [String: Any] = ["kind": Self.kindName(element.kind)]
        let origin = element.convertToWindow(.zero)
        fields["frame"] = AutomationProtocol.rect(CGRect(origin: origin, size: element.frame.size))
        fields["enabled"] = element.isEnabled
        if element === window.root { fields["root"] = true }
        let accessibility = element.accessibility
        if accessibility.role != .none { fields["role"] = String(describing: accessibility.role) }
        if let label = accessibility.label { fields["label"] = label }
        if let identifier = accessibility.identifier { fields["identifier"] = identifier }
        if let value = accessibility.value { fields["accessibilityValue"] = value }
        if case .control(let kind) = element.kind {
            fields["control"] = String(describing: kind)
            if let field = element as? BridgeField {
                if kind != .secureField { fields["text"] = field.text }
            } else if let control = element as? BridgeControl {
                fields["title"] = control.title
                switch kind {
                case .toggle, .checkBox, .slider, .radioButton, .toggleButton, .stepper, .progress, .picker, .segmented:
                    fields["value"] = control.value
                default:
                    break
                }
            }
        }
        return fields
    }

    // MARK: Pointer

    /// The modifier keys the bridge reads as held while `body` runs: exactly
    /// these, whatever the keyboard holds.
    private func holding(_ modifiers: Modifiers, _ body: () throws -> Void) throws {
        let hold = try Testing.modifiers()
        hold(Int32(bitPattern: modifiers.rawValue))
        defer { hold(-1) }
        try body()
    }

    private func pointer(_ phase: AutomationPointerPhase, window id: Int?, point: CGPoint, button: PointerButtons,
                         modifiers: Modifiers) throws -> [String: Any] {
        let w = try window(id)
        let send = try Testing.pointer()
        let target = phase == .leave ? nil : w.element(at: point)
        let described = describe(target, in: w)
        try holding(modifiers) {
            switch phase {
            case .down:
                try Testing.check("wsu_testing_pointer", send(w.handle, 0, WSUPoint(point), button.rawValue))
                if button == .primary, let control = target as? BridgeControl, control.isEnabled {
                    switch control.controlKind {
                    case .slider:
                        stockPress = StockPress(window: w, control: control, isSlider: true)
                        try slide(control, to: point)
                    case .button, .toggle, .checkBox, .radioButton, .toggleButton:
                        stockPress = StockPress(window: w, control: control, isSlider: false)
                    default:
                        break
                    }
                }
            case .move:
                try Testing.check("wsu_testing_pointer", send(w.handle, 1, WSUPoint(point), 0))
                if let press = stockPress, press.window === w, press.isSlider { try slide(press.control, to: point) }
            case .up:
                let press = stockPress.flatMap { $0.window === w && button == .primary ? $0 : nil }
                if let press, press.isSlider { try slide(press.control, to: point) }
                try Testing.check("wsu_testing_pointer", send(w.handle, 2, WSUPoint(point), button.rawValue))
                if let press {
                    stockPress = nil
                    if press.isSlider {
                        try Testing.check("wsu_testing_control", Testing.control()(press.control.handle, 6, 0))
                    } else if CGRect(origin: press.control.convertToWindow(.zero), size: press.control.frame.size)
                                .contains(point), press.control.isEnabled {
                        // A click released inside: the control's own response, through its automation pattern.
                        try Testing.check("wsu_testing_control", Testing.control()(press.control.handle, 0, 0))
                    }
                }
            case .leave:
                try Testing.check("wsu_testing_pointer", send(w.handle, 3, WSUPoint(point), 0))
            }
        }
        return ["target": described]
    }

    /// A stock slider under the pressed pointer takes the value under it.
    private func slide(_ control: BridgeControl, to point: CGPoint) throws {
        let x = Double(point.x - control.convertToWindow(.zero).x)
        try Testing.check("wsu_testing_control", Testing.control()(control.handle, 5, x))
    }

    private func magnify(window id: Int?, point: CGPoint, factor: Double, ends: Bool, modifiers: Modifiers) throws
        -> [String: Any] {
        let w = try window(id)
        let pinch = try Testing.magnify()
        try holding(modifiers) {
            try Testing.check("wsu_testing_magnify", pinch(w.handle, WSUPoint(point), factor, 1))
            if ends { try Testing.check("wsu_testing_magnify", pinch(w.handle, WSUPoint(point), 1, 2)) }
        }
        return ["target": describe(w.element(at: point), in: w)]
    }

    // MARK: Drops

    /// What another app's drag allows, as Explorer's drag of a file does:
    /// copy, link and move.
    private static let droppedOperations: DragOperations = [.copy, .link, .move]

    /// Another app's drag of `text` and the files at `files` comes into the
    /// window at `point`: the text as text, the files as the bridge reads a
    /// drag of them from Explorer, file URLs one a line.
    private func dragIn(window id: Int?, at point: CGPoint, text: String?, files: [String]) throws -> [String: Any] {
        let w = try window(id)
        let send = try Testing.drag()
        var items: [(type: String, bytes: [UInt8])] = []
        if let text { items.append(("public.utf8-plain-text", Array(text.utf8))) }
        if !files.isEmpty {
            let urls = files.map { URL(fileURLWithPath: $0).absoluteString }
            items.append(("public.file-url", Array(urls.joined(separator: "\n").utf8)))
        }
        var types: [ContiguousArray<CChar>] = items.map { $0.type.utf8CString }
        var datas = items.map(\.bytes)
        let result: Int32 = types.withUnsafeMutableBufferPointer { types in
            datas.withUnsafeMutableBufferPointer { datas in
                var list: [WSUDataItem] = []
                for index in types.indices {
                    let type = types[index].withUnsafeBufferPointer { $0.baseAddress }
                    let bytes = datas[index].withUnsafeBufferPointer { $0.baseAddress }
                    list.append(WSUDataItem(type: type, bytes: bytes, length: datas[index].count))
                }
                return list.withUnsafeBufferPointer {
                    send(w.handle, 0, WSUPoint(point), $0.baseAddress, Int32($0.count), Self.droppedOperations.rawValue)
                }
            }
        }
        return try dragReply(result, at: point, in: w)
    }

    /// The drag moves to `point`, or is dropped there. A drop of another
    /// app's data completes once the bridge has read it, a turn or two later.
    private func dragOver(window id: Int?, at point: CGPoint, drops: Bool = false) throws -> [String: Any] {
        let w = try window(id)
        let result = try Testing.drag()(w.handle, drops ? 2 : 1, WSUPoint(point), nil, 0, 0)
        return try dragReply(result, at: point, in: w)
    }

    private func dragReply(_ result: Int32, at point: CGPoint, in w: BridgeWindow) throws -> [String: Any] {
        guard result >= 0 else {
            let detail = bridgeLastError()
            throw AutomationProtocolError("wsu_testing_drag failed (0x\(String(UInt32(bitPattern: result), radix: 16)))"
                + (detail.isEmpty ? "" : ": \(detail)"))
        }
        let operation = DragOperations(rawValue: UInt32(result))
        var names: [String] = []
        if operation.contains(.copy) { names.append("copy") }
        if operation.contains(.link) { names.append("link") }
        if operation.contains(.move) { names.append("move") }
        return ["operation": names, "target": describe(w.element(at: point), in: w)]
    }

    // MARK: Keys

    /// The key that types `character` on this thread's keyboard layout, with
    /// the modifiers it needs; nil when no key types it.
    private func typingKey(_ character: Character) -> (UInt32, Modifiers)? {
        if character == "\n" || character == "\r\n" { return (0x0D, []) }
        if character == "\t" { return (0x09, []) }
        let units = Array(String(character).utf16)
        guard units.count == 1 else { return nil }
        let scan = VkKeyScanExW(units[0], GetKeyboardLayout(0))
        guard scan != -1 else { return nil }
        let code = UInt32(UInt16(bitPattern: scan) & 0xFF)
        let shifts = (UInt16(bitPattern: scan) >> 8) & 0xFF
        // Shift, Control and Alt; beyond those (Hankaku and the rest), no key here types it.
        guard shifts & ~0x07 == 0 else { return nil }
        var modifiers: Modifiers = []
        if shifts & 1 != 0 { modifiers.insert(.shift) }
        if shifts & 2 != 0 { modifiers.insert(.control) }
        if shifts & 4 != 0 { modifiers.insert(.alt) }
        return (code, modifiers)
    }

    private func virtualKey(_ key: AutomationKey) throws -> (UInt32, Modifiers) {
        switch key {
        case .virtualKey(let code):
            return (code, [])
        case .character(let character):
            guard let found = typingKey(character) else {
                throw AutomationProtocolError("no key types \"\(character)\" on this keyboard layout; `type` types it")
            }
            return found
        }
    }

    private func press(_ code: UInt32, phase: AutomationKeyPhase, in window: BridgeWindow, modifiers: Modifiers) throws {
        let key = try Testing.key()
        let action: Int32 = switch phase {
        case .down: 0
        case .up: 1
        case .press: 2
        }
        try holding(modifiers) {
            try Testing.check("wsu_testing_key", key(window.handle, code, action))
        }
    }
}

// MARK: The bridge's test-only exports

/// The exports the channel enters the bridge's handling through. They are
/// not in the header, so not in the table: each is looked up by name, and
/// called through a type written from its definition in Bridge/src.
@MainActor
private enum Testing {
    typealias Pointer = @convention(c) (OpaquePointer?, Int32, WSUPoint, UInt32) -> Int32
    typealias Wheel = @convention(c) (OpaquePointer?, WSUPoint, Double, Double) -> Int32
    typealias Scroll = @convention(c) (OpaquePointer?, WSUPoint, Double, Double, Bool) -> Int32
    typealias Magnify = @convention(c) (OpaquePointer?, WSUPoint, Double, Int32) -> Int32
    typealias Key = @convention(c) (OpaquePointer?, UInt32, Int32) -> Int32
    typealias TypeText = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Int32
    typealias Control = @convention(c) (OpaquePointer?, Int32, Double) -> Int32
    typealias Modifiers = @convention(c) (Int32) -> Void
    typealias Drag = @convention(c) (OpaquePointer?, Int32, WSUPoint, UnsafePointer<WSUDataItem>?, Int32, UInt32) -> Int32

    private static func function<F>(_ name: String, as type: F.Type) throws -> F {
        guard let address = try BridgeLoader.shared().testingFunction(named: name) else {
            throw AutomationProtocolError("the loaded WSUBridge.dll has no \(name): it is older than this program")
        }
        return unsafeBitCast(address, to: type)
    }

    static func pointer() throws -> Pointer { try function("wsu_testing_pointer", as: Pointer.self) }
    static func wheel() throws -> Wheel { try function("wsu_testing_wheel", as: Wheel.self) }
    static func scroll() throws -> Scroll { try function("wsu_testing_scroll", as: Scroll.self) }
    static func magnify() throws -> Magnify { try function("wsu_testing_magnify", as: Magnify.self) }
    static func key() throws -> Key { try function("wsu_testing_key", as: Key.self) }
    static func type() throws -> TypeText { try function("wsu_testing_type", as: TypeText.self) }
    static func control() throws -> Control { try function("wsu_testing_control", as: Control.self) }
    static func modifiers() throws -> Modifiers { try function("wsu_testing_modifiers", as: Modifiers.self) }
    static func drag() throws -> Drag { try function("wsu_testing_drag", as: Drag.self) }

    /// Throws when an export reports a failure.
    static func check(_ name: String, _ status: Int32) throws {
        guard status != 0 else { return }
        let detail = bridgeLastError()
        throw AutomationProtocolError("\(name) failed (0x\(String(UInt32(bitPattern: status), radix: 16)))"
            + (detail.isEmpty ? "" : ": \(detail)"))
    }
}
