import Foundation
import Observation
import ShimSupport
import WSUAppKit
import WSUCombine

// MARK: - Colours

extension Color {
    /// A colour from an AppKit colour.
    public init(nsColor color: NSColor) {
        self.init(_storage: .platform(_IdentityBox(color)))
    }

    /// A colour from an AppKit colour.
    @available(*, deprecated, renamed: "init(nsColor:)")
    public init(_ color: NSColor) {
        self.init(nsColor: color)
    }
}

extension NSColor {
    /// An AppKit colour from a SwiftUI colour.
    public convenience init(_ color: Color) {
        // Needs NSColor's component initialisers and system colours, which
        // AppKit (package 1.5C) declares.
        unimplemented()
    }
}

// MARK: - Application delegate

/// A property that makes the app's AppKit application delegate and keeps it
/// for the life of the app.
///
/// Apple also requires `DelegateType: NSApplicationDelegate`. AppKit's spine
/// does not declare that protocol yet; add the constraint when it does.
@MainActor @preconcurrency @propertyWrapper
public struct NSApplicationDelegateAdaptor<DelegateType: NSObject>: DynamicProperty {
    internal let _box: _StateObjectStorage<DelegateType>
    /// Makes the delegate. Apple's SwiftUI instantiates the delegate class
    /// through the Objective-C runtime. Swift on Windows cannot construct a
    /// generic `DelegateType`, because `NSObject.init()` is not `required`,
    /// so the lowering tool adds a `_make:` argument naming the concrete type.
    internal let _make: (@MainActor () -> DelegateType)?

    /// The delegate, made on first use. The runtime installs it as
    /// `NSApplication.shared.delegate` when the app starts.
    public var wrappedValue: DelegateType {
        if let delegate = _box.object { return delegate }
        guard let make = _make else {
            fatalError("WinSwiftUI: @NSApplicationDelegateAdaptor needs the app's sources to go through objc-lower, which supplies the delegate's constructor")
        }
        let delegate = make()
        _box.object = delegate
        return delegate
    }

    /// Declares the app's delegate type.
    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        _box = _StateObjectStorage()
        _make = nil
    }

    /// Declares the app's delegate type and how to make it. `objc-lower`
    /// rewrites the form above into this one.
    public init(_ delegateType: DelegateType.Type = DelegateType.self, _make: @escaping @MainActor () -> DelegateType) {
        _box = _StateObjectStorage()
        self._make = _make
    }
}

extension NSApplicationDelegateAdaptor where DelegateType: ObservableObject {
    /// Declares the app's delegate type. The delegate is also placed in the
    /// environment as an environment object.
    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        _box = _StateObjectStorage()
        _make = nil
    }

    /// As above, with how to make the delegate. Added by `objc-lower`.
    public init(_ delegateType: DelegateType.Type = DelegateType.self, _make: @escaping @MainActor () -> DelegateType) {
        _box = _StateObjectStorage()
        self._make = _make
    }

    /// Makes bindings to the delegate's properties.
    public var projectedValue: ObservedObject<DelegateType>.Wrapper {
        ObservedObject<DelegateType>.Wrapper(_root: wrappedValue)
    }
}

extension NSApplicationDelegateAdaptor where DelegateType: Observable {
    /// Declares the app's delegate type. The delegate is also placed in the
    /// environment.
    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        _box = _StateObjectStorage()
        _make = nil
    }

    /// As above, with how to make the delegate. Added by `objc-lower`.
    public init(_ delegateType: DelegateType.Type = DelegateType.self, _make: @escaping @MainActor () -> DelegateType) {
        _box = _StateObjectStorage()
        self._make = _make
    }
}
