import Foundation
import WSUCoreGraphics

/// A platform that shows nothing, records everything it is asked to show,
/// and lets a test act as the user. It makes the AppKit and SwiftUI layers
/// testable without a window.
///
/// Install it with `Platform.install(HeadlessPlatform())`. Read back what
/// the layers above did through the recorded windows, elements, menus and
/// presentations; act as the user through the `user…` methods on windows,
/// controls, fields, menus, presentations and drag sessions.
///
/// Changes made through the protocols call no handler, with the exceptions
/// the protocols' comments state or imply: `focus()` and `clearFocus()` call
/// `focusChanged`; a focused element that is hidden, disabled, made
/// unfocusable or taken out of its window loses focus (`focusChanged(false)`,
/// and a field's open edit session ends); a press whose handling or
/// capturing element is hidden, disabled or taken out of its window, or
/// whose window is hidden, minimized or closed, is cancelled
/// (`pointerCanceled`, see `InputHandlers`); a scroll element's `setOffset`
/// and `setAxes` call `offsetChanged` when the offset moves; showing a menu
/// calls its `willOpen`, and dismissing one its `closed`; dismissing a
/// popover, or deactivating its window, calls its `dismissed`; dismissing an
/// alert calls its completion; window changes are reported to the window's
/// delegate, and activation changes to the application's. Where the seam
/// lets a call's report come during the call or later, the headless platform
/// makes it during the call. Only the simulated user calls the other
/// handlers.
@MainActor
public final class HeadlessPlatform: PlatformServices {
    public init() {}

    // MARK: Settings a test may change

