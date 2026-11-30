// The COM wrapper every Windows call in this module goes through.
//
// Windows Imaging Component and Direct2D are COM. WIC's header declares its
// interfaces as C structs with a `lpVtbl`, so Swift calls them as
// `object.pointee.lpVtbl.pointee.Method(object, …)`. Direct2D's header gives C
// only opaque names (its interfaces are declared for C++ alone), so
// Direct2D.swift calls its methods through vtable slots; see there.
//
// Threads. Image sources, images and contexts may be used from any thread,
// and the caller's thread may be in a single-threaded apartment, in the
// multithreaded one, or in none. This module never initialises COM on a
// thread, so it cannot take a thread's choice of apartment away from the app
// (a window thread must later be able to call OleInitialize). Instead it keeps
// the process's multithreaded apartment alive with CoIncrementMTAUsage: a
// thread that has not initialised COM then belongs to the implicit
// multithreaded apartment and can create and call WIC objects. A thread that
// has initialised COM uses its own apartment. COM objects are not kept across
// calls that might run on different threads: an image source keeps bytes, an
// image keeps pixels, and a context keeps its Windows objects only for the
// thread that made them.

import WinSDK

/// A failed COM call: its HRESULT and what was being called.
package struct COMError: Error, CustomStringConvertible {
    package let result: HRESULT
    package let call: String

    package init(result: HRESULT, call: String) {
        self.result = result
        self.call = call
    }

    package var description: String {
        "\(call) failed with HRESULT 0x\(String(UInt32(bitPattern: result), radix: 16, uppercase: true))"
    }
}

package enum HResult {
    package static let pointer = HRESULT(bitPattern: 0x8000_4003)       // E_POINTER
    package static let fail = HRESULT(bitPattern: 0x8000_4005)          // E_FAIL
    package static let invalidArgument = HRESULT(bitPattern: 0x8007_0057) // E_INVALIDARG
    /// WINCODEC_ERR_COMPONENTNOTFOUND: no codec on this machine handles the data or format.
    package static let componentNotFound = HRESULT(bitPattern: 0x8898_2F50)
    /// D2DERR_RECREATE_TARGET: the render target must be made again.
    package static let recreateTarget = HRESULT(bitPattern: 0x8899_000C)
}

/// Throws when `result` is a failure code.
@inline(__always)
package func comCheck(_ result: HRESULT, _ call: @autoclosure () -> String) throws {
    if result < 0 { throw COMError(result: result, call: call()) }
}

/// An owned reference to a COM interface, released when the wrapper goes.
///
/// `Interface` is the WinSDK struct for a WIC interface, or one of the
/// placeholder types in Direct2D.swift for a Direct2D one. Not thread-safe:
/// keep a wrapper on the thread that made it, or hand it on whole.
package final class COMPointer<Interface> {
    /// The interface pointer.
    package let raw: UnsafeMutableRawPointer

    /// Takes over one reference to `raw`.
    package init(owning raw: UnsafeMutableRawPointer) {
        self.raw = raw
    }

    /// The interface pointer as the WinSDK struct.
    package var pointer: UnsafeMutablePointer<Interface> {
        raw.assumingMemoryBound(to: Interface.self)
    }

    /// The vtable of a WinSDK interface.
    package var vtable: UnsafeMutablePointer<Interface> { pointer }

    deinit {
        let unknown = raw.assumingMemoryBound(to: IUnknown.self)
        _ = unknown.pointee.lpVtbl.pointee.Release(unknown)
    }

    /// Another interface of the same object, or nil when it has none with that IID.
    package func query<Other>(_ iid: IID, as _: Other.Type = Other.self) -> COMPointer<Other>? {
        var iid = iid
        var result: UnsafeMutableRawPointer?
        let unknown = raw.assumingMemoryBound(to: IUnknown.self)
        guard unknown.pointee.lpVtbl.pointee.QueryInterface(unknown, &iid, &result) >= 0, let result else {
            return nil
        }
        return COMPointer<Other>(owning: result)
    }

    /// The same object seen as another WinSDK interface it derives from, with
    /// its own reference.
    package func upcast<Base>(to _: Base.Type) -> COMPointer<Base> {
        let unknown = raw.assumingMemoryBound(to: IUnknown.self)
        _ = unknown.pointee.lpVtbl.pointee.AddRef(unknown)
        return COMPointer<Base>(owning: raw)
    }
}

/// Calls `body` with an out parameter for an interface pointer and wraps
/// what it receives.
package func comCreate<Interface>(
    _ call: @autoclosure () -> String,
    _ body: (UnsafeMutablePointer<UnsafeMutablePointer<Interface>?>) -> HRESULT
) throws -> COMPointer<Interface> {
    var result: UnsafeMutablePointer<Interface>?
    try comCheck(body(&result), call())
    guard let result else { throw COMError(result: HResult.pointer, call: call()) }
    return COMPointer(owning: UnsafeMutableRawPointer(result))
}

/// Calls `body` with an untyped out parameter for an interface pointer and
/// wraps what it receives.
package func comCreateRaw<Interface>(
    _ call: @autoclosure () -> String, as _: Interface.Type = Interface.self,
    _ body: (UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
) throws -> COMPointer<Interface> {
    var result: UnsafeMutableRawPointer?
    try comCheck(body(&result), call())
    guard let result else { throw COMError(result: HResult.pointer, call: call()) }
    return COMPointer(owning: result)
}

/// The function in slot `slot` of the vtable of the COM object at `object`.
/// IUnknown's three methods are slots 0 to 2.
@inline(__always)
package func comMethod<Function>(_ object: UnsafeMutableRawPointer, _ slot: Int, _: Function.Type) -> Function {
    let table = object.load(as: UnsafePointer<UnsafeRawPointer>.self)
    return unsafeBitCast(table[slot], to: Function.self)
}

/// Process-wide COM setup. See the comment at the top of this file.
package enum COMRuntime {
    private static let keepsMultithreadedApartment: Bool = {
        var cookie: CO_MTA_USAGE_COOKIE?
        // The cookie is never handed back: the apartment stays for the life
        // of the process.
        return CoIncrementMTAUsage(&cookie) >= 0
    }()

    /// Makes COM usable on the calling thread.
    package static func prepare() {
        _ = keepsMultithreadedApartment
    }
}

/// A null-terminated UTF-16 copy of a string, for COM calls that take one.
package func wideString(_ string: String) -> [WCHAR] {
    Array(string.utf16) + [0]
}

/// Whether two GUIDs are equal. GUID is not Equatable, and declaring it so
/// here would collide with any other module that did the same.
package func sameGUID(_ a: GUID, _ b: GUID) -> Bool {
    a.Data1 == b.Data1 && a.Data2 == b.Data2 && a.Data3 == b.Data3
        && a.Data4.0 == b.Data4.0 && a.Data4.1 == b.Data4.1 && a.Data4.2 == b.Data4.2 && a.Data4.3 == b.Data4.3
        && a.Data4.4 == b.Data4.4 && a.Data4.5 == b.Data4.5 && a.Data4.6 == b.Data4.6 && a.Data4.7 == b.Data4.7
}
