import CWSUBridge
import Foundation
import WinSDK
import WSUPlatform

// libdispatch's hooks for a run loop it does not own, as CoreFoundation uses
// them: an event signalled when the main queue has work, and the function
// that runs that work. The bridge waits on the event from WinUI's loop, so
// `DispatchQueue.main` and the main actor run on the UI thread.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
func _dispatch_get_main_queue_handle_4CF() -> UnsafeMutableRawPointer?
@_silgen_name("_dispatch_main_queue_callback_4CF")
func _dispatch_main_queue_callback_4CF(_ message: UnsafeMutableRawPointer?)

/// The platform over the native bridge, WSUBridge.dll.
///
/// A program that links this module gets it as `Platform.current`: an
/// initializer in CWSUBridge sets `Platform.makeDefault` before `main`. The
/// DLL is loaded when the platform is first made, from the path in
/// WSU_BRIDGE_PATH or from beside the executable; when it cannot be, the
/// process stops with a message saying where it looked.
///
/// The main actor is the bridge's UI thread: `run` starts WinUI's loop on
/// the calling thread, which must be the main thread, and the loop drains
/// the main dispatch queue. Bridge callbacks arrive on that thread.
@MainActor
public final class BridgePlatform: PlatformServices {
    public let library: BridgeLibrary
    public private(set) var options: ApplicationOptions?
    /// Held strongly, as the headless platform holds it.
    public private(set) var delegate: (any PlatformApplicationDelegate)?
    /// Windows from creation until they close.
    public private(set) var openWindows: [BridgeWindow] = []
    private let systemClipboard = BridgeClipboard()
    /// See WindowsPrograms.swift. Made at launch.
    private var systemWindow: SystemWindow?

    /// Loads the bridge. Throws `BridgeLoadError` when it cannot be loaded.
    public init() throws {
        library = try BridgeLoader.shared()
    }

    /// Makes this platform the default: the one `Platform.current` makes
    /// when nothing else is installed. Linking the module does it; calling
    /// it again changes nothing.
    public static func installAsDefault() {
        guard Platform.makeDefault == nil else { return }
        Platform.makeDefault = {
            do {
                return try BridgePlatform()
            } catch {
                startupFailure(String(describing: error))
            }
        }
    }

    /// Swift objects with a live bridge handle, or one not yet released.
    public static var liveHandleCount: Int { HandleTable.count }

    // MARK: Casting the protocols' values

    static func image(_ image: any PlatformImage, _ member: String) -> BridgeImage {
        guard let image = image as? BridgeImage else {
            preconditionFailure("WinSwiftUI: \(member): \(type(of: image)) is not an image of the bridge platform")
        }
        return image
    }

    static func menu(_ menu: any PlatformMenu, _ member: String) -> BridgeMenu {
        guard let menu = menu as? BridgeMenu else {
            preconditionFailure("WinSwiftUI: \(member): \(type(of: menu)) is not a menu of the bridge platform")
        }
        return menu
    }

    static func window(_ window: any PlatformWindow, _ member: String) -> BridgeWindow {
        guard let window = window as? BridgeWindow else {
            preconditionFailure("WinSwiftUI: \(member): \(type(of: window)) is not a window of the bridge platform")
        }
        return window
    }

    static nonisolated func isFieldKind(_ kind: ControlKind) -> Bool {
        kind == .textField || kind == .secureField || kind == .textEditor
    }

    // MARK: Application

