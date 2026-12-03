import Foundation
import WSUAppKit
import WSUPlatform

// An app's scenes as running windows.
//
// `App.main()` makes the app value, reads its scenes once into plain
// descriptions, starts AppKit's application, and opens windows from the
// descriptions: each is an `NSWindow` whose content view is an
// `NSHostingView`, as on macOS, so that an app which reaches the `NSWindow`
// behind its SwiftUI views finds a real one.

// MARK: - Describing scenes

/// One window-presenting scene of an app, with what its modifiers set.
@MainActor
internal struct _WindowSceneDescription {
    enum Kind { case windowGroup, window, settings }

    var kind: Kind
    var id: String?
    var title: Text?
    /// The view a window of the scene shows.
    var content: any View
    /// The type of value the scene's windows present, for a `WindowGroup`
    /// made with `for:`.
    var valueType: Any.Type?
    var defaultSize: CGSize?
    var defaultPosition: UnitPoint?
    var hidesTitleBar = false
    var resizability = WindowResizability.automatic
    var commands: [any Commands] = []
    var externalEvents: Set<String>?
    var keyboardShortcut: KeyboardShortcut?
}

/// Adds the window scenes of `scene` to `host`, evaluating bodies until
/// primitive scenes are reached.
@MainActor
internal func _collectScenes<S: Scene>(_ scene: S, into host: _SceneHost) {
    if let primitive = scene as? any _PrimitiveScene {
        primitive._update(host)
    } else {
        _collectScenes(scene.body, into: host)
    }
}

extension _TupleScene {
    @MainActor func _update(_ host: _SceneHost) {
        for child in _children { _collectScenes(child, into: host) }
    }
}

extension _OptionalScene {
    @MainActor func _update(_ host: _SceneHost) {
        if let scene { _collectScenes(scene, into: host) }
    }
}

/// A scene modifier's effect on the descriptions of the scenes it modifies.
@MainActor
internal protocol _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription)
}

extension _ModifiedScene {
    @MainActor func _update(_ host: _SceneHost) {
        let first = host.scenes.count
        _collectScenes(content, into: host)
        guard let modifier = modifier as? any _SceneModifier else {
            _unimplementedPrimitive(Modifier.self)
        }
        // A modifier that is already set by an inner one does not replace
        // it: the modifier nearest the scene wins, as for views.
        for index in first..<host.scenes.count { modifier.apply(to: &host.scenes[index]) }
    }
}

extension _DefaultSizeSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if scene.defaultSize == nil { scene.defaultSize = size }
    }
}

extension _DefaultPositionSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if scene.defaultPosition == nil { scene.defaultPosition = position }
    }
}

extension _WindowStyleSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if style is HiddenTitleBarWindowStyle { scene.hidesTitleBar = true }
    }
}

extension _WindowResizabilitySceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if scene.resizability._raw == WindowResizability.automatic._raw { scene.resizability = resizability }
    }
}

extension _CommandsSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        scene.commands.append(commands)
    }
}

extension _ExternalEventsSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if scene.externalEvents == nil { scene.externalEvents = matching }
    }
}

extension _KeyboardShortcutSceneModifier: _SceneModifier {
    func apply(to scene: inout _WindowSceneDescription) {
        if scene.keyboardShortcut == nil { scene.keyboardShortcut = shortcut }
    }
}

/// `PresentedWindowContent` seen without its content's type.
internal protocol _AnyPresentedWindowContent {
    static var _valueType: Any.Type { get }
}

extension PresentedWindowContent: _AnyPresentedWindowContent {
    static var _valueType: Any.Type { Data.self }
}

extension WindowGroup {
    @MainActor func _update(_ host: _SceneHost) {
        host.scenes.append(_WindowSceneDescription(
            kind: .windowGroup, id: _id, title: _title, content: _content,
            valueType: (Content.self as? any _AnyPresentedWindowContent.Type)?._valueType))
    }
}

extension Window {
    @MainActor func _update(_ host: _SceneHost) {
        host.scenes.append(_WindowSceneDescription(kind: .window, id: _id, title: _title, content: _content))
    }
}

extension Settings {
    @MainActor func _update(_ host: _SceneHost) {
        host.scenes.append(_WindowSceneDescription(kind: .settings, id: nil, title: nil, content: _content))
    }
}

