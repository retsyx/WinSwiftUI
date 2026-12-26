@testable import WSUAppKit
@testable import WSUWebKit
import XCTest

/// Loading pages of a scheme of the app's own: the policy first, then the
/// handler's tasks, then how the load ended.
@MainActor
final class WebViewLoadingTests: XCTestCase {
    private var site: TestSite!

    override func setUp() async throws {
        try WebKitTesting.prepare()
        site = TestSite()
    }

    func testAPageOfTheAppsSchemeLoadsAfterThePolicyAllowsIt() async throws {
        site.page("page", "<!DOCTYPE html><body><p id=\"text\">Hello</p></body>")
        let webView = site.makeWebView()
        let navigation = try await site.load(webView, "page")
        XCTAssertEqual(site.events, ["policy wsu-test://site/page", "start wsu-test://site/page", "finish"])
        XCTAssertTrue(site.finished.first === navigation, "The delegate hears of the navigation that load returned.")
        XCTAssertEqual(site.actions.first?.targetFrame?.isMainFrame, true)
        XCTAssertEqual(site.requests.first?.httpMethod, "GET")
        let text = try await webView.run("return document.getElementById('text').textContent")
        XCTAssertEqual(text as? String, "Hello")
    }

    func testANavigationThePolicyCancelsRequestsNothing() async throws {
        site.page("page", "<!DOCTYPE html><body>one</body>")
        site.page("other", "<!DOCTYPE html><body>two</body>")
        site.policy = { $0.request.url == TestSite.url("page") ? .allow : .cancel }
        let webView = site.makeWebView()
        webView.load(URLRequest(url: TestSite.url("other")))
        // The answer to the next load comes after anything the cancelled one would have brought.
        try await site.load(webView, "page")
        XCTAssertEqual(site.events, ["policy wsu-test://site/other", "policy wsu-test://site/page", "start wsu-test://site/page", "finish"])
        let text = try await webView.run("return document.body.textContent")
        XCTAssertEqual(text as? String, "one")
    }

    func testATaskMayBeAnsweredLater() async throws {
        site.page("page", "<!DOCTYPE html><body>late</body>")
        site.holdsTasks = true
        let webView = site.makeWebView()
        webView.load(URLRequest(url: TestSite.url("page")))
        let asked = await WebKitTesting.wait { self.site.held.count == 1 }
        XCTAssertTrue(asked)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(site.outcomes.count, 0, "The page waits for the task.")
        site.answer(site.held[0])
        let loaded = await WebKitTesting.wait { self.site.outcomes.count == 1 }
        XCTAssertTrue(loaded)
        XCTAssertNil(site.outcomes.first?.error)
    }

    /// The page's own policy for what it loads lets a script of the app's
    /// fetch from the page's scheme.
    func testAScriptFetchesFromThePagesSchemeUnderItsContentSecurityPolicy() async throws {
        site.page("page", """
            <!DOCTYPE html>
            <meta http-equiv="Content-Security-Policy"
                  content="default-src 'none'; connect-src wsu-test: blob:; img-src blob:; style-src 'unsafe-inline'">
            <body></body>
            """)
        site.resources["drawing"] = TestSite.Resource(type: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8))
        let webView = site.makeWebView(allowsPageScripts: false)
        try await site.load(webView, "page")
        let result = try await webView.run("""
            const file = await (await fetch("drawing")).blob();
            const request = new XMLHttpRequest();
            request.open("GET", URL.createObjectURL(file));
            request.responseType = "document";
            await new Promise(done => { request.onloadend = done; request.send(); });
            return [file.type, file.size, request.response.documentElement instanceof SVGSVGElement];
            """)
        let values = try XCTUnwrap(result as? [Any])
        XCTAssertEqual(values[0] as? String, "image/svg+xml")
        XCTAssertEqual(values[1] as? Int, 41)
        XCTAssertEqual(values[2] as? Bool, true)
        XCTAssertTrue(site.events.contains("start wsu-test://site/drawing"))
    }

    func testATaskThatFailsFailsTheRequest() async throws {
        site.page("page", "<!DOCTYPE html><body></body>")
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let result = try await webView.run("try { await fetch('missing'); return 'fetched'; } catch (error) { return 'failed'; }")
        XCTAssertEqual(result as? String, "failed")
        // A page that cannot be fetched is a load that fails.
        do {
            try await site.load(webView, "missing")
            XCTFail("The load must fail.")
        } catch let error as TestTimeout {
            XCTFail("\(error)")
        } catch {
            XCTAssertTrue(site.events.last?.hasPrefix("fail provisional") == true, "\(site.events)")
        }
    }

    func testAPageWithAnErrorStatusIsAPage() async throws {
        site.resources["gone"] = TestSite.Resource(body: Data("<!DOCTYPE html><body>Not here</body>".utf8), status: 404)
        let webView = site.makeWebView()
        try await site.load(webView, "gone")
        XCTAssertEqual(site.events.last, "finish")
        let text = try await webView.run("return document.body.textContent")
        XCTAssertEqual(text as? String, "Not here")
    }

    func testARequestCarriesItsMethodHeadersAndBody() async throws {
        site.page("page", "<!DOCTYPE html><body></body>")
        site.resources["post"] = TestSite.Resource(type: "text/plain", body: Data("ok".utf8))
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let answer = try await webView.run("""
            const response = await fetch("post", { method: "POST", headers: { "X-Test": "one" }, body: "sent" });
            return await response.text();
            """)
        XCTAssertEqual(answer as? String, "ok")
        let request = try XCTUnwrap(site.requests.last)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Test"), "one")
        XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) }, "sent")
    }

    func testStoppingALoadStopsItsTasks() async throws {
        site.holdsTasks = true
        let webView = site.makeWebView()
        webView.load(URLRequest(url: TestSite.url("page")))
        let asked = await WebKitTesting.wait { self.site.held.count == 1 }
        XCTAssertTrue(asked)
        webView.stopLoading()
        XCTAssertEqual(site.stopped.count, 1)
        XCTAssertTrue(site.stopped.first === site.held.first)
        let ended = await WebKitTesting.wait { self.site.outcomes.count == 1 }
        XCTAssertTrue(ended, "\(site.events)")
        XCTAssertEqual((site.outcomes.first?.error as? URLError)?.code, .cancelled, "\(site.events)")
    }
}
