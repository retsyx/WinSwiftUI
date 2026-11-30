import Foundation
import ShimSupport

let NEGATIVE_CONTROL = true

// The layout engine: one per view tree, kept by the tree's root view (for a
// window, its frame view). It turns the tree's active constraints into a
// `_LayoutSolver`'s variables and constraints and brings them up to date
// when it is synchronized, which the layout pass does once and `layout()`
// does again whenever something changed since.
//
// Each view the engine needs has four variables: its frame, in its
// superview's coordinates, as AppKit's frame is. A layout guide has four for
// its frame in its owning view. A constraint between items in different
// superviews is written in the coordinates of their nearest common ancestor,
// adding up the frames of the views in between, so it holds wherever the two
// sit in the tree.
//
// What the engine does with a view depends on the view:
//
// - A view that takes part in Auto Layout (it does not translate its
//   autoresizing mask into constraints, and a constraint names it) is
//   placed: its frame is what the solution says, and its superview's
//   `layout()` sets it. Its intrinsic content size adds content-hugging and
//   compression-resistance constraints.
// - Any other view a constraint names, or that lies between two items, is an
//   input: its frame is given, and it is tied to its superview's size as its
//   autoresizing mask will move it, so that constraints to it hold after
//   autoresizing too. The engine never sets its frame.
// - The root view's size is given (for a window, by the window).
//
// Choices where Apple's documentation is silent:
//
// - A view that does not translate its mask but that no constraint names is
//   left where it is. AppKit would size it from its intrinsic content size
//   and place it ambiguously.
// - A constraint none of whose items the engine places is left out of the
//   solve: it could change no frame. AppKit would break it against the
//   autoresizing constraints, with a log line, when it does not hold.
// - The arranged subviews of a stack view or a split view are placed by
//   their container's own arithmetic in this layer (work package 3.13A), not
//   by constraints, and a SwiftUI representable's view by SwiftUI's layout
//   (`_elementIsPlacedByHost`), so the engine treats them as inputs.
//   Constraints inside them still place their subviews.
// - A superview's own edges, as its subviews' constraints see them, are its
//   frame's size from the origin: `0...width` and `0...height`. Its bounds
//   origin is not added (a document view pinned to its clip view's top stays
//   at the top of the document as the clip view scrolls) and a bounds scaled
//   against the frame is not taken into account.
// - Values are snapped to 1/1048576 of a point, which drops floating-point
//   noise and leaves every value a sum of the constants exactly. AppKit
//   rounds frames to the backing store's pixels instead; WinUI does its own
//   layout rounding.
// - A required constraint that conflicts with others is broken: a diagnostic
//   line names it and what it conflicts with, and it is kept at a strength
//   above every optional priority, so that it is met as closely as the
//   others allow. A constraint is broken when it is the one that cannot be
//   added, in the order: the root's size and the inputs' autoresizing, then
//   intrinsic content sizes, then constraints in the order they were
//   activated (so the one activated last, as in AppKit, whose engine adds a
//   constraint when it is activated). The autoresizing of inputs is never
//   broken.
@MainActor
final class _NSLayoutEngine {
    // MARK: Change tracking and diagnostics

    /// Counts changes that may affect any engine: constraints added, removed
    /// or changed, views needing layout (which covers views added and
    /// removed), and intrinsic sizes. An engine that has seen the current
    /// count needs no synchronizing.
    private(set) static var generation = 0

    static func noteChange() { generation &+= 1 }

    /// Where diagnostic lines go. Tests replace it.
    static var diagnose: (String) -> Void = { print($0) }

    /// The strength at which a broken required constraint is kept: above
    /// every optional priority, which are below 1000.
    static let brokenStrength: Double = 1000

    // MARK: State

    private enum Role { case root, fittingRoot, placed, input, guide }

    /// A view or layout guide the solver knows.
    private final class Item {
        weak var view: NSView?
        weak var guide: NSLayoutGuide?
        let minX: _LayoutVariable
        let minY: _LayoutVariable
        let width: _LayoutVariable
        let height: _LayoutVariable
        var role: Role
        /// The root's size, an input's autoresizing, or a fitting root's
        /// pull towards zero.
        var model: [_LayoutConstraint] = []
        var modelKey: [Double] = []
        weak var modelSuperitem: Item?
        /// Content hugging and compression resistance.
        var content: [_LayoutConstraint] = []
        var contentKey: [Double] = []
        /// The frame and the solution last reported to the superview as
        /// different.
        var reportedStale: (current: NSRect, target: NSRect)?

