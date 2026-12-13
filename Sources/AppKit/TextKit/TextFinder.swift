import ShimSupport

// The text finder: finding in a view's text through a find bar.
//
// An `NSTextFinder` searches its client's text (`NSTextFinderClient`) and
// shows its find bar in its find bar container (`NSTextFinderBarContainer`),
// which a scroll view is: the scroll view lays the bar out above or below its
// content, as its `findBarPosition` says (Containers.swift). The bar is made
// of the layer's own controls: a search field, how many matches there are,
// Previous, Next and Done buttons, and for an editable client, on a second
// row, a replacement field with Replace and All buttons.
//
// - The search string matches anywhere in the text, ignoring case. Next and
//   previous go on from the selection and wrap around the text's ends.
// - A match is shown by selecting it and scrolling it into view. No find
//   indicator is drawn.
// - With incremental searching, each change of the search string selects the
//   first match from where the selection starts, and while the bar shows,
//   every match is in `incrementalMatchRanges`. A text view that draws its own
//   text (TextViewDrawing.swift) draws `drawIncrementalMatchHighlight(in:)`
//   under each match it shows; the rest of the content is not dimmed.
// - One search string serves every finder in the process, as the find
//   pasteboard serves every app on a Mac.
// - In the search field, Return finds the next match, Shift-Return the
//   previous one and Escape hides the bar; Return in the replacement field
//   replaces the match and finds the next.
//
// A text view that uses the find bar (`usesFindBar`) has a finder of its own,
// whose client is the view and whose container is the scroll view that shows
// it; `performTextFinderAction(_:)` performs the action its sender's tag
// names.

/// Finds in a client's text, through a find bar.
@preconcurrency @MainActor open class NSTextFinder: NSObject {
    /// What a finder can do. A menu item or control that sends
    /// `performTextFinderAction(_:)` names one with its tag.
    public enum Action: Int, Sendable {
        case showFindInterface = 1
        case nextMatch = 2
        case previousMatch = 3
        case replaceAll = 4
        case replace = 5
        case replaceAndFind = 6
        case setSearchString = 7
        case replaceAllInSelection = 8
        case selectAll = 9
        case selectAllInSelection = 10
        case hideFindInterface = 11
        case showReplaceInterface = 12
        case hideReplaceInterface = 13
    }

    public override init() { super.init() }

    /// The object whose text is searched.
    open weak var client: (any NSTextFinderClient)? {
        didSet { _matchesChanged() }
    }

    /// Where the find bar shows.
    open weak var findBarContainer: (any NSTextFinderBarContainer)?

    /// Whether the search string is searched for as it is typed.
    open var isIncrementalSearchingEnabled: Bool = false {
        didSet { if isIncrementalSearchingEnabled != oldValue { _matchesChanged() } }
    }

    /// Whether the content is dimmed around the matches during an
    /// incremental search. The layer never dims it.
    open var incrementalSearchingShouldDimContentView: Bool = true

    /// Whether the find indicator should be shown again. No find indicator
    /// is drawn, so nothing reads it.
    open var findIndicatorNeedsUpdate: Bool = false

    /// The matches an incremental search shows: every match of the search
    /// string in the client's text while incremental searching is on and the
    /// find bar shows; otherwise none.
    open var incrementalMatchRanges: [NSValue] {
        _showsIncrementalMatches ? _matches().map { NSValue(range: $0) } : []
    }

    /// Draws the highlight of an incremental match.
    open class func drawIncrementalMatchHighlight(in rect: NSRect) {
        NSColor.systemYellow.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
    }

    /// Takes away the find indicator. None is ever drawn, so there is none
    /// to take away.
    open func cancelFindIndicator() {}

    /// The client's text is about to change: its matches are found again.
    open func noteClientStringWillChange() {
        _cache = nil
        DispatchQueue.main.async { [weak self] in self?._matchesChanged() }
    }

    // MARK: Actions

    /// Performs `op` if it is valid now (`validateAction(_:)`).
    open func performAction(_ op: Action) {
        guard validateAction(op) else { return }
        switch op {
        case .showFindInterface: _showBar(replacing: false)
        case .showReplaceInterface: _showBar(replacing: true)
        case .hideFindInterface: _hideBar()
        case .hideReplaceInterface:
            _bar?.showsReplace = false
            findBarContainer?.findBarViewDidChangeHeight()
        case .nextMatch: _findMatch(forward: true)
        case .previousMatch: _findMatch(forward: false)
        case .setSearchString:
            guard let client else { return }
            _setSearchString((client.string as NSString).substring(with: client.firstSelectedRange))
        case .selectAll: _selectMatches(in: nil)
        case .selectAllInSelection: _selectMatches(in: client?.firstSelectedRange)
        case .replace: _replaceSelectedMatch()
        case .replaceAndFind:
            _replaceSelectedMatch()
            _findMatch(forward: true)
        case .replaceAll: _replaceMatches(in: nil)
        case .replaceAllInSelection: _replaceMatches(in: client?.firstSelectedRange)
        }
    }

