// What the menus and panels remember across windows, forgotten for a test
// that installs a fresh platform.

extension NSApplication {
    /// Forgets open menus, sheets, active colour wells, the shared colour
    /// panel, the drag in progress, window menu bars and frame autosave
    /// names. For tests, after `_resetRuntimeState()`.
    func _resetMenusAndPanels() {
        _NSMenuTracking.root = nil
        _NSMenuTracking.pendingChoice = nil
        _NSSheets.reset()
        _NSColorWells.active = []
        NSColorPanel._resetShared()
        _NSDraggingSessions.active = nil
        _NSWindowMenuBars.entries = [:]
        _NSFrameAutosave.entries = [:]
        _NSAboutPanel.isShown = false
        mainMenu = nil
    }
}
