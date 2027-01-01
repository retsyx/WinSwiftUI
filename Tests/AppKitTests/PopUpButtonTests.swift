@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// Records what an item or a button sends.
private final class PopUpTarget: NSObject {
    var log: [String] = []

    func chose(_ sender: Any?) {
        let button = sender as? NSPopUpButton
        log.append("button(\(button?.titleOfSelectedItem ?? "?"))")
    }

    func open(_ sender: Any?) { log.append("item(\((sender as? NSMenuItem)?.title ?? "?"))") }

    static let register: Void = {
        _objcRegisterMethod(PopUpTarget.self, "chose:") { o, a in o.chose(a[0]) }
        _objcRegisterMethod(PopUpTarget.self, "open:") { o, a in o.open(a[0]) }
    }()
}

/// Fills a menu as it opens.
private final class Filler: NSObject, NSMenuDelegate {
    var titles: [String] = []
    var asked = 0

    func menuNeedsUpdate(_ menu: NSMenu) {
        asked += 1
        menu.items = titles.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") }
    }
}

final class PopUpButtonTests: XCTestCase {
    /// The width the headless platform gives a button: 2 × 12 padding and
    /// 0.6 × 14 a character.
    private func button(_ characters: Int) -> CGFloat { 24 + CGFloat(characters) * 8.4 }

    @MainActor
    private func makeButton(_ titles: [String], pullsDown: Bool = false) -> (NSWindow, NSPopUpButton, PopUpTarget) {
        _ = PopUpTarget.register
        let target = PopUpTarget(), window = makeShownWindow()
        let button = NSPopUpButton(frame: rect(20, 30, 120, 32), pullsDown: pullsDown)
        button.addItems(withTitles: titles)
        button.target = target
        button.action = "chose:"
        window.contentView?.addSubview(button)
        return (window, button, target)
    }

    @MainActor
    private func control(_ button: NSPopUpButton) -> HeadlessControl { button._shownElement as! HeadlessControl }

    @MainActor
    private func menu(_ button: NSPopUpButton) -> HeadlessMenu { control(button).menu as! HeadlessMenu }

    // MARK: Items and selection

    func testAPopUpButtonShowsItsSelectedItem() {
        onMainActor {
            installHeadlessPlatform()
            let button = NSPopUpButton(frame: .zero, pullsDown: false)
            XCTAssertEqual(button.numberOfItems, 0)
            XCTAssertEqual(button.title, "")
            XCTAssertEqual(button.indexOfSelectedItem, -1)
            XCTAssertNil(button.selectedItem)
            XCTAssertNil(button.titleOfSelectedItem)
            XCTAssertNil(button.lastItem)
            XCTAssertEqual(button.selectedTag(), -1)

            button.addItems(withTitles: ["Small", "Medium", "Large"])
            XCTAssertEqual(button.itemTitles, ["Small", "Medium", "Large"])
            XCTAssertEqual(button.title, "Small", "the first is selected when none was")
            XCTAssertEqual(button.itemArray.map(\.state), [.on, .off, .off])

            button.selectItem(at: 2)
            XCTAssertEqual(button.title, "Large")
            XCTAssertEqual(button.titleOfSelectedItem, "Large")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off, .on])
            button.selectItem(withTitle: "Medium")
            XCTAssertTrue(button.selectedItem === button.item(at: 1))
            XCTAssertEqual(button.objectValue as? NSNumber, 1)

