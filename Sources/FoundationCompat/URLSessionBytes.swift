import Foundation
import FoundationNetworking
import Synchronization

// `URLSession.bytes(for:delegate:)` and `bytes(from:delegate:)`, which
// Windows Foundation lacks: a response's bytes as they arrive, for one that
// stays open (server-sent events) or is too long to wait for.
//
// Windows Foundation tells only a session's delegate of data as it comes, not
// a task's, so the request is made by a session of its own with the
// configuration of the caller's, whose delegate keeps what has arrived until
// it is read. The transfer cannot be held back here, so a reader slower than
// the server makes it keep more. A task that is never started holds the
// request's place in the caller's session: `invalidateAndCancel()` there
// cancels it, and the request with it, and `finishTasksAndInvalidate()` waits
// for it. `getAllTasks` does not list the request.
//
// Its own session keeps the configuration (headers, timeouts, cookies,
// credentials, protocol classes) and is invalid once the request has ended.
// The delegate given with the request, or else the caller's session's, is
// asked about challenges, redirections and a new body stream, and told of the
// body sent and of the end, for the caller's session. It is not told of the
// response or its data, which the caller has, nor of metrics.

extension URLSession {
    /// Loads a URL, and returns once the response's headers have come, with
    /// the bytes that follow.
    public func bytes(from url: URL, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (AsyncBytes, URLResponse) {
        try await bytes(for: URLRequest(url: url), delegate: delegate)
    }

    /// Makes a request, and returns once the response's headers have come,
    /// with the bytes that follow. Cancelling the Swift task that waits for
    /// the response or for a byte cancels the request.
    public func bytes(for request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (AsyncBytes, URLResponse) {
        let transfer = AsyncBytes.Transfer(request, in: self,
                                           delegate: delegate ?? self.delegate as? any URLSessionTaskDelegate)
        let response = try await transfer.response()
        return (AsyncBytes(transfer: transfer), response)
    }

    /// The bytes of a response, as they arrive.
    public struct AsyncBytes: AsyncSequence, Sendable {
        public typealias Element = UInt8
        public typealias Failure = any Error

        fileprivate let transfer: Transfer

        /// The task that loads the bytes.
        public var task: URLSessionDataTask { transfer.task }

        public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(transfer: transfer) }

        public struct AsyncIterator: AsyncIteratorProtocol {
            public typealias Element = UInt8
            public typealias Failure = any Error

            private let transfer: Transfer
            private var arrived: [UInt8] = []
            private var index = 0
            private var hasEnded = false

            fileprivate init(transfer: Transfer) { self.transfer = transfer }

            public mutating func next() async throws -> UInt8? { try await next(isolation: nil) }

            public mutating func next(isolation actor: isolated (any Actor)?) async throws(any Error) -> UInt8? {
                if index == arrived.count {
                    guard !hasEnded else { return nil }
                    // An error ends the bytes as their end does.
                    hasEnded = true
                    guard let more = try await transfer.next() else { return nil }
                    hasEnded = false
                    arrived = [UInt8](more)
                    index = 0
                }
                defer { index += 1 }
                return arrived[index]
            }
        }

        /// The request, for as long as its bytes can be read: once every
        /// sequence and iterator that could read them is gone, it is
        /// cancelled if it has not ended.
        fileprivate final class Transfer: Sendable {
            let task: URLSessionDataTask
            private let arrivals: Arrivals

            init(_ request: URLRequest, in session: URLSession, delegate: (any URLSessionTaskDelegate)?) {
                arrivals = Arrivals(session, delegate)
                let own = URLSession(configuration: session.configuration, delegate: arrivals, delegateQueue: nil)
                task = own.dataTask(with: request)
                // It goes when its one task has ended.
                own.finishTasksAndInvalidate()
                arrivals.follow(task, inPlaceOf: session.dataTask(with: request) { [weak arrivals] _, _, _ in
                    arrivals?.cancel()
                })
            }

            deinit { arrivals.cancel() }

            /// Starts the request and waits for its response.
            func response() async throws -> URLResponse {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation {
                        arrivals.awaitResponse($0)
                        task.resume()
                    }
                } onCancel: {
                    arrivals.cancel()
                }
            }

            /// Waits for bytes that have not been read; nil at the end.
            func next() async throws -> Data? {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { arrivals.awaitBytes($0) }
                } onCancel: {
                    arrivals.cancel()
                }
            }
        }
    }
}

