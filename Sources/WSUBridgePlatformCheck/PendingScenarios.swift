import Foundation
import WSUBridgePlatform
import WSUPlatform

// Scenarios for the parts of the bridge that other packages are writing
// (controls and fields; menus, dialogs and drag and drop; canvas and swap
// chain). On a bridge without them each stops at its first call, naming the
// function the bridge does not implement; Scripts/test-bridge-platform.ps1
// runs each one alone and counts that as "not implemented yet". They pass
// on the headless platform, and should pass on the bridge once those
// packages land, without change to the platform.

@MainActor
func controlsScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let button = h.platform.makeControl(.button)
    button.title = "Press"
    button.frame = CGRect(x: 10, y: 10, width: 80, height: 32)
    stage.root.insertChild(button, at: nil)
    h.check(button.title == "Press" && button.isFocusable, "a button's title reads back, and it takes focus")
    let size = button.measure(CGSize(width: CGFloat.infinity, height: .infinity))
    h.check(size.width > 0 && size.height > 0, "a button measures: \(size)")
    button.controlSize = .small
    button.prominence = .prominent
    h.check(button.controlSize == .small && button.prominence == .prominent, "size and prominence read back")

    let slider = h.platform.makeControl(.slider)
    slider.setRange(minimum: 0, maximum: 1, step: 0)
    slider.value = 5
    h.check(slider.value == 5, "a value set is kept as given, outside the range: \(slider.value)")
    let picker = h.platform.makeControl(.picker)
    picker.items = ["One", "Two"]
    picker.value = 1
    h.check(picker.items == ["One", "Two"] && picker.value == 1, "a picker's items and selection read back")
    let progress = h.platform.makeControl(.progress)
    progress.setProgressStyle(isIndeterminate: true, isCircular: true)
    h.check(!progress.isFocusable, "a progress indicator does not take focus")
    let well = h.platform.makeControl(.colorWell)
    well.setColor(red, supportsAlpha: true)
    stage.root.insertChild(slider, at: nil)
    if let bitmap = await h.render(button) {
        h.check(bitmap.width > 0, "a button renders")
    } else if h.isHeadless {
        h.skip("pixels: the headless platform renders nothing")
    }
    stage.close()
}

@MainActor
func fieldsScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let field = h.platform.makeField(.textField)
    field.frame = CGRect(x: 10, y: 10, width: 120, height: 32)
    stage.root.insertChild(field, at: nil)
    field.text = "hello"
    h.check(field.text == "hello", "the text reads back")
    field.selection = NSRange(location: 5, length: 0)
    field.insert(" world")
    h.check(field.text == "hello world", "an insertion changes the text: \(field.text)")
    h.check(field.selection == NSRange(location: 11, length: 0), "and leaves the insertion point after it: \(field.selection)")
    field.placeholder = "Name"
    field.isEditable = false
    field.isPlain = true
    field.alignment = .center
    h.check(field.placeholder == "Name" && !field.isEditable && field.isPlain && field.alignment == .center,
            "placeholder, editable, plain and alignment read back")
    field.setFont(FontDescription(size: 14), color: .black)
    let editor = h.platform.makeField(.textEditor)
    editor.text = "one\ntwo\nthree"
    h.check(editor.contentHeight(forWidth: 200) > 0, "an editor's text has a height")
    editor.scrollSelectionToVisible()
    stage.close()
}

@MainActor
func scrollScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let scroll = h.platform.makeScroll()
    scroll.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let content = h.platform.makeContainer()
    content.frame = CGRect(x: 0, y: 0, width: 100, height: 400)
    scroll.insertChild(content, at: nil)
    stage.root.insertChild(scroll, at: nil)
    scroll.setAxes(horizontal: false, vertical: true)
    var offsets: [CGPoint] = []
    scroll.offsetChanged = { offsets.append($0) }
    scroll.setOffset(CGPoint(x: 0, y: 50), animated: false)
    await h.waitUntil { !offsets.isEmpty }
    h.check(scroll.offset == CGPoint(x: 0, y: 50), "the offset reads back: \(scroll.offset)")
    h.check(offsets == [CGPoint(x: 0, y: 50)], "offsetChanged reports a programmatic move (\(offsets))")
    scroll.setOffset(CGPoint(x: 0, y: 1000), animated: false)
    await h.turns(2)
    h.check(scroll.offset == CGPoint(x: 0, y: 300), "the offset is limited to the content: \(scroll.offset)")
    scroll.showsIndicators = false
    h.check(!scroll.showsIndicators, "indicators read back")
    stage.close()
}

