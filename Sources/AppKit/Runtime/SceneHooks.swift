import Foundation

// Hooks for a layer that manages an application's windows as scenes, which
// is what SwiftUI's app life cycle does. They are not Apple API. On macOS
// SwiftUI gets the same events by being the application's real delegate and
// passing on to the app's delegate adaptor what it does not handle itself.

extension NSApplication {
    /// Called as the application launches, after the delegate has been given
    /// what the application was started to open and before it is told that
    /// the application has launched: opens the windows of the launch.
    public static var _sceneOpenLaunchWindows: (@MainActor () -> Void)?

    /// Offered the URLs the application is asked to open, before the
    /// delegate. It takes the ones its scenes handle and returns the rest,
    /// which go to the delegate's `application(_:open:)`.
    public static var _sceneOpenURLs: (@MainActor ([URL]) -> [URL])?

    /// Called when the user starts the application again while it runs (on
    /// macOS, clicks the Dock icon of a running application), after the
    /// delegate has agreed to the default handling and AppKit's own part of
    /// it is done. `hasVisibleWindows` is what the delegate was told.
    public static var _sceneReopen: (@MainActor (_ hasVisibleWindows: Bool) -> Void)?
}