// MARK: - A window's value

/// The value a window presents. The window owns it; the content reads and
/// writes it through the binding `PresentedWindowContent` hands it.
@MainActor
internal final class _WindowValueBox {
    var value: (any Hashable)?
}

extension EnvironmentValues {
    private enum WindowValueKey: EnvironmentKey {
        static var defaultValue: _WindowValueBox? { nil }
    }

    /// The value of the window the view is in.
    internal var _windowValue: _WindowValueBox? {
        get { self[WindowValueKey.self] }
        set { self[WindowValueKey.self] = newValue }
    }
}

/// The node of the content of a `WindowGroup` made with `for:`. It makes the
/// view from a binding to the window's value, which is nil for a window
/// opened without one.
@MainActor
internal final class _PresentedWindowContentNode<Data: Codable & Hashable, Content: View>: _ForwardingNode {
    private var makeContent: ((Binding<Data?>) -> Content)?

    override func update(_ view: any View) {
        makeContent = (view as? PresentedWindowContent<Data, Content>)?._content
        evaluate()
    }

    override func refresh() {
        evaluate()
    }

    private func evaluate() {
        guard let makeContent else { return }
        let box = environment._windowValue
        let binding = Binding<Data?>(
            get: { MainActor.assumeIsolated { box?.value as? Data } },
            set: { [weak self] newValue in
                MainActor.assumeIsolated { box?.value = newValue }
                self?.invalidate()
            })
        child = reconcile(child, with: makeContent(binding), environment: environment)
    }
}

extension PresentedWindowContent {
    @MainActor func _makeNode() -> _ViewNode { _PresentedWindowContentNode<Data, Content>() }
}

// MARK: - The running app

/// `NSApplicationDelegateAdaptor` seen without its delegate's type.
@MainActor
internal protocol _AnyDelegateAdaptor {
    var _anyDelegate: NSObject { get }
}

extension NSApplicationDelegateAdaptor: _AnyDelegateAdaptor {
    var _anyDelegate: NSObject { wrappedValue }
}

/// The scenes of the running app and their open windows.
@MainActor
internal final class _AppRuntime {
    /// The runtime of the app that called `main()`.
    static var current: _AppRuntime?

    /// The app value. Kept so that the storage of its property wrappers,
    /// the delegate adaptor's among them, lives as long as the app.
    private let app: Any
    let scenes: [_WindowSceneDescription]
    private(set) var windows: [_SceneWindow] = []
    private var delegate: NSObject?
    private var observers: [any NSObjectProtocol] = []

    init<A: App>(_ app: A) {
        self.app = app
        let host = _SceneHost()
        _collectScenes(app.body, into: host)
        scenes = host.scenes
        for child in Mirror(reflecting: app).children {
            if let adaptor = child.value as? any _AnyDelegateAdaptor { delegate = adaptor._anyDelegate }
        }
    }

