// `NSDataDetector`, which Windows Foundation lacks, for links.
//
// On a Mac it is a subclass of `NSRegularExpression`. Windows Foundation's
// cannot be inherited from outside Foundation: one of its overridable members
// has a type of Foundation's own CoreFoundation, which the compiler cannot
// load. So the detector is a class of its own here, with the matching methods
// under Apple's names, and cannot be passed as an `NSRegularExpression`.
//
// What is a link, as macOS finds them; Apple documents only that a detector
// "discards potential matches in case of uncertainty", so the rules are
// stated here:
//
// - An address with a scheme, `scheme://`, whatever the scheme is.
// - A name with no scheme whose last part is a top-level domain, with the
//   port and path that follow it: its URL is given `http://`. A country's
//   domain is one, so `main.py` is a link (`.py` is Paraguay's), as on a
//   Mac. `.zip` and `.mov` are not taken for domains: they nearly always end
//   a file's name. Nor is a name in a path (`src/main.py`), before a
//   parenthesis (`window.open(`), or two sentences joined without a space
//   (`done.In`).
// - An e-mail address in such a domain: its URL is given `mailto:`, unless
//   it is written with it.
//
// An address ends at white space, a quotation mark, an angle bracket or
// another character no address has, and before a closing bracket that was
// not opened in it; the punctuation that ends a sentence is not part of it.

import Foundation
import ShimSupport

/// The kinds of result a data detector looks for, as the raw value of an
/// `NSTextCheckingResult.CheckingType`.
public typealias NSTextCheckingTypes = UInt64

/// Finds data in natural-language text. Links are found; a detector made for
/// dates, addresses, phone numbers or transit information traps by name.
open class NSDataDetector: NSObject, NSCopying, @unchecked Sendable {
    public typealias MatchingOptions = NSRegularExpression.MatchingOptions
    public typealias MatchingFlags = NSRegularExpression.MatchingFlags

    /// The checking types for the data detector.
    public let checkingTypes: NSTextCheckingTypes

    private static let link: NSTextCheckingTypes = 1 << 5
    /// Dates, addresses, phone numbers and transit information.
    private static let undetected: NSTextCheckingTypes = 1 << 3 | 1 << 4 | 1 << 11 | 1 << 12

    /// A detector of the types. Types of which it can detect none, such as
    /// spelling, are an error, as on a Mac.
    public init(types checkingTypes: NSTextCheckingTypes) throws {
        if checkingTypes & Self.undetected != 0 {
            unimplemented("NSDataDetector for dates, addresses, phone numbers or transit information")
        }
        guard checkingTypes & Self.link != 0 else {
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.formatting.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: "A data detector detects none of these types."])
        }
        self.checkingTypes = checkingTypes
    }

    open func copy(with zone: NSZone? = nil) -> Any { self }

    open override func isEqual(_ object: Any?) -> Bool { (object as? NSDataDetector)?.checkingTypes == checkingTypes }
    open override var hash: Int { checkingTypes.hashValue }

    // MARK: Matching

    /// Calls the block with each match in the range, in order, until it sets
    /// its last argument to true.
    open func enumerateMatches(
        in string: String, options: MatchingOptions = [], range: NSRange,
        using block: (NSTextCheckingResult?, MatchingFlags, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        var stop = ObjCBool(false)
        let reportsProgress = options.contains(.reportProgress)
        LinkScanner.scan(string, in: range) {
            if reportsProgress { block(nil, .progress, &stop) }
            return !stop.boolValue
        } found: { link in
            // An anchored search takes only what begins where it does.
            if options.contains(.anchored), link.range.location != range.location { return false }
            block(link, [], &stop)
            return !stop.boolValue && !options.contains(.anchored)
        }
        if options.contains(.reportCompletion), !stop.boolValue { block(nil, .completed, &stop) }
    }

    open func matches(in string: String, options: MatchingOptions = [], range: NSRange) -> [NSTextCheckingResult] {
        var found: [NSTextCheckingResult] = []
        enumerateMatches(in: string, options: options.intersection(.anchored), range: range) { result, _, _ in
            if let result { found.append(result) }
        }
        return found
    }

    open func numberOfMatches(in string: String, options: MatchingOptions = [], range: NSRange) -> Int {
        matches(in: string, options: options, range: range).count
    }

    open func firstMatch(in string: String, options: MatchingOptions = [], range: NSRange) -> NSTextCheckingResult? {
        var first: NSTextCheckingResult?
        enumerateMatches(in: string, options: options.intersection(.anchored), range: range) { result, _, stop in
            first = result
            stop.pointee = true
        }
        return first
    }

    open func rangeOfFirstMatch(in string: String, options: MatchingOptions = [], range: NSRange) -> NSRange {
        firstMatch(in: string, options: options, range: range)?.range ?? NSRange(location: NSNotFound, length: 0)
    }
}

