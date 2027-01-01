@testable import WSUAppKit
@testable import WSUWebKit
import XCTest

/// `callAsyncJavaScript` in a world of the app's own: what crosses, what an
/// exception becomes, and what the page and the app's scripts see of each
/// other.
@MainActor
final class WebViewScriptTests: XCTestCase {
    private var site: TestSite!

    override func setUp() async throws {
        try WebKitTesting.prepare()
        site = TestSite()
        site.page("page", "<!DOCTYPE html><body></body>")
    }

    /// Markup with a handler in it, put into the page by the app's script:
    /// the handler is the page's, and says in the page whether it ran.
    private static let handlerInMarkup = """
        document.body.innerHTML = '<img src="x" onerror="document.body.setAttribute(\\'data-ran\\', \\'1\\')">';
        await new Promise(done => setTimeout(done, 400));
        return document.body.getAttribute('data-ran');
        """

    /// A blank page has no document of the app's schemes behind it whose
    /// policy against scripts it would have: the one a web view starts
    /// with, and one the app loads.
    func testAHandlerInMarkupDoesNotRunOnABlankPageWhereThePagesScriptsAreNotAllowed() async throws {
        let allowed = site.makeWebView()
        let ran = try await allowed.run(Self.handlerInMarkup)
        XCTAssertEqual(ran as? String, "1", "Where the page's scripts are allowed the handler runs, so the test can tell.")

        let fresh = site.makeWebView(allowsPageScripts: false)
        let before = try await fresh.run(Self.handlerInMarkup)
        XCTAssertNotEqual(before as? String, "1", "Before anything is loaded no script of the page's runs.")

        let blank = site.makeWebView(allowsPageScripts: false)
        try await site.load(blank, url: URL(string: "about:blank")!)
        let after = try await blank.run(Self.handlerInMarkup)
        XCTAssertNotEqual(after as? String, "1", "On a blank page the app loaded no script of the page's runs.")
        let address = try await blank.run("return location.href")
        XCTAssertEqual(address as? String, "about:blank")
    }

    /// Printing would put a window on the desktop. The page's script says
    /// what it finds where printing is, and calls none of it.
    func testAPageFindsNoPrintingOfTheEngines() async throws {
        site.page("printer", """
            <!DOCTYPE html><body><script>
            const frame = document.createElement("iframe");
            document.body.append(frame);
            const found = [window.print, Window.prototype.print, frame.contentWindow.print].map(String);
            document.body.setAttribute("data-print", JSON.stringify(found));
            </script></body>
            """)
        let webView = site.makeWebView()
        try await site.load(webView, "printer")
        let result = try await webView.run("return JSON.parse(document.body.getAttribute('data-print'))")
        let found = try XCTUnwrap(result as? [String])
        XCTAssertEqual(found.count, 3)
        for (place, text) in zip(["window.print", "Window.prototype.print", "a new frame's print"], found) {
            XCTAssertFalse(text.contains("[native code]"), "\(place) is the engine's own: \(text)")
        }
    }

