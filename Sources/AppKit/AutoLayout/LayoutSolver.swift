// A linear constraint solver: Cassowary (Badros, Borning and Stuckey,
// "The Cassowary Linear Arithmetic Constraint Solving Algorithm", 2001),
// incremental, with the tableau kept as kiwi keeps it. It knows nothing of
// views; `NSLayoutEngine.swift` turns views and their constraints into its
// variables and constraints.
//
// Priorities are lexicographic, as Apple's Auto Layout Guide describes them:
// the system "attempts to satisfy all the constraints in priority order from
// highest to lowest". The objective is therefore a vector with one component
// per priority level, compared from the highest level down, and no number of
// violations at one level outweighs a single one at a higher level. (The
// paper's symbolic weights; kiwi folds them into one number instead.)
//
// Every choice the simplex makes (entering and leaving symbols, the order in
// which infeasible rows are repaired) breaks ties by the symbols' creation
// order, so the same sequence of calls always gives the same solution, and
// Bland's rule keeps the simplex from cycling.

/// An unknown of a linear system. Two variables are the same only if they
/// are the same object; the name is for diagnostics.
final class _LayoutVariable {
    let name: String
    init(_ name: String = "") { self.name = name }
}

/// A sum of variables times coefficients, plus a constant.
///
/// It is built with methods rather than operators: operator overloads on
/// these types would join every `+` the module type-checks.
struct _LayoutExpression {
    var terms: [(variable: _LayoutVariable, coefficient: Double)]
    var constant: Double

    init(constant: Double = 0) {
        terms = []
        self.constant = constant
    }

    init(_ variable: _LayoutVariable, times coefficient: Double = 1, plus constant: Double = 0) {
        terms = [(variable, coefficient)]
        self.constant = constant
    }

    /// This plus `factor` times `other`.
    func plus(_ other: _LayoutExpression, times factor: Double = 1) -> _LayoutExpression {
        var result = self
        result.terms += other.terms.map { ($0.variable, $0.coefficient * factor) }
        result.constant += other.constant * factor
        return result
    }

    /// This plus `factor` times `variable`.
    func plus(_ variable: _LayoutVariable, times factor: Double = 1) -> _LayoutExpression {
        var result = self
        result.terms.append((variable, factor))
        return result
    }

    func plus(_ value: Double) -> _LayoutExpression {
        var result = self
        result.constant += value
        return result
    }

    func scaled(by factor: Double) -> _LayoutExpression {
        var result = self
        for index in result.terms.indices { result.terms[index].coefficient *= factor }
        result.constant *= factor
        return result
    }

    /// The expression with each variable once, in a fixed order, and no zero
    /// coefficients. Two expressions that mean the same are equal in this form.
    var normalized: _LayoutExpression {
        var order: [ObjectIdentifier] = []
        var sums: [ObjectIdentifier: (variable: _LayoutVariable, coefficient: Double)] = [:]
        for term in terms {
            let key = ObjectIdentifier(term.variable)
            if let existing = sums[key] {
                sums[key] = (existing.variable, existing.coefficient + term.coefficient)
            } else {
                order.append(key)
                sums[key] = term
            }
        }
        var result = _LayoutExpression(constant: constant)
        result.terms = order.compactMap { key in
            let term = sums[key]!
            return _LayoutSolver.isNearZero(term.coefficient) ? nil : term
        }
        return result
    }

    /// Whether the two have the same terms in the same order (after
    /// `normalized`), ignoring the constants.
    func hasSameTerms(as other: _LayoutExpression) -> Bool {
        guard terms.count == other.terms.count else { return false }
        for (a, b) in zip(terms, other.terms) {
            guard a.variable === b.variable, abs(a.coefficient - b.coefficient) <= 1e-9 else { return false }
        }
        return true
    }
}

/// A linear equation or inequality, `expression (relation) 0`, with a
/// strength. A required constraint has infinite strength; an optional one
/// any finite strength, and a higher strength is satisfied first.
final class _LayoutConstraint {
    enum Relation { case lessThanOrEqual, equal, greaterThanOrEqual }

    /// The terms. The constant in force is `constant`, which
    /// `_LayoutSolver.updateConstant` changes.
    let expression: _LayoutExpression
    private(set) var constant: Double
    let relation: Relation
    let strength: Double
    /// Says what the constraint stands for, in diagnostics.
    var describe: () -> String

