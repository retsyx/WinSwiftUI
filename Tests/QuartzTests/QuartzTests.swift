import XCTest
import WSUQuartz

final class QuartzTests: XCTestCase {
    func testAFileURLIsAPreviewItem() {
        let url = URL(fileURLWithPath: "C:/Temp/picture.png")
        let item: any QLPreviewItem = url as NSURL
        XCTAssertEqual(item.previewItemURL, url)
        // The optional parts of the protocol default to nil.
        XCTAssertNil(item.previewItemTitle)
        XCTAssertNil(item.previewItemDisplayState)
        XCTAssertTrue((item as? NSURL) == url as NSURL)
    }

    func testPreviewViewStyles() {
        XCTAssertEqual(QLPreviewViewStyle.normal.rawValue, 0)
        XCTAssertEqual(QLPreviewViewStyle.compact.rawValue, 1)
    }

    /// Never called: creating a preview view needs the platform. This only
    /// has to compile, and it is how an app wraps the view.
    @MainActor
    private func previewViewUsage(url: URL) {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.shouldCloseWithWindow = false
        view.autostarts = true
        view.previewItem = url as NSURL
        if (view.previewItem as? NSURL) != url as NSURL { view.previewItem = url as NSURL }
        view.refreshPreviewItem()
        view.close()
        let asView: NSView = view
        _ = asView
        if let optional = QLPreviewView(frame: .zero, style: .compact) { optional.close() }
    }
}
