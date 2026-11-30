import ShimSupport

// Requirements of `MTLDevice` that were added after the first device
// implementations were written. Each has a default that traps by name, so
// that an implementation written against the earlier protocol still compiles
// and a call it cannot answer is reported instead of answered wrongly.

extension MTLDevice {
    public var currentAllocatedSize: Int { unimplemented() }
}