            button.selectItem(withTitle: "Huge")
            XCTAssertEqual(button.indexOfSelectedItem, -1, "no item has the title")
            XCTAssertEqual(button.title, "")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off, .off])
            button.synchronizeTitleAndSelectedItem()
            XCTAssertEqual(button.title, "Small")
            button.select(nil)
            XCTAssertNil(button.selectedItem)
            button.select(button.lastItem)
            XCTAssertEqual(button.indexOfSelectedItem, 2)

            button.lastItem?.tag = 7
            button.item(withTitle: "Small")?.tag = 5
            XCTAssertTrue(button.selectItem(withTag: 5))
            XCTAssertEqual(button.selectedTag(), 5)
            XCTAssertFalse(button.selectItem(withTag: 9))
            XCTAssertEqual(button.indexOfSelectedItem, 0, "unchanged")
        }
    }

    func testItemsAreFoundInEveryWay() {
        onMainActor {
            installHeadlessPlatform()
            let target = PopUpTarget(), other = PopUpTarget()
            let button = NSPopUpButton(frame: .zero, pullsDown: false)
            button.addItems(withTitles: ["A", "B", "C"])
            button.item(at: 1)?.representedObject = "b"
            button.item(at: 2)?.representedObject = other
            button.item(at: 1)?.target = target
            button.item(at: 1)?.action = "open:"
            XCTAssertEqual(button.index(of: button.itemArray[2]), 2)
            XCTAssertEqual(button.index(of: NSMenuItem()), -1)
            XCTAssertEqual(button.indexOfItem(withTitle: "B"), 1)
            XCTAssertEqual(button.indexOfItem(withTitle: "D"), -1)
            XCTAssertEqual(button.indexOfItem(withTag: 3), -1)
            XCTAssertEqual(button.indexOfItem(withRepresentedObject: "b"), 1)
            XCTAssertEqual(button.indexOfItem(withRepresentedObject: other), 2)
            XCTAssertEqual(button.indexOfItem(withRepresentedObject: nil), 0)
            XCTAssertEqual(button.indexOfItem(withRepresentedObject: "z"), -1)
            XCTAssertEqual(button.indexOfItem(withTarget: target, andAction: "open:"), 1)
            XCTAssertEqual(button.indexOfItem(withTarget: target, andAction: nil), 1)
            XCTAssertEqual(button.indexOfItem(withTarget: target, andAction: "chose:"), -1)
            XCTAssertEqual(button.itemTitle(at: 0), "A")
            XCTAssertEqual(button.itemTitle(at: 8), "")
        }
    }

    func testAddingAndRemovingItems() {
        onMainActor {
            installHeadlessPlatform()
            let button = NSPopUpButton(frame: .zero, pullsDown: false)
            button.addItems(withTitles: ["A", "B", "C"])
            button.selectItem(at: 1)
            button.addItem(withTitle: "A")
            XCTAssertEqual(button.itemTitles, ["B", "C", "A"], "one that has the title goes")
            XCTAssertEqual(button.title, "B")
            button.insertItem(withTitle: "D", at: 0)
            XCTAssertEqual(button.itemTitles, ["D", "B", "C", "A"])
            XCTAssertEqual(button.indexOfSelectedItem, 1, "the selection stays with its item")
            button.removeItem(withTitle: "B")
            XCTAssertEqual(button.title, "D", "the selected item has gone")
            button.removeItem(at: 1)
            XCTAssertEqual(button.itemTitles, ["D", "A"])
            button.removeAllItems()
            XCTAssertEqual(button.title, "")

            // Changes to the menu itself are shown as well.
            button.menu?.addItem(withTitle: "X", action: nil, keyEquivalent: "")
            button.menu?.addItem(withTitle: "Y", action: nil, keyEquivalent: "")
            XCTAssertEqual(button.title, "X")
            button.selectedItem?.title = "Z"
            XCTAssertEqual(button.title, "Z")
            button.selectedItem?.attributedTitle = NSAttributedString(string: "Zed")
            XCTAssertEqual(button.title, "Zed")
            XCTAssertEqual(button.attributedTitle.string, "Zed")
            button.select(nil)
            button.menu?.addItem(withTitle: "W", action: nil, keyEquivalent: "")
            XCTAssertNil(button.selectedItem, "the app selected none")
        }
    }

    func testSettingTheTitle() {
        onMainActor {
            installHeadlessPlatform()
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.addItems(withTitles: ["A", "B"])
            popUp.title = "B"
            XCTAssertEqual(popUp.indexOfSelectedItem, 1)
            popUp.setTitle("C")
            XCTAssertEqual(popUp.itemTitles, ["A", "B", "C"])
            XCTAssertEqual(popUp.title, "C")

            let pullDown = NSPopUpButton(frame: .zero, pullsDown: true)
            pullDown.addItems(withTitles: ["Actions", "Cut"])
            XCTAssertEqual(pullDown.title, "Actions")
            pullDown.setTitle("More")
            XCTAssertEqual(pullDown.title, "More")
            XCTAssertEqual(pullDown.itemTitles, ["Actions", "Cut"])
            pullDown.synchronizeTitleAndSelectedItem()
            XCTAssertEqual(pullDown.title, "Actions", "the first item's again")
            XCTAssertEqual(pullDown.itemArray.map(\.state), [.off, .off], "a pull-down marks nothing")
        }
    }

    func testChangingTheKindMovesTheMark() {
        onMainActor {
            installHeadlessPlatform()
            let button = NSPopUpButton(frame: .zero, pullsDown: false)
            button.addItems(withTitles: ["A", "B"])
            button.selectItem(at: 1)
            button.pullsDown = true
            XCTAssertEqual(button.title, "A")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off])
            button.pullsDown = false
            XCTAssertEqual(button.title, "B")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .on])
            button.altersStateOfSelectedItem = false
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off])
            button.selectItem(at: 0)
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off])
        }
    }

    // MARK: Making one

    func testTheConvenienceInitialisers() {
        onMainActor {
            installHeadlessPlatform()
            _ = PopUpTarget.register
            let target = PopUpTarget(), image = NSImage(size: NSSize(width: 16, height: 16))
            func made() -> NSMenu {
                let menu = NSMenu(title: "")
                for title in ["A", "B"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
                return menu
            }
            let popUp = NSPopUpButton(popUpMenu: made(), target: target, action: "chose:")
            XCTAssertFalse(popUp.pullsDown)
            XCTAssertEqual(popUp.title, "A")
            XCTAssertEqual(popUp.indexOfSelectedItem, 0)
            XCTAssertTrue(popUp.target === target)

            let menu = made()
            let pullDown = NSPopUpButton(title: "Actions", image: image, pullDownMenu: menu)
            XCTAssertTrue(pullDown.pullsDown)
            XCTAssertFalse(pullDown.usesItemFromMenu)
            XCTAssertEqual(pullDown.title, "Actions")
            XCTAssertTrue(pullDown.image === image)
            XCTAssertTrue(pullDown.menu === menu)

            let icon = NSPopUpButton(image: image, pullDownMenu: made())
            XCTAssertEqual(icon.imagePosition, .imageOnly)
            XCTAssertTrue(icon.image === image)

            // The menu's items are all in it: the title is not one of them.
            let window = makeShownWindow()
            window.contentView?.addSubview(pullDown)
            XCTAssertEqual(self.menu(pullDown).items.map(\.title), ["A", "B"])
            XCTAssertEqual(control(pullDown).title, "Actions")

            // What it has from `NSButton` makes a pop-up button too.
            let inherited = NSPopUpButton(title: "A", target: target, action: "chose:")
            XCTAssertEqual(inherited.itemTitles, ["A"])

            for button in [popUp, pullDown, icon, inherited, NSPopUpButton()] {
                let cell = button.cell as? NSPopUpButtonCell
                XCTAssertTrue(cell?.controlView === button)
                XCTAssertTrue(cell?.menu === button.menu)
                XCTAssertEqual(cell?.pullsDown, button.pullsDown)
                XCTAssertEqual(cell?.title, button.title)
            }
        }
    }

    // MARK: The platform's button and menu

    func testChoosingAnItemSelectsItAndSendsTheButtonsAction() {
        onMainActor {
            installHeadlessPlatform()
            let (_, button, target) = makeButton(["Small", "Medium", "Large"])
            XCTAssertEqual(control(button).controlKind, .button)
            XCTAssertEqual(control(button).title, "Small")
            control(button).userPresses()
            let shown = menu(button)
            XCTAssertTrue(shown.isOpen)
            XCTAssertEqual(shown.items.map(\.title), ["Small", "Medium", "Large"])
            XCTAssertEqual(shown.items.map(\.state), [.on, .off, .off])
            XCTAssertTrue(shown.items.allSatisfy(\.isEnabled), "an item with no action sends the button's")
            shown.userChooses(tag: button.itemArray[1]._platformTag)
            XCTAssertFalse(shown.isOpen)
            XCTAssertEqual(target.log, ["button(Medium)"], "the item is selected when the action arrives")
            XCTAssertEqual(control(button).title, "Medium")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .on, .off])

            // The item already chosen sends the action again, as on a Mac.
            control(button).userPresses()
            shown.userChooses(tag: button.itemArray[1]._platformTag)
            XCTAssertEqual(target.log.count, 2)

            control(button).userPresses()
            shown.userDismisses()
            XCTAssertEqual(target.log.count, 2)

            button.menu = nil
            XCTAssertNil(control(button).menu)
            control(button).userPresses()
            XCTAssertEqual(target.log.count, 2, "there is nothing to choose")
        }
    }

    func testAPullDownsFirstItemIsItsTitle() {
        onMainActor {
            installHeadlessPlatform()
            let (_, button, target) = makeButton(["Actions", "Cut", "Copy"], pullsDown: true)
            XCTAssertEqual(control(button).title, "Actions")
            XCTAssertEqual(menu(button).items.map(\.title), ["Cut", "Copy"])
            control(button).userPresses()
            menu(button).userChooses(tag: button.itemArray[2]._platformTag)
            XCTAssertEqual(target.log, ["button(Copy)"])
            XCTAssertEqual(button.indexOfSelectedItem, 2)
            XCTAssertEqual(control(button).title, "Actions")
            XCTAssertEqual(button.itemArray.map(\.state), [.off, .off, .off])
        }
    }

    /// Items with actions of their own, separators, disabled items and
    /// submenus are what they are in any menu.
    func testAMenuOfEveryKindOfItem() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let (_, button, target) = makeButton(["First"])
            let menu = button.menu!
            menu.addItem(.separator())
            menu.addItem(withTitle: "Own", action: "open:", keyEquivalent: "").target = target
            menu.addItem(withTitle: "Dead", action: "nothing:", keyEquivalent: "").target = target
            let inner = NSMenu(title: "More")
            inner.addItem(withTitle: "Deep", action: "open:", keyEquivalent: "").target = target
            menu.addItem(withTitle: "More", action: nil, keyEquivalent: "").submenu = inner
            platform.runPostedWork()
            control(button).userPresses()
            let shown = self.menu(button)
            XCTAssertEqual(shown.items.map(\.isSeparator), [false, true, false, false, false])
            XCTAssertEqual(shown.items.map(\.isEnabled), [true, true, true, false, true], shown.describe())
            shown.userChooses(tag: menu.items[2]._platformTag)
            XCTAssertEqual(target.log, ["item(Own)"], "its own action, not the button's")
            XCTAssertEqual(button.title, "Own", "and it is selected")
            control(button).userPresses()
            shown.userChooses(tag: inner.items[0]._platformTag)
            XCTAssertEqual(target.log, ["item(Own)", "item(Deep)"])
            XCTAssertEqual(button.title, "Own", "an item of a submenu is not the button's")
        }
    }

    func testTheMenuIsAnnouncedAndFilledAsItOpens() {
        onMainActor {
            installHeadlessPlatform()
            let (_, button, target) = makeButton(["Now"])
            let filler = Filler()
            filler.titles = ["Now", "Later"]
            button.menu?.delegate = filler
            nonisolated(unsafe) var heard: [String] = []
            let center = NotificationCenter.default
            let tokens = [
                center.addObserver(forName: NSPopUpButton.willPopUpNotification, object: button, queue: nil) { _ in
                    heard.append("button")
                },
                center.addObserver(forName: NSPopUpButtonCell.willPopUpNotification, object: button.cell, queue: nil) { _ in
                    heard.append("cell")
                },
            ]
            defer { tokens.forEach { center.removeObserver($0) } }
            control(button).userPresses()
            XCTAssertEqual(heard, ["cell", "button"])
            XCTAssertEqual(filler.asked, 1)
            XCTAssertEqual(menu(button).items.map(\.title), ["Now", "Later"])
            menu(button).userChooses(tag: button.itemArray[1]._platformTag)
            XCTAssertEqual(target.log, ["button(Later)"])
        }
    }

    func testPerformClickOpensTheMenuUnderTheButton() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let (window, button, target) = makeButton(["A", "B"])
            platform.queueMenuResponse(.choose(tag: button.itemArray[1]._platformTag))
            button.performClick(nil)
            XCTAssertEqual(target.log, ["button(B)"])
            XCTAssertTrue(menu(button).popUpElement === control(button))
            XCTAssertEqual(menu(button).popUpLocation, CGPoint(x: 0, y: 32))

            // A press an app sends does the same.
            platform.queueMenuResponse(.dismiss)
            window.sendEvent(NSEvent.mouseEvent(
                with: .leftMouseDown, location: button.convert(NSPoint(x: 5, y: 5), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            XCTAssertEqual(menu(button).openCount, 2)

            button.isEnabled = false
            button.performClick(nil)
            XCTAssertEqual(menu(button).openCount, 2)
        }
    }

    /// The menu is what a press opens, not a context menu.
    func testTheMenuIsNotAContextMenu() {
        onMainActor {
            installHeadlessPlatform()
            let (window, button, _) = makeButton(["A"])
            XCTAssertNil(button.headless.contextMenu)
            let press = NSEvent.mouseEvent(
                with: .rightMouseDown, location: button.convert(NSPoint(x: 5, y: 5), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            XCTAssertNil(button.menu(for: press))
            window.sendEvent(press)
            XCTAssertEqual(menu(button).openCount, 0)
        }
    }

    // MARK: Size

    func testAPopUpButtonIsAsWideAsItsWidestItem() {
        onMainActor {
            installHeadlessPlatform()
            let (_, button, _) = makeButton(["A", "Longest", "Long"])
            XCTAssertEqual(button.intrinsicContentSize.width, self.button(7), accuracy: 0.01)
            button.selectItem(at: 1)
            XCTAssertEqual(button.intrinsicContentSize.width, self.button(7), accuracy: 0.01)
            XCTAssertEqual(control(button).title, "Longest", "measuring changes nothing shown")
            button.pullsDown = true
            XCTAssertEqual(button.intrinsicContentSize.width, self.button(1), accuracy: 0.01)
            button.sizeToFit()
            XCTAssertEqual(button.frame.width, self.button(1), accuracy: 0.01)
        }
    }

    func testAnItemsKeyEquivalentChoosesIt() {
        onMainActor {
            installHeadlessPlatform()
            let (window, button, target) = makeButton(["A", "B"])
            button.item(at: 1)?.keyEquivalent = "b"
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!
            XCTAssertTrue(button.performKeyEquivalent(with: event))
            XCTAssertEqual(target.log, ["button(B)"])
            button.isEnabled = false
            XCTAssertFalse(button.performKeyEquivalent(with: event))
        }
    }
}