    /// Whether `op` can be performed now.
    open func validateAction(_ op: Action) -> Bool {
        guard let client else { return false }
        let searching = !NSTextFinder._searchString.isEmpty
        let selection = client.firstSelectedRange.length > 0
        switch op {
        case .showFindInterface: return findBarContainer != nil
        case .showReplaceInterface: return findBarContainer != nil && client.isEditable
        case .hideFindInterface: return _barIsVisible
        case .hideReplaceInterface: return _barIsVisible && _bar?.showsReplace == true
        case .nextMatch, .previousMatch: return searching
        case .setSearchString: return selection
        case .selectAll: return searching && client.isSelectable && client.allowsMultipleSelection
        case .selectAllInSelection: return searching && selection && client.isSelectable && client.allowsMultipleSelection
        case .replace, .replaceAndFind, .replaceAll: return searching && client.isEditable
        case .replaceAllInSelection: return searching && selection && client.isEditable
        }
    }

    // MARK: Matches

    /// The search string of every finder in the process.
    static var _searchString = ""

    /// The matches of the search string in the client's text, and the text
    /// and search string they were found for.
    private var _cache: (text: String, search: String, matches: [NSRange])?

    /// Every match of the search string in the client's text, in order.
    func _matches() -> [NSRange] {
        let search = NSTextFinder._searchString
        guard let client, !search.isEmpty else { return [] }
        let text = client.string
        if let cache = _cache, cache.search == search, cache.text == text { return cache.matches }
        let string = text as NSString
        var matches: [NSRange] = []
        var start = 0
        while start < string.length {
            let found = string.range(of: search, options: .caseInsensitive,
                                     range: NSRange(location: start, length: string.length - start))
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found)
            start = NSMaxRange(found)
        }
        _cache = (text, search, matches)
        return matches
    }

    /// Whether the client's matches are shown as an incremental search's.
    var _showsIncrementalMatches: Bool {
        isIncrementalSearchingEnabled && _barIsVisible && !NSTextFinder._searchString.isEmpty
    }

    /// The bar shows the number of matches, and the client shows them.
    func _matchesChanged() {
        if let bar = _bar {
            let count = _matches().count
            bar.countLabel.stringValue = NSTextFinder._searchString.isEmpty ? "" : count == 0 ? "Not found" : "\(count) found"
        }
        (client as? NSView)?.needsDisplay = true
    }

    private func _setSearchString(_ search: String) {
        NSTextFinder._searchString = search
        if let field = _bar?.searchField, field.stringValue != search { field.stringValue = search }
        _matchesChanged()
    }

    /// The search field changed.
    func _searchFieldChanged(_ search: String) {
        guard search != NSTextFinder._searchString else { return }
        _setSearchString(search)
        guard isIncrementalSearchingEnabled, let client else { return }
        let start = client.firstSelectedRange.location
        let matches = _matches()
        if let match = matches.first(where: { $0.location >= start }) ?? matches.first { _show(match) }
    }

    /// Selects the next or previous match after the selection, around the
    /// text's ends.
    private func _findMatch(forward: Bool) {
        guard let client else { return }
        let matches = _matches()
        _matchesChanged()
        guard !matches.isEmpty else { return }
        let selection = client.firstSelectedRange
        let match = forward
            ? matches.first { $0.location >= NSMaxRange(selection) && $0 != selection } ?? matches[0]
            : matches.last { NSMaxRange($0) <= selection.location && $0 != selection } ?? matches[matches.count - 1]
        _show(match)
    }

    /// Selects a match and scrolls it into view.
    private func _show(_ match: NSRange) {
        guard let client else { return }
        if client.isSelectable { client.selectedRanges = [NSValue(range: match)] }
        client.scrollRangeToVisible(match)
    }

    /// Selects every match, or every one within `range`.
    private func _selectMatches(in range: NSRange?) {
        guard let client else { return }
        let matches = _matches().filter { match in range.map { NSIntersectionRange($0, match) == match } ?? true }
        guard let first = matches.first else { return }
        client.selectedRanges = matches.map { NSValue(range: $0) }
        client.scrollRangeToVisible(first)
    }

    // MARK: Replacing

    /// The replacement field's text.
    private var _replacement: String { _bar?.replaceField.stringValue ?? "" }

    /// Replaces the selection when it is a match.
    private func _replaceSelectedMatch() {
        guard let client else { return }
        let selection = client.firstSelectedRange
        guard _matches().contains(selection) else { return }
        let replacement = _replacement
        guard client.shouldReplaceCharacters(inRanges: [NSValue(range: selection)], with: [replacement]) else { return }
        client.replaceCharacters(in: selection, with: replacement)
        client.didReplaceCharacters()
        _show(NSRange(location: selection.location, length: (replacement as NSString).length))
        _matchesChanged()
    }

    /// Replaces every match, or every one within `range`, the last first.
    private func _replaceMatches(in range: NSRange?) {
        guard let client else { return }
        let matches = _matches().filter { match in range.map { NSIntersectionRange($0, match) == match } ?? true }
        guard !matches.isEmpty else { return }
        let replacement = _replacement
        guard client.shouldReplaceCharacters(inRanges: matches.map { NSValue(range: $0) },
                                             with: Array(repeating: replacement, count: matches.count)) else { return }
        for match in matches.reversed() { client.replaceCharacters(in: match, with: replacement) }
        client.didReplaceCharacters()
        _matchesChanged()
    }

    // MARK: The find bar

    /// The bar this finder made.
    var _bar: _NSFindBar?

    /// Whether the container shows this finder's bar.
    var _barIsVisible: Bool {
        guard let bar = _bar, let container = findBarContainer else { return false }
        return container.isFindBarVisible && container.findBarView === bar
    }

    private func _showBar(replacing: Bool) {
        guard let container = findBarContainer else { return }
        let bar = _bar ?? _NSFindBar(finder: self)
        _bar = bar
        bar.showsReplace = replacing
        bar.searchField.stringValue = NSTextFinder._searchString
        if container.findBarView !== bar { container.findBarView = bar }
        container.isFindBarVisible = true
        container.findBarViewDidChangeHeight()
        _matchesChanged()
        if bar.window != nil { bar.searchField.selectText(nil) }
    }

    private func _hideBar() {
        guard let container = findBarContainer, let bar = _bar else { return }
        // The bar's field, or its field editor, had the keyboard: the client gets it back.
        let editing = (bar.window?.firstResponder as? NSView)?.isDescendant(of: bar) == true
        container.isFindBarVisible = false
        _matchesChanged()
        if editing, let view = client as? NSView, let window = view.window { window.makeFirstResponder(view) }
    }
}

