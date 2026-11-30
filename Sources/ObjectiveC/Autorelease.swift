/// Runs `body`.
///
/// On Apple platforms this drains autoreleased Objective-C objects when the
/// body returns. Swift on Windows has no autorelease pools: objects are
/// released as soon as their last reference goes away, so there is nothing to
/// drain.
@inlinable
public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}
