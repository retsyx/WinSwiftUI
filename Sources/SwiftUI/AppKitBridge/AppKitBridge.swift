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

    /// The delegate. The runtime makes it when the app starts and installs
    /// it as `NSApplication.shared.delegate`.
    public var wrappedValue: DelegateType {
        guard let delegate = _box.object else { unimplemented() }
        return delegate
    }

    /// Declares the app's delegate type.
    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        _box = _StateObjectStorage()
    }
}

extension NSApplicationDelegateAdaptor where DelegateType: ObservableObject {
    /// Declares the app's delegate type. The delegate is also placed in the
    /// environment as an environment object.
    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        _box = _StateObjectStorage()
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
    }
}