/// A link a data detector found.
final class _LinkCheckingResult: NSTextCheckingResult {
    private let found: NSRange
    let address: URL

    init(range: NSRange, url: URL) {
        found = range
        address = url
        super.init()
    }

    required init?(coder aDecoder: NSCoder) { unimplemented("NSTextCheckingResult.init(coder:) for a link") }

    override func encode(with aCoder: NSCoder) { unimplemented("NSTextCheckingResult.encode(with:) for a link") }
    override func copy(with zone: NSZone? = nil) -> Any { self }
    override var resultType: NSTextCheckingResult.CheckingType { NSTextCheckingResult.CheckingType(rawValue: 1 << 5) }
    override var range: NSRange { found }
    override var numberOfRanges: Int { 1 }
    override var regularExpression: NSRegularExpression? { nil }

    override func range(at idx: Int) -> NSRange {
        precondition(idx == 0, "NSTextCheckingResult.range(at:): index \(idx) is beyond bounds [0 .. 0]")
        return found
    }

    override func range(withName: String) -> NSRange { NSRange(location: NSNotFound, length: 0) }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? _LinkCheckingResult else { return false }
        return other.found == found && other.address == address
    }

    override var hash: Int { address.hashValue ^ found.location }
    override var description: String { "<NSLinkCheckingResult>{\(found.location), \(found.length)}{\(address.absoluteString)}" }
}

extension NSTextCheckingResult {
    /// The URL of a link; nil for a result of another type.
    public var url: URL? { (self as? _LinkCheckingResult)?.address }

    /// A result of type `.link`.
    public class func linkCheckingResult(range: NSRange, url: URL) -> NSTextCheckingResult {
        _LinkCheckingResult(range: range, url: url)
    }

    /// The same result, moved. Foundation's `adjustingRanges(offset:)` moves
    /// a regular expression's results only; the standard overlay pins it to
    /// this.
    public func _wsuAdjustingRanges(offset: Int) -> NSTextCheckingResult {
        guard let link = self as? _LinkCheckingResult else { return adjustingRanges(offset: offset) }
        return _LinkCheckingResult(range: NSRange(location: link.range.location + offset, length: link.range.length), url: link.address)
    }
}

/// Finds the links in a text, in one pass over it.
///
/// The text is read by words: runs of letters, digits and the few signs that
/// a scheme, a host's name and the name before an `@` have in common. What
/// follows the word says what it may be. Every step takes at least the
/// characters it looked at, or looks no further than a fixed number ahead,
/// so the time is in proportion to the text.
private struct LinkScanner {
    private typealias Unit = UInt16

    private let text: UnsafeBufferPointer<UInt16>
    private let start: Int
    private let end: Int

    /// Calls `found` with each link in the range, in order, and `progress`
    /// now and then between them, until either returns false.
    static func scan(_ string: String, in range: NSRange, progress: () -> Bool, found: (_LinkCheckingResult) -> Bool) {
        let units = Array(string.utf16)
        precondition(range.location >= 0 && range.length >= 0 && range.location <= units.count - range.length,
                     "NSDataDetector: range \(range) is out of bounds; the string has length \(units.count)")
        units.withUnsafeBufferPointer { buffer in
            LinkScanner(text: buffer, start: range.location, end: range.location + range.length).run(progress, found)
        }
    }

    private func run(_ progress: () -> Bool, _ found: (_LinkCheckingResult) -> Bool) {
        let progressStep = 1 << 16
        var nextProgress = start + progressStep
        var position = start
        while position < end {
            if position >= nextProgress {
                nextProgress = position + progressStep
                if !progress() { return }
            }
            guard Self.isAlphanumeric(text[position]) else {
                position += 1
                continue
            }
            var wordEnd = position + 1
            while wordEnd < end, Self.isWordUnit(text[wordEnd]) { wordEnd += 1 }
            let (links, next) = links(inWord: position..<wordEnd)
            for link in links {
                if !found(link) { return }
            }
            position = next
        }
    }

