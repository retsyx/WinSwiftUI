import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

// The automation channel (Docs/automation.md), driven in-process: the
// program opened it at launch from WSU_AUTOMATION (main.swift names a pipe
// of its own), and this scenario is its client, on a thread of its own, so
// that the main actor stays free to run the commands. The window is the
// scenario's own, shown in a corner without being activated; every input
// reaches it through the bridge's own handling.

/// Sends `requests` in order on one connection, from a thread of its own,
/// and returns the replies. The pipe takes one client at a time, and the
/// next only once the last has gone: connecting is tried for a while.
@MainActor
func automationRequests(_ name: String, _ requests: [String], alongside: Bool = false) async -> [String] {
    await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
        let thread = Thread {
            var replies: [String] = []
            var client: AutomationPipeClient?
            for _ in 0..<100 where client == nil {
                client = try? AutomationPipeClient(name: name)
                if client == nil { Thread.sleep(forTimeInterval: 0.02) }
            }
            guard let client else {
                continuation.resume(returning: ["no connection"])
                return
            }
            if alongside {
                // A second client while this one is served.
                do {
                    _ = try AutomationPipeClient(name: name)
                    replies.append("second client let in")
                } catch {
                    replies.append("second client refused: \(error)")
                }
                replies.append("server \(client.serverProcessID)")
            }
            for request in requests {
                do {
                    replies.append(try client.request(request))
                } catch {
                    replies.append("client error: \(error)")
                    break
                }
            }
            continuation.resume(returning: replies)
        }
        thread.start()
    }
}

/// A reply's fields.
func replyFields(_ line: String) -> [String: Any] {
    guard let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
}

func numbers(_ value: Any?) -> [Double] {
    (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? Double) } ?? []
}

