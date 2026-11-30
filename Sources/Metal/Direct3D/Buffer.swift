// MTLBuffer over Direct3D 11.
//
// A Metal buffer does not say what it is for when it is made, and Direct3D
// wants to know. So a buffer is first of all CPU memory: `contents()` points
// at an allocation the buffer owns. Direct3D buffers are made from it when
// it is bound, one per use, and cached on the buffer: one that serves as
// vertex and index data, and one structured buffer per element stride that a
// shader reads it through. Constant buffers come from the device's pool, one
// per binding. Every range a command buffer uses is copied from CPU memory
// into its Direct3D buffer at commit, just before the commands run, which is
// when Metal's GPU reads it.

import Foundation
import WinSDK
import WinSDK.DirectX.Direct3D11

final class Buffer: NSObject, MTLBuffer, @unchecked Sendable {
    let owner: Direct3DDevice
    let length: Int
    let resourceOptions: MTLResourceOptions
    /// The CPU memory: `length` bytes and zero padding up to `capacity`.
    let memory: UnsafeMutableRawPointer
    /// `length` rounded up to 16 bytes, and at least 16.
    let capacity: Int

    private let lock = NSLock()
    private var storedLabel: String?
    private var geometry: ComPtr<ID3D11Buffer>?
    private var structured: [StructuredKey: ComPtr<ID3D11Buffer>] = [:]
    private var structuredViews: [StructuredViewKey: ComPtr<ID3D11ShaderResourceView>] = [:]

    /// The Direct3D buffers already filled, for a private buffer, whose
    /// memory the processor cannot change after it is made.
    private var filled: Set<ObjectIdentifier> = []

    /// Whether `destination` still needs filling: always for a buffer the
    /// processor can write, once for a private one.
    func needsUpload(_ destination: ComPtr<ID3D11Buffer>) -> Bool {
        guard storageMode == .private else { return true }
        lock.lock()
        defer { lock.unlock() }
        return !filled.contains(ObjectIdentifier(destination))
    }

    /// Notes that an upload into `destination` was made.
    func noteUploaded(_ destination: ComPtr<ID3D11Buffer>) {
        guard storageMode == .private else { return }
        lock.lock()
        filled.insert(ObjectIdentifier(destination))
        lock.unlock()
    }

    private struct StructuredKey: Hashable {
        var stride: Int
        /// The binding offset modulo the stride: the structured buffer holds
        /// the CPU memory from this byte on.
        var phase: Int
    }

    private struct StructuredViewKey: Hashable {
        var stride: Int
        var offset: Int
    }

    init(device: Direct3DDevice, length: Int, options: MTLResourceOptions, bytes: UnsafeRawPointer?) {
        owner = device
        self.length = length
        resourceOptions = options
        capacity = max(16, (length + 15) / 16 * 16)
        memory = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
        if let bytes, length > 0 { memory.copyMemory(from: bytes, byteCount: length) }
        device.noteAllocation(capacity)
        super.init()
    }

    /// A buffer holding a copy of bytes an encoder was given with
    /// `setVertexBytes` or `setFragmentBytes`.
    convenience init(device: Direct3DDevice, copying bytes: UnsafeRawPointer, length: Int) {
        self.init(device: device, length: length, options: .storageModeShared, bytes: bytes)
    }

    deinit {
        memory.deallocate()
        owner.noteAllocation(-capacity)
    }

    // MARK: MTLResource

    var device: any MTLDevice { owner }

    var label: String? {
        get { lock.lock(); defer { lock.unlock() }; return storedLabel }
        set { lock.lock(); storedLabel = newValue; lock.unlock() }
    }

    var cpuCacheMode: MTLCPUCacheMode { MTLCPUCacheMode(rawValue: resourceOptions.rawValue & 0xF) ?? .defaultCache }
    var storageMode: MTLStorageMode { MTLStorageMode(rawValue: (resourceOptions.rawValue >> 4) & 0xF) ?? .shared }
    var hazardTrackingMode: MTLHazardTrackingMode {
        MTLHazardTrackingMode(rawValue: (resourceOptions.rawValue >> 8) & 0x3) ?? .default
    }
    var allocatedSize: Int { capacity }

