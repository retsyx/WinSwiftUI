import WSUAppKit
import WSUObjectiveC
import XCTest

// Code written the way Mac applications write it. Nothing here runs: most of
// it would reach the platform layer. It only has to compile, which is what
// tells us the declarations have Apple's shapes. Each piece is modelled on a
// pattern in LAD that the LAD build cannot check until SwiftUI's declarations
// exist, because the pattern sits inside a SwiftUI type.

// MARK: Isolation as Objective-C imports it

/// A plain class reading main-actor state of an AppKit object. On macOS this
/// is at most a warning, because AppKit's isolation is preconcurrency.
private final class ColorCoordinator: NSObject {
    var last: NSColor?
    func colorChanged(_ sender: NSColorWell) { last = sender.color }
}

private final class ObservingView: NSView {
    private var observers: [NSObjectProtocol] = []
    private var monitor: Any?
    private var tracking: NSTrackingArea?
    private var visibility: NSKeyValueObservation?
    private var pressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("View orientation")
        setAccessibilityIdentifier("orientation")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override var isOpaque: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 108) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {}
    override func layout() { super.layout() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties() }
    override func accessibilityChildren() -> [Any]? { [] }

    private func clearPress() { pressed = false }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let newWindow {
            // No `MainActor.assumeIsolated`: a warning on macOS, not an error.
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: newWindow, queue: .main) { [weak self] _ in
                    self?.clearPress()
                })
            observers.append(NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clearPress() }
                })
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.update(with: event) }
            return event
        }
        visibility = window.observe(\.isVisible) { [weak self] window, _ in
            MainActor.assumeIsolated {
                if window.isVisible { self?.needsDisplay = true }
            }
        }
        _ = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
             NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification, NSWindow.didMoveNotification,
             NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.willMiniaturizeNotification,
             NSApplication.didBecomeActiveNotification, NSApplication.didChangeScreenParametersNotification,
             NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
             NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification]
        _ = NSWorkspace.shared.notificationCenter
        if window.isKeyWindow, window.occlusionState.contains(.visible), !window.isMiniaturized,
           !isHiddenOrHasHiddenAncestor, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp], owner: self))
    }

    private func update(with event: NSEvent) {
        guard let window, window.isKeyWindow, NSApp.isActive, event.window == nil || event.window === window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point), let content = window.contentView,
              let hit = content.hitTest(convert(point, to: content.superview)) else { return }
        if hit === self || hit.isDescendant(of: self), NSEvent.pressedMouseButtons == 0 {
            if NSCursor.current === NSCursor.closedHand { NSCursor.arrow.set() } else { NSCursor.openHand.set() }
        }
        _ = convertToBacking(bounds).size
        _ = window.convertToScreen(convert(bounds, to: nil))
        _ = layer as? CAMetalLayer
    }

    override func cursorUpdate(with event: NSEvent) { update(with: event) }
    override func flagsChanged(with event: NSEvent) { super.flagsChanged(with: event) }
    override func mouseEntered(with event: NSEvent) { update(with: event) }
    override func mouseMoved(with event: NSEvent) { update(with: event) }
    override func mouseExited(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) { if let menu = menu(for: event) { menu.popUp(positioning: nil, at: .zero, in: self) } }
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        window?.makeKeyAndOrderFront(nil)
        if event.clickCount == 2, let window { window.performZoom(nil) } else { window?.performDrag(with: event) }
        if event.modifierFlags.contains(.command), event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {}
    }

    override func scrollWheel(with event: NSEvent) {
        _ = event.scrollingDeltaX + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.055)
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled { _ = event.magnification }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "f": break
        default: super.keyDown(with: event)
        }
    }

    override func resignFirstResponder() -> Bool { super.resignFirstResponder() }
    override func becomeFirstResponder() -> Bool { super.becomeFirstResponder() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { super.performKeyEquivalent(with: event) }
    override func viewWillMove(toSuperview newSuperview: NSView?) { super.viewWillMove(toSuperview: newSuperview) }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "Viewport")
        let export = menu.addItem(withTitle: "Export", action: Selector("menuExport:"), keyEquivalent: "")
        export.target = self
        export.representedObject = 3
        export.isEnabled = true
        export.tag = 1
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let views = NSMenu(title: "Standard Views")
        let viewsItem = menu.addItem(withTitle: "Standard Views", action: nil, keyEquivalent: "")
        viewsItem.submenu = views
        menu.autoenablesItems = false
        return menu
    }

    func menuExport(_ sender: NSMenuItem) {
        _ = sender.representedObject as? Int
        _ = sender.tag
    }

    // Drag destination.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingDestinationWindow === window, sender.draggingSource != nil,
              sender.draggingPasteboard.availableType(from: registeredDraggedTypes) != nil,
              let operation = [NSDragOperation.move, .generic, .private, .copy].first(where: sender.draggingSourceOperationMask.contains)
        else { return [] }
        _ = sender.draggingSequenceNumber
        _ = visibleRect.contains(convert(sender.draggingLocation, from: nil))
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {}
    override func draggingEnded(_ sender: any NSDraggingInfo) {}
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {}
}