    static let required = Double.infinity

    init(_ expression: _LayoutExpression, _ relation: Relation, strength: Double = required,
         describe: @escaping () -> String = { "a constraint" }) {
        let normal = expression.normalized
        self.expression = normal
        constant = normal.constant
        self.relation = relation
        self.strength = strength
        self.describe = describe
    }

    /// `lhs (relation) rhs`.
    convenience init(_ lhs: _LayoutExpression, _ relation: Relation, _ rhs: _LayoutExpression,
                     strength: Double = required, describe: @escaping () -> String = { "a constraint" }) {
        self.init(lhs.plus(rhs, times: -1), relation, strength: strength, describe: describe)
    }

    var isRequired: Bool { strength == _LayoutConstraint.required }

    fileprivate func setConstant(_ value: Double) { constant = value }
}

/// Solves a growing and shrinking set of linear constraints.
final class _LayoutSolver {
    /// A required constraint that cannot be satisfied together with the
    /// required constraints already in the solver. The solver is as it was
    /// before the attempt.
    struct Unsatisfiable: Error {
        let constraint: _LayoutConstraint
        /// Required constraints that the failed one conflicts with, as far as
        /// the tableau shows them.
        let conflicting: [_LayoutConstraint]
    }

    static func isNearZero(_ value: Double) -> Bool { abs(value) < 1e-8 }

    private struct Tag {
        var marker: _Symbol
        var other: _Symbol?
        /// The marker's coefficient in the constraint's row as made, before
        /// any change of sign: `expression + constant + markerCoefficient * marker ... = 0`.
        var markerCoefficient: Double
    }

    private var constraints: [ObjectIdentifier: (constraint: _LayoutConstraint, tag: Tag)] = [:]
    private var markerOwners: [Int: _LayoutConstraint] = [:]
    private var rows: [_Symbol: _Row] = [:]
    private var variables: [ObjectIdentifier: (variable: _LayoutVariable, symbol: _Symbol, uses: Int)] = [:]
    private var edits: [ObjectIdentifier: _LayoutConstraint] = [:]
    private var objective = _ObjectiveRow()
    private var artificial: _ObjectiveRow?
    private var infeasible: Set<_Symbol> = []
    private var nextID = 1

    init() {}

    // MARK: Constraints

    func contains(_ constraint: _LayoutConstraint) -> Bool { constraints[ObjectIdentifier(constraint)] != nil }

    var constraintCount: Int { constraints.count }

    /// Adds a constraint and solves again. Throws `Unsatisfiable`, leaving
    /// the solver unchanged, when a required constraint cannot be met.
    func addConstraint(_ constraint: _LayoutConstraint) throws {
        let key = ObjectIdentifier(constraint)
        precondition(constraints[key] == nil, "the constraint is already in the solver")
        retainVariables(of: constraint)
        var (row, tag) = makeRow(for: constraint)
        var subject = chooseSubject(row, tag)
        if subject == nil, row.cells.allSatisfy({ $0.symbol.kind == .dummy }) {
            if !_LayoutSolver.isNearZero(row.constant) {
                // A required equality that contradicts other required
                // equalities: the dummies left in its row are theirs.
                let conflicting = row.cells.compactMap { markerOwners[$0.symbol.id] }
                releaseVariables(of: constraint)
                throw Unsatisfiable(constraint: constraint, conflicting: conflicting)
            }
            subject = tag.marker
        }
        if let subject {
            row.solve(for: subject)
            substitute(subject, row)
            rows[subject] = row
        } else {
            let conflicting = addWithArtificialVariable(row)
            if let conflicting {
                optimize()
                releaseVariables(of: constraint)
                throw Unsatisfiable(constraint: constraint, conflicting: conflicting)
            }
        }
        constraints[key] = (constraint, tag)
        markerOwners[tag.marker.id] = constraint
        if let other = tag.other { markerOwners[other.id] = constraint }
        optimize()
    }

