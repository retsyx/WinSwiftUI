// The thin layer between Swift and Direct3D's COM interfaces.
//
// A COM interface imports as a C struct whose only member, `lpVtbl`, points
// at a table of function pointers; each takes the interface pointer as its
// first argument. `ComPtr` owns one reference to such an object and releases
// it exactly once, when the Swift object goes away. Every interface pointer
// this module receives from Direct3D is wrapped in one at once, so that each
// reference is released on every path, error paths included.
//
//     let buffer = try comCreate("CreateBuffer") { device.call.CreateBuffer(device.pointer, &description, nil, $0) }
//     context.call.Draw(context.pointer, 3, 0)

import WinSDK
import WinSDK.DirectX.Direct3D11
import WinSDK.DirectX._DXGI
import WinSDK.DirectX.D3DCompiler

/// An imported COM interface: a struct holding a pointer to its method table.
protocol COMInterface {
    associatedtype Methods
    var lpVtbl: UnsafeMutablePointer<Methods>! { get }
}

extension IUnknown: COMInterface {}
extension ID3D11Device: COMInterface {}
extension ID3D11DeviceContext: COMInterface {}
extension ID3D11CommandList: COMInterface {}
extension ID3D11Buffer: COMInterface {}
extension ID3D11Texture2D: COMInterface {}
extension ID3D11Resource: COMInterface {}
extension ID3D11ShaderResourceView: COMInterface {}
extension ID3D11RenderTargetView: COMInterface {}
extension ID3D11DepthStencilView: COMInterface {}
extension ID3D11VertexShader: COMInterface {}
extension ID3D11PixelShader: COMInterface {}
extension ID3D11GeometryShader: COMInterface {}
extension ID3D11InputLayout: COMInterface {}
extension ID3D11BlendState: COMInterface {}
extension ID3D11RasterizerState: COMInterface {}
extension ID3D11DepthStencilState: COMInterface {}
extension ID3D11SamplerState: COMInterface {}
extension ID3DBlob: COMInterface {}
extension ID3DUserDefinedAnnotation: COMInterface {}
extension IDXGIDevice: COMInterface {}
extension IDXGIAdapter: COMInterface {}
extension IDXGIFactory2: COMInterface {}
extension IDXGISwapChain1: COMInterface {}
extension IDXGISwapChain2: COMInterface {}

/// One owned reference to a COM object whose interface is `Interface`.
final class ComPtr<Interface: COMInterface>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Interface>

    /// Takes over a reference the caller already owns, such as one returned
    /// through an out parameter.
    init(owning pointer: UnsafeMutablePointer<Interface>) {
        self.pointer = pointer
    }

    /// Adds a reference of its own to `pointer`.
    init(retaining pointer: UnsafeMutablePointer<Interface>) {
        self.pointer = pointer
        comAddRef(UnsafeMutableRawPointer(pointer))
    }

    deinit {
        comRelease(UnsafeMutableRawPointer(pointer))
    }

    /// The object's methods. Each takes `pointer` as its first argument.
    var call: Interface.Methods { pointer.pointee.lpVtbl.pointee }

    var raw: UnsafeMutableRawPointer { UnsafeMutableRawPointer(pointer) }

    /// Another interface of the same object, or nil when it has none.
    func query<Other: COMInterface>(_ iid: IID, as type: Other.Type) -> ComPtr<Other>? {
        var iid = iid
        var result: UnsafeMutableRawPointer?
        let unknown = raw.assumingMemoryBound(to: IUnknown.self)
        let status = unknown.pointee.lpVtbl.pointee.QueryInterface(unknown, &iid, &result)
        guard status >= 0, let result else { return nil }
        return ComPtr<Other>(owning: result.assumingMemoryBound(to: Other.self))
    }

    /// The same object seen through a base interface, with a reference of its own.
    func upcast<Base: COMInterface>(to type: Base.Type) -> ComPtr<Base> {
        ComPtr<Base>(retaining: raw.assumingMemoryBound(to: Base.self))
    }
}

/// Adds a reference to a COM object given as a raw pointer.
func comAddRef(_ raw: UnsafeMutableRawPointer) {
    let unknown = raw.assumingMemoryBound(to: IUnknown.self)
    _ = unknown.pointee.lpVtbl.pointee.AddRef(unknown)
}