    public func run(_ options: ApplicationOptions, delegate: any PlatformApplicationDelegate) -> Never {
        precondition(self.options == nil, "BridgePlatform.run: the platform is already running")
        self.options = options
        self.delegate = delegate

        // The main queue's work runs whenever its event is signalled; the
        // watch starts when WinUI is up.
        guard let event = _dispatch_get_main_queue_handle_4CF() else {
            fatalError("WinSwiftUI: libdispatch gave no event for the main queue")
        }
        bridge.wsu_watch_event(event, { _ in _dispatch_main_queue_callback_4CF(nil) }, nil)

        var callbacks = WSUApplicationCallbacks()
        // The platform is never released: the loop does not return.
        callbacks.context = Unmanaged.passRetained(self).toOpaque()
        callbacks.launched = { context in
            MainActor.assumeIsolated { BridgePlatform.from(context).makeSystemWindow() }
            BridgePlatform.notify(context) { $0.applicationDidLaunch() }
        }
        callbacks.should_terminate = { context in
            MainActor.assumeIsolated {
                BridgePlatform.from(context).delegate?.applicationShouldTerminate() ?? true
            }
        }
        callbacks.will_terminate = { context in
            BridgePlatform.notify(context) { $0.applicationWillTerminate() }
        }
        callbacks.open_urls = { context, urls, count in
            var list: [URL] = []
            for index in 0..<Int(max(0, count)) {
                guard let url = urls?[index] else { continue }
                if let parsed = URL(string: String(cString: url)) { list.append(parsed) }
            }
            BridgePlatform.notify(context) { $0.application(open: list) }
        }
        callbacks.appearance_changed = { context in
            BridgePlatform.notify(context) { $0.applicationAppearanceDidChange() }
        }
        callbacks.will_wait = { context in
            BridgePlatform.notify(context) { $0.applicationWillWait() }
        }
        // The automation channel, only when WSU_AUTOMATION names its pipe
        // (Docs/automation.md); its `idle` watches the loop reach its wait.
        if AutomationChannel.openIfAsked(platform: self) != nil {
            callbacks.will_wait = { context in
                AutomationChannel.loop.loopWillWait()
                BridgePlatform.notify(context) { $0.applicationWillWait() }
            }
        }
        callbacks.reopen = { context in
            BridgePlatform.notify(context) { $0.applicationDidReopen() }
        }
        callbacks.active_changed = { context, isActive in
            BridgePlatform.notify(context) { $0.applicationDidChangeActive(isActive) }
        }

        let arena = CallArena()
        var c = WSUApplicationOptions()
        c.theme = Convert.theme(options.theme)
        c.display_name = arena.string(options.displayName)
        c.keeps_running_without_windows = options.keepsRunningWithoutWindows
        c.single_instance_key = arena.string(options.singleInstanceKey)
        let status = withExtendedLifetime(arena) { bridge.wsu_application_run(&c, &callbacks) }
        // wsu_application_run returns only when WinUI could not start.
        startupFailure("WinSwiftUI: the native bridge could not start (0x\(String(UInt32(bitPattern: status), radix: 16))): "
            + bridgeLastError())
    }

    private nonisolated static func from(_ context: UnsafeMutableRawPointer?) -> BridgePlatform {
        Unmanaged<BridgePlatform>.fromOpaque(context!).takeUnretainedValue()
    }

    private nonisolated static func notify(_ context: UnsafeMutableRawPointer?,
                                           _ body: @MainActor (any PlatformApplicationDelegate) -> Void) {
        MainActor.assumeIsolated {
            guard let delegate = from(context).delegate else { return }
            body(delegate)
        }
    }

    public func terminate(force: Bool) {
        bridge.wsu_application_terminate(force)
    }

    // MARK: Running programs (WindowsPrograms.swift)

    private func makeSystemWindow() {
        systemWindow = SystemWindow { [weak self] mounted, unmounted in
            self?.delegate?.applicationVolumesDidChange(mounted: mounted, unmounted: unmounted)
        }
    }

    public func program(withProcessIdentifier identifier: Int32) -> PlatformProgram? { WindowsPrograms.program(identifier) }

    public func isProgramActive(_ identifier: Int32) -> Bool { WindowsPrograms.isActive(identifier) }

    public func activateProgram(_ identifier: Int32) -> Bool { WindowsPrograms.activate(identifier) }

    public func allowActivation(ofProgram identifier: Int32) { WindowsPrograms.allowActivation(identifier) }

    /// The bridge hears of the activation as of any window's
    /// (WM_ACTIVATEAPP). In its background mode the app is told it is
    /// active, as it is when it shows a window.
    public func activateWithoutWindow() {
        if WindowsPrograms.isInBackground {
            delegate?.applicationDidChangeActive(true)
        } else {
            _ = systemWindow?.activate()
        }
    }