        init(name: String, role: Role) {
            minX = _LayoutVariable(name + ".minX")
            minY = _LayoutVariable(name + ".minY")
            width = _LayoutVariable(name + ".width")
            height = _LayoutVariable(name + ".height")
            self.role = role
        }
    }

    /// An `NSLayoutConstraint` in the solver.
    private final class Record {
        weak var constraint: NSLayoutConstraint?
        var solverConstraint: _LayoutConstraint
        var isRequired: Bool
        var isBroken = false

        init(_ constraint: NSLayoutConstraint, _ solverConstraint: _LayoutConstraint, isRequired: Bool) {
            self.constraint = constraint
            self.solverConstraint = solverConstraint
            self.isRequired = isRequired
        }
    }

    private weak var root: NSView?
    private let isFitting: Bool
    private var solver = _LayoutSolver()
    private var items: [ObjectIdentifier: Item] = [:]
    private var itemOrder: [ObjectIdentifier] = []
    private var records: [ObjectIdentifier: Record] = [:]
    private var recordOrder: [ObjectIdentifier] = []
    private var syncedGeneration = -1
    private var needsRebuild = false

    private init(root: NSView, isFitting: Bool) {
        self.root = root
        self.isFitting = isFitting
    }

    /// Whether the engine has nothing to place.
    private var isEmpty: Bool { items.isEmpty }

    // MARK: Entry points

    /// The engine of `view`'s tree, synchronized if anything changed since
    /// it last was; nil when the tree has nothing for Auto Layout to do.
    static func engine(for view: NSView) -> _NSLayoutEngine? {
        let root = view._layoutRoot
        let engine = root._autoLayout.engine ?? _NSLayoutEngine(root: root, isFitting: false)
        root._autoLayout.engine = engine
        if engine.syncedGeneration != generation { engine.synchronize() }
        return engine.isEmpty ? nil : engine
    }

    /// Synchronizes the engine of the tree whose root is `root`, whatever
    /// changed, and marks for layout the superviews of the views whose
    /// frames the solution moves. The layout pass's first step.
    static func prepare(root: NSView) {
        let engine = root._autoLayout.engine ?? _NSLayoutEngine(root: root, isFitting: false)
        root._autoLayout.engine = engine
        engine.synchronize()
    }

    /// The smallest size of `view` that meets the constraints it and its
    /// descendants hold, from a solve of its subtree alone.
    static func fittingSize(of view: NSView) -> NSSize {
        let engine = _NSLayoutEngine(root: view, isFitting: true)
        engine.synchronize()
        guard let item = engine.items[ObjectIdentifier(view)] else { return .zero }
        return NSSize(width: engine.value(item.width), height: engine.value(item.height))
    }

    /// Sets the frames of `view`'s subviews that the engine places, and of
    /// its layout guides.
    func applyFrames(toSubviewsOf view: NSView) {
        for subview in view._subviews {
            guard let item = items[ObjectIdentifier(subview)], item.role == .placed else { continue }
            subview.frame = frame(of: item)
        }
        for guide in view._autoLayout.guides {
            guard let item = items[ObjectIdentifier(guide)] else { continue }
            guide._frame = frame(of: item)
        }
    }

    /// The frame the solution gives an item, in its superview's (or its
    /// owning view's) coordinates.
    private func frame(of item: Item) -> NSRect {
        NSRect(x: value(item.minX), y: value(item.minY), width: value(item.width), height: value(item.height))
    }

    private func value(_ variable: _LayoutVariable) -> CGFloat {
        let raw = solver.value(of: variable)
        return CGFloat((raw * 1_048_576).rounded() / 1_048_576)
    }

    // MARK: Synchronizing

