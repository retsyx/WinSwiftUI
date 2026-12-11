import WinSDK

// The user's settings that Windows keeps for every program.

extension BridgePlatform {
    /// Windows' double-click time, which the user sets in the mouse settings.
    public var doubleClickInterval: Double { Double(GetDoubleClickTime()) / 1000 }
}
