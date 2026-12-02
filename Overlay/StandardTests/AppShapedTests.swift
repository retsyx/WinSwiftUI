// This file is written the way a Mac app's source is: Apple's module names,
// unqualified POSIX names, and the idioms LAD uses. The target is compiled
// with the module aliases an app adapter passes and with the standard
// overlay's files inside it (see Package.swift). The two imports below are
// what the lowering tool puts at the top of every app file.
import ObjectiveC
import FoundationCompat

import Combine
import CoreFoundation
import CryptoKit
import Darwin
import Foundation
import Network
import Synchronization
import UniformTypeIdentifiers
import XCTest
import zlib

// Mac code reaches flock(2) this way where the structure of that name hides it.
@_silgen_name("flock")
private func lockFile(_ descriptor: Int32, _ operation: Int32) -> Int32

/// Stands in for an AppKit window: an object with an observable property and
/// notifications posted about it.
private class StandInWindow: NSObject {
    static let didBecomeKeyNotification = Notification.Name("StandInWindowDidBecomeKey")
    static let didResignKeyNotification = Notification.Name("StandInWindowDidResignKey")

    var isVisible = false {
        willSet { willChangeValue(for: \.isVisible) }
        didSet { didChangeValue(for: \.isVisible) }
    }
}

/// Stands in for a view that follows its window with selector-based
/// observers, as LAD's viewport does. The registrations are what the lowering
/// tool generates for `@objc` methods.
private final class StandInView: NSObject {
    private static let regions = NSHashTable<StandInView>.weakObjects()
    private var windowVisibilityObservation: NSKeyValueObservation?
    private var commitObserver: CFRunLoopObserver?
    private static let beforeCommitOrder = 1_999_999
    private(set) var log: [String] = []

    static let lowered: Void = {
        _objcRegisterMethod(StandInView.self, "windowBecameKey") { o, _ in o.windowBecameKey() }
        _objcRegisterMethod(StandInView.self, "windowResignedKey:") { o, a in o.windowResignedKey(a[0]) }
    }()

    override init() {
        _ = StandInView.lowered
        super.init()
        Self.regions.add(self)
    }

    static var liveRegions: [StandInView] { regions.allObjects }

    func windowBecameKey() { log.append("key") }
    func windowResignedKey(_ notification: Notification) { log.append("resigned \(notification.name.rawValue)") }
    private func finishPendingLayoutCheck() { log.append("commit") }

    func attach(to window: StandInWindow) {
        NotificationCenter.default.addObserver(self, selector: Selector("windowResignedKey:"),
                                               name: StandInWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: Selector("windowBecameKey"),
                                               name: StandInWindow.didBecomeKeyNotification, object: window)
        windowVisibilityObservation = window.observe(\.isVisible) { [weak self] window, _ in
            if window.isVisible { self?.log.append("visible") }
        }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true,
                                                          Self.beforeCommitOrder) { [weak self] _, _ in
            self?.finishPendingLayoutCheck()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        commitObserver = observer
    }

    func detach(from window: StandInWindow) {
        NotificationCenter.default.removeObserver(self, name: StandInWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.removeObserver(self, name: StandInWindow.didBecomeKeyNotification, object: window)
        windowVisibilityObservation = nil
        if let commitObserver { CFRunLoopObserverInvalidate(commitObserver) }
        commitObserver = nil
        Self.regions.remove(self)
    }
}

/// `ObservableObject` and `@Published` with no import of Combine in sight on
/// macOS: Foundation re-exports it.
private final class Server: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var endpoint: String?

    func start() {
        isRunning = true
        endpoint = "http://127.0.0.1:47512"
    }
}

extension SHA256 {
    fileprivate static func hexDigest<D: DataProtocol>(_ data: D) -> String {
        hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private enum Drag {
    static let type = UTType(exportedAs: "studio.example.queued-request")

    static func provider(_ data: Data?) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }
}

/// Non-blocking plumbing for a child process, shaped like LAD's: pipes on the
/// child's three streams, a self-pipe to interrupt a wait, `poll` to wait.
private final class ChildPipes: @unchecked Sendable {
    let process: Process
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var buffer = [UInt8](repeating: 0, count: 16_384)
    private(set) var received = Data()
    private var outputClosed = false
    /// Read and write ends of a self-pipe that interrupts a wait.
    private let wakeFDs: (read: Int32, write: Int32)
    private let exitSignal = DispatchSemaphore(value: 0)