@MainActor
func menusScenario(_ h: Harness, _ runner: Runner) async {
    let menu = h.platform.makeMenu(title: "File")
    let open = MenuItem(title: "Open", tag: 1, shortcut: KeyShortcut(virtualKey: 0x4F, modifiers: .control))
    menu.items = [open, .separator, MenuItem(title: "Close", tag: 2)]
    h.check(menu.items.count == 3 && menu.items[0].title == "Open", "the items read back")
    var closeItem = MenuItem(title: "Close", tag: 2)
    closeItem.isEnabled = false
    menu.updateItem(tag: 2, to: closeItem)
    h.check(menu.items[2].isEnabled == false, "an updated item reads back")
    let bar = h.platform.makeMenu(title: "")
    bar.items = [MenuItem(title: "File", tag: 10, submenu: menu)]
    let window = makeStage(h)
    window.menuBar = bar
    h.check(same(window.menuBar, bar), "the menu bar reads back")
    let element = h.platform.makeContainer()
    element.contextMenu = menu
    window.root.insertChild(element, at: nil)
    h.check(same(element.contextMenu, menu), "the context menu reads back")
    window.close()
}

@MainActor
func canvasScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let canvas = h.platform.makeCanvas()
    canvas.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
    stage.root.insertChild(canvas, at: nil)
    canvas.draw([
        .saveState,
        .fill(.rect(CGRect(x: 0, y: 0, width: 40, height: 40)), .color(.white), usesEvenOddRule: false),
        .fill(.rect(CGRect(x: 10, y: 10, width: 20, height: 20)), .color(red), usesEvenOddRule: false),
        .restoreState,
    ], size: CGSize(width: 40, height: 40))
    if let bitmap = await h.render(canvas) {
        h.check(bitmap.color(at: CGPoint(x: 20, y: 20)).isClose(to: 255, 0, 0), "the canvas draws its commands")
    } else if h.isHeadless {
        h.skip("pixels: the headless platform renders nothing")
    }
    let snapshot = canvas.snapshot(scale: 2)
    h.check(snapshot?.size == CGSize(width: 40, height: 40), "a snapshot has the canvas's size: \(snapshot?.size ?? .zero)")
    stage.close()
}

@MainActor
func popoverScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled])
    window.contentSize = CGSize(width: 200, height: 120)
    window.frame = h.cornerFrame(width: 200, height: window.frame.height)
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    let anchor = h.platform.makeContainer()
    anchor.frame = CGRect(x: 10, y: 10, width: 40, height: 20)
    window.root.insertChild(anchor, at: nil)
    let content = h.platform.makeContainer()
    content.background = .white
    var dismissals = 0
    let shown = h.platform.showPopover(content, size: CGSize(width: 80, height: 40), anchor: anchor,
                                       anchorRect: CGRect(x: 0, y: 0, width: 40, height: 20), preferredEdge: .bottom) {
        dismissals += 1
    }
    h.check(shown, "a popover shows")
    h.platform.setPopoverSize(CGSize(width: 90, height: 50), for: content)
    h.platform.dismissPopover(content)
    await h.waitUntil { dismissals > 0 }
    await h.turns(2)
    h.check(dismissals == 1, "dismissing calls dismissed once (\(dismissals))")
    window.close()
}

@MainActor
func swapChainScenario(_ h: Harness, _ runner: Runner) async {
    let element = h.platform.makeSwapChain()
    element.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
    element.setSwapChain(nil)
    h.check(element.nativeSwapChain == nil && h.platform.graphicsDevice == nil,
            "the superseded swap-chain members answer nil")
}

/// Calls, through the table, the first function the loaded DLL does not
/// export, which must stop the program naming it.
@MainActor
func missingExportScenario(_ h: Harness, _ runner: Runner) async {
    guard !h.isHeadless, let library = (h.platform as? BridgePlatform)?.library else {
        h.skip("the headless platform loads no DLL")
        return
    }
    guard let name = library.missingFunctions.first else {
        h.skip("the loaded DLL exports every function of the header")
        return
    }
    guard let index = BridgeTable.index(of: name) else {
        h.check(false, "\(name) is in the table")
        return
    }
    Harness.log("  calling \(name), which the DLL does not export, through the table")
    let entry = withUnsafeBytes(of: library.functions) {
        $0.load(fromByteOffset: index * MemoryLayout<UnsafeRawPointer>.size, as: UnsafeRawPointer.self)
    }
    unsafeBitCast(entry, to: (@convention(c) () -> Void).self)()
    h.check(false, "calling \(name) returned instead of stopping the program")
}
