import Observation
import WinSDK
import XCTest
@testable import WSUSwiftUI

@Observable private final class Model { var isOn = false; var texts = ["a", "b"] }
private struct Shown: View {
    @Bindable var model: Model
    var body: some View { Toggle("Box", isOn: $model.isOn) }
}
private struct Listed: View {
    let model: Model
    var body: some View { VStack { ForEach(0..<2) { Text(model.texts[$0]) } } }
}

@MainActor
final class TmpMeasureTests: XCTestCase {
    private func memory() -> Int {
        var c = PROCESS_MEMORY_COUNTERS()
        K32GetProcessMemoryInfo(GetCurrentProcess(), &c, DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS>.size))
        return Int(c.PagefileUsage)
    }
    private func measure<V: View>(_ name: String, _ view: V, change: () -> Void) {
        let stage = controlStage(view)
        let clock = ContinuousClock()
        for _ in 0..<100 { stage.host.setRoot(view); stage.update() }
        let before = memory()
        let time = clock.measure { for _ in 0..<100_000 { stage.host.setRoot(view); stage.update() } }
        let after = memory()
        let first = clock.measure { change() }
        let rest = clock.measure { stage.update() }
        print("MEASURED", name, time, "memory MB", Double(after - before) / 1_048_576, "first change", first, "then update", rest)
    }
    func testToggle() { let m = Model(); measure("toggle", Shown(model: m)) { m.isOn = true } }
    func testForEach() { let m = Model(); measure("foreach", Listed(model: m)) { m.texts[0] = "c" } }
}
