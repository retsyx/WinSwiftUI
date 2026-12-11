// `XMLParser.parse()` as Apple's: Docs/mac-file-semantics.md, "XML".
//
// Apple's parser stops at the first fatal error: the delegate hears of the
// error, nothing after it, and `parse()` returns false. Windows Foundation's
// recovers from the error and goes on (measured: `<svg><rect>` and
// `<svg><rect></svg>` report the error, then the elements after it and the
// end of the document, and `parse()` returns true). Code that refuses a
// document `parse()` calls malformed, as a check of untrusted XML does, then
// accepts it.
//
// So for the length of `parse()` the parser's delegate is a relay that
// passes every event to the app's delegate until the first error, and none
// after it; the parse then reports false. The relay is the parser's
// `delegate` only while `parse()` runs.

extension XMLParser {
    /// `parse()`, false after a fatal error, which ends what the delegate
    /// hears. Not Apple API. The standard overlay pins `parse()` to this.
    public func _wsuParse() -> Bool {
        let original = delegate
        let relay = _XMLParserFirstErrorRelay(forwardingTo: original)
        delegate = relay
        let parsed = withExtendedLifetime(relay) { parse() }
        delegate = original
        return parsed && !relay.failed
    }
}

/// Passes a parser's events to a delegate until the first error.
final class _XMLParserFirstErrorRelay: XMLParserDelegate {
    private weak var target: (any XMLParserDelegate)?
    /// An error was reported: nothing more is passed on.
    private(set) var failed = false

    init(forwardingTo target: (any XMLParserDelegate)?) {
        self.target = target
    }

    /// The delegate to pass an event to, or nil once the parse has failed.
    private var live: (any XMLParserDelegate)? { failed ? nil : target }

    func parserDidStartDocument(_ parser: XMLParser) { live?.parserDidStartDocument(parser) }
    func parserDidEndDocument(_ parser: XMLParser) { live?.parserDidEndDocument(parser) }

    func parser(_ parser: XMLParser, foundNotationDeclarationWithName name: String, publicID: String?, systemID: String?) {
        live?.parser(parser, foundNotationDeclarationWithName: name, publicID: publicID, systemID: systemID)
    }

    func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?, notationName: String?) {
        live?.parser(parser, foundUnparsedEntityDeclarationWithName: name, publicID: publicID, systemID: systemID,
                     notationName: notationName)
    }

    func parser(_ parser: XMLParser, foundAttributeDeclarationWithName attributeName: String, forElement elementName: String,
                type: String?, defaultValue: String?) {
        live?.parser(parser, foundAttributeDeclarationWithName: attributeName, forElement: elementName, type: type,
                     defaultValue: defaultValue)
    }

    func parser(_ parser: XMLParser, foundElementDeclarationWithName elementName: String, model: String) {
        live?.parser(parser, foundElementDeclarationWithName: elementName, model: model)
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        live?.parser(parser, foundInternalEntityDeclarationWithName: name, value: value)
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        live?.parser(parser, foundExternalEntityDeclarationWithName: name, publicID: publicID, systemID: systemID)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        live?.parser(parser, didStartElement: elementName, namespaceURI: namespaceURI, qualifiedName: qName,
                     attributes: attributeDict)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        live?.parser(parser, didEndElement: elementName, namespaceURI: namespaceURI, qualifiedName: qName)
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        live?.parser(parser, didStartMappingPrefix: prefix, toURI: namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        live?.parser(parser, didEndMappingPrefix: prefix)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { live?.parser(parser, foundCharacters: string) }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        live?.parser(parser, foundIgnorableWhitespace: whitespaceString)
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        live?.parser(parser, foundProcessingInstructionWithTarget: target, data: data)
    }

    func parser(_ parser: XMLParser, foundComment comment: String) { live?.parser(parser, foundComment: comment) }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { live?.parser(parser, foundCDATA: CDATABlock) }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        live?.parser(parser, resolveExternalEntityName: name, systemID: systemID)
    }

    /// The first error is passed on; it ends the parse, with or without a
    /// delegate to hear of it.
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        let receiver = live
        failed = true
        receiver?.parser(parser, parseErrorOccurred: parseError)
    }

    func parser(_ parser: XMLParser, validationErrorOccurred validationError: any Error) {
        let receiver = live
        failed = true
        receiver?.parser(parser, validationErrorOccurred: validationError)
    }
}
