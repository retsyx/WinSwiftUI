// A stack view's arithmetic: where each arranged view goes.
//
// Along the orientation the views follow one another from the leading edge
// (the left edge of a row, in a left-to-right layout; the top of a column),
// separated by the spacing or the custom spacing after a view, within the
// edge insets. The distribution decides the lengths and the gaps. Across the
// orientation each view keeps its size and is placed by the alignment.
//
// Choices where Apple is silent, because AppKit's stack view states its
// behaviour as constraints: a view's size is its intrinsic size, or its
// frame's where it has none; extra room in a filling stack goes to the views
// of the lowest content hugging priority and a shortfall comes from those of
// the lowest compression resistance, shared equally; baseline alignment is
// alignment to the top (first baseline) or bottom (last baseline); an
// alignment that belongs to the other orientation centres the views; and
// `.width` or `.height` across the orientation makes the views fill it.

extension NSStackView {
    /// The arranged views that take part: hidden ones are left out when the
    /// stack detaches them.
    var _participants: [NSView] {
        detachesHiddenViews ? arrangedSubviews.filter { !$0.isHidden } : arrangedSubviews
    }

    var _isHorizontal: Bool { orientation == .horizontal }

    /// A view's size for the stack: its intrinsic size along each dimension
    /// where it has one, else its frame's.
    func _stackSize(of view: NSView) -> NSSize {
        let intrinsic = view.intrinsicContentSize
        return NSSize(width: intrinsic.width >= 0 ? intrinsic.width : view.frame.width,
                      height: intrinsic.height >= 0 ? intrinsic.height : view.frame.height)
    }

    func _along(_ size: NSSize) -> CGFloat { _isHorizontal ? size.width : size.height }
    func _across(_ size: NSSize) -> CGFloat { _isHorizontal ? size.height : size.width }

    /// The gap after a view: its custom spacing, or the stack's spacing.
    func _gap(after view: NSView) -> CGFloat {
        let custom = customSpacing(after: view)
        return custom == NSStackView.useDefaultSpacing ? spacing : custom
    }

    var _insetsAlong: (leading: CGFloat, trailing: CGFloat) {
        _isHorizontal ? (edgeInsets.left, edgeInsets.right) : (edgeInsets.top, edgeInsets.bottom)
    }

    var _insetsAcross: (leading: CGFloat, trailing: CGFloat) {
        _isHorizontal ? (edgeInsets.top, edgeInsets.bottom) : (edgeInsets.left, edgeInsets.right)
    }

    /// The content's size with the insets: see `intrinsicContentSize`.
    var _contentSize: NSSize {
        let views = _participants
        let sizes = views.map(_stackSize)
        let gaps = views.dropLast().reduce(0) { $0 + _gap(after: $1) }
        let along = sizes.reduce(0) { $0 + _along($1) } + gaps + _insetsAlong.leading + _insetsAlong.trailing
        let across = (sizes.map(_across).max() ?? 0) + _insetsAcross.leading + _insetsAcross.trailing
        return _isHorizontal ? NSSize(width: along, height: across) : NSSize(width: across, height: along)
    }