// MARK: Subclasses

@MainActor
private final class EditorView: NSTextView {
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .png, .tiff] + super.readablePasteboardTypes
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.keyCode == 36 {
            insertNewline(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) { super.paste(sender) }
    override func pasteAsPlainText(_ sender: Any?) { super.pasteAsPlainText(sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == Selector("paste:") || item.action == Selector("pasteAsPlainText:") { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        super.readSelection(from: pboard, type: type)
    }
}

private final class ActivityPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class Well: NSColorWell {
    override func activate(_ exclusive: Bool) {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        super.activate(exclusive)
        guard let host = window, let screen = host.screen ?? NSScreen.main else { return }
        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        let frame = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        if panel.frame != frame { panel.setFrame(frame, display: panel.isVisible) }
        panel.orderOut(nil)
        _ = isActive
    }

    override func deactivate() { super.deactivate() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow() }
}

private final class DoubleClickImageView: NSImageView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
}

private final class SplitView: NSSplitView, NSSplitViewDelegate {
    private let pane = NSView()

    init() {
        super.init(frame: .zero)
        isVertical = false
        dividerStyle = .thin
        delegate = self
        pane.autoresizesSubviews = false
        pane.translatesAutoresizingMaskIntoConstraints = true
        addArrangedSubview(pane)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { super.mouseDown(with: event) }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {}
    func splitViewDidResizeSubviews(_ notification: Notification) { _ = arrangedSubviews.map(\.frame) }
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, bounds.minY + dividerThickness)
    }
}

@MainActor
private final class HelpController: NSWindowController {
    init() { super.init(window: nil) }
    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        if window == nil {
            let help = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 560, height: 480)),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            help.title = "Help"
            help.identifier = NSUserInterfaceItemIdentifier("Help")
            help.isReleasedWhenClosed = false
            help.isRestorable = false
            help.tabbingMode = .disallowed
            help.contentMinSize = NSSize(width: 520, height: 420)
            help.center()
            window = help
        }
        super.showWindow(sender)
        if window?.isMiniaturized == true { window?.deminiaturize(sender) }
    }
}

private final class HandleElement: NSAccessibilityElement {
    private weak var view: ObservingView?

    init(view: ObservingView) {
        self.view = view
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel("Handle")
        setAccessibilityEnabled(true)
        setAccessibilityParent(view)
    }

    override func accessibilityFrame() -> NSRect { view?.accessibilityFrame() ?? .zero }
    override func accessibilityPerformPress() -> Bool { view != nil }
}

/// A stand-in for a drag, as an application's tests write one. It is a plain
/// class, not a main-actor one, and gives every requirement of the protocol.
private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = [.copy, .move]
    var draggingLocation: NSPoint = .zero
    var draggedImageLocation: NSPoint = .zero
    let draggedImage: NSImage? = nil
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any?
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}

    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        let objects = draggingPasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []
        for (index, object) in objects.enumerated() {
            guard let writer = object as? any NSPasteboardWriting else { continue }
            var stop: ObjCBool = false
            block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
            if stop.boolValue { break }
        }
    }
}

// MARK: Delegates

@MainActor
private final class EditorCoordinator: NSObject, NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        _ = (notification.object as? NSTextView)?.string
    }
}

@MainActor
private final class PanelController: NSObject, NSWindowDelegate, NSOpenSavePanelDelegate {
    func windowWillClose(_ notification: Notification) {
        (notification.object as? NSWindow)?.contentView = nil
    }

    func panel(_ sender: Any, willExpand expanding: Bool) {}
}

