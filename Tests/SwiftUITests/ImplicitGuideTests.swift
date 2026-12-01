import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// A stack's alignment guide is explicit only where a child's is. A stack
// that made its own line explicit passed it up through every container, and
// a frame around a column holding such a stack aligned the column by it:
// LAD's whole workspace was centred on the toolbar in its header.

@MainActor
final class ImplicitGuideTests: XCTestCase {
    func testAColumnInAFlexibleFrameFillsItFromTheTop() throws {
        let stage = controlStage(
            VStack(spacing: 0) {
                HStack {
                    Text("Header")
                    Spacer()
                    Text("Save")
                }
                .frame(height: 50)
                Color.blue.frame(maxHeight: .infinity)
            }
            .frame(minWidth: 200, minHeight: 100)
        )
        // The header is at the top of the 300-point window, not centred on it.
        XCTAssertEqual(stage.frameInWindow(try stage.text("Header")).minY, 15, accuracy: 0.5,
                       "the header's text sits in the middle of its 50 points at the top")
    }

    func testAStackWhoseChildSetsTheGuideStillReportsIt() throws {
        // A child's explicit guide still makes the stack's: two columns side
        // by side, aligned on a guide one of them moves.
        let stage = controlStage(
            HStack(alignment: .top) {
                VStack {
                    Text("A").alignmentGuide(.top) { _ in 20 }
                }
                Text("B")
            }
        )
        let a = stage.frameInWindow(try stage.text("A"))
        let b = stage.frameInWindow(try stage.text("B"))
        XCTAssertEqual(b.minY - a.minY, 20, accuracy: 0.5, "B's top meets A's guide, 20 below A's top")
    }
}
