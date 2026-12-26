import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// Sheets, popovers and alerts, shown through the headless platform from a
// host whose root element is a headless window's root (`controlStage`).
// With a 10-point font a character is 10 points wide and a line 20 high;
// the window's content is 400 by 300.
//
// A presentation follows its binding just after the pass, from the
// platform's queue, so `settle` runs passes and posted work until both are
// done.

@MainActor
private func settle(_ stage: ControlStage) {
    for _ in 0..<10 {
        stage.update()
        if stage.platform.runPostedWork() == 0 { return }
    }
    XCTFail("the presentation did not settle")
}

/// What presented content leaves for the test.
private final class PresentedProbe {
    var count: Binding<Int>?
    var dismiss: DismissAction?
    var isPresented: Bool?
    var appeared = 0
    var disappeared = 0
}

/// Presented content: a counter whose text is "n" and the count.
private struct Counter: View {
    @State private var count = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    let probe: PresentedProbe
    var prefix = "n"

    var body: some View {
        probe.count = $count
        probe.dismiss = dismiss
        probe.isPresented = isPresented
        return Text("\(prefix)\(count)")
            .onAppear { probe.appeared += 1 }
            .onDisappear { probe.disappeared += 1 }
    }
}

private struct SheetHost: View {
    @State private var isShown = false
    @State private var hasPresenter = true
    let flag: ControlCapture<Bool>
    let presenter: ControlCapture<Bool>
    let probe: PresentedProbe
    let log: DataFlowLog

    var body: some View {
        flag.binding = $isShown
        presenter.binding = $hasPresenter
        return VStack {
            if hasPresenter {
                Text("base").sheet(isPresented: $isShown, onDismiss: { log.add("onDismiss") }) {
                    Counter(probe: probe)
                }
            }
        }
    }
}

private struct DoneSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
    }
}

private struct DoneSheetHost: View {
    @State private var isShown = true
    let flag: ControlCapture<Bool>

    var body: some View {
        flag.binding = $isShown
        return Text("base").sheet(isPresented: $isShown) { DoneSheet() }
    }
}

private struct Doc: Identifiable, Equatable {
    var id: Int
    var name: String
}

private struct ItemSheetHost: View {
    @State private var doc: Doc?
    let item: ControlCapture<Doc?>
    let probe: PresentedProbe
    let log: DataFlowLog

    var body: some View {
        item.binding = $doc
        return Text("base").sheet(item: $doc, onDismiss: { log.add("onDismiss") }) { doc in
            Counter(probe: probe, prefix: doc.name)
        }
    }
}

private struct PopoverHost: View {
    @State private var isShown = false
    let flag: ControlCapture<Bool>
    let probe: PresentedProbe
    var anchor: PopoverAttachmentAnchor = .rect(.bounds)
    var edge: Edge = .top

    var body: some View {
        flag.binding = $isShown
        return Text("anchor").frame(width: 100, height: 40)
            .popover(isPresented: $isShown, attachmentAnchor: anchor, arrowEdge: edge) {
                Counter(probe: probe)
            }
    }
}

private struct AlertHost: View {
    @State private var isShown = false
    @State private var canDelete = true
    let flag: ControlCapture<Bool>
    let deletable: ControlCapture<Bool>
    let log: DataFlowLog

    var body: some View {
        flag.binding = $isShown
        deletable.binding = $canDelete
        return Text("base").alert("Remove part?", isPresented: $isShown) {
            Button("Keep") { log.add("keep \(isShown)") }
            Button("Remove", role: .destructive) { log.add("remove \(isShown)") }.disabled(!canDelete)
            Button("Not now", role: .cancel) { log.add("cancel \(isShown)") }
        } message: {
            Text("It goes for good.")
        }
    }
}

private struct PlainAlertHost: View {
    @State private var isShown = false
    let flag: ControlCapture<Bool>

    var body: some View {
        flag.binding = $isShown
        return Text("base").alert(Text("Done"), isPresented: $isShown) {}
    }
}