private final class FieldOwner: NSView, NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {}
    func controlTextDidEndEditing(_ notification: Notification) {}

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case Selector("insertNewline:"):
            NSSound.beep()
            textView.selectAll(nil)
            return true
        case Selector("cancelOperation:"):
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        if let icon = NSImage(data: Data()) {
            NSApp.applicationIconImage = icon
            NSApp.dockTile.display()
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp?.activate(ignoringOtherApps: true)
        NSApp.keyWindow?.performClose(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {}
}

// MARK: Free-standing uses

@MainActor
private func makeEditor(delegate: EditorCoordinator, fields: FieldOwner) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    let editor = EditorView(frame: scroll.contentView.bounds)
    editor.isRichText = false
    editor.importsGraphics = false
    editor.allowsUndo = true
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isEditable = false
    editor.isSelectable = true
    editor.usesFindPanel = true
    editor.drawsBackground = false
    editor.backgroundColor = .clear
    editor.backgroundColor = .textBackgroundColor
    editor.textColor = .labelColor
    editor.font = .systemFont(ofSize: 12)
    editor.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    editor.font = .systemFont(ofSize: NSFont.systemFontSize)
    editor.textContainerInset = NSSize(width: 5, height: 0)
    editor.textContainer?.lineFragmentPadding = 0
    editor.textContainer?.widthTracksTextView = true
    editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
    editor.isHorizontallyResizable = false
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.minSize = NSSize(width: 0, height: 160)
    editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.setAccessibilityLabel("Design prompt")
    editor.delegate = delegate
    editor.delegate = nil
    scroll.documentView = editor
    if let existing = scroll.documentView as? EditorView, existing.string != "x" {
        let range = existing.selectedRange()
        existing.string = "x"
        existing.setSelectedRange(NSRange(location: min(range.location, 1), length: 0))
        existing.undoManager?.removeAllActions()
        existing.insertText("y", replacementRange: range)
        existing.sizeToFit()
        _ = existing.window?.firstResponder !== existing
        _ = existing.isFieldEditor
    }

    let field = NSTextField()
    let label = NSTextField(labelWithString: "")
    field.isEditable = true
    field.isSelectable = true
    field.isBezeled = false
    field.isBordered = false
    field.drawsBackground = false
    field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    field.focusRingType = .none
    field.delegate = fields
    field.cell?.usesSingleLineMode = true
    field.cell?.lineBreakMode = .byTruncatingTail
    field.stringValue = "1"
    field.selectText(nil)
    if let fieldEditor = field.currentEditor() as? NSTextView { fieldEditor.string = "2" }
    label.font = .systemFont(ofSize: 12)
    label.textColor = NSColor.controlAccentColor
    if field.isEditable, field.isEnabled {}

    let clip = scroll.contentView
    clip.postsFrameChangedNotifications = true
    clip.postsBoundsChangedNotifications = true
    var next = clip.bounds
    next.origin.y += 1
    let origin = clip.constrainBoundsRect(next).origin
    clip.scroll(to: origin)
    scroll.reflectScrolledClipView(clip)
    _ = clip.visibleRect.intersection(clip.bounds)
    return scroll
}

@MainActor
private func runPanels(owner: NSWindow, controller: PanelController) async {
    let alert = NSAlert()
    alert.messageText = "Allow?"
    alert.informativeText = "Details"
    alert.alertStyle = .informational
    alert.addButton(withTitle: "Deny")
    let discard = alert.addButton(withTitle: "Don’t Save")
    discard.keyEquivalent = "d"
    discard.keyEquivalentModifierMask = [.command]
    alert.showsSuppressionButton = true
    alert.suppressionButton?.title = "Remember"
    alert.suppressionButton?.state = .off
    alert.accessoryView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 170))
    alert.window.title = "Permission"
    alert.window.styleMask.insert(.closable)
    alert.window.standardWindowButton(.closeButton)?.isEnabled = true
    alert.window.level = .modalPanel
    for button in alert.buttons {
        button.target = controller
        button.action = Selector("clicked:")
    }
    if owner.attachedSheet == nil {
        alert.beginSheetModal(for: owner) { response in
            switch response {
            case .alertFirstButtonReturn, .alertSecondButtonReturn: break
            default: break
            }
        }
    }
    if let parent = alert.window.sheetParent { parent.endSheet(alert.window, returnCode: .abort) }
    alert.runModal()
    let response = await alert.beginSheetModal(for: owner)
    if response == .alertFirstButtonReturn { return }

    let save = NSSavePanel()
    save.identifier = NSUserInterfaceItemIdentifier("Save")
    save.title = "Save"
    save.prompt = "Save New"
    save.allowedContentTypes = []
    save.allowsOtherFileTypes = true
    save.isExtensionHidden = false
    save.directoryURL = URL(fileURLWithPath: "/")
    save.accessoryView = NSView(frame: .zero)
    let label: String = save.nameFieldLabel
    save.nameFieldLabel = label
    save.nameFieldStringValue = "name"
    save.delegate = controller
    save.delegate = nil
    if save.isExpanded, !save.inLiveResize, save.runModal() == .OK, let url = save.url { _ = url }
    let result = await save.beginSheetModal(for: owner)
    guard result == .OK else { return }

    let open = NSOpenPanel()
    open.allowsMultipleSelection = true
    open.canChooseDirectories = false
    open.canChooseFiles = true
    open.canCreateDirectories = true
    if open.runModal() == .OK { _ = open.urls }
    let accepted = await withCheckedContinuation { continuation in
        open.begin { continuation.resume(returning: $0 == .OK) }
    }
    if !accepted { open.cancel(nil) }
}

