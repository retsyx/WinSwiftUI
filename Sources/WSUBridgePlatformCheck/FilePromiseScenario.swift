import CWSUBridge
import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

// Version 9 of the seam, checked through the protocol on both platforms: a
// drag's file promises are written only when another application takes the
// drop, once each, and what was written reaches it. The drag is begun by a
// press of the driver's. On the bridge it is one of `wsu_testing_drag`'s, not
// the system's drag loop, which follows the real pointer, and it is dropped by
// `wsu_testing_drop_outside` on the shell's own drop target of a folder of
// this program's, which File Explorer's windows and the desktop use; on the
// headless platform by `HeadlessDragSession.dropOutside`.

/// The bridge's test-only drag exports, from their definitions in
/// Bridge/src/DragDrop.cpp.
@MainActor
private enum BridgeDragDriver {
    typealias TestingDrag = @convention(c) (OpaquePointer?, Int32, WSUPoint, UnsafePointer<WSUDataItem>?, Int32, UInt32) -> Int32
    typealias DropOutside = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?, UInt32) -> Int32

    static func function<F>(_ name: String, as type: F.Type) -> F {
        guard let library = try? BridgeLoader.shared(), let address = library.testingFunction(named: name) else {
            fatalError("the loaded WSUBridge.dll has no \(name) export")
        }
        return unsafeBitCast(address, to: type)
    }

    /// The next drag an element begins is one these functions move.
    static func makeNextDragVirtual() {
        _ = function("wsu_testing_drag", as: TestingDrag.self)(nil, 4, WSUPoint(x: 0, y: 0), nil, 0, 0)
    }

    static func dropOutside(on folder: URL, lingering milliseconds: UInt32) -> Int32 {
        folder.withUnsafeFileSystemRepresentation { path in
            function("wsu_testing_drop_outside", as: DropOutside.self)(path, nil, milliseconds)
        }
    }
}

@MainActor
func filePromiseScenario(_ h: Harness, _ runner: Runner) async {
    let manager = FileManager.default
    let destination = manager.temporaryDirectory.appendingPathComponent(
        "WSUBridgePlatformCheck-promises-\(GetCurrentProcessId())", isDirectory: true)
    try? manager.removeItem(at: destination)
    try? manager.createDirectory(at: destination, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: destination) }

    let window = makeStage(h)
    window.show(activating: false)
    await h.turns(1)

    var writes: [URL] = []
    let queue = DispatchQueue(label: "file promise writer")
    func promise(_ name: String, folder: Bool) -> FilePromise {
        FilePromise(name: name) { url, completion in
            writes.append(url)
            queue.async {
                do {
                    if folder {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                        try Data("inside \(name)".utf8).write(to: url.appendingPathComponent("Inside.txt"))
                    } else {
                        try Data("contents of \(name)".utf8).write(to: url)
                    }
                    completion(nil)
                } catch {
                    completion(error)
                }
            }
        }
    }

    var started = false
    var completions: [DragOperations] = []
    let source = h.platform.makeContainer()
    source.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    var handlers = InputHandlers()
    handlers.pointerDown = { _ in
        let text = DataItem(type: "public.utf8-plain-text", data: Data("hello".utf8))
        started = source.beginDrag(items: [text], promises: [promise("Report.txt", folder: false), promise("Library", folder: true)],
                                   preview: nil, allowed: [.copy, .move]) { completions.append($0) }
        return true
    }
    source.input = handlers
    window.root.insertChild(source, at: nil)

    if !h.isHeadless { BridgeDragDriver.makeNextDragVirtual() }
    h.driver.press(window, at: CGPoint(x: 10, y: 10), button: .primary)
    h.check(started, "a drag with file promises starts")
    h.check(writes.isEmpty, "nothing is written while it is over the app")
    if let headless = h.platform as? HeadlessPlatform {
        headless.activeDrag?.dropOutside(into: destination)
    } else {
        // The press ends; the drag is the test's to drop.
        h.driver.release(window, at: CGPoint(x: 10, y: 10), button: .primary)
        h.check(BridgeDragDriver.dropOutside(on: destination, lingering: 200) == 0, "dropped on the shell's drop target of a folder")
    }
    h.check(writes.map(\.lastPathComponent) == ["Report.txt", "Library"], "each promise is asked for once, as it is dropped")
    h.check(completions.isEmpty, "the drop waits for the writers")
    await h.waitUntil(10) { !completions.isEmpty }
    h.check(completions == [.copy], "the drag ends with the target's copy (\(completions))")
    await h.waitUntil(5) { manager.fileExists(atPath: destination.appendingPathComponent("Library/Inside.txt").path) }
    h.check((try? String(contentsOf: destination.appendingPathComponent("Report.txt"), encoding: .utf8)) == "contents of Report.txt",
            "the file is where it was dropped")
    h.check((try? String(contentsOf: destination.appendingPathComponent("Library/Inside.txt"), encoding: .utf8)) == "inside Library",
            "so is the folder, with what is in it")
    h.check(writes.count == 2, "and nothing is written again")
    if let written = writes.first {
        let own = written.deletingLastPathComponent().deletingLastPathComponent()
        h.check(own.lastPathComponent.hasPrefix("WSUPromisedFiles-\(GetCurrentProcessId())-"),
                "in a folder of the drag's own (\(own.lastPathComponent))")
        await h.waitUntil(5) { !manager.fileExists(atPath: own.path) }
        h.check(!manager.fileExists(atPath: own.path), "which is removed once the target has the files")
    }
    source.removeFromParent()
    window.close()
}
