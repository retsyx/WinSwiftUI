import Foundation
import WinSDK
import WSUPlatform

// A web page of the seam (`WebEngine`), under whichever platform runs the
// scenarios: the engine is the bridge's on both, in a view of its own thread,
// and what it reports comes over the main queue, which WinUI's loop drains
// under the bridge platform and the scenarios' own loop under the headless
// one. The page is off screen; its browser processes are the scenario's own
// and end with the page.

@MainActor
private final class WebPageClient: PlatformWebPageDelegate {
    var decided: [String] = []
    var requested: [String] = []
    var finished: [(token: UInt64, failure: WebNavigationFailure?)] = []

    func webPage(_ page: any PlatformWebPage, decidePolicyFor navigation: WebNavigation, decide: @escaping @MainActor (Bool) -> Void) {
        decided.append(navigation.url)
        decide(navigation.url.hasSuffix("/page"))
    }

    func webPage(_ page: any PlatformWebPage, didFinish token: UInt64, failure: WebNavigationFailure?) {
        finished.append((token, failure))
    }

    func webPage(_ page: any PlatformWebPage, didRequest request: WebResourceRequest,
                 respond: @escaping @MainActor (WebResourceResponse?) -> Void) {
        requested.append(request.url)
        let html = "<!DOCTYPE html><style>html, body { margin: 0; background: rgb(0, 128, 255) }</style><body>page</body>"
        respond(WebResourceResponse(status: 200, headers: [("Content-Type", "text/html")], body: Data(html.utf8)))
    }

    func webPageProcessDidEnd(_ page: any PlatformWebPage) {}
}

@MainActor
func webPageScenario(_ h: Harness, _ runner: Runner) async {
    guard let engine = WebEngine.current else {
        h.check(false, "a program that links the bridge platform has its web engine")
        return
    }
    let client = WebPageClient()
    let page = engine.makePage(WebPageOptions(size: CGSize(width: 60, height: 40), scale: 2, schemes: ["wsu-check"],
                                              allowsPageScripts: false, theme: .light), delegate: client)
    let token = page.load("wsu-check://site/page")
    await h.waitUntil(60) { !client.finished.isEmpty }
    guard h.check(client.finished.first?.token == token && client.finished.first?.failure == nil,
                  "a page of the program's own scheme loads (\(client.finished.first?.failure?.message ?? "no failure"))") else {
        page.close()
        return
    }
    h.check(client.decided == ["wsu-check://site/page"] && client.requested == ["wsu-check://site/page"],
            "the delegate was asked, then the page requested: \(client.decided) \(client.requested)")

    var answer: Result<Any?, WebScriptFailure>?
    page.callAsyncFunction("await new Promise(done => setTimeout(done, 10)); return [document.body.textContent, factor * 2, devicePixelRatio];",
                           arguments: ["factor": 21], world: "client") { answer = $0 }
    await h.waitUntil(30) { answer != nil }
    if case .success(let value)? = answer, let values = value as? [Any], values.count == 3 {
        h.check(values[0] as? String == "page" && values[1] as? Int == 42 && values[2] as? Double == 2,
                "a function of the program's runs in the page and its result comes back: \(values)")
    } else {
        h.check(false, "a function of the program's runs in the page: \(String(describing: answer))")
    }

    var picture: Data?
    var captured = false
    page.snapshot { png in
        picture = png
        captured = true
    }
    await h.waitUntil(30) { captured }
    // A PNG file states its width and height, each in four bytes, after its signature and the header chunk's name.
    let bytes = [UInt8](picture ?? Data())
    func number(at offset: Int) -> Int { bytes.count >= offset + 4 ? bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } : 0 }
    h.check(bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) && number(at: 16) == 120 && number(at: 20) == 80,
            "a picture of the page, in its pixels: \(number(at: 16)) x \(number(at: 20))")

    _ = page.load("wsu-check://site/other")
    await h.waitUntil(30) { client.decided.count == 2 }
    await h.sleep(0.3)
    h.check(client.decided.last == "wsu-check://site/other" && client.requested.count == 1 && client.finished.count == 1,
            "a navigation the delegate refuses requests nothing and is not reported as a failure")

    let identifier = page.processIdentifier
    let process = identifier == 0 ? nil : OpenProcess(DWORD(PROCESS_TERMINATE) | DWORD(SYNCHRONIZE), false, identifier)
    h.check(process != nil, "the page has a browser process of its own")
    page.close()
    if let process {
        // Windows ends a process at once, but on a busy machine the process
        // is there a while longer (Bridge/INTERFACE-NOTES.md, 178). One that
        // is being ended refuses to be ended again, which tells it from one
        // that runs freely; it is the scenario's own process.
        let gone = { WaitForSingleObject(process, 0) == WAIT_OBJECT_0 }
        await h.waitUntil(2, gone)
        h.check(gone() || !TerminateProcess(process, 1), "closing the page ends its browser process at once")
        let left = await h.waitUntil(60, gone)
        h.check(left, "the browser process is gone within a minute")
        CloseHandle(process)
    }
    // The page kept its data in a folder of the temporary folder named after
    // this process (Bridge/src/WebView.cpp), which goes once the page's
    // processes are all gone.
    let prefix = "WSUWebView-" + String(GetCurrentProcessId(), radix: 16) + "-"
    let folders = {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix(prefix) }
    }
    await h.waitUntil(60) { folders().isEmpty }
    h.check(folders().isEmpty, "the page's data is gone from the temporary folder: \(folders())")
}
