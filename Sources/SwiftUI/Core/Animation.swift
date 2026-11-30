import Foundation

// MARK: - Animatable values

/// A type that can serve as the animatable data of an animatable type: it
/// can be added, subtracted and scaled.
public protocol VectorArithmetic: AdditiveArithmetic {
    /// Multiplies each component by `rhs`.
    mutating func scale(by rhs: Double)

    /// The dot product of the value with itself.
    var magnitudeSquared: Double { get }
}

extension VectorArithmetic {
    /// Returns the value with each component multiplied by `rhs`.
    public func scaled(by rhs: Double) -> Self {
        var result = self
        result.scale(by: rhs)
        return result
    }

    /// Interpolates towards `other` by `amount`, where 0 is `self` and 1 is `other`.
    public mutating func interpolate(towards other: Self, amount: Double) {
        self = interpolated(towards: other, amount: amount)
    }

    /// Returns the value interpolated towards `other` by `amount`.
    public func interpolated(towards other: Self, amount: Double) -> Self {
        self + (other - self).scaled(by: amount)
    }
}

extension Float: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= Float(rhs) }
    public var magnitudeSquared: Double { Double(self * self) }
}

extension Double: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= rhs }
    public var magnitudeSquared: Double { self * self }
}

extension CGFloat: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= CGFloat(rhs) }
    public var magnitudeSquared: Double { Double(self * self) }
}

/// The animatable data of a type that has nothing to animate.
public struct EmptyAnimatableData: VectorArithmetic, Sendable {
    public init() {}
    public static var zero: EmptyAnimatableData { EmptyAnimatableData() }
    public static func + (lhs: EmptyAnimatableData, rhs: EmptyAnimatableData) -> EmptyAnimatableData { lhs }
    public static func - (lhs: EmptyAnimatableData, rhs: EmptyAnimatableData) -> EmptyAnimatableData { lhs }
    public static func += (lhs: inout EmptyAnimatableData, rhs: EmptyAnimatableData) {}
    public static func -= (lhs: inout EmptyAnimatableData, rhs: EmptyAnimatableData) {}
    public mutating func scale(by rhs: Double) {}
    public var magnitudeSquared: Double { 0 }
}

/// Two animatable values treated as one.
public struct AnimatablePair<First: VectorArithmetic, Second: VectorArithmetic>: VectorArithmetic {
    public var first: First
    public var second: Second

    public init(_ first: First, _ second: Second) {
        self.first = first
        self.second = second
    }

    public static var zero: AnimatablePair { AnimatablePair(.zero, .zero) }

    public static func + (lhs: AnimatablePair, rhs: AnimatablePair) -> AnimatablePair {
        AnimatablePair(lhs.first + rhs.first, lhs.second + rhs.second)
    }

    public static func - (lhs: AnimatablePair, rhs: AnimatablePair) -> AnimatablePair {
        AnimatablePair(lhs.first - rhs.first, lhs.second - rhs.second)
    }

    public static func += (lhs: inout AnimatablePair, rhs: AnimatablePair) { lhs = lhs + rhs }
    public static func -= (lhs: inout AnimatablePair, rhs: AnimatablePair) { lhs = lhs - rhs }

    public mutating func scale(by rhs: Double) {
        first.scale(by: rhs)
        second.scale(by: rhs)
    }

    public var magnitudeSquared: Double { first.magnitudeSquared + second.magnitudeSquared }
}

extension AnimatablePair: Sendable where First: Sendable, Second: Sendable {}

/// A type whose values can be animated by interpolating its animatable data.
public protocol Animatable {
    /// The type of the data to interpolate.
    associatedtype AnimatableData: VectorArithmetic

    /// The data to interpolate.
    var animatableData: AnimatableData { get set }
}

extension Animatable where AnimatableData == EmptyAnimatableData {
    public var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set {}
    }
}

extension Animatable where Self: VectorArithmetic {
    public var animatableData: Self {
        get { self }
        set { self = newValue }
    }
}

extension CGFloat: Animatable {}
extension Double: Animatable {}
extension Float: Animatable {}

extension CGPoint: Animatable {
    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { self = CGPoint(x: newValue.first, y: newValue.second) }
    }
}

extension CGSize: Animatable {
    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(width, height) }
        set { self = CGSize(width: newValue.first, height: newValue.second) }
    }
}

extension CGRect: Animatable {
    public var animatableData: AnimatablePair<CGPoint.AnimatableData, CGSize.AnimatableData> {
        get { AnimatablePair(origin.animatableData, size.animatableData) }
        set {
            var origin = CGPoint.zero, size = CGSize.zero
            origin.animatableData = newValue.first
            size.animatableData = newValue.second
            self = CGRect(origin: origin, size: size)
        }
    }
}

// MARK: - Animation

/// The way a change of state is animated over time.
public struct Animation: Hashable, Sendable {
    internal indirect enum Curve: Hashable, Sendable {
        case `default`
        case linear(duration: TimeInterval?)
        case easeIn(duration: TimeInterval?)
        case easeOut(duration: TimeInterval?)
        case easeInOut(duration: TimeInterval?)
        case timingCurve(Double, Double, Double, Double, duration: TimeInterval)
        case spring(response: Double, dampingFraction: Double, blendDuration: TimeInterval)
        case springBounce(duration: TimeInterval, bounce: Double, blendDuration: Double)
        case interpolatingSpring(mass: Double, stiffness: Double, damping: Double, initialVelocity: Double)
        case interactiveSpring(response: Double, dampingFraction: Double, blendDuration: TimeInterval)
    }