    /// Removes a constraint and solves again. A constraint the solver does
    /// not hold is ignored.
    func removeConstraint(_ constraint: _LayoutConstraint) {
        guard let tag = constraints.removeValue(forKey: ObjectIdentifier(constraint))?.tag else { return }
        markerOwners[tag.marker.id] = nil
        if let other = tag.other { markerOwners[other.id] = nil }
        // The errors leave the objective before any pivot, or the
        // substitutions would carry them back in.
        if !constraint.isRequired {
            let weight = _Weight(level: constraint.strength, value: 1)
            for symbol in [tag.marker, tag.other].compactMap({ $0 }) where symbol.kind == .error {
                if let row = rows[symbol] {
                    objective.insert(row, weight.scaled(by: -1))
                } else {
                    objective.insert(symbol, weight.scaled(by: -1))
                }
            }
        }
        if rows.removeValue(forKey: tag.marker) == nil, let leaving = markerLeavingRow(tag.marker) {
            var row = rows.removeValue(forKey: leaving)!
            row.solve(for: leaving, tag.marker)
            substitute(tag.marker, row)
        }
        optimize()
        releaseVariables(of: constraint)
    }

    /// Changes the constant of a constraint the solver holds and solves
    /// again. An optional constraint is moved in place; a required one is
    /// taken out and put back, and if it then cannot be met it is left out
    /// and `Unsatisfiable` is thrown.
    func updateConstant(of constraint: _LayoutConstraint, to newConstant: Double) throws {
        guard let tag = constraints[ObjectIdentifier(constraint)]?.tag else {
            constraint.setConstant(newConstant)
            return
        }
        let delta = newConstant - constraint.constant
        guard delta != 0 else { return }
        if constraint.isRequired {
            removeConstraint(constraint)
            constraint.setConstant(newConstant)
            try addConstraint(constraint)
            return
        }
        constraint.setConstant(newConstant)
        // The row was made as `expression + constant + k * marker + ... = 0`.
        // A new constant is the old one with `marker` shifted by delta / k.
        let shift = delta / tag.markerCoefficient
        if rows[tag.marker] != nil {
            if rows[tag.marker]!.add(-shift) < 0 { infeasible.insert(tag.marker) }
        } else {
            for index in rows.indices {
                let coefficient = rows.values[index].coefficient(for: tag.marker)
                guard coefficient != 0 else { continue }
                let symbol = rows.keys[index]
                if rows.values[index].add(coefficient * shift) < 0, symbol.kind != .external {
                    infeasible.insert(symbol)
                }
            }
        }
        dualOptimize()
    }

    // MARK: Edit variables

    /// Makes `variable` one whose value can be suggested, at an optional
    /// strength.
    func addEditVariable(_ variable: _LayoutVariable, strength: Double) {
        precondition(strength != _LayoutConstraint.required, "an edit variable cannot be required")
        precondition(edits[ObjectIdentifier(variable)] == nil, "the variable is already being edited")
        let constraint = _LayoutConstraint(_LayoutExpression(variable), .equal, strength: strength) {
            "the suggested value of \(variable.name)"
        }
        // An optional constraint always has a row.
        try! addConstraint(constraint)
        edits[ObjectIdentifier(variable)] = constraint
    }

    func removeEditVariable(_ variable: _LayoutVariable) {
        guard let constraint = edits.removeValue(forKey: ObjectIdentifier(variable)) else { return }
        removeConstraint(constraint)
    }

    func hasEditVariable(_ variable: _LayoutVariable) -> Bool { edits[ObjectIdentifier(variable)] != nil }

    /// Asks for `value` for an edit variable, as strongly as it was added.
    func suggestValue(_ value: Double, for variable: _LayoutVariable) {
        guard let constraint = edits[ObjectIdentifier(variable)] else {
            preconditionFailure("\(variable.name) is not an edit variable")
        }
        // The constraint is `variable - value == 0`.
        try! updateConstant(of: constraint, to: -value)
    }

    // MARK: Values

    /// The variable's value in the current solution. A variable no
    /// constraint mentions is 0.
    func value(of variable: _LayoutVariable) -> Double {
        guard let entry = variables[ObjectIdentifier(variable)], let row = rows[entry.symbol] else { return 0 }
        return row.constant
    }

    /// The value of an expression in the current solution.
    func value(of expression: _LayoutExpression) -> Double {
        expression.terms.reduce(expression.constant) { $0 + $1.coefficient * value(of: $1.variable) }
    }

    // MARK: Variables

    private func retainVariables(of constraint: _LayoutConstraint) {
        for term in constraint.expression.terms {
            let key = ObjectIdentifier(term.variable)
            if let entry = variables[key] {
                variables[key] = (entry.variable, entry.symbol, entry.uses + 1)
            } else {
                variables[key] = (term.variable, makeSymbol(.external), 1)
            }
        }
    }

