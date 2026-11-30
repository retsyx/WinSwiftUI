// The module's I/O thread.
//
// One thread, started the first time a listener or connection starts, waits
// on every socket the module has with `WSAPoll`, and does the non-blocking
// accepts, connects, reads and writes. It never runs an app's code: what it
// learns goes to the queue the app gave `start(queue:)`.
//
// Only this thread touches a socket once it is registered, and only this
// thread closes one. Closing a socket that another thread is waiting on
// would let Windows hand the same handle value to a new socket while the
// waiter still holds the old number.
//
// Other threads change what a channel wants (a send queued, a cancel asked
// for) under the channel's lock and then wake the thread, by sending a byte
// to a UDP socket on the loopback address that is connected to itself, so
// it accepts datagrams from no other socket. `WSAPoll` waits on sockets
// only, so a socket is the way to interrupt it.
//
// Why `WSAPoll` and not event objects: `WSAWaitForMultipleEvents` waits on
// at most 64 events, so one thread could not serve more than 63 sockets, and
// `WSAEventSelect` reports writability only on an edge, which makes the
// bookkeeping fragile. `WSAPoll` is level-triggered and has no such limit.
// Two things about it on Windows shape this file and the channels:
//
// - A failed connect sets `POLLERR` and `POLLHUP` together with `POLLWRNORM`,
//   so writable does not mean connected; the pending error decides. (Before
//   Windows 10 version 2004 it did not report a failed connect at all.)
// - Once the peer has closed its side, every wait on the socket returns at
//   once with `POLLHUP`, whatever events were asked for. A channel whose peer
//   has hung up is therefore not waited on again: everything the peer sent
//   is already in the system's buffer, so reads finish without waiting, and
//   writes still pending are retried on a short timer.
// Owner: work package 2.4.

import Foundation
import WinSDK

/// What a channel wants from the next wait.
internal struct SocketInterest {
    /// The socket to wait on, if any.
    var socket: SOCKET?
    /// `POLLRDNORM`, `POLLWRNORM`, or both. Zero still reports errors and
    /// hang-ups.
    var events: Int16 = 0
    /// Milliseconds after which `tick()` should run, if the channel needs a timer.
    var tick: Int32?
    /// The channel has closed its socket and leaves the loop.
    var done = false

    static let finished = SocketInterest(done: true)
    static let idle = SocketInterest()
}

/// A listener or connection, as the I/O thread sees it.
internal protocol SocketChannel: AnyObject {
    /// Runs before each wait: acts on requests made since the last one,
    /// including closing the socket, and says what to wait for.
    func prepare() -> SocketInterest
    /// Runs when the wait reports events on the channel's socket.
    func handle(_ events: Int16)
    /// Runs after a wait when the channel asked for a timer.
    func tick()
}

internal final class SocketLoop: @unchecked Sendable {
    static let shared = SocketLoop()

    static let readable = Int16(POLLRDNORM)
    static let writable = Int16(POLLWRNORM)
    static let failed = Int16(POLLERR) | Int16(POLLNVAL)
    static let hungUp = Int16(POLLHUP)

    private let lock = NSLock()
    /// Channels registered since the thread last looked. Guarded by `lock`.
    private var arrivals: [SocketChannel] = []
    /// Whether a wake-up byte is on its way. Guarded by `lock`.
    private var wakePending = false
    /// Registered channels. Touched only by the I/O thread.
    private var channels: [SocketChannel] = []
    private let wakeSocket: SOCKET

    private init() {
        _ = Winsock.started
        wakeSocket = SocketLoop.makeWakeSocket()
        let thread = Thread { [unowned self] in self.run() }
        thread.name = "WSUNetwork I/O"
        thread.start()
    }

    /// Adds a channel. The thread calls its `prepare()` before its next wait.
    func register(_ channel: SocketChannel) {
        lock.withLock { arrivals.append(channel) }
        wake()
    }

    /// Makes the thread run every channel's `prepare()` again. Call after
    /// changing what a channel wants.
    func wake() {
        let send = lock.withLock { () -> Bool in
            if wakePending { return false }
            wakePending = true
            return true
        }
        guard send else { return }
        var byte: UInt8 = 0
        // A full buffer means bytes are already waiting, which wakes it too.
        _ = WinSDK.send(wakeSocket, &byte, 1, 0)
    }

    private func run() {
        var descriptors: [WSAPOLLFD] = []
        var polled: [SocketChannel] = []
        var ticking: [SocketChannel] = []
        var buffer = [UInt8](repeating: 0, count: 64)
        while true {
            // Drain first, then clear the flag, then look at the channels: a
            // change made after the look finds the flag clear and sends a
            // byte, which the wait below sees.
            while recv(wakeSocket, &buffer, Int32(buffer.count), 0) > 0 {}
            let arrived = lock.withLock { () -> [SocketChannel] in
                wakePending = false
                defer { arrivals.removeAll() }
                return arrivals
            }
            channels.append(contentsOf: arrived)

            descriptors.removeAll(keepingCapacity: true)
            polled.removeAll(keepingCapacity: true)
            ticking.removeAll(keepingCapacity: true)
            descriptors.append(WSAPOLLFD(fd: wakeSocket, events: SocketLoop.readable, revents: 0))
            var timeout: Int32 = -1
            var staying: [SocketChannel] = []
            staying.reserveCapacity(channels.count)
            for channel in channels {
                let interest = channel.prepare()
                if interest.done { continue }
                staying.append(channel)
                if let socket = interest.socket {
                    descriptors.append(WSAPOLLFD(fd: socket, events: interest.events, revents: 0))
                    polled.append(channel)
                }
                if let tick = interest.tick {
                    ticking.append(channel)
                    timeout = timeout < 0 ? tick : min(timeout, tick)
                }
            }
            channels = staying

            let count = descriptors.withUnsafeMutableBufferPointer {
                WSAPoll($0.baseAddress, ULONG($0.count), timeout)
            }
            if count == SOCKET_ERROR {
                // Only an invalid argument or a lack of memory gets here.
                // Neither is expected; wait a little rather than spin.
                Sleep(10)
                continue
            }
            for (index, channel) in polled.enumerated() {
                let events = descriptors[index + 1].revents
                if events != 0 { channel.handle(events) }
            }
            for channel in ticking { channel.tick() }
        }
    }

    /// A UDP socket on the loopback address, connected to itself.
    private static func makeWakeSocket() -> SOCKET {
        let socket: SOCKET
        switch Winsock.makeSocket(family: AF_INET, type: SOCK_DGRAM, protocol: IPPROTO_UDP.rawValue) {
        case .success(let made): socket = made
        case .failure(let error): fatalError("WSUNetwork cannot make its wake-up socket: \(error)")
        }
        _ = Winsock.setOption(socket, level: SOL_SOCKET, name: Winsock.exclusiveAddressUse, value: 1)
        let loopback = SocketAddress(ipv4: IPv4Address.loopback.rawValue, port: 0)
        guard loopback.withSockaddr({ bind(socket, $0, $1) }) == 0,
              let bound = Winsock.localAddress(socket),
              bound.withSockaddr({ connect(socket, $0, $1) }) == 0 else {
            fatalError("WSUNetwork cannot set up its wake-up socket: \(Winsock.lastError)")
        }
        return socket
    }
}
