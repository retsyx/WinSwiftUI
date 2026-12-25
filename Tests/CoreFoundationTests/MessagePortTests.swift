import WinSDK
import WSUCoreFoundation
import XCTest

/// Every test has a port name of its own.
final class MessagePortTests: XCTestCase {
    private let portName = "WSUTests.\(UUID().uuidString)" as CFString

    /// What a port's callback is given to note its messages in.
    private final class Notes {
        var messages: [(id: Int32, data: Data?)] = []
        var threads: Set<Bool> = []
        var onMessage: () -> Void = {}
    }

    /// A local port that notes its messages and answers with their data reversed.
    private func makePort(_ notes: Notes, on loop: CFRunLoop? = CFRunLoopGetMain()) throws -> CFMessagePort {
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(notes).toOpaque()
        let port = try XCTUnwrap(CFMessagePortCreateLocal(nil, portName, { _, id, data, info in
            let notes = Unmanaged<Notes>.fromOpaque(info!).takeUnretainedValue()
            notes.messages.append((id, data as Data?))
            notes.threads.insert(Thread.isMainThread)
            notes.onMessage()
            return data.map { Unmanaged.passRetained(Data(($0 as Data).reversed()) as CFData) }
        }, &context, nil))
        if let loop { CFRunLoopAddSource(loop, CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes) }
        return port
    }

    private func send(
        _ data: Data?, id: Int32 = 0, timeout: Double = 20, mode: CFRunLoopMode? = .defaultMode
    ) throws -> (result: Int32, reply: Data?) {
        let remote = try XCTUnwrap(CFMessagePortCreateRemote(nil, portName))
        var reply: Unmanaged<CFData>?
        let result = CFMessagePortSendRequest(remote, id, data as CFData?, timeout, timeout, mode?.rawValue, &reply)
        return (result, reply?.takeRetainedValue() as Data?)
    }

    /// Runs the main run loop until something is so.
    private func wait(_ seconds: Double = 20, until isSo: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !isSo(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        return isSo()
    }

    // MARK: One program

    func testAMessageAndItsReplyOnOneThread() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        XCTAssertFalse(CFMessagePortIsRemote(port))
        XCTAssertEqual(CFMessagePortGetName(port), portName)

        let (result, reply) = try send(Data("abc".utf8), id: 7)
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertEqual(reply, Data("cba".utf8))
        XCTAssertEqual(notes.messages.map(\.id), [7])
        XCTAssertEqual(notes.messages.first?.data, Data("abc".utf8))
        XCTAssertEqual(notes.threads, [true])
    }

