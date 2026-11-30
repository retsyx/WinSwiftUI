import WSUPlatform

// The colour panel and colour wells, over the platform's colour picker.
//
// Ordering the shared panel in shows the platform's picker with the panel's
// colour; ordering it out or closing it hides the picker. The panel's own
// window is never shown. Setting the panel's colour while the picker is
// shown shows the picker again with it.
//
// When the user picks a colour, the panel takes it (posting the
// colour-changed notification), then the active colour wells take it and
// send their actions, then the panel sends its action to its target. A panel
// with no action sends `changeColor:` along the responder chain, as AppKit
// documents, unless a well took the colour. Apple does not say whether the
// panel's own action is sent when a well is active; here it is, if the
// application set one.
//
// A well becomes active with `activate(_:)`, which shows the panel with the
// well's colour; an exclusive activation deactivates the other wells.

/// The colour wells that are active.
@MainActor
enum _NSColorWells {
    static var active: [_WeakColorWell] = []

    static var wells: [NSColorWell] {
        active.removeAll { $0.well == nil }
        return active.compactMap(\.well)
    }
}

struct _WeakColorWell {
    weak var well: NSColorWell?
}

extension NSColorPanel {
    /// Shows the platform's picker with the panel's colour.
    func _showPlatformPanel() {
        _isPickerShown = true
        let box = _UncheckedBox(self)
        Platform.current.showColorPanel(initial: color._platformColor, supportsAlpha: showsAlpha) { picked in
            box.value._userPicked(picked)
        }
    }

    /// Shows the picker again, with the panel's settings now, if it is shown.
    func _showPlatformPanelIfVisible() {
        if _isPickerShown { _showPlatformPanel() }
    }

    func _hidePlatformPanel() {
        guard _isPickerShown else { return }
        _isPickerShown = false
        Platform.current.hideColorPanel()
    }

    /// The user picked a colour in the platform's picker.
    func _userPicked(_ picked: PlatformColor) {
        guard _isPickerShown else { return }
        let alpha = showsAlpha ? CGFloat(picked.alpha) : 1
        let newColor = NSColor(srgbRed: CGFloat(picked.red), green: CGFloat(picked.green), blue: CGFloat(picked.blue),
                               alpha: alpha)
        _isApplyingUserColor = true
        color = newColor
        _isApplyingUserColor = false
        let wells = _NSColorWells.wells
        for well in wells {
            well.color = newColor
            if let action = well.action { NSApplication.shared.sendAction(action, to: well.target, from: well) }
        }
        if let action = _action {
            NSApplication.shared.sendAction(action, to: _target, from: self)
        } else if wells.isEmpty {
            NSApplication.shared.sendAction("changeColor:", to: nil, from: self)
        }
    }
}

extension NSColorWell {
    /// What `activate(_:)` does.
    func _activateForColorPanel(_ exclusive: Bool) {
        if exclusive {
            for well in _NSColorWells.wells where well !== self { well.deactivate() }
        }
        if !_isActive {
            _isActive = true
            _NSColorWells.active.append(_WeakColorWell(well: self))
        }
        let panel = NSColorPanel.shared
        panel.color = color
        panel.orderFront(self)
    }

    /// What `deactivate()` does. The panel stays as it is.
    func _deactivateForColorPanel() {
        guard _isActive else { return }
        _isActive = false
        _NSColorWells.active.removeAll { $0.well == nil || $0.well === self }
    }
}
