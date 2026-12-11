import Foundation

// The programs the system opens documents with: what Windows lists under
// "Open with". Not part of the bridge's C interface: the bridge platform asks
// Windows itself (WSUBridgePlatform/WindowsApplications.swift), and the
// headless platform answers from a fixed list a test can replace. AppKit
// presents each as an application bundle (Docs/applications.md).

/// A program the system offers to open documents with.
public struct PlatformApplication: Hashable, Sendable {
    /// A name for the program that stays the same while it is installed,
    /// in the characters of a bundle identifier (letters, digits, periods
    /// and hyphens). Two installations of one program share it.
    public var identifier: String
    /// The name the system shows for the program.
    public var name: String
    /// The program's executable, by full path, when it is started by one.
    public var executablePath: String?
    /// The application user model identifier the system knows the program
    /// by: that of a packaged app, which is started by it, or one a program
    /// registered for itself.
    public var appUserModelID: String?
    /// Filename extensions the system says the program opens, lower case
    /// and without dots. Not necessarily all of them.
    public var extensions: [String]

    public init(identifier: String, name: String, executablePath: String? = nil, appUserModelID: String? = nil,
                extensions: [String] = []) {
        self.identifier = identifier
        self.name = name
        self.executablePath = executablePath
        self.appUserModelID = appUserModelID
        self.extensions = extensions
    }

    /// Whether the program is a packaged app: one the system starts by its
    /// application user model identifier (a package family and an
    /// application in it), not by a path.
    public var isPackaged: Bool { executablePath == nil && appUserModelID != nil }
}

/// The programs that open one kind of item.
public struct PlatformApplicationChoice: Sendable {
    /// What "Open with" lists for the kind, the default first when there is one.
    public var applications: [PlatformApplication]
    /// What opens an item of the kind when the user does not choose: the
    /// user's default. One of `applications`.
    public var defaultApplication: PlatformApplication?

    public init(applications: [PlatformApplication] = [], defaultApplication: PlatformApplication? = nil) {
        self.applications = applications
        self.defaultApplication = defaultApplication
    }
}

/// A program asked to open something.
public struct PlatformLaunch: Sendable {
    /// The process the system started for it, when it started one and says
    /// which; nil when a running program took the request, or the system
    /// does not say.
    public var processIdentifier: Int32?

    public init(processIdentifier: Int32? = nil) {
        self.processIdentifier = processIdentifier
    }
}