    private func synchronize() {
        guard let root else { return }
        let found = collect(root)
        var changed = false

        // Constraints that left go first, then items that left, so that
        // nothing in the solver refers to what is gone.
        let wanted = Set(found.constraints.map { ObjectIdentifier($0.constraint) })
        for (key, record) in records where !wanted.contains(key) {
            solver.removeConstraint(record.solverConstraint)
            records[key] = nil
            changed = true
        }
        for (key, item) in items where found.roles[key] == nil {
            for constraint in item.model + item.content { solver.removeConstraint(constraint) }
            items[key] = nil
            changed = true
        }

        // Items, with their roles. An item whose object was released while
        // another took its address is replaced.
        for key in found.order {
            let role = found.roles[key]!
            let object: AnyObject? = found.views[key] ?? found.guides[key]
            if let stale = items[key], (stale.view ?? stale.guide) !== object {
                for constraint in stale.model + stale.content { solver.removeConstraint(constraint) }
                items[key] = nil
                changed = true
            }
            if let item = items[key] {
                if item.role != role {
                    for constraint in item.model + item.content { solver.removeConstraint(constraint) }
                    item.model = []
                    item.modelKey = []
                    item.content = []
                    item.contentKey = []
                    item.role = role
                    changed = true
                }
            } else {
                let item = Item(name: found.names[key] ?? "item", role: role)
                if let view = found.views[key] { item.view = view } else { item.guide = found.guides[key] }
                items[key] = item
            }
        }

        // Models first: they are never broken.
        itemOrder = found.order
        for key in found.order where items[key] != nil {
            if updateModel(items[key]!) { changed = true }
        }
        for key in found.order where items[key] != nil {
            if updateContent(items[key]!) { changed = true }
        }

        recordOrder = found.constraints.map { ObjectIdentifier($0.constraint) }
        for entry in found.constraints {
            if updateRecord(for: entry.constraint, in: entry.space) { changed = true }
        }

        if needsRebuild {
            rebuild()
        } else if changed {
            retryBrokenConstraints()
        }
        markStaleFrames()
        // After marking, which itself counts as a change.
        syncedGeneration = _NSLayoutEngine.generation
    }

    /// What the tree asks of the engine.
    private struct Found {
        var roles: [ObjectIdentifier: Role] = [:]
        var order: [ObjectIdentifier] = []
        var views: [ObjectIdentifier: NSView] = [:]
        var guides: [ObjectIdentifier: NSLayoutGuide] = [:]
        var names: [ObjectIdentifier: String] = [:]
        /// The constraints in the solve, each with the view whose
        /// coordinates it is written in.
        var constraints: [(constraint: NSLayoutConstraint, space: NSView)] = []
    }