    func testArgumentsAndResultsCrossAsFoundationValues() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let date = Date(timeIntervalSince1970: 1_700_000_000.5)
        let arguments: [String: Any] = [
            "whole": 42, "real": 0.5, "flag": true, "text": "día \"quoted\" \u{1F600}", "nothing": NSNull(), "when": date,
            "list": [1, "two", [3.5]] as [Any], "table": ["a": 1, "b": ["c": false]] as [String: Any], "huge": Double.infinity,
        ]
        let result = try await webView.run("""
            return {
                types: [typeof whole, typeof real, typeof flag, typeof text, nothing === null, when instanceof Date, Array.isArray(list),
                        typeof table, huge === Infinity],
                whole, real, flag, text, nothing, when, list, table, sum: whole + real, isoDate: when.toISOString(),
                missing: undefined, none: [undefined, NaN, -Infinity],
            };
            """, arguments)
        let values = try XCTUnwrap(result as? [String: Any])
        let types = try XCTUnwrap(values["types"] as? [Any])
        XCTAssertEqual(types.compactMap { $0 as? String }, ["number", "number", "boolean", "string", "object"])
        XCTAssertEqual(types.filter { !($0 is String) }.map { $0 as? Bool }, [true, true, true, true])
        XCTAssertEqual(values["whole"] as? Int, 42)
        XCTAssertEqual(values["real"] as? Double, 0.5)
        XCTAssertEqual(values["flag"] as? Bool, true)
        XCTAssertEqual(values["text"] as? String, "día \"quoted\" \u{1F600}")
        XCTAssertTrue(values["nothing"] is NSNull)
        XCTAssertEqual(values["when"] as? Date, date)
        XCTAssertEqual(values["isoDate"] as? String, "2023-11-14T22:13:20.500Z")
        XCTAssertEqual(values["sum"] as? Double, 42.5)
        let list = try XCTUnwrap(values["list"] as? [Any])
        XCTAssertEqual(list[0] as? Int, 1)
        XCTAssertEqual(list[1] as? String, "two")
        XCTAssertEqual(list[2] as? [Double], [3.5])
        let table = try XCTUnwrap(values["table"] as? [String: Any])
        XCTAssertEqual(table["a"] as? Int, 1)
        XCTAssertEqual((table["b"] as? [String: Any])?["c"] as? Bool, false)
        XCTAssertTrue(values["missing"] is NSNull, "Undefined inside a result is null.")
        let none = try XCTUnwrap(values["none"] as? [Any])
        XCTAssertTrue(none[0] is NSNull)
        XCTAssertEqual((none[1] as? Double)?.isNaN, true)
        XCTAssertEqual(none[2] as? Double, -Double.infinity)
        // A Boolean stays one, and a number does not become one.
        XCTAssertNil(values["whole"] as? Bool)
        XCTAssertEqual((values["flag"] as? NSNumber).map { type(of: $0) == type(of: NSNumber(value: true)) }, true)
    }

    /// The shapes an app reads a result in.
    func testANumberListReadsAsDoubles() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let sides = try await webView.run("return [width * 2, height / 4];", ["width": 24, "height": 2.0])
        XCTAssertEqual(sides as? [Double], [48, 0.5])
        let word = try await webView.run("return 'complex'")
        XCTAssertEqual(word as? String, "complex")
        XCTAssertNil(word as? [Double])
        let null = try await webView.run("return null")
        XCTAssertTrue(null is NSNull)
        XCTAssertNil(null as? [Double])
    }

    /// Every kind of number an app has is a number: on a Mac each is an NSNumber.
    func testNumbersOfEveryKindAreArguments() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let size = CGSize(width: 2828.5, height: 1000)
        let arguments: [String: Any] = [
            "size": [size.width, size.height], "width": size.width, "density": CGFloat(2), "small": Int8(-3), "byte": UInt8(200),
            "wide": UInt64.max, "single": Float(0.25), "long": Int64(9_007_199_254_740_993), "boxed": NSNumber(value: 7.5),
            "boxedFlag": NSNumber(value: false), "mixed": ["a": CGFloat(1.5), "b": [Int32(4), UInt16(5)]] as [String: Any],
        ]
        let result = try await webView.run("""
            return [size, width, density, small, byte, wide, single, long, boxed, boxedFlag, mixed.a, mixed.b,
                    [size, width, density, small, byte, wide, single, long, boxed, mixed.a].every(value => typeof value == "number" || Array.isArray(value)),
                    typeof boxedFlag];
            """, arguments)
        let values = try XCTUnwrap(result as? [Any])
        XCTAssertEqual(values[0] as? [Double], [2828.5, 1000])
        XCTAssertEqual(values[1] as? Double, 2828.5)
        XCTAssertEqual(values[2] as? Double, 2)
        XCTAssertEqual(values[3] as? Int, -3)
        XCTAssertEqual(values[4] as? Int, 200)
        XCTAssertEqual(values[5] as? Double, 18_446_744_073_709_551_616, "The nearest double to the largest 64-bit number.")
        XCTAssertEqual(values[6] as? Double, 0.25)
        XCTAssertEqual(values[7] as? Double, 9_007_199_254_740_992, "A number of JavaScript's is a double.")
        XCTAssertEqual(values[8] as? Double, 7.5)
        XCTAssertEqual(values[9] as? Bool, false)
        XCTAssertEqual(values[10] as? Double, 1.5)
        XCTAssertEqual(values[11] as? [Int], [4, 5])
        XCTAssertEqual(values[12] as? Bool, true)
        XCTAssertEqual(values[13] as? String, "boolean")
    }

    func testAPromiseIsWaitedForAndUndefinedIsNil() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let waited = try await webView.run("return new Promise(done => setTimeout(() => done('later'), 30));")
        XCTAssertEqual(waited as? String, "later")
        let nothing = try await webView.run("document.body.id = 'changed'")
        XCTAssertNil(nothing)
        let changed = try await webView.run("return document.body.id // the body may end in a comment")
        XCTAssertEqual(changed as? String, "changed")
    }

    func testAnExceptionIsAJavaScriptExceptionError() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let scripts = [
            "throw new Error('thrown by the script')": "Error: thrown by the script",
            "await Promise.reject(new TypeError('rejected'))": "TypeError: rejected",
            "throw 'only text'": "only text",
            "return notDefinedAnywhere + 1": "ReferenceError: notDefinedAnywhere is not defined",
            "return (": "SyntaxError",
        ]
        for (script, message) in scripts {
            do {
                _ = try await webView.run(script)
                XCTFail("\(script) must fail.")
            } catch let error as WKError {
                XCTAssertEqual(error.code, .javaScriptExceptionOccurred, script)
                XCTAssertEqual(error.localizedDescription, "A JavaScript exception occurred", script)
                let text = try XCTUnwrap(error.userInfo["WKJavaScriptExceptionMessage"] as? String)
                XCTAssertTrue(text.hasPrefix(message), "\(script): \(text)")
                XCTAssertEqual((error as NSError).domain, WKErrorDomain)
                XCTAssertEqual((error as NSError).code, 4)
            }
        }
        // The web view still runs scripts.
        let after = try await webView.run("return 1")
        XCTAssertEqual(after as? Int, 1)
    }

    func testAResultOfNoKindThatCrossesIsAnError() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        for script in ["return document.body", "return () => 1", "return [1, new Map()]", "return Symbol('s')"] {
            do {
                _ = try await webView.run(script)
                XCTFail("\(script) must fail.")
            } catch let error as WKError {
                XCTAssertEqual(error.code, .javaScriptResultTypeIsUnsupported, script)
            }
        }
        do {
            _ = try await webView.run("return 1", ["view": webView])
            XCTFail("An argument that is no value must fail.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .javaScriptExceptionOccurred)
        }
    }

    /// The page's scripts and the app's share the document and nothing else.
    func testTheAppsWorldIsApartFromThePages() async throws {
        site.page("scripted", """
            <!DOCTYPE html><body><script>
            window.pageValue = 7;
            setInterval(() => { document.body.dataset.sees = typeof window.appValue; }, 10);
            </script></body>
            """)
        let webView = site.makeWebView()
        try await site.load(webView, "scripted")
        let seen = try await webView.run("""
            window.appValue = 1;
            await new Promise(done => setTimeout(done, 100));
            return [typeof window.pageValue, document.body.dataset.sees];
            """)
        XCTAssertEqual(seen as? [String], ["undefined", "undefined"], "Neither sees the other's variable; both see the document.")
    }

    func testAWorldKeepsItsVariablesUntilThePageChanges() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        _ = try await webView.run("window.count = 1")
        let again = try await webView.run("window.count += 1; return window.count")
        XCTAssertEqual(again as? Int, 2)
        let other = try await webView.run("return typeof window.count", in: .world(name: "other"))
        XCTAssertEqual(other as? String, "undefined", "A named world is another world.")
        _ = try await webView.run("window.count = 10", in: .world(name: "other"))
        let own = try await webView.run("return window.count", in: .world(name: "other"))
        XCTAssertEqual(own as? Int, 10)
        XCTAssertTrue(WKContentWorld.world(name: "other") === WKContentWorld.world(name: "other"))
        XCTAssertEqual(WKContentWorld.world(name: "other").name, "other")
        XCTAssertNil(WKContentWorld.defaultClient.name)
        let first = try await webView.run("return window.count")
        XCTAssertEqual(first as? Int, 2)
        try await site.load(webView, "page")
        let afterLoad = try await webView.run("return typeof window.count")
        XCTAssertEqual(afterLoad as? String, "undefined", "A new page is a new world.")
    }

    func testThePagesScriptsDoNotRunWhereTheyAreNotAllowed() async throws {
        site.page("scripted", """
            <!DOCTYPE html>
            <body onload="document.body.dataset.handler = 'ran'">
            <script>document.documentElement.dataset.inline = 'ran'; setTimeout(() => { document.documentElement.dataset.timer = 'ran'; }, 0);</script>
            <script src="code.js"></script>
            <a id="link" href="javascript:void(document.documentElement.dataset.url = 'ran')">link</a>
            <img src="missing.png" onerror="document.documentElement.dataset.error = 'ran'">
            </body>
            """)
        site.resources["code.js"] = TestSite.Resource(type: "text/javascript", body: Data("document.documentElement.dataset.file = 'ran'".utf8))
        let reading = """
            document.getElementById("link").click();
            await new Promise(done => setTimeout(done, 150));
            const root = document.documentElement.dataset;
            return [root.inline, root.timer, root.file, root.url, root.error, document.body.dataset.handler].map(value => value ?? "not run");
            """

        let allowed = site.makeWebView()
        try await site.load(allowed, "scripted")
        let ran = try await allowed.run(reading)
        XCTAssertEqual(ran as? [String], Array(repeating: "ran", count: 6), "Where they are allowed, every one of them runs.")

        let quiet = TestSite()
        quiet.resources = site.resources
        let refused = quiet.makeWebView(allowsPageScripts: false)
        try await quiet.load(refused, "scripted")
        let notRun = try await refused.run(reading)
        XCTAssertEqual(notRun as? [String], Array(repeating: "not run", count: 6))
        XCTAssertFalse(quiet.events.contains("start wsu-test://site/code.js"), "A script that may not run is not asked for.")
    }

    /// Timers are the app's too where the page's scripts are not allowed:
    /// what stops the page's scripts stops nothing else.
    func testTimersRunInTheAppsWorldWhereThePagesScriptsAreNotAllowed() async throws {
        let webView = site.makeWebView(allowsPageScripts: false)
        try await site.load(webView, "page")
        let result = try await webView.run("""
            const order = [];
            const start = performance.now();
            await new Promise(done => {
                setTimeout(() => order.push("second"), 60);
                setTimeout(text => order.push(text), 20, "first");
                const cancelled = setTimeout(() => order.push("cancelled"), 30);
                clearTimeout(cancelled);
                let ticks = 0;
                const ticking = setInterval(() => {
                    order.push("tick");
                    if (++ticks == 3) { clearInterval(ticking); setTimeout(done, 80); }
                }, 10);
            });
            return { order: order.filter(entry => entry != "tick"), ticks: order.filter(entry => entry == "tick").length,
                     waited: performance.now() - start };
            """)
        let values = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(values["order"] as? [String], ["first", "second"])
        XCTAssertEqual(values["ticks"] as? Int, 3)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(values["waited"] as? Double), 100)
        // A timer given text has the text run as a script of the page's: it does not.
        _ = try await webView.run("try { setTimeout('document.title = \"ran\"', 1) } catch {} await new Promise(done => setTimeout(done, 100))")
        let title = try await webView.run("return document.title")
        XCTAssertEqual(title as? String, "")
    }

    /// A canvas shows what was drawn on it, and an animation frame comes,
    /// where the page's scripts are not allowed: an app draws its picture so.
    func testACanvasIsShownWhereThePagesScriptsAreNotAllowed() async throws {
        for allowed in [false, true] {
            let webView = site.makeWebView(width: 40, height: 20, allowsPageScripts: allowed)
            try await site.load(webView, "page")
            let frame = try await webView.run("""
                const canvas = document.createElement("canvas");
                canvas.width = 40;
                canvas.height = 20;
                canvas.style = "display: block; position: absolute; left: 0; top: 0";
                const context = canvas.getContext("2d");
                context.fillStyle = "rgb(0, 128, 255)";
                context.fillRect(0, 0, 40, 20);
                document.body.replaceChildren(canvas);
                await new Promise(done => requestAnimationFrame(done));
                return [canvas.getBoundingClientRect().width, canvas.getBoundingClientRect().height];
                """)
            XCTAssertEqual(frame as? [Double], [40, 20], "The canvas is laid out as a canvas, scripts allowed: \(allowed)")
            let picture = try await webView.picture()
            XCTAssertEqual(picture.color(20, 10), [0, 128, 255, 255], "scripts allowed: \(allowed)")
        }
    }
}
