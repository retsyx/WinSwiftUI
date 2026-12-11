// The arc4random family: random numbers from the system's cryptographic
// generator, as Apple's are. Swift's `SystemRandomNumberGenerator` draws
// from Windows' (BCryptGenRandom), and never fails.

/// A random 32-bit number.
public func arc4random() -> UInt32 {
    var generator = SystemRandomNumberGenerator()
    return generator.next()
}

/// Fills `nbytes` bytes at `buffer` with random bytes.
public func arc4random_buf(_ buffer: UnsafeMutableRawPointer?, _ nbytes: Int) {
    guard let buffer, nbytes > 0 else { return }
    var generator = SystemRandomNumberGenerator()
    var offset = 0
    while offset < nbytes {
        var word: UInt64 = generator.next()
        let count = min(MemoryLayout<UInt64>.size, nbytes - offset)
        withUnsafeBytes(of: &word) { (buffer + offset).copyMemory(from: $0.baseAddress!, byteCount: count) }
        offset += count
    }
}

/// A random number below `upperBound`, every value equally likely. Zero when
/// `upperBound` is below 2.
public func arc4random_uniform(_ upperBound: UInt32) -> UInt32 {
    guard upperBound >= 2 else { return 0 }
    var generator = SystemRandomNumberGenerator()
    return UInt32.random(in: 0..<upperBound, using: &generator)
}
