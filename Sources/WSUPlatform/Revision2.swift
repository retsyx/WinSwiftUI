import Foundation
import ShimSupport

// The members version 2 of the seam added (Bridge/include/WSUBridge.h; the
// rulings are in Bridge/INTERFACE-RULINGS.md), as defaults that stop with
// the member's name. A platform that has not implemented one yet keeps
// compiling and traps when it is used. The headless platform implements
// every one of them.

extension PlatformServices {
    public var applicationIcon: (any PlatformImage)? {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var badgeLabel: String? {
        get { unimplemented() }
        set { unimplemented() }
    }

    public func windowContentInsets(for style: WindowStyle, hasMenuBar: Bool) -> PlatformInsets {
        unimplemented()
    }

    public func textLineRect(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize, index: Int) -> CGRect {
        unimplemented()
    }

    public func presentAlert(_ alert: PlatformAlert, in window: (any PlatformWindow)?,
                             completion: @escaping @MainActor (AlertResult) -> Void) -> (any PlatformAlertSession)? {
        unimplemented()
    }
}

extension PlatformWindow {
    public var theme: PlatformTheme {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var maximumContentSize: CGSize {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var contentInsets: PlatformInsets { unimplemented() }

    public func clearFocus() {
        unimplemented()
    }

    /// The amendment to version 2 (`wsu_window_element_at`).
    public func element(at point: CGPoint) -> (any PlatformElement)? {
        unimplemented()
    }

    /// The second amendment to version 2 (`wsu_window_set_full_screen`).
    public var isFullScreen: Bool { unimplemented() }

    /// The second amendment to version 2 (`wsu_window_set_full_screen`).
    public func setFullScreen(_ fullScreen: Bool) {
        unimplemented()
    }

    public func setSheetSize(_ size: CGSize, for content: any PlatformElement) {
        unimplemented()
    }
}

extension PlatformMenu {
    public func dismiss() {
        unimplemented()
    }
}

extension PlatformElement {
    public func renderImage(scale: Double) -> (any PlatformImage)? {
        unimplemented()
    }
}

extension PlatformScrollElement {
    public var showsHorizontalIndicator: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var showsVerticalIndicator: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }
}

extension PlatformControl {
    public var disabledItems: IndexSet {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var contentInsets: PlatformInsets { unimplemented() }
}

extension PlatformField {
    public var wrapsLines: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var textInsets: PlatformInsets? {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var showsHorizontalScroller: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    public var showsVerticalScroller: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    public func scrollRangeToVisible(_ range: NSRange) {
        unimplemented()
    }

    public func lineRect(containing index: Int) -> CGRect {
        unimplemented()
    }
}