    /// The links a word begins, and where to read on.
    private func links(inWord word: Range<Int>) -> ([_LinkCheckingResult], next: Int) {
        if follows("://", at: word.upperBound) {
            let afterScheme = word.upperBound + 3
            guard let scheme = schemeStart(in: word), let last = endOfAddress(scheme: scheme..<word.upperBound, from: afterScheme),
                  let link = link(scheme..<last) else { return ([], afterScheme) }
            return ([link], last)
        }
        if follows("@", at: word.upperBound) {
            guard let mail = mailAddress(name: word) else { return ([], word.upperBound + 1) }
            return ([mail], mail.range.location + mail.range.length)
        }
        return namesWithoutScheme(in: word)
    }

    // MARK: With a scheme

    /// Where the scheme that ends the word begins: its letters, digits and
    /// `+`, `-` and `.`, from a letter on. One of the usual schemes is not
    /// taken together with what is written against it.
    private func schemeStart(in word: Range<Int>) -> Int? {
        var first = word.upperBound
        while first > word.lowerBound, Self.isASCIIAlphanumeric(text[first - 1]) || "+-.".utf16.contains(text[first - 1]) { first -= 1 }
        for usual in ["https", "http", "ftp", "file"] {
            let candidate = word.upperBound - usual.utf16.count
            guard candidate > first, matches(usual, at: candidate), !Self.isASCIIAlphanumeric(text[candidate - 1]) else { continue }
            return candidate
        }
        return (first..<word.upperBound).first { Self.isASCIILetter(text[$0]) }
    }

    /// The end of the address whose scheme is given and whose rest begins at
    /// `position`, or nil if nothing that can follow the scheme does.
    private func endOfAddress(scheme: Range<Int>, from position: Int) -> Int? {
        let hasHost = ["https", "http", "ftp"].contains { $0.utf16.count == scheme.count && matches($0, at: scheme.lowerBound) }
        guard hasHost else {
            // A file's address has no host, and another scheme's may have
            // anything there.
            let last = endOfPath(from: position)
            return last > position ? last : nil
        }
        var host = position
        // A user's name before the host.
        var ahead = position
        let limit = min(end, position + 256)
        while ahead < limit, !"/?#".utf16.contains(text[ahead]), Self.isPathUnit(text[ahead]) {
            if text[ahead] == Self.at { host = ahead + 1 }
            ahead += 1
        }
        var hostEnd = host
        if host < end, text[host] == Self.openingSquare {
            // A numeric address of version 6.
            hostEnd = host + 1
            while hostEnd < end, hostEnd - host < 64, Self.isHexadecimal(text[hostEnd]) || text[hostEnd] == Self.colon || text[hostEnd] == Self.dot {
                hostEnd += 1
            }
            guard hostEnd < end, text[hostEnd] == Self.closingSquare else { return nil }
            hostEnd += 1
        } else {
            guard host < end, Self.isAlphanumeric(text[host]) else { return nil }
            while hostEnd < end, Self.isHostUnit(text[hostEnd]), !follows("..", at: hostEnd) { hostEnd += 1 }
            // What ends the host's name with no path after it ends a sentence.
            while !Self.isAlphanumeric(text[hostEnd - 1]) { hostEnd -= 1 }
        }
        return endOfPortAndPath(from: hostEnd)
    }

    // MARK: Without one

    /// The names in a word that are addresses: more than one only where
    /// several full stops together part them. A path follows only the last.
    private func namesWithoutScheme(in word: Range<Int>) -> ([_LinkCheckingResult], next: Int) {
        var links: [_LinkCheckingResult] = []
        var next = word.upperBound
        if word.lowerBound > start, "/\\@%~$".utf16.contains(text[word.lowerBound - 1]) { return ([], next) }
        var first = word.lowerBound
        while first < word.upperBound {
            var last = first
            while last < word.upperBound, !follows("..", at: last) { last += 1 }
            if let name = domain(first..<min(last, word.upperBound), standsAlone: true) {
                let isLast = name.upperBound == word.upperBound
                let isCall = isLast && follows("(", at: name.upperBound)
                let addressEnd = isLast ? endOfPortAndPath(from: name.upperBound) : name.upperBound
                if !isCall, let link = link(name.lowerBound..<addressEnd, prefix: "http://") {
                    links.append(link)
                    next = max(next, addressEnd)
                }
            }
            first = last
            while first < word.upperBound, !Self.isAlphanumeric(text[first]) { first += 1 }
        }
        return (links, next)
    }