private struct FieldAlertHost: View {
    @State private var isShown = true
    @State private var name = "New Folder"
    let log: DataFlowLog

    var body: some View {
        Text("base").alert("New Folder", isPresented: $isShown) {
            TextField("Name", text: $name)
            Button("Create") { log.add("create \(name)") }.disabled(name.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct ShortcutAlertHost: View {
    @State private var isShown = true
    let log: DataFlowLog

    var body: some View {
        Text("base").alert("Save?", isPresented: $isShown) {
            Button("Later") { log.add("later") }
            Button("Save") { log.add("save") }.keyboardShortcut(.defaultAction)
            Button("Discard") { log.add("discard") }.keyboardShortcut(.cancelAction)
        }
    }
}

@MainActor
final class PresentationTests: XCTestCase {
    // MARK: Sheets

    private func sheetStage() -> (ControlStage, ControlCapture<Bool>, ControlCapture<Bool>, PresentedProbe, DataFlowLog) {
        let flag = ControlCapture<Bool>(), presenter = ControlCapture<Bool>()
        let probe = PresentedProbe(), log = DataFlowLog()
        let stage = controlStage(SheetHost(flag: flag, presenter: presenter, probe: probe, log: log))
        return (stage, flag, presenter, probe, log)
    }

    func testASheetAppearsAfterThePassInWhichItsFlagTurnsTrue() throws {
        let (stage, flag, _, probe, _) = sheetStage()
        settle(stage)
        XCTAssertNil(stage.window.currentSheet)
        XCTAssertEqual(probe.appeared, 0, "the content is not built before it is presented")

        flag.binding?.wrappedValue = true
        stage.update()
        XCTAssertNil(stage.window.currentSheet, "the sheet appears after the pass")
        stage.platform.runPostedWork()
        let sheet = try XCTUnwrap(stage.window.currentSheet)
        // "n0": two characters, at the content's ideal size.
        XCTAssertEqual(sheet.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(sheet.content.frame, CGRect(x: 0, y: 0, width: 20, height: 20))
        let text = try XCTUnwrap(sheet.content.children.first as? HeadlessTextElement)
        XCTAssertEqual(text.string, "n0")
        XCTAssertEqual(text.frame, CGRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertEqual(probe.isPresented, true)
        XCTAssertEqual(probe.appeared, 1)
        // Nothing of the content is in the presenter's tree.
        XCTAssertFalse(stage.texts.contains("n0"))
    }

    func testTheSheetsContentIsLaidOutAgainWhenItsStateChanges() throws {
        let (stage, flag, _, probe, _) = sheetStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let sheet = try XCTUnwrap(stage.window.currentSheet)

        // The content's own state asks the presenting host for a pass.
        probe.count?.wrappedValue = 12
        stage.update()
        let text = try XCTUnwrap(sheet.content.children.first as? HeadlessTextElement)
        XCTAssertEqual(text.string, "n12")
        // "n12" is 30 wide: the content is laid out at its new ideal size,
        // and the sheet on screen takes it.
        XCTAssertEqual(text.frame, CGRect(x: 0, y: 0, width: 30, height: 20))
        XCTAssertEqual(sheet.content.frame, CGRect(x: 0, y: 0, width: 30, height: 20))
        XCTAssertTrue(stage.window.currentSheet === sheet, "the same sheet stays up")
        XCTAssertEqual(sheet.sizes, [CGSize(width: 20, height: 20), CGSize(width: 30, height: 20)])
        XCTAssertEqual(sheet.frameInWindow, CGRect(x: 185, y: 0, width: 30, height: 20), "centred at the top")

        // A change that keeps the size resizes nothing.
        probe.count?.wrappedValue = 34
        stage.update()
        XCTAssertEqual(sheet.sizes.count, 2)
    }

    func testDismissFromInsideEndsTheSheetAndWritesTheBinding() throws {
        let (stage, flag, _, probe, log) = sheetStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        XCTAssertNotNil(stage.window.currentSheet)

        probe.dismiss?()
        XCTAssertNil(stage.window.currentSheet)
        XCTAssertEqual(flag.binding?.wrappedValue, false)
        XCTAssertEqual(log.take(), ["onDismiss"])
        XCTAssertEqual(probe.disappeared, 1)
        settle(stage)
        XCTAssertEqual(stage.window.sheets.count, 1, "nothing is shown or dismissed again")
        XCTAssertEqual(log.take(), [], "onDismiss runs once")
    }

    func testClearingTheFlagDismissesTheSheetAndStateStartsAfresh() throws {
        let (stage, flag, _, probe, log) = sheetStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        probe.count?.wrappedValue = 5
        stage.update()
        XCTAssertEqual((stage.window.currentSheet?.content.children.first as? HeadlessTextElement)?.string, "n5")

        flag.binding?.wrappedValue = false
        settle(stage)
        XCTAssertNil(stage.window.currentSheet)
        XCTAssertEqual(log.take(), ["onDismiss"])

        flag.binding?.wrappedValue = true
        settle(stage)
        let again = try XCTUnwrap(stage.window.currentSheet)
        XCTAssertEqual(stage.window.sheets.count, 2)
        XCTAssertEqual((again.content.children.first as? HeadlessTextElement)?.string, "n0")
        XCTAssertEqual(log.take(), [])
    }

    func testASheetsContentTakesThePresentersEnvironment() throws {
        let flag = ControlCapture<Bool>(), presenter = ControlCapture<Bool>()
        let stage = controlStage(SheetHost(flag: flag, presenter: presenter, probe: PresentedProbe(), log: DataFlowLog())
            .font(.system(size: 20)))
        flag.binding?.wrappedValue = true
        settle(stage)
        // A 20-point font: "n0" is 40 by 40.
        XCTAssertEqual(stage.window.currentSheet?.size, CGSize(width: 40, height: 40))
    }

    /// What a grouped form's row presents is not in the form: a toggle there
    /// is a check box, and a section is not a box of rows.
    func testASheetFromAGroupedFormIsNotPartOfIt() throws {
        let stage = controlStage(Form {
            Section {
                Toggle("Row", isOn: .constant(true)).sheet(isPresented: .constant(true)) {
                    Section { Toggle("Presented", isOn: .constant(true)) }
                }
            }
        }
        .formStyle(.grouped))
        settle(stage)
        let sheet = try XCTUnwrap(stage.window.currentSheet)
        func kinds(_ root: any PlatformElement) -> [ControlKind] {
            (root as? HeadlessElement)?.subtree.compactMap { ($0 as? HeadlessControl)?.controlKind } ?? []
        }
        XCTAssertEqual(kinds(stage.window.rootElement), [.toggle])
        XCTAssertEqual(kinds(sheet.content), [.checkBox])
    }

    func testAPresenterRemovedWhilePresentingDismisses() throws {
        let (stage, flag, presenter, _, log) = sheetStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        XCTAssertNotNil(stage.window.currentSheet)

        presenter.binding?.wrappedValue = false
        settle(stage)
        XCTAssertNil(stage.window.currentSheet)
        XCTAssertEqual(log.take(), ["onDismiss"])
        XCTAssertEqual(flag.binding?.wrappedValue, false)
    }

    func testADifferentItemReplacesTheSheet() throws {
        let item = ControlCapture<Doc?>(), probe = PresentedProbe(), log = DataFlowLog()
        let stage = controlStage(ItemSheetHost(item: item, probe: probe, log: log))
        item.binding?.wrappedValue = Doc(id: 1, name: "a")
        settle(stage)
        let first = try XCTUnwrap(stage.window.currentSheet)
        XCTAssertEqual((first.content.children.first as? HeadlessTextElement)?.string, "a0")
        probe.count?.wrappedValue = 3
        stage.update()

        // The same item with new values: new content in the same sheet, state kept.
        item.binding?.wrappedValue = Doc(id: 1, name: "b")
        settle(stage)
        XCTAssertTrue(stage.window.currentSheet === first)
        XCTAssertEqual((first.content.children.first as? HeadlessTextElement)?.string, "b3")
        XCTAssertEqual(log.take(), [])

        // A different item: the sheet is dismissed and another shown.
        item.binding?.wrappedValue = Doc(id: 2, name: "c")
        settle(stage)
        let second = try XCTUnwrap(stage.window.currentSheet)
        XCTAssertFalse(second === first)
        XCTAssertFalse(first.isShown)
        XCTAssertEqual((second.content.children.first as? HeadlessTextElement)?.string, "c0")
        XCTAssertEqual(log.take(), ["onDismiss"])

        // Dismissed from inside: the item becomes nil.
        probe.dismiss?()
        XCTAssertNil(item.binding?.wrappedValue)
        XCTAssertEqual(log.take(), ["onDismiss"])
    }

    func testAButtonInASheetAnswersItsShortcutThroughThePresentedHosts() throws {
        let flag = ControlCapture<Bool>()
        let stage = controlStage(DoneSheetHost(flag: flag))
        settle(stage)
        // "Done" is 40 wide; the button adds 24 and is 32 high.
        XCTAssertEqual(stage.window.currentSheet?.size, CGSize(width: 64, height: 32))
        let escape = KeyEvent(virtualKey: 0x1B)
        XCTAssertFalse(stage.host.performKeyShortcut(escape), "the sheet's button is not in the presenter's tree")
        let hosts = stage.host.presentedHosts
        XCTAssertEqual(hosts.count, 1)
        XCTAssertTrue(try XCTUnwrap(hosts.last).performKeyShortcut(escape))
        XCTAssertNil(stage.window.currentSheet)
        XCTAssertEqual(flag.binding?.wrappedValue, false)
        XCTAssertTrue(stage.host.presentedHosts.isEmpty)
    }

    // MARK: Popovers

    private func popoverStage(anchor: PopoverAttachmentAnchor = .rect(.bounds), edge: Edge = .top)
        -> (ControlStage, ControlCapture<Bool>, PresentedProbe) {
        let flag = ControlCapture<Bool>(), probe = PresentedProbe()
        let stage = controlStage(PopoverHost(flag: flag, probe: probe, anchor: anchor, edge: edge))
        return (stage, flag, probe)
    }

    func testAPopoverIsAnchoredToAContainerAroundTheModifiedView() throws {
        let (stage, flag, _) = popoverStage()
        // The modified view is 100 by 40, centred: a container holds it.
        let anchor = try XCTUnwrap(stage.root.children.first)
        XCTAssertEqual(anchor.kind, .container)
        XCTAssertEqual(anchor.frame, CGRect(x: 150, y: 130, width: 100, height: 40))
        XCTAssertTrue(stage.platform.popovers.isEmpty)

        flag.binding?.wrappedValue = true
        settle(stage)
        let popover = try XCTUnwrap(stage.window.popovers.first)
        XCTAssertTrue(popover.anchor === anchor)
        XCTAssertEqual(popover.anchorRect, CGRect(x: 0, y: 0, width: 100, height: 40))
        XCTAssertEqual(popover.preferredEdge, .top)
        XCTAssertEqual(popover.size, CGSize(width: 20, height: 20))
        XCTAssertEqual((popover.content.children.first as? HeadlessTextElement)?.string, "n0")
    }

    func testAPopoverAtAPointOnAnEdge() throws {
        let (stage, flag, _) = popoverStage(anchor: .point(.bottom), edge: .trailing)
        flag.binding?.wrappedValue = true
        settle(stage)
        let popover = try XCTUnwrap(stage.window.popovers.first)
        XCTAssertEqual(popover.anchorRect, CGRect(x: 50, y: 40, width: 0, height: 0))
        XCTAssertEqual(popover.preferredEdge, .trailing)
    }

    func testAPopoverIsResizedWhenItsContentChanges() throws {
        let (stage, flag, probe) = popoverStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let popover = try XCTUnwrap(stage.window.popovers.first)
        probe.count?.wrappedValue = 100
        stage.update()
        // "n100" is 40 wide.
        XCTAssertEqual(popover.sizes, [CGSize(width: 20, height: 20), CGSize(width: 40, height: 20)])
        XCTAssertEqual(popover.content.children.first?.frame, CGRect(x: 0, y: 0, width: 40, height: 20))
        probe.count?.wrappedValue = 200
        stage.update()
        XCTAssertEqual(popover.sizes.count, 2, "an unchanged size is not passed on")
    }

    func testALightDismissalWritesTheBindingWithoutAnEcho() throws {
        let (stage, flag, probe) = popoverStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let popover = try XCTUnwrap(stage.window.popovers.first)

        popover.userDismisses()
        XCTAssertEqual(flag.binding?.wrappedValue, false)
        XCTAssertEqual(probe.disappeared, 1)
        settle(stage)
        XCTAssertEqual(stage.platform.popovers.count, 1, "nothing is shown again")

        // Shown again: a new popover, with fresh state.
        flag.binding?.wrappedValue = true
        settle(stage)
        XCTAssertEqual(stage.platform.popovers.count, 2)
        XCTAssertEqual((stage.window.popovers.first?.content.children.first as? HeadlessTextElement)?.string, "n0")
    }

    func testAPopoverDismissedFromBothSides() throws {
        let (stage, flag, probe) = popoverStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let first = try XCTUnwrap(stage.window.popovers.first)
        flag.binding?.wrappedValue = false
        settle(stage)
        XCTAssertFalse(first.isShown)

        flag.binding?.wrappedValue = true
        settle(stage)
        let second = try XCTUnwrap(stage.window.popovers.first)
        probe.dismiss?()
        XCTAssertFalse(second.isShown)
        XCTAssertEqual(flag.binding?.wrappedValue, false)
        settle(stage)
        XCTAssertEqual(stage.platform.popovers.count, 2)
    }

    // MARK: Alerts

    private func alertStage() -> (ControlStage, ControlCapture<Bool>, ControlCapture<Bool>, DataFlowLog) {
        let flag = ControlCapture<Bool>(), deletable = ControlCapture<Bool>(), log = DataFlowLog()
        let stage = controlStage(AlertHost(flag: flag, deletable: deletable, log: log))
        return (stage, flag, deletable, log)
    }

    func testAnAlertShowsItsTitleMessageAndButtons() throws {
        let (stage, flag, _, _) = alertStage()
        settle(stage)
        XCTAssertTrue(stage.platform.alerts.isEmpty)
        XCTAssertEqual(stage.texts, ["base"], "the actions and the message are not shown in the view")

        flag.binding?.wrappedValue = true
        stage.update()
        XCTAssertTrue(stage.platform.alerts.isEmpty, "the alert appears after the pass")
        stage.platform.runPostedWork()
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.title, "Remove part?")
        XCTAssertEqual(shown.alert.message, "It goes for good.")
        XCTAssertEqual(shown.alert.buttons.map(\.title), ["Keep", "Remove", "Not now"])
        XCTAssertEqual(shown.alert.buttons.map(\.role), [.default, .destructive, .cancel])
        XCTAssertTrue(shown.window === stage.window)
    }

    func testAnsweringAnAlertClearsTheFlagAndThenRunsTheAction() throws {
        let (stage, flag, _, log) = alertStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        try XCTUnwrap(stage.platform.pendingAlerts.first).respond(buttonTitled: "Remove")
        XCTAssertEqual(log.take(), ["remove false"])
        XCTAssertEqual(flag.binding?.wrappedValue, false)
        settle(stage)
        XCTAssertEqual(stage.platform.alerts.count, 1)

        flag.binding?.wrappedValue = true
        settle(stage)
        try XCTUnwrap(stage.platform.pendingAlerts.first).respond(buttonTitled: "Not now")
        XCTAssertEqual(log.take(), ["cancel false"])
    }

    func testADisabledButtonIsShownDisabled() throws {
        let (stage, flag, deletable, log) = alertStage()
        deletable.binding?.wrappedValue = false
        flag.binding?.wrappedValue = true
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.buttons.map(\.isEnabled), [true, false, true])
        // Enter would choose the first default button, which is enabled.
        XCTAssertTrue(shown.userPressesKey(0x0D))
        XCTAssertEqual(log.take(), ["keep false"])
    }

    func testAButtonDisabledWhileTheAlertIsUpRunsNothing() throws {
        let (stage, flag, deletable, log) = alertStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.buttons.map(\.isEnabled), [true, true, true])
        deletable.binding?.wrappedValue = false
        stage.update()
        shown.respond(buttonTitled: "Remove")
        XCTAssertEqual(log.take(), [])
        XCTAssertEqual(flag.binding?.wrappedValue, false)
    }

    func testClearingTheFlagWhileTheAlertIsUpClosesIt() throws {
        let (stage, flag, _, log) = alertStage()
        flag.binding?.wrappedValue = true
        settle(stage)
        let first = try XCTUnwrap(stage.platform.pendingAlerts.first)
        flag.binding?.wrappedValue = false
        stage.update()
        XCTAssertNil(first.result, "the alert closes after the pass")
        settle(stage)
        // The app closed it with no button, and nothing ran.
        XCTAssertTrue(first.wasDismissedByApp)
        XCTAssertEqual(first.result?.button, -1)
        XCTAssertTrue(stage.platform.pendingAlerts.isEmpty)
        XCTAssertEqual(log.take(), [])
        XCTAssertEqual(flag.binding?.wrappedValue, false)

        flag.binding?.wrappedValue = true
        settle(stage)
        XCTAssertEqual(stage.platform.alerts.count, 2)
        try XCTUnwrap(stage.platform.pendingAlerts.last).respond(buttonTitled: "Keep")
        XCTAssertEqual(log.take(), ["keep false"])
    }

    func testAnAlertWhosePresenterLeavesIsClosed() throws {
        struct Host: View {
            @State var hasPresenter = true
            let presenter: ControlCapture<Bool>
            let log: DataFlowLog
            var body: some View {
                presenter.binding = $hasPresenter
                return VStack {
                    if hasPresenter {
                        Text("base").alert("Gone?", isPresented: .constant(true)) {
                            Button("OK") { log.add("ok") }
                        }
                    }
                }
            }
        }
        let presenter = ControlCapture<Bool>(), log = DataFlowLog()
        let stage = controlStage(Host(presenter: presenter, log: log))
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        presenter.binding?.wrappedValue = false
        settle(stage)
        XCTAssertTrue(shown.wasDismissedByApp)
        XCTAssertTrue(stage.platform.pendingAlerts.isEmpty)
        XCTAssertEqual(log.take(), [])
    }

    func testAnAlertWithoutActionsHasOneOKButton() throws {
        let flag = ControlCapture<Bool>()
        let stage = controlStage(PlainAlertHost(flag: flag))
        flag.binding?.wrappedValue = true
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.title, "Done")
        XCTAssertEqual(shown.alert.message, "")
        XCTAssertEqual(shown.alert.buttons.map(\.title), ["OK"])
        shown.respond(button: 0)
        XCTAssertEqual(flag.binding?.wrappedValue, false)
    }

    func testTheDefaultActionComesFirstAndTheCancelActionIsCancel() throws {
        let log = DataFlowLog()
        let stage = controlStage(ShortcutAlertHost(log: log))
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.buttons.map(\.title), ["Save", "Later", "Discard"])
        XCTAssertEqual(shown.alert.buttons.map(\.role), [.default, .default, .cancel])
        // The shortcuts reach the alert's buttons: Return for the default
        // action, Escape for the cancel action.
        XCTAssertEqual(shown.alert.buttons.map(\.shortcut),
                       [KeyShortcut(virtualKey: 0x0D, modifiers: []), nil, KeyShortcut(virtualKey: 0x1B, modifiers: [])])
        shown.respond(buttonTitled: "Save")
        XCTAssertEqual(log.take(), ["save"])
        // The buttons' shortcuts are the alert's, not the window's.
        XCTAssertFalse(stage.host.performKeyShortcut(KeyEvent(virtualKey: 0x0D)))
    }

    func testAButtonsOwnShortcutChoosesItInTheAlert() throws {
        struct Host: View {
            @State var isShown = true
            let log: DataFlowLog
            var body: some View {
                Text("base").alert("Replace?", isPresented: $isShown) {
                    Button("Replace") { log.add("replace") }
                    Button("Keep Both") { log.add("both") }.keyboardShortcut("b", modifiers: .command)
                    Button("Cancel", role: .cancel) { log.add("cancel") }
                }
            }
        }
        let log = DataFlowLog()
        let stage = controlStage(Host(log: log))
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.buttons[1].shortcut, KeyShortcut(virtualKey: 0x42, modifiers: .control))
        XCTAssertFalse(shown.userPressesKey(0x42), "the shortcut needs its modifier")
        XCTAssertTrue(shown.userPressesKey(0x42, modifiers: .control))
        XCTAssertEqual(log.take(), ["both"])
    }