    public func startAnotherInstance(arguments: [String], environment: [String: String]) -> PlatformLaunch? {
        guard let executable = WindowsPrograms.program(Int32(bitPattern: GetCurrentProcessId()))?.executablePath else { return nil }
        return WindowsPrograms.start(executable, arguments: arguments, environment: environment)
    }

    /// Windows' convention: an app with no window is gone.
    public var quitsWithLastWindow: Bool { true }

    public func setTheme(_ theme: PlatformTheme) {
        bridge.wsu_application_set_theme(Convert.theme(theme))
    }

    /// As set. The bridge holds a reference to the image's handle.
    public var applicationIcon: (any PlatformImage)? {
        didSet {
            guard applicationIcon !== oldValue else { return }
            bridge.wsu_application_set_icon(applicationIcon.map { Self.image($0, "BridgePlatform.applicationIcon").handle })
        }
    }

    /// As set; nil and "" both show no badge.
    public var badgeLabel: String? {
        didSet {
            guard badgeLabel != oldValue else { return }
            if let badgeLabel {
                badgeLabel.withCString { bridge.wsu_application_set_badge($0) }
            } else {
                bridge.wsu_application_set_badge(nil)
            }
        }
    }

    private final class PostedWork {
        let work: @MainActor @Sendable () -> Void
        init(_ work: @escaping @MainActor @Sendable () -> Void) { self.work = work }
    }

    /// Runs on the UI thread soon, through the bridge's queue: before the
    /// loop starts, after `applicationDidLaunch`. Any thread.
    public nonisolated func post(_ work: @escaping @MainActor @Sendable () -> Void) {
        let context = PendingCallbacks.register(PostedWork(work))
        bridge.wsu_post({ context in
            guard let posted = PendingCallbacks.take(context, as: PostedWork.self) else { return }
            MainActor.assumeIsolated { posted.work() }
        }, context)
    }

    func windowDidClose(_ window: BridgeWindow) {
        openWindows.removeAll { $0 === window }
    }

    // MARK: System

    public var appearance: SystemAppearance {
        var c = WSUSystemAppearance()
        bridge.wsu_system_appearance(&c)
        return SystemAppearance(isDark: c.is_dark, isHighContrast: c.is_high_contrast, reducesMotion: c.reduces_motion,
                                accent: PlatformColor(c.accent))
    }

    public var screens: [ScreenInfo] {
        var result: [ScreenInfo] = []
        for index in 0..<max(0, bridge.wsu_screen_count()) {
            var c = WSUScreenInfo()
            guard bridge.wsu_screen_info(index, &c) == 0 else { continue }
            result.append(ScreenInfo(frame: CGRect(c.frame), workArea: CGRect(c.work_area), scale: c.scale,
                                     isPrimary: c.is_primary))
        }
        return result
    }

    public var currentModifiers: Modifiers { Modifiers(rawValue: bridge.wsu_current_modifiers()) }
    public var currentPointerButtons: PointerButtons { PointerButtons(rawValue: bridge.wsu_current_pointer_buttons()) }
    public var pointerLocation: CGPoint { CGPoint(bridge.wsu_pointer_location()) }

    public func setPointerHidden(_ hidden: Bool) {
        bridge.wsu_pointer_set_hidden(hidden)
    }

    public func setPointerHiddenUntilMoved(_ hidden: Bool) {
        bridge.wsu_pointer_set_hidden_until_moved(hidden)
    }

    public var isPointerHidden: Bool { bridge.wsu_pointer_is_hidden() }

    public func beep() {
        bridge.wsu_beep()
    }

    public func open(_ url: URL) -> Bool {
        url.absoluteString.withCString { bridge.wsu_open_url($0) } == 0
    }

    public func revealInFileManager(_ path: String) -> Bool {
        path.withCString { bridge.wsu_reveal_in_file_manager($0) } == 0
    }

    public var clipboard: any PlatformClipboard { systemClipboard }

    // MARK: Making things

    public func makeWindow(style: WindowStyle) -> any PlatformWindow {
        let window = BridgeWindow(platform: self, style: style, title: options?.displayName ?? "")
        openWindows.append(window)
        return window
    }

