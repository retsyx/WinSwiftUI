@testable import WSUAppKit
@testable import WSUWebKit
import WinSDK
import XCTest

/// What a page can reach: the network where its navigation policy and its
/// own content security policy let it, the user's files never, the desktop
/// never. The network is a listener of the test's own on the loopback
/// address, which counts every connection made to it.
@MainActor
final class WebViewIsolationTests: XCTestCase {
    private var site: TestSite!
    private var listener: LoopbackListener!

    override func setUp() async throws {
        try WebKitTesting.prepare()
        site = TestSite()
        listener = try LoopbackListener()
    }

    /// Everything a drawing program's file, or a hostile one, can name.
    /// `leaving` adds what makes the page itself go elsewhere, which is the
    /// navigation delegate's to refuse and no content security policy's.
    private func references(_ web: String, _ local: String, leaving: Bool = true) -> String {
        let refresh = leaving ? "<meta http-equiv=\"refresh\" content=\"0;url=\(web)n\"/>" : ""
        return """
        <style>@import url("\(web)b.css"); @font-face { font-family: F; src: url("\(web)f.woff") } text { font-family: F }
        .styled { fill: url("\(web)c.svg#p"); mask: url("\(web)d.svg#m"); filter: url("\(web)e.svg#f") }</style>
        <rect width="100" height="60" fill="green"/><text y="50" fill="green">text</text><rect class="styled" width="1" height="1"/>
        <image href="\(web)g.png" width="100" height="50"/><image xlink:href="\(web)h.svg" width="100" height="50"/>
        <image href="\(local)" width="100" height="50"/>
        <use href="\(web)i.svg#r"/>
        <script>document.documentElement.innerHTML = '<rect width="100" height="60" fill="red"/>'; new Image().src = '\(web)j.png'</script>
        <script href="\(web)k.js"/>
        <foreignObject width="1" height="1"><div xmlns="http://www.w3.org/1999/xhtml"><link rel="stylesheet" href="\(web)l.css"/>
        <link rel="preconnect" href="\(web)"/><link rel="preload" as="image" href="\(web)m.png"/>
        \(refresh)<img src="\(web)o.png"/><img src="\(local)"/>
        <iframe src="\(web)p"/><object data="\(web)q"/><video src="\(web)r.mp4" poster="\(web)s.png"/></div></foreignObject>
        """
    }