@MainActor
private func buildOptions(in container: NSView, target: AnyObject) {
    let printing = NSButton(checkboxWithTitle: "For 3D printing", target: nil, action: nil)
    printing.state = printing.state == .on ? .off : .on
    printing.target = target
    printing.action = Selector("changed")
    let stack = NSStackView(views: [printing])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
        stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -8),
        stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
    ])
    let image = DoubleClickImageView()
    image.imageScaling = .scaleProportionallyUpOrDown
    image.imageAlignment = .alignCenter
    image.unregisterDraggedTypes()
    image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    image.image = nil
    let well = Well(frame: .zero)
    well.colorWellStyle = .default
    well.supportsAlpha = false
    well.target = target
    well.action = Selector("colorChanged:")
    if !well.color.isEqual(NSColor.black) { well.color = .black }
    well.deactivate()
    container.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("public.jpeg")])
    let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    let event = NSApp.currentEvent
    _ = modifiers.contains(.shift) || (event?.type == .keyDown && event?.modifierFlags.contains(.shift) == true)
    switch NSApp.currentEvent?.type {
    case .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel, .magnify: break
    default: break
    }
}

/// Uses outside the main actor: pasteboards, colours, fonts, images, paths
/// and the text system are not main-actor types.
private enum Background {
    static let textTypes: [NSPasteboard.PasteboardType] = [.string, .rtf, .rtfd, .html, .tabularText]

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL]? {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty,
              items.allSatisfy({ $0.types.contains(.fileURL) }),
              let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
              objects.count == items.count else { return nil }
        _ = items.first?.data(forType: .png)
        return objects.compactMap { $0 as? URL }
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    static func linear(_ color: NSColor) -> [CGFloat] {
        let color = color.usingColorSpace(.extendedSRGB) ?? color
        let hover = color.blended(withFraction: 0.25, of: .white) ?? color
        _ = hover.withAlphaComponent(0.5).cgColor
        _ = NSColor(calibratedRed: 1, green: 0.86, blue: 0.64, alpha: 1)
        _ = NSColor(calibratedWhite: 0.22, alpha: 1)
        _ = [NSColor.black, .darkGray, .lightGray, .white, .clear, .labelColor, .controlAccentColor]
        return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
    }

    static func draw(label: String) {
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.transformStruct = NSAffineTransformStruct(m11: 1, m12: 0, m21: 0, m22: 1, tX: 0, tY: 0)
        transform.concat()
        let path = NSBezierPath(rect: NSRect(x: -1, y: -1, width: 2, height: 2))
        path.windingRule = .evenOdd
        path.append(NSBezierPath(ovalIn: .zero))
        path.append(NSBezierPath(roundedRect: .zero, xRadius: 6, yRadius: 6))
        path.move(to: .zero)
        path.line(to: NSPoint(x: 1, y: 1))
        path.close()
        path.lineWidth = 2
        path.lineCapStyle = .round
        _ = path.miterLimit
        _ = path.cgPath
        _ = path.contains(.zero)
        path.addClip()
        NSColor.white.setFill()
        NSColor.black.setStroke()
        path.fill()
        path.stroke()
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.13, alpha: 1),
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: -size.width / 2, y: -size.height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    static func lineFraction(of content: String, font: NSFont, width: CGFloat) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let storage = NSTextStorage(string: content, attributes: [.font: font, .paragraphStyle: paragraph])
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: 1), actualCharacterRange: nil)
        guard height > 0, glyphs.location < layout.numberOfGlyphs else { return 0 }
        return layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).midY / height
    }

    static func encode(_ image: NSImage) -> CGImage? {
        _ = NSImage(contentsOf: URL(fileURLWithPath: "/"))
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func setIcon(_ icon: NSImage, at url: URL) -> Bool {
        NSWorkspace.shared.open(url)
        return NSWorkspace.shared.setIcon(icon, forFile: url.path, options: [])
    }
}

final class MacSourceCompatibilityTests: XCTestCase {
    /// The file compiling is the test. This checks one thing that is cheap to
    /// run: the registry name of an action matches what `#selector` lowers to.
    func testStandardActionNames() {
        MainActor.assumeIsolated {
            let view = NSView(frame: .zero)
            XCTAssertTrue(_objcResponds(view, to: Selector("insertNewline:")))
            XCTAssertTrue(_objcResponds(view, to: Selector("cancelOperation:")))
            _ = ColorCoordinator()
        }
    }
}
