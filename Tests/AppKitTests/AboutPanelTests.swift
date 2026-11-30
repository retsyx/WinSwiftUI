@testable import WSUAppKit
import WSUPlatform
import XCTest

final class AboutPanelTests: XCTestCase {
    func testTheFactsComeFromTheOptionsAndAreLeftOutWhenUnknown() {
        onMainActor {
            let credits = NSAttributedString(string: "Made with care.")
            let all = _NSAboutPanel.Facts(options: [
                .applicationName: "Widgets", .applicationVersion: "1.2", .version: "345", .credits: credits,
            ])
            XCTAssertEqual(all.name, "Widgets")
            XCTAssertTrue(all.details.hasPrefix("Version 1.2 (345)\n\nMade with care."), all.details)

            // One half of the version alone.
            XCTAssertTrue(_NSAboutPanel.Facts(options: [.applicationVersion: "2.0"]).details.hasPrefix("Version 2.0"))
            // Nothing given: the name is the bundle's or the process's, never empty.
            XCTAssertFalse(_NSAboutPanel.Facts(options: [:]).name.isEmpty)
        }
    }

    func testTheAboutPanelIsAnAlertOverTheKeyWindow() {
        onMainActor {
            let platform = installHeadlessPlatform()
            NSApplication.shared._resetMenusAndPanels()
            let window = makeShownWindow()
            NSApplication.shared.orderFrontStandardAboutPanel(options: [.applicationName: "Widgets", .applicationVersion: "1.2"])
            XCTAssertEqual(platform.alerts.count, 1)
            let shown = platform.alerts[0]
            XCTAssertEqual(shown.alert.title, "Widgets")
            XCTAssertTrue(shown.alert.message.hasPrefix("Version 1.2"))
            XCTAssertEqual(shown.alert.style, .informational)
            XCTAssertEqual(shown.alert.buttons.map(\.title), ["OK"])
            XCTAssertNotNil(window.attachedSheet, "it is the window's sheet until answered")

            // Asked again while it is up: still one.
            NSApplication.shared.orderFrontStandardAboutPanel(nil)
            XCTAssertEqual(platform.alerts.count, 1)

            shown.respond(buttonTitled: "OK")
            XCTAssertNil(window.attachedSheet)
            // And it can be shown again.
            NSApplication.shared.orderFrontStandardAboutPanel(nil)
            XCTAssertEqual(platform.alerts.count, 2)
            platform.alerts[1].respond(button: 0)
        }
    }
}