    func _layoutArrangedSubviews() {
        let views = _participants
        guard !views.isEmpty else { return }
        let sizes = views.map(_stackSize)
        var lengths = sizes.map(_along)
        var gaps = views.dropLast().map(_gap(after:))
        let insetsAlong = _insetsAlong, insetsAcross = _insetsAcross
        let available = (_isHorizontal ? bounds.width : bounds.height) - insetsAlong.leading - insetsAlong.trailing
        let crossAvailable = (_isHorizontal ? bounds.height : bounds.width) - insetsAcross.leading - insetsAcross.trailing
        let count = CGFloat(views.count)
        let gapTotal = gaps.reduce(0, +)
        var starts: [CGFloat] = []

        switch distribution {
        case .gravityAreas:
            starts = _gravityStarts(views: views, lengths: lengths, gaps: gaps, available: available)
        case .fill:
            let extra = available - lengths.reduce(0, +) - gapTotal
            let axis: NSLayoutConstraint.Orientation = _isHorizontal ? .horizontal : .vertical
            if extra > 0 {
                let lowest = views.map { $0.contentHuggingPriority(for: axis).rawValue }.min() ?? 0
                let takers = views.indices.filter { views[$0].contentHuggingPriority(for: axis).rawValue == lowest }
                for index in takers { lengths[index] += extra / CGFloat(takers.count) }
            } else if extra < 0 {
                let lowest = views.map { $0.contentCompressionResistancePriority(for: axis).rawValue }.min() ?? 0
                let givers = views.indices.filter { views[$0].contentCompressionResistancePriority(for: axis).rawValue == lowest }
                for index in givers { lengths[index] = max(0, lengths[index] + extra / CGFloat(givers.count)) }
            }
        case .fillEqually:
            let length = max(0, (available - gapTotal) / count)
            lengths = lengths.map { _ in length }
        case .fillProportionally:
            let total = lengths.reduce(0, +)
            let room = max(0, available - gapTotal)
            lengths = lengths.map { total > 0 ? $0 * room / total : room / count }
        case .equalSpacing:
            if views.count > 1 {
                let gap = (available - lengths.reduce(0, +)) / (count - 1)
                // The spacing is the least gap.
                if gap >= (gaps.max() ?? 0) { gaps = gaps.map { _ in gap } }
            }
        case .equalCentering:
            if views.count > 1 {
                // Centres evenly between the first view's and the last's,
                // the first at the leading edge and the last at the end;
                // never closer than the spacing allows.
                let first = lengths[0] / 2, last = available - lengths[views.count - 1] / 2
                let step = (last - first) / (count - 1)
                var centred: [CGFloat] = []
                for index in views.indices { centred.append(first + step * CGFloat(index) - lengths[index] / 2) }
                let fits = views.indices.dropLast().allSatisfy { centred[$0] + lengths[$0] + gaps[$0] <= centred[$0 + 1] + 1e-9 }
                if fits { starts = centred }
            }
        }

        if starts.isEmpty {
            var offset: CGFloat = 0
            for index in views.indices {
                starts.append(offset)
                offset += lengths[index] + (index < gaps.count ? gaps[index] : 0)
            }
        }

        for (index, view) in views.enumerated() {
            let across = _crossPlacement(length: _across(sizes[index]), available: crossAvailable)
            view.frame = _frame(alongStart: insetsAlong.leading + starts[index], alongLength: lengths[index],
                                acrossStart: insetsAcross.leading + across.start, acrossLength: across.length)
        }
    }

    /// Leading views packed from the start, trailing ones to the end,
    /// centre ones in the middle of the room.
    private func _gravityStarts(views: [NSView], lengths: [CGFloat], gaps: [CGFloat], available: CGFloat) -> [CGFloat] {
        func gravity(_ view: NSView) -> Gravity { _gravities[ObjectIdentifier(view)] ?? .leading }
        var starts = [CGFloat](repeating: 0, count: views.count)
        func extent(_ group: [Int]) -> CGFloat {
            group.reduce(0) { $0 + lengths[$1] } + group.dropLast().reduce(0) { $0 + gaps[$1] }
        }
        func pack(_ group: [Int], from start: CGFloat) {
            var offset = start
            for index in group {
                starts[index] = offset
                offset += lengths[index] + (index < gaps.count ? gaps[index] : 0)
            }
        }
        let leading = views.indices.filter { gravity(views[$0]) == .leading }
        let center = views.indices.filter { gravity(views[$0]) == .center }
        let trailing = views.indices.filter { gravity(views[$0]) == .trailing }
        pack(leading, from: 0)
        pack(center, from: (available - extent(center)) / 2)
        pack(trailing, from: available - extent(trailing))
        return starts
    }

    /// Where a view goes across the orientation, from the leading inset.
    private func _crossPlacement(length: CGFloat, available: CGFloat) -> (start: CGFloat, length: CGFloat) {
        enum Placement { case leading, center, trailing, fill }
        let placement: Placement
        switch (alignment, _isHorizontal) {
        case (.top, true), (.firstBaseline, true): placement = .leading
        case (.bottom, true), (.lastBaseline, true): placement = .trailing
        case (.height, true), (.width, false): placement = .fill
        case (.leading, false), (.left, false): placement = .leading
        case (.trailing, false), (.right, false): placement = .trailing
        case (.notAnAttribute, _): placement = .leading
        default: placement = .center
        }
        switch placement {
        case .leading: return (0, length)
        case .trailing: return (available - length, length)
        case .center: return ((available - length) / 2, length)
        case .fill: return (0, max(0, available))
        }
    }

    /// A frame from positions measured from the stack's leading edges: the
    /// top for a column or across a row, the left (or, right to left, the
    /// right) along a row.
    private func _frame(alongStart: CGFloat, alongLength: CGFloat, acrossStart: CGFloat, acrossLength: CGFloat) -> NSRect {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func x(_ start: CGFloat, _ length: CGFloat) -> CGFloat {
            rightToLeft ? bounds.maxX - start - length : bounds.minX + start
        }
        func y(_ start: CGFloat, _ length: CGFloat) -> CGFloat {
            isFlipped ? bounds.minY + start : bounds.maxY - start - length
        }
        if _isHorizontal {
            return NSRect(x: x(alongStart, alongLength), y: y(acrossStart, acrossLength), width: alongLength, height: acrossLength)
        }
        let acrossX = bounds.minX + acrossStart
        return NSRect(x: acrossX, y: y(alongStart, alongLength), width: acrossLength, height: alongLength)
    }
}
