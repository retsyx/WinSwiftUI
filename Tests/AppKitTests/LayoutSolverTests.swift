@testable import WSUAppKit
import XCTest

// The constraint solver alone, without views: systems with known solutions,
// priorities, edits, removal and required conflicts.

private func v(_ name: String) -> _LayoutVariable { _LayoutVariable(name) }

/// `lhs (relation) rhs` at `strength`.
private func constraint(
    _ lhs: _LayoutExpression, _ relation: _LayoutConstraint.Relation, _ rhs: _LayoutExpression,
    _ strength: Double = _LayoutConstraint.required
) -> _LayoutConstraint {
    _LayoutConstraint(lhs, relation, rhs, strength: strength)
}

private func e(_ variable: _LayoutVariable, _ coefficient: Double = 1) -> _LayoutExpression {
    _LayoutExpression(variable, times: coefficient)
}

private func c(_ value: Double) -> _LayoutExpression { _LayoutExpression(constant: value) }

final class LayoutSolverTests: XCTestCase {
    func testEqualitiesWithOneSolution() throws {
        let solver = _LayoutSolver()
        let x = v("x"), y = v("y")
        // x + y = 10, x - y = 2.
        try solver.addConstraint(constraint(e(x).plus(y), .equal, c(10)))
        try solver.addConstraint(constraint(e(x).plus(y, times: -1), .equal, c(2)))
        XCTAssertEqual(solver.value(of: x), 6)
        XCTAssertEqual(solver.value(of: y), 4)
    }

    func testInequalitiesBoundOptionalConstraints() throws {
        let solver = _LayoutSolver()
        let x = v("x")
        try solver.addConstraint(constraint(e(x), .greaterThanOrEqual, c(10)))
        try solver.addConstraint(constraint(e(x), .lessThanOrEqual, c(100)))
        let pull = constraint(e(x), .equal, c(5), 250)
        try solver.addConstraint(pull)
        XCTAssertEqual(solver.value(of: x), 10, "an optional constraint that cannot be met comes as close as it can")
        solver.removeConstraint(pull)
        try solver.addConstraint(constraint(e(x), .equal, c(200), 250))
        XCTAssertEqual(solver.value(of: x), 100)
    }

    /// A row of three boxes in a 300-point container: margins of 10, gaps of
    /// 5, equal widths.
    func testARowOfEqualBoxes() throws {
        let solver = _LayoutSolver()
        let left = (0..<3).map { v("left\($0)") }
        let width = (0..<3).map { v("width\($0)") }
        try solver.addConstraint(constraint(e(left[0]), .equal, c(10)))
        for index in 0..<2 {
            try solver.addConstraint(constraint(e(left[index + 1]), .equal, e(left[index]).plus(width[index]).plus(5)))
            try solver.addConstraint(constraint(e(width[index + 1]), .equal, e(width[index])))
        }
        try solver.addConstraint(constraint(e(left[2]).plus(width[2]), .equal, c(290)))
        XCTAssertEqual(left.map { solver.value(of: $0) }, [10, 105, 200])
        XCTAssertEqual(width.map { solver.value(of: $0) }, [90, 90, 90])
    }

    /// Priorities are lexicographic: no number of violations at one level
    /// outweighs one at a higher level.
    func testHigherPriorityWinsWhateverTheNumberOfLowerOnes() throws {
        let solver = _LayoutSolver()
        let x = v("x")
        try solver.addConstraint(constraint(e(x), .equal, c(10), 300))
        for _ in 0..<5 { try solver.addConstraint(constraint(e(x), .equal, c(20), 250)) }
        XCTAssertEqual(solver.value(of: x), 10)

        // At one level, the errors add up.
        let other = _LayoutSolver()
        let y = v("y")
        try other.addConstraint(constraint(e(y), .equal, c(10), 250))
        try other.addConstraint(constraint(e(y), .equal, c(20), 250))
        try other.addConstraint(constraint(e(y), .equal, c(20), 250))
        XCTAssertEqual(other.value(of: y), 20)
    }