    private func collect(_ root: NSView) -> Found {
        // Every active constraint of the tree, in the order of the tree.
        var held: [(constraint: NSLayoutConstraint, host: NSView)] = []
        func walk(_ view: NSView) {
            // An engine kept by a view that is no longer a root is stale.
            if view !== root, !isFitting { view._autoLayout.engine = nil }
            for constraint in view.constraints { held.append((constraint, view)) }
            for subview in view._subviews { walk(subview) }
        }
        walk(root)

        // A constraint whose items are no longer inside the view holding it
        // was removed with them in AppKit; it is deactivated here.
        var valid: [(constraint: NSLayoutConstraint, first: NSView, second: NSView?)] = []
        held.sort { $0.constraint._activationOrder < $1.constraint._activationOrder }
        for (constraint, host) in held {
            guard let first = _NSLayoutEngine.view(of: constraint.firstItem), first.isDescendant(of: host) else {
                if !isFitting { constraint.isActive = false }
                continue
            }
            var second: NSView?
            if let item = constraint.secondItem {
                guard let view = _NSLayoutEngine.view(of: item), view.isDescendant(of: host) else {
                    if !isFitting { constraint.isActive = false }
                    continue
                }
                second = view
            }
            valid.append((constraint, first, second))
        }

        var named: Set<ObjectIdentifier> = []
        for entry in valid {
            if entry.constraint.firstItem is NSView { named.insert(ObjectIdentifier(entry.first)) }
            if let second = entry.second, entry.constraint.secondItem is NSView { named.insert(ObjectIdentifier(second)) }
        }
        func isPlaced(_ view: NSView) -> Bool {
            view !== root && !view.translatesAutoresizingMaskIntoConstraints
                && named.contains(ObjectIdentifier(view)) && !_NSLayoutEngine.isArrangedByItsSuperview(view)
        }
        func isFree(_ item: AnyObject?) -> Bool {
            if item is NSLayoutGuide { return true }
            guard let view = item as? NSView else { return false }
            return isPlaced(view) || (isFitting && view === root)
        }

        var found = Found()
        func add(view: NSView) {
            let key = ObjectIdentifier(view)
            guard found.roles[key] == nil else { return }
            let role: Role = view === root ? (isFitting ? .fittingRoot : .root) : (isPlaced(view) ? .placed : .input)
            found.roles[key] = role
            found.order.append(key)
            found.views[key] = view
            found.names[key] = "\(type(of: view))"
        }
        func add(guide: NSLayoutGuide) {
            let key = ObjectIdentifier(guide)
            guard found.roles[key] == nil else { return }
            found.roles[key] = .guide
            found.order.append(key)
            found.guides[key] = guide
            found.names[key] = "NSLayoutGuide"
        }
        /// Adds the views from `view` up to `space`, both included: a
        /// position is carried up through their frames.
        func addChain(from view: NSView, to space: NSView) {
            var current = view
            while current !== space, let parent = current._superview {
                add(view: current)
                current = parent
            }
            add(view: space)
        }
        if isFitting { add(view: root) }
        for (constraint, first, second) in valid where isFree(constraint.firstItem) || isFree(constraint.secondItem) {
            let space = second.flatMap { first.ancestorShared(with: $0) } ?? first
            let isPosition = constraint.firstAttribute != .width && constraint.firstAttribute != .height
            for (item, view) in [(constraint.firstItem, first), (constraint.secondItem, second)] {
                guard let view else { continue }
                if let guide = item as? NSLayoutGuide {
                    add(guide: guide)
                    if isPosition { addChain(from: view, to: space) }
                } else {
                    add(view: view)
                    if isPosition, view !== space, let parent = view._superview { addChain(from: parent, to: space) }
                }
            }
            found.constraints.append((constraint, space))
        }
        return found
    }

    /// The view an item stands for: itself, or a guide's owning view.
    static func view(of item: AnyObject?) -> NSView? {
        if let view = item as? NSView { return view }
        return (item as? NSLayoutGuide)?.owningView
    }

    /// Whether something other than constraints places `view`: its host (a
    /// SwiftUI representable's view, which SwiftUI's layout places), or a
    /// stack view or split view whose arranged view or pane it is.
    private static func isArrangedByItsSuperview(_ view: NSView) -> Bool {
        if view._elementIsPlacedByHost { return true }
        if let stack = view._superview as? NSStackView { return stack.arrangedSubviews.contains { $0 === view } }
        if let split = view._superview as? NSSplitView { return split.arrangedSubviews.contains { $0 === view } }
        return false
    }

    // MARK: Models

    /// `variable = constant + factor × of`.
    private typealias Line = (variable: _LayoutVariable, constant: Double, factor: Double, of: _LayoutVariable?)

