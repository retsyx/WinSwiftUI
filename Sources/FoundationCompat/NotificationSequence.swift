import Foundation

// `NotificationCenter.notifications(named:object:)`, which Windows Foundation lacks.

extension NotificationCenter {
    /// The notifications named `name`, from `object` or from anyone, as they
    /// are posted.
    ///
    /// An iterator receives what is posted from the moment it is made, and
    /// keeps what has not been asked for yet. It ends when the task waiting
    /// in `next()` is cancelled.
    public func notifications(named name: Notification.Name, object: AnyObject? = nil) -> Notifications {
        Notifications(center: self, name: name, object: object)
    }

    /// An asynchronous sequence of notifications.
    public final class Notifications: AsyncSequence, @unchecked Sendable {
        public typealias Element = Notification
        public typealias Failure = Never

        private let center: NotificationCenter
        private let name: Notification.Name
        /// Held, so that its address is not another sender's while the sequence lasts.
        private let object: AnyObject?

        fileprivate init(center: NotificationCenter, name: Notification.Name, object: AnyObject?) {
            self.center = center
            self.name = name
            self.object = object
        }

        public func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(Registration(center: center, name: name, object: object))
        }

        /// Iterates over the notifications posted since it was made.
        public struct AsyncIterator: AsyncIteratorProtocol {
            public typealias Element = Notification
            public typealias Failure = Never

            /// Its copies share it; the last one to go removes the observer.
            private let registration: Registration
            private var iterator: AsyncStream<Carrier>.Iterator

            fileprivate init(_ registration: Registration) {
                self.registration = registration
                iterator = registration.stream.makeAsyncIterator()
            }

            public mutating func next() async -> Notification? { await iterator.next()?.notification }

            public mutating func next(isolation actor: isolated (any Actor)?) async -> Notification? {
                await iterator.next(isolation: actor)?.notification
            }
        }

        /// A notification on its way from the poster's thread to the task that waits.
        fileprivate struct Carrier: @unchecked Sendable { let notification: Notification }

        /// One observer in the center, for as long as an iterator needs it.
        fileprivate final class Registration {
            let stream: AsyncStream<Carrier>
            private let center: NotificationCenter
            private let token: any NSObjectProtocol
            private let object: AnyObject?

            init(center: NotificationCenter, name: Notification.Name, object: AnyObject?) {
                let (stream, continuation) = AsyncStream.makeStream(of: Carrier.self)
                self.stream = stream
                self.center = center
                self.object = object
                token = center.addObserver(forName: name, object: object, queue: nil) {
                    continuation.yield(Carrier(notification: $0))
                }
            }

            deinit { center.removeObserver(token) }
        }
    }
}