    /// A variable that no constraint mentions any more leaves the tableau:
    /// it is free, so dropping its row, or setting it to zero where it is a
    /// parameter, changes nothing else.
    private func releaseVariables(of constraint: _LayoutConstraint) {
        for term in constraint.expression.terms {
            let key = ObjectIdentifier(term.variable)
            guard let entry = variables[key] else { continue }
            if entry.uses > 1 {
                variables[key] = (entry.variable, entry.symbol, entry.uses - 1)
                continue
            }
            variables[key] = nil
            if rows.removeValue(forKey: entry.symbol) == nil {
                for index in rows.indices { rows.values[index].remove(entry.symbol) }
                objective.remove(entry.symbol)
            }
        }
    }

    private func makeSymbol(_ kind: _Symbol.Kind) -> _Symbol {
        defer { nextID += 1 }
        return _Symbol(id: nextID, kind: kind)
    }

    // MARK: The simplex

    /// The constraint as a row in terms of the current parameters, with its
    /// slack, error or dummy symbols, and its errors in the objective.
    private func makeRow(for constraint: _LayoutConstraint) -> (_Row, Tag) {
        var row = _Row(constant: constraint.constant)
        for term in constraint.expression.terms {
            let symbol = variables[ObjectIdentifier(term.variable)]!.symbol
            if let basic = rows[symbol] {
                row.insert(basic, term.coefficient)
            } else {
                row.insert(symbol, term.coefficient)
            }
        }
        let tag: Tag
        let weight = _Weight(level: constraint.strength, value: 1)
        switch constraint.relation {
        case .lessThanOrEqual, .greaterThanOrEqual:
            let coefficient: Double = constraint.relation == .lessThanOrEqual ? 1 : -1
            let slack = makeSymbol(.slack)
            row.insert(slack, coefficient)
            if constraint.isRequired {
                tag = Tag(marker: slack, other: nil, markerCoefficient: coefficient)
            } else {
                let error = makeSymbol(.error)
                row.insert(error, -coefficient)
                objective.insert(error, weight)
                tag = Tag(marker: slack, other: error, markerCoefficient: coefficient)
            }
        case .equal:
            if constraint.isRequired {
                let dummy = makeSymbol(.dummy)
                row.insert(dummy, 1)
                tag = Tag(marker: dummy, other: nil, markerCoefficient: 1)
            } else {
                let plus = makeSymbol(.error)
                let minus = makeSymbol(.error)
                row.insert(plus, -1)
                row.insert(minus, 1)
                objective.insert(plus, weight)
                objective.insert(minus, weight)
                tag = Tag(marker: plus, other: minus, markerCoefficient: -1)
            }
        }
        if row.constant < 0 { row.reverseSign() }
        return (row, tag)
    }

    /// The symbol to make basic for a new row: an external one if there is
    /// one, else the constraint's own slack or error if it can be.
    private func chooseSubject(_ row: _Row, _ tag: Tag) -> _Symbol? {
        if let external = row.cells.first(where: { $0.symbol.kind == .external }) { return external.symbol }
        for symbol in [tag.marker, tag.other].compactMap({ $0 }) where symbol.kind == .slack || symbol.kind == .error {
            if row.coefficient(for: symbol) < 0 { return symbol }
        }
        return nil
    }

    /// Adds a row that has no obvious subject by minimizing an artificial
    /// variable equal to it. Returns nil on success, or the required
    /// constraints in the way, with the tableau as it was, on failure.
    private func addWithArtificialVariable(_ row: _Row) -> [_LayoutConstraint]? {
        let art = makeSymbol(.slack)
        rows[art] = row
        artificial = _ObjectiveRow(row, level: 0)
        optimize(artificial: true)
        let success = _LayoutSolver.isNearZero(artificial!.constant.leading)
        let certificate = artificial!
        artificial = nil
        if !success {
            // The artificial variable stays positive: the row cannot be met.
            // The variable is defined by its row alone, so dropping that row
            // leaves the tableau saying what it said before. The required
            // markers left in the artificial objective are the constraints
            // that keep it positive.
            if rows.removeValue(forKey: art) == nil, let leaving = markerLeavingRow(art) {
                var row = rows.removeValue(forKey: leaving)!
                row.solve(for: leaving, art)
                substitute(art, row)
            }
            return certificate.cells.compactMap { cell in
                switch cell.symbol.kind {
                case .dummy, .slack: return markerOwners[cell.symbol.id].flatMap { $0.isRequired ? $0 : nil }
                case .error, .external: return nil
                }
            }
        }
        if var artRow = rows.removeValue(forKey: art) {
            if artRow.cells.isEmpty { return nil }
            let entering = artRow.cells.first(where: { $0.symbol.kind == .slack || $0.symbol.kind == .error })
                ?? artRow.cells.first(where: { $0.symbol.kind == .external })
            if let entering {
                artRow.solve(for: art, entering.symbol)
                substitute(entering.symbol, artRow)
                rows[entering.symbol] = artRow
            }
            // A row of dummies alone is zero whatever happens: nothing to keep.
        }
        for index in rows.indices { rows.values[index].remove(art) }
        objective.remove(art)
        return nil
    }