    /// Brings an item's model up to date. Returns whether it changed.
    private func updateModel(_ item: Item) -> Bool {
        var key: [Double] = []
        var superitem: Item?
        var lines: [Line] = []
        switch item.role {
        case .root:
            guard let view = item.view else { return false }
            let size = view._frame.size
            key = [Double(size.width), Double(size.height)]
            lines = [(item.width, Double(size.width), 0, nil), (item.height, Double(size.height), 0, nil)]
        case .input:
            guard let view = item.view, let parent = view._superview else { return false }
            superitem = items[ObjectIdentifier(parent)]
            let size = parent._bounds.size
            let mask = parent.autoresizesSubviews ? view.autoresizingMask : []
            let frame = view._frame
            let horizontal = _NSLayoutEngine.autoresizing(
                origin: frame.minX, length: frame.width, span: size.width,
                flexibleMin: mask.contains(.minXMargin), flexibleLength: mask.contains(.width),
                flexibleMax: mask.contains(.maxXMargin))
            let vertical = _NSLayoutEngine.autoresizing(
                origin: frame.minY, length: frame.height, span: size.height,
                flexibleMin: mask.contains(.minYMargin), flexibleLength: mask.contains(.height),
                flexibleMax: mask.contains(.maxYMargin))
            // `value = given + factor × (superview's size - its size now)`,
            // or the given value when the superview is not in the solve.
            func line(_ variable: _LayoutVariable, _ given: CGFloat, _ factor: Double, _ span: CGFloat,
                      _ of: _LayoutVariable?) -> Line {
                guard let of, factor != 0 else { return (variable, Double(given), 0, nil) }
                return (variable, Double(given) - factor * Double(span), factor, of)
            }
            lines = [
                line(item.minX, frame.minX, horizontal.origin, size.width, superitem?.width),
                line(item.width, frame.width, horizontal.length, size.width, superitem?.width),
                line(item.minY, frame.minY, vertical.origin, size.height, superitem?.height),
                line(item.height, frame.height, vertical.length, size.height, superitem?.height),
            ]
            key = lines.flatMap { [$0.constant, $0.factor] }
        case .fittingRoot:
            key = [0]
        case .placed, .guide:
            return false
        }
        if !item.model.isEmpty, _NSLayoutEngine.same(key, item.modelKey), item.modelSuperitem === superitem {
            return false
        }
        for constraint in item.model { solver.removeConstraint(constraint) }
        item.model = []
        item.modelKey = key
        item.modelSuperitem = superitem
        let name = { [weak item] in "the \(item.map(_NSLayoutEngine.describeRole) ?? "size") of \(item.map(_NSLayoutEngine.name) ?? "a view")" }
        if item.role == .fittingRoot {
            // NSLayoutConstraint.Priority.fittingSizeCompression.
            let strength = Double(NSLayoutConstraint.Priority.fittingSizeCompression.rawValue)
            item.model = [
                _LayoutConstraint(_LayoutExpression(item.width), .equal, strength: strength, describe: name),
                _LayoutConstraint(_LayoutExpression(item.height), .equal, strength: strength, describe: name),
            ]
            for constraint in item.model { try! solver.addConstraint(constraint) }
            return true
        }
        for line in lines {
            var expression = _LayoutExpression(line.variable).plus(-line.constant)
            if let of = line.of { expression = expression.plus(of, times: -line.factor) }
            let constraint = _LayoutConstraint(expression, .equal, describe: name)
            do {
                try solver.addConstraint(constraint)
                item.model.append(constraint)
            } catch {
                // Constraints already in the solver stand in the way of a
                // given frame; they are the ones to break.
                item.model.append(constraint)
                needsRebuild = true
            }
        }
        return true
    }

    /// The share of a change in the superview's size that autoresizing
    /// gives the origin and the length: `NSView.resize(withOldSuperviewSize:)`
    /// moves them by these factors times the change.
    static func autoresizing(origin: CGFloat, length: CGFloat, span: CGFloat,
                             flexibleMin: Bool, flexibleLength: Bool, flexibleMax: Bool) -> (origin: Double, length: Double) {
        guard flexibleMin || flexibleLength else { return (0, 0) }
        let minPart = flexibleMin ? origin : 0
        let lengthPart = flexibleLength ? length : 0
        let maxPart = flexibleMax ? span - origin - length : 0
        let total = minPart + lengthPart + maxPart
        if total <= 0 {
            let count = Double((flexibleMin ? 1 : 0) + (flexibleLength ? 1 : 0) + (flexibleMax ? 1 : 0))
            return (flexibleMin ? 1 / count : 0, flexibleLength ? 1 / count : 0)
        }
        return (Double(minPart / total), Double(lengthPart / total))
    }