/// The delegate of the session behind an `AsyncBytes`: it keeps the bytes that
/// arrive for the reader, and passes the task's questions on to the caller's
/// delegate, or to that of the caller's session.
private final class Arrivals: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var response: Result<URLResponse, any Error>?
        var awaitsResponse: CheckedContinuation<URLResponse, any Error>?
        var bytes = Data()
        var readers: [CheckedContinuation<Data?, any Error>] = []
        /// How the bytes ended, once they have: with nil at the end.
        var end: Result<Data?, any Error>?
        /// Until the end, the request's task and the one that holds its place.
        var task: URLSessionDataTask?
        var place: URLSessionDataTask?
    }

    private let state = Mutex(State())
    /// The caller's session, which its delegate is told of.
    private let caller: URLSession
    private let delegate: (any URLSessionTaskDelegate)?

    init(_ caller: URLSession, _ delegate: (any URLSessionTaskDelegate)?) {
        self.caller = caller
        self.delegate = delegate
    }

    func follow(_ task: URLSessionDataTask, inPlaceOf place: URLSessionDataTask) {
        state.withLock {
            $0.task = task
            $0.place = place
        }
    }

    func awaitResponse(_ continuation: CheckedContinuation<URLResponse, any Error>) {
        let response = state.withLock { state -> Result<URLResponse, any Error>? in
            if state.response == nil { state.awaitsResponse = continuation }
            return state.response
        }
        if let response { continuation.resume(with: response) }
    }

    /// The response has come, or never will. Only the first call counts.
    private func respond(_ response: Result<URLResponse, any Error>) {
        let waiting = state.withLock { state -> CheckedContinuation<URLResponse, any Error>? in
            guard state.response == nil else { return nil }
            state.response = response
            defer { state.awaitsResponse = nil }
            return state.awaitsResponse
        }
        waiting?.resume(with: response)
    }

    func awaitBytes(_ continuation: CheckedContinuation<Data?, any Error>) {
        let ready = state.withLock { state -> Result<Data?, any Error>? in
            if !state.bytes.isEmpty {
                defer { state.bytes = Data() }
                return .success(state.bytes)
            }
            if state.end == nil { state.readers.append(continuation) }
            return state.end
        }
        if let ready { continuation.resume(with: ready) }
    }

    /// Cancels the request, unless it has ended.
    func cancel() { end(URLError(.cancelled), cancels: true) }

    /// Ends the bytes, unless they have ended. The unread bytes of a
    /// cancelled request are dropped; those of one that failed are still read.
    private func end(_ error: (any Error)?, cancels: Bool) {
        let end: Result<Data?, any Error> = error.map { .failure($0) } ?? .success(nil)
        let before = state.withLock { state -> State? in
            guard state.end == nil else { return nil }
            defer {
                state.end = end
                state.readers = []
                state.task = nil
                state.place = nil
                if cancels { state.bytes = Data() }
            }
            return state
        }
        guard let before else { return }
        before.place?.cancel()
        if cancels { before.task?.cancel() }
        respond(.failure(error ?? URLError(.badServerResponse)))
        for reader in before.readers { reader.resume(with: end) }
    }

    // MARK: What the task reports

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        respond(.success(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let reader = state.withLock { state -> CheckedContinuation<Data?, any Error>? in
            guard state.end == nil else { return nil }
            guard state.readers.isEmpty else { return state.readers.removeFirst() }
            state.bytes.append(data)
            return nil
        }
        reader?.resume(returning: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error == nil, let response = task.response { respond(.success(response)) }
        end(error, cancels: false)
        delegate?.urlSession(caller, task: task, didCompleteWithError: error)
    }

    // MARK: What the caller's delegate decides

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let delegate else { return completionHandler(request) }
        delegate.urlSession(caller, task: task, willPerformHTTPRedirection: response, newRequest: request,
                            completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let delegate else { return completionHandler(.performDefaultHandling, nil) }
        delegate.urlSession(caller, task: task, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let delegate = caller.delegate else { return completionHandler(.performDefaultHandling, nil) }
        delegate.urlSession(caller, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        guard let delegate else { return completionHandler(nil) }
        delegate.urlSession(caller, task: task, needNewBodyStream: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        delegate?.urlSession(caller, task: task, didSendBodyData: bytesSent, totalBytesSent: totalBytesSent,
                             totalBytesExpectedToSend: totalBytesExpectedToSend)
    }
}