    /// A file of the test's own, in a folder of its own that is removed.
    private func makeLocalFile() throws -> (url: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUWebKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("secret.svg")
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><rect width=\"10\" height=\"10\" fill=\"red\"/></svg>".utf8)
            .write(to: file)
        return (file, folder)
    }

    /// A frame the delegate refused requests nothing, also where the frame
    /// that holds it came from another origin than the page, which the
    /// engine draws in a process of its own.
    func testARefusedFrameInsideAnAllowedFrameOfAnotherOriginRequestsNothing() async throws {
        let outer = try LoopbackListener(serving: "<!DOCTYPE html><body><iframe src=\"\(listener.address)inner\"></iframe></body>")
        site.page("holder", "<!DOCTYPE html><body><iframe src=\"\(outer.address)frame\"></iframe></body>")
        let refused = listener.address
        site.policy = { $0.request.url?.absoluteString.hasPrefix(refused) == true ? .cancel : .allow }
        let webView = site.makeWebView()
        try await site.load(webView, "holder")
        let asked = await WebKitTesting.wait(20) { self.site.events.contains("policy \(refused)inner") }
        XCTAssertTrue(asked, "The delegate is asked about the frame inside the frame: \(site.events)")
        let outside = try await outer.reachedSoFar()
        XCTAssertFalse(outside.isEmpty, "The frame the delegate allowed is loaded.")
        let reached = try await listener.reachedSoFar()
        XCTAssertEqual(reached, [], "The frame the delegate refused must request nothing.")
        _ = webView
    }

    /// The control for the tests below: a page that nothing holds back does
    /// reach the listener, so a test that finds nothing there has looked.
    func testAPageThatMayReachesTheNetwork() async throws {
        site.page("open", "<!DOCTYPE html><body><img src=\"\(listener.address)a.png\"></body>")
        let webView = site.makeWebView()
        try await site.load(webView, "open")
        let reached = try await listener.reachedSoFar()
        XCTAssertFalse(reached.isEmpty, "An image on the network is asked for.")
    }

    /// A drawing shown as a page shows an image, by a page whose policy lets
    /// it load only itself, with scripts of its own not allowed: as an app
    /// draws a file it does not trust.
    func testAnUntrustedDrawingReachesNothingAndRunsNothing() async throws {
        let local = try makeLocalFile()
        defer { try? FileManager.default.removeItem(at: local.folder) }
        let web = listener.address
        site.page("page", """
            <!DOCTYPE html>
            <meta http-equiv="Content-Security-Policy"
                  content="default-src 'none'; connect-src wsu-test: blob:; img-src blob:; style-src 'unsafe-inline'">
            <style>html { overflow: hidden } body { margin: 0 }</style>
            <body></body>
            """)
        site.resources["drawing"] = TestSite.Resource(type: "image/svg+xml", body: Data("""
            <?xml-stylesheet type="text/css" href="\(web)a.css"?>
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="60"
                 onload="document.documentElement.innerHTML = ''">
            \(references(web, local.url.absoluteString))
            </svg>
            """.utf8))
        site.policy = { $0.request.url == TestSite.url("page") ? .allow : .cancel }
        let webView = site.makeWebView(width: 100, height: 60, allowsPageScripts: false)
        try await site.load(webView, "page")

        // First as an image, which loads and runs nothing of its own.
        let size = try await webView.run("""
            const file = await (await fetch("drawing")).blob(), image = new Image();
            image.src = URL.createObjectURL(file);
            await image.decode();
            image.style = "display: block";
            document.body.replaceChildren(image);
            return [image.naturalWidth, image.naturalHeight];
            """)
        XCTAssertEqual(size as? [Double], [100, 60])
        // Below the linked images, which are not there: the engine marks the place of an image it could not load.
        let asImage = try await webView.picture()
        for (x, y) in [(10, 55), (50, 57), (90, 55)] { XCTAssertEqual(asImage.color(x, y), [0, 128, 0, 255], "as an image, at \(x), \(y)") }
        let afterImage = try await listener.reachedSoFar()
        XCTAssertEqual(afterImage, [], "A drawing shown as an image must reach nothing.")

        // Then as part of the page itself, where only the page's policies hold it back.
        let children = try await webView.run("""
            const request = new XMLHttpRequest();
            request.open("GET", URL.createObjectURL(await (await fetch("drawing")).blob()));
            request.responseType = "document";
            await new Promise(done => { request.onloadend = done; request.send(); });
            const copy = document.importNode(request.response.documentElement, true);
            document.body.replaceChildren(copy);
            await new Promise(done => setTimeout(done, 300));
            return copy.childElementCount;
            """)
        XCTAssertGreaterThan(try XCTUnwrap(children as? Int), 5, "No script of the drawing emptied it.")
        let inPage = try await webView.picture()
        for (x, y) in [(10, 55), (50, 57), (90, 55)] { XCTAssertEqual(inPage.color(x, y), [0, 128, 0, 255], "in the page, at \(x), \(y)") }
        XCTAssertTrue(site.events.contains("policy \(web)n"), "The page's own navigation is the delegate's to refuse: \(site.events)")

        let reached = try await listener.reachedSoFar()
        XCTAssertEqual(reached, [], "The drawing must reach nothing.")
        XCTAssertEqual(site.events.filter { $0.hasPrefix("start") }.map { String($0.dropFirst(6)) }.filter { !$0.hasSuffix("/drawing") },
                       ["wsu-test://site/page"], "Nothing else is asked of the app's scheme either.")
    }

    /// The same references in a page with scripts, held back by the page's
    /// content security policy alone.
    func testAContentSecurityPolicyKeepsAPageOffTheNetwork() async throws {
        let web = listener.address
        site.page("page", """
            <!DOCTYPE html>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <body><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="60">
            \(references(web, web + "local.png", leaving: false))
            </svg>
            <script src="\(web)t.js"></script><img src="\(web)u.png"><link rel="stylesheet" href="\(web)v.css">
            <iframe src="\(web)w"></iframe><form id="form" action="\(web)x" method="post"></form>
            </body>
            """)
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let attempts = try await webView.run("""
            const failed = [];
            try { await fetch(web + "y"); } catch { failed.push("fetch"); }
            try { navigator.sendBeacon(web + "z"); } catch { failed.push("beacon"); }
            await new Promise(done => { const image = new Image(); image.onerror = () => { failed.push("image"); done(); }; image.onload = done; image.src = web + "0.png"; });
            await new Promise(done => setTimeout(done, 300));
            return failed;
            """, ["web": web])
        XCTAssertEqual((attempts as? [String])?.contains("fetch"), true)
        XCTAssertEqual((attempts as? [String])?.contains("image"), true)
        let reached = try await listener.reachedSoFar()
        XCTAssertEqual(reached, [], "The page must reach nothing.")
    }

    /// The navigation delegate is asked about a frame before anything of it
    /// is requested, and its refusal is the end of it.
    func testAFramesNavigationWaitsForThePolicy() async throws {
        let frame = listener.address + "frame"
        site.page("framed", "<!DOCTYPE html><body><iframe src=\"\(frame)\"></iframe></body>")
        site.policy = { $0.targetFrame?.isMainFrame == true ? .allow : .cancel }
        let webView = site.makeWebView()
        try await site.load(webView, "framed")
        let asked = await WebKitTesting.wait { self.site.events.contains("policy \(frame)") }
        XCTAssertTrue(asked, "\(site.events)")
        XCTAssertEqual(site.actions.last?.targetFrame?.isMainFrame, false)
        XCTAssertEqual(site.actions.last?.request.url?.absoluteString, frame)
        let refused = try await listener.reachedSoFar()
        XCTAssertEqual(refused, [], "A frame the policy refused requests nothing.")

        // And one it allows is requested: the policy was what held it back.
        let open = TestSite()
        open.resources = site.resources
        let allowed = open.makeWebView()
        try await open.load(allowed, "framed")
        let asked2 = await WebKitTesting.wait { open.events.contains("policy \(frame)") }
        XCTAssertTrue(asked2)
        let reached = try await listener.reachedSoFar()
        XCTAssertFalse(reached.isEmpty)
    }

    /// A page's own navigation elsewhere is the policy's to refuse too.
    func testAPagesOwnNavigationWaitsForThePolicy() async throws {
        let target = listener.address + "elsewhere"
        site.page("leaving", "<!DOCTYPE html><meta http-equiv=\"refresh\" content=\"0;url=\(target)\"><body>here</body>")
        site.policy = { $0.request.url?.scheme == TestSite.scheme ? .allow : .cancel }
        let webView = site.makeWebView()
        try await site.load(webView, "leaving")
        let asked = await WebKitTesting.wait { self.site.events.contains("policy \(target)") }
        XCTAssertTrue(asked, "\(site.events)")
        let reached = try await listener.reachedSoFar()
        XCTAssertEqual(reached, [])
        let text = try await webView.run("return document.body.textContent")
        XCTAssertEqual(text as? String, "here", "The page stays.")
        XCTAssertEqual(site.outcomes.count, 1, "A navigation that was refused is not one that failed.")
    }

    /// The engine can stop the scripts of the pages the app answers for, and
    /// of no other: where the page's scripts are not allowed, no other page
    /// is loaded, and none is asked for.
    func testWithoutPageScriptsOnlyTheAppsOwnPagesLoad() async throws {
        let web = listener.address
        site.page("page", """
            <!DOCTYPE html><body>own<iframe id="web" src="\(web)frame"></iframe>
            <iframe id="made" srcdoc="<body><script>document.body.dataset.ran = 'ran'</script>made</body>"></iframe></body>
            """)
        let webView = site.makeWebView(allowsPageScripts: false)
        try await site.load(webView, "page")
        let frames = try await webView.run("""
            await new Promise(done => setTimeout(done, 300));
            const made = document.getElementById("made").contentDocument;
            return [made.body.lastChild.textContent, made.body.dataset.ran ?? "not run"];
            """)
        XCTAssertEqual(frames as? [String], ["made", "not run"], "A frame the page makes itself loads, with its scripts stopped as the page's are.")
        XCTAssertTrue(site.events.contains("policy \(web)frame"), "The delegate is asked first: \(site.events)")

        for address in [web + "page", "data:text/html,%3Cscript%3Edocument.title%3D'ran'%3C%2Fscript%3Edata"] {
            do {
                try await site.load(webView, url: URL(string: address)!)
                XCTFail("\(address) must not load.")
            } catch let error as WKError {
                XCTAssertEqual(error.code, .unknown)
                XCTAssertTrue(error.localizedDescription.contains("scripts"), error.localizedDescription)
                XCTAssertTrue(site.events.last?.hasPrefix("fail provisional") == true, "\(site.events)")
            }
        }
        let stayed = try await webView.run("return [location.href, document.body.firstChild.textContent, document.title]")
        XCTAssertEqual(stayed as? [String], [TestSite.url("page").absoluteString, "own", ""], "The page stays.")
        let reached = try await listener.reachedSoFar()
        XCTAssertEqual(reached, [], "Nothing is asked of a page that will not be loaded.")

        // Where the page's scripts are allowed the same frame and the same page are asked for.
        let open = TestSite()
        open.resources = site.resources
        let allowed = open.makeWebView()
        try await open.load(allowed, "page")
        _ = try? await open.load(allowed, url: URL(string: web + "page")!)
        let asked = try await listener.reachedSoFar()
        XCTAssertFalse(asked.isEmpty)
    }

    func testAPageCannotReadTheUsersFiles() async throws {
        let local = try makeLocalFile()
        defer { try? FileManager.default.removeItem(at: local.folder) }
        let file = local.url.absoluteString
        site.page("page", "<!DOCTYPE html><body><img id=\"image\" src=\"\(file)\"><iframe id=\"frame\" src=\"\(file)\"></iframe></body>")
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let result = try await webView.run("""
            const read = [];
            try { read.push("fetch " + (await (await fetch(file)).text()).length); } catch { read.push("fetch refused"); }
            await new Promise(done => {
                const request = new XMLHttpRequest();
                request.onloadend = () => { read.push("request " + request.status + " " + (request.responseText ?? "").length); done(); };
                try { request.open("GET", file); request.send(); } catch { read.push("request refused"); done(); }
            });
            await new Promise(done => setTimeout(done, 200));
            read.push("image " + document.getElementById("image").naturalWidth);
            let frame = "unreadable";
            try { frame = document.getElementById("frame").contentDocument?.documentElement?.outerHTML?.includes("rect") ? "read" : "empty"; } catch {}
            read.push("frame " + frame);
            return read;
            """, ["file": file])
        let read = try XCTUnwrap(result as? [String])
        XCTAssertEqual(read[0], "fetch refused")
        XCTAssertTrue(read[1] == "request refused" || read[1] == "request 0 0", read[1])
        XCTAssertEqual(read[2], "image 0")
        XCTAssertNotEqual(read[3], "frame read")
        // Nor can the page take itself there.
        _ = try await webView.run("location.href = file; await new Promise(done => setTimeout(done, 300))", ["file": file])
        let stayed = try await webView.run("return [location.href, document.getElementById('image') !== null]")
        XCTAssertEqual((stayed as? [Any])?.first as? String, TestSite.url("page").absoluteString)
        XCTAssertEqual((stayed as? [Any])?.last as? Bool, true)
    }

    /// What a page asks for that would put a window on the desktop is
    /// refused, as a web view without a UI delegate refuses it.
    func testNothingAPageDoesComesOnTheDesktop() async throws {
        site.page("noisy", """
            <!DOCTYPE html><body><script>
            const answers = [];
            answers.push("alert " + alert("An alert"));
            answers.push("confirm " + confirm("A question"));
            answers.push("prompt " + prompt("A prompt", "default"));
            answers.push("window " + (window.open("about:blank", "_blank", "width=300,height=200") === null ? "refused" : "opened"));
            document.body.dataset.answers = answers.join(", ");
            </script></body>
            """)
        let webView = site.makeWebView()
        try await site.load(webView, "noisy")
        let answers = try await webView.run("""
            await new Promise(done => setTimeout(done, 500));
            return document.body.dataset.answers;
            """)
        XCTAssertEqual(answers as? String, "alert undefined, confirm false, prompt null, window refused")
        let browser = try XCTUnwrap(webView._page?.processIdentifier)
        XCTAssertNotEqual(browser, 0)
        let family = ProcessFamily(browser: browser)
        XCTAssertGreaterThan(family.identifiers.count, 1)
        let shown = VisibleWindows.ofProcesses(family.identifiers.union([GetCurrentProcessId()]))
        XCTAssertEqual(shown, [], "No window of the web view's processes, or of this one, is on the desktop.")
    }
}