    /// Brings a placed view's content-size constraints up to date. Returns
    /// whether they changed.
    private func updateContent(_ item: Item) -> Bool {
        guard item.role == .placed || item.role == .fittingRoot, let view = item.view else { return false }
        if view._autoLayout.intrinsicSize == nil { view._autoLayout.intrinsicSize = view.intrinsicContentSize }
        let size = view._autoLayout.intrinsicSize!
        let key: [Double] = [
            size.width, size.height,
            Double(view.contentHuggingPriority(for: .horizontal).rawValue),
            Double(view.contentCompressionResistancePriority(for: .horizontal).rawValue),
            Double(view.contentHuggingPriority(for: .vertical).rawValue),
            Double(view.contentCompressionResistancePriority(for: .vertical).rawValue),
        ]
        guard item.contentKey.isEmpty || !_NSLayoutEngine.same(key, item.contentKey) else { return false }
        for constraint in item.content { solver.removeConstraint(constraint) }
        item.content = []
        item.contentKey = key
        let name = { [weak view] in "the intrinsic content size of \(view.map { "\(type(of: $0))" } ?? "a view")" }
        for (variable, length, hugging, resistance) in [(item.width, key[0], key[2], key[3]), (item.height, key[1], key[4], key[5])] {
            // A negative length is `noIntrinsicMetric`: no size of its own.
            guard length >= 0 else { continue }
            for (relation, priority) in [(_LayoutConstraint.Relation.lessThanOrEqual, hugging),
                                         (.greaterThanOrEqual, resistance)] {
                let constraint = _LayoutConstraint(_LayoutExpression(variable).plus(-length), relation,
                                                   strength: _NSLayoutEngine.strength(Float(priority)), describe: name)
                item.content.append(add(constraint))
            }
        }
        return true
    }

    // MARK: Constraints

    /// Brings one constraint's record up to date. Returns whether the solver
    /// changed.
    private func updateRecord(for constraint: NSLayoutConstraint, in space: NSView) -> Bool {
        let key = ObjectIdentifier(constraint)
        let expression = self.expression(of: constraint, in: space).normalized
        let relation: _LayoutConstraint.Relation
        switch constraint.relation {
        case .lessThanOrEqual: relation = .lessThanOrEqual
        case .equal: relation = .equal
        case .greaterThanOrEqual: relation = .greaterThanOrEqual
        }
        let isRequired = constraint.priority.rawValue >= 1000
        let strength = _NSLayoutEngine.strength(constraint.priority.rawValue)
        if let stale = records[key], stale.constraint !== constraint {
            // Released, and another constraint took its address.
            solver.removeConstraint(stale.solverConstraint)
            records[key] = nil
        }
        if let record = records[key] {
            let current = record.solverConstraint
            let sameStrength = record.isBroken ? isRequired : current.strength == strength
            if current.relation == relation, sameStrength, current.expression.hasSameTerms(as: expression) {
                guard current.constant != expression.constant else { return false }
                do {
                    try solver.updateConstant(of: current, to: expression.constant)
                } catch {
                    // A required constraint that no longer fits.
                    record.solverConstraint = addBreaking(current, constraint, error)
                    record.isBroken = true
                }
                return true
            }
            solver.removeConstraint(current)
            records[key] = nil
        }
        let made = _LayoutConstraint(expression, relation, strength: strength) { [weak constraint] in
            constraint?._summary ?? "a released constraint"
        }
        let record = Record(constraint, made, isRequired: isRequired)
        do {
            try solver.addConstraint(made)
        } catch {
            record.solverConstraint = addBreaking(made, constraint, error)
            record.isBroken = true
        }
        records[key] = record
        return true
    }

    /// Adds a constraint, breaking it with a diagnostic if it is required
    /// and cannot be met. Returns what is in the solver.
    private func add(_ constraint: _LayoutConstraint) -> _LayoutConstraint {
        do {
            try solver.addConstraint(constraint)
            return constraint
        } catch {
            return addBreaking(constraint, nil, error)
        }
    }

    /// Reports a required constraint as broken and puts in its place the
    /// same constraint at the broken strength.
    private func addBreaking(_ constraint: _LayoutConstraint, _ owner: NSLayoutConstraint?, _ error: Error,
                             report: Bool = true) -> _LayoutConstraint {
        let standIn = _LayoutConstraint(constraint.expression.plus(constraint.constant - constraint.expression.constant),
                                        constraint.relation, strength: _NSLayoutEngine.brokenStrength,
                                        describe: constraint.describe)
        // An optional constraint always fits.
        try! solver.addConstraint(standIn)
        if report {
            var line = "WinSwiftUI: Unable to simultaneously satisfy constraints. Breaking \(constraint.describe())"
            line += "; it is met as closely as the others allow."
            if let error = error as? _LayoutSolver.Unsatisfiable, !error.conflicting.isEmpty {
                line += " It conflicts with: " + error.conflicting.map { $0.describe() }.joined(separator: "; ") + "."
            }
            _NSLayoutEngine.diagnose(line)
        }
        return standIn
    }

