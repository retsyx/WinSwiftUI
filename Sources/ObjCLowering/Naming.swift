// How Swift names map to Objective-C selector names. The lowering tool uses
// the same rules for a declaration and for a `#selector` that refers to it,
// so the two always agree.

enum ObjCNaming {
    /// The selector for a method with base name `base` and the given argument
    /// labels, where `nil` stands for `_`.
    ///
    ///     ping()                -> ping
    ///     clicked(_:)           -> clicked:
    ///     select(item:)         -> selectWithItem:
    ///     move(to:)             -> moveTo:
    ///     keyDown(with:)        -> keyDownWith:
    ///     tableView(_:didAdd:)  -> tableView:didAdd:
    ///
    /// This is the Swift compiler's own rule for exposing a method to
    /// Objective-C: a labelled first argument is folded into the first piece,
    /// joined by "With" unless the label starts with a preposition or the
    /// base name ends with one.
    static func methodSelector(base: String, labels: [String?]) -> String {
        guard let first = labels.first else { return base }
        var name = base
        if let first {
            if !prepositions.contains(firstWord(of: first)), !prepositions.contains(lastWord(of: base)) {
                name += "With"
            }
            name += capitalized(first)
        }
        name += ":"
        for label in labels.dropFirst() {
            name += (label ?? "") + ":"
        }
        return name
    }

    static func setterSelector(property: String) -> String {
        "set" + capitalized(property) + ":"
    }

    /// The words the compiler treats as prepositions when it names a selector.
    static let prepositions: Set<String> = [
        "above", "after", "along", "alongside", "as", "at", "before", "below", "by", "following",
        "for", "from", "given", "in", "including", "inside", "into", "matching", "of", "on",
        "passing", "preceding", "since", "to", "until", "using", "via", "when", "with", "within",
    ]

    /// The first camel-case word of an identifier, lowercased: `byExtending` -> `by`.
    static func firstWord(of identifier: String) -> String {
        var word = ""
        for character in identifier {
            if character.isUppercase, !word.isEmpty { break }
            word.append(character)
        }
        return word.lowercased()
    }

    /// The last camel-case word of an identifier, lowercased: `moveTo` -> `to`.
    static func lastWord(of identifier: String) -> String {
        var word = ""
        for character in identifier.reversed() {
            word.insert(character, at: word.startIndex)
            if character.isUppercase { break }
        }
        return word.lowercased()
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

    /// Selectors of methods that Apple's frameworks declare in a category on
    /// `NSObject` itself (an "informal protocol"), so that a Swift subclass of
    /// `NSObject` writes `override` to implement one.
    ///
    /// Foundation's `NSObject` on Windows has no such members, and the shim
    /// cannot add them: a member that a Swift extension declares cannot be
    /// overridden. The tool therefore lowers an override of one of these the
    /// way it lowers an `@objc` method, which is what it implicitly is on
    /// macOS. Entries are added when a target app needs them.
    static let objectCategorySelectors: Set<String> = [
        // AppKit, NSDragging.h: the informal dragging-source protocol.
        "namesOfPromisedFilesDroppedAtDestination:",
        "draggingSourceOperationMaskForLocal:",
        "draggedImage:beganAt:",
        "draggedImage:endedAt:operation:",
        "draggedImage:movedTo:",
        "ignoreModifierKeysWhileDragging",
        "draggedImage:endedAt:deposited:",
    ]

    /// Methods of `NSObject` itself that a class overrides to change how
    /// messages reach it, by full Swift name, with the selectors the runtime
    /// looks for them under (Sources/ObjectiveC/Forwarding.swift).
    ///
    /// Foundation's `NSObject` on Windows lacks them, and no shim class
    /// declares them, so an override of one in any class becomes an
    /// ordinary method, unless a superclass in the module declares it.
    /// `methodSignature(for:)` and `forwardInvocation(_:)` are not here:
    /// Apple's Swift does not offer them, as it offers no `NSInvocation`.
    static let rootObjectMethods: [String: String] = [
        "responds(to:)": "respondsToSelector:",
        "forwardingTarget(for:)": "forwardingTargetForSelector:",
    ]

    /// Foundation classes with the open class of the shim (FoundationCompat)
    /// that an app's subclass of each derives from in its place.
    ///
    /// The standard overlay pins such a class's initializer in every app
    /// module, where a pin is a member of an extension: a convenience
    /// initializer, which a subclass's own initializer cannot call for its
    /// superclass's. The shim's class declares it as a designated one, with
    /// what the pin does, and is what the pinned members of the class make,
    /// so it carries what the class's other pins would do, where a subclass
    /// can override it. Entries are added when a target app subclasses one.
    static let shimSuperclasses: [String: String] = [
        "UserDefaults": "_WSUUserDefaults",
    ]

    /// Spellings of the root class that the informal protocols extend.
    static let rootObjectNames: Set<String> = ["NSObject", "Foundation.NSObject", "ObjectiveC.NSObject"]
}
