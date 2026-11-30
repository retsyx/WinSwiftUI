/// A Metal standard-library function the translator knows how to map.
/// Only functions whose HLSL counterpart has the same semantics are listed;
/// anything else is an "unknown function" error.
struct Intrinsic {
    enum Shape {
        /// Every argument is a scalar or a vector of one size; scalars widen.
        /// The result has the common shape.
        case componentwise(arity: Int, floatOnly: Bool)
        /// Float vectors in, one float out: `length`, `distance`, `dot`.
        case reduction(arity: Int)
        /// Float vector in, the same out: `normalize`; two in for `reflect`.
        case vectorToVector(arity: Int)
        case cross
        /// `all`, `any`: a bool vector to one bool.
        case boolReduction
        /// `isfinite` and friends: float shape to bool shape.
        case classification
        case transpose
        case determinant
        case discard
    }

    let name: String
    let shape: Shape
    /// The HLSL function to call, or the helper to generate.
    let hlslName: String
    var needsHelper = false
    /// HLSL returns `int` from `sign`; convert the result back.
    var castsResult = false
    var fragmentOnly = false

    static let table: [String: Intrinsic] = {
        var list: [Intrinsic] = []
        func add(_ name: String, _ shape: Shape, hlsl: String? = nil, helper: Bool = false, castsResult: Bool = false,
                 fragmentOnly: Bool = false) {
            list.append(Intrinsic(name: name, shape: shape, hlslName: hlsl ?? name, needsHelper: helper,
                                  castsResult: castsResult, fragmentOnly: fragmentOnly))
        }
        add("abs", .componentwise(arity: 1, floatOnly: false))
        for name in ["ceil", "floor", "trunc", "sqrt", "rsqrt", "saturate", "sin", "cos", "tan", "asin", "acos", "atan",
                     "exp", "exp2", "log", "log2"] {
            add(name, .componentwise(arity: 1, floatOnly: true))
        }
        add("fract", .componentwise(arity: 1, floatOnly: true), hlsl: "frac")
        add("sign", .componentwise(arity: 1, floatOnly: true), castsResult: true)
        add("min", .componentwise(arity: 2, floatOnly: false))
        add("max", .componentwise(arity: 2, floatOnly: false))
        add("clamp", .componentwise(arity: 3, floatOnly: false))
        add("mix", .componentwise(arity: 3, floatOnly: true), hlsl: "lerp")
        add("step", .componentwise(arity: 2, floatOnly: true))
        add("smoothstep", .componentwise(arity: 3, floatOnly: true))
        add("atan2", .componentwise(arity: 2, floatOnly: true))
        add("copysign", .componentwise(arity: 2, floatOnly: true), hlsl: "mtl_copysign", helper: true)
        add("dot", .reduction(arity: 2))
        add("length", .reduction(arity: 1))
        add("distance", .reduction(arity: 2))
        add("normalize", .vectorToVector(arity: 1))
        add("reflect", .vectorToVector(arity: 2))
        add("cross", .cross)
        add("all", .boolReduction)
        add("any", .boolReduction)
        add("isfinite", .classification)
        add("isnan", .classification)
        add("isinf", .classification)
        add("transpose", .transpose)
        add("determinant", .determinant)
        add("fwidth", .componentwise(arity: 1, floatOnly: true), fragmentOnly: true)
        add("dfdx", .componentwise(arity: 1, floatOnly: true), hlsl: "ddx", fragmentOnly: true)
        add("dfdy", .componentwise(arity: 1, floatOnly: true), hlsl: "ddy", fragmentOnly: true)
        add("discard_fragment", .discard, hlsl: "discard", fragmentOnly: true)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
    }()

    /// Checks the argument types. Returns the result type and the type each
    /// argument must be converted to.
    func signature(for arguments: [MSLType], at location: SourceLocation) throws -> (result: MSLType, parameters: [MSLType]) {
        func fail(_ reason: String) -> TranslationError {
            let list = arguments.map(\.description).joined(separator: ", ")
            return TranslationError("no '\(name)' for arguments (\(list)): \(reason)", at: location)
        }
        func expect(_ count: Int) throws {
            guard arguments.count == count else {
                throw TranslationError("'\(name)' takes \(count) argument\(count == 1 ? "" : "s") but \(arguments.count) were given",
                                       at: location)
            }
        }
        /// The common shape of scalar and vector arguments.
        func unify(floatOnly: Bool) throws -> (kind: ScalarKind, count: Int) {
            var count = 1
            var kind = ScalarKind.bool
            for argument in arguments {
                guard let components = argument.componentCount, let argumentKind = argument.scalarKind else {
                    throw fail("arguments must be scalars or vectors")
                }
                if components > 1 {
                    if count > 1 && count != components { throw fail("vector sizes differ") }
                    count = components
                }
                if argumentKind.rank > kind.rank { kind = argumentKind }
            }
            if floatOnly { kind = .float } else if kind == .bool { throw fail("arguments must be numeric") }
            return (kind, count)
        }
        func shaped(_ kind: ScalarKind, _ count: Int) -> MSLType { count == 1 ? .scalar(kind) : .vector(kind, count) }

        switch shape {
        case .componentwise(let arity, let floatOnly):
            try expect(arity)
            let (kind, count) = try unify(floatOnly: floatOnly)
            // Scalars stay scalar: HLSL widens them exactly as Metal does.
            let parameters = arguments.map { $0.isScalar ? MSLType.scalar(kind) : shaped(kind, count) }
            return (shaped(kind, count), parameters)
        case .reduction(let arity):
            try expect(arity)
            let (_, count) = try unify(floatOnly: true)
            guard arguments.allSatisfy({ $0.componentCount == count }) else { throw fail("vector sizes differ") }
            return (.float, arguments.map { _ in shaped(.float, count) })
        case .vectorToVector(let arity):
            try expect(arity)
            let (_, count) = try unify(floatOnly: true)
            guard count > 1, arguments.allSatisfy({ $0.componentCount == count }) else { throw fail("arguments must be float vectors of one size") }
            return (shaped(.float, count), arguments.map { _ in shaped(.float, count) })
        case .cross:
            try expect(2)
            guard arguments.allSatisfy({ $0.unpacked == .vector(.float, 3) }) else { throw fail("arguments must be float3") }
            return (.vector(.float, 3), [.vector(.float, 3), .vector(.float, 3)])
        case .boolReduction:
            try expect(1)
            guard case .vector(.bool, let count, _) = arguments[0] else { throw fail("argument must be a bool vector") }
            return (.bool, [.vector(.bool, count)])
        case .classification:
            try expect(1)
            guard let count = arguments[0].componentCount, arguments[0].scalarKind == .float else {
                throw fail("argument must be a float scalar or vector")
            }
            return (shaped(.bool, count), [shaped(.float, count)])
        case .transpose:
            try expect(1)
            guard case .matrix(let columns, let rows) = arguments[0] else { throw fail("argument must be a matrix") }
            return (.matrix(columns: rows, rows: columns), [arguments[0]])
        case .determinant:
            try expect(1)
            guard case .matrix(let columns, let rows) = arguments[0], columns == rows else {
                throw fail("argument must be a square matrix")
            }
            return (.float, [arguments[0]])
        case .discard:
            try expect(0)
            return (.void, [])
        }
    }
}

/// Texture member functions.
enum TextureMethod: String {
    case read
    /// `sample(sampler, float2)`: a filtered read through a sampler, with
    /// the level of detail from the fragment's derivatives.
    case sample
    case getWidth = "get_width"
    case getHeight = "get_height"
}