/// Releases a reference to a COM object given as a raw pointer.
func comRelease(_ raw: UnsafeMutableRawPointer) {
    let unknown = raw.assumingMemoryBound(to: IUnknown.self)
    _ = unknown.pointee.lpVtbl.pointee.Release(unknown)
}

/// A Win32 `BOOL` field's value.
@inline(__always)
func windowsBool(_ value: Bool) -> WindowsBool { value ? true : false }

/// `E_POINTER`: a call that reported success and returned no object.
let comNoObject = HRESULT(bitPattern: 0x8000_4003)

/// A Direct3D or DXGI call that failed.
struct Direct3DError: Error, CustomStringConvertible {
    var call: String
    var status: HRESULT

    var description: String {
        "\(call) failed with 0x\(String(UInt32(bitPattern: status), radix: 16, uppercase: true))"
    }
}

/// Throws unless `status` reports success.
@inline(__always)
func check(_ status: HRESULT, _ call: @autoclosure () -> String) throws {
    if status < 0 { throw Direct3DError(call: call(), status: status) }
}

/// Stops with a message naming the call, for calls that fail only when the
/// device is lost or the arguments are wrong.
@inline(__always)
func must(_ status: HRESULT, _ call: @autoclosure () -> String) {
    if status < 0 {
        fatalError("WSUMetal: \(Direct3DError(call: call(), status: status))")
    }
}

/// Calls a method that returns a new interface through its last argument,
/// and wraps the result.
func comCreate<Interface>(_ call: @autoclosure () -> String,
                          _ body: (UnsafeMutablePointer<UnsafeMutablePointer<Interface>?>) -> HRESULT) throws
    -> ComPtr<Interface> {
    var result: UnsafeMutablePointer<Interface>?
    let status = body(&result)
    if status < 0 {
        if let result { comRelease(UnsafeMutableRawPointer(result)) }
        throw Direct3DError(call: call(), status: status)
    }
    guard let result else { throw Direct3DError(call: call() + " (no object)", status: comNoObject) }
    return ComPtr(owning: result)
}

/// `comCreate` for calls that cannot fail for a reason the caller could
/// handle: a failure stops with the call's name.
func comMake<Interface>(_ call: @autoclosure () -> String,
                        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<Interface>?>) -> HRESULT) -> ComPtr<Interface> {
    do {
        return try comCreate(call(), body)
    } catch {
        fatalError("WSUMetal: \(error)")
    }
}

extension String {
    /// A string from a NUL-terminated wide-character array imported as a tuple.
    init<T>(wideTuple tuple: T) {
        self = withUnsafeBytes(of: tuple) { raw in
            let units = raw.bindMemory(to: UInt16.self)
            let length = units.firstIndex(of: 0) ?? units.count
            return String(decoding: units[..<length], as: UTF16.self)
        }
    }
}

/// The bytes of a blob, such as compiled shader code or compiler messages.
/// Valid while `blob` lives.
func blobBytes(_ blob: ComPtr<ID3DBlob>) -> UnsafeRawBufferPointer {
    let start = blob.call.GetBufferPointer(blob.pointer)
    let size = blob.call.GetBufferSize(blob.pointer)
    return UnsafeRawBufferPointer(start: start, count: Int(size))
}

/// A blob's bytes as text, without trailing NUL characters.
func blobText(_ blob: ComPtr<ID3DBlob>) -> String {
    let bytes = blobBytes(blob)
    var end = bytes.count
    while end > 0, bytes[end - 1] == 0 { end -= 1 }
    return String(decoding: bytes[..<end], as: UTF8.self)
}

/// Stops the process naming a case that has no implementation, such as a
/// pixel format with no Direct3D counterpart. `unimplemented()` with a name
/// built at run time.
func unimplemented(case name: String, file: StaticString = #fileID, line: UInt = #line) -> Never {
    fatalError("WinSwiftUI: \(name) is not implemented yet (\(file):\(line))")
}

/// The Direct3D 11 flag constants import as structs of `Int32`; their
/// fields take `UINT`.
@inline(__always)
func flags<T: RawRepresentable>(_ values: T...) -> UINT where T.RawValue: BinaryInteger {
    values.reduce(0) { $0 | UINT(truncatingIfNeeded: $1.rawValue) }
}
