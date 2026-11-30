// How Swift names map to Objective-C selector names. The lowering tool uses
// the same rules for a declaration and for a `#selector` that refers to it,
// so the two always agree.

enum ObjCNaming {
    /// The selector for a method with base name `base` and the given argument
    /// labels, where `nil` stands for `_`.
    ///
    ///     ping()                -> ping
    ///     clicked(_:)           -> clicked:
    ///     move(to:)             -> moveWithTo:
    ///     tableView(_:didAdd:)  -> tableView:didAdd:
    ///
    /// This is the Swift compiler's own rule for exposing a method to
    /// Objective-C: a labelled first argument is folded into the first piece
    /// with "With".
    static func methodSelector(base: String, labels: [String?]) -> String {
        guard let first = labels.first else { return base }
        var name = base
        if let first { name += "With" + capitalized(first) }
        name += ":"
        for label in labels.dropFirst() {
            name += (label ?? "") + ":"
        }
        return name
    }

    static func setterSelector(property: String) -> String {
        "set" + capitalized(property) + ":"
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// Strips backticks from an escaped identifier.
    static func plain(_ identifier: String) -> String {
        identifier.hasPrefix("`") && identifier.hasSuffix("`") && identifier.count > 2
            ? String(identifier.dropFirst().dropLast())
            : identifier
    }

    /// Argument labels of well-known action methods that Apple's frameworks
    /// declare, for a `#selector` that names one without labels and that the
    /// module itself does not declare. All take a single unlabelled sender.
    static let frameworkActions: Set<String> = [
        "cancelOperation", "copy", "cut", "delete", "deleteBackward", "deleteForward",
        "insertBacktab", "insertNewline", "insertTab", "makeKeyAndOrderFront",
        "moveDown", "moveLeft", "moveRight", "moveUp", "newDocument", "openDocument",
        "orderFront", "orderFrontStandardAboutPanel", "orderOut", "paste",
        "pasteAsPlainText", "performClose", "performMiniaturize", "performZoom",
        "print", "redo", "saveDocument", "saveDocumentAs", "selectAll", "showHelp",
        "terminate", "toggleFullScreen", "toggleSidebar", "undo", "hide",
        "hideOtherApplications", "unhideAllApplications", "arrangeInFront",
    ]
}