    /// A character's width as a multiple of its font size.
    public var characterWidthFactor: Double = 0.6
    /// A line's height as a multiple of the largest font size on it.
    public var lineHeightFactor: Double = 1.2
    /// Text is measured with Core Graphics's text engine, which makes the
    /// bridge's decisions with DirectWrite (WSUCoreGraphics's Text.swift),
    /// instead of `HeadlessTextLayout`'s arithmetic: for tests that compare
    /// text laid out in-process with the platform's. Off by default; on for
    /// an app's own tests (`Platform.environmentVariable`).
    public var measuresTextWithDirectWrite = false
    /// The title bar height of a titled window, in points.
    public var titleBarHeight: Double = 32
    /// The height of a window's menu bar, in points, which sits between the
    /// title bar and the content area as the bridge puts it. Zero, the
    /// default, keeps frames as they were before menu bars took room.
    public var menuBarHeight: Double = 0
    /// The width of the border at a window's sides and bottom, in points
    /// (none for a borderless window). Zero by default.
    public var windowBorderWidth: Double = 0
    /// The content size of a new window.
    public var defaultContentSize = CGSize(width: 800, height: 600)
    /// The longest time from one press to the next that still counts toward
    /// a multiple click, in seconds. The next press may come at exactly this interval.
    public var doubleClickInterval: Double = 0.5
    /// How far, in points along each axis, a press may be from the previous
    /// one and still count toward a multiple click.
    public var doubleClickDistance: Double = 2
    /// What `open(_:)` and `revealInFileManager(_:)` return.
    public var opensSucceed = true
    public var appearance = SystemAppearance(isDark: false, accent: PlatformColor(red: 0, green: 120 / 255, blue: 212 / 255))
    public var screens = [
        ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   workArea: CGRect(x: 0, y: 0, width: 1920, height: 1040), scale: 1, isPrimary: true),
    ]

    // MARK: Clock

    /// Seconds on the platform's monotonic clock, which only
    /// `advanceClock(by:)` moves. Events carry it as their timestamp.
    public private(set) var now: Double = 0

    public func advanceClock(by seconds: Double) {
        precondition(seconds >= 0, "HeadlessPlatform.advanceClock: the clock does not go back")
        now += seconds
    }

    struct Press {
        var window: ObjectIdentifier
        var location: CGPoint
        var button: PointerButtons
        var time: Double
        var count: Int
    }

    private(set) var lastPress: Press?

    /// The click count of a new press: one more than the last press's when
    /// it is the same button in the same window, within the double-click
    /// interval and distance; otherwise 1.
    func registerPress(in window: HeadlessWindow, at location: CGPoint, button: PointerButtons) -> Int {
        var count = 1
        if let last = lastPress, last.window == ObjectIdentifier(window), last.button == button,
           now - last.time <= doubleClickInterval,
           abs(Double(location.x - last.location.x)) <= doubleClickDistance,
           abs(Double(location.y - last.location.y)) <= doubleClickDistance {
            count = last.count + 1
        }
        lastPress = Press(window: ObjectIdentifier(window), location: location, button: button, time: now, count: count)
        return count
    }

    // MARK: Application

    public private(set) var options: ApplicationOptions?
    /// Held strongly.
    public private(set) var delegate: (any PlatformApplicationDelegate)?
    public private(set) var isLaunched = false
    public private(set) var isTerminated = false
    /// A Mac's convention unless a test asks for Windows'.
    public var quitsWithLastWindow = false
    public private(set) var theme: PlatformTheme = .system
    private var isRunning = false

    /// What the app is started to open, if anything: given to the delegate
    /// before it hears that the app has launched.
    public var launchURLs: [URL] = []

    /// The first half of `run`: records the options and delegate and calls
    /// `applicationDidLaunch`, then returns.
    public func launch(_ options: ApplicationOptions = ApplicationOptions(displayName: "Headless"),
                       delegate: any PlatformApplicationDelegate) {
        precondition(!isLaunched, "HeadlessPlatform.launch: the platform was already launched")
        self.options = options
        self.delegate = delegate
        theme = options.theme
        isLaunched = true
        if !launchURLs.isEmpty { delegate.application(open: launchURLs) }
        delegate.applicationDidLaunch()
    }

    /// Launches, then serves the main queue forever, calling
    /// `applicationWillWait` before each wait. Exits the process when the
    /// app terminates.
    public func run(_ options: ApplicationOptions, delegate: any PlatformApplicationDelegate) -> Never {
        isRunning = true
        launch(options, delegate: delegate)
        // Keeps the run loop from returning at once when nothing else is scheduled.
        let keepAlive = Timer(timeInterval: 1e9, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .default)
        while true {
            runPostedWork()
            self.delegate?.applicationWillWait()
            // The main queue is served inside the run loop, which does not
            // return for it, so each wait is bounded to come back to the top.
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }

    /// Consults `applicationShouldTerminate` unless `force`, then calls
    /// `applicationWillTerminate` and records the app as terminated. Windows
    /// are left as they are. Only under `run` does the process exit.
    public func terminate(force: Bool) {
        guard !isTerminated else { return }
        if !force, let delegate, !delegate.applicationShouldTerminate() { return }
        isTerminated = true
        delegate?.applicationWillTerminate()
        if isRunning { exit(0) }
    }

    public func setTheme(_ theme: PlatformTheme) {
        self.theme = theme
    }

    /// As set.
    public var applicationIcon: (any PlatformImage)?
    /// As set; empty is kept as given.
    public var badgeLabel: String?

    /// The app is active: one of its windows is the active window, or it was
    /// activated without one.
    public var isApplicationActive: Bool { activeWindow != nil || isActiveWithoutWindow }
    /// Whether the app is active through `activateWithoutWindow()`.
    var isActiveWithoutWindow = false

    /// Activation moves from `previous` (or none) to `next` (or none): the
    /// old window's loss, the app's change if there is one, the new
    /// window's gain, in the order the seam states.
    func moveActivation(to next: HeadlessWindow?) {
        let previous = activeWindow, wasActive = isApplicationActive
        guard previous !== next || isActiveWithoutWindow else { return }
        activeWindow = next
        isActiveWithoutWindow = false
        if let previous {
            previous.dismissPopoversOnDeactivation()
            previous.delegate?.window(previous, didChangeActivation: false)
        }
        if wasActive != isApplicationActive { delegate?.applicationDidChangeActive(next != nil) }
        if let next {
            next.endAttentionOnActivation()
            next.delegate?.window(next, didChangeActivation: true)
        }
    }

    /// The user switches to another app: the active window is deactivated,
    /// its popovers dismissed, and the app stops being active.
    public func userSwitchesToAnotherApplication() {
        moveActivation(to: nil)
    }

    /// Runs on the main queue soon, in order. `runPostedWork()` runs what is
    /// waiting at once. Any thread.
    public nonisolated func post(_ work: @escaping @MainActor @Sendable () -> Void) {
        postedWorkLock.lock()
        postedWork.append(work)
        postedWorkLock.unlock()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { _ = self?.runPostedWork() }
        }
    }

    private nonisolated let postedWorkLock = NSLock()
    private nonisolated(unsafe) var postedWork: [@MainActor @Sendable () -> Void] = []

    /// Runs posted work until none is left, including work posted meanwhile.
    /// Returns how many items ran.
    @discardableResult
    public func runPostedWork() -> Int {
        var count = 0
        while let work = takePostedWork() {
            work()
            count += 1
        }
        return count
    }

    private func takePostedWork() -> (@MainActor @Sendable () -> Void)? {
        postedWorkLock.lock()
        defer { postedWorkLock.unlock() }
        return postedWork.isEmpty ? nil : postedWork.removeFirst()
    }

    /// One turn of the UI loop: runs posted work, then calls `applicationWillWait`.
    public func simulateLoopTurn() {
        runPostedWork()
        delegate?.applicationWillWait()
    }

    /// The system asks the app to open files or URLs.
    public func userOpens(_ urls: [URL]) {
        delegate?.application(open: urls)
    }

    /// The user starts the app again with nothing to open.
    public func userReopens() {
        delegate?.applicationDidReopen()
    }

    /// Disks arrive or go, by the paths they are or were mounted at.
    public func simulateVolumes(mounted: [URL] = [], unmounted: [URL] = []) {
        delegate?.applicationVolumesDidChange(mounted: mounted, unmounted: unmounted)
    }

    /// The system's appearance changes: records it and calls
    /// `applicationAppearanceDidChange`.
    public func simulateAppearanceChange(to appearance: SystemAppearance) {
        self.appearance = appearance
        delegate?.applicationAppearanceDidChange()
    }

    // MARK: System

    public internal(set) var currentModifiers: Modifiers = []
    public internal(set) var currentPointerButtons: PointerButtons = []
    /// In screen coordinates: where the last pointer event happened. A
    /// change ends `setPointerHiddenUntilMoved`'s hiding.
    public internal(set) var pointerLocation: CGPoint = .zero {
        didSet {
            if pointerLocation != oldValue { isPointerHiddenUntilMoved = false }
        }
    }
    /// What `setPointerHidden` was last told.
    public private(set) var isPointerHiddenByCall = false
    /// What `setPointerHiddenUntilMoved` was last told, until the pointer
    /// moves.
    public private(set) var isPointerHiddenUntilMoved = false
    public var isPointerHidden: Bool { isPointerHiddenByCall || isPointerHiddenUntilMoved }

    public func setPointerHidden(_ hidden: Bool) {
        isPointerHiddenByCall = hidden
    }

    public func setPointerHiddenUntilMoved(_ hidden: Bool) {
        isPointerHiddenUntilMoved = hidden
    }

    /// The user moves the pointer to `point` on the screen, over none of
    /// the app's windows.
    public func userMovesPointerOutside(to point: CGPoint) {
        pointerLocation = point
    }
    public private(set) var beepCount = 0
    public private(set) var openedURLs: [URL] = []
    public private(set) var revealedPaths: [String] = []
    /// The programs of the machine the platform stands for, which open
    /// documents (HeadlessApplications.swift): a Mac's own unless a test
    /// says otherwise.
    public var applications = HeadlessApplication.stock
    /// The filename extensions, with their dots, of files that run when opened.
    public var programExtensions: Set<String> = [".command", ".sh", ".tool", ".scpt", ".exe", ".com", ".bat", ".cmd"]
    /// Every request to open files with a program, in order.
    public internal(set) var openings: [HeadlessOpening] = []

    /// The other programs that run (HeadlessPrograms.swift): none unless a
    /// test says so.
    public var programs: [PlatformProgram] = []
    /// The one of `programs` that is in front when this app is not.
    public var activeProgram: Int32?
    /// The programs this app let come forward, in order.
    public internal(set) var programsAllowedToActivate: [Int32] = []
    /// Whether the app may become active with no window, as one the user
    /// started may.
    public var activatesWithoutWindow = true
    /// Every request to start this program again, in order.
    public internal(set) var instances: [HeadlessInstance] = []
    let startDate = Date()
    /// Where the bundles that stand for `applications` are kept: a folder of
    /// this platform's own in the temporary directory, made by whoever
    /// writes the first. A test that looks at them gives a folder of its own.
    public var applicationBundlesFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("WSUHeadlessApplications-\(UUID().uuidString)", isDirectory: true)
    public let headlessClipboard = HeadlessClipboard()
    public var clipboard: any PlatformClipboard { headlessClipboard }

    public func beep() {
        beepCount += 1
    }

    public func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return opensSucceed
    }

    public func revealInFileManager(_ path: String) -> Bool {
        revealedPaths.append(path)
        return opensSucceed
    }

    // MARK: Windows

    /// Open windows, in the order they were made.
    public private(set) var windows: [HeadlessWindow] = []
    /// The active window, if any.
    public internal(set) var activeWindow: HeadlessWindow?

    func windowDidClose(_ window: HeadlessWindow) {
        windows.removeAll { $0 === window }
        if activeWindow === window { activeWindow = nil }
    }

    /// Terminates when the last window closed and the app does not keep
    /// running without windows.
    func lastWindowMayHaveClosed() {
        guard windows.isEmpty, isLaunched, let options, !options.keepsRunningWithoutWindows else { return }
        terminate(force: true)
    }

    // MARK: Making things

    /// A hidden window with the platform's default content size at the
    /// screen's origin.
    public func makeWindow(style: WindowStyle) -> any PlatformWindow {
        makeHeadlessWindow(style: style)
    }

    /// `makeWindow`, typed.
    public func makeHeadlessWindow(style: WindowStyle = [.titled, .closable, .minimizable, .resizable]) -> HeadlessWindow {
        let window = HeadlessWindow(platform: self, style: style)
        windows.append(window)
        return window
    }

    /// The top is `titleBarHeight` for a titled window that is neither
    /// borderless nor full-size-content, plus `menuBarHeight` with a menu
    /// bar; the sides and bottom are `windowBorderWidth`, except for a
    /// borderless window.
    public func windowContentInsets(for style: WindowStyle, hasMenuBar: Bool) -> PlatformInsets {
        let titled = style.contains(.titled) && !style.contains(.borderless) && !style.contains(.fullSizeContent)
        let border = style.contains(.borderless) ? 0 : windowBorderWidth
        return PlatformInsets(top: (titled ? titleBarHeight : 0) + (hasMenuBar ? menuBarHeight : 0),
                              leading: border, bottom: border, trailing: border)
    }

    public func makeContainer() -> any PlatformElement {
        HeadlessElement(platform: self, kind: .container)
    }

    public func makeText() -> any PlatformTextElement {
        HeadlessTextElement(platform: self)
    }

    public func makeShape() -> any PlatformShapeElement {
        HeadlessShapeElement(platform: self)
    }

    public func makeImageElement() -> any PlatformImageElement {
        HeadlessImageElement(platform: self)
    }

    public func makeCanvas() -> any PlatformCanvasElement {
        HeadlessCanvasElement(platform: self)
    }

    public func makeSwapChain() -> any PlatformSwapChainElement {
        HeadlessSwapChainElement(platform: self)
    }

    public func makeScroll() -> any PlatformScrollElement {
        HeadlessScrollElement(platform: self)
    }

    public func makeControl(_ kind: ControlKind) -> any PlatformControl {
        precondition(!Self.isFieldKind(kind), "HeadlessPlatform.makeControl: make a \(kind) with makeField")
        return HeadlessControl(platform: self, controlKind: kind)
    }

    public func makeField(_ kind: ControlKind) -> any PlatformField {
        precondition(Self.isFieldKind(kind), "HeadlessPlatform.makeField: a \(kind) is not a field; use makeControl")
        return HeadlessField(platform: self, controlKind: kind)
    }

    static func isFieldKind(_ kind: ControlKind) -> Bool {
        kind == .textField || kind == .secureField || kind == .textEditor
    }

    public func makeMenu(title: String) -> any PlatformMenu {
        HeadlessMenu(platform: self, title: title)
    }

    // MARK: Text

    var textLayout: HeadlessTextLayout {
        HeadlessTextLayout(characterWidthFactor: characterWidthFactor, lineHeightFactor: lineHeightFactor)
    }

    /// See `HeadlessTextLayout` for the arithmetic.
    public func measureText(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> CGSize {
        if measuresTextWithDirectWrite {
            let text = HeadlessPlatform.coreGraphicsText(runs, options)
            return CGContext.measureText(text.runs, options: text.options, proposed: proposed)
        }
        return textLayout.size(runs, options: options, proposed: proposed)
    }

    /// The text is laid out into lines as `measureText` lays it out. Each
    /// line is `lineHeightFactor × its largest font size` high, and its
    /// baseline is that line's ascent below its top: 3/4 of its height, as
    /// `metrics(for:)` gives for its largest font. Line `i` starts at the sum
    /// of the heights of the lines before it, plus `lineSpacing × i`. So:
    ///
    ///     first = 3/4 × h₀
    ///     last  = h₀ + … + hₙ₋₂ + lineSpacing × (n − 1) + 3/4 × hₙ₋₁
    ///
    /// for `n` kept lines of heights h₀ … hₙ₋₁. No runs give (0, 0).
    public func textBaselines(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize)
        -> (first: Double, last: Double) {
        if measuresTextWithDirectWrite {
            // The last baseline is the last font's descent above the bottom.
            let text = HeadlessPlatform.coreGraphicsText(runs, options)
            let first = CGContext.textFirstBaseline(text.runs, options: text.options, proposed: proposed)
            let height = CGContext.measureText(text.runs, options: text.options, proposed: proposed).height
            let descent = text.runs.last.map { CGContext.textLineMetrics($0.font).descent } ?? 0
            return (Double(first), Double(height - descent))
        }
        return textLayout.baselines(runs, options: options, proposed: proposed)
    }

    /// Runs and options as Core Graphics's text engine takes them, for
    /// measuring and for drawing (`HeadlessRendering`).
    static func coreGraphicsText(_ runs: [TextRun], _ options: TextLayoutOptions)
        -> (runs: [CGTextRun], options: CGTextOptions) {
        let converted = runs.map { run in
            CGTextRun(run.text, font: coreGraphicsFont(run.font), color: HeadlessRendering.color(run.color),
                      isUnderlined: run.isUnderlined, isStruckThrough: run.isStruckThrough, tracking: CGFloat(run.tracking),
                      backgroundColor: run.backgroundColor.map(HeadlessRendering.color))
        }
        let alignment: CGTextOptions.Alignment
        switch options.alignment {
        case .leading: alignment = .leading
        case .center: alignment = .center
        case .trailing: alignment = .trailing
        }
        let truncation: CGTextOptions.Truncation
        switch options.truncation {
        case .tail: truncation = .tail
        case .head: truncation = .head
        case .middle: truncation = .middle
        case .clip: truncation = .clip
        }
        return (converted, CGTextOptions(alignment: alignment, lineLimit: options.lineLimit, truncation: truncation,
                                         lineSpacing: CGFloat(options.lineSpacing)))
    }

    private static func coreGraphicsFont(_ font: FontDescription) -> CGTextFont {
        let design: CGTextFont.Design
        switch font.design {
        case .default: design = .default
        case .monospaced: design = .monospaced
        case .rounded: design = .rounded
        case .serif: design = .serif
        }
        return CGTextFont(family: font.family, size: CGFloat(font.size), weight: font.weight, isItalic: font.isItalic,
                          design: design, hasMonospacedDigits: font.hasMonospacedDigits)
    }

    /// From the line height `lineHeightFactor × size`: ascent 3/4 of it,
    /// descent 1/4, leading 0, cap height 1/2, x-height 3/8. Measuring with
    /// DirectWrite, the font's own.
    public func metrics(for font: FontDescription) -> FontMetrics {
        if measuresTextWithDirectWrite {
            let metrics = CGContext.textFontMetrics(Self.coreGraphicsFont(font))
            return FontMetrics(ascent: Double(metrics.ascent), descent: Double(metrics.descent), leading: Double(metrics.leading),
                               capHeight: Double(metrics.capHeight), xHeight: Double(metrics.xHeight),
                               lineHeight: Double(metrics.ascent + metrics.descent + metrics.leading))
        }
        return textLayout.metrics(for: font)
    }

    /// The lines are those of `measureText`: line `i` is at the sum of the
    /// heights of the lines before it plus `lineSpacing × i`, as high as it
    /// is, and as wide as its characters; aligned within the proposed width
    /// when that is finite, or else within the widest line.
    public func textLineRect(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize, index: Int) -> CGRect {
        textLayout.lineRect(runs, options: options, proposed: proposed, index: index)
    }

    // MARK: Images

    /// Nil when the sizes do not describe the data.
    public func makeImage(pixels: Data, width: Int, height: Int, bytesPerRow: Int, format: PixelFormat,
                          scale: Double) -> (any PlatformImage)? {
        guard width > 0, height > 0, bytesPerRow >= width * 4, scale > 0,
              pixels.count >= bytesPerRow * (height - 1) + width * 4 else { return nil }
        var bgra = Data(pixels.prefix(bytesPerRow * height))
        if bgra.count < bytesPerRow * height { bgra.append(Data(count: bytesPerRow * height - bgra.count)) }
        if format == .rgba8Premultiplied {
            bgra.withUnsafeMutableBytes { buffer in
                for y in 0..<height {
                    for x in 0..<width {
                        let offset = y * bytesPerRow + x * 4
                        buffer.swapAt(offset, offset + 2)
                    }
                }
            }
        }
        let bitmap = PlatformBitmap(width: width, height: height, bytesPerRow: bytesPerRow, data: bgra, scale: scale)
        return HeadlessImage(source: .pixels(format), size: CGSize(width: Double(width) / scale, height: Double(height) / scale),
                             scale: scale, pixels: bitmap)
    }

    /// Nil when the data is no image format the platform decodes, or the
    /// scale is not positive. The pixel size is read from the header and
    /// nothing is decoded; the size in points is the pixel size divided by
    /// `scale`.
    public func makeImage(encoded data: Data, scale: Double) -> (any PlatformImage)? {
        guard scale > 0, let (type, pixelSize) = HeadlessImageCoding.identify(data) else { return nil }
        return HeadlessImage(source: .encoded(type: type),
                             size: CGSize(width: Double(pixelSize.width) / scale, height: Double(pixelSize.height) / scale),
                             scale: scale, encodedData: data)
    }

    /// A placeholder `pointSize` square.
    public func makeSymbolImage(named name: String, pointSize: Double, weight: Int) -> (any PlatformImage)? {
        HeadlessImage(source: .symbol(name: name, weight: weight), size: CGSize(width: pointSize, height: pointSize))
    }

    /// A placeholder `pointSize` square.
    public func makeFileIcon(forPath path: String, pointSize: Double) -> (any PlatformImage)? {
        HeadlessImage(source: .fileIcon(path: path), size: CGSize(width: pointSize, height: pointSize))
    }

    // MARK: Popovers

    /// Every popover shown, in order.
    public private(set) var popovers: [HeadlessPopoverPresentation] = []

    /// Records the popover in the anchor's window. Fails when the anchor is
    /// in no visible window, or the content is already in a tree or shown.
    public func showPopover(_ content: any PlatformElement, size: CGSize, anchor: any PlatformElement,
                            anchorRect: CGRect, preferredEdge: PopoverEdge,
                            dismissed: @escaping @MainActor () -> Void) -> Bool {
        guard let content = content as? HeadlessElement, let anchor = anchor as? HeadlessElement else {
            preconditionFailure("HeadlessPlatform.showPopover: the content and anchor must be headless elements")
        }
        guard let window = anchor.headlessWindow, window.isVisible, content.parent == nil,
              content.hostWindow == nil, content.hostOrigin == nil else { return false }
        let popover = HeadlessPopoverPresentation(content: content, size: size, anchor: anchor, anchorRect: anchorRect,
                                                  preferredEdge: preferredEdge, window: window, dismissed: dismissed)
        popovers.append(popover)
        content.hostWindow = window
        content.hostOrigin = { [weak popover] in popover?.frameInWindow.origin ?? .zero }
        return true
    }

    /// Calls `dismissed`. Does nothing when the content is not shown.
    public func dismissPopover(_ content: any PlatformElement) {
        guard let popover = popovers.last(where: { $0.isShown && $0.content === content }) else { return }
        dismiss(popover)
    }

    public func setPopoverSize(_ size: CGSize, for content: any PlatformElement) {
        guard let popover = popovers.last(where: { $0.isShown && $0.content === content }) else { return }
        popover.size = size
        popover.sizes.append(size)
    }

    func dismiss(_ popover: HeadlessPopoverPresentation) {
        guard popover.isShown else { return }
        popover.isShown = false
        let window = popover.window
        popover.content.hostWindow = nil
        popover.content.hostOrigin = nil
        window?.revalidateInteraction()
        popover.dismissed()
    }

    // MARK: Alerts and dialogs

    /// Every alert shown, modal or not, in order.
    public private(set) var alerts: [HeadlessAlertPresentation] = []
    /// Alerts from `showAlert` not yet answered.
    public var pendingAlerts: [HeadlessAlertPresentation] { alerts.filter { !$0.isModal && !$0.isAnswered } }
    private var queuedAlertResults: [AlertResult] = []

    /// Every file dialog shown, in order.
    public private(set) var fileDialogs: [HeadlessFileDialogPresentation] = []
    private var queuedFileDialogResults: [FileDialogResult?] = []

    public func showAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                          completion: @escaping @MainActor (AlertResult) -> Void) {
        _ = presentAlert(alert, in: window, completion: completion)
    }

    /// Records the alert, which waits for the test to answer it, and returns
    /// its presentation, through which the app can dismiss it.
    public func presentAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                             completion: @escaping @MainActor (AlertResult) -> Void) -> (any PlatformAlertSession)? {
        let presentation = HeadlessAlertPresentation(alert: alert, window: window, isModal: false, completion: completion)
        alerts.append(presentation)
        return presentation
    }

    /// Whether an alert waiting for its answer is shown over `window`: one
    /// shown in it, or an app-wide one, which is over the active window, or
    /// else the first visible one (`wsu_alert_show`).
    func isShowingAlert(over window: HeadlessWindow) -> Bool {
        pendingAlerts.contains { alert in
            if let target = alert.window { return target === window }
            let usable = { (candidate: HeadlessWindow) in
                !candidate.isClosed && candidate.isVisible && !candidate.isMinimized
            }
            if let active = activeWindow, usable(active) { return active === window }
            return windows.first(where: usable) === window
        }
    }

    /// Queues the answer to the next `runModalAlert`.
    public func queueAlertResponse(_ result: AlertResult) {
        queuedAlertResults.append(result)
    }

    /// Queues the answer to the next `runModalAlert`: the button at `button`.
    public func queueAlertResponse(button: Int, suppressed: Bool = false) {
        queueAlertResponse(AlertResult(button: button, isSuppressed: suppressed))
    }

    /// Records the alert and returns the next queued response at once.
    /// Stops, naming the alert, when none is queued.
    public func runModalAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?) -> AlertResult {
        let presentation = HeadlessAlertPresentation(alert: alert, window: window, isModal: true, completion: nil)
        alerts.append(presentation)
        guard !queuedAlertResults.isEmpty else {
            fatalError("HeadlessPlatform.runModalAlert: the alert \"\(alert.title)\" was shown, but no response is "
                       + "queued. Call queueAlertResponse before the code that shows it.")
        }
        let result = queuedAlertResults.removeFirst()
        precondition(alert.buttons.indices.contains(result.button),
                     "HeadlessPlatform.runModalAlert: the queued response chooses button \(result.button), but the "
                     + "alert \"\(alert.title)\" has \(alert.buttons.count) buttons")
        presentation.result = result
        return result
    }

    /// Queues the answer to the next `runFileDialog`: the chosen paths, or
    /// nil for Cancel.
    public func queueFileDialogResponse(_ result: FileDialogResult?) {
        queuedFileDialogResults.append(result)
    }

    /// Records the dialog and returns the next queued response at once.
    /// Stops, naming the dialog, when none is queued.
    public func runFileDialog(_ options: FileDialogOptions, parent: (any PlatformWindow)?) -> FileDialogResult? {
        let presentation = HeadlessFileDialogPresentation(options: options, parent: parent)
        fileDialogs.append(presentation)
        guard !queuedFileDialogResults.isEmpty else {
            let name = (options.isSave ? "save" : "open") + " dialog" + (options.title.map { " \"\($0)\"" } ?? "")
            fatalError("HeadlessPlatform.runFileDialog: the \(name) was shown, but no response is queued. "
                       + "Call queueFileDialogResponse before the code that shows it.")
        }
        let result = queuedFileDialogResults.removeFirst()
        presentation.result = result
        return result
    }

    // MARK: Modal menus

    /// How the user answers a menu shown with `popUpModal`.
    public enum MenuResponse: Equatable, Sendable {
        /// Choose the item with the tag, in the menu or one of its submenus.
        case choose(tag: UInt64)
        /// Close the menu without choosing.
        case dismiss
    }

    private var queuedMenuResponses: [MenuResponse] = []

    /// Queues the answer to the next `popUpModal`, of any menu.
    public func queueMenuResponse(_ response: MenuResponse) {
        queuedMenuResponses.append(response)
    }

    /// The next queued answer to a modal menu. Stops, naming the menu, when
    /// none is queued.
    func takeMenuResponse(for menu: HeadlessMenu) -> MenuResponse {
        guard !queuedMenuResponses.isEmpty else {
            fatalError("HeadlessMenu.popUpModal: the menu \"\(menu.title)\" was shown, but no response is queued. "
                       + "Call queueMenuResponse before the code that shows it.")
        }
        return queuedMenuResponses.removeFirst()
    }

    /// The shared colour panel.
    public let colorPanel = HeadlessColorPanel()

    public func showColorPanel(initial: PlatformColor, supportsAlpha: Bool,
                               changed: @escaping @MainActor (PlatformColor) -> Void) {
        colorPanel.show(initial: initial, supportsAlpha: supportsAlpha, changed: changed)
    }

    public func hideColorPanel() {
        colorPanel.hide()
    }

    // MARK: Drag and drop

    /// The drag in progress, if any.
    public internal(set) var activeDrag: HeadlessDragSession?

    // MARK: Graphics

    /// Always nil.
    public var graphicsDevice: UnsafeMutableRawPointer? { nil }
}
