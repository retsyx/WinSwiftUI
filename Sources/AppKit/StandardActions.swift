// Standard actions: the action methods AppKit's own classes declare, such as
// `paste(_:)` and `performClose(_:)`, and the class methods Swift shows as
// initializers, such as `+[NSOpenPanel openPanel]`.
//
// Mac code refers to them by selector (`item.action == #selector(paste(_:))`,
// `NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: nil)`).
// The lowering tool turns such a selector into its name, `paste:`. Registering
// each method under that name is what lets a selector send reach it. The
// registered closure calls the method through the class's vtable, so a
// subclass override runs.
//
// The selector name of `name(_:)` is `name:`, the rule in
// Sources/ObjCLowering/Naming.swift.

import ShimSupport

/// Registers every standard action with the selector runtime. Safe to call
/// repeatedly; the work happens once. `NSResponder.init` calls it, so the
/// actions are registered before any responder exists.
public func _NSRegisterStandardActions() {
    _ = standardActionsRegistered
}

/// A class method sent by name to one of AppKit's classes before any
/// responder exists finds its registration.
extension NSResponder: _ObjCResolvesClassMethods {
    public nonisolated static func _objcResolveClassMethod(_ selector: Selector) -> Bool {
        _NSRegisterStandardActions()
        return true
    }
}

private let standardActionsRegistered: Void = {
    registerResponderActions()
    registerTextActions()
    registerWindowActions()
    registerApplicationActions()
    registerControlActions()
    registerAccessibility(of: NSView.self)
    registerAccessibility(of: NSAccessibilityElement.self)
}()

/// Registers `selector`, which takes the sender as its one argument.
private func action<Receiver: AnyObject>(
    _ cls: Receiver.Type,
    _ selector: String,
    _ body: @escaping @MainActor (Receiver, Any?) -> Void
) {
    _objcRegisterMethod(cls, selector) { receiver, arguments in body(receiver, arguments[0]) }
}

private func registerResponderActions() {
    let r = NSResponder.self
    action(r, "insertNewline:") { $0.insertNewline($1) }
    action(r, "insertNewlineIgnoringFieldEditor:") { $0.insertNewlineIgnoringFieldEditor($1) }
    action(r, "insertParagraphSeparator:") { $0.insertParagraphSeparator($1) }
    action(r, "insertLineBreak:") { $0.insertLineBreak($1) }
    action(r, "insertTab:") { $0.insertTab($1) }
    action(r, "insertTabIgnoringFieldEditor:") { $0.insertTabIgnoringFieldEditor($1) }
    action(r, "insertBacktab:") { $0.insertBacktab($1) }
    action(r, "cancelOperation:") { $0.cancelOperation($1) }
    action(r, "performTextFinderAction:") { $0.performTextFinderAction($1) }
    action(r, "complete:") { $0.complete($1) }
    action(r, "selectAll:") { $0.selectAll($1) }
    action(r, "selectLine:") { $0.selectLine($1) }
    action(r, "selectWord:") { $0.selectWord($1) }
    action(r, "selectParagraph:") { $0.selectParagraph($1) }
    action(r, "deleteBackward:") { $0.deleteBackward($1) }
    action(r, "deleteForward:") { $0.deleteForward($1) }
    action(r, "deleteWordBackward:") { $0.deleteWordBackward($1) }
    action(r, "deleteWordForward:") { $0.deleteWordForward($1) }
    action(r, "deleteToBeginningOfLine:") { $0.deleteToBeginningOfLine($1) }
    action(r, "deleteToEndOfLine:") { $0.deleteToEndOfLine($1) }
    action(r, "deleteToBeginningOfParagraph:") { $0.deleteToBeginningOfParagraph($1) }
    action(r, "deleteToEndOfParagraph:") { $0.deleteToEndOfParagraph($1) }
    action(r, "moveUp:") { $0.moveUp($1) }
    action(r, "moveDown:") { $0.moveDown($1) }
    action(r, "moveLeft:") { $0.moveLeft($1) }
    action(r, "moveRight:") { $0.moveRight($1) }
    action(r, "moveForward:") { $0.moveForward($1) }
    action(r, "moveBackward:") { $0.moveBackward($1) }
    action(r, "moveWordForward:") { $0.moveWordForward($1) }
    action(r, "moveWordBackward:") { $0.moveWordBackward($1) }
    action(r, "moveWordLeft:") { $0.moveWordLeft($1) }
    action(r, "moveWordRight:") { $0.moveWordRight($1) }
    action(r, "moveToBeginningOfLine:") { $0.moveToBeginningOfLine($1) }
    action(r, "moveToEndOfLine:") { $0.moveToEndOfLine($1) }
    action(r, "moveToBeginningOfParagraph:") { $0.moveToBeginningOfParagraph($1) }
    action(r, "moveToEndOfParagraph:") { $0.moveToEndOfParagraph($1) }
    action(r, "moveToBeginningOfDocument:") { $0.moveToBeginningOfDocument($1) }
    action(r, "moveToEndOfDocument:") { $0.moveToEndOfDocument($1) }
    action(r, "moveUpAndModifySelection:") { $0.moveUpAndModifySelection($1) }
    action(r, "moveDownAndModifySelection:") { $0.moveDownAndModifySelection($1) }
    action(r, "moveLeftAndModifySelection:") { $0.moveLeftAndModifySelection($1) }
    action(r, "moveRightAndModifySelection:") { $0.moveRightAndModifySelection($1) }
    action(r, "pageUp:") { $0.pageUp($1) }
    action(r, "pageDown:") { $0.pageDown($1) }
    action(r, "scrollPageUp:") { $0.scrollPageUp($1) }
    action(r, "scrollPageDown:") { $0.scrollPageDown($1) }
    action(r, "scrollLineUp:") { $0.scrollLineUp($1) }
    action(r, "scrollLineDown:") { $0.scrollLineDown($1) }
    action(r, "scrollToBeginningOfDocument:") { $0.scrollToBeginningOfDocument($1) }
    action(r, "scrollToEndOfDocument:") { $0.scrollToEndOfDocument($1) }
    action(r, "centerSelectionInVisibleArea:") { $0.centerSelectionInVisibleArea($1) }
    action(r, "indent:") { $0.indent($1) }
    action(r, "transpose:") { $0.transpose($1) }
    action(r, "capitalizeWord:") { $0.capitalizeWord($1) }
    action(r, "uppercaseWord:") { $0.uppercaseWord($1) }
    action(r, "lowercaseWord:") { $0.lowercaseWord($1) }
    action(r, "yank:") { $0.yank($1) }
    action(r, "showContextHelp:") { $0.showContextHelp($1) }
}