@MainActor
func automationScenario(_ h: Harness, _ runner: Runner) async {
    guard !h.isHeadless else {
        h.skip("the automation channel is the bridge platform's")
        return
    }
    guard let channel = AutomationChannel.current, let pipe = channel.pipe else {
        h.check(false, "the channel opened at launch from WSU_AUTOMATION")
        return
    }
    h.check(true, "the channel opened at launch, on \(pipe.path)")
    h.check(ProcessInfo.processInfo.environment[AutomationChannel.environmentVariable] == nil,
            "the variable left the process's environment, so that no child inherits it")
    let name = pipe.name

    // The stage: a pad that logs its pointer, scroll and pinch input, a
    // focusable element that logs keys, a field and a slider.
    let window = h.platform.makeWindow(style: [.titled])
    window.title = "WSU automation check"
    window.contentSize = CGSize(width: 260, height: 180)
    window.frame = h.cornerFrame(width: 260, height: window.frame.height)
    let log = EventLog()
    var pointers: [PointerEvent] = []
    var scrolls: [ScrollEvent] = []
    var pinches: [MagnifyEvent] = []
    var keys: [KeyEvent] = []

    let pad = h.platform.makeContainer()
    pad.frame = CGRect(x: 0, y: 0, width: 120, height: 100)
    pad.background = PlatformColor(red: 0.9, green: 0.9, blue: 0.9)
    pad.accessibility = PlatformAccessibility(role: .group, label: "Pad", identifier: "pad")
    pad.input.pointerDown = { log.add("down"); pointers.append($0); return true }
    pad.input.pointerMoved = { log.add("move"); pointers.append($0); return true }
    pad.input.pointerUp = { log.add("up"); pointers.append($0); return true }
    pad.input.scrolled = { scrolls.append($0); return true }
    pad.input.magnified = { pinches.append($0); return true }
    pad.isFocusable = true
    pad.input.keyDown = { keys.append($0); return true }
    window.root.insertChild(pad, at: nil)

    let field = h.platform.makeField(.textField)
    field.frame = CGRect(x: 130, y: 10, width: 120, height: 32)
    var typed: [String] = []
    field.handlers.textChanged = { typed.append($0) }
    window.root.insertChild(field, at: nil)

    let slider = h.platform.makeControl(.slider)
    slider.frame = CGRect(x: 130, y: 60, width: 120, height: 32)
    slider.setRange(minimum: 0, maximum: 100, step: 0)
    slider.value = 0
    var slid: [Double] = []
    var editing: [Bool] = []
    slider.handlers.valueChanged = { slid.append($0) }
    slider.handlers.editingChanged = { editing.append($0) }
    window.root.insertChild(slider, at: nil)

    let button = h.platform.makeControl(.button)
    button.title = "Go"
    button.frame = CGRect(x: 130, y: 110, width: 80, height: 32)
    var activations = 0
    button.handlers.activated = { activations += 1 }
    window.root.insertChild(button, at: nil)

    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    await h.sleep(0.3)

    // Windows, and the element at a point.
    var replies = await automationRequests(name, [#"{"id":1,"cmd":"windows"}"#], alongside: true)
    h.check(replies.first?.hasPrefix("second client refused") == true, "one client at a time: \(replies.first ?? "")")
    h.check(replies.dropFirst().first == "server \(GetCurrentProcessId())", "the pipe's server is this process")
    let listed = (replyFields(replies.last ?? "")["windows"] as? [[String: Any]]) ?? []
    let entry = listed.first { ($0["title"] as? String) == "WSU automation check" }
    h.check(entry != nil, "`windows` lists the window by its title (\(listed.count) listed)")
    let id = (entry?["window"] as? NSNumber)?.intValue ?? -1
    let size = window.contentSize
    h.check(numbers(entry?["content"]) == [Double(size.width), Double(size.height)],
            "with its content size (\(numbers(entry?["content"])))")
    h.check(((entry?["scale"] as? NSNumber)?.doubleValue ?? 0) > 0 && entry?["visible"] as? Bool == true
            && entry?["active"] as? Bool == false, "its scale, visible and not active")
    let origin = numbers(entry?["contentOrigin"])
    let frame = window.frame
    let insets = window.contentInsets
    h.check(origin.count == 2 && abs(origin[0] - (Double(frame.minX) + insets.leading) * window.scale) < 0.5,
            "its content's origin on screen, in pixels (\(origin))")

    replies = await automationRequests(name, [
        #"{"cmd":"at","window":\#(id),"x":30,"y":30}"#,
        #"{"cmd":"at","window":\#(id),"x":200,"y":76}"#,
        #"{"cmd":"at","window":\#(id),"x":125,"y":150}"#,
    ])
    let atPad = replyFields(replies[0])["element"] as? [String: Any]
    h.check(atPad?["kind"] as? String == "container" && atPad?["label"] as? String == "Pad"
            && atPad?["identifier"] as? String == "pad" && numbers(atPad?["frame"]) == [0, 0, 120, 100],
            "`at` names the element there, its label and its frame (\(replies[0]))")
    let atSlider = replyFields(replies[1])["element"] as? [String: Any]
    h.check(atSlider?["control"] as? String == "slider", "a stock control, by its kind (\(replies[1]))")
    h.check(replyFields(replies[2])["element"] is NSNull, "nothing that takes presses: null (\(replies[2]))")
    h.check(log.entries.isEmpty, "asking calls no handler")

    // Pointer: a click with Shift, then a double click.
    replies = await automationRequests(name, [
        #"{"cmd":"click","window":\#(id),"x":30,"y":40,"modifiers":["shift"]}"#,
        #"{"cmd":"click","window":\#(id),"x":50,"y":50,"count":2}"#,
    ])
    h.check(replies.allSatisfy { replyFields($0)["ok"] as? Bool == true }, "clicks are done (\(replies))")
    h.check(log.entries == ["down", "up", "down", "up", "down", "up"], "down and up reach the pad (\(log.entries))")
    if pointers.count == 6 {
        h.check(pointers[0].button == .primary && pointers[0].modifiers == .shift && pointers[0].clickCount == 1
                && pointers[0].windowLocation == CGPoint(x: 30, y: 40) && pointers[0].location == CGPoint(x: 30, y: 40),
                "a press: primary, Shift held, one click, at the point (\(pointers[0]))")
        h.check(pointers[1].modifiers == .shift, "its release has Shift too")
        h.check(pointers[2].modifiers == [] && pointers[4].clickCount == 2, "then a double click, with nothing held "
                + "(\(pointers[2].modifiers.rawValue), count \(pointers[4].clickCount))")
    }
    log.entries.removeAll()
    pointers.removeAll()

    // A drag with the secondary button.
    replies = await automationRequests(name, [
        #"{"cmd":"drag","window":\#(id),"from":[10,10],"to":[100,80],"steps":5,"button":"secondary","interval":5}"#,
    ])
    h.check(replyFields(replies[0])["ok"] as? Bool == true, "a drag is done (\(replies[0]))")
    h.check(log.entries == ["down", "move", "move", "move", "move", "move", "up"], "press, 5 moves, release (\(log.entries))")
    if pointers.count == 7 {
        h.check(pointers[0].button == .secondary && pointers[3].buttons == .secondary
                && pointers[5].windowLocation == CGPoint(x: 100, y: 80) && pointers[6].button == .secondary,
                "with the secondary button held throughout, to the end point")
    }

    // Scroll, a pinch.
    replies = await automationRequests(name, [
        #"{"cmd":"scroll","window":\#(id),"x":50,"y":50,"dy":-48,"modifiers":["control"]}"#,
        #"{"cmd":"scroll","window":\#(id),"x":50,"y":50,"dx":3,"dy":7,"precise":true}"#,
        #"{"cmd":"magnify","window":\#(id),"x":40,"y":40,"scale":1.21,"steps":2}"#,
    ])
    h.check(scrolls.count == 2 && scrolls[0].delta == CGSize(width: 0, height: -48) && !scrolls[0].isPrecise
            && scrolls[0].modifiers == .control, "a wheel's notch, with Control (\(scrolls.first.map { "\($0)" } ?? "none"))")
    h.check(scrolls.count == 2 && scrolls[1].delta == CGSize(width: 3, height: 7) && scrolls[1].isPrecise,
            "a touchpad's precise scroll")
    h.check(pinches.map(\.phase) == [.began, .changed, .changed, .ended], "a pinch: began, two changes, ended "
            + "(\(pinches.map(\.phase)))")
    let grown = pinches.filter { $0.phase == .changed }.reduce(1.0) { $0 * (1 + $1.magnification) }
    h.check(abs(grown - 1.21) < 0.001 && pinches.first?.windowLocation == CGPoint(x: 40, y: 40),
            "to the scale asked for, at the point (\(grown))")

    // A key with nothing focused reaches the root.
    var rootKeys: [UInt32] = []
    window.root.input.keyDown = { rootKeys.append($0.virtualKey); return true }
    replies = await automationRequests(name, [#"{"cmd":"key","window":\#(id),"key":"k"}"#])
    h.check(rootKeys == [0x4B], "a key with nothing focused reaches the window's root (\(rootKeys); \(replies[0]))")
    window.root.input = InputHandlers()

    // So far the channel only played input: the window, shown without being
    // activated, is still not active, and the foreground is another
    // process's. Both are only read here.
    var owner: DWORD = 0
    GetWindowThreadProcessId(GetForegroundWindow(), &owner)
    h.check(!window.isActive && owner != GetCurrentProcessId(),
            "presses, drags, wheels, pinches and keys neither activate the window nor take the foreground")

    // Keys, to the focused element. Focusing an element in a window that is
    // not active (`wsu_element_focus`, as an app's makeFirstResponder does)
    // gives WinUI the focus, which activates the window: that is the
    // bridge's, not the channel's.
    h.check(pad.focus(), "the pad takes focus")
    await h.turns(3)
    replies = await automationRequests(name, [
        #"{"cmd":"key","window":\#(id),"key":"a"}"#,
        #"{"cmd":"key","window":\#(id),"key":"b","modifiers":["shift"]}"#,
        #"{"cmd":"key","window":\#(id),"key":"s","modifiers":["control"]}"#,
        #"{"cmd":"key","window":\#(id),"key":"escape"}"#,
        #"{"cmd":"key","window":\#(id),"key":"?"}"#,
    ])
    h.check(replies.allSatisfy { replyFields($0)["ok"] as? Bool == true }, "keys are done (\(replies))")
    h.check(keys.map(\.virtualKey) == [0x41, 0x42, 0x53, 0x1B, 0xBF] || keys.count == 5,
            "five key presses reach the focused element (\(keys.map(\.virtualKey)))")
    if keys.count == 5 {
        h.check(keys[0].characters == "a" && keys[0].modifiers == [], "a: \"\(keys[0].characters)\"")
        h.check(keys[1].characters == "B" && keys[1].modifiers == .shift, "Shift-b: \"\(keys[1].characters)\"")
        h.check(keys[2].modifiers == .control && keys[2].charactersIgnoringModifiers == "s",
                "Control-s: control held, \"s\" ignoring it")
        h.check(keys[3].virtualKey == 0x1B, "Escape")
        h.check(keys[4].characters == "?", "a character found on the layout, with the Shift it needs: "
                + "\"\(keys[4].characters)\" \(keys[4].modifiers.rawValue)")
    }
    let focusedReply = replyFields(replies.first ?? "")["focused"] as? [String: Any]
    h.check(focusedReply?["label"] as? String == "Pad", "the reply names the focused element")

    // Typing into a field.
    h.check(field.focus(), "the field takes focus")
    await h.turns(3)
    replies = await automationRequests(name, [#"{"cmd":"type","window":\#(id),"text":"Hi é"}"#])
    await h.waitUntil(2) { field.text == "Hi é" }
    h.check(field.text == "Hi é", "typed into the field: \"\(field.text)\" (\(replies[0]))")
    h.check(typed.last == "Hi é", "as the user's edit (\(typed))")

    // A stock slider, dragged along its track, past its end and back.
    replies = await automationRequests(name, [
        #"{"cmd":"drag","window":\#(id),"from":[140,76],"to":[255,76],"steps":4,"interval":5}"#,
        #"{"cmd":"drag","window":\#(id),"from":[245,76],"to":[190,76],"steps":2,"interval":5}"#,
    ])
    h.check(replies.allSatisfy { replyFields($0)["ok"] as? Bool == true }, "slider drags are done (\(replies))")
    h.check(slid.contains(100), "the slider follows the pointer to its end (\(slid))")
    h.check(abs(slider.value - 50) < 8, "and back to its middle (\(slider.value))")
    h.check(editing == [true, false, true, false], "each drag is one edit (\(editing))")

    // A stock button: a click released on it presses it; one released off it does not.
    replies = await automationRequests(name, [
        #"{"cmd":"click","window":\#(id),"x":170,"y":126}"#,
        #"{"cmd":"drag","window":\#(id),"from":[170,126],"to":[170,170],"steps":2,"interval":5}"#,
    ])
    await h.turns(2)
    h.check(activations == 1, "a stock button is pressed by a click on it, not by a press dragged off it "
            + "(\(activations); \(replies))")

    // Another app's drops, on a target that takes text and decides by reading
    // it, as an AppKit destination may: the data is there when the drag comes
    // in, and the session is one object from `entered` to the drop.
    let target = h.platform.makeContainer()
    target.frame = CGRect(x: 0, y: 110, width: 120, height: 70)
    window.root.insertChild(target, at: nil)
    var sessions: [ObjectIdentifier] = []
    var readOnEntry: [String?] = []
    var dropped: [String] = []
    func text(_ session: any PlatformDragSession) -> String? {
        session.data(forType: "public.utf8-plain-text").map { String(decoding: $0, as: UTF8.self) }
    }
    var drops = DropHandlers()
    drops.entered = { session, _, _ in
        sessions.append(ObjectIdentifier(session))
        readOnEntry.append(text(session))
        return text(session) == nil ? [] : .copy
    }
    drops.updated = { session, _, _ in
        sessions.append(ObjectIdentifier(session))
        return text(session) == nil ? [] : .copy
    }
    drops.dropped = { session, _, _ in
        sessions.append(ObjectIdentifier(session))
        dropped.append(text(session) ?? "nothing")
        return true
    }
    target.dropHandlers = drops
    replies = await automationRequests(name, [
        #"{"cmd":"drop","window":\#(id),"x":60,"y":140,"from":[250,170],"text":"dropped words"}"#,
        #"{"cmd":"idle","timeout":5000}"#,
    ])
    h.check((replyFields(replies[0])["operation"] as? [String]) == ["copy"],
            "another app's drag of text over the target: copy (\(replies[0]))")
    h.check(readOnEntry == ["dropped words"], "its data is read before the target hears `entered` (\(readOnEntry))")
    h.check(dropped == ["dropped words"], "it is dropped on the target, which reads it then (\(dropped))")
    h.check(sessions.count >= 3 && Set(sessions).count == 1,
            "one session object from `entered` to the drop (\(sessions.count) calls, \(Set(sessions).count) objects)")
    readOnEntry.removeAll()
    replies = await automationRequests(name, [
        #"{"cmd":"drop","window":\#(id),"x":60,"y":140,"files":["C:/none/x.txt"]}"#,
        #"{"cmd":"idle","timeout":5000}"#,
    ])
    h.check((replyFields(replies[0])["operation"] as? [String]) == [] && readOnEntry == [nil],
            "a drag of files, which the target refuses (\(replies[0]))")
    h.check(dropped == ["dropped words"], "drops nothing there, as the system's drag does not (\(dropped))")
    target.removeFromParent()

    // Idle, waiting, and what is refused.
    replies = await automationRequests(name, [
        #"{"cmd":"idle","timeout":5000}"#,
        #"{"cmd":"wait","ms":50}"#,
        #"{"id":"x","cmd":"fly"}"#,
        #"{"cmd":"click","window":999,"x":1,"y":1}"#,
        "not json",
    ])
    let idle = replyFields(replies[0])
    h.check(idle["idle"] as? Bool == true, "the loop goes idle (\(replies[0]))")
    h.check(((replyFields(replies[1])["waited"] as? NSNumber)?.doubleValue ?? 0) == 50, "a wait")
    h.check(replyFields(replies[2])["ok"] as? Bool == false && replyFields(replies[2])["id"] as? String == "x",
            "an unknown command is refused, with its id (\(replies[2]))")
    h.check((replyFields(replies[3])["error"] as? String)?.contains("no open window 999") == true,
            "a window that is not open is refused (\(replies[3]))")
    h.check(replyFields(replies[4])["ok"] as? Bool == false, "a line that is not JSON is refused")

    window.close()
    await h.turns(2)
}
