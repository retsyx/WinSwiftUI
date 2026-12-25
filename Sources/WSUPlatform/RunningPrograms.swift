import Foundation

// Running programs, and which of them is in front: what
// `NSRunningApplication` and the application's own activation need. Not part
// of the bridge's C interface: the bridge platform asks Windows itself
// (WSUBridgePlatform/WindowsPrograms.swift), and the headless platform
// answers from a list a test can fill. See Docs/applications.md, "Running
// applications".

/// A program that is running in the user's session.
public struct PlatformProgram: Hashable, Sendable {
    public var processIdentifier: Int32
    /// What the system calls it: its executable's name without extension.
    public var name: String
    /// The program's executable, by full path.
    public var executablePath: String
    /// When it was started, which tells it from a later one with the same
    /// process identifier.
    public var launchDate: Date

    public init(processIdentifier: Int32, name: String, executablePath: String, launchDate: Date) {
        self.processIdentifier = processIdentifier
        self.name = name
        self.executablePath = executablePath
        self.launchDate = launchDate
    }
}