    /// Tries again, as required, the constraints that were broken: what was
    /// in their way may have gone.
    private func retryBrokenConstraints() {
        for key in recordOrder {
            guard let record = records[key], record.isBroken else { continue }
            let standIn = record.solverConstraint
            solver.removeConstraint(standIn)
            let required = _LayoutConstraint(standIn.expression.plus(standIn.constant - standIn.expression.constant),
                                             standIn.relation, describe: standIn.describe)
            do {
                try solver.addConstraint(required)
                record.solverConstraint = required
                record.isBroken = false
            } catch {
                try! solver.addConstraint(standIn)
            }
        }
    }

    /// Starts the solver again, adding everything in the canonical order:
    /// models, content sizes, then constraints. Used when an input's given
    /// frame could not be added because constraints were in its way.
    private func rebuild() {
        needsRebuild = false
        solver = _LayoutSolver()
        let ordered = itemOrder.compactMap { items[$0] }
        for item in ordered {
            for constraint in item.model { try? solver.addConstraint(constraint) }
        }
        for item in ordered {
            item.content = item.content.map { constraint in
                let original = constraint.strength == _NSLayoutEngine.brokenStrength
                    ? _LayoutConstraint(constraint.expression.plus(constraint.constant - constraint.expression.constant),
                                        constraint.relation, describe: constraint.describe)
                    : constraint
                return add(original)
            }
        }
        for key in recordOrder {
            guard let record = records[key] else { continue }
            let current = record.solverConstraint
            let original = record.isBroken
                ? _LayoutConstraint(current.expression.plus(current.constant - current.expression.constant),
                                    current.relation, describe: current.describe)
                : current
            do {
                try solver.addConstraint(original)
                record.solverConstraint = original
                record.isBroken = false
            } catch {
                record.solverConstraint = addBreaking(original, record.constraint, error, report: !record.isBroken)
                record.isBroken = true
            }
        }
    }

    // MARK: Expressions

    /// `first.attribute (relation) multiplier × second.attribute + constant`,
    /// as `first - (multiplier × second + constant)`, in `space`'s coordinates.
    private func expression(of constraint: NSLayoutConstraint, in space: NSView) -> _LayoutExpression {
        let first = term(constraint.firstItem, constraint.firstAttribute, in: space)
        var right = _LayoutExpression(constant: Double(constraint.constant))
        if let second = constraint.secondItem {
            right = right.plus(term(second, constraint.secondAttribute, in: space), times: Double(constraint.multiplier))
        }
        return first.plus(right, times: -1)
    }

    /// The value of an item's attribute in `space`'s coordinates.
    ///
    /// Auto Layout measures vertical positions downwards, from the top of the
    /// coordinate space, whether or not the view is flipped: `top + 8` is
    /// below `top` in every view, as LAD's `STEPExportOptionsView` relies on
    /// in an unflipped view. Horizontal positions are measured rightwards
    /// from the left edge.
    private func term(_ object: AnyObject?, _ attribute: NSLayoutConstraint.Attribute, in space: NSView) -> _LayoutExpression {
        guard let object, let item = items[ObjectIdentifier(object)] else { return _LayoutExpression() }
        switch attribute {
        case .width: return _LayoutExpression(item.width)
        case .height: return _LayoutExpression(item.height)
        case .notAnAttribute: return _LayoutExpression()
        case .firstBaseline, .lastBaseline:
            unimplemented("Auto Layout baseline attributes (firstBaseline, lastBaseline)")
        default: break
        }
        let view = object as? NSView
        // The view whose coordinates the item's frame is in; nil for the
        // space itself, whose own edges are used.
        let container: NSView? = view === space ? nil : (view?._superview ?? (object as? NSLayoutGuide)?.owningView)
        let isRightToLeft = (_NSLayoutEngine.view(of: object)?.userInterfaceLayoutDirection ?? .leftToRight) == .rightToLeft
        let left: _LayoutExpression
        let top: _LayoutExpression
        if let container {
            left = _LayoutExpression(item.minX)
            top = topOffset(of: item, in: container)
        } else {
            left = _LayoutExpression()
            top = _LayoutExpression()
        }
        let value: _LayoutExpression
        let horizontal: Bool
        switch attribute {
        case .left: value = left; horizontal = true
        case .right: value = left.plus(item.width); horizontal = true
        case .centerX: value = left.plus(item.width, times: 0.5); horizontal = true
        case .leading: value = isRightToLeft ? left.plus(item.width) : left; horizontal = true
        case .trailing: value = isRightToLeft ? left : left.plus(item.width); horizontal = true
        case .top: value = top; horizontal = false
        case .bottom: value = top.plus(item.height); horizontal = false
        default: value = top.plus(item.height, times: 0.5); horizontal = false
        }
        let converted = container.map { convert(value, horizontal: horizontal, from: $0, to: space) } ?? value
        // Right to left, leading and trailing are measured leftwards, so that
        // `leading + 10` is towards the trailing side either way.
        if isRightToLeft, attribute == .leading || attribute == .trailing { return converted.scaled(by: -1) }
        return converted
    }