    /// Replaces `symbol` by `row` everywhere, and notes rows that became
    /// infeasible.
    private func substitute(_ symbol: _Symbol, _ row: _Row) {
        for index in rows.indices {
            rows.values[index].substitute(symbol, row)
            let basic = rows.keys[index]
            if basic.kind != .external, rows.values[index].constant < 0 { infeasible.insert(basic) }
        }
        objective.substitute(symbol, row)
        artificial?.substitute(symbol, row)
    }

    /// The primal simplex on the objective (or the artificial objective).
    private func optimize(artificial useArtificial: Bool = false) {
        func enteringSymbol(_ target: _ObjectiveRow) -> _Symbol? {
            target.cells.first(where: { $0.symbol.kind != .dummy && $0.weight.isNegative })?.symbol
        }
        while true {
            guard let entering = useArtificial ? enteringSymbol(artificial!) : enteringSymbol(objective) else { return }
            guard let leaving = leavingRow(for: entering) else {
                // Cannot happen with a sum of non-negative errors; stop at a
                // feasible solution rather than loop.
                return
            }
            var row = rows.removeValue(forKey: leaving)!
            row.solve(for: leaving, entering)
            substitute(entering, row)
            rows[entering] = row
        }
    }

    /// The restricted row that limits how far `entering` can grow.
    private func leavingRow(for entering: _Symbol) -> _Symbol? {
        var best: (symbol: _Symbol, ratio: Double)?
        for (symbol, row) in rows where symbol.kind != .external {
            let coefficient = row.coefficient(for: entering)
            guard coefficient < 0 else { continue }
            let ratio = -row.constant / coefficient
            if let current = best, ratio > current.ratio || (ratio == current.ratio && symbol.id > current.symbol.id) {
                continue
            }
            best = (symbol, ratio)
        }
        return best?.symbol
    }

    /// The row to pivot on to make a constraint's marker basic before the
    /// constraint is removed.
    private func markerLeavingRow(_ marker: _Symbol) -> _Symbol? {
        var negative: (symbol: _Symbol, ratio: Double)?
        var positive: (symbol: _Symbol, ratio: Double)?
        var external: _Symbol?
        func better(_ candidate: (symbol: _Symbol, ratio: Double), _ current: (symbol: _Symbol, ratio: Double)?) -> Bool {
            guard let current else { return true }
            return candidate.ratio < current.ratio || (candidate.ratio == current.ratio && candidate.symbol.id < current.symbol.id)
        }
        for (symbol, row) in rows {
            let coefficient = row.coefficient(for: marker)
            guard coefficient != 0 else { continue }
            if symbol.kind == .external {
                if external == nil || symbol.id < external!.id { external = symbol }
            } else if coefficient < 0 {
                let candidate = (symbol, -row.constant / coefficient)
                if better(candidate, negative) { negative = candidate }
            } else {
                let candidate = (symbol, row.constant / coefficient)
                if better(candidate, positive) { positive = candidate }
            }
        }
        return negative?.symbol ?? positive?.symbol ?? external
    }

