import Foundation
import FoundationNetworking
import Synchronization

// `URLSession.bytes(for:delegate:)` and `bytes(from:delegate:)`, which
// Windows Foundation lacks: a response's bytes as they arrive, for one that
// stays open (server-sent events) or is too long to wait for.
//
// The request is a data task of the session's with a delegate of its own,
// which keeps what has arrived until it is read. The transfer cannot be
// held back here, so a reader slower than the server makes it keep more.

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
        let transfer = AsyncBytes.Transfer(dataTask(with: request),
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

            init(_ task: URLSessionDataTask, delegate: (any URLSessionTaskDelegate)?) {
                self.task = task
                arrivals = Arrivals(delegate)
                task.delegate = arrivals
            }

            deinit { cancel() }

            private func cancel() {
                if arrivals.end(URLError(.cancelled)) { task.cancel() }
            }

            /// Starts the request and waits for its response.
            func response() async throws -> URLResponse {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation {
                        arrivals.awaitResponse($0)
                        task.resume()
                    }
                } onCancel: {
                    cancel()
                }
            }

            /// Waits for bytes that have not been read; nil at the end.
            func next() async throws -> Data? {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { arrivals.awaitBytes($0) }
                } onCancel: {
                    cancel()
                }
            }
        }
    }
}

/// The delegate of the data task behind an `AsyncBytes`: it keeps the bytes
/// that arrive for the reader, and passes the task's questions on to the
/// caller's delegate, or to the session's.
private final class Arrivals: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var response: Result<URLResponse, any Error>?
        var awaitsResponse: CheckedContinuation<URLResponse, any Error>?
        var bytes = Data()
        var readers: [CheckedContinuation<Data?, any Error>] = []
        /// How the bytes ended, once they have: with nil at the end.
        var end: Result<Data?, any Error>?
    }

    private let state = Mutex(State())
    private let delegate: (any URLSessionTaskDelegate)?

    init(_ delegate: (any URLSessionTaskDelegate)?) { self.delegate = delegate }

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

    /// Ends the bytes; false when they had ended. The unread bytes of a
    /// cancelled request are dropped; those of one that failed are still read.
    @discardableResult
    func end(_ error: (any Error)?) -> Bool {
        let end: Result<Data?, any Error> = error.map { .failure($0) } ?? .success(nil)
        let readers = state.withLock { state -> [CheckedContinuation<Data?, any Error>]? in
            guard state.end == nil else { return nil }
            state.end = end
            if (error as? URLError)?.code == .cancelled { state.bytes = Data() }
            defer { state.readers = [] }
            return state.readers
        }
        guard let readers else { return false }
        respond(.failure(error ?? URLError(.badServerResponse)))
        for reader in readers { reader.resume(with: end) }
        return true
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
        end(error)
        delegate?.urlSession(session, task: task, didCompleteWithError: error)
    }

    // MARK: What the caller's delegate decides

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let delegate else { return completionHandler(request) }
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                            completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let delegate else { return completionHandler(.performDefaultHandling, nil) }
        delegate.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        guard let delegate else { return completionHandler(nil) }
        delegate.urlSession(session, task: task, needNewBodyStream: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        delegate?.urlSession(session, task: task, didSendBodyData: bytesSent, totalBytesSent: totalBytesSent,
                             totalBytesExpectedToSend: totalBytesExpectedToSend)
    }
}
