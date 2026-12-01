import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// A control and its label are one element to assistive technology: the
// platform control is named by the label's text, and the label SwiftUI draws
// is hidden, so that a screen reader does not read the word twice.

private final class Flag {
    var isOn = true
    var level = 0.5
    var choice = 1
}

@MainActor
final class ControlNamingTests: XCTestCase {
    func testAButtonIsNamedByItsLabel() throws {
        let stage = controlStage(Button("Greet") {})
        let button = try stage.control(.button)
        XCTAssertEqual(button.accessibility.label, "Greet")
        XCTAssertTrue(try stage.text("Greet").accessibility.isHidden, "the drawn label is not read on its own")
    }

    func testAToggleASliderAndAPickerAreNamedByTheirLabels() throws {
        let flag = Flag()
        let isOn = Binding(get: { flag.isOn }, set: { flag.isOn = $0 })
        let level = Binding(get: { flag.level }, set: { flag.level = $0 })
        let choice = Binding(get: { flag.choice }, set: { flag.choice = $0 })
        let stage = controlStage(VStack {
            Toggle("Rounded corners", isOn: isOn)
            Slider(value: level) { Text("Strength") }
            Picker("Flavour", selection: choice) {
                Text("Vanilla").tag(1)
                Text("Chocolate").tag(2)
            }
        })
        XCTAssertEqual(try stage.control(.checkBox).accessibility.label, "Rounded corners")
        XCTAssertEqual(try stage.control(.slider).accessibility.label, "Strength")
        XCTAssertEqual(try stage.control(.picker).accessibility.label, "Flavour")
        XCTAssertTrue(try stage.text("Rounded corners").accessibility.isHidden)
        XCTAssertTrue(try stage.text("Strength").accessibility.isHidden)
        XCTAssertTrue(try stage.text("Flavour").accessibility.isHidden)
    }

    func testTextOutsideAControlIsStillRead() throws {
        let stage = controlStage(VStack {
            Text("Press Greet.")
            Button("Greet") {}
        })
        XCTAssertFalse(try stage.text("Press Greet.").accessibility.isHidden)
        XCTAssertEqual(try stage.text("Press Greet.").accessibility.label, "Press Greet.")
    }
}