    /// Measured by the bridge on a window of the style on the primary screen.
    /// Stops the program, naming itself, when the bridge cannot answer:
    /// before the application has launched, as text measurement cannot. Its
    /// zeros are no answer.
    public func windowContentInsets(for style: WindowStyle, hasMenuBar: Bool) -> PlatformInsets {
        let insets = bridge.wsu_window_style_content_insets(style.rawValue, hasMenuBar)
        // A failure's message starts with the function's name. It is this
        // call's: an earlier failure of the function stopped the program.
        if let message = bridge.wsu_last_error_message().map({ String(cString: $0) }),
           message.hasPrefix("wsu_window_style_content_insets") {
            fatalError("WinSwiftUI: BridgePlatform.windowContentInsets(for:hasMenuBar:) has no answer: \(message)")
        }
        return PlatformInsets(insets)
    }

    public func makeContainer() -> any PlatformElement {
        BridgeElement(handle: BridgeElement.create(.container), kind: .container)
    }

    public func makeText() -> any PlatformTextElement {
        BridgeTextElement(handle: BridgeElement.create(.text))
    }

    public func makeShape() -> any PlatformShapeElement {
        BridgeShapeElement(handle: BridgeElement.create(.shape))
    }

    public func makeImageElement() -> any PlatformImageElement {
        BridgeImageElement(handle: BridgeElement.create(.image))
    }

    public func makeCanvas() -> any PlatformCanvasElement {
        BridgeCanvasElement(handle: BridgeElement.create(.canvas))
    }

    public func makeSwapChain() -> any PlatformSwapChainElement {
        BridgeSwapChainElement(handle: BridgeElement.create(.swapChain))
    }

    public func makeScroll() -> any PlatformScrollElement {
        BridgeScrollElement(handle: BridgeElement.create(.scroll))
    }

    public func makeControl(_ kind: ControlKind) -> any PlatformControl {
        precondition(!Self.isFieldKind(kind), "BridgePlatform.makeControl: make a \(kind) with makeField")
        return BridgeControl(handle: BridgeElement.create(.control(kind)), controlKind: kind)
    }

    public func makeField(_ kind: ControlKind) -> any PlatformField {
        precondition(Self.isFieldKind(kind), "BridgePlatform.makeField: a \(kind) is not a field; use makeControl")
        return BridgeField(handle: BridgeElement.create(.control(kind)), controlKind: kind)
    }

    public func makeMenu(title: String) -> any PlatformMenu {
        BridgeMenu(title: title)
    }

    // MARK: Text

