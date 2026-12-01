import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Controls that stretch along their row, as SwiftUI's do: a slider or a text
// field beside a label takes what the row has left.

private final class SliderValue {
    var value = 0.5
}

@MainActor
final class StretchingControlTests: XCTestCase {
    func testASliderBesideALabelTakesTheRestOfItsRow() throws {
        let value = SliderValue()
        let binding = Binding(get: { value.value }, set: { value.value = $0 })
        let stage = controlStage(VStack(alignment: .leading) {
            HStack {
                Text("Strength")
                Slider(value: binding)
            }
        })
        let slider = try stage.control(.slider)
        // "Strength" is 80 wide; the row is 400; the default spacing is 8.
        XCTAssertEqual(slider.frame.width, 400 - 80 - 8, accuracy: 0.5)
    }

    func testASliderAloneInARowTakesTheRow() throws {
        let value = SliderValue()
        let binding = Binding(get: { value.value }, set: { value.value = $0 })
        let stage = controlStage(VStack(alignment: .leading) {
            Slider(value: binding)
        })
        XCTAssertEqual(try stage.control(.slider).frame.width, 400, accuracy: 0.5)
    }
}