    func testAnAlertsTextFieldsAreItsAccessory() throws {
        let log = DataFlowLog()
        let stage = controlStage(FieldAlertHost(log: log))
        settle(stage)
        let shown = try XCTUnwrap(stage.platform.pendingAlerts.first)
        XCTAssertEqual(shown.alert.buttons.map(\.title), ["Create", "Cancel"])
        // A field is as wide as it is offered and 32 high.
        XCTAssertEqual(shown.alert.accessorySize, CGSize(width: 220, height: 32))
        let accessory = try XCTUnwrap(shown.alert.accessory as? HeadlessElement)
        let field = try XCTUnwrap(accessory.subtree.compactMap { $0 as? HeadlessField }.first)
        XCTAssertEqual(field.text, "New Folder")
        XCTAssertEqual(field.frame, controlRect(0, 0, 220, 32))

        // The user edits the text (the accessory is in no window, so the
        // field's change is played directly): the binding follows, and the
        // button reads it.
        field.text = "Parts"
        field.handlers.textChanged?("Parts")
        stage.update()
        shown.respond(buttonTitled: "Create")
        XCTAssertEqual(log.take(), ["create Parts"])
        XCTAssertTrue(accessory.children.isEmpty, "the accessory's content ends with the alert")
    }

    // MARK: In a window

