import Foundation
import XCTest

@testable import WSUPlatform

/// Collects what handlers saw, in order.
@MainActor
final class EventLog {
    private(set) var entries: [String] = []

    func add(_ entry: String) {
        entries.append(entry)
    }

    func clear() {
        entries.removeAll()
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x, y: y)
}

/// Records every window delegate call.
@MainActor
final class WindowDelegateRecorder: PlatformWindowDelegate {
    let log: EventLog
    let name: String
    var allowsClose = true

    init(_ name: String, log: EventLog) {
        self.name = name
        self.log = log
    }

    func windowShouldClose(_ window: any PlatformWindow) -> Bool {
        log.add("\(name).shouldClose")
        return allowsClose
    }

    func windowDidClose(_ window: any PlatformWindow) { log.add("\(name).didClose") }

    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) {
        log.add("\(name).active(\(isActive))")
    }

    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) {
        log.add("\(name).resize(\(HeadlessGeometry.format(size)))")
    }

    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) {
        log.add("\(name).move(\(HeadlessGeometry.format(origin)))")
    }

    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) { log.add("\(name).scale(\(scale))") }

    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) {
        log.add("\(name).minimized(\(isMinimized))")
    }

    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {
        log.add("\(name).occlusion(\(isVisible))")
    }

    func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool) {
        log.add("\(name).liveResize(\(isResizing))")
    }
}

/// Records every application delegate call.
@MainActor
final class AppDelegateRecorder: PlatformApplicationDelegate {
    let log: EventLog
    var allowsTermination = true

    init(log: EventLog) {
        self.log = log
    }

    func applicationDidLaunch() { log.add("launched") }

    func applicationShouldTerminate() -> Bool {
        log.add("shouldTerminate")
        return allowsTermination
    }

    func applicationWillTerminate() { log.add("willTerminate") }
    func application(open urls: [URL]) { log.add("open(\(urls.map(\.lastPathComponent).joined(separator: ",")))") }
    func applicationAppearanceDidChange() { log.add("appearance") }
    func applicationWillWait() { log.add("willWait") }
}

/// A platform with a shown, active 400 x 300 window, and helpers to build trees in it.
@MainActor
struct Fixture {
    let platform = HeadlessPlatform()
    let window: HeadlessWindow
    let log = EventLog()

    init(contentSize: CGSize = CGSize(width: 400, height: 300)) {
        window = platform.makeHeadlessWindow()
        window.contentSize = contentSize
        window.show(activating: true)
    }

    var root: HeadlessElement { window.rootElement }

    /// A container at `frame` under `parent` (the root by default).
    @discardableResult
    func container(_ frame: CGRect, in parent: HeadlessElement? = nil, name: String? = nil) -> HeadlessElement {
        let element = platform.makeContainer() as! HeadlessElement
        element.frame = frame
        if let name { element.accessibility.identifier = name }
        (parent ?? root).insertChild(element, at: nil)
        return element
    }

    /// A container whose pointer handlers log "name.down(x,y)" and so on,
    /// with locations in its own coordinates, returning `handles`.
    @discardableResult
    func target(_ name: String, _ frame: CGRect, in parent: HeadlessElement? = nil, handles: Bool = true)
        -> HeadlessElement {
        let element = container(frame, in: parent, name: name)
        logPointer(element, name, handles: handles)
        return element
    }

    func logPointer(_ element: HeadlessElement, _ name: String, handles: Bool = true) {
        let log = self.log
        element.input.pointerDown = { event in
            log.add("\(name).down\(HeadlessGeometry.format(event.location))")
            return handles
        }
        element.input.pointerUp = { event in
            log.add("\(name).up\(HeadlessGeometry.format(event.location))")
            return handles
        }
        element.input.pointerMoved = { event in
            log.add("\(name).moved\(HeadlessGeometry.format(event.location))")
            return handles
        }
    }

    func control(_ kind: ControlKind, _ frame: CGRect = rect(0, 0, 100, 32), in parent: HeadlessElement? = nil)
        -> HeadlessControl {
        let control = platform.makeControl(kind) as! HeadlessControl
        control.frame = frame
        (parent ?? root).insertChild(control, at: nil)
        return control
    }

    func field(_ kind: ControlKind = .textField, _ frame: CGRect = rect(0, 0, 200, 32),
               in parent: HeadlessElement? = nil) -> HeadlessField {
        let field = platform.makeField(kind) as! HeadlessField
        field.frame = frame
        (parent ?? root).insertChild(field, at: nil)
        return field
    }

    func menu(_ title: String, _ items: [MenuItem]) -> HeadlessMenu {
        let menu = platform.makeMenu(title: title) as! HeadlessMenu
        menu.items = items
        return menu
    }

    /// Logs a menu's willOpen, chosen and closed as "title.open", "title.chosen(tag)", "title.closed".
    func logMenu(_ menu: HeadlessMenu) {
        let log = self.log, title = menu.title
        menu.willOpen = { log.add("\(title).open") }
        menu.chosen = { log.add("\(title).chosen(\($0))") }
        menu.closed = { log.add("\(title).closed") }
    }
}