// MARK: Client and container

/// An object whose text a text finder searches.
///
/// Every requirement is optional in Apple's protocol and has a default here:
/// the client is selectable, editable and allows multiple selection; its text
/// is put together from `string(at:effectiveRange:endsWithSearchBoundary:)`
/// and `stringLength()`, which a client that has `string` need not have; its
/// first selected range is the first of its selected ranges; all of its text
/// is visible; and its characters may be replaced.
@preconcurrency @MainActor public protocol NSTextFinderClient: NSObjectProtocol {
    var isSelectable: Bool { get }
    var allowsMultipleSelection: Bool { get }
    var isEditable: Bool { get }
    var string: String { get }
    func string(at characterIndex: Int, effectiveRange outRange: NSRangePointer,
                endsWithSearchBoundary outFlag: UnsafeMutablePointer<ObjCBool>) -> String
    func stringLength() -> Int
    var firstSelectedRange: NSRange { get }
    var selectedRanges: [NSValue] { get set }
    func scrollRangeToVisible(_ range: NSRange)
    var visibleCharacterRanges: [NSValue] { get }
    func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool
    func replaceCharacters(in range: NSRange, with string: String)
    func didReplaceCharacters()
    func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView
    func rects(forCharacterRange range: NSRange) -> [NSValue]?
    func drawCharacters(in range: NSRange, forContentView view: NSView)
}

extension NSTextFinderClient {
    public var isSelectable: Bool { true }
    public var allowsMultipleSelection: Bool { true }
    public var isEditable: Bool { true }

    public var string: String {
        var text = ""
        var index = 0
        let length = stringLength()
        while index < length {
            var range = NSRange(location: NSNotFound, length: 0)
            var boundary = ObjCBool(false)
            let piece = string(at: index, effectiveRange: &range, endsWithSearchBoundary: &boundary)
            guard range.location != NSNotFound, NSMaxRange(range) > index else { break }
            text += (piece as NSString).substring(with: NSRange(location: index - range.location, length: NSMaxRange(range) - index))
            index = NSMaxRange(range)
        }
        return text
    }

