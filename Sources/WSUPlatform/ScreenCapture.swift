import Foundation

// Images of the process's own windows, for WSUScreenCaptureKit.
//
// A platform that can make them adopts `PlatformScreenCapture`. Coordinates
// are the platform's screen coordinates: points in the virtual desktop's
// space, as `ScreenInfo.frame` gives them.

/// A window of the process that is shown, as a capture lists it.
public struct CapturableWindow: Equatable, Sendable {
    /// Stands for the window in `PlatformScreenCapture.capture`.
    public var id: UInt
    /// The window as it shows, in points in the virtual desktop's space.
    public var frame: CGRect
    public var title: String?

    public init(id: UInt, frame: CGRect, title: String?) {
        self.id = id
        self.frame = frame
        self.title = title
    }
}

/// A platform that captures the process's own windows.
@MainActor
public protocol PlatformScreenCapture {
    /// The process's windows that are shown, front to back.
    func capturableWindows() -> [CapturableWindow]

    /// An image of `region`, in points in the virtual desktop's space, at
    /// `scale` pixels a point: the windows named by `windows` drawn back to
    /// front, each as it shows itself, and transparent where none of them
    /// is. With `cursor`, the pointer is drawn over them where it is. Nil
    /// when it cannot be made.
    func capture(_ region: CGRect, scale: Double, windows: [UInt], cursor: Bool) -> PlatformBitmap?
}