    /// The dual simplex: repairs rows whose constants went negative after a
    /// constant changed, keeping the objective optimal.
    private func dualOptimize() {
        while let leaving = infeasible.min(by: { $0.id < $1.id }) {
            infeasible.remove(leaving)
            guard var row = rows[leaving], row.constant < 0, !_LayoutSolver.isNearZero(row.constant) else { continue }
            var entering: (symbol: _Symbol, ratio: _Weight)?
            for cell in row.cells where cell.coefficient > 0 && cell.symbol.kind != .dummy {
                let ratio = objective.weight(for: cell.symbol).scaled(by: 1 / cell.coefficient)
                if entering == nil || ratio.isLess(than: entering!.ratio) { entering = (cell.symbol, ratio) }
            }
            // An optional constraint can always give way; nothing else is
            // moved this way.
            guard let entering else { continue }
            rows.removeValue(forKey: leaving)
            row.solve(for: leaving, entering.symbol)
            substitute(entering.symbol, row)
            rows[entering.symbol] = row
        }
    }
}

// MARK: - The tableau's parts

/// A symbol of the tableau: a variable, or a slack, error or dummy that a
/// constraint brought. Slacks and errors are never negative; dummies are
/// always zero.
struct _Symbol: Hashable {
    enum Kind { case external, slack, error, dummy }
    let id: Int
    let kind: Kind

    static func == (lhs: _Symbol, rhs: _Symbol) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// `basic = constant + Σ coefficient × symbol`, with the cells in symbol
/// order.
struct _Row {
    struct Cell {
        var symbol: _Symbol
        var coefficient: Double
    }

    var constant: Double
    var cells: [Cell] = []

    init(constant: Double) { self.constant = constant }

    private func index(of symbol: _Symbol) -> (found: Bool, index: Int) {
        var low = 0
        var high = cells.count
        while low < high {
            let middle = (low + high) / 2
            let id = cells[middle].symbol.id
            if id == symbol.id { return (true, middle) }
            if id < symbol.id { low = middle + 1 } else { high = middle }
        }
        return (false, low)
    }

    func coefficient(for symbol: _Symbol) -> Double {
        let (found, index) = index(of: symbol)
        return found ? cells[index].coefficient : 0
    }

    @discardableResult
    mutating func add(_ value: Double) -> Double {
        constant += value
        return constant
    }

    mutating func insert(_ symbol: _Symbol, _ coefficient: Double) {
        let (found, index) = index(of: symbol)
        if found {
            let sum = cells[index].coefficient + coefficient
            if _LayoutSolver.isNearZero(sum) { cells.remove(at: index) } else { cells[index].coefficient = sum }
        } else if !_LayoutSolver.isNearZero(coefficient) {
            cells.insert(Cell(symbol: symbol, coefficient: coefficient), at: index)
        }
    }

    /// Adds `coefficient` times `other`.
    mutating func insert(_ other: _Row, _ coefficient: Double) {
        constant += other.constant * coefficient
        var merged: [Cell] = []
        merged.reserveCapacity(cells.count + other.cells.count)
        var i = 0
        var j = 0
        while i < cells.count || j < other.cells.count {
            if j == other.cells.count || (i < cells.count && cells[i].symbol.id < other.cells[j].symbol.id) {
                merged.append(cells[i])
                i += 1
            } else if i == cells.count || other.cells[j].symbol.id < cells[i].symbol.id {
                let value = other.cells[j].coefficient * coefficient
                if !_LayoutSolver.isNearZero(value) { merged.append(Cell(symbol: other.cells[j].symbol, coefficient: value)) }
                j += 1
            } else {
                let value = cells[i].coefficient + other.cells[j].coefficient * coefficient
                if !_LayoutSolver.isNearZero(value) { merged.append(Cell(symbol: cells[i].symbol, coefficient: value)) }
                i += 1
                j += 1
            }
        }
        cells = merged
    }

    mutating func remove(_ symbol: _Symbol) {
        let (found, index) = index(of: symbol)
        if found { cells.remove(at: index) }
    }

    mutating func reverseSign() {
        constant = -constant
        for index in cells.indices { cells[index].coefficient = -cells[index].coefficient }
    }

    /// Turns `0 = constant + ... + c × symbol + ...` into
    /// `symbol = -(constant + ...) / c`.
    mutating func solve(for symbol: _Symbol) {
        let (found, index) = index(of: symbol)
        precondition(found, "the symbol is not in the row")
        let factor = -1 / cells[index].coefficient
        cells.remove(at: index)
        constant *= factor
        for index in cells.indices { cells[index].coefficient *= factor }
    }

    /// Turns `lhs = ... + c × rhs + ...` into `rhs = ...`.
    mutating func solve(for lhs: _Symbol, _ rhs: _Symbol) {
        insert(lhs, -1)
        solve(for: rhs)
    }

