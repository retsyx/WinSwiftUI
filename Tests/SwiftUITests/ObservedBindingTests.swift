import Observation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A control bound to a property of an observable model that no body reads:
// making the binding is not reading it, so the control reads it itself, and
// follows a change made in code without any body being evaluated.

@Observable
private final class Model: @unchecked Sendable {
    var isOn = false
    var fraction = 0.25
    var name = "start"
    var number = 7
    var mode = 1
    var isExpanded = false
    var isShown = false
    var document: Document?
}

private struct Document: Identifiable {
    var id: Int
    var name = "a"
}

/// Shows content made from bindings to a model, and counts its evaluations.
private struct Bound<Content: View>: View {
    @Bindable var model: Model
    let evaluations: ControlBox<Int>
    @ViewBuilder var content: (Bindable<Model>) -> Content

    var body: some View {
        let _ = evaluations.value += 1
        VStack { content($model) }
    }
}

/// Equal to every other, so that nothing above it updates what is in it.
private struct Fixed<Content: View>: View, Equatable {
    var content: Content
    nonisolated static func == (one: Self, other: Self) -> Bool { true }
    var body: some View { content }
}

@MainActor
final class ObservedBindingTests: XCTestCase {
    private let model = Model()
    private let evaluations = ControlBox(0)

    private func stage<Content: View>(@ViewBuilder _ content: @escaping (Bindable<Model>) -> Content) -> ControlStage {
        controlStage(Bound(model: model, evaluations: evaluations, content: content))
    }

    /// Runs passes and the platform's posted work until there is none.
    private func settle(_ stage: ControlStage) {
        for _ in 0..<10 {
            stage.update()
            if stage.platform.runPostedWork() == 0 { return }
        }
        XCTFail("the presentation did not settle")
    }

    private func picker(_ model: Bindable<Model>) -> some View {
        Picker("Mode", selection: model.mode) {
            Text("One").tag(1)
            Text("Two").tag(2)
        }
    }

    func testTogglesSlidersFieldsAndPickersFollowTheModel() throws {
        let stage = stage { model in
            Toggle("Box", isOn: model.isOn)
            Toggle("Switch", isOn: model.isOn).toggleStyle(.switch)
            Toggle("Button", isOn: model.isOn).toggleStyle(.button)
            Slider(value: model.fraction)
            TextField("Name", text: model.name)
            SecureField("Secret", text: model.name)
            TextField("Number", value: model.number, format: .number)
            Fixed(content: self.picker(model)).equatable()
            self.picker(model).pickerStyle(.segmented)
            self.picker(model).pickerStyle(.radioGroup)
        }
        func check(isOn: Bool, fraction: Double, texts: [String], mode: Int, _ comment: String) throws {
            stage.update()
            for kind in [ControlKind.checkBox, .toggle, .toggleButton] {
                XCTAssertEqual(try stage.control(kind).value, isOn ? 1 : 0, "\(kind) \(comment)")
            }
            XCTAssertEqual(try stage.control(.slider).value, fraction, accuracy: 1e-9, comment)
            XCTAssertEqual(stage.fields.map(\.text), texts, comment)
            for kind in [ControlKind.picker, .segmented] {
                XCTAssertEqual(try stage.control(kind).value, Double(mode - 1), "\(kind) \(comment)")
            }
            XCTAssertEqual(stage.controls(.radioButton).map(\.value), mode == 1 ? [1, 0] : [0, 1], comment)
            XCTAssertEqual(evaluations.value, 1, "no body reads the model: \(comment)")
        }
        try check(isOn: false, fraction: 0.25, texts: ["start", "start", "7"], mode: 1, "at first")
        for round in 1...2 {
            model.isOn = true
            model.fraction = 0.75
            model.name = "lid"
            model.number = 8
            model.mode = 2
            try check(isOn: true, fraction: 0.75, texts: ["lid", "lid", "8"], mode: 2, "changed, round \(round)")
            model.isOn = false
            model.fraction = 0.5
            model.name = "hinge"
            model.number = 9
            model.mode = 1
            try check(isOn: false, fraction: 0.5, texts: ["hinge", "hinge", "9"], mode: 1, "changed back, round \(round)")
        }

        // The user's changes still reach the model, and the other controls.
        XCTAssertTrue(try stage.control(.checkBox).userSetsValue(1))
        XCTAssertTrue(model.isOn)
        stage.update()
        XCTAssertEqual(try stage.control(.toggle).value, 1)
        XCTAssertEqual(evaluations.value, 1)
    }