    /// Content hugging and compression resistance, as Auto Layout makes them
    /// of an intrinsic width of 50.
    func testHuggingAndCompressionResistance() throws {
        let solver = _LayoutSolver()
        let width = v("width")
        try solver.addConstraint(constraint(e(width), .lessThanOrEqual, c(50), 250))
        try solver.addConstraint(constraint(e(width), .greaterThanOrEqual, c(50), 750))
        XCTAssertEqual(solver.value(of: width), 50)

        // A stronger pull stretches it past the hugging priority...
        let stretch = constraint(e(width), .equal, c(80), 500)
        try solver.addConstraint(stretch)
        XCTAssertEqual(solver.value(of: width), 80)
        solver.removeConstraint(stretch)
        // ...but a weaker squeeze does not beat compression resistance.
        try solver.addConstraint(constraint(e(width), .equal, c(30), 500))
        XCTAssertEqual(solver.value(of: width), 50)
    }

    func testEditVariables() throws {
        let solver = _LayoutSolver()
        let x = v("x"), y = v("y")
        try solver.addConstraint(constraint(e(y), .equal, e(x, 2).plus(1)))
        try solver.addConstraint(constraint(e(x), .lessThanOrEqual, c(20)))
        solver.addEditVariable(x, strength: 500)
        XCTAssertTrue(solver.hasEditVariable(x))
        solver.suggestValue(7, for: x)
        XCTAssertEqual(solver.value(of: x), 7)
        XCTAssertEqual(solver.value(of: y), 15)
        solver.suggestValue(30, for: x)
        XCTAssertEqual(solver.value(of: x), 20, "a required constraint holds the suggestion back")
        solver.suggestValue(-4, for: x)
        XCTAssertEqual(solver.value(of: x), -4)
        XCTAssertEqual(solver.value(of: y), -7)
        solver.removeEditVariable(x)
        XCTAssertFalse(solver.hasEditVariable(x))
        try solver.addConstraint(constraint(e(x), .equal, c(3)))
        XCTAssertEqual(solver.value(of: y), 7)
    }

    func testChangingConstants() throws {
        let solver = _LayoutSolver()
        let x = v("x"), y = v("y")
        let required = constraint(e(x), .equal, c(10))
        let optional = constraint(e(y), .equal, e(x).plus(5), 500)
        let ceiling = constraint(e(y), .lessThanOrEqual, c(100))
        try solver.addConstraint(required)
        try solver.addConstraint(optional)
        try solver.addConstraint(ceiling)
        XCTAssertEqual(solver.value(of: y), 15)

        // `y - x - 5 == 0` becomes `y - x - 40 == 0`.
        try solver.updateConstant(of: optional, to: -40)
        XCTAssertEqual(solver.value(of: y), 50)
        try solver.updateConstant(of: optional, to: -400)
        XCTAssertEqual(solver.value(of: y), 100, "the required ceiling still holds")
        try solver.updateConstant(of: required, to: -30)
        XCTAssertEqual(solver.value(of: x), 30)
        try solver.updateConstant(of: optional, to: -5)
        XCTAssertEqual(solver.value(of: y), 35)
    }

    func testRemovingConstraints() throws {
        let solver = _LayoutSolver()
        let x = v("x"), y = v("y")
        let first = constraint(e(x), .equal, c(10))
        let link = constraint(e(y), .equal, e(x).plus(1))
        try solver.addConstraint(first)
        try solver.addConstraint(link)
        try solver.addConstraint(constraint(e(y), .lessThanOrEqual, c(50), 750))
        XCTAssertEqual(solver.value(of: y), 11)
        solver.removeConstraint(first)
        try solver.addConstraint(constraint(e(x), .equal, c(70)))
        XCTAssertEqual(solver.value(of: y), 71, "the optional ceiling gives way to required constraints")
        solver.removeConstraint(link)
        XCTAssertEqual(solver.value(of: x), 70)
        XCTAssertEqual(solver.constraintCount, 2)
        // Removing what is not there is ignored.
        solver.removeConstraint(link)
        XCTAssertEqual(solver.constraintCount, 2)
    }