    public func string(at characterIndex: Int, effectiveRange outRange: NSRangePointer,
                       endsWithSearchBoundary outFlag: UnsafeMutablePointer<ObjCBool>) -> String {
        unimplemented("NSTextFinderClient.string(at:effectiveRange:endsWithSearchBoundary:), for a client without string")
    }

    public func stringLength() -> Int {
        unimplemented("NSTextFinderClient.stringLength(), for a client without string")
    }

    public var firstSelectedRange: NSRange { selectedRanges.first?.rangeValue ?? NSRange(location: 0, length: 0) }

    public var selectedRanges: [NSValue] {
        get { [] }
        set {}
    }

    public func scrollRangeToVisible(_ range: NSRange) {}

    public var visibleCharacterRanges: [NSValue] {
        [NSValue(range: NSRange(location: 0, length: (string as NSString).length))]
    }

    public func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool { true }

    public func replaceCharacters(in range: NSRange, with string: String) {
        unimplemented("NSTextFinderClient.replaceCharacters(in:with:), for an editable client")
    }

    public func didReplaceCharacters() {}

    public func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView {
        unimplemented("NSTextFinderClient.contentView(at:effectiveCharacterRange:): no find indicator is drawn")
    }

    public func rects(forCharacterRange range: NSRange) -> [NSValue]? { nil }

    public func drawCharacters(in range: NSRange, forContentView view: NSView) {
        unimplemented("NSTextFinderClient.drawCharacters(in:forContentView:): no find indicator is drawn")
    }
}

/// A view that shows a text finder's find bar.
///
/// Apple's optional `contentView()` is not declared: a scroll view's
/// `contentView` property is its clip view.
@preconcurrency @MainActor public protocol NSTextFinderBarContainer: NSObjectProtocol {
    var findBarView: NSView? { get set }
    var isFindBarVisible: Bool { get set }
    func findBarViewDidChangeHeight()
}

extension NSScrollView: NSTextFinderBarContainer {}

// MARK: A text view's finder

extension NSTextView: NSTextFinderClient {
    /// The view's text may change where every range is: the delegate is asked
    /// about each.
    public func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool {
        zip(ranges, strings).allSatisfy { shouldChangeText(in: $0.rangeValue, replacementString: $1) }
    }

    /// Tells the delegate and observers that the text changed.
    public func didReplaceCharacters() { didChangeText() }

    /// The view's own finder, for the find bar of the scroll view that shows
    /// the view.
    var _findBarFinder: NSTextFinder {
        let finder = _textFinder ?? NSTextFinder()
        if _textFinder == nil {
            finder.client = self
            _textFinder = finder
        }
        if finder.findBarContainer !== enclosingScrollView { finder.findBarContainer = enclosingScrollView }
        finder.isIncrementalSearchingEnabled = isIncrementalSearchingEnabled
        return finder
    }

    func _performTextFinderAction(_ sender: Any?) {
        guard let action = NSTextFinder._action(of: sender) else { return }
        _findBarFinder.performAction(action)
    }

    func _validateTextFinderAction(_ tag: Int) -> Bool {
        guard usesFindBar, let action = NSTextFinder.Action(rawValue: tag) else { return false }
        return _findBarFinder.validateAction(action)
    }

    /// Draws the highlight of each incremental match of the view's finder
    /// under its text, where it shows in `dirtyRect`.
    func _drawIncrementalMatches(at origin: NSPoint, in dirtyRect: NSRect) {
        guard let finder = _textFinder, finder._showsIncrementalMatches, let layoutManager, let container = textContainer else { return }
        let none = NSRange(location: NSNotFound, length: 0)
        for match in finder._matches() {
            layoutManager.enumerateEnclosingRects(forGlyphRange: match, withinSelectedGlyphRange: none, in: container) { rect, _ in
                let shown = rect.offsetBy(dx: origin.x, dy: origin.y)
                if shown.intersects(dirtyRect) { NSTextFinder.drawIncrementalMatchHighlight(in: shown) }
            }
        }
    }
}