    func testASheetPresentedFromAHostingView() throws {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        let flag = ControlCapture<Bool>(), presenter = ControlCapture<Bool>()
        let probe = PresentedProbe(), log = DataFlowLog()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: SheetHost(flag: flag, presenter: presenter, probe: probe, log: log)
            .font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let headless = try XCTUnwrap(window._platformWindow as? HeadlessWindow)

        flag.binding?.wrappedValue = true
        XCTAssertTrue(hosting.needsLayout)
        hosting.layoutSubtreeIfNeeded()
        platform.runPostedWork()
        let sheet = try XCTUnwrap(headless.currentSheet)
        XCTAssertEqual(sheet.size, CGSize(width: 20, height: 20))

        // The content's own state asks the hosting view for layout, and the
        // hosting view's pass runs the content's.
        probe.count?.wrappedValue = 12
        XCTAssertTrue(hosting.needsLayout)
        hosting.layoutSubtreeIfNeeded()
        // In an AppKit window the sheet is an AppKit sheet: its content view's
        // element holds the content's. The sheet takes the content's new size.
        XCTAssertEqual(sheet.content.subtree.compactMap { $0 as? HeadlessTextElement }.first?.string, "n12")
        XCTAssertNotNil(window.attachedSheet)
        XCTAssertEqual(sheet.size, CGSize(width: 30, height: 20))
        XCTAssertEqual(window.attachedSheet?.contentLayoutRect.size, NSSize(width: 30, height: 20))

        probe.dismiss?()
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(headless.currentSheet)
        XCTAssertEqual(log.take(), ["onDismiss"])
        hosting.layoutSubtreeIfNeeded()
        platform.runPostedWork()
        XCTAssertEqual(headless.sheets.count, 1)
    }
}