    /// The e-mail address of a name before an `@`, with the `mailto:` before
    /// it if that is written.
    private func mailAddress(name word: Range<Int>) -> _LinkCheckingResult? {
        guard text[word.upperBound - 1] != Self.dot, word.count <= 64 else { return nil }
        let hostStart = word.upperBound + 1
        guard hostStart < end, Self.isAlphanumeric(text[hostStart]) else { return nil }
        var hostEnd = hostStart
        while hostEnd < end, Self.isHostUnit(text[hostEnd]), !follows("..", at: hostEnd) { hostEnd += 1 }
        guard let host = domain(hostStart..<hostEnd, standsAlone: false) else { return nil }
        let written = "mailto:"
        let schemeStart = word.lowerBound - written.utf16.count
        guard schemeStart >= start, matches(written, at: schemeStart) else {
            return link(word.lowerBound..<host.upperBound, prefix: written)
        }
        // Written with its scheme, it may have a subject and the like.
        let last = follows("?", at: host.upperBound) ? endOfPath(from: host.upperBound) : host.upperBound
        return link(schemeStart..<last)
    }

    /// The part of the range that is a host's name in a top-level domain:
    /// all but what does not end a name. `standsAlone` says that nothing but its
    /// domain tells the name from other words.
    private func domain(_ range: Range<Int>, standsAlone: Bool) -> Range<Int>? {
        var last = range.upperBound
        while last > range.lowerBound, !Self.isAlphanumeric(text[last - 1]) { last -= 1 }
        guard last > range.lowerBound, last - range.lowerBound <= 253 else { return nil }
        let labels = text[range.lowerBound..<last].split(separator: Self.dot, omittingEmptySubsequences: false)
        guard labels.count >= 2, let top = labels.last, top.count >= 2, top.allSatisfy({ Self.isASCIIAlphanumeric($0) || $0 == Self.hyphen })
        else { return nil }
        for (index, label) in labels.enumerated() {
            guard let first = label.first, let final = label.last, label.count <= 63,
                  Self.isAlphanumeric(first) || first == Self.underscore, Self.isAlphanumeric(final) else { return nil }
            // An underscore is in the names of services, never in a
            // registered one.
            let isRegistered = index >= labels.count - 2
            if label.contains(where: { $0 == Self.plus || (isRegistered && $0 == Self.underscore) }) { return nil }
        }
        let name = String(decoding: top, as: UTF16.self).lowercased()
        guard TopLevelDomains.contains(name) else { return nil }
        if standsAlone {
            if name == "zip" || name == "mov" { return nil }
            // "3.5.in" is a length.
            if name.utf16.count == 2, !labels.dropLast().contains(where: { $0.contains { Self.isAlphanumeric($0) && !Self.isDigit($0) } }) { return nil }
            // "done.In" ends one sentence and begins another.
            let before = labels[labels.count - 2]
            if Self.isASCIIUppercase(top.first!), top.dropFirst().allSatisfy({ !Self.isASCIIUppercase($0) }),
               !Self.isASCIIUppercase(before.first!) { return nil }
        }
        return range.lowerBound..<last
    }

    // MARK: After the host

    private func endOfPortAndPath(from position: Int) -> Int {
        var last = position
        if follows(":", at: last), last + 1 < end, Self.isDigit(text[last + 1]) {
            last += 1
            while last < end, Self.isDigit(text[last]) { last += 1 }
        }
        guard last < end, "/?#".utf16.contains(text[last]) else { return last }
        return max(last, endOfPath(from: last))
    }

    /// Where the path, query and fragment from `position` on end.
    private func endOfPath(from position: Int) -> Int {
        // An address after an apostrophe is quoted by it.
        var closers: [Unit] = []
        var last = position
        let isQuoted = isAfterApostrophe(position)
        reading: while last < end, Self.isPathUnit(text[last]) {
            let unit = text[last]
            switch unit {
            case Self.openingRound: closers.append(Self.closingRound)
            case Self.openingSquare: closers.append(Self.closingSquare)
            case Self.closingRound, Self.closingSquare:
                // One that opened before the address is not its own.
                guard let index = closers.lastIndex(of: unit) else { break reading }
                closers.removeSubrange(index...)
            case Self.apostrophe where isQuoted: break reading
            case Self.comma, Self.semicolon, Self.bar:
                // A list of addresses.
                if ["http://", "https://", "www."].contains(where: { matches($0, at: last + 1) }) { break reading }
            default: break
            }
            last += 1
        }
        while last > position, Self.endsSentence(text[last - 1]) { last -= 1 }
        return last
    }