    internal enum Repeat: Hashable, Sendable {
        case count(Int, autoreverses: Bool)
        case forever(autoreverses: Bool)
    }

    internal var _curve: Curve
    internal var _delay: TimeInterval = 0
    internal var _speed: Double = 1
    internal var _repeat: Repeat?

    internal init(_ curve: Curve) { _curve = curve }

    /// The default animation.
    public static let `default` = Animation(.default)

    public static var linear: Animation { Animation(.linear(duration: nil)) }
    public static func linear(duration: TimeInterval) -> Animation { Animation(.linear(duration: duration)) }

    public static var easeIn: Animation { Animation(.easeIn(duration: nil)) }
    public static func easeIn(duration: TimeInterval) -> Animation { Animation(.easeIn(duration: duration)) }

    public static var easeOut: Animation { Animation(.easeOut(duration: nil)) }
    public static func easeOut(duration: TimeInterval) -> Animation { Animation(.easeOut(duration: duration)) }

    public static var easeInOut: Animation { Animation(.easeInOut(duration: nil)) }
    public static func easeInOut(duration: TimeInterval) -> Animation { Animation(.easeInOut(duration: duration)) }

    /// A cubic Bézier timing curve with the given control points.
    public static func timingCurve(
        _ p1x: Double, _ p1y: Double, _ p2x: Double, _ p2y: Double, duration: TimeInterval = 0.35
    ) -> Animation {
        Animation(.timingCurve(p1x, p1y, p2x, p2y, duration: duration))
    }

    public static func spring(
        response: Double = 0.5, dampingFraction: Double = 0.825, blendDuration: TimeInterval = 0
    ) -> Animation {
        Animation(.spring(response: response, dampingFraction: dampingFraction, blendDuration: blendDuration))
    }

    public static func spring(duration: TimeInterval = 0.5, bounce: Double = 0.0, blendDuration: Double = 0) -> Animation {
        Animation(.springBounce(duration: duration, bounce: bounce, blendDuration: blendDuration))
    }

    public static var spring: Animation { spring(duration: 0.5) }

    public static func interpolatingSpring(
        mass: Double = 1.0, stiffness: Double, damping: Double, initialVelocity: Double = 0.0
    ) -> Animation {
        Animation(.interpolatingSpring(mass: mass, stiffness: stiffness, damping: damping, initialVelocity: initialVelocity))
    }

    public static func interactiveSpring(
        response: Double = 0.15, dampingFraction: Double = 0.86, blendDuration: TimeInterval = 0.25
    ) -> Animation {
        Animation(.interactiveSpring(response: response, dampingFraction: dampingFraction, blendDuration: blendDuration))
    }

    public static var smooth: Animation { spring(duration: 0.5, bounce: 0) }
    public static var snappy: Animation { spring(duration: 0.5, bounce: 0.15) }
    public static var bouncy: Animation { spring(duration: 0.5, bounce: 0.3) }

    /// Starts the animation after a delay, in seconds.
    public func delay(_ delay: TimeInterval) -> Animation {
        var copy = self
        copy._delay += delay
        return copy
    }

    /// Runs the animation faster or slower by a factor.
    public func speed(_ speed: Double) -> Animation {
        var copy = self
        copy._speed *= speed
        return copy
    }

    public func repeatCount(_ repeatCount: Int, autoreverses: Bool = true) -> Animation {
        var copy = self
        copy._repeat = .count(repeatCount, autoreverses: autoreverses)
        return copy
    }

    public func repeatForever(autoreverses: Bool = true) -> Animation {
        var copy = self
        copy._repeat = .forever(autoreverses: autoreverses)
        return copy
    }
}

// MARK: - Transaction

/// The context of one change of state, including the animation to apply to
/// the views it affects.
public struct Transaction {
    /// The animation for the change, or nil for none.
    public var animation: Animation?

    /// Whether views should ignore the animations attached to them.
    public var disablesAnimations: Bool = false

    /// Whether the change is one step of a continuing interaction, such as a drag.
    public var isContinuous: Bool = false

    public init() {}

    public init(animation: Animation?) {
        self.animation = animation
    }
}

/// The transaction of the state change now being made. Set only for the
/// duration of `withTransaction`'s body, which runs on the caller's thread.
nonisolated(unsafe) internal var _currentTransaction = Transaction()

/// Runs `body` with `transaction` as the current transaction, so that state
/// changed inside it carries the transaction's animation.
public func withTransaction<Result>(
    _ transaction: Transaction, _ body: () throws -> Result
) rethrows -> Result {
    let saved = _currentTransaction
    _currentTransaction = transaction
    defer { _currentTransaction = saved }
    return try body()
}

/// Runs `body`, changing one value of the current transaction for its duration.
public func withTransaction<R, V>(
    _ keyPath: WritableKeyPath<Transaction, V>, _ value: V, _ body: () throws -> R
) rethrows -> R {
    var transaction = _currentTransaction
    transaction[keyPath: keyPath] = value
    return try withTransaction(transaction, body)
}

/// Runs `body`, animating the state changes it makes with `animation`.
public func withAnimation<Result>(
    _ animation: Animation? = .default, _ body: () throws -> Result
) rethrows -> Result {
    var transaction = _currentTransaction
    transaction.animation = animation
    return try withTransaction(transaction, body)
}