    public func measureText(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> CGSize {
        let arena = CallArena()
        let text = BridgeText(runs, arena: arena)
        let size = withExtendedLifetime(arena) {
            bridge.wsu_text_measure(text.text, text.runs, text.count, arena.layoutOptions(options), WSUSize(proposed))
        }
        return CGSize(size)
    }

    public func textBaselines(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize)
        -> (first: Double, last: Double) {
        let arena = CallArena()
        let text = BridgeText(runs, arena: arena)
        var first = 0.0
        var last = 0.0
        let status = withExtendedLifetime(arena) {
            bridge.wsu_text_baselines(text.text, text.runs, text.count, arena.layoutOptions(options), WSUSize(proposed),
                                      &first, &last)
        }
        return status == 0 ? (first, last) : (0, 0)
    }

    public func textLineRect(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize, index: Int) -> CGRect {
        let arena = CallArena()
        let text = BridgeText(runs, arena: arena)
        var rect = WSURect()
        let status = withExtendedLifetime(arena) {
            bridge.wsu_text_line_rect(text.text, text.runs, text.count, arena.layoutOptions(options), WSUSize(proposed),
                                      Int32(clamping: index), &rect)
        }
        return status == 0 ? CGRect(rect) : .zero
    }

    public func metrics(for font: FontDescription) -> FontMetrics {
        var c = WSUFontMetrics()
        bridge.wsu_font_metrics(FontCache.font(font), &c)
        return FontMetrics(ascent: c.ascent, descent: c.descent, leading: c.leading, capHeight: c.cap_height,
                           xHeight: c.x_height, lineHeight: c.line_height)
    }

    // MARK: Images

    /// Nil when the sizes do not describe the data.
    public func makeImage(pixels: Data, width: Int, height: Int, bytesPerRow: Int, format: PixelFormat,
                          scale: Double) -> (any PlatformImage)? {
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              pixels.count >= bytesPerRow * (height - 1) + width * 4 else { return nil }
        let handle = pixels.withUnsafeBytes { buffer in
            bridge.wsu_image_create_pixels(buffer.bindMemory(to: UInt8.self).baseAddress, Int32(width), Int32(height),
                                           Int32(bytesPerRow), Convert.pixelFormat(format), scale)
        }
        return handle.map { BridgeImage(handle: $0, isTemplate: false) }
    }

    public func makeImage(encoded data: Data, scale: Double) -> (any PlatformImage)? {
        let handle = data.withUnsafeBytes { buffer in
            bridge.wsu_image_create_encoded(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, scale)
        }
        return handle.map { BridgeImage(handle: $0, isTemplate: false) }
    }

    public func makeSymbolImage(named name: String, pointSize: Double, weight: Int) -> (any PlatformImage)? {
        let handle = name.withCString { bridge.wsu_image_create_symbol($0, pointSize, Int32(clamping: weight)) }
        return handle.map { BridgeImage(handle: $0, isTemplate: true) }
    }

    public func makeFileIcon(forPath path: String, pointSize: Double) -> (any PlatformImage)? {
        guard let handle = path.withCString({ bridge.wsu_image_create_file_icon($0, pointSize) }) else {
            checkImplemented("wsu_image_create_file_icon")
            return nil
        }
        return BridgeImage(handle: handle, isTemplate: false)
    }

    // MARK: Popovers

    private final class Popover {
        let content: BridgeElement
        let dismissed: @MainActor () -> Void
        init(content: BridgeElement, dismissed: @escaping @MainActor () -> Void) {
            self.content = content
            self.dismissed = dismissed
        }
    }

    /// The popover holds its content until it is dismissed.
    public func showPopover(_ content: any PlatformElement, size: CGSize, anchor: any PlatformElement,
                            anchorRect: CGRect, preferredEdge: PopoverEdge,
                            dismissed: @escaping @MainActor () -> Void) -> Bool {
        let contentElement = BridgeElement.cast(content, "BridgePlatform.showPopover")
        let anchorElement = BridgeElement.cast(anchor, "BridgePlatform.showPopover")
        let context = PendingCallbacks.register(Popover(content: contentElement, dismissed: dismissed))
        let status = bridge.wsu_popover_show(contentElement.handle, WSUSize(size), anchorElement.handle,
                                             WSURect(anchorRect), Convert.edge(preferredEdge), { context in
            guard let popover = PendingCallbacks.take(context, as: Popover.self) else { return }
            MainActor.assumeIsolated { popover.dismissed() }
        }, context)
        checkImplemented("wsu_popover_show")
        guard status == 0 else {
            PendingCallbacks.withdraw(context)
            return false
        }
        return true
    }

    public func dismissPopover(_ content: any PlatformElement) {
        bridge.wsu_popover_dismiss(BridgeElement.cast(content, "BridgePlatform.dismissPopover").handle)
        checkImplemented("wsu_popover_dismiss")
    }

    public func setPopoverSize(_ size: CGSize, for content: any PlatformElement) {
        bridge.wsu_popover_set_content_size(BridgeElement.cast(content, "BridgePlatform.setPopoverSize").handle,
                                            WSUSize(size))
        checkImplemented("wsu_popover_set_content_size")
    }

    // MARK: Alerts and dialogs

    private final class AlertCompletion {
        let accessory: (any PlatformElement)?
        let completion: @MainActor (AlertResult) -> Void
        init(accessory: (any PlatformElement)?, completion: @escaping @MainActor (AlertResult) -> Void) {
            self.accessory = accessory
            self.completion = completion
        }
    }

    private static func convert(_ alert: PlatformAlert, arena: CallArena) -> UnsafeMutablePointer<WSUAlert> {
        var c = WSUAlert()
        c.style = Convert.alertStyle(alert.style)
        c.title = arena.string(alert.title)
        c.message = arena.string(alert.message)
        c.buttons = UnsafePointer(arena.array(alert.buttons.map {
            WSUAlertButton(title: arena.string($0.title), role: Convert.buttonRole($0.role))
        }))
        c.button_count = Int32(alert.buttons.count)
        c.suppression_title = arena.string(alert.suppressionTitle)
        c.accessory = alert.accessory.map { BridgeElement.cast($0, "PlatformAlert.accessory").handle }
        c.accessory_size = WSUSize(alert.accessorySize)
        // Version 2's fields: arrays only when they say something, so that
        // NULL keeps every button enabled and without a shortcut.
        if alert.buttons.contains(where: { !$0.isEnabled }) {
            c.button_enabled = UnsafePointer(arena.array(alert.buttons.map(\.isEnabled)))
        }
        if alert.buttons.contains(where: { $0.shortcut != nil }) {
            c.button_shortcuts = UnsafePointer(arena.array(alert.buttons.map { WSUKeyShortcut($0.shortcut) }))
        }
        c.suppression_checked = alert.isSuppressionChecked
        c.window_title = arena.string(alert.windowTitle)
        return arena.value(c)
    }

    /// The alert holds its accessory until it completes.
    public func showAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                          completion: @escaping @MainActor (AlertResult) -> Void) {
        let parent = window.map { Self.window($0, "BridgePlatform.showAlert") }
        let context = PendingCallbacks.register(AlertCompletion(accessory: alert.accessory, completion: completion))
        let arena = CallArena()
        let status = withExtendedLifetime(arena) {
            bridge.wsu_alert_show(parent?.handle, Self.convert(alert, arena: arena), { context, index, suppressed in
                guard let entry = PendingCallbacks.take(context, as: AlertCompletion.self) else { return }
                MainActor.assumeIsolated { entry.completion(AlertResult(button: Int(index), isSuppressed: suppressed)) }
            }, context)
        }
        checkImplemented("wsu_alert_show")
        if status != 0 {
            PendingCallbacks.withdraw(context)
            fatalError("WinSwiftUI: the alert \"\(alert.title)\" could not be shown: \(bridgeLastError())")
        }
    }