    func testNoDataAndMuchData() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }

        var (result, reply) = try send(nil, id: -1)
        XCTAssertEqual(result, kCFMessagePortSuccess, "No reply data is an answer too.")
        XCTAssertNil(reply)
        XCTAssertEqual(notes.messages.map(\.id), [-1])
        XCTAssertNil(notes.messages.last?.data)

        (result, reply) = try send(Data())
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertEqual(reply, Data())

        let much = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        (result, reply) = try send(much)
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertEqual(reply, Data(much.reversed()))
    }

    func testABusyReceiverHasTheMessageAndAnswersItLater() throws {
        let notes = Notes()
        let port = try makePort(notes, on: nil)
        defer { CFMessagePortInvalidate(port) }

        XCTAssertEqual(try send(Data([1]), timeout: 0.1).result, kCFMessagePortReceiveTimeout)
        XCTAssertEqual(try send(Data([2]), mode: nil).result, kCFMessagePortSuccess, "Nothing to wait for.")
        XCTAssertTrue(notes.messages.isEmpty)

        // The messages are there once there is a run loop to take them.
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
        XCTAssertTrue(wait { notes.messages.count == 2 })
        XCTAssertEqual(notes.messages.map(\.data), [Data([1]), Data([2])])
    }

    func testTheNameIsFreeOnceThePortIsInvalid() throws {
        XCTAssertNil(CFMessagePortCreateRemote(nil, portName))
        let notes = Notes()
        var ended = 0
        for round in 1...3 {
            let port = try makePort(notes)
            let remote = try XCTUnwrap(CFMessagePortCreateRemote(nil, portName))
            XCTAssertTrue(CFMessagePortIsRemote(remote))
            XCTAssertTrue(CFMessagePortIsValid(remote))
            CFMessagePortSetInvalidationCallBack(port) { _, _ in ended += 1 }
            CFMessagePortInvalidate(port)
            CFMessagePortInvalidate(port)
            XCTAssertEqual(ended, round)
            XCTAssertFalse(CFMessagePortIsValid(port))
            XCTAssertNil(CFMessagePortCreateRunLoopSource(nil, port, 0))
            XCTAssertNil(CFMessagePortCreateRemote(nil, portName))
            XCTAssertEqual(CFMessagePortSendRequest(remote, 0, nil, 1, 1, nil, nil), kCFMessagePortIsInvalid)
            XCTAssertFalse(CFMessagePortIsValid(remote))
        }
    }

    func testAPortThatGoesAwayBeforeItAnswers() throws {
        var result = kCFMessagePortIsInvalid
        // On a busy machine the port can be gone before the message is there.
        for delay in [0.2, 0.5, 1, 2, 4, 8] where result == kCFMessagePortIsInvalid {
            let port = try makePort(Notes(), on: nil)
            let remote = try XCTUnwrap(CFMessagePortCreateRemote(nil, portName))
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { CFMessagePortInvalidate(port) }
            result = CFMessagePortSendRequest(remote, 0, nil, 20, 20, CFRunLoopMode.defaultMode.rawValue, nil)
        }
        XCTAssertEqual(result, kCFMessagePortBecameInvalidError)
    }

    func testAReceiverThatEndsItsPortWhileItAnswersHasTheMessage() throws {
        let notes = Notes()
        let port = try makePort(notes)
        notes.onMessage = { CFMessagePortInvalidate(port) }
        let (result, reply) = try send(Data([1]))
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertNil(reply)
        XCTAssertEqual(notes.messages.count, 1)
        XCTAssertNil(CFMessagePortCreateRemote(nil, portName))
    }

    func testOneLocalPortOfAName() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        var shouldFree: DarwinBoolean = false
        let again = CFMessagePortCreateLocal(nil, portName, { _, _, _, _ in nil }, nil, &shouldFree)
        XCTAssertTrue(again === port, "A program that has the name gets its port.")
        XCTAssertTrue(shouldFree.boolValue)
    }

    func testNamesAreToldApart() throws {
        let long = String(repeating: "x", count: 300)
        XCTAssertNil(CFMessagePortCreateLocal(nil, long as CFString, { _, _, _, _ in nil }, nil, nil))
        XCTAssertNil(CFMessagePortCreateRemote(nil, long as CFString))
        // Windows takes the names of pipes for the same whatever their capitals.
        let names = ["a", "A", "^a", "\\a", "/ä 😀"].map { "\(portName)\($0)" }
        var ports: [CFMessagePort] = []
        defer { ports.forEach { CFMessagePortInvalidate($0) } }
        for name in names {
            XCTAssertNil(CFMessagePortCreateRemote(nil, name as CFString), name)
            ports.append(try XCTUnwrap(CFMessagePortCreateLocal(nil, name as CFString, { _, _, _, _ in nil }, nil, nil), name))
        }
        XCTAssertEqual(Set(ports.map(ObjectIdentifier.init)).count, names.count)
    }

    func testAPortNobodyHoldsIsGone() throws {
        var port: CFMessagePort? = CFMessagePortCreateLocal(nil, portName, { _, _, _, _ in nil }, nil, nil)
        XCTAssertNotNil(port)
        XCTAssertNotNil(CFMessagePortCreateRemote(nil, portName))
        port = nil
        XCTAssertNil(CFMessagePortCreateRemote(nil, portName))
    }

    func testTheContextIsRetainedAndReleased() throws {
        final class Count { var value = 0 }
        let count = Count()
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(count).toOpaque()
        context.retain = { Unmanaged<Count>.fromOpaque($0!).takeUnretainedValue().value += 1; return $0 }
        context.release = { Unmanaged<Count>.fromOpaque($0!).takeUnretainedValue().value -= 1 }
        let port = try XCTUnwrap(CFMessagePortCreateLocal(nil, portName, { _, _, _, _ in nil }, &context, nil))
        XCTAssertEqual(count.value, 1)
        CFMessagePortInvalidate(port)
        XCTAssertEqual(count.value, 0)
    }

    // MARK: Run loops

    /// In an app the platform's loop runs on the main thread, not Foundation's.
    /// It runs the main dispatch queue, which is therefore enough.
    func testTheMainQueueAloneDeliversAMessage() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        XCTAssertEqual(try send(Data([1]), mode: nil).result, kCFMessagePortSuccess)
        let delivered = expectation(description: "delivered")
        notes.onMessage = { delivered.fulfill() }
        wait(for: [delivered], timeout: 20)
    }

    /// A block on the main queue that runs the loop keeps the queue from running.
    func testAMessageArrivesInARunLoopThatABlockOfTheMainQueueRuns() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        let done = expectation(description: "done")
        DispatchQueue.main.async {
            XCTAssertEqual(try? self.send(Data([1, 2])).reply, Data([2, 1]))
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        XCTAssertEqual(notes.messages.count, 1)
    }

    func testAnotherThreadsRunLoop() throws {
        let notes = Notes()
        let stop = DispatchSemaphore(value: 0), ready = DispatchSemaphore(value: 0), over = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var port: CFMessagePort?
        Thread.detachNewThread {
            port = try? self.makePort(notes, on: CFRunLoopGetCurrent())
            ready.signal()
            while stop.wait(timeout: .now()) == .timedOut {
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            over.signal()
        }
        ready.wait()
        let (result, reply) = try send(Data([1, 2, 3]))
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertEqual(reply, Data([3, 2, 1]))
        XCTAssertEqual(notes.threads, [false])
        stop.signal()
        over.wait()
        CFMessagePortInvalidate(try XCTUnwrap(port))
    }

    func testASourceIsAddedAndRemoved() throws {
        let notes = Notes()
        let port = try makePort(notes, on: nil)
        defer { CFMessagePortInvalidate(port) }
        let source = try XCTUnwrap(CFMessagePortCreateRunLoopSource(nil, port, 3)), loop = CFRunLoopGetMain()
        XCTAssertTrue(CFMessagePortCreateRunLoopSource(nil, port, 0) === source)
        XCTAssertEqual(CFRunLoopSourceGetOrder(source), 3)
        CFRunLoopAddSource(loop, source, .commonModes)
        XCTAssertTrue(CFRunLoopContainsSource(loop, source, .commonModes))
        CFRunLoopRemoveSource(loop, source, .commonModes)
        XCTAssertFalse(CFRunLoopContainsSource(loop, source, .commonModes))
        XCTAssertEqual(try send(Data([1]), timeout: 0.2).result, kCFMessagePortReceiveTimeout)
        XCTAssertTrue(notes.messages.isEmpty)
        CFRunLoopAddSource(loop, source, .defaultMode)
        XCTAssertTrue(wait { notes.messages.count == 1 })
        CFRunLoopSourceInvalidate(source)
        XCTAssertFalse(CFRunLoopSourceIsValid(source))
        XCTAssertFalse(CFRunLoopContainsSource(loop, source, .defaultMode))
    }

    func testMessagesOfManySenders() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        let group = DispatchGroup(), lock = NSLock()
        nonisolated(unsafe) var replies: [Data?] = []
        for number in 0..<24 {
            group.enter()
            Thread.detachNewThread {
                let reply = try? self.send(Data([UInt8(number), 0]), id: Int32(number)).reply
                lock.withLock { replies.append(reply) }
                group.leave()
            }
        }
        XCTAssertTrue(wait(60) { group.wait(timeout: .now()) == .success })
        XCTAssertEqual(Set(replies), Set((0..<24).map { Data([0, UInt8($0)]) }))
        XCTAssertEqual(notes.messages.count, 24)
    }

    // MARK: Two programs

    private static let role = "WSU_MESSAGE_PORT_TEST_ROLE"

    /// Not a test: what the other program of the tests below does. It is this
    /// test program, started for this function alone.
    func testBeingTheOtherProgram() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let role = environment[Self.role] else { return }
        let parts = role.split(separator: " ", maxSplits: 1).map(String.init)
        let theirs = parts[1] as CFString
        switch parts[0] {
        case "serve":
            var port: CFMessagePort?
            port = CFMessagePortCreateLocal(nil, theirs, { _, id, data, _ in
                if id == 99 { TerminateProcess(GetCurrentProcess(), 9) }
                return Unmanaged.passRetained(Data(((data as Data?) ?? Data()).reversed()) as CFData)
            }, nil, nil)
            guard let port else { exit(3) }
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 120))
            exit(4)
        case "send":
            guard let port = CFMessagePortCreateRemote(nil, theirs) else { exit(3) }
            let result = CFMessagePortSendRequest(port, 5, Data("from outside".utf8) as CFData, 20, 20, CFRunLoopMode.defaultMode.rawValue, nil)
            exit(result == kCFMessagePortSuccess ? 0 : 4)
        case "claim":
            exit(CFMessagePortCreateLocal(nil, theirs, { _, _, _, _ in nil }, nil, nil) == nil ? 0 : 5)
        default:
            exit(2)
        }
    }

    private func startOther(_ role: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["CoreFoundationTests.MessagePortTests/testBeingTheOtherProgram"]
        process.environment = ProcessInfo.processInfo.environment.merging([Self.role: "\(role) \(portName)"]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    func testAnotherProgramsPortUntilItIsKilled() throws {
        let other = try startOther("serve")
        defer { if other.isRunning { other.terminate() } }
        XCTAssertTrue(wait(60) { CFMessagePortCreateRemote(nil, self.portName) != nil }, "The other program did not start.")

        XCTAssertNil(CFMessagePortCreateLocal(nil, portName, { _, _, _, _ in nil }, nil, nil), "The name is taken.")
        let (result, reply) = try send(Data("abc".utf8))
        XCTAssertEqual(result, kCFMessagePortSuccess)
        XCTAssertEqual(reply, Data("cba".utf8))

        // It ends in the middle of a message, with nothing put in order.
        XCTAssertEqual(try send(nil, id: 99).result, kCFMessagePortBecameInvalidError)
        other.waitUntilExit()
        XCTAssertEqual(other.terminationStatus, 9)
        XCTAssertNil(CFMessagePortCreateRemote(nil, portName))
        let port = try XCTUnwrap(CFMessagePortCreateLocal(nil, portName, { _, _, _, _ in nil }, nil, nil), "The name is free.")
        CFMessagePortInvalidate(port)
    }

    func testAnotherProgramSendsAndCannotTakeTheName() throws {
        let notes = Notes()
        let port = try makePort(notes)
        defer { CFMessagePortInvalidate(port) }
        let claimer = try startOther("claim")
        claimer.waitUntilExit()
        XCTAssertEqual(claimer.terminationStatus, 0)
        let sender = try startOther("send")
        XCTAssertTrue(wait(60) { !sender.isRunning })
        XCTAssertEqual(sender.terminationStatus, 0)
        XCTAssertEqual(notes.messages.map(\.id), [5])
        XCTAssertEqual(notes.messages.first?.data, Data("from outside".utf8))
    }
}
