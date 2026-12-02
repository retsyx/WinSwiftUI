import Foundation
import WSUBridgePlatform
import WSUPlatform

// Version 2 of the seam for controls, fields, text, menus, alerts, sheets,
// accessibility and rendering (work package 3.16B), checked through the
// protocols on both platforms. The bridge's own tests (Bridge/tests,
// Revision2BTests.cpp) play the user's part; these check that the platform
// over the bridge passes each member through and reads it back as the
// headless platform does.

@MainActor
func revisionTwoControlsScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled])
    window.contentSize = CGSize(width: 320, height: 240)
    window.frame = h.cornerFrame(width: 320, height: window.frame.height)
    // Shown, not activated: alerts and menus need a visible window.
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    let root = window.root

    // Controls (B7).
    let radio = h.platform.makeControl(.radioButton)
    radio.title = "Large"
    radio.frame = CGRect(x: 10, y: 10, width: 120, height: 32)
    root.insertChild(radio, at: nil)
    radio.value = 1
    h.check(radio.value == 1 && (radio as? BridgeControl)?.controlKind ?? .radioButton == .radioButton,
            "a radio button is made and keeps its value")
    let toggle = h.platform.makeControl(.toggleButton)
    toggle.title = "Bold"
    toggle.prominence = .prominent
    toggle.value = 1
    h.check(toggle.value == 1 && toggle.prominence == .prominent, "a toggle button keeps its value and prominence")
    let check = h.platform.makeControl(.checkBox)
    check.value = -1
    h.check(check.value == -1, "a check box keeps the mixed state, -1")
    let picker = h.platform.makeControl(.picker)
    picker.items = ["a", "b", "c", "d"]
    picker.disabledItems = [1, 2]
    h.check(picker.disabledItems == [1, 2], "disabled items read back")
    picker.items = ["x", "y"]
    h.check(picker.disabledItems.isEmpty, "new items are all enabled")
    // Version 3 (V11): setting the same items again enables them all too,
    // in the platform as well as in what the control reads back.
    picker.frame = CGRect(x: 10, y: 190, width: 120, height: 32)
    root.insertChild(picker, at: nil)
    picker.disabledItems = [1]
    picker.items = ["x", "y"]
    h.check(picker.disabledItems.isEmpty, "setting the same items again enables them all")
    await h.turns(2)
    h.check(userChooses(picker, item: 1) && picker.value == 1,
            "and the user can choose the one that was disabled (value \(picker.value))")
    let button = h.platform.makeControl(.button)
    button.title = "OK"
    button.frame = CGRect(x: 140, y: 10, width: 100, height: 32)
    root.insertChild(button, at: nil)
    let insets = button.contentInsets
    h.check(insets.leading > 0 && insets.trailing > 0, "a button's content insets: \(insets)")
    let slider = h.platform.makeControl(.slider)
    h.check(slider.contentInsets == .zero, "a slider has none")
    let scroll = h.platform.makeScroll()
    h.check(scroll.showsHorizontalIndicator && scroll.showsVerticalIndicator, "both indicators by default")
    scroll.showsHorizontalIndicator = false
    h.check(scroll.showsIndicators && !scroll.showsHorizontalIndicator, "either shown: showsIndicators is true")
    scroll.showsVerticalIndicator = false
    h.check(!scroll.showsIndicators, "neither shown")
    scroll.showsIndicators = true
    h.check(scroll.showsHorizontalIndicator && scroll.showsVerticalIndicator, "setting both shows both")

    // Fields (B8).
    let editor = h.platform.makeField(.textEditor)
    editor.frame = CGRect(x: 10, y: 50, width: 200, height: 80)
    root.insertChild(editor, at: nil)
    let field = h.platform.makeField(.textField)
    h.check(editor.wrapsLines && !field.wrapsLines, "an editor wraps; a field does not")
    editor.wrapsLines = false
    h.check(!editor.wrapsLines, "an editor's wrapping turns off")
    editor.wrapsLines = true
    h.check(editor.textInsets == nil, "no text insets by default")
    let wanted = PlatformInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
    editor.textInsets = wanted
    h.check(editor.textInsets == wanted && editor.contentInsets == wanted, "text insets are the content insets: \(editor.contentInsets)")
    editor.textInsets = nil
    editor.showsHorizontalScroller = true
    editor.showsVerticalScroller = false
    h.check(editor.showsHorizontalScroller && !editor.showsVerticalScroller, "scrollers read back")
    editor.text = "first\nsecond"
    await h.turns(2)
    let first = editor.lineRect(containing: 1)
    let second = editor.lineRect(containing: 8)
    h.check(first.minY == 0 && first.height > 0 && second.minY > first.minY,
            "line rectangles: \(first), then \(second)")
    editor.scrollRangeToVisible(NSRange(location: 6, length: 3))

    // Text (B8, B9).
    let runs = [TextRun("one\ntwo", font: FontDescription(size: 14), color: .black)]
    let proposed = CGSize(width: 200, height: CGFloat.infinity)
    let line1 = h.platform.textLineRect(runs, options: TextLayoutOptions(), proposed: proposed, index: 0)
    let line2 = h.platform.textLineRect(runs, options: TextLayoutOptions(), proposed: proposed, index: 5)
    h.check(line1.minY == 0 && line2.minY > line1.minY && line1.width > 0, "text line rectangles: \(line1), \(line2)")
    let long = [TextRun("clipped text that is long", font: FontDescription(size: 14), color: .black)]
    let small = CGSize(width: 60, height: 20)
    h.check(h.platform.measureText(long, options: TextLayoutOptions(lineLimit: 1, truncation: .clip), proposed: small)
                == h.platform.measureText(long, options: TextLayoutOptions(lineLimit: 1, truncation: .tail), proposed: small),
            "clipping measures as tail truncation")
    let label = h.platform.makeText()
    label.setText(long, options: TextLayoutOptions(lineLimit: 1, truncation: .clip))

    // Menus (B10).
    let menu = h.platform.makeMenu(title: "Edit")
    menu.title = "Changes"
    h.check(menu.title == "Changes", "a menu's title changes")
    menu.items = [.sectionHeader("Danger"), MenuItem(title: "Delete", tag: 1, isDestructive: true), .separator,
                  MenuItem(title: "Keep", tag: 2)]
    h.check(menu.items[0].isSectionHeader && menu.items[1].isDestructive, "section headers and destructive items")
    menu.updateItem(tag: 2, to: MenuItem(title: "Keep All", tag: 2, isDestructive: true))
    h.check(menu.items[3].isDestructive, "an updated item can be destructive")
    var closes = 0
    menu.closed = { closes += 1 }
    menu.dismiss()
    await h.turns(2)
    h.check(closes == 0, "dismissing a closed menu does nothing")
    menu.popUp(at: .zero, in: button)
    await h.turns(2)
    menu.dismiss()
    await h.waitUntil { closes > 0 }
    h.check(closes == 1, "the app dismisses an open menu: closed (\(closes))")
    menu.closed = nil

    // Alerts and sheets (B11).
    var results: [AlertResult] = []
    let alert = PlatformAlert(title: "Replace?", buttons: [.init(title: "Replace"), .init(title: "Cancel", role: .cancel)],
                              suppressionTitle: "Don't ask", isSuppressionChecked: true, windowTitle: "Files")
    let session = h.platform.presentAlert(alert, in: window) { results.append($0) }
    h.check(session != nil && results.isEmpty, "an alert is presented, and the call returns at once")
    if !h.isHeadless { await h.sleep(0.6) }
    session?.dismiss(button: -1)
    await h.waitUntil { !results.isEmpty }
    h.check(results == [AlertResult(button: -1, isSuppressed: true)], "the app dismisses it: \(results)")
    session?.dismiss(button: 0)
    await h.turns(2)
    h.check(results.count == 1, "only once")
    let shortcutAlert = PlatformAlert(title: "Save?", buttons: [
        .init(title: "Save", isEnabled: false),
        .init(title: "Don't Save", role: .destructive, shortcut: KeyShortcut(virtualKey: 0x44, modifiers: .control)),
        .init(title: "Cancel", role: .cancel),
    ])
    var later: [AlertResult] = []
    let other = h.platform.presentAlert(shortcutAlert, in: window) { later.append($0) }
    if !h.isHeadless { await h.sleep(0.6) }
    other?.dismiss(button: 2)
    await h.waitUntil { !later.isEmpty }
    h.check(later.map { $0.button } == [2], "disabled buttons and shortcuts pass through, and it closes (\(later))")
    let sheet = h.platform.makeContainer()
    h.check(window.showSheet(sheet, size: CGSize(width: 100, height: 60)), "a sheet is shown")
    window.setSheetSize(CGSize(width: 150, height: 80), for: sheet)
    h.check(close(sheet.convertToWindow(.zero).x, (window.contentSize.width - 150) / 2, 0.01),
            "resized, it stays centred: \(sheet.convertToWindow(.zero)) in \(window.contentSize)")
    window.dismissSheet(sheet)
    window.setSheetSize(CGSize(width: 10, height: 10), for: sheet)

    // Accessibility (B12).
    let row = h.platform.makeContainer()
    row.frame = CGRect(x: 10, y: 140, width: 100, height: 20)
    root.insertChild(row, at: nil)
    row.accessibility = PlatformAccessibility(role: .listItem, label: "Row", isSelected: true,
                                              customActions: ["Delete", "Archive"], standsForChildren: true)
    var actions: [Int] = []
    row.input.accessibilityAction = { actions.append($0) }
    h.check(row.accessibility.isSelected && row.accessibility.customActions == ["Delete", "Archive"]
                && row.accessibility.standsForChildren, "the selected state, actions and child-combining read back")
    if let headless = row as? HeadlessElement {
        h.check(headless.userPerformsAccessibilityAction(named: "Archive") && actions == [1], "an action is invoked by index")
    } else {
        h.skip("invoking an action is assistive technology's: the bridge's tests do it through UI Automation")
    }

    // The synchronous render (B14).
    let tile = h.platform.makeContainer()
    tile.frame = CGRect(x: 0, y: 0, width: 60, height: 30)
    tile.background = .white
    let image = tile.renderImage(scale: 2)
    h.check(image?.size == CGSize(width: 60, height: 30), "an element is drawn before the call returns: \(image?.size ?? .zero)")
    h.check(tile.renderImage(scale: 0) == nil, "not at a scale of zero")

    window.close()
    await h.turns(2)
}

/// The user chooses a picker's item as a user can: the headless platform's
/// `userSelects(index:)`, refused for a disabled item; on the bridge its
/// test-only export `wsu_testing_control`, which selects the item in the
/// picker as the user's choice, undone at once for a disabled item. Whether
/// it was chosen shows in the control's value.
@MainActor
private func userChooses(_ control: any PlatformControl, item: Int) -> Bool {
    if let headless = control as? HeadlessControl { return headless.userSelects(index: item) }
    typealias TestingControl = @convention(c) (OpaquePointer?, Int32, Double) -> Int32
    guard let control = control as? BridgeControl, let library = try? BridgeLoader.shared(),
          let address = library.testingFunction(named: "wsu_testing_control") else { return false }
    return unsafeBitCast(address, to: TestingControl.self)(control.handle, 1, Double(item)) == 0
}