    /// The alert holds its accessory until it completes; the session holds
    /// the bridge's handle to it, which stays valid after it has closed.
    public func presentAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                             completion: @escaping @MainActor (AlertResult) -> Void) -> (any PlatformAlertSession)? {
        let parent = window.map { Self.window($0, "BridgePlatform.presentAlert") }
        let context = PendingCallbacks.register(AlertCompletion(accessory: alert.accessory, completion: completion))
        let arena = CallArena()
        let session = withExtendedLifetime(arena) {
            bridge.wsu_alert_present(parent?.handle, Self.convert(alert, arena: arena), { context, index, suppressed in
                guard let entry = PendingCallbacks.take(context, as: AlertCompletion.self) else { return }
                MainActor.assumeIsolated { entry.completion(AlertResult(button: Int(index), isSuppressed: suppressed)) }
            }, context)
        }
        guard let session else {
            PendingCallbacks.withdraw(context)
            return nil
        }
        return BridgeAlertSession(handle: session)
    }

    public func runModalAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?) -> AlertResult {
        let parent = window.map { Self.window($0, "BridgePlatform.runModalAlert") }
        let arena = CallArena()
        var suppressed = false
        let index = withExtendedLifetime(arena) {
            bridge.wsu_alert_run_modal(parent?.handle, Self.convert(alert, arena: arena), &suppressed)
        }
        checkImplemented("wsu_alert_run_modal")
        precondition(index >= 0, "WinSwiftUI: the alert \"\(alert.title)\" could not be shown: \(bridgeLastError())")
        return AlertResult(button: Int(index), isSuppressed: suppressed)
    }

    private final class PathReceiver {
        var paths: [String] = []
    }

    public func runFileDialog(_ options: FileDialogOptions, parent: (any PlatformWindow)?) -> FileDialogResult? {
        let parentWindow = parent.map { Self.window($0, "BridgePlatform.runFileDialog") }
        let arena = CallArena()
        var c = WSUFileDialog()
        c.is_save = options.isSave
        c.title = arena.string(options.title)
        c.prompt = arena.string(options.prompt)
        c.message = arena.string(options.message)
        c.directory = arena.string(options.directory)
        c.file_name = arena.string(options.fileName)
        c.types = UnsafePointer(arena.array(options.types.map { type in
            WSUFileType(name: arena.string(type.name), extensions: UnsafePointer(arena.strings(type.extensions)),
                        extension_count: Int32(type.extensions.count), is_package: type.isPackage)
        }))
        c.type_count = Int32(options.types.count)
        c.allows_other_types = options.allowsOtherTypes
        c.can_choose_files = options.canChooseFiles
        c.can_choose_directories = options.canChooseDirectories
        c.allows_multiple = options.allowsMultipleSelection
        c.can_create_directories = options.canCreateDirectories
        c.option_titles = UnsafePointer(arena.strings(options.options.map(\.title)))
        let values = arena.array(options.options.map(\.isOn))
        c.option_values = values
        c.option_count = Int32(options.options.count)

        let receiver = PathReceiver()
        let context = PendingCallbacks.register(receiver)
        let confirmed = withExtendedLifetime(arena) {
            bridge.wsu_file_dialog_run(parentWindow?.handle, &c, { context, path in
                guard let receiver = PendingCallbacks.peek(context, as: PathReceiver.self), let path else { return }
                receiver.paths.append(String(cString: path))
            }, context)
        }
        PendingCallbacks.withdraw(context)
        checkImplemented("wsu_file_dialog_run")
        guard confirmed else { return nil }
        let states = (0..<options.options.count).map { values?[$0] ?? false }
        return FileDialogResult(paths: receiver.paths, optionStates: states)
    }

    private final class ColorPanelHandler {
        var changed: (@MainActor (PlatformColor) -> Void)?
    }

    /// The colour panel is the app's one panel: its context is one handler
    /// that lives as long as the process, given the latest closure.
    private static let colorPanel = ColorPanelHandler()
    private static let colorPanelContext = Unmanaged.passRetained(colorPanel).toOpaque()

    public func showColorPanel(initial: PlatformColor, supportsAlpha: Bool,
                               changed: @escaping @MainActor (PlatformColor) -> Void) {
        Self.colorPanel.changed = changed
        bridge.wsu_color_panel_show(WSUColor(initial), supportsAlpha, { context, color in
            MainActor.assumeIsolated {
                Unmanaged<ColorPanelHandler>.fromOpaque(context!).takeUnretainedValue().changed?(PlatformColor(color))
            }
        }, Self.colorPanelContext)
        checkImplemented("wsu_color_panel_show")
    }

    public func hideColorPanel() {
        bridge.wsu_color_panel_hide()
        checkImplemented("wsu_color_panel_hide")
    }

    // MARK: Graphics

    /// Superseded: the Metal shim makes the Direct3D device itself.
    public var graphicsDevice: UnsafeMutableRawPointer? { nil }
}

/// Called by CWSUBridge's initializer before `main`, on the main thread.
@_cdecl("wsu_bridge_platform_install")
public func wsuBridgePlatformInstall() {
    MainActor.assumeIsolated {
        BridgePlatform.installAsDefault()
        BridgeWebEngine.installAsDefault()
    }
}

/// An alert shown without waiting, which the app can close: the bridge's
/// counted reference to it, released with the session.
@MainActor
public final class BridgeAlertSession: PlatformAlertSession {
    public let handle: OpaquePointer

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    nonisolated deinit {
        disposeOnMainQueue(handle) { bridge.wsu_release(UnsafeMutableRawPointer($0)) }
    }

    /// The completion gets `button` (-1 for none) and the suppression check
    /// box as it is, before this returns or later. Nothing happens once the
    /// alert has closed.
    public func dismiss(button: Int) {
        bridge.wsu_alert_dismiss(handle, Int32(clamping: button))
    }
}