    // MARK: MTLBuffer

    func contents() -> UnsafeMutableRawPointer {
        precondition(storageMode != .private, "contents() of a buffer with private storage, which the processor cannot see")
        return memory
    }

    /// Accepted and not needed: every range a command buffer uses is copied
    /// at commit.
    func didModifyRange(_ range: Range<Int>) {}

    // MARK: Direct3D buffers

    /// The Direct3D buffer that holds this buffer's bytes as vertex or index
    /// data, at the same offsets.
    func geometryBuffer() -> ComPtr<ID3D11Buffer> {
        lock.lock()
        defer { lock.unlock() }
        if let geometry { return geometry }
        var description = D3D11_BUFFER_DESC()
        description.ByteWidth = UINT(capacity)
        description.Usage = D3D11_USAGE_DEFAULT
        description.BindFlags = flags(D3D11_BIND_VERTEX_BUFFER, D3D11_BIND_INDEX_BUFFER)
        let d3d = owner.d3d
        let made: ComPtr<ID3D11Buffer> = comMake("ID3D11Device::CreateBuffer(vertex and index, \(capacity) bytes)") {
            d3d.call.CreateBuffer(d3d.pointer, &description, nil, $0)
        }
        geometry = made
        return made
    }

    /// The upload that brings bytes `range` of the geometry buffer up to date.
    func geometryUpload(_ range: Range<Int>) -> BufferUpload {
        let clamped = max(0, range.lowerBound)..<min(capacity, max(range.lowerBound, range.upperBound))
        return BufferUpload(destination: geometryBuffer(), range: clamped, source: self, sourceBase: 0, wholeBuffer: false)
    }

    /// A shader resource view that reads the buffer from `offset` as
    /// elements of `stride` bytes, and the upload that fills what it reads.
    func structuredView(stride: Int, offset: Int) -> (view: ComPtr<ID3D11ShaderResourceView>, upload: BufferUpload) {
        precondition(stride > 0 && stride % 4 == 0, "structured buffer stride \(stride)")
        let phase = offset % stride
        let elements = max(1, (length - phase + stride - 1) / stride)
        let first = (offset - phase) / stride
        precondition(first < elements || length == 0, "buffer offset \(offset) is beyond the buffer's \(length) bytes")
        lock.lock()
        defer { lock.unlock() }
        let key = StructuredKey(stride: stride, phase: phase)
        let d3d = owner.d3d
        let buffer: ComPtr<ID3D11Buffer>
        if let existing = structured[key] {
            buffer = existing
        } else {
            var description = D3D11_BUFFER_DESC()
            description.ByteWidth = UINT(elements * stride)
            description.Usage = D3D11_USAGE_DEFAULT
            description.BindFlags = flags(D3D11_BIND_SHADER_RESOURCE)
            description.MiscFlags = flags(D3D11_RESOURCE_MISC_BUFFER_STRUCTURED)
            description.StructureByteStride = UINT(stride)
            buffer = comMake("ID3D11Device::CreateBuffer(structured, stride \(stride))") {
                d3d.call.CreateBuffer(d3d.pointer, &description, nil, $0)
            }
            structured[key] = buffer
        }
        let viewKey = StructuredViewKey(stride: stride, offset: offset)
        let view: ComPtr<ID3D11ShaderResourceView>
        if let existing = structuredViews[viewKey] {
            view = existing
        } else {
            var description = D3D11_SHADER_RESOURCE_VIEW_DESC()
            description.Format = DXGI_FORMAT_UNKNOWN
            description.ViewDimension = D3D11_SRV_DIMENSION_BUFFER
            description.Buffer.FirstElement = UINT(min(first, elements - 1))
            description.Buffer.NumElements = UINT(max(1, elements - first))
            let resource = buffer.raw.assumingMemoryBound(to: ID3D11Resource.self)
            view = comMake("ID3D11Device::CreateShaderResourceView(structured buffer)") {
                d3d.call.CreateShaderResourceView(d3d.pointer, resource, &description, $0)
            }
            structuredViews[viewKey] = view
        }
        let upload = BufferUpload(destination: buffer, range: (first * stride)..<(elements * stride), source: self,
                                  sourceBase: phase, wholeBuffer: false)
        return (view, upload)
    }
}