    init(_ process: Process) {
        self.process = process
        var descriptors: [Int32] = [-1, -1]
        if Darwin.pipe(&descriptors) == 0 {
            for descriptor in descriptors {
                _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
                _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            }
        }
        wakeFDs = (descriptors[0], descriptors[1])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { [weak self] _ in
            self?.exitSignal.signal()
            self?.wake()
        }
    }

    deinit {
        if wakeFDs.read >= 0 { Darwin.close(wakeFDs.read) }
        if wakeFDs.write >= 0 { Darwin.close(wakeFDs.write) }
    }

    func wake() {
        var byte: UInt8 = 1
        _ = Darwin.write(wakeFDs.write, &byte, 1)
    }

    private static func pollTimeout(until deadline: Date) -> Int32 {
        Int32(clamping: Int(max(0, (deadline.timeIntervalSinceNow * 1_000).rounded(.up))))
    }

    private func drainWake() {
        var bytes = [UInt8](repeating: 0, count: 64)
        while Darwin.read(wakeFDs.read, &bytes, bytes.count) > 0 {}
    }

    private var inputFD: Int32 { input.fileHandleForWriting.fileDescriptor }
    private var outputFD: Int32 { output.fileHandleForReading.fileDescriptor }
    private var errorFD: Int32 { errors.fileHandleForReading.fileDescriptor }

    /// Call once the process has launched.
    func configure() {
        for descriptor in [outputFD, errorFD, inputFD] {
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }
        _ = fcntl(inputFD, F_SETNOSIGPIPE, 1)
    }

    /// Waits for output, a wake or the deadline, and collects the output.
    func step(until deadline: Date) {
        var descriptors = [
            pollfd(fd: outputClosed ? -1 : outputFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
            pollfd(fd: wakeFDs.read, events: Int16(POLLIN), revents: 0),
        ]
        _ = Darwin.poll(&descriptors, nfds_t(descriptors.count), Self.pollTimeout(until: deadline))
        if descriptors[1].revents != 0 { drainWake() }
        guard descriptors[0].revents != 0 else { return }
        while true {
            let count = Darwin.read(descriptors[0].fd, &buffer, buffer.count)
            if count == 0 { outputClosed = true }
            if count <= 0 { break }
            received.append(Data(buffer.prefix(count)))
        }
    }

    func writeAll(_ data: Data, until deadline: Date) -> Bool {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { bytes in
                Darwin.write(inputFD, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 { offset += written }
            else if written < 0 && errno != EAGAIN && errno != EINTR { return false }
            else {
                var descriptors = [pollfd(fd: inputFD, events: Int16(POLLOUT | POLLHUP | POLLERR), revents: 0),
                                   pollfd(fd: wakeFDs.read, events: Int16(POLLIN), revents: 0)]
                _ = Darwin.poll(&descriptors, 2, Self.pollTimeout(until: deadline))
                if descriptors[1].revents != 0 { drainWake() }
                if Date() >= deadline { return false }
            }
        }
        return true
    }

    /// Closes the input and waits for the process, killing it if it is still
    /// running ten seconds later. Returns whether it had to be killed.
    func shutdown() -> Bool {
        try? input.fileHandleForWriting.close()
        var killed = false
        if exitSignal.wait(timeout: .now() + 10) == .timedOut, process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            killed = true
        }
        process.waitUntilExit()
        try? output.fileHandleForReading.close()
        try? errors.fileHandleForReading.close()
        return killed
    }
}

final class AppShapedTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUOverlayTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Darwin pins

    func testUnqualifiedPOSIXNamesReachTheShim() throws {
        let url = folder.appendingPathComponent("file.bin")
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }

        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let bytes = [UInt8]("pinned".utf8)
        XCTAssertEqual(write(descriptor, bytes, bytes.count), bytes.count)
        XCTAssertEqual(fsync(descriptor), 0)
        close(descriptor)