    /// How far below the top of `container` the item's top edge is.
    private func topOffset(of item: Item, in container: NSView) -> _LayoutExpression {
        if container.isFlipped || NEGATIVE_CONTROL { return _LayoutExpression(item.minY) }
        guard let containerItem = items[ObjectIdentifier(container)] else {
            // Not reached: `collect` adds every container on the way.
            return _LayoutExpression(constant: Double(container._bounds.height)).plus(item.minY, times: -1).plus(item.height, times: -1)
        }
        return _LayoutExpression(containerItem.height).plus(item.minY, times: -1).plus(item.height, times: -1)
    }

    /// Carries a position from `view`'s coordinates up to `space`'s, adding
    /// the offset of each view in its superview.
    private func convert(_ value: _LayoutExpression, horizontal: Bool, from view: NSView, to space: NSView) -> _LayoutExpression {
        var result = value
        var current = view
        while current !== space, let parent = current._superview, let item = items[ObjectIdentifier(current)] {
            let offset = horizontal ? _LayoutExpression(item.minX) : topOffset(of: item, in: parent)
            result = offset.plus(result)
            current = parent
        }
        return result
    }

    // MARK: After solving

    /// Asks for layout of the superviews of placed views whose frames are
    /// not what the solution says, and of the owners of moved guides.
    ///
    /// Each difference is reported once: a superview whose `layout()` does
    /// not call `super` (SwiftUI's hosting view, say) never takes the
    /// solution, and asking again at every pass would keep the window
    /// laying out for ever.
    private func markStaleFrames() {
        for item in items.values {
            let current: NSRect
            let owner: NSView?
            switch item.role {
            case .placed:
                guard let view = item.view else { continue }
                current = view._frame
                owner = view._superview
            case .guide:
                guard let guide = item.guide else { continue }
                current = guide._frame
                owner = guide.owningView
            case .root, .fittingRoot, .input:
                continue
            }
            let target = frame(of: item)
            if current == target {
                item.reportedStale = nil
                continue
            }
            if let reported = item.reportedStale, reported.current == current, reported.target == target { continue }
            item.reportedStale = (current, target)
            owner?.needsLayout = true
        }
    }

    // MARK: Helpers

    /// The solver strength of an AppKit priority.
    static func strength(_ priority: Float) -> Double {
        priority >= 1000 ? _LayoutConstraint.required : Double(priority)
    }

    private static func same(_ a: [Double], _ b: [Double]) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0 - $1) <= 1e-9 * max(1, abs($0)) }
    }

    private static func name(_ item: Item) -> String {
        if let view = item.view { return "\(type(of: view))" }
        return item.guide == nil ? "a released item" : "an NSLayoutGuide"
    }

    private static func describeRole(_ item: Item) -> String {
        switch item.role {
        case .root: return "size"
        case .input: return "autoresizing mask"
        case .fittingRoot: return "fitting size"
        case .placed, .guide: return "frame"
        }
    }
}