/// A copy from a buffer's CPU memory into one of its Direct3D buffers, made
/// on the submission queue just before the commands that read it.
struct BufferUpload {
    let destination: ComPtr<ID3D11Buffer>
    /// The bytes of the destination to fill.
    var range: Range<Int>
    /// Keeps the source memory alive until the upload is made.
    let source: Buffer
    /// The source byte that destination byte 0 comes from.
    let sourceBase: Int
    /// A constant buffer, which Direct3D 11.0 updates only as a whole.
    let wholeBuffer: Bool

    /// Widens the range to cover another upload into the same destination.
    mutating func merge(_ other: BufferUpload) {
        range = min(range.lowerBound, other.range.lowerBound)..<max(range.upperBound, other.range.upperBound)
    }

    /// Copies the bytes. Called on the submission queue only.
    func perform(_ context: ComPtr<ID3D11DeviceContext>) {
        let count = range.count
        guard count > 0 else { return }
        let start = sourceBase + range.lowerBound
        let available = max(0, min(count, source.capacity - start))
        let resource = destination.raw.assumingMemoryBound(to: ID3D11Resource.self)
        var box = D3D11_BOX(left: UINT(range.lowerBound), top: 0, front: 0, right: UINT(range.upperBound), bottom: 1, back: 1)
        func update(_ bytes: UnsafeRawPointer) {
            if wholeBuffer {
                context.call.UpdateSubresource(context.pointer, resource, 0, nil, bytes, 0, 0)
            } else {
                context.call.UpdateSubresource(context.pointer, resource, 0, &box, bytes, 0, 0)
            }
        }
        defer { if !wholeBuffer { source.noteUploaded(destination) } }
        if available == count {
            update(source.memory + start)
        } else {
            // The destination reaches past the buffer's memory: pad with zeros.
            var padded = [UInt8](repeating: 0, count: count)
            if available > 0 {
                padded.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from: source.memory + start, byteCount: available) }
            }
            padded.withUnsafeBytes { update($0.baseAddress!) }
        }
    }
}

extension ComPtr where Interface == ID3D11Buffer {
    /// The buffer's size in bytes.
    var byteWidth: Int {
        var description = D3D11_BUFFER_DESC()
        call.GetDesc(pointer, &description)
        return Int(description.ByteWidth)
    }
}

/// The uploads one command buffer needs, one per Direct3D buffer.
struct UploadSet {
    private var uploads: [ObjectIdentifier: BufferUpload] = [:]
    private var order: [ObjectIdentifier] = []

    mutating func add(_ upload: BufferUpload) {
        // A private buffer's Direct3D buffers are filled once (whole, below).
        if !upload.wholeBuffer, !upload.source.needsUpload(upload.destination) { return }
        var upload = upload
        if !upload.wholeBuffer, upload.source.storageMode == .private {
            upload.range = 0..<upload.destination.byteWidth
        }
        let key = ObjectIdentifier(upload.destination)
        if uploads[key] == nil {
            uploads[key] = upload
            order.append(key)
        } else {
            uploads[key]!.merge(upload)
        }
    }

    func perform(_ context: ComPtr<ID3D11DeviceContext>) {
        for key in order { uploads[key]!.perform(context) }
    }

    var isEmpty: Bool { order.isEmpty }
    var count: Int { order.count }
}