    func testARequiredEqualityConflict() throws {
        let solver = _LayoutSolver()
        let x = v("x"), y = v("y")
        let first = constraint(e(x), .equal, c(10))
        let second = constraint(e(y), .equal, e(x).plus(5))
        try solver.addConstraint(first)
        try solver.addConstraint(second)
        let conflicting = constraint(e(y), .equal, c(40))
        XCTAssertThrowsError(try solver.addConstraint(conflicting)) { error in
            guard let error = error as? _LayoutSolver.Unsatisfiable else { return XCTFail("\(error)") }
            XCTAssertTrue(error.constraint === conflicting)
            XCTAssertEqual(Set(error.conflicting.map(ObjectIdentifier.init)),
                           Set([first, second].map(ObjectIdentifier.init)))
        }
        XCTAssertFalse(solver.contains(conflicting))
        XCTAssertEqual(solver.value(of: y), 15, "the solver is as it was")

        // The failed constraint can go in as an optional one.
        try solver.addConstraint(constraint(e(y), .equal, c(40), 999))
        XCTAssertEqual(solver.value(of: y), 15)
        solver.removeConstraint(first)
        XCTAssertEqual(solver.value(of: y), 40)
    }

    func testARequiredInequalityConflict() throws {
        let solver = _LayoutSolver()
        let x = v("x"), width = v("width")
        let floor = constraint(e(width), .greaterThanOrEqual, c(100))
        let edge = constraint(e(x).plus(width), .lessThanOrEqual, c(80))
        try solver.addConstraint(constraint(e(x), .equal, c(0)))
        try solver.addConstraint(floor)
        try solver.addConstraint(constraint(e(width), .equal, c(120), 250))
        XCTAssertEqual(solver.value(of: width), 120)
        XCTAssertThrowsError(try solver.addConstraint(edge)) { error in
            guard let error = error as? _LayoutSolver.Unsatisfiable else { return XCTFail("\(error)") }
            XCTAssertTrue(error.conflicting.contains { $0 === floor })
        }
        XCTAssertEqual(solver.value(of: width), 120, "the solver is as it was")
        // And it still works.
        solver.removeConstraint(floor)
        try solver.addConstraint(edge)
        XCTAssertEqual(solver.value(of: width), 80)
    }

    /// The same calls give the same solution, even where the system leaves
    /// a choice.
    func testAmbiguousSystemsAreSolvedTheSameWayEachTime() throws {
        func solve() throws -> [Double] {
            let solver = _LayoutSolver()
            let a = v("a"), b = v("b"), d = v("d")
            try solver.addConstraint(constraint(e(a).plus(b), .equal, c(10)))
            try solver.addConstraint(constraint(e(b).plus(d), .greaterThanOrEqual, c(4)))
            try solver.addConstraint(constraint(e(d), .lessThanOrEqual, c(3), 100))
            return [a, b, d].map { solver.value(of: $0) }
        }
        let first = try solve()
        for _ in 0..<5 { XCTAssertEqual(try solve(), first) }
    }

    /// Many changes in a row keep the tableau consistent.
    func testManyIncrementalChanges() throws {
        let solver = _LayoutSolver()
        let lefts = (0..<20).map { v("left\($0)") }
        let widths = (0..<20).map { v("width\($0)") }
        var links: [_LayoutConstraint] = []
        try solver.addConstraint(constraint(e(lefts[0]), .equal, c(0)))
        for index in 0..<20 {
            try solver.addConstraint(constraint(e(widths[index]), .greaterThanOrEqual, c(10)))
            try solver.addConstraint(constraint(e(widths[index]), .equal, c(Double(10 + index)), 250))
            if index > 0 {
                let link = constraint(e(lefts[index]), .equal, e(lefts[index - 1]).plus(widths[index - 1]).plus(2))
                try solver.addConstraint(link)
                links.append(link)
            }
        }
        XCTAssertEqual(solver.value(of: lefts[19]), (0..<19).reduce(0.0) { $0 + Double(10 + $1) + 2 })
        for link in links.reversed() { solver.removeConstraint(link) }
        for (index, link) in links.enumerated() where index % 2 == 0 { try solver.addConstraint(link) }
        XCTAssertEqual(solver.value(of: lefts[1]), 12)
        XCTAssertEqual(solver.value(of: lefts[3]), solver.value(of: lefts[2]) + 12 + 2)
        XCTAssertEqual(solver.value(of: widths[5]), 15)
        XCTAssertEqual(solver.constraintCount, 1 + 40 + 10)
    }
}