        let reader = open(path, O_RDONLY)
        guard reader >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(reader) }
        var info = stat()
        guard fstat(reader, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return XCTFail(String(cString: strerror(errno)))
        }
        XCTAssertTrue(info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG))
        XCTAssertTrue(info.st_nlink == 1 && info.st_size >= 1 && info.st_size <= 1_000 && info.st_uid == getuid())
        XCTAssertEqual(Int(info.st_size), bytes.count)
        var buffer = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(read(reader, &buffer, buffer.count), bytes.count)
        XCTAssertEqual(Darwin.pread(reader, &buffer, 3, off_t(3)), 3)
        XCTAssertEqual(Array(buffer.prefix(3)), Array("ned".utf8))

        var missing = stat()
        XCTAssertNotEqual(lstat(path + ".absent", &missing), 0)
        XCTAssertTrue(errno == ENOENT)
        XCTAssertFalse(errno == EEXIST || errno == ENOTEMPTY || errno == EINTR || errno == EAGAIN || errno == ENXIO)
        XCTAssertEqual(open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600), -1)
        XCTAssertEqual(errno, EEXIST)

        // The pinned constants are the shim's, not the C runtime's.
        XCTAssertEqual(O_CREAT, Darwin.O_CREAT)
        XCTAssertEqual(S_IFDIR, Darwin.S_IFDIR)
        XCTAssertEqual(SIGTERM, Darwin.SIGTERM)
        XCTAssertNil(signal(SIGPIPE, SIG_IGN))
    }

    /// Declarations LAD makes that must compile; some have bodies that arrive later.
    func testDeclarationsCompileAsMacSourceWritesThem() {
        let poll = [pollfd(fd: -1, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
                    pollfd(fd: -1, events: Int16(POLLOUT | POLLHUP | POLLERR), revents: 0)]
        XCTAssertEqual(nfds_t(poll.count), 2)
        XCTAssertEqual(copyfile_flags_t(COPYFILE_CLONE), 1 << 24)
        XCTAssertEqual(UInt32(RENAME_EXCL) | UInt32(RENAME_SWAP), 6)
        XCTAssertEqual([CChar](repeating: 0, count: Int(PATH_MAX)).count, 1_024)
        XCTAssertLessThanOrEqual(64, Int(PIPE_BUF))
        _ = [O_NONBLOCK, O_DIRECTORY, O_EVTONLY, F_SETFL, F_GETFL, F_SETFD, FD_CLOEXEC, F_SETNOSIGPIPE,
             F_DUPFD_CLOEXEC, LOCK_SH, LOCK_EX, LOCK_NB, XATTR_NOFOLLOW, SIGKILL, ENOATTR]

        func neverCalled(_ file: FileHandle, _ process: Process, _ fd: Int32) {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            _ = fcntl(file.fileDescriptor, F_SETNOSIGPIPE, 1)
            _ = Darwin.fcntl(file.fileDescriptor, F_DUPFD_CLOEXEC, 3)
            _ = Darwin.openat(fd, "name", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            _ = Darwin.openat(fd, "name", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            _ = Darwin.mkdirat(fd, "name", mode_t(0o700))
            _ = Darwin.renameat(fd, "old", fd, "new")
            Darwin.unlinkat(fd, "name", 0)
            Darwin.kill(process.processIdentifier, SIGKILL)
            _ = lockFile(fd, LOCK_EX | LOCK_NB)
            _ = copyfile("from", "to", nil, copyfile_flags_t(COPYFILE_CLONE))
            _ = renamex_np("from", "to", UInt32(RENAME_EXCL))
            _ = mkfifo("path", 0o600)
            var info = [UInt8](repeating: 0, count: 32)
            _ = info.withUnsafeMutableBytes { getxattr("path", "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
            var descriptors = poll
            _ = Darwin.poll(&descriptors, nfds_t(descriptors.count), -1)
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: .main)
            watcher.setEventHandler {}
            watcher.setCancelHandler { Darwin.close(fd) }
            watcher.resume()
        }
        _ = neverCalled
    }

    // MARK: Descriptors and file handles

    /// A scratch folder's lease the way LAD keeps one: a private, locked
    /// file owned by a file handle, and a duplicate of it for a worker.
    func testLeaseFileHandleAndItsDuplicate() throws {
        let leaseContents = Data("LAD CAD scratch directory v1\n".utf8)
        let url = folder.appendingPathComponent(".lad-build-lease")
        let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let lease = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        XCTAssertEqual(lockFile(descriptor, LOCK_SH | LOCK_NB), 0)
        try lease.write(contentsOf: leaseContents)
        XCTAssertEqual(lease.fileDescriptor, descriptor)

        let duplicate = Darwin.fcntl(lease.fileDescriptor, F_DUPFD_CLOEXEC, 3)
        guard duplicate >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let workerInput = FileHandle(fileDescriptor: duplicate, closeOnDealloc: true)
        XCTAssertEqual(workerInput.fileDescriptor, duplicate)

        // The cleanup's view of the folder, while the lease is held and after.
        func isAbandoned() -> Bool {
            let directory = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { return false }
            defer { Darwin.close(directory) }
            var directoryInfo = stat()
            guard Darwin.fstat(directory, &directoryInfo) == 0, directoryInfo.st_uid == getuid() else { return false }
            let probe = Darwin.openat(directory, ".lad-build-lease", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard probe >= 0 else { return false }
            defer { Darwin.close(probe) }
            var info = stat()
            guard Darwin.fstat(probe, &info) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == getuid(), info.st_nlink == 1,
                  info.st_size == leaseContents.count,
                  lockFile(probe, LOCK_EX | LOCK_NB) == 0 else { return false }
            var contents = Data(count: leaseContents.count)
            let count = contents.withUnsafeMutableBytes { Darwin.pread(probe, $0.baseAddress, $0.count, 0) }
            guard count == leaseContents.count, contents == leaseContents else { return false }
            var current = stat()
            return Darwin.lstat(folder.path, &current) == 0
                && current.st_dev == directoryInfo.st_dev && current.st_ino == directoryInfo.st_ino
        }
        XCTAssertFalse(isAbandoned())
        try lease.close()
        XCTAssertFalse(isAbandoned(), "the worker's duplicate keeps the folder leased")
        try workerInput.close()
        XCTAssertTrue(isAbandoned())
    }

    /// A file read and written through directory descriptors and file
    /// handles, as LAD's workspace does.
    func testWorkspaceFileThroughDescriptorsAndFileHandles() throws {
        let parent = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(parent) }
        _ = Darwin.mkdirat(parent, "mesh", mode_t(0o700))
        let directory = Darwin.openat(parent, "mesh", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(directory, 0)
        defer { Darwin.close(directory) }

        // Write under a temporary name, then publish.
        let temporary = ".lad-\(UUID().uuidString)"
        let descriptor = Darwin.openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data("output".utf8))
        try handle.close()
        XCTAssertEqual(Darwin.renameat(directory, temporary, directory, "result.json"), 0)
        XCTAssertEqual(Darwin.unlinkat(directory, temporary, 0), -1)
        XCTAssertTrue(errno == ENOENT)

        // Read it back, refusing links and oversized files.
        let reading = Darwin.openat(directory, "result.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(reading, 0)
        let file = FileHandle(fileDescriptor: reading, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard Darwin.fstat(reading, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_nlink == 1, info.st_size >= 1, info.st_size <= 1_000 else {
            return XCTFail("the workspace file is not a bounded regular file")
        }
        var data = Data()
        while let chunk = try file.read(upToCount: 4), !chunk.isEmpty { data.append(chunk) }
        XCTAssertEqual(data, Data("output".utf8))
        var finalInfo = stat()
        XCTAssertTrue(Darwin.fstat(file.fileDescriptor, &finalInfo) == 0 && finalInfo.st_size == 6)

        // A file handle that does not own its descriptor.
        let borrowed = Darwin.openat(directory, "result.json", O_RDONLY)
        XCTAssertEqual(try FileHandle(fileDescriptor: borrowed).read(upToCount: 3), Data("out".utf8))
        XCTAssertEqual(close(borrowed), 0)
        XCTAssertEqual(Darwin.unlinkat(directory, "result.json", 0), 0)
        XCTAssertEqual(Darwin.unlinkat(parent, "mesh", AT_REMOVEDIR), 0)
    }

    /// A child process driven the way LAD drives its agents: non-blocking
    /// pipes, `poll`, a self-pipe to interrupt the wait, and closing the
    /// input to make the child finish.
    func testChildProcessThroughNonBlockingPipes() throws {
        // The Mac way: `PATH` split on colons, the program named without an extension.
        let search = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = search.split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent("python") }
        guard let python = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("Python 3 is not on PATH; this test needs it as a child process")
        }
        let process = Process()
        process.executableURL = python
        process.arguments = ["-I", "-u", "-c", "import sys\nfor line in sys.stdin:\n    sys.stdout.write(line.upper())\n    sys.stdout.flush()"]
        let pipes = ChildPipes(process)
        try process.run()
        pipes.configure()

        // An idle wait ends when another thread wakes it, long before its deadline.
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { pipes.wake() }
        pipes.step(until: Date().addingTimeInterval(30))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)

        XCTAssertTrue(pipes.writeAll(Data("hello\n".utf8), until: Date().addingTimeInterval(30)))
        let deadline = Date().addingTimeInterval(30)
        while pipes.received.count < 6, Date() < deadline { pipes.step(until: deadline) }
        XCTAssertEqual(String(decoding: pipes.received, as: UTF8.self).replacingOccurrences(of: "\r", with: ""), "HELLO\n")

        // Closing the input is the child's end-of-file: it exits by itself.
        XCTAssertFalse(pipes.shutdown(), "the child had to be killed: it never saw the end of its input")
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertEqual(process.terminationStatus, 0)
    }

    // MARK: FileManager and permissions

    /// A scratch folder made the way LAD makes its own, with `FileManager`
    /// in the user's temporary directory, passes LAD's check that it is
    /// private. It must do so whoever else the temporary directory itself is
    /// open to: on the machine this was written on, that is another account
    /// and every packaged application.
    func testFolderMadeByFoundationInThePrivateTemporaryDirectory() throws {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("LAD-build-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }

        // LAD's check before it trusts or reclaims a build folder.
        let directory = Darwin.open(scratch.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(directory, 0)
        defer { Darwin.close(directory) }
        var directoryInfo = stat()
        XCTAssertTrue(Darwin.fstat(directory, &directoryInfo) == 0 && directoryInfo.st_uid == getuid()
            && directoryInfo.st_mode & 0o777 == 0o700, "mode \(String(directoryInfo.st_mode & 0o777, radix: 8))")

        // Files staged for an agent: created private, then set private again to be sure.
        let context = scratch.appendingPathComponent("context", isDirectory: true)
        try manager.createDirectory(at: context, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: context.path)
        let model = context.appendingPathComponent("current-model.json")
        guard manager.createFile(atPath: model.path, contents: Data("{}".utf8), attributes: [.posixPermissions: 0o600]) else {
            return XCTFail("could not stage a file")
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: model.path)
        var info = stat()
        XCTAssertTrue(lstat(model.path, &info) == 0 && info.st_uid == getuid() && info.st_mode & 0o777 == 0o600)
        XCTAssertEqual(try Data(contentsOf: model), Data("{}".utf8))

        // A file written by other means, then made private.
        let image = scratch.appendingPathComponent("Image.png")
        try Data([1, 2, 3]).write(to: image, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        XCTAssertTrue(lstat(image.path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        // Nested folders made in one call are private at every level.
        let entry = scratch.appendingPathComponent("cache/entry", isDirectory: true)
        try manager.createDirectory(at: entry, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for made in [scratch.appendingPathComponent("cache"), entry] {
            XCTAssertTrue(lstat(made.path, &info) == 0 && info.st_mode & 0o777 == 0o700, made.lastPathComponent)
        }

        // The forms that carry no mode still work, and inside a private folder their results are private too.
        try manager.createDirectory(at: scratch.appendingPathComponent("plain/deeper"), withIntermediateDirectories: true)
        XCTAssertTrue(manager.createFile(atPath: scratch.appendingPathComponent("stderr.log").path, contents: nil))
        try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: scratch.appendingPathComponent("stderr.log").path)
        XCTAssertTrue(lstat(scratch.appendingPathComponent("stderr.log").path, &info) == 0 && info.st_mode & 0o077 == 0)

        // What LAD reads back from attributes, and what an app that asked would be told.
        let attributes = try manager.attributesOfItem(atPath: scratch.path)
        XCTAssertTrue(attributes[.type] as? FileAttributeType == .typeDirectory)
        XCTAssertNotNil(attributes[.systemNumber] as? NSNumber)
        XCTAssertEqual((attributes[.systemFileNumber] as? NSNumber)?.uint64Value, directoryInfo.st_ino)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((attributes[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        let log = try manager.attributesOfItem(atPath: scratch.appendingPathComponent("stderr.log").path)
        XCTAssertTrue(log[.type] as? FileAttributeType == .typeRegular)
        XCTAssertEqual((log[.size] as? NSNumber)?.uint64Value, 0)
        XCTAssertNotNil(log[.modificationDate] as? Date)
    }

    // MARK: Foundation pins and FoundationCompat

    func testSelectorObserversKeyValueObservationAndRunLoopObserver() {
        let window = StandInWindow()
        let view = StandInView()
        XCTAssertTrue(StandInView.liveRegions.contains { $0 === view })
        view.attach(to: window)

        NotificationCenter.default.post(name: StandInWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: StandInWindow.didBecomeKeyNotification, object: StandInWindow())
        NotificationCenter.default.post(name: StandInWindow.didResignKeyNotification, object: window)
        window.isVisible = true
        CFRunLoopGetMain()._notifyObservers(.beforeWaiting)
        XCTAssertEqual(view.log, ["key", "resigned StandInWindowDidResignKey", "visible", "commit"])

        // The app's own `removeObserver(_:name:object:)` is the pinned one,
        // which also removes the selector-based registrations.
        view.detach(from: window)
        NotificationCenter.default.post(name: StandInWindow.didBecomeKeyNotification, object: window)
        window.isVisible = false
        window.isVisible = true
        CFRunLoopGetMain()._notifyObservers(.beforeWaiting)
        XCTAssertEqual(view.log.count, 4)
        XCTAssertFalse(StandInView.liveRegions.contains { $0 === view })
    }

    func testRemoveObserverPinTakesBlockTokensAndWholeObservers() {
        let center = NotificationCenter.default
        let name = Notification.Name("WSUOverlayTests.pin")
        let blockCount = Mutex(0)
        var observers: [NSObjectProtocol] = []
        observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in blockCount.withLock { $0 += 1 } })
        observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in blockCount.withLock { $0 += 1 } })

        let view = StandInView()
        center.addObserver(view, selector: Selector("windowBecameKey"), name: name, object: nil)
        center.post(name: name, object: nil)
        XCTAssertEqual(blockCount.withLock { $0 }, 2)
        XCTAssertEqual(view.log, ["key"])

        observers.forEach(center.removeObserver)
        center.removeObserver(view)
        center.post(name: name, object: nil)
        XCTAssertEqual(blockCount.withLock { $0 }, 2)
        XCTAssertEqual(view.log, ["key"])
    }

    func testCombineThroughFoundation() {
        let server = Server()
        var announcements = 0
        var subscription: AnyCancellable? = server.objectWillChange.sink { announcements += 1 }
        server.start()
        XCTAssertEqual(announcements, 2)
        XCTAssertTrue(server.isRunning)

        let changed = Notification.Name("WSUOverlayTests.changed")
        var received = 0
        subscription = NotificationCenter.default.publisher(for: changed).sink { _ in received += 1 }
        NotificationCenter.default.post(name: changed, object: nil)
        XCTAssertEqual(received, 1)
        subscription = nil
        _ = subscription
    }

    func testJSONBooleanCheckAndBridging() throws {
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(#"{"flag": true, "count": 1}"#.utf8)) as? [String: Any])
        guard let flag = value["flag"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
            return XCTFail("a JSON Boolean must have the Boolean type identifier")
        }
        guard let count = value["count"] as? NSNumber, CFGetTypeID(count) != CFBooleanGetTypeID(),
              count.doubleValue == Double(count.intValue) else {
            return XCTFail("a JSON number must not have the Boolean type identifier")
        }
        let options = ["shouldCache" as CFString: false] as CFDictionary
        XCTAssertEqual((options as? [CFString: Any])?.count, 1)
        XCTAssertEqual((Data([1, 2]) as CFData).length, 2)
    }

    func testUniformTypesAndItemProvider() {
        let extensions: Set<String> = ["step", "stp", "dxf"]
        let allowed: [UTType] = [.image] + extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        XCTAssertEqual(allowed.count, 4)
        XCTAssertEqual([UTType(filenameExtension: "lad") ?? .package].count, 1)
        XCTAssertEqual(UTType.png.identifier as CFString, "public.png")
        XCTAssertTrue(UTType(filenameExtension: "PNG")?.conforms(to: .image) == true)
        XCTAssertTrue(UTType("public.utf8-plain-text")?.conforms(to: .text) == true)
        XCTAssertNil(UTType("NSStringPboardType"))
        if let type = UTType("public.jpeg"), type.conforms(to: .image), let suffix = type.preferredFilenameExtension {
            XCTAssertEqual(suffix, "jpeg")
        } else {
            XCTFail("public.jpeg is an image with a filename extension")
        }

        let payload = Data("payload".utf8)
        let loaded = expectation(description: "data loaded")
        Drag.provider(payload).loadDataRepresentation(forTypeIdentifier: Drag.type.identifier) { data, _ in
            guard let data else { return }
            XCTAssertEqual(data, payload)
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)
    }

    func testNetworkCryptoAndZlibAsLADCallsThem() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 0)!)
        parameters.allowLocalEndpointReuse = false
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak listener] connection in
            guard listener != nil else { connection.cancel(); return }
            connection.send(content: Data(), completion: .contentProcessed { _ in connection.cancel() })
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, complete, error in
                let failure: NWError? = error
                _ = (data, complete, failure)
            }
        }
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: _ = listener?.port?.rawValue
            case .failed(let error), .waiting(let error): _ = error as any Error
            case .cancelled: break
            default: break
            }
        }
        listener.cancel()

        XCTAssertEqual(SHA256.hexDigest(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var hasher = SHA256()
        hasher.update(data: Data("abc".utf8))
        XCTAssertEqual(Array(hasher.finalize()), Array(SHA256.hash(data: Data("abc".utf8))))

        let data = Data(repeating: 7, count: 4_096)
        var capacity = compressBound(uLong(data.count))
        var result = Data(count: Int(capacity))
        let status = result.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compress2(destination.bindMemory(to: Bytef.self).baseAddress!, &capacity,
                          source.bindMemory(to: Bytef.self).baseAddress!, uLong(data.count), Z_DEFAULT_COMPRESSION)
            }
        }
        guard status == Z_OK else { return XCTFail("compress2 failed") }
        result.count = Int(capacity)
        var count = uLongf(data.count), sourceCount = uLong(result.count), output = Data(count: data.count)
        let expanded = output.withUnsafeMutableBytes { destination in
            result.withUnsafeBytes { source in
                uncompress2(destination.bindMemory(to: Bytef.self).baseAddress!, &count,
                            source.bindMemory(to: Bytef.self).baseAddress!, &sourceCount)
            }
        }
        XCTAssertTrue(expanded == Z_OK && count == data.count && sourceCount == result.count)
        XCTAssertEqual(output, data)
    }

    func testFileCoordinationAsLADCallsIt() throws {
        let url = folder.appendingPathComponent("design.lad")
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: Result<URL, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writable in
            outcome = Result {
                try Data("design".utf8).write(to: writable)
                return writable
            }
        }
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            XCTAssertEqual(try? Data(contentsOf: readable), Data("design".utf8))
        }
        let moved = folder.appendingPathComponent("moved.lad")
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: moved, options: .forReplacing,
                               error: &coordinationError) { old, target in
            coordinator.item(at: old, willMoveTo: target)
            try? FileManager.default.moveItem(at: old, to: target)
            coordinator.item(at: old, didMoveTo: target)
        }
        if let outcome { XCTAssertEqual(try outcome.get(), url) }
        else { throw coordinationError ?? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }
}