    /// Installs the app's delegate and arranges for the first window to open
    /// when the application has launched. `run()` on the application follows.
    func start() {
        let application = NSApplication.shared
        if let delegate = delegate as? any NSApplicationDelegate { application.delegate = delegate }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.openInitialWindow() }
        })
        NSApplication._sceneOpenURLs = { [weak self] urls in self?.open(urls) ?? urls }
        NSApplication._sceneReopen = { [weak self] hasVisibleWindows in
            self?.reopen(hasVisibleWindows: hasVisibleWindows)
        }
    }

    // MARK: External events

    /// The app was started again while it runs. With a window on screen, or
    /// one minimized that AppKit has just restored, there is nothing to add;
    /// with none, a window opens as at launch.
    func reopen(hasVisibleWindows: Bool) {
        if !hasVisibleWindows, windows.isEmpty { openInitialWindow() }
    }

    /// Gives each URL the app is asked to open to a window, and returns the
    /// URLs no scene takes.
    ///
    /// A window that is open takes a URL only if its content says so with
    /// `handlesExternalEvents(preferring:allowing:)`: one that prefers it
    /// before one that allows it, the key window first among equals.
    /// Otherwise the URL opens a new window: of the first scene whose
    /// `handlesExternalEvents(matching:)` matches it, or, when no scene has
    /// any conditions, of the first scene that has windows. (That a window
    /// group gets a new window for each URL unless a view claims it is
    /// SwiftUI's behaviour on macOS, and is why apps write the modifier.) A
    /// condition matches when it is "*" or is contained in the URL's string.
    /// The window's `onOpenURL` actions are then called.
    func open(_ urls: [URL]) -> [URL] {
        var remaining: [URL] = []
        for url in urls {
            if let window = openWindowTaking(url) {
                window.window.makeKeyAndOrderFront(nil)
                window.deliver(url)
            } else if let index = sceneIndex(forExternalEvent: url) {
                let existing = scenes[index].kind == .windowGroup ? nil : windows.first { $0.sceneIndex == index }
                let window = existing ?? openWindow(ofSceneAt: index, value: nil)
                window.window.makeKeyAndOrderFront(nil)
                window.deliver(url)
            } else {
                remaining.append(url)
            }
        }
        return remaining
    }

    private func openWindowTaking(_ url: URL) -> _SceneWindow? {
        let key = NSApplication.shared.keyWindow
        // The key window first; the rest in the order they were opened.
        let ordered = windows.filter { $0.window === key } + windows.filter { $0.window !== key }
        return ordered.first { $0.interest(inExternalEvent: url) == .preferred }
            ?? ordered.first { $0.interest(inExternalEvent: url) == .allowed }
    }

    private func sceneIndex(forExternalEvent url: URL) -> Int? {
        let candidates = scenes.indices.filter { scenes[$0].kind != .settings }
        if let matching = candidates.first(where: { index in
            scenes[index].externalEvents.map { _externalEvent(url, matches: $0) } == true
        }) {
            return matching
        }
        return candidates.first { scenes[$0].externalEvents == nil }
    }

    /// Opens a window of the first scene that has windows, as SwiftUI does
    /// at launch.
    func openInitialWindow() {
        guard windows.isEmpty,
              let index = scenes.firstIndex(where: { $0.kind != .settings }) else { return }
        openWindow(ofSceneAt: index, value: nil)
    }

    // MARK: Opening and closing

    /// The scene `openWindow` means: by its identifier when one is given,
    /// and otherwise by the type of the value.
    private func sceneIndex(id: String?, value: (any Hashable)?) -> Int? {
        scenes.firstIndex { scene in
            if let id { return scene.id == id }
            guard let value, let type = scene.valueType else { return false }
            return type == Swift.type(of: value)
        }
    }

    func open(id: String?, value: (any Codable & Hashable)?) {
        guard let index = sceneIndex(id: id, value: value) else {
            // SwiftUI logs and does nothing for a scene it cannot find.
            print("WinSwiftUI: openWindow found no scene for id \(id ?? "nil") and value \(value.map { "\(type(of: $0))" } ?? "nil")")
            return
        }
        // A value that a window already presents brings that window forward,
        // and so does a scene that has only one window.
        if let existing = windows.first(where: { $0.sceneIndex == index && $0.presents(value) }),
           value != nil || scenes[index].kind != .windowGroup {
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        openWindow(ofSceneAt: index, value: value)
    }

    func dismiss(id: String?, value: (any Codable & Hashable)?, from origin: _SceneWindow?) {
        if id == nil, value == nil {
            origin?.window.close()
            return
        }
        guard let index = sceneIndex(id: id, value: value) else { return }
        for window in windows where window.sceneIndex == index && (value == nil || window.presents(value)) {
            window.window.close()
        }
    }

    /// Opens the settings window, or brings it forward.
    func openSettings() {
        guard let index = scenes.firstIndex(where: { $0.kind == .settings }) else { return }
        if let existing = windows.first(where: { $0.sceneIndex == index }) {
            existing.window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(ofSceneAt: index, value: nil)
        }
    }

    @discardableResult
    func openWindow(ofSceneAt index: Int, value: (any Hashable)?) -> _SceneWindow {
        let window = _SceneWindow(runtime: self, scene: scenes[index], sceneIndex: index, value: value)
        windows.append(window)
        window.window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowDidClose(_ window: _SceneWindow) {
        windows.removeAll { $0 === window }
    }
}

/// `openWindow` and `dismissWindow` for views in one window.
internal final class _RuntimeWindowOpener: _WindowOpener {
    private weak var runtime: _AppRuntime?
    private weak var origin: _SceneWindow?

    @MainActor
    init(runtime: _AppRuntime, origin: _SceneWindow) {
        self.runtime = runtime
        self.origin = origin
        super.init()
    }

    @MainActor override func open(id: String?, value: (any Codable & Hashable)?) {
        runtime?.open(id: id, value: value)
    }

    @MainActor override func dismiss(id: String?, value: (any Codable & Hashable)?) {
        runtime?.dismiss(id: id, value: value, from: origin)
    }
}

/// `dismiss` for views in a window: it closes the window.
internal final class _WindowDismissTarget: _DismissTarget {
    private weak var origin: _SceneWindow?

    @MainActor
    init(origin: _SceneWindow) {
        self.origin = origin
        super.init()
    }

    @MainActor override func dismiss() {
        origin?.window.close()
    }
}

// MARK: - One window

/// A window of a scene: the `NSWindow`, its hosting view, and its value.
@MainActor
internal final class _SceneWindow {
    let window: NSWindow
    let sceneIndex: Int
    private let valueBox = _WindowValueBox()
    private let hosting: NSHostingView<AnyView>
    private weak var runtime: _AppRuntime?
    private let scene: _WindowSceneDescription
    private var closeObserver: (any NSObjectProtocol)?
    /// The window's menu bar and the commands it is built from; nil for a
    /// settings window, and once the window has closed. See CommandsRuntime.swift.
    private(set) var commands: _WindowCommands?
    /// Whether the content's colour scheme has been passed to the platform
    /// window's theme, after which every change is.
    private var hasPushedTheme = false

    init(runtime: _AppRuntime, scene: _WindowSceneDescription, sceneIndex: Int, value: (any Hashable)?) {
        self.runtime = runtime
        self.scene = scene
        self.sceneIndex = sceneIndex
        valueBox.value = value
        hosting = NSHostingView(rootView: _erase(scene.content))

        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if scene.kind != .settings { style.insert(.resizable) }
        if scene.hidesTitleBar { style.insert(.fullSizeContentView) }
        // The size comes last, once the content can be measured; the window
        // starts at a placeholder.
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: style,
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if scene.hidesTitleBar {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
        window.title = scene.title?._plainString ?? Self.defaultTitle(for: scene)

        var environment = EnvironmentValues()
        let opener = _RuntimeWindowOpener(runtime: runtime, origin: self)
        environment.openWindow = OpenWindowAction(_opener: opener)
        environment.dismissWindow = DismissWindowAction(_opener: opener)
        environment.dismiss = DismissAction(_target: _WindowDismissTarget(origin: self))
        environment._windowValue = valueBox
        hosting._core.baseEnvironment = environment
        // The window follows its content's preferred colour scheme here.
        hosting._core.setsWindowAppearance = false
        hosting._core.host.didUpdate = { [weak self] in self?.contentDidUpdate() }
        // The commands read the content's focused values.
        hosting._core.host.dataFlow.focusedValuesDidChange = { [weak self] in
            self?.commands?.contentFocusedValuesDidChange()
        }

        window.setContentSize(initialSize())
        window.contentView = hosting
        window.center()

        // The window's own menu bar, from its scene's commands, with the
        // window's environment. A settings window has none: on a Mac no
        // window has menus of its own, and a settings window on Windows has
        // no menu bar.
        if scene.kind != .settings {
            let context = _MenuBarContext(window: window, runtime: runtime, sceneIndex: sceneIndex,
                                          sceneKind: scene.kind,
                                          hasSettings: runtime.scenes.contains { $0.kind == .settings })
            commands = _WindowCommands(commands: scene.commands, environment: environment,
                                       content: hosting._core.host, context: context)
            window._menuBar = commands?.bar
        }

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The commands' host goes with the window.
                self.commands?.close()
                self.commands = nil
                self.window._menuBar = nil
                self.runtime?.windowDidClose(self)
            }
        }
    }

    private static func defaultTitle(for scene: _WindowSceneDescription) -> String {
        scene.kind == .settings ? "Settings" : ProcessInfo.processInfo.processName
    }

    /// Whether the window presents `value`: both nil, or equal values.
    func presents(_ value: (any Hashable)?) -> Bool {
        switch (valueBox.value, value) {
        case (nil, nil): return true
        case let (mine?, theirs?): return AnyHashable(mine) == AnyHashable(theirs)
        default: return false
        }
    }

    // MARK: External events

    /// How the window's content regards an opened URL, from the
    /// `handlesExternalEvents(preferring:allowing:)` modifiers in it; nil
    /// when none of them covers the URL.
    func interest(inExternalEvent url: URL) -> _ExternalEventInterest? {
        var interest: _ExternalEventInterest?
        hosting._core.host.root.walk { node in
            guard let node = node as? _ExternalEventsNode else { return }
            if _externalEvent(url, matches: node.preferring) {
                interest = .preferred
            } else if interest == nil, _externalEvent(url, matches: node.allowing) {
                interest = .allowed
            }
        }
        return interest
    }

    /// Calls the content's `onOpenURL` actions, in view order.
    func deliver(_ url: URL) {
        for action in hosting._core.host.openURLActions { action(url) }
    }

    /// The smallest size the content can take: its least width at its ideal
    /// height, and its least height at its ideal width. The two are measured
    /// apart, because squeezing both at once measures something no window
    /// shows: text wrapped into a column one character wide.
    private func minimumContentSize() -> NSSize {
        NSSize(width: hosting._contentSize(ProposedViewSize(width: 0, height: nil)).width,
               height: hosting._contentSize(ProposedViewSize(width: nil, height: 0)).height)
    }

    /// The scene's default size, or the content's own size, which is what a
    /// settings window always has.
    private func initialSize() -> NSSize {
        let minimum = minimumContentSize()
        if scene.kind != .settings, let size = scene.defaultSize {
            return NSSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
        }
        let ideal = hosting._contentSize(.unspecified)
        return NSSize(width: max(ideal.width, minimum.width, 1), height: max(ideal.height, minimum.height, 1))
    }

    /// After each pass of the content: the window follows what the content
    /// asks of it.
    private func contentDidUpdate() {
        let host = hosting._core.host
        if let title = host.navigationTitle?._plainString, title != window.title {
            window.title = title
        }
        // The content's preferred colour scheme is the window's appearance,
        // and through it the platform window's theme (see `_pushPlatformTheme`).
        // A window whose content never stated a scheme is left alone.
        let scheme = host.preferredColorScheme
        let wanted: NSAppearance.Name? = scheme.map { $0 == .dark ? .darkAqua : .aqua }
        if window.appearance?.name != wanted {
            window.appearance = wanted.flatMap { NSAppearance(named: $0) }
        }
        if scheme != nil || hasPushedTheme {
            _pushPlatformTheme(of: window)
            hasPushedTheme = true
        }
        // The window cannot be made smaller than its content can be.
        let minimum = minimumContentSize()
        if window.contentMinSize != minimum { window.contentMinSize = minimum }
        if scene.resizability._raw == WindowResizability.contentSize._raw || scene.kind == .settings {
            let maximum = hosting._contentSize(.infinity)
            let limit = NSSize(width: maximum.width.isFinite ? maximum.width : .greatestFiniteMagnitude,
                               height: maximum.height.isFinite ? maximum.height : .greatestFiniteMagnitude)
            if window.contentMaxSize != limit { window.contentMaxSize = limit }
        }
    }
}

/// How a window's content regards an external event.
internal enum _ExternalEventInterest {
    case preferred, allowed
}

/// Whether a set of conditions covers a URL: "*" covers everything, and any
/// other condition covers a URL whose string contains it. An empty set covers
/// nothing.
internal func _externalEvent(_ url: URL, matches conditions: Set<String>) -> Bool {
    let identifier = url.absoluteString
    return conditions.contains { $0 == "*" || identifier.contains($0) }
}

/// A view with its type hidden.
@MainActor
private func _erase<V: View>(_ view: V) -> AnyView {
    AnyView(view)
}

// MARK: - Entry point

extension App {
    /// Starts the app: makes it, reads its scenes and runs the event loop.
    /// Does not return.
    @MainActor @preconcurrency
    public static func main() {
        let runtime = _AppRuntime(Self())
        _AppRuntime.current = runtime
        runtime.start()
        NSApplication.shared.run()
    }
}