private func registerTextActions() {
    let t = NSText.self
    action(t, "copy:") { $0.copy($1) }
    action(t, "cut:") { $0.cut($1) }
    action(t, "paste:") { $0.paste($1) }
    action(t, "delete:") { $0.delete($1) }
    action(t, "copyFont:") { $0.copyFont($1) }
    action(t, "pasteFont:") { $0.pasteFont($1) }
    action(t, "copyRuler:") { $0.copyRuler($1) }
    action(t, "pasteRuler:") { $0.pasteRuler($1) }
    action(t, "alignLeft:") { $0.alignLeft($1) }
    action(t, "alignCenter:") { $0.alignCenter($1) }
    action(t, "alignRight:") { $0.alignRight($1) }
    action(t, "underline:") { $0.underline($1) }
    action(t, "superscript:") { $0.superscript($1) }
    action(t, "subscript:") { $0.`subscript`($1) }
    action(t, "unscript:") { $0.unscript($1) }
    action(t, "changeFont:") { $0.changeFont($1) }
    action(t, "checkSpelling:") { $0.checkSpelling($1) }
    action(t, "showGuessPanel:") { $0.showGuessPanel($1) }
    action(t, "toggleRuler:") { $0.toggleRuler($1) }

    let v = NSTextView.self
    action(v, "pasteAsPlainText:") { $0.pasteAsPlainText($1) }
    action(v, "pasteAsRichText:") { $0.pasteAsRichText($1) }
    action(v, "performFindPanelAction:") { $0.performFindPanelAction($1) }
    action(v, "toggleContinuousSpellChecking:") { $0.toggleContinuousSpellChecking($1) }
    action(v, "toggleGrammarChecking:") { $0.toggleGrammarChecking($1) }
    action(v, "toggleAutomaticSpellingCorrection:") { $0.toggleAutomaticSpellingCorrection($1) }
    action(v, "toggleSmartInsertDelete:") { $0.toggleSmartInsertDelete($1) }
    action(v, "toggleAutomaticQuoteSubstitution:") { $0.toggleAutomaticQuoteSubstitution($1) }
    action(v, "toggleAutomaticDashSubstitution:") { $0.toggleAutomaticDashSubstitution($1) }
    action(v, "toggleAutomaticLinkDetection:") { $0.toggleAutomaticLinkDetection($1) }
    action(v, "toggleAutomaticDataDetection:") { $0.toggleAutomaticDataDetection($1) }
    action(v, "toggleAutomaticTextReplacement:") { $0.toggleAutomaticTextReplacement($1) }
    action(v, "orderFrontSubstitutionsPanel:") { $0.orderFrontSubstitutionsPanel($1) }

    action(NSTextField.self, "selectText:") { $0.selectText($1) }
}