    mutating func substitute(_ symbol: _Symbol, _ row: _Row) {
        let (found, index) = index(of: symbol)
        guard found else { return }
        let coefficient = cells[index].coefficient
        cells.remove(at: index)
        insert(row, coefficient)
    }
}

/// A weight with one component per priority level, compared from the
/// highest level down. Components that are zero are left out.
struct _Weight {
    /// Levels in descending order.
    var parts: [(level: Double, value: Double)] = []

    static let zero = _Weight()

    init() {}

    init(level: Double, value: Double) {
        if !_LayoutSolver.isNearZero(value) { parts = [(level, value)] }
    }

    /// The value at the highest level, or zero.
    var leading: Double { parts.first?.value ?? 0 }

    var isNegative: Bool { leading < 0 }

    func scaled(by factor: Double) -> _Weight {
        var result = _Weight()
        result.parts = parts.compactMap { part in
            let value = part.value * factor
            return _LayoutSolver.isNearZero(value) ? nil : (part.level, value)
        }
        return result
    }

    /// Adds `factor` times `other`.
    mutating func add(_ other: _Weight, times factor: Double = 1) {
        guard !other.parts.isEmpty, factor != 0 else { return }
        var merged: [(level: Double, value: Double)] = []
        var i = 0
        var j = 0
        while i < parts.count || j < other.parts.count {
            if j == other.parts.count || (i < parts.count && parts[i].level > other.parts[j].level) {
                merged.append(parts[i])
                i += 1
            } else if i == parts.count || other.parts[j].level > parts[i].level {
                let value = other.parts[j].value * factor
                if !_LayoutSolver.isNearZero(value) { merged.append((other.parts[j].level, value)) }
                j += 1
            } else {
                let value = parts[i].value + other.parts[j].value * factor
                if !_LayoutSolver.isNearZero(value) { merged.append((parts[i].level, value)) }
                i += 1
                j += 1
            }
        }
        parts = merged
    }

    var isZero: Bool { parts.isEmpty }

    /// Whether this is lexicographically smaller than `other`.
    func isLess(than other: _Weight) -> Bool {
        var difference = self
        difference.add(other, times: -1)
        return difference.isNegative
    }
}

/// The objective: `constant + Σ weight × symbol`, to be minimized, with the
/// cells in symbol order.
struct _ObjectiveRow {
    struct Cell {
        var symbol: _Symbol
        var weight: _Weight
    }

    var constant = _Weight.zero
    var cells: [Cell] = []

    init() {}

    /// A row as an objective at one level.
    init(_ row: _Row, level: Double) {
        constant = _Weight(level: level, value: row.constant)
        cells = row.cells.map { Cell(symbol: $0.symbol, weight: _Weight(level: level, value: $0.coefficient)) }
    }

    private func index(of symbol: _Symbol) -> (found: Bool, index: Int) {
        var low = 0
        var high = cells.count
        while low < high {
            let middle = (low + high) / 2
            let id = cells[middle].symbol.id
            if id == symbol.id { return (true, middle) }
            if id < symbol.id { low = middle + 1 } else { high = middle }
        }
        return (false, low)
    }

    func weight(for symbol: _Symbol) -> _Weight {
        let (found, index) = index(of: symbol)
        return found ? cells[index].weight : .zero
    }

    mutating func insert(_ symbol: _Symbol, _ weight: _Weight) {
        let (found, index) = index(of: symbol)
        if found {
            cells[index].weight.add(weight)
            if cells[index].weight.isZero { cells.remove(at: index) }
        } else if !weight.isZero {
            cells.insert(Cell(symbol: symbol, weight: weight), at: index)
        }
    }

    /// Adds `weight` times `row`.
    mutating func insert(_ row: _Row, _ weight: _Weight) {
        constant.add(weight, times: row.constant)
        for cell in row.cells { insert(cell.symbol, weight.scaled(by: cell.coefficient)) }
    }

    mutating func remove(_ symbol: _Symbol) {
        let (found, index) = index(of: symbol)
        if found { cells.remove(at: index) }
    }

    mutating func substitute(_ symbol: _Symbol, _ row: _Row) {
        let (found, index) = index(of: symbol)
        guard found else { return }
        let weight = cells[index].weight
        cells.remove(at: index)
        insert(row, weight)
    }
}