    /// Whether the address with this position in it is written after an
    /// apostrophe, looking back no further than its scheme and host are long.
    private func isAfterApostrophe(_ position: Int) -> Bool {
        var first = position
        while first > start, position - first < 256, Self.isHostUnit(text[first - 1]) || ":/@+".utf16.contains(text[first - 1]) { first -= 1 }
        return first > start && text[first - 1] == Self.apostrophe
    }

    /// The link for a range of the text, or nil if it makes no URL.
    private func link(_ range: Range<Int>, prefix: String = "") -> _LinkCheckingResult? {
        let written = prefix + String(decoding: text[range], as: UTF16.self)
        guard let url = URL(string: written) else { return nil }
        return _LinkCheckingResult(range: NSRange(location: range.lowerBound, length: range.count), url: url)
    }

    // MARK: Characters

    private func follows(_ characters: StaticString, at position: Int) -> Bool {
        guard position >= start, position + characters.utf8CodeUnitCount <= end else { return false }
        return characters.withUTF8Buffer { expected in
            for index in expected.indices where text[position + index] != Unit(expected[index]) { return false }
            return true
        }
    }

    /// Whether the text at a position is this lower-case word, in any case.
    private func matches(_ word: String, at position: Int) -> Bool {
        guard position >= start, position + word.utf16.count <= end else { return false }
        var index = position
        for unit in word.utf16 {
            let found = Self.isASCIIUppercase(text[index]) ? text[index] + 0x20 : text[index]
            if found != unit { return false }
            index += 1
        }
        return true
    }

    private static let dot: Unit = 0x2E, hyphen: Unit = 0x2D, underscore: Unit = 0x5F, plus: Unit = 0x2B, at: Unit = 0x40
    private static let colon: Unit = 0x3A, comma: Unit = 0x2C, semicolon: Unit = 0x3B, bar: Unit = 0x7C, apostrophe: Unit = 0x27
    private static let openingRound: Unit = 0x28, closingRound: Unit = 0x29
    private static let openingSquare: Unit = 0x5B, closingSquare: Unit = 0x5D

    private static func isDigit(_ unit: Unit) -> Bool { unit >= 0x30 && unit <= 0x39 }
    private static func isASCIIUppercase(_ unit: Unit) -> Bool { unit >= 0x41 && unit <= 0x5A }
    private static func isASCIILetter(_ unit: Unit) -> Bool { isASCIIUppercase(unit) || (unit >= 0x61 && unit <= 0x7A) }
    private static func isASCIIAlphanumeric(_ unit: Unit) -> Bool { isASCIILetter(unit) || isDigit(unit) }
    private static func isHexadecimal(_ unit: Unit) -> Bool {
        isDigit(unit) || (unit >= 0x41 && unit <= 0x46) || (unit >= 0x61 && unit <= 0x66)
    }

    /// A letter or digit of any script. A character outside the basic plane
    /// is none: no host has one.
    private static func isAlphanumeric(_ unit: Unit) -> Bool {
        if unit < 0x80 { return isASCIIAlphanumeric(unit) }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark,
             .decimalNumber: return true
        default: return false
        }
    }

    private static func isHostUnit(_ unit: Unit) -> Bool {
        unit == dot || unit == hyphen || unit == underscore || isAlphanumeric(unit)
    }

    private static func isWordUnit(_ unit: Unit) -> Bool { unit == plus || isHostUnit(unit) }

    /// What an address may have after its host: what a URL may, `|`, and the
    /// letters, marks, numbers and symbols of every script. Not white space,
    /// quotation marks, angle brackets, braces, the backslash, `^` or the
    /// backquote, nor the punctuation of other scripts.
    private static func isPathUnit(_ unit: Unit) -> Bool {
        if unit < 0x80 {
            switch unit {
            case 0...0x20, 0x22, 0x3C, 0x3E, 0x5C, 0x5E, 0x60, 0x7B, 0x7D, 0x7F: return false
            default: return true
            }
        }
        // Half of a character outside the basic plane, an emoji or a letter.
        guard let scalar = Unicode.Scalar(unit) else { return true }
        switch scalar.properties.generalCategory {
        case .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .unassigned, .privateUse, .surrogate: return false
        default: return true
        }
    }

    /// Punctuation that at the end of an address is the sentence's.
    private static func endsSentence(_ unit: Unit) -> Bool { ".,;:!?'*|([".utf16.contains(unit) }
}
