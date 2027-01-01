import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// The standard Edit menu's Undo and Redo, which send `undo:` and `redo:` to
// the first responder, validated and titled by the window (work package
// 3.19; Sources/AppKit/Runtime/WindowActions.swift).

@MainActor
private final class EditorLog {
    static var view: NSTextView?
}

private struct Editor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(frame: .zero)
        view.allowsUndo = true
        EditorLog.view = view
        return view
    }
    func updateNSView(_ nsView: NSTextView, context: Context) {}
}

private struct EditorApp: App {
    var body: some Scene {
        WindowGroup { Editor().frame(width: 200, height: 100) }
    }
}

@MainActor
private func outline(_ menu: any PlatformMenu) -> [String] {
    menu.items.map { item in
        if item.isSeparator { return "---" }
        return item.title + (item.isEnabled ? "" : " (off)")
    }
}

@MainActor
final class EditMenuUndoTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        return platform
    }

    private func settle(_ runtime: _AppRuntime, _ platform: HeadlessPlatform) {
        for _ in 0..<3 {
            for window in runtime.windows { window.window.contentView?.layoutSubtreeIfNeeded() }
            platform.runPostedWork()
        }
    }

    func testUndoAndRedoFollowTheFirstRespondersUndoManager() throws {
        let platform = install()
        EditorLog.view = nil
        let runtime = _AppRuntime(EditorApp())
        runtime.start()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        NSApplication.shared.finishLaunching()
        settle(runtime, platform)
        let scene = try XCTUnwrap(runtime.windows.first)
        let window = scene.window
        let keys = try XCTUnwrap(window._platformWindow as? HeadlessWindow)
        let bar = try XCTUnwrap(window._menuBar as? HeadlessMenu)
        let edit = try XCTUnwrap(bar.items.first { $0.title == "Edit" }?.submenu as? HeadlessMenu)
        let text = try XCTUnwrap(EditorLog.view)
        XCTAssertTrue(window.makeFirstResponder(text))
        settle(runtime, platform)
        XCTAssertEqual(Array(outline(edit).prefix(2)), ["Undo (off)", "Redo (off)"])

        // Nothing to undo: the item is disabled, and Ctrl+Z goes on to the
        // focused editor, which has nothing of its own to undo either.
        keys.userPressesKey(0x5A, characters: "z", modifiers: [.control])
        XCTAssertEqual(text.string, "")
        XCTAssertEqual(Array(outline(edit).prefix(2)), ["Undo (off)", "Redo (off)"])

        text.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        text.undoManager?.endUndoGrouping()
        // The menu bar sees Ctrl+Z first; its items are built again as the
        // menu would open, and Undo, now enabled, undoes the typing.
        XCTAssertTrue(keys.userPressesKey(0x5A, characters: "z", modifiers: [.control]))
        XCTAssertEqual(text.string, "")
        XCTAssertEqual(Array(outline(edit).prefix(2)), ["Undo Typing", "Redo (off)"],
                       "as the menu was when the shortcut chose Undo")
        XCTAssertTrue(keys.userPressesKey(0x59, characters: "y", modifiers: [.control]))
        XCTAssertEqual(text.string, "draft")
        XCTAssertEqual(Array(outline(edit).prefix(2)), ["Undo (off)", "Redo Typing"],
                       "as the menu was when the shortcut chose Redo")
    }
}
