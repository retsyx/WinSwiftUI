import ShimSupport

// Requirements of Metal's protocols that were added after the first
// conforming types could have been written. Each has a default that traps by
// name, so that a conforming type written against the earlier protocol still
// compiles and a call it cannot answer is reported instead of answered wrongly.

extension MTLDevice {
    public var currentAllocatedSize: Int { unimplemented() }

    public func makeDepthStencilState(descriptor: MTLDepthStencilDescriptor) -> (any MTLDepthStencilState)? {
        unimplemented()
    }

    public func makeSamplerState(descriptor: MTLSamplerDescriptor) -> (any MTLSamplerState)? {
        unimplemented()
    }
}

extension MTLRenderCommandEncoder {
    public func setVertexSamplerState(_ sampler: (any MTLSamplerState)?, index: Int) { unimplemented() }
    public func setFragmentSamplerState(_ sampler: (any MTLSamplerState)?, index: Int) { unimplemented() }
    public func setDepthStencilState(_ depthStencilState: (any MTLDepthStencilState)?) { unimplemented() }
    public func setStencilReferenceValue(_ referenceValue: UInt32) { unimplemented() }
    public func setStencilReferenceValues(front frontReferenceValue: UInt32, back backReferenceValue: UInt32) {
        unimplemented()
    }
}