private func registerWindowActions() {
    let w = NSWindow.self
    action(w, "performClose:") { $0.performClose($1) }
    action(w, "performMiniaturize:") { $0.performMiniaturize($1) }
    action(w, "performZoom:") { $0.performZoom($1) }
    action(w, "makeKeyAndOrderFront:") { $0.makeKeyAndOrderFront($1) }
    action(w, "orderFront:") { $0.orderFront($1) }
    action(w, "orderBack:") { $0.orderBack($1) }
    action(w, "orderOut:") { $0.orderOut($1) }
    action(w, "miniaturize:") { $0.miniaturize($1) }
    action(w, "deminiaturize:") { $0.deminiaturize($1) }
    action(w, "zoom:") { $0.zoom($1) }
    action(w, "toggleFullScreen:") { $0.toggleFullScreen($1) }
    action(w, "print:") { $0.print($1) }
    // Not public members (Runtime/WindowActions.swift).
    action(w, "undo:") { $0._undo($1) }
    action(w, "redo:") { $0._redo($1) }
    _objcRegisterMethod(w, "validateMenuItem:") { (window: NSWindow, arguments: _ObjCArguments) -> Bool in
        guard let item = arguments.values.first as? NSMenuItem else { return true }
        return window.validateMenuItem(item)
    }

    action(NSWindowController.self, "showWindow:") { $0.showWindow($1) }

    let p = NSSavePanel.self
    action(p, "ok:") { $0.ok($1) }
    action(p, "cancel:") { $0.cancel($1) }
    // Swift shows these as `NSSavePanel()` and `NSOpenPanel()`; Mac code can
    // still send them by name (`NSOpenPanel.perform(NSSelectorFromString("openPanel"))`).
    _objcRegisterClassMethod(p, "savePanel") { _, _ in NSSavePanel() }
    _objcRegisterClassMethod(NSOpenPanel.self, "openPanel") { _, _ in NSOpenPanel() }
}

private func registerApplicationActions() {
    let a = NSApplication.self
    action(a, "terminate:") { $0.terminate($1) }
    action(a, "stop:") { $0.stop($1) }
    action(a, "hide:") { $0.hide($1) }
    action(a, "unhide:") { $0.unhide($1) }
    action(a, "hideOtherApplications:") { $0.hideOtherApplications($1) }
    action(a, "unhideAllApplications:") { $0.unhideAllApplications($1) }
    action(a, "miniaturizeAll:") { $0.miniaturizeAll($1) }
    action(a, "arrangeInFront:") { $0.arrangeInFront($1) }
    action(a, "orderFrontStandardAboutPanel:") { $0.orderFrontStandardAboutPanel($1) }
    action(a, "orderFrontColorPanel:") { $0.orderFrontColorPanel($1) }
    action(a, "showHelp:") { $0.showHelp($1) }
    // How a screen reader on a Mac tells an app that it is there, upon which
    // the app describes what it shows. Here the description is made whenever
    // something asks for it, so there is nothing to turn on.
    _objcRegisterMethod(a, "accessibilitySetValue:forAttribute:") { (_: NSApplication, arguments: _ObjCArguments) in
        let attribute: String = arguments[1]
        guard attribute == "AXEnhancedUserInterface" else {
            unimplemented("NSApplication.accessibilitySetValue(_:forAttribute:) of another attribute")
        }
    }
}

/// The accessibility methods that return an object, by which Mac code reads
/// an element it knows only as an object. Objective-C sees the roles as
/// their strings.
private func registerAccessibility<Element: NSObject & NSAccessibilityProtocol>(of e: Element.Type) {
    _objcRegisterMethod(e, "accessibilityRole") { element, _ in element.accessibilityRole()?.rawValue }
    _objcRegisterMethod(e, "accessibilitySubrole") { element, _ in element.accessibilitySubrole()?.rawValue }
    _objcRegisterMethod(e, "accessibilityRoleDescription") { element, _ in element.accessibilityRoleDescription() }
    _objcRegisterMethod(e, "accessibilityLabel") { element, _ in element.accessibilityLabel() }
    _objcRegisterMethod(e, "accessibilityTitle") { element, _ in element.accessibilityTitle() }
    _objcRegisterMethod(e, "accessibilityValue") { element, _ in element.accessibilityValue() }
    _objcRegisterMethod(e, "accessibilityHelp") { element, _ in element.accessibilityHelp() }
    _objcRegisterMethod(e, "accessibilityIdentifier") { element, _ in element.accessibilityIdentifier() }
    _objcRegisterMethod(e, "accessibilityParent") { element, _ in element.accessibilityParent() }
    _objcRegisterMethod(e, "accessibilityChildren") { element, _ in element.accessibilityChildren() }
}

private func registerControlActions() {
    let c = NSControl.self
    action(c, "performClick:") { $0.performClick($1) }
    action(c, "takeStringValueFrom:") { $0.takeStringValueFrom($1) }
    action(c, "takeIntegerValueFrom:") { $0.takeIntegerValueFrom($1) }
    action(c, "takeDoubleValueFrom:") { $0.takeDoubleValueFrom($1) }
    action(c, "takeObjectValueFrom:") { $0.takeObjectValueFrom($1) }
    action(NSColorWell.self, "takeColorFrom:") { $0.takeColorFrom($1) }
}