extension NSTextFinder {
    /// The action a sender's tag names.
    static func _action(of sender: Any?) -> Action? {
        let tag = (sender as? any NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag
        return tag.flatMap(Action.init(rawValue:))
    }
}

// MARK: The bar

/// A text finder's find bar: the search field, the number of matches, and
/// Previous, Next and Done; below them, while replacing, the replacement
/// field, Replace and All.
@MainActor final class _NSFindBar: NSView, NSTextFieldDelegate {
    private weak var finder: NSTextFinder?
    let searchField = NSTextField(string: "")
    let countLabel = NSTextField(labelWithString: "")
    let replaceField = NSTextField(string: "")
    private let previousButton = NSButton(title: "Previous", target: nil, action: Selector("_findBarPrevious:"))
    private let nextButton = NSButton(title: "Next", target: nil, action: Selector("_findBarNext:"))
    private let doneButton = NSButton(title: "Done", target: nil, action: Selector("_findBarDone:"))
    private let replaceButton = NSButton(title: "Replace", target: nil, action: Selector("_findBarReplace:"))
    private let replaceAllButton = NSButton(title: "All", target: nil, action: Selector("_findBarReplaceAll:"))

    private static let margin: CGFloat = 8
    private static let spacing: CGFloat = 6

    /// The bar's buttons' actions, registered once.
    private static let actionsRegistered: Void = {
        func register(_ selector: String, _ action: NSTextFinder.Action) {
            _objcRegisterMethod(_NSFindBar.self, selector) { bar, _ in bar.finder?.performAction(action) }
        }
        register("_findBarPrevious:", .previousMatch)
        register("_findBarNext:", .nextMatch)
        register("_findBarDone:", .hideFindInterface)
        register("_findBarReplace:", .replace)
        register("_findBarReplaceAll:", .replaceAll)
    }()

    init(finder: NSTextFinder) {
        _ = _NSFindBar.actionsRegistered
        self.finder = finder
        super.init(frame: .zero)
        searchField.placeholderString = "Find"
        searchField.delegate = self
        searchField.setAccessibilityLabel("Find")
        replaceField.placeholderString = "Replace"
        replaceField.delegate = self
        replaceField.setAccessibilityLabel("Replace")
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        for button in [previousButton, nextButton, doneButton, replaceButton, replaceAllButton] { button.target = self }
        for view in [searchField, countLabel, previousButton, nextButton, doneButton, replaceField, replaceButton, replaceAllButton] {
            addSubview(view)
        }
        _layout()
    }

    required init?(coder: NSCoder) { unimplemented() }

    override var isFlipped: Bool { true }

    /// Whether the replacement row shows.
    var showsReplace = false {
        didSet { if showsReplace != oldValue { _layout() } }
    }

    /// The height of a row: its tallest control's and a margin.
    private var rowHeight: CGFloat {
        let controls: [NSView] = [searchField, previousButton, doneButton]
        return ceil(controls.map { max(0, $0.intrinsicContentSize.height) }.max() ?? 22) + 2 * Self.spacing
    }

    /// Sizes the bar for its rows, and lays each row out from both ends: the
    /// field takes what the buttons leave.
    private func _layout() {
        let row = rowHeight
        let height = showsReplace ? 2 * row : row
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
        _layoutRow(at: 0, field: searchField, trailing: [countLabel, previousButton, nextButton, doneButton])
        for view in [replaceField, replaceButton, replaceAllButton] as [NSView] { view.isHidden = !showsReplace }
        if showsReplace { _layoutRow(at: row, field: replaceField, trailing: [replaceButton, replaceAllButton]) }
        needsDisplay = true
    }

    private func _layoutRow(at top: CGFloat, field: NSTextField, trailing: [NSView]) {
        let row = rowHeight
        var x = bounds.width - Self.margin
        for view in trailing.reversed() {
            let size = view.intrinsicContentSize
            let width = view === countLabel ? 80 : max(size.width, 0) + 2 * Self.spacing
            let height = size.height > 0 ? size.height : row - 2 * Self.spacing
            x -= width
            view.frame = NSRect(x: x, y: top + (row - height) / 2, width: width, height: height)
            x -= Self.spacing
        }
        let height = max(field.intrinsicContentSize.height, 0)
        field.frame = NSRect(x: Self.margin, y: top + (row - height) / 2, width: max(0, x - Self.margin), height: height)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        _layout()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath.fill(bounds)
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1))
    }

    // MARK: The fields

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as AnyObject?) === searchField else { return }
        finder?._searchFieldChanged(searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let finder else { return false }
        switch commandSelector {
        case Selector("insertNewline:"):
            if control === replaceField {
                finder.performAction(.replaceAndFind)
            } else {
                let backward = NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true
                finder.performAction(backward ? .previousMatch : .nextMatch)
            }
            return true
        case Selector("cancelOperation:"):
            finder.performAction(.hideFindInterface)
            return true
        default:
            return false
        }
    }
}