    /// The button style draws its label for the state, and so follows too.
    func testAToggleButtonsLabelFollowsTheModel() throws {
        let stage = stage { Toggle("Grid", isOn: $0.isOn).toggleStyle(.button) }
        let off = try stage.text("Grid").runs.first?.color
        model.isOn = true
        stage.update()
        XCTAssertNotEqual(try stage.text("Grid").runs.first?.color, off)
        model.isOn = false
        stage.update()
        XCTAssertEqual(try stage.text("Grid").runs.first?.color, off)
    }

    func testADisclosureGroupFollowsTheModel() {
        let stage = stage { model in
            DisclosureGroup(isExpanded: model.isExpanded) { Text("inside") } label: { Text("Group") }
        }
        XCTAssertFalse(stage.texts.contains("inside"))
        model.isExpanded = true
        stage.update()
        XCTAssertTrue(stage.texts.contains("inside"))
        model.isExpanded = false
        stage.update()
        XCTAssertFalse(stage.texts.contains("inside"))
        XCTAssertEqual(evaluations.value, 1)
    }

    func testPresentationsFollowTheModel() {
        let sheet = stage { Text("base").sheet(isPresented: $0.isShown) { Text("sheet") } }
        for _ in 1...2 {
            model.isShown = true
            settle(sheet)
            XCTAssertEqual(sheet.host.presentedHosts.count, 1)
            model.isShown = false
            settle(sheet)
            XCTAssertEqual(sheet.host.presentedHosts.count, 0)
        }

        let item = stage { Text("base").sheet(item: $0.document) { Text("document \($0.id)") } }
        model.document = Document(id: 1)
        settle(item)
        XCTAssertEqual(item.host.presentedHosts.count, 1)
        model.document = nil
        settle(item)
        XCTAssertEqual(item.host.presentedHosts.count, 0)

        let popover = stage { Text("base").popover(isPresented: $0.isShown) { Text("popover") } }
        model.isShown = true
        settle(popover)
        XCTAssertEqual(popover.host.presentedHosts.count, 1)
        model.isShown = false
        settle(popover)
        XCTAssertEqual(popover.host.presentedHosts.count, 0)

        let alert = stage { Text("base").alert("Keep both?", isPresented: $0.isShown) { Button("Keep") {} } }
        model.isShown = true
        settle(alert)
        XCTAssertEqual(alert.platform.pendingAlerts.count, 1)
        model.isShown = false
        settle(alert)
        XCTAssertEqual(alert.platform.pendingAlerts.count, 0)
        XCTAssertEqual(evaluations.value, 4, "each once")
    }

    /// What a presentation's or a group's closure reads is read there, and
    /// not by the body that made the closure.
    func testContentMadeByAClosureFollowsTheModel() throws {
        let group = stage { model in
            DisclosureGroup(isExpanded: .constant(true)) { Text(model.wrappedValue.name) } label: { Text("Group") }
        }
        XCTAssertTrue(group.texts.contains("start"))
        model.name = "lid"
        group.update()
        XCTAssertTrue(group.texts.contains("lid"))

        model.document = Document(id: 1)
        let sheet = stage { model in
            Text("base").sheet(item: model.document) { Text("\(model.wrappedValue.name) \($0.id) \($0.name)") }
        }
        settle(sheet)
        func shown() -> [String] { sheet.window.sheets.last.map { texts($0.content) } ?? [] }
        XCTAssertEqual(shown(), ["lid 1 a"])
        model.name = "hinge"
        settle(sheet)
        XCTAssertEqual(shown(), ["hinge 1 a"])
        // The same document, changed.
        model.document = Document(id: 1, name: "b")
        settle(sheet)
        XCTAssertEqual(shown(), ["hinge 1 b"])
        XCTAssertEqual(sheet.window.sheets.count, 1)
        XCTAssertEqual(evaluations.value, 2, "each once")
    }

    private func texts(_ element: HeadlessElement) -> [String] {
        element.subtree.compactMap { ($0 as? HeadlessTextElement)?.string }
    }

    /// In a hosting view, where a field is an `NSTextField` and a switch has
    /// an `NSSwitch` standing in for it.
    func testTheViewsOfAHostingViewFollowTheModel() throws {
        Platform.install(HeadlessPlatform())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Bound(model: model, evaluations: evaluations) { model in
            Toggle("Grid", isOn: model.isOn).toggleStyle(.switch)
            TextField("Name", text: model.name)
        })
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            view.subviews.flatMap { [$0 as? T].compactMap { $0 } + views(type, in: $0) }
        }
        let field = try XCTUnwrap(views(NSTextField.self, in: host).first)
        let toggle = try XCTUnwrap(views(NSSwitch.self, in: host).first)
        XCTAssertEqual(field.stringValue, "start")
        XCTAssertEqual(toggle.state, .off)
        model.name = "lid"
        model.isOn = true
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(field.stringValue, "lid")
        XCTAssertEqual(toggle.state, .on)
        XCTAssertEqual(evaluations.value, 1)
    }
}
